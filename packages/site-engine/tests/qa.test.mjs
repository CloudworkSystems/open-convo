import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdir, mkdtemp, readFile, readdir, rm, stat, symlink, writeFile } from "node:fs/promises";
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
