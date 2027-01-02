import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync } from "node:fs";
import { mkdir, mkdtemp, readFile, readdir, rm, symlink, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import { assertContrast, assertDesignContrast } from "../src/contrast.mjs";
import { diffFacts } from "../src/diff.mjs";

const BUILD_CLI = fileURLToPath(new URL("../src/build.mjs", import.meta.url));
const DIFF_CLI = fileURLToPath(new URL("../src/diff.mjs", import.meta.url));
const FIXTURES = fileURLToPath(new URL("../fixtures/", import.meta.url));

function runBuild(facts, out, design = null) {
  const args = [BUILD_CLI, "--facts", facts, "--out", out];
  if (design) args.push("--design", design);
  return spawnSync(process.execPath, args, { encoding: "utf8" });
}

function runDiff(oldFacts, newFacts, options = {}) {
  const args = [DIFF_CLI, "--old", oldFacts, "--new", newFacts];
  if (options.oldDesign) args.push("--old-design", options.oldDesign);
  if (options.newDesign) args.push("--new-design", options.newDesign);
  if (options.json) args.push("--json");
  return spawnSync(process.execPath, args, { encoding: "utf8" });
}

async function tempDir() {
  return mkdtemp(path.join(os.tmpdir(), "site-engine-design-"));
}

async function loadFixture(name) {
  return JSON.parse(await readFile(path.join(FIXTURES, name), "utf8"));
}

async function writeJson(dir, obj, name = "facts.json") {
  const file = path.join(dir, name);
  await writeFile(file, `${JSON.stringify(obj, null, 2)}\n`);
  return file;
}

async function writeDesign(dir, content, name = "design.md") {
  const file = path.join(dir, name);
  await writeFile(file, content, "utf8");
  return file;
}

async function hashTree(dir) {
  const entries = (await readdir(dir, { recursive: true })).sort();
  const hashes = {};
  for (const rel of entries) {
    const full = path.join(dir, rel);
    try {
      const buf = await readFile(full);
      hashes[rel] = createHash("sha256").update(buf).digest("hex");
    } catch {
      // directory entry
    }
  }
  return hashes;
}

test("1. omitting --design keeps Marrow Lane Bakery and Northglass Tutoring byte-identical and bare <body>", async () => {
  const root = await tempDir();
  try {
    for (const fixture of ["marrow-lane-bakery.facts.json", "northglass-tutoring.facts.json"]) {
      const factsPath = path.join(FIXTURES, fixture);
      const outA = path.join(root, `${fixture}-a`);
      const outB = path.join(root, `${fixture}-b`);
      const first = runBuild(factsPath, outA);
      const second = runBuild(factsPath, outB);
      assert.equal(first.status, 0, first.stderr);
      assert.equal(second.status, 0, second.stderr);
      assert.deepEqual(await hashTree(outA), await hashTree(outB));
      const html = await readFile(path.join(outA, "index.html"), "utf8");
      assert.ok(html.includes("\n<body>\n"), "default build keeps bare <body>");
      const css = await readFile(path.join(outA, "site.css"), "utf8");
      assert.ok(css.includes("width: min(40rem, calc(100% - 2rem));"));
    }
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test("2. distinct layout variants (editorial-column, banded, cards), determinism, and facts.brand precedence", async () => {
  const root = await tempDir();
  try {
    const facts = await loadFixture("marrow-lane-bakery.facts.json");
    // Remove facts.brand for one check, keep facts.brand override for precedence check.
    const factsNoBrand = { ...facts };
    delete factsNoBrand.brand;
    const factsNoBrandPath = await writeJson(root, factsNoBrand, "no-brand.facts.json");
    const factsWithBrandPath = await writeJson(
      root,
      { ...factsNoBrand, brand: { background: "#141115", text: "#f6f2f0", accent: "#f59e0b" } },
      "with-brand.facts.json",
    );

    const makeDesign = (variant, extra = "") => `---
schemaVersion: 1
colors:
  background: "#161311"
  surface: "#231e1b"
  text: "#f8f4ef"
  muted: "#c8bfb6"
  accent: "#f37a4a"
  border: "#5c4f48"
typography:
  stack: editorial-mixed
  baseSizeRem: 1.125
  lineHeight: 1.65
  measureCh: 68
  displayMaxRem: 3.5
  headingTrackingEm: -0.02
spacing:
  sectionGapRem: 2.5
layout:
  variant: ${variant}
  headerAlign: center
elevation:
  style: hairline
${extra}---

# Design Notes
## Overview
Warm bakery layout.
`;

    const outputs = {};
    for (const variant of ["editorial-column", "banded", "cards"]) {
      const designPath = await writeDesign(root, makeDesign(variant), `${variant}.md`);
      const out1 = path.join(root, `out-${variant}-1`);
      const out2 = path.join(root, `out-${variant}-2`);
      const r1 = runBuild(factsNoBrandPath, out1, designPath);
      const r2 = runBuild(factsNoBrandPath, out2, designPath);
      assert.equal(r1.status, 0, r1.stderr);
      assert.equal(r2.status, 0, r2.stderr);
      assert.deepEqual(await hashTree(out1), await hashTree(out2));

      const html = await readFile(path.join(out1, "index.html"), "utf8");
      const css = await readFile(path.join(out1, "site.css"), "utf8");
      assert.ok(html.includes(`<body data-layout="${variant}">`));
      outputs[variant] = { html, css };
    }

    // All three variants produce distinct HTML and CSS.
    assert.notEqual(outputs["editorial-column"].html, outputs.banded.html);
    assert.notEqual(outputs["editorial-column"].css, outputs.banded.css);
    assert.notEqual(outputs["editorial-column"].css, outputs.cards.css);
    assert.notEqual(outputs.banded.css, outputs.cards.css);
    assert.ok(outputs.banded.html.includes('<div class="band-inner">'));
    assert.ok(outputs.banded.css.includes("main > section:nth-of-type(even)"));
    assert.ok(outputs.banded.css.includes("--se-card-radius: 0px;"));
    assert.ok(outputs.cards.css.includes("border-radius: var(--se-card-radius);"));
    assert.ok(outputs.cards.css.includes("--se-card-radius: 12px;"));
    assert.ok(outputs.cards.css.includes("border: 1px solid var(--se-border);"));

    // facts.brand overrides design.md primary colors.
    const cardsDesign = path.join(root, "cards.md");
    const outOverride = path.join(root, "out-brand-override");
    const rOverride = runBuild(factsWithBrandPath, outOverride, cardsDesign);
    assert.equal(rOverride.status, 0, rOverride.stderr);
    const overrideCss = await readFile(path.join(outOverride, "site.css"), "utf8");
    assert.ok(overrideCss.includes("--bg: #141115;"));
    assert.ok(overrideCss.includes("--text: #f6f2f0;"));
    assert.ok(overrideCss.includes("--accent: #f59e0b;"));
    // Explicit surface/muted/border from design.md stay intact.
    assert.ok(overrideCss.includes("--se-surface: #231e1b;"));
    assert.ok(overrideCss.includes("--se-muted: #c8bfb6;"));
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test("3. prose isolation: canary marker in design.md Markdown body never reaches any output file", async () => {
  const root = await tempDir();
  try {
    const factsPath = path.join(FIXTURES, "marrow-lane-bakery.facts.json");
    const canary = "PRIVATE-CANARY-DESIGN-PROSE-7b92f1";
    const designPath = await writeDesign(
      root,
      `---
schemaVersion: 1
layout:
  variant: cards
---

# Overview
This prose mentions ${canary} and private notes that must never appear in HTML or CSS.
## Do's and Don'ts
- **Keep private:** ${canary}
`,
    );
    const out = path.join(root, "site");
    const result = runBuild(factsPath, out, designPath);
    assert.equal(result.status, 0, result.stderr);

    for (const file of ["index.html", "site.css", "sitemap.xml", "robots.txt", "site-engine.txt"]) {
      const content = await readFile(path.join(out, file), "utf8");
      assert.equal(content.includes(canary), false, `canary leaked into ${file}`);
    }
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test("4. closed-schema, YAML, injection, symlink, size, and inside-out refusals fail before touching --out", async () => {
  const root = await tempDir();
  try {
    const factsPath = path.join(FIXTURES, "marrow-lane-bakery.facts.json");
    const badCases = [
      ["unknown-key", "---\nschemaVersion: 1\ncolors:\n  glow: \"#ffffff\"\n---\n"],
      ["missing-schemaVersion", "---\nlayout:\n  variant: cards\n---\n"],
      ["yaml-anchor", "---\nschemaVersion: 1\ncolors:\n  background: &bg \"#15110f\"\n---\n"],
      ["yaml-alias", "---\nschemaVersion: 1\ncolors:\n  background: *bg\n---\n"],
      ["yaml-merge", "---\nschemaVersion: 1\n<<: *base\n---\n"],
      ["out-of-range", "---\nschemaVersion: 1\ntypography:\n  measureCh: 99\n---\n"],
      ["invalid-hex", "---\nschemaVersion: 1\ncolors:\n  accent: \"coral\"\n---\n"],
      ["http-url", "---\nschemaVersion: 1\nlayout:\n  variant: \"http://cdn.example/a\"\n---\n"],
      ["https-url", "---\nschemaVersion: 1\nlayout:\n  variant: \"https://cdn.example/a\"\n---\n"],
      ["css-url", "---\nschemaVersion: 1\nlayout:\n  variant: \"url(foo.png)\"\n---\n"],
      ["css-import", "---\nschemaVersion: 1\nlayout:\n  variant: \"@import foo\"\n---\n"],
      ["data-uri", "---\nschemaVersion: 1\nlayout:\n  variant: \"data:text/css,a\"\n---\n"],
      ["js-uri", "---\nschemaVersion: 1\nlayout:\n  variant: \"javascript:alert(1)\"\n---\n"],
      ["script-tag", "---\nschemaVersion: 1\nlayout:\n  variant: \"<script>x</script>\"\n---\n"],
      ["raw-css-semi", "---\nschemaVersion: 1\nlayout:\n  variant: \"cards; color: red\"\n---\n"],
      ["duplicate-key", "---\nschemaVersion: 1\nlayout:\n  variant: cards\n  variant: banded\n---\n"],
      ["bad-indent", "---\nschemaVersion: 1\ncolors:\n  background: \"#15110f\"\n   text: \"#f7f2ee\"\n---\n"],
      ["escaped-closing-quote", "---\nschemaVersion: 1\nlayout:\n  variant: \"cards\\\"\n---\n"],
      ["multi-doc", "---\nschemaVersion: 1\n...\n---\n"],
    ];

    for (const [label, body] of badCases) {
      const designPath = await writeDesign(root, body, `${label}.md`);
      const out = path.join(root, `out-${label}`);
      const res = runBuild(factsPath, out, designPath);
      assert.notEqual(res.status, 0, `${label} should fail`);
      assert.equal(existsSync(out), false, `${label} must not create --out`);
    }

    // Symlinked design.md refused
    const realDesign = await writeDesign(root, "---\nschemaVersion: 1\n---\n", "real.md");
    const linkDesign = path.join(root, "link.md");
    await symlink(realDesign, linkDesign);
    const outLink = path.join(root, "out-link");
    const resLink = runBuild(factsPath, outLink, linkDesign);
    assert.notEqual(resLink.status, 0);
    assert.match(resLink.stderr, /symbolic link/i);
    assert.equal(existsSync(outLink), false);

    // Oversized (> 64 KB) design.md refused
    const bigBody = `---\nschemaVersion: 1\n---\n${"a".repeat(65 * 1024)}\n`;
    const bigDesign = await writeDesign(root, bigBody, "big.md");
    const outBig = path.join(root, "out-big");
    const resBig = runBuild(factsPath, outBig, bigDesign);
    assert.notEqual(resBig.status, 0);
    assert.match(resBig.stderr, /too large/i);
    assert.equal(existsSync(outBig), false);

    // design.md inside --out refused
    const outInside = path.join(root, "out-inside");
    await mkdir(outInside, { recursive: true });
    const insideDesign = await writeDesign(outInside, "---\nschemaVersion: 1\n---\n", "design.md");
    const resInside = runBuild(factsPath, outInside, insideDesign);
    assert.notEqual(resInside.status, 0);
    assert.match(resInside.stderr, /cannot contain the design file/i);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test("5. contrast enforcement checks surface and muted pairs (including facts.brand overrides) while assertContrast stays unchanged", async () => {
  // Existing assertContrast remains 2-pair only (ignores extra surface/muted properties).
  assert.doesNotThrow(() =>
    assertContrast({
      background: "#15110f",
      text: "#f7f2ee",
      accent: "#f37a4a",
      surface: "#ffffff",
      muted: "#222222",
    }),
  );

  // assertDesignContrast catches failing muted-on-background, accent-on-surface, and muted-on-surface pairs.
  assert.throws(
    () =>
      assertDesignContrast({
        background: "#15110f",
        surface: "#15110f",
        text: "#f7f2ee",
        muted: "#555555",
        accent: "#f37a4a",
        border: "#555555",
      }),
    /Design colors fail WCAG AA contrast.*muted #555555 on background #15110f/,
  );
  assert.throws(
    () =>
      assertDesignContrast({
        background: "#15110f",
        surface: "#6a3a26",
        text: "#f7f2ee",
        muted: "#f7f2ee",
        accent: "#f37a4a",
        border: "#f7f2ee",
      }),
    /Design colors fail WCAG AA contrast.*accent #f37a4a on surface #6a3a26/,
  );
  assert.throws(
    () =>
      assertDesignContrast({
        background: "#15110f",
        surface: "#3a322d",
        text: "#f7f2ee",
        muted: "#8f847c",
        accent: "#f37a4a",
        border: "#8f847c",
      }),
    /Design colors fail WCAG AA contrast.*muted #8f847c on surface #3a322d/,
  );

  const root = await tempDir();
  try {
    const facts = await loadFixture("marrow-lane-bakery.facts.json");
    // Light brand override in facts.json breaks dark surface in design.md.
    const lightFactsPath = await writeJson(
      root,
      {
        ...facts,
        brand: { background: "#fbf7f3", text: "#17110e", accent: "#9a3412" },
      },
      "light.facts.json",
    );
    const darkSurfaceDesign = await writeDesign(
      root,
      `---
schemaVersion: 1
colors:
  background: "#15110f"
  surface: "#221c1a"
  text: "#f7f2ee"
  accent: "#f37a4a"
---
`,
      "dark-surface.md",
    );
    const out = path.join(root, "out-contrast");
    const res = runBuild(lightFactsPath, out, darkSurfaceDesign);
    assert.notEqual(res.status, 0);
    assert.match(res.stderr, /Design colors fail WCAG AA contrast/);
    assert.match(res.stderr, /text #17110e on surface #221c1a/);
    assert.equal(existsSync(out), false);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test("6. motion.transitions: subtle emits prefers-reduced-motion guard, while none omits transitions", async () => {
  const root = await tempDir();
  try {
    const factsPath = path.join(FIXTURES, "marrow-lane-bakery.facts.json");
    const subtleDesign = await writeDesign(
      root,
      "---\nschemaVersion: 1\nmotion:\n  transitions: subtle\n---\n",
      "subtle.md",
    );
    const noneDesign = await writeDesign(
      root,
      "---\nschemaVersion: 1\nmotion:\n  transitions: none\n---\n",
      "none.md",
    );
    const outSubtle = path.join(root, "out-subtle");
    const outNone = path.join(root, "out-none");

    assert.equal(runBuild(factsPath, outSubtle, subtleDesign).status, 0);
    assert.equal(runBuild(factsPath, outNone, noneDesign).status, 0);

    const subtleCss = await readFile(path.join(outSubtle, "site.css"), "utf8");
    const noneCss = await readFile(path.join(outNone, "site.css"), "utf8");
    assert.ok(subtleCss.includes("transition:"));
    assert.ok(subtleCss.includes("@media (prefers-reduced-motion: reduce)"));
    assert.equal(subtleCss.includes("opacity:"), false, "hover must not fade accent contrast");
    assert.equal(noneCss.includes("transition:"), false);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test("8. design diff covers accent-only, pinned-surface primary colors, shadowed facts.brand, add/remove design, fixed order, and refusals", async () => {
  const root = await tempDir();
  try {
    const baseFacts = await loadFixture("marrow-lane-bakery.facts.json");
    const noBrandFacts = { ...baseFacts };
    delete noBrandFacts.brand;
    const noBrandPath = await writeJson(root, noBrandFacts, "no-brand.facts.json");
    const withBrandPath = await writeJson(root, baseFacts, "with-brand.facts.json");

    // (a) Accent-only difference in design.md with identical facts (no facts.brand)
    const dAccentA = await writeDesign(
      root,
      '---\nschemaVersion: 1\ncolors:\n  accent: "#f37a4a"\n---\n',
      "accent-a.md",
    );
    const dAccentB = await writeDesign(
      root,
      '---\nschemaVersion: 1\ncolors:\n  accent: "#f59e0b"\n---\n',
      "accent-b.md",
    );
    const accentCli = runDiff(noBrandPath, noBrandPath, {
      oldDesign: dAccentA,
      newDesign: dAccentB,
    });
    assert.equal(accentCli.status, 0, accentCli.stderr);
    assert.equal(accentCli.stdout.trim(), "Accent color: #f37a4a becomes #f59e0b");

    // (b) Background + text change in design.md while surface and muted are explicitly pinned
    const dPinnedA = await writeDesign(
      root,
      `---
schemaVersion: 1
colors:
  background: "#15110f"
  surface: "#221c1a"
  text: "#f7f2ee"
  muted: "#d6cbc2"
  accent: "#f37a4a"
---
`,
      "pinned-a.md",
    );
    const dPinnedB = await writeDesign(
      root,
      `---
schemaVersion: 1
colors:
  background: "#101622"
  surface: "#221c1a"
  text: "#ffffff"
  muted: "#d6cbc2"
  accent: "#f37a4a"
---
`,
      "pinned-b.md",
    );
    const pinnedRes = await diffFacts(noBrandPath, noBrandPath, {
      oldDesignPath: dPinnedA,
      newDesignPath: dPinnedB,
    });
    assert.deepEqual(
      pinnedRes.changes.map((c) => [c.area, c.path, c.before, c.after]),
      [
        ["colors", "brand.background", "#15110f", "#101622"],
        ["colors", "brand.text", "#f7f2ee", "#ffffff"],
      ],
    );

    // Light/dark flip driven by design.md triggers colorScheme sentence
    const dLight = await writeDesign(
      root,
      `---
schemaVersion: 1
colors:
  background: "#fbf7f3"
  text: "#17110e"
  accent: "#9a3412"
---
`,
      "light.md",
    );
    const flipRes = await diffFacts(noBrandPath, noBrandPath, {
      oldDesignPath: dAccentA,
      newDesignPath: dLight,
    });
    assert.ok(flipRes.changes.some((c) => c.area === "colors" && c.path === "colorScheme" && c.before === "dark" && c.after === "light"));

    // (c) Design primary color shadowed by identical facts.brand reports no change
    const shadowedCli = runDiff(withBrandPath, withBrandPath, {
      oldDesign: dAccentA,
      newDesign: dAccentB,
    });
    assert.equal(shadowedCli.status, 0, shadowedCli.stderr);
    assert.equal(shadowedCli.stdout.trim(), "Nothing on the site changes.");

    // (c2) Changing facts.brand.text with the same minimal design.md on both sides does not duplicate inherited muted/border
    const minimalDesign = await writeDesign(root, "---\nschemaVersion: 1\n---\n", "minimal.md");
    const altTextFactsPath = await writeJson(
      root,
      { ...baseFacts, brand: { ...baseFacts.brand, text: "#ffffff" } },
      "alt-text.facts.json",
    );
    const noDupRes = await diffFacts(withBrandPath, altTextFactsPath, {
      oldDesignPath: minimalDesign,
      newDesignPath: minimalDesign,
    });
    assert.deepEqual(
      noDupRes.changes.map((c) => [c.area, c.path, c.sentence]),
      [["colors", "brand.text", "Text color: #f7f2ee becomes #ffffff"]],
    );

    // (c3) Adding a defaults-only design.md against no design reports the width change (40rem -> 65ch), never "Nothing on the site changes."
    const addMinCli = runDiff(withBrandPath, withBrandPath, { newDesign: minimalDesign });
    assert.equal(addMinCli.status, 0, addMinCli.stderr);
    assert.equal(addMinCli.stdout.trim(), "Design line measure (ch): 40rem becomes 65ch");
    const removeMinCli = runDiff(withBrandPath, withBrandPath, { oldDesign: minimalDesign });
    assert.equal(removeMinCli.status, 0, removeMinCli.stderr);
    assert.equal(removeMinCli.stdout.trim(), "Design line measure (ch): 65ch becomes 40rem");

    // (d) Adding --new-design against defaults (omitting --old-design) reports exact fixed-order design entries
    const dCards = await writeDesign(
      root,
      `---
schemaVersion: 1
typography:
  stack: system-sans
  measureCh: 70
layout:
  variant: cards
  headerAlign: center
elevation:
  style: soft
motion:
  transitions: subtle
---
`,
      "cards.md",
    );
    const addJsonCli = runDiff(withBrandPath, withBrandPath, {
      newDesign: dCards,
      json: true,
    });
    assert.equal(addJsonCli.status, 0, addJsonCli.stderr);
    const addData = JSON.parse(addJsonCli.stdout);
    assert.equal(addData.schemaVersion, 1);
    assert.deepEqual(
      addData.changes.map((c) => [c.area, c.kind, c.path, c.before, c.after, c.sentence]),
      [
        [
          "design",
          "changed",
          "design.typography.stack",
          "atkinson-serif",
          "system-sans",
          "Design typography stack: atkinson-serif becomes system-sans",
        ],
        [
          "design",
          "changed",
          "design.typography.measureCh",
          "40rem",
          "70ch",
          "Design line measure (ch): 40rem becomes 70ch",
        ],
        [
          "design",
          "changed",
          "design.shapes.cardRadiusPx",
          0,
          12,
          "Design card radius (px): 0 becomes 12",
        ],
        [
          "design",
          "changed",
          "design.layout.variant",
          "editorial-column",
          "cards",
          "Design layout variant: editorial-column becomes cards",
        ],
        [
          "design",
          "changed",
          "design.layout.headerAlign",
          "left",
          "center",
          "Design header alignment: left becomes center",
        ],
        [
          "design",
          "changed",
          "design.elevation.style",
          "flat",
          "soft",
          "Design elevation style: flat becomes soft",
        ],
        [
          "design",
          "changed",
          "design.motion.transitions",
          "none",
          "subtle",
          "Design motion transitions: none becomes subtle",
        ],
      ],
    );

    // Removing --old-design reverses the diff cleanly
    const removeRes = await diffFacts(withBrandPath, withBrandPath, {
      oldDesignPath: dCards,
    });
    assert.equal(removeRes.changes.length, addData.changes.length);
    assert.ok(
      removeRes.changes.some(
        (c) => c.sentence === "Design layout variant: cards becomes editorial-column",
      ),
    );

    // (e) Invalid design file refused before reporting any changes, naming current or new
    const badDesign = await writeDesign(
      root,
      "---\nschemaVersion: 1\ncolors:\n  glow: \"#fff\"\n---\n",
      "bad.md",
    );
    const badNew = runDiff(withBrandPath, withBrandPath, { newDesign: badDesign });
    assert.notEqual(badNew.status, 0);
    assert.equal(badNew.stdout, "");
    assert.match(badNew.stderr, /Unknown design field: colors\.glow/);
    assert.match(badNew.stderr, /Refused the new file\./);

    const badOld = runDiff(withBrandPath, withBrandPath, { oldDesign: badDesign });
    assert.notEqual(badOld.status, 0);
    assert.equal(badOld.stdout, "");
    assert.match(badOld.stderr, /Refused the current file\./);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});
