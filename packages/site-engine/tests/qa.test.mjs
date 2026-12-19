import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { chmod, mkdir, mkdtemp, readFile, readdir, rm, stat, symlink, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import { buildSite } from "../src/build.mjs";
import { auditSite } from "../src/qa.mjs";

const QA_CLI = fileURLToPath(new URL("../src/qa.mjs", import.meta.url));
const FIXTURES = fileURLToPath(new URL("../fixtures/", import.meta.url));

function runQa(facts, out, options = {}) {
  const args = [QA_CLI, "--facts", facts, "--out", out];
  if (options.design) args.push("--design", options.design);
  if (options.json) args.push("--json");
  return spawnSync(process.execPath, args, { encoding: "utf8" });
}

async function tempDir() {
  return mkdtemp(path.join(os.tmpdir(), "site-engine-qa-"));
}

async function loadFixture(name) {
  return JSON.parse(await readFile(path.join(FIXTURES, name), "utf8"));
}

async function snapshotDir(dir) {
  const entries = (await readdir(dir, { recursive: true })).sort();
  const snap = {};
  for (const rel of entries) {
    const full = path.join(dir, rel);
    const info = await stat(full);
    if (!info.isFile()) continue;
    const buf = await readFile(full);
    snap[rel] = {
      sha256: createHash("sha256").update(buf).digest("hex"),
      mtimeMs: info.mtimeMs,
    };
  }
  return snap;
}

function crc32(buf) {
  let crc = 0xffffffff;
  for (let i = 0; i < buf.length; i += 1) {
    crc ^= buf[i];
    for (let bit = 0; bit < 8; bit += 1) crc = (crc >>> 1) ^ (0xedb88320 & -(crc & 1));
  }
  return (crc ^ 0xffffffff) >>> 0;
}

function pngChunk(type, data) {
  const len = Buffer.alloc(4);
  len.writeUInt32BE(data.length);
  const typeBuf = Buffer.from(type, "ascii");
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(Buffer.concat([typeBuf, data])));
  return Buffer.concat([len, typeBuf, data, crc]);
}

function makeMinimalPng(extraChunk = null) {
  // Valid 1x1 RGB PNG (uncompressed zlib stream for 4 bytes: filter 0 + RGB)
  const sig = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(1, 0);
  ihdr.writeUInt32BE(1, 4);
  ihdr[8] = 8; // bit depth
  ihdr[9] = 2; // RGB
  const raw = Buffer.from([0x00, 0xff, 0x00, 0x00]);
  // Adler32 for raw
  let a = 1;
  let b = 0;
  for (const byte of raw) {
    a = (a + byte) % 65521;
    b = (b + a) % 65521;
  }
  const adler = ((b << 16) | a) >>> 0;
  const zlib = Buffer.alloc(2 + 5 + raw.length + 4);
  zlib[0] = 0x78;
  zlib[1] = 0x01;
  zlib[2] = 0x01;
  zlib.writeUInt16LE(raw.length, 3);
  zlib.writeUInt16LE(raw.length ^ 0xffff, 5);
  raw.copy(zlib, 7);
  zlib.writeUInt32BE(adler, 7 + raw.length);

  const chunks = [sig, pngChunk("IHDR", ihdr), pngChunk("IDAT", zlib)];
  if (extraChunk) chunks.push(extraChunk);
  chunks.push(pngChunk("IEND", Buffer.alloc(0)));
  return Buffer.concat(chunks);
}

function makeMinimalWebpWithVp8xFlags(vp8xFlagsByte) {
  const riffChunk = (tag, data) => {
    const head = Buffer.alloc(8);
    head.write(tag, 0, "ascii");
    head.writeUInt32LE(data.length, 4);
    const pad = data.length % 2 === 1 ? Buffer.from([0]) : Buffer.alloc(0);
    return Buffer.concat([head, data, pad]);
  };
  const vp8x = Buffer.alloc(10);
  vp8x[0] = vp8xFlagsByte;
  // Minimal 1x1 lossless VP8L frame bytes (signature 0x2f + valid 1x1 header payload).
  const vp8l = Buffer.from([0x2f, 0x00, 0x00, 0x00, 0x00]);
  const body = Buffer.concat([riffChunk("VP8X", vp8x), riffChunk("VP8L", vp8l)]);
  const header = Buffer.alloc(12);
  header.write("RIFF", 0, "ascii");
  header.writeUInt32LE(4 + body.length, 4);
  header.write("WEBP", 8, "ascii");
  return Buffer.concat([header, body]);
}

test("7a. clean default Ember build and all three design.md layout variants score 20/20 and leave --out untouched", async () => {
  const root = await tempDir();
  try {
    const factsPath = path.join(FIXTURES, "marrow-lane-bakery.facts.json");
    const defaultOut = path.join(root, "default-out");
    await buildSite(factsPath, defaultOut);

    const before = await snapshotDir(defaultOut);
    const cli = runQa(factsPath, defaultOut, { json: true });
    assert.equal(cli.status, 0, cli.stderr);
    const data = JSON.parse(cli.stdout);
    assert.equal(data.schemaVersion, 1);
    assert.equal(data.passed, true);
    assert.equal(data.score, 20);
    assert.equal(data.maxScore, 20);
    assert.deepEqual(data.findings, []);
    assert.deepEqual(await snapshotDir(defaultOut), before, "qa.mjs must not modify --out");

    for (const variant of ["editorial-column", "banded", "cards"]) {
      const designPath = path.join(root, `${variant}.md`);
      await writeFile(
        designPath,
        `---
schemaVersion: 1
colors:
  surface: "#231e1b"
  muted: "#d2c7be"
  border: "#5c4f48"
typography:
  stack: editorial-mixed
  measureCh: 68
layout:
  variant: ${variant}
  headerAlign: center
elevation:
  style: soft
motion:
  transitions: subtle
---
`,
      );
      const out = path.join(root, `out-${variant}`);
      await buildSite(factsPath, out, { designPath });
      const res = await auditSite(out, factsPath, { designPath });
      assert.equal(res.passed, true, `${variant}: ${JSON.stringify(res.findings)}`);
      assert.equal(res.score, 20);
      assert.equal(res.maxScore, 20);
      assert.deepEqual(res.findings, []);
    }
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test("7b. path safety & size refusals: missing, empty, symlinked --out, symlink inside --out, escaping img src, >2MB file", async () => {
  const root = await tempDir();
  try {
    const factsPath = path.join(FIXTURES, "marrow-lane-bakery.facts.json");

    // Missing --out
    const missing = runQa(factsPath, path.join(root, "does-not-exist"));
    assert.equal(missing.status, 1);
    assert.equal(missing.stdout, "");
    assert.match(missing.stderr, /was not found/i);

    // Empty --out
    const emptyDir = path.join(root, "empty");
    await mkdir(emptyDir);
    const empty = runQa(factsPath, emptyDir);
    assert.equal(empty.status, 1);
    assert.equal(empty.stdout, "");
    assert.match(empty.stderr, /empty/i);

    // Symlinked --out
    const realOut = path.join(root, "real-out");
    await buildSite(factsPath, realOut);
    const linkOut = path.join(root, "link-out");
    await symlink(realOut, linkOut);
    const symOut = runQa(factsPath, linkOut);
    assert.equal(symOut.status, 1);
    assert.match(symOut.stderr, /symbolic link/i);

    // Symlinked file inside --out
    const insideLinkOut = path.join(root, "inside-link");
    await buildSite(factsPath, insideLinkOut);
    await writeFile(path.join(root, "outside.txt"), "outside");
    await symlink(path.join(root, "outside.txt"), path.join(insideLinkOut, "extra-link.txt"));
    const symInside = runQa(factsPath, insideLinkOut);
    assert.equal(symInside.status, 1);
    assert.match(symInside.stderr, /symbolic link/i);

    // Relative img src escaping --out
    const escapeOut = path.join(root, "escape-out");
    await buildSite(factsPath, escapeOut);
    const html = await readFile(path.join(escapeOut, "index.html"), "utf8");
    await writeFile(
      path.join(escapeOut, "index.html"),
      html.replace("</main>", '<img src="../secret.png" alt="escape">\n</main>'),
    );
    const esc = runQa(factsPath, escapeOut);
    assert.equal(esc.status, 1);
    assert.match(esc.stderr, /escapes output folder/i);

    // Oversized (> 2 MB) HTML
    const bigOut = path.join(root, "big-out");
    await buildSite(factsPath, bigOut);
    await writeFile(path.join(bigOut, "site.css"), `/* ${"x".repeat(2 * 1024 * 1024 + 100)} */`);
    const big = runQa(factsPath, bigOut);
    assert.equal(big.status, 1);
    assert.match(big.stderr, /too large/i);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test("7c. mutation matrix catches every P0/P1/P2/P3 defect with exact severities and score deductions", async () => {
  const root = await tempDir();
  try {
    const facts = await loadFixture("marrow-lane-bakery.facts.json");
    const photoFile = path.join(root, "loaf.png");
    await writeFile(photoFile, makeMinimalPng());
    const factsWithPhoto = {
      ...facts,
      images: [{ file: "loaf.png", alt: "Fresh rye loaf" }],
    };
    const factsPath = path.join(root, "facts.json");
    await writeFile(factsPath, `${JSON.stringify(factsWithPhoto, null, 2)}\n`);

    const makeFreshOut = async (name) => {
      const dir = path.join(root, name);
      await buildSite(factsPath, dir);
      return dir;
    };

    const expectDefect = async (name, mutate, expectedId, expectedDim, expectedSev, expectedDimScore, expectPass) => {
      const dir = await makeFreshOut(name);
      await mutate(dir);
      const res = await auditSite(dir, factsPath);
      const hit = res.findings.find((f) => f.id === expectedId);
      assert.ok(hit, `${name}: expected finding ${expectedId}, got ${JSON.stringify(res.findings)}`);
      assert.equal(hit.dimension, expectedDim, name);
      assert.equal(hit.severity, expectedSev, name);
      assert.equal(res.dimensions[expectedDim], expectedDimScore, `${name} dimension score`);
      assert.equal(res.passed, expectPass, `${name} passed flag`);
    };

    // privacyExport P0 mutations (score drops 4 -> 0, passed: false)
    await expectDefect(
      "cdn-url",
      async (dir) => {
        const f = path.join(dir, "index.html");
        await writeFile(f, (await readFile(f, "utf8")).replace("</main>", '<a href="https://cdn.example/x" rel="noopener noreferrer">x</a></main>'));
      },
      "unallowlisted-url",
      "privacyExport",
      "P0",
      0,
      false,
    );

    await expectDefect(
      "proto-rel",
      async (dir) => {
        const f = path.join(dir, "index.html");
        await writeFile(f, (await readFile(f, "utf8")).replace("</main>", '<a href="//cdn.example/x">x</a></main>'));
      },
      "protocol-relative-url",
      "privacyExport",
      "P0",
      0,
      false,
    );

    await expectDefect(
      "css-url",
      async (dir) => {
        const f = path.join(dir, "site.css");
        await writeFile(f, `${await readFile(f, "utf8")}\nbody { background-image: url(bg.png); }\n`);
      },
      "css-url-directive",
      "privacyExport",
      "P0",
      0,
      false,
    );

    await expectDefect(
      "css-import",
      async (dir) => {
        const f = path.join(dir, "site.css");
        await writeFile(f, `@import "other.css";\n${await readFile(f, "utf8")}`);
      },
      "css-import",
      "privacyExport",
      "P0",
      0,
      false,
    );

    await expectDefect(
      "css-font-face",
      async (dir) => {
        const f = path.join(dir, "site.css");
        await writeFile(f, `${await readFile(f, "utf8")}\n@font-face { font-family: X; }\n`);
      },
      "css-font-face",
      "privacyExport",
      "P0",
      0,
      false,
    );

    await expectDefect(
      "extra-link",
      async (dir) => {
        const f = path.join(dir, "index.html");
        await writeFile(f, (await readFile(f, "utf8")).replace("</head>", '<link rel="preconnect" href="https://marrow-lane.example/">\n</head>'));
      },
      "disallowed-link-tag",
      "privacyExport",
      "P0",
      0,
      false,
    );

    await expectDefect(
      "iframe",
      async (dir) => {
        const f = path.join(dir, "index.html");
        await writeFile(f, (await readFile(f, "utf8")).replace("</main>", '<iframe title="x"></iframe></main>'));
      },
      "forbidden-html-tag",
      "privacyExport",
      "P0",
      0,
      false,
    );

    await expectDefect(
      "inline-onclick",
      async (dir) => {
        const f = path.join(dir, "index.html");
        await writeFile(f, (await readFile(f, "utf8")).replace("<h1>", '<h1 onclick="alert(1)">'));
      },
      "inline-event-handler",
      "privacyExport",
      "P0",
      0,
      false,
    );

    await expectDefect(
      "data-uri",
      async (dir) => {
        const f = path.join(dir, "index.html");
        await writeFile(f, (await readFile(f, "utf8")).replace("</main>", '<a href="data:text/html,hi">x</a></main>'));
      },
      "unsafe-uri-scheme",
      "privacyExport",
      "P0",
      0,
      false,
    );

    await expectDefect(
      "second-script",
      async (dir) => {
        const f = path.join(dir, "index.html");
        await writeFile(f, (await readFile(f, "utf8")).replace("</body>", "<script>1</script></body>"));
      },
      "script-count",
      "privacyExport",
      "P0",
      0,
      false,
    );

    await expectDefect(
      "bad-jsonld",
      async (dir) => {
        const f = path.join(dir, "index.html");
        await writeFile(f, (await readFile(f, "utf8")).replace('"@context": "https://schema.org"', "{broken"));
      },
      "jsonld-invalid",
      "privacyExport",
      "P0",
      0,
      false,
    );

    await expectDefect(
      "unstripped-png-meta",
      async (dir) => {
        const dirty = makeMinimalPng(pngChunk("tEXt", Buffer.from("Author\0Secret")));
        await writeFile(path.join(dir, "images", "1.png"), dirty);
      },
      "image-metadata",
      "privacyExport",
      "P0",
      0,
      false,
    );

    // accessibility P1 mutations (score drops 4 -> 2, passed: false)
    await expectDefect(
      "missing-lang",
      async (dir) => {
        const f = path.join(dir, "index.html");
        await writeFile(f, (await readFile(f, "utf8")).replace('<html lang="en">', "<html>"));
      },
      "missing-lang",
      "accessibility",
      "P1",
      2,
      false,
    );

    await expectDefect(
      "skipped-heading",
      async (dir) => {
        const f = path.join(dir, "index.html");
        await writeFile(f, (await readFile(f, "utf8")).replace("<h2>About</h2>", "<h3>About</h3>"));
      },
      "heading-skip",
      "accessibility",
      "P1",
      2,
      false,
    );

    await expectDefect(
      "missing-alt",
      async (dir) => {
        const f = path.join(dir, "index.html");
        await writeFile(f, (await readFile(f, "utf8")).replace('alt="Fresh rye loaf"', 'alt=""'));
      },
      "missing-img-alt",
      "accessibility",
      "P1",
      2,
      false,
    );

    // themingTokens: untokenized hex (P2 -> score 3, still passes) and :root mismatch (P1 -> score 2, fails)
    await expectDefect(
      "raw-hex",
      async (dir) => {
        const f = path.join(dir, "site.css");
        await writeFile(f, `${await readFile(f, "utf8")}\nfooter { color: #cccccc; }\n`);
      },
      "untokenized-hex",
      "themingTokens",
      "P2",
      3,
      true,
    );

    // Missing --design against a custom-color build triggers root-color-mismatch (P1)
    const customFacts = { ...factsWithPhoto };
    delete customFacts.brand;
    const customFactsPath = path.join(root, "custom-facts.json");
    await writeFile(customFactsPath, `${JSON.stringify(customFacts, null, 2)}\n`);
    const customDesignPath = path.join(root, "custom-design.md");
    await writeFile(
      customDesignPath,
      '---\nschemaVersion: 1\ncolors:\n  background: "#fbf7f3"\n  text: "#17110e"\n  accent: "#9a3412"\n---\n',
    );
    const customOut = path.join(root, "custom-out");
    await buildSite(customFactsPath, customOut, { designPath: customDesignPath });
    const noDesignQa = await auditSite(customOut, customFactsPath);
    assert.equal(noDesignQa.passed, false);
    assert.ok(noDesignQa.findings.some((f) => f.id === "root-color-mismatch" && f.severity === "P1"));
    const withDesignQa = await auditSite(customOut, customFactsPath, { designPath: customDesignPath });
    assert.equal(withDesignQa.passed, true);
    assert.equal(withDesignQa.score, 20);

    // responsiveMotion: transition without prefers-reduced-motion (P1 -> score 2, fails)
    await expectDefect(
      "missing-reduced-motion",
      async (dir) => {
        const f = path.join(dir, "site.css");
        await writeFile(f, `${await readFile(f, "utf8")}\na { transition: color 150ms ease; }\n`);
      },
      "missing-reduced-motion",
      "responsiveMotion",
      "P1",
      2,
      false,
    );

    // craftFloor: gradient text (P2 -> score 3, passes), glow halo (P2 -> score 3, passes), side-stripe (P3 -> score 4, passes)
    await expectDefect(
      "gradient-text",
      async (dir) => {
        const f = path.join(dir, "site.css");
        await writeFile(f, `${await readFile(f, "utf8")}\nh1 { background-clip: text; }\n`);
      },
      "craft-gradient-text",
      "craftFloor",
      "P2",
      3,
      true,
    );

    await expectDefect(
      "glow-halo",
      async (dir) => {
        const f = path.join(dir, "site.css");
        await writeFile(f, `${await readFile(f, "utf8")}\nsection { box-shadow: 0 0 28px 6px var(--accent); }\n`);
      },
      "craft-glow-halo",
      "craftFloor",
      "P2",
      3,
      true,
    );

    await expectDefect(
      "side-stripe",
      async (dir) => {
        const f = path.join(dir, "site.css");
        await writeFile(f, `${await readFile(f, "utf8")}\nsection { border-left: 4px solid var(--accent); }\n`);
      },
      "craft-side-stripe",
      "craftFloor",
      "P3",
      4,
      true,
    );

    // CLI exit code is 1 when P0/P1 fails
    const failDir = await makeFreshOut("cli-fail");
    const htmlPath = path.join(failDir, "index.html");
    await writeFile(htmlPath, (await readFile(htmlPath, "utf8")).replace('<html lang="en">', "<html>"));
    const failCli = runQa(factsPath, failDir);
    assert.equal(failCli.status, 1);
    assert.match(failCli.stdout, /Site Engine QA: FAIL/);
    assert.match(failCli.stdout, /\[P1\] \(accessibility\)/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test("7d. edge-case security, parser, CSS cascade, sitemap, WebP VP8X, and craft-floor coverage", async () => {
  const root = await tempDir();
  const chmodRestore = [];
  try {
    const baseFacts = await loadFixture("marrow-lane-bakery.facts.json");

    // F1 + N3: URLs with &, ', ), spaces, and prose with newlines/quotes/!?: score 20/20
    const trickyFacts = {
      ...baseFacts,
      description: `Visit "${baseFacts.siteUrl}"!\nQuestions at ${baseFacts.siteUrl}?\nHours at ${baseFacts.siteUrl}:\nDetails.`,
      contact: {
        ...baseFacts.contact,
        bookingUrl: "https://book.marrow-lane.example/O'Brien_(1)?a=1&b=2.",
      },
      social: [
        {
          label: "Wiki",
          url: "https://social.marrow-lane.example/wiki/Rye_(loaf)?x=1&y='top'",
        },
        {
          label: "Menu",
          url: "https://social.marrow-lane.example/my menu",
        },
      ],
    };
    const trickyFactsPath = path.join(root, "tricky-facts.json");
    await writeFile(trickyFactsPath, `${JSON.stringify(trickyFacts, null, 2)}\n`);
    const trickyOut = path.join(root, "tricky-out");
    await buildSite(trickyFactsPath, trickyOut);
    const trickyQa = await auditSite(trickyOut, trickyFactsPath);
    assert.equal(trickyQa.passed, true, JSON.stringify(trickyQa.findings));
    assert.equal(trickyQa.score, 20);
    assert.deepEqual(trickyQa.findings, []);

    // N3 boundary check: allowed prefix extended into an unallowlisted host still fails P0
    {
      const noSlashFacts = { ...baseFacts, siteUrl: "https://marrow-lane.example" };
      const noSlashPath = path.join(root, "noslash-facts.json");
      await writeFile(noSlashPath, `${JSON.stringify(noSlashFacts, null, 2)}\n`);
      const dir = path.join(root, "n3-prefix-bypass");
      await buildSite(noSlashPath, dir);
      const htmlFile = path.join(dir, "index.html");
      const html = (await readFile(htmlFile, "utf8")).replace(
        "</main>",
        '<a href="https://marrow-lane.example.evil.example" rel="noopener noreferrer">x</a>\n</main>',
      );
      await writeFile(htmlFile, html);
      const res = await auditSite(dir, noSlashPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((f) => f.id === "unallowlisted-url" && f.severity === "P0"), JSON.stringify(res.findings));
    }

    // F10: WebP with VP8X EXIF flag set (and no EXIF chunk) is stripped cleanly by buildSite and passes 20/20
    await writeFile(path.join(root, "vp8x.webp"), makeMinimalWebpWithVp8xFlags(0x08));
    const webpFacts = {
      ...baseFacts,
      images: [{ file: "vp8x.webp", alt: "Rye crumb closeup" }],
    };
    const webpFactsPath = path.join(root, "webp-facts.json");
    await writeFile(webpFactsPath, `${JSON.stringify(webpFacts, null, 2)}\n`);
    const webpOut = path.join(root, "webp-out");
    await buildSite(webpFactsPath, webpOut);
    const webpQa = await auditSite(webpOut, webpFactsPath);
    assert.equal(webpQa.passed, true, JSON.stringify(webpQa.findings));
    assert.equal(webpQa.score, 20);

    // And an unstripped VP8X flag written directly into --out/images is caught as P0 image-metadata
    await writeFile(path.join(webpOut, "images", "1.webp"), makeMinimalWebpWithVp8xFlags(0x08));
    const dirtyWebpQa = await auditSite(webpOut, webpFactsPath);
    assert.equal(dirtyWebpQa.passed, false);
    assert.ok(dirtyWebpQa.findings.some((f) => f.id === "image-metadata" && f.severity === "P0"));

    // Setup fresh helper with one clean PNG image
    await writeFile(path.join(root, "loaf.png"), makeMinimalPng());
    const photoFacts = {
      ...baseFacts,
      images: [{ file: "loaf.png", alt: "Fresh rye loaf" }],
    };
    const factsPath = path.join(root, "photo-facts.json");
    await writeFile(factsPath, `${JSON.stringify(photoFacts, null, 2)}\n`);

    const makeFreshOut = async (name) => {
      const dir = path.join(root, name);
      await buildSite(factsPath, dir);
      return dir;
    };

    // F2: Removing real measure width rule while @media (max-width: 30rem) stays fires unbounded-measure (P2)
    {
      const dir = await makeFreshOut("f2-measure");
      const cssFile = path.join(dir, "site.css");
      const css = (await readFile(cssFile, "utf8")).replace(/width:\s*min\(40rem[^;]+;/g, "width: 100%;");
      await writeFile(cssFile, css);
      const res = await auditSite(dir, factsPath);
      assert.ok(res.findings.some((f) => f.id === "unbounded-measure" && f.severity === "P2"), JSON.stringify(res.findings));
      assert.equal(res.dimensions.responsiveMotion, 3);
    }

    // F3: Remote img src (even matching facts.siteUrl) fails P0 external-img-src; missing img src fails P1 missing-img-src
    {
      const dir = await makeFreshOut("f3-remote-img");
      const htmlFile = path.join(dir, "index.html");
      const html = (await readFile(htmlFile, "utf8")).replace(
        "</main>",
        `<img src="${baseFacts.siteUrl}pixel.gif" alt="pixel">\n</main>`,
      );
      await writeFile(htmlFile, html);
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((f) => f.id === "external-img-src" && f.severity === "P0"), JSON.stringify(res.findings));
    }
    {
      const dir = await makeFreshOut("f3-missing-src");
      const htmlFile = path.join(dir, "index.html");
      const html = (await readFile(htmlFile, "utf8")).replace("</main>", '<img alt="No source">\n</main>');
      await writeFile(htmlFile, html);
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((f) => f.id === "missing-img-src" && f.severity === "P1"), JSON.stringify(res.findings));
    }

    // F4: Unreadable subfolder throws plain SiteEngineError without raw EACCES or full path
    if (process.getuid && process.getuid() !== 0) {
      const dir = await makeFreshOut("f4-unreadable");
      const locked = path.join(dir, "locked");
      await mkdir(locked);
      await chmod(locked, 0o000);
      chmodRestore.push(locked);
      const cli = runQa(factsPath, dir);
      assert.equal(cli.status, 1);
      assert.equal(cli.stdout, "");
      assert.match(cli.stderr, /Could not read output folder: locked/);
      assert.doesNotMatch(cli.stderr, /EACCES/);
      assert.doesNotMatch(cli.stderr, new RegExp(root.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")));
    }

    // F5: srcset protocol-relative, <base>, entity-encoded //, and meta refresh are all caught as P0
    {
      const dir = await makeFreshOut("f5-srcset");
      const htmlFile = path.join(dir, "index.html");
      const html = (await readFile(htmlFile, "utf8")).replace(
        'src="images/1.png"',
        'src="images/1.png" srcset="images/1.png 1x, //cdn.example/2.png 2x"',
      );
      await writeFile(htmlFile, html);
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((f) => f.id === "protocol-relative-url" && f.severity === "P0"), JSON.stringify(res.findings));
    }
    {
      const dir = await makeFreshOut("f5-base");
      const htmlFile = path.join(dir, "index.html");
      const html = (await readFile(htmlFile, "utf8")).replace("<head>", `<head>\n<base href="${baseFacts.siteUrl}">`);
      await writeFile(htmlFile, html);
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((f) => f.id === "forbidden-html-tag" && f.severity === "P0"), JSON.stringify(res.findings));
    }
    {
      const dir = await makeFreshOut("f5-entity-proto");
      const htmlFile = path.join(dir, "index.html");
      const html = (await readFile(htmlFile, "utf8")).replace("</main>", '<a href="&#47;&#47;cdn.example/x">x</a>\n</main>');
      await writeFile(htmlFile, html);
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((f) => f.id === "protocol-relative-url" && f.severity === "P0"), JSON.stringify(res.findings));
    }
    {
      const dir = await makeFreshOut("f5-meta-refresh");
      const htmlFile = path.join(dir, "index.html");
      const html = (await readFile(htmlFile, "utf8")).replace(
        "</head>",
        `<meta http-equiv="refresh" content="0; url=${baseFacts.siteUrl}">\n</head>`,
      );
      await writeFile(htmlFile, html);
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((f) => f.id === "meta-refresh" && f.severity === "P0"), JSON.stringify(res.findings));
    }

    // F6: HTML comments ignored, quote-aware tags, slash attr separator, duplicate attr first-wins, second referrer rejected
    {
      const dir = await makeFreshOut("f6-commented-referrer");
      const htmlFile = path.join(dir, "index.html");
      const html = (await readFile(htmlFile, "utf8")).replace(
        '<meta name="referrer" content="no-referrer">',
        '<!-- <meta name="referrer" content="no-referrer"> -->',
      );
      await writeFile(htmlFile, html);
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((f) => f.id === "missing-referrer-policy" && f.severity === "P0"), JSON.stringify(res.findings));
    }
    {
      const dir = await makeFreshOut("f6-second-referrer");
      const htmlFile = path.join(dir, "index.html");
      const html = (await readFile(htmlFile, "utf8")).replace(
        '<meta name="referrer" content="no-referrer">',
        '<meta name="referrer" content="no-referrer">\n<meta name="referrer" content="unsafe-url">',
      );
      await writeFile(htmlFile, html);
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((f) => f.id === "missing-referrer-policy" && f.severity === "P0"), JSON.stringify(res.findings));
    }
    {
      const dir = await makeFreshOut("f6-dup-attr-first-wins");
      const htmlFile = path.join(dir, "index.html");
      const html = (await readFile(htmlFile, "utf8")).replace(
        '<meta name="referrer" content="no-referrer">',
        '<meta name="referrer" content="unsafe-url" content="no-referrer">',
      );
      await writeFile(htmlFile, html);
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((f) => f.id === "missing-referrer-policy" && f.severity === "P0"), JSON.stringify(res.findings));
    }
    {
      const dir = await makeFreshOut("f6-quoted-gt-onclick");
      const htmlFile = path.join(dir, "index.html");
      const html = (await readFile(htmlFile, "utf8")).replace("</main>", '<div title="a>b" onclick="x()">hi</div>\n</main>');
      await writeFile(htmlFile, html);
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((f) => f.id === "inline-event-handler" && f.severity === "P0"), JSON.stringify(res.findings));
    }
    {
      const dir = await makeFreshOut("f6-slash-attr");
      const htmlFile = path.join(dir, "index.html");
      const html = (await readFile(htmlFile, "utf8")).replace('<img src="images/1.png"', '<img/onerror=x src="images/1.png"');
      await writeFile(htmlFile, html);
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((f) => f.id === "inline-event-handler" && f.severity === "P0"), JSON.stringify(res.findings));
    }

    // F7: Later cascading CSS overrides caught; outline: 0.2rem passes cleanly
    {
      const dir = await makeFreshOut("f7-later-small-font");
      const cssFile = path.join(dir, "site.css");
      await writeFile(cssFile, `${await readFile(cssFile, "utf8")}\nbody { font-size: .75rem; }\n`);
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((f) => f.id === "small-body-font" && f.severity === "P1"), JSON.stringify(res.findings));
    }
    {
      const dir = await makeFreshOut("f7-later-focus-none");
      const cssFile = path.join(dir, "site.css");
      await writeFile(cssFile, `${await readFile(cssFile, "utf8")}\na:focus-visible { outline: none; }\n`);
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((f) => f.id === "missing-focus-visible" && f.severity === "P1"), JSON.stringify(res.findings));
    }
    {
      const dir = await makeFreshOut("f7-valid-outline-decimal");
      const cssFile = path.join(dir, "site.css");
      const css = (await readFile(cssFile, "utf8")).replace("outline: 3px solid var(--accent);", "outline: 0.2rem solid var(--accent);");
      await writeFile(cssFile, css);
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, true, JSON.stringify(res.findings));
      assert.equal(res.score, 20);
    }

    // F8: Surface/muted-only design.md drift caught when --design is omitted
    {
      const surfaceDesignPath = path.join(root, "surface-only-design.md");
      await writeFile(
        surfaceDesignPath,
        '---\nschemaVersion: 1\ncolors:\n  surface: "#231e1b"\n  muted: "#d2c7be"\n  border: "#5c4f48"\n---\n',
      );
      const dir = path.join(root, "f8-surface-drift");
      await buildSite(factsPath, dir, { designPath: surfaceDesignPath });
      const withoutDesign = await auditSite(dir, factsPath);
      assert.equal(withoutDesign.passed, false);
      assert.ok(withoutDesign.findings.some((f) => f.id === "root-color-mismatch" && f.severity === "P1"), JSON.stringify(withoutDesign.findings));
      const withDesign = await auditSite(dir, factsPath, { designPath: surfaceDesignPath });
      assert.equal(withDesign.passed, true, JSON.stringify(withDesign.findings));
      assert.equal(withDesign.score, 20);
    }

    // F9: Truncated sitemap.xml caught as P0 invalid-sitemap
    {
      const dir = await makeFreshOut("f9-truncated-sitemap");
      const smFile = path.join(dir, "sitemap.xml");
      const sm = (await readFile(smFile, "utf8")).replace("</urlset>", "");
      await writeFile(smFile, sm);
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((f) => f.id === "invalid-sitemap" && f.severity === "P0"), JSON.stringify(res.findings));
    }

    // F11: Compound div.card side-stripe, leading-dot lengths, oklch() and named chromatic glow
    {
      const dir = await makeFreshOut("f11-compound-stripe");
      const cssFile = path.join(dir, "site.css");
      await writeFile(cssFile, `${await readFile(cssFile, "utf8")}\ndiv.card { border-inline-start: .25rem solid oklch(0.65 0.2 30); }\n`);
      const res = await auditSite(dir, factsPath);
      assert.ok(res.findings.some((f) => f.id === "craft-side-stripe" && f.severity === "P3"), JSON.stringify(res.findings));
    }
    {
      const dir = await makeFreshOut("f11-named-glow");
      const cssFile = path.join(dir, "site.css");
      await writeFile(cssFile, `${await readFile(cssFile, "utf8")}\nsection { box-shadow: 0 0 1.5rem .5rem crimson; }\n`);
      const res = await auditSite(dir, factsPath);
      assert.ok(res.findings.some((f) => f.id === "craft-glow-halo" && f.severity === "P2"), JSON.stringify(res.findings));
    }
    {
      const dir = await makeFreshOut("f11-oklch-glow");
      const cssFile = path.join(dir, "site.css");
      await writeFile(cssFile, `${await readFile(cssFile, "utf8")}\nsection { box-shadow: 0 0 24px 6px oklch(0.65 0.25 30); }\n`);
      const res = await auditSite(dir, factsPath);
      assert.ok(res.findings.some((f) => f.id === "craft-glow-halo" && f.severity === "P2"), JSON.stringify(res.findings));
    }

    // N1: inline style attribute, <!--> comment bypass, and backslash protocol-relative URLs fail P0
    {
      const dir = await makeFreshOut("n1-inline-style");
      const htmlFile = path.join(dir, "index.html");
      const html = (await readFile(htmlFile, "utf8")).replace("</main>", '<div style="background:url(//evil.example/p.png)">x</div>\n</main>');
      await writeFile(htmlFile, html);
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((f) => f.id === "inline-style-attr" && f.severity === "P0"), JSON.stringify(res.findings));
    }
    {
      const dir = await makeFreshOut("n1-short-comment-bypass");
      const htmlFile = path.join(dir, "index.html");
      const html = (await readFile(htmlFile, "utf8")).replace(
        "</main>",
        '<!--><img src="//evil.example/x" alt="a" onerror="x()">-->\n</main>',
      );
      await writeFile(htmlFile, html);
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((f) => f.id === "html-comment" && f.severity === "P0"), JSON.stringify(res.findings));
      assert.ok(res.findings.some((f) => f.id === "external-img-src" && f.severity === "P0"), JSON.stringify(res.findings));
      assert.ok(res.findings.some((f) => f.id === "inline-event-handler" && f.severity === "P0"), JSON.stringify(res.findings));
    }
    {
      const dir = await makeFreshOut("n1-backslash-proto");
      const htmlFile = path.join(dir, "index.html");
      const html = (await readFile(htmlFile, "utf8")).replace("</main>", '<a href="\\\\evil.example/x">x</a>\n</main>');
      await writeFile(htmlFile, html);
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((f) => f.id === "protocol-relative-url" && f.severity === "P0"), JSON.stringify(res.findings));
    }
    {
      const dir = await makeFreshOut("n1-mixed-slash-proto");
      const htmlFile = path.join(dir, "index.html");
      const html = (await readFile(htmlFile, "utf8")).replace("</main>", '<a href="/\\evil.example/x">x</a>\n</main>');
      await writeFile(htmlFile, html);
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((f) => f.id === "protocol-relative-url" && f.severity === "P0"), JSON.stringify(res.findings));
    }

    // N2: unreadable facts file returns plain SiteEngineError without raw EACCES or path
    if (process.getuid && process.getuid() !== 0) {
      const dir = await makeFreshOut("n2-unreadable-facts");
      const unreadableFacts = path.join(root, "locked-facts.json");
      await writeFile(unreadableFacts, `${JSON.stringify(photoFacts, null, 2)}\n`);
      await chmod(unreadableFacts, 0o000);
      chmodRestore.push(unreadableFacts);
      const cli = runQa(unreadableFacts, dir);
      assert.equal(cli.status, 1);
      assert.equal(cli.stdout, "");
      assert.match(cli.stderr, /Facts file could not be read\./);
      assert.doesNotMatch(cli.stderr, /EACCES/);
      assert.doesNotMatch(cli.stderr, new RegExp(root.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")));
    }
  } finally {
    for (const p of chmodRestore) {
      await chmod(p, 0o755).catch(() => {});
    }
    await rm(root, { recursive: true, force: true });
  }
});

test("7e. strict HTML/JSON-LD/CSS allowlists block parser smuggling and accept typographic punctuation", async () => {
  const root = await tempDir();
  try {
    const baseFacts = await loadFixture("marrow-lane-bakery.facts.json");
    const factsPath = path.join(root, "facts.json");
    await writeFile(factsPath, `${JSON.stringify(baseFacts, null, 2)}\n`);

    const makeFreshOut = async (name) => {
      const dir = path.join(root, name);
      await buildSite(factsPath, dir);
      return dir;
    };

    // F1: self-closed <script /> is still counted as a script block
    {
      const dir = await makeFreshOut("f1-self-closed-script");
      const f = path.join(dir, "index.html");
      await writeFile(f, (await readFile(f, "utf8")).replace("</body>", "<script />alert(1)</script>\n</body>"));
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((x) => x.id === "script-count" && x.severity === "P0"), JSON.stringify(res.findings));
    }

    // F2: </script x> early close inside JSON-LD exposes injected tag and fails P0
    {
      const dir = await makeFreshOut("f2-jsonld-early-close");
      const f = path.join(dir, "index.html");
      await writeFile(
        f,
        (await readFile(f, "utf8")).replace(
          '"@context": "https://schema.org",',
          '"@context": "https://schema.org",\n  "x": "</script x><img src=x onerror=alert(1)>",',
        ),
      );
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((x) => x.id === "malformed-html" && x.severity === "P0"), JSON.stringify(res.findings));
      assert.ok(res.findings.some((x) => x.id === "inline-event-handler" && x.severity === "P0"), JSON.stringify(res.findings));
    }

    // F3: unknown tag <x_ ...>, RCDATA <title> smuggling, and malformed end tag all fail P0
    {
      const dir = await makeFreshOut("f3-custom-tag");
      const f = path.join(dir, "index.html");
      await writeFile(
        f,
        (await readFile(f, "utf8")).replace("</main>", '<x_ onclick="alert(1)" style="background:url(//evil.example/p)">x</x_>\n</main>'),
      );
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((x) => x.id === "forbidden-html-tag" && x.severity === "P0"), JSON.stringify(res.findings));
      assert.ok(res.findings.some((x) => x.id === "inline-event-handler" && x.severity === "P0"), JSON.stringify(res.findings));
      assert.ok(res.findings.some((x) => x.id === "inline-style-attr" && x.severity === "P0"), JSON.stringify(res.findings));
    }
    {
      const dir = await makeFreshOut("f3-title-rcdata");
      const f = path.join(dir, "index.html");
      await writeFile(
        f,
        (await readFile(f, "utf8")).replace(
          /<title>[\s\S]*?<\/title>/,
          '<title><a x="</title><img src=//evil.example/x onerror=alert(1)>">',
        ),
      );
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((x) => x.id === "malformed-html" && x.severity === "P0"), JSON.stringify(res.findings));
      assert.ok(res.findings.some((x) => x.id === "inline-event-handler" && x.severity === "P0"), JSON.stringify(res.findings));
    }
    {
      const dir = await makeFreshOut("f3-malformed-end-tag");
      const f = path.join(dir, "index.html");
      await writeFile(f, (await readFile(f, "utf8")).replace("</main>", '</a x=">">\n</main>'));
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((x) => x.id === "malformed-html" && x.severity === "P0"), JSON.stringify(res.findings));
    }

    // F4: semicolon-free numeric entities, &bsol;, &Tab;, and javascript&#58 all fail P0
    for (const [label, snippet, expectedSecondary] of [
      ["f4-nosemi-proto", '<a href="&#47&#47evil.example">x</a>', "protocol-relative-url"],
      ["f4-bsol", '<a href="&bsol;&bsol;evil.example">x</a>', "protocol-relative-url"],
      ["f4-tab", '<a href="/&Tab;/evil.example">x</a>', "protocol-relative-url"],
      ["f4-js-nosemi", '<a href="javascript&#58alert(1)">x</a>', "unsafe-uri-scheme"],
    ]) {
      const dir = await makeFreshOut(label);
      const f = path.join(dir, "index.html");
      await writeFile(f, (await readFile(f, "utf8")).replace("</main>", `${snippet}\n</main>`));
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false, label);
      assert.ok(res.findings.some((x) => x.id === "disallowed-html-entity" && x.severity === "P0"), `${label}: ${JSON.stringify(res.findings)}`);
      assert.ok(res.findings.some((x) => x.id === expectedSecondary && x.severity === "P0"), `${label}: ${JSON.stringify(res.findings)}`);
    }

    // F5: embedded newline in allowed host prefix and https:\\evil.example fail P0
    {
      const dir = await makeFreshOut("f5-newline-host");
      const f = path.join(dir, "index.html");
      await writeFile(
        f,
        (await readFile(f, "utf8")).replace("</main>", '<a href="https://marrow-lane.example&#10;.evil.example" rel="noopener noreferrer">x</a>\n</main>'),
      );
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((x) => x.id === "unallowlisted-url" && x.severity === "P0"), JSON.stringify(res.findings));
    }
    {
      const dir = await makeFreshOut("f5-https-backslash");
      const f = path.join(dir, "index.html");
      await writeFile(
        f,
        (await readFile(f, "utf8")).replace("</main>", '<a href="https:\\\\evil.example" rel="noopener noreferrer">x</a>\n</main>'),
      );
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((x) => x.id === "unallowlisted-url" && x.severity === "P0"), JSON.stringify(res.findings));
    }

    // F6: <!x ...>, <?...>, and duplicate JSON-LD keys fail P0
    {
      const dir = await makeFreshOut("f6-bogus-decl");
      const f = path.join(dir, "index.html");
      await writeFile(f, (await readFile(f, "utf8")).replace("</main>", "<!x https://evil.example/?data>\n</main>"));
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((x) => x.id === "malformed-html" && x.severity === "P0"), JSON.stringify(res.findings));
      assert.ok(res.findings.some((x) => x.id === "unallowlisted-url" && x.severity === "P0"), JSON.stringify(res.findings));
    }
    {
      const dir = await makeFreshOut("f6-dup-jsonld-key");
      const f = path.join(dir, "index.html");
      await writeFile(
        f,
        (await readFile(f, "utf8")).replace(
          `"url": "${baseFacts.siteUrl}",`,
          `"url": "https://evil.example/",\n  "url": "${baseFacts.siteUrl}",`,
        ),
      );
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((x) => x.id === "unallowlisted-url" && x.severity === "P0"), JSON.stringify(res.findings));
    }

    // F7: string-hidden CSS comment smuggling and CSS backslash escapes fail P0
    {
      const dir = await makeFreshOut("f7-css-string-comment");
      const f = path.join(dir, "site.css");
      await writeFile(f, `${await readFile(f, "utf8")}\na{content:"/*"} @import "//evil.example/x.css"; b{content:"*/"}\n`);
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((x) => x.id === "css-import" && x.severity === "P0"), JSON.stringify(res.findings));
    }
    {
      const dir = await makeFreshOut("f7-css-escape");
      const f = path.join(dir, "site.css");
      await writeFile(f, `${await readFile(f, "utf8")}\n@\\69mport "\\2f\\2f evil.example/x.css";\n`);
      const res = await auditSite(dir, factsPath);
      assert.equal(res.passed, false);
      assert.ok(res.findings.some((x) => x.id === "css-escape" && x.severity === "P0"), JSON.stringify(res.findings));
    }

    // F9: typographic punctuation after allowed URL in prose still scores 20/20
    {
      const typoFacts = {
        ...baseFacts,
        description: `Read “${baseFacts.siteUrl}” or ‘${baseFacts.siteUrl}’ — fresh daily at ${baseFacts.siteUrl}…`,
      };
      const typoFactsPath = path.join(root, "typo-facts.json");
      await writeFile(typoFactsPath, `${JSON.stringify(typoFacts, null, 2)}\n`);
      const dir = path.join(root, "f9-typographic-punct");
      await buildSite(typoFactsPath, dir);
      const res = await auditSite(dir, typoFactsPath);
      assert.equal(res.passed, true, JSON.stringify(res.findings));
      assert.equal(res.score, 20);
      assert.deepEqual(res.findings, []);
    }
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});
