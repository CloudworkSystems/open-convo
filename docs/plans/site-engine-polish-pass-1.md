# Site Engine, Pass 1: Design Spec, Craft-Floor Polish, And Pre-Publish QA (PRD)

Status: Draft (Dec 6, 2026): proposed for review, not yet merged or started.

Builder: an Antigravity or Claude building session (`cloudwork-agents[bot]` through `packages/push-gate`), starting code pull requests only after this plan merges on the owner's quoted yes (and without disturbing `PLAN.md` build order or active `apps/mac` / `apps/desk` claims). Reviewers: Codex on every pull request, plus an independent review (GrokBot, or a fresh Claude review standing in after 60 minutes), and a coordinator check against this plan. Finish line: under "Finish Line" below.

## In Plain Words

Site Engine already turns one validated `public-facts.json` file into a clean, zero-CDN one-page website ([site-engine-standalone.md](site-engine-standalone.md)) and previews fact changes in plain English ([site-engine-diff.md](site-engine-diff.md)). Today every site gets the same bare layout and has no repeatable design polish or pre-publish quality gate beyond contrast and schema checks.

Pass 1 adds three small, offline building blocks without touching the privacy wall or adding any CDN, framework, or new toolchain:

1. **A separate `design.md` visual spec (`--design`)** that controls typography, surface palette, spacing rhythm, shapes, layout variant, and motion rules through a closed token schema, while `public-facts.json` (`schemaVersion: 1`) remains the sole authority for business content.
2. **A deterministic pre-publish QA checker (`qa.mjs`)** in pure Node 22 that audits a built site folder for privacy/zero-CDN invariants, accessibility, CSS token discipline, responsive/motion guards, and curated craft-floor anti-slop rules before any publish preview is shown.
3. **A portable Site Engine design-polish capability (`docs/skills/site-design-polish/`)** grounded in Apache-2.0 rubric material from `github.com/pbakaus/impeccable` (commit `2c8eadfe`), designed "code first" so deterministic QA runs before a single-pass model critique proposes edits only to `design.md`.

## Where This Sits

- [PLAN.md](../../PLAN.md) stays the authority on build order. This plan does not edit `PLAN.md`, `STATUS.md`, `.github/CODEOWNERS`, `apps/mac`, `apps/desk`, or `packages/site-engine/schema/facts.schema.json`.
- Builds on [docs/design-notes/site-engine.md](../design-notes/site-engine.md), [site-engine-standalone.md](site-engine-standalone.md) (#55, #60, #64), [site-engine-diff.md](site-engine-diff.md) (#119), [docs/design-notes/capabilities-and-primitives.md](../design-notes/capabilities-and-primitives.md), and [docs/design-notes/portable-capability-layer.md](../design-notes/portable-capability-layer.md).
- **Toolchain boundary (owner decision, Dec 6, 2026):** Pure Node.js 22 ESM with zero new runtime dependencies in `packages/site-engine` and zero Rust (`Cargo.toml`). Upstream Impeccable uses Rust for scanning large third-party React/Tailwind repos as a standalone CLI; Site Engine already runs inside Open Convo's Node 22 runtime and audits its own bounded HTML/CSS output.
- **No multi-agent critique theater:** Follows the lesson from `github.com/nexu-io/open-design` (commit `de4359c6`, where the multi-persona critique panel was retired upstream via `CRITIQUE_THEATER_RETIRED = true`). Pass 1 uses deterministic QA plus a single structured critique/polish pass — never a multi-persona debate loop.
- **Forward seam for Pass 2:** Keeping `design.md` strictly separate from `public-facts.json` lets Pass 2's visual editor offer **Save as Template** (Space-scoped token/layout preset) and **Promote to `design.md`** (owner-approved diff to `design.md`) without risking content or privacy leaks.

## Architecture: Three Small Parts

### Part 1 — Closed `design.md` Presentation Spec (`packages/site-engine`)

Extend `buildSite` and `src/build.mjs` with an optional `--design <design.md>` argument:

```
node packages/site-engine/src/build.mjs --facts <facts.json> --out <folder> [--design <design.md>]
```

- **Backward compatibility:** Omitting `--design` produces byte-identical output to the existing standalone build (Ember defaults). Existing tests in `tests/build.test.mjs` and `tests/diff.test.mjs` stay green unchanged.
- **File safety:** `--design` must be a regular, non-symlink UTF-8 file of at most 64 KB without disallowed control characters, and cannot sit inside `--out`.
- **File format (adapted from Impeccable `skill/reference/document.md`, Apache-2.0):**
  - A YAML frontmatter block (`---` ... `---` at line 1) holding structured tokens, parsed by a small deterministic parser in `src/design.mjs` (nested plain mappings, quoted/unquoted strings, numbers, and booleans only; YAML anchors, aliases, custom tags, and multi-document streams are refused).
  - Optional human-readable Markdown sections below the frontmatter (`Overview`, `Colors`, `Typography`, `Layout`, `Elevation & Depth`, `Shapes`, `Components`, `Do's and Don'ts`) using `Named Rules` phrasing for people and capabilities to read.
  - **Hard privacy wall:** Markdown prose below the frontmatter is **never copied or interpolated into `index.html`, `site.css`, `sitemap.xml`, or `robots.txt`**. Only closed, schema-validated frontmatter tokens affect generated output.
- **Closed schema (`schema/design.schema.json`, `additionalProperties: false` everywhere):**
  - `schemaVersion`: integer `1` (required).
  - `colors` (optional): `{ background?, surface?, text?, muted?, accent?, border? }` — hex `#rgb` or `#rrggbb` only.
    - **Precedence & resolution:** Defaults start from the Ember palette (`#15110f` background, `#f7f2ee` text, `#f37a4a` accent). Any `background`, `text`, or `accent` color set in `facts.json` (`facts.brand`) overrides `design.md`, preserving `facts.json` precedence. When `surface` is omitted, it defaults to the resolved `background`. When `muted` is omitted, it defaults to the resolved `text`.
    - **Contrast enforcement:** After applying `facts.brand` overrides, `contrast.mjs` verifies WCAG AA (`>= 4.5:1`) for `text` on `background`, `text` on `surface`, `muted` on `background`, `muted` on `surface`, `accent` on `background`, and `accent` on `surface`. Interactive focus outlines (`:focus-visible`) always use the resolved `accent`. `border` (when set) must be a valid hex color. Any contrast failure stops the build before `--out` is touched.
  - `typography` (optional):
    - `stack`: one of `"atkinson-serif"`, `"system-sans"`, `"system-serif"`, `"editorial-mixed"` (each maps to a fixed local/system font stack; zero remote web fonts or `@font-face` URLs).
    - `baseSizeRem`: finite number in `[1.0, 1.375]` (default `1.125`).
    - `lineHeight`: finite number in `[1.4, 1.85]` (default `1.6`).
    - `measureCh`: integer in `[55, 75]` (default `65`).
    - `displayMaxRem`: finite number in `[2.25, 4.5]` (default `3.25`).
    - `headingTrackingEm`: finite number in `[-0.04, 0.04]` (default `0`).
  - `spacing` (optional):
    - `sectionGapRem`: finite number in `[1.5, 4.5]` (default `2.0`).
  - `shapes` (optional):
    - `cardRadiusPx`: integer in `[0, 16]` (default `0` for `"editorial-column"`, `12` for `"cards"`/`"banded"`).
  - `layout` (optional):
    - `variant`: one of `"editorial-column"`, `"banded"`, `"cards"` (default `"editorial-column"`).
    - `headerAlign`: one of `"left"`, `"center"` (default `"left"`).
  - `elevation` (optional):
    - `style`: one of `"flat"`, `"hairline"`, `"soft"` (default `"flat"`).
  - `motion` (optional):
    - `transitions`: one of `"none"`, `"subtle"` (default `"none"`). When `"subtle"`, `renderCss` MUST emit a `@media (prefers-reduced-motion: reduce)` block disabling transitions and animations.
- **Explicit rejections:** Any unknown field, out-of-range value, raw CSS declaration, `url(`, `@import`, `http://`, `https://`, `data:`, `javascript:`, or `<script` in frontmatter fails with a plain `SiteEngineError` naming the field before `--out` is touched.
- **Design diff support (`src/diff.mjs`):** Add optional `--old-design <old.md>` and `--new-design <new.md>` flags to `diff.mjs` (and optional `{ oldDesignPath, newDesignPath }` on `diffFacts`). Omitting either side resolves that side against the built-in Ember defaults (so adding or removing a `design.md` produces a clean diff; omitting both keeps `diff.mjs` identical to today). Both design files run through `readDesignFile` / `validateDesign` and `assertContrast` with their paired facts files; invalid files refuse before listing any changes. Valid diffs append plain-English design sentences after the facts changes (for example, `"Layout variant: editorial-column becomes cards"`).

### Part 2 — Deterministic Pre-Publish QA Gate (`packages/site-engine/src/qa.mjs`)

Add a read-only static audit command and library function:

```
node packages/site-engine/src/qa.mjs --facts <facts.json> --out <folder> [--design <design.md>] [--json]
```

Export `auditSite(outPath, factsPath, options?)` returning `{ schemaVersion: 1, passed, score, maxScore, dimensions, findings }`:

- **Read-only & path-safety guarantees:** Never writes to `--out`, never creates temp files inside `--out`, never makes network calls, and never runs a model. Refuses symlinked `--out` directories, symlinked files inside `--out`, paths escaping `--out`, and text artifacts exceeding 2 MB.
- **Scoring & severities (adapted from Impeccable `skill/reference/audit.md`, Apache-2.0):**
  - Five dimensions, each scored `0–4` (`maxScore: 20`): `privacyExport`, `accessibility`, `themingTokens`, `responsiveMotion`, `craftFloor`.
  - Every finding has `{ id, dimension, severity, file, message, fix }` where `severity` is `P0`, `P1`, `P2`, or `P3`.
  - `passed` is `true` only when there are zero `P0` and zero `P1` findings; CLI exits `0` when `passed` is `true` and `1` otherwise.
- **Concrete checks per dimension:**
  1. `privacyExport` (`P0` on violation):
     - `site-engine.txt` exact marker present; required output files (`index.html`, `site.css`, `sitemap.xml`, `robots.txt`) exist and are regular non-symlink files.
     - Zero unallowlisted `http://` or `https://` URLs across `index.html`, `site.css`, `sitemap.xml`, and `robots.txt` (allowlist matches `site-engine-standalone.md`: `siteUrl`, `contact.bookingUrl`, `social[].url`, `http://www.sitemaps.org/schemas/sitemap/0.9`, and `https://schema.org`).
     - Exactly one `<script>` block (`type="application/ld+json"`), parses as JSON, `@type` matches `LocalBusiness` vs `Organization`, and `name`/`url` match `facts.json`.
     - `<meta name="referrer" content="no-referrer">` present; `sitemap.xml` is well-formed and matches `facts.siteUrl`.
     - Every image under `images/` passes a pure-Node read-only metadata scan sharing the same JPEG/PNG/WebP marker and chunk rules as `src/images.mjs` (no EXIF, XMP, IPTC, ICC profile, or PNG text chunks; zero `sharp` runtime dependency).
  2. `accessibility` (`P0`/`P1`):
     - `<html lang="...">` non-empty; `<title>` non-empty.
     - Exactly one `<h1>`; heading levels do not skip (for example `h1` to `h3` without `h2`).
     - Skip link (`<a ... href="#content">`) points to an existing `id` in `index.html`.
     - Every `<img>` has a non-empty `alt` attribute and its `src` exists inside `--out`.
     - Every external `<a>` (`https://`) has `rel` containing both `noopener` and `noreferrer`.
     - Resolved color pairs pass WCAG AA contrast (`>= 4.5:1`) and CSS defines a visible `:focus-visible` rule.
  3. `themingTokens` (`P1`/`P2`):
     - `site.css` declares `:root` custom properties (`--bg`, `--text`, `--accent`) and `color-scheme`.
     - No hardcoded raw hex colors appear outside `:root` blocks in `site.css`.
  4. `responsiveMotion` (`P1`/`P2`):
     - `<meta name="viewport">` present without `user-scalable=no` or `maximum-scale=1`.
     - `site.css` includes `max-width: 100%` on `img`, an `overflow-wrap` rule on `body`, a bounded content measure (`<= 75ch` / container max width), and body `font-size >= 1rem`.
     - Whenever `site.css` contains `transition` or `animation` declarations, a `@media (prefers-reduced-motion: reduce)` guard is present.
  5. `craftFloor` (`P2`/`P3`, always checked by default):
     - Flags `background-clip: text` / `-webkit-background-clip: text` (gradient text slop).
     - Flags decorative multi-spread glowing `box-shadow` halos.
     - Flags decorative colored `border-left` / `border-inline-start` side-stripe card accents.
- **Tier 2 Rendered Viewport QA (documented seam, not built in Pass 1):**
  - When the Desk inline preview pane lands later, a local browser check (loopback/file URL, network blocked) runs at desktop (`1280x800`) and mobile (`390x844`) viewports for pinned local `axe-core`, horizontal overflow (`scrollWidth <= innerWidth`), tap-target geometry (`>= 24x24px` WCAG 2.2 AA, `44x44px` goal), image load and anchor integrity, and before/after screenshots paired beside `diff.mjs` in the publish approval card. Pass 1 adds no browser or `axe-core` dependency to `packages/site-engine`.

### Part 3 — Portable Site Engine Design Polish Capability (`docs/skills/site-design-polish/`)

Package the repeatable critique and polish workflow as an Open Convo portable capability per [docs/skills/README.md](../skills/README.md) and [packages/capabilities/README.md](../../packages/capabilities/README.md):

- **Files:**
  - `docs/skills/site-design-polish/SKILL.md` — concise, step-by-step instructions written so a small local model (`qwen3:8b`) can follow them:
    1. Run `build.mjs` and `qa.mjs --json` first (deterministic facts before judgment).
    2. Review `qa.mjs` findings plus the cognitive-load checklist and 5-dimension rubric (single pass, no critique theater).
    3. Triage drift in fixed order: missing token -> one-off override -> layout/hierarchy mismatch -> local defect.
    4. Propose edits **only to `design.md`** (never edit `public-facts.json`, never hand-edit generated HTML/CSS, never introduce external URLs or CDN assets).
    5. Rebuild (`build.mjs`), re-run `qa.mjs --json` and `diff.mjs`, and present the plain-English before/after summary for owner approval.
  - `docs/skills/site-design-polish/capability.json` — validated by `node packages/capabilities/src/check.mjs docs/skills/*/capability.json`:
    - `skill_id: "site-design-polish"`, `version: "0.1.0"`, `status: "draft"`, `scripts: []`, `models_passed: []`, `install_gate: { outcome: "not run yet", expected: "needed" }`, explicit `actions_needing_approval`, and honest `not_proven` entries (not yet run on `qwen3:8b`, example runs draft).
    - `credit`: cites `github.com/pbakaus/impeccable` commit `2c8eadfe116fd49e53ac8bc7e0b90495758335e5` (`Apache-2.0`).
  - `docs/skills/site-design-polish/examples.md` — draft example runs using only invented businesses (Marrow Lane Bakery and Northglass Tutoring).
  - `docs/skills/site-design-polish/THIRD-PARTY-NOTICES.md` — Apache-2.0 license text and attribution for any rubric tables copied from `skill/reference/critique-rubric.md`.
- **Map rule check:** Adding `docs/skills/site-design-polish/SKILL.md` requires listing it in root `AGENTS.md`'s map (with the owner's quoted yes per `docs/agent-process.md` "Rules files merge on the owner's yes") as well as `docs/skills/README.md`, so `.github/scripts/tests/rules-map.test.mjs` stays green.

## License And Attribution Rules

- **Upstream source lock:** `github.com/pbakaus/impeccable` commit `2c8eadfe116fd49e53ac8bc7e0b90495758335e5`, root license `Apache-2.0`. Keep copyright and Apache-2.0 license notice with any copied text (`skill/reference/critique-rubric.md`).
- **Explicit exclusions:** Never copy `skill/reference/ios.md`, `skill/reference/android.md`, OFL extension fonts, or MPL-2.0 consent-rules material listed in upstream `NOTICE.md`.
- **Design.md schema note:** Define Site Engine's own closed `schema/design.schema.json` (Apache-2.0-attributed adaptation of `skill/reference/document.md`), without copying unverified external spec text.
- **No repo license added:** Per root `AGENTS.md`, do not add a top-level license file for Open Convo.

## When It Goes Wrong

Answering the five questions in [when-it-goes-wrong.md](when-it-goes-wrong.md) for the CLI/build/QA flow (and its future Desk preview handoff):

1. **No connection:** Every Pass 1 command (`build.mjs`, `diff.mjs`, `qa.mjs`) runs 100% offline with zero network requests. If a `design.md` or built file contains an outside host (CDN, web font, tracker), both `build.mjs` and `qa.mjs` refuse it locally with a plain message naming the field or URL.
2. **Interrupted:** `build.mjs` stages into a temporary directory and swaps `--out` atomically only after validation and rendering succeed; an interrupted run leaves the previous `--out` untouched. `qa.mjs` and `diff.mjs` are strictly read-only and never modify `--out` or input files.
3. **Empty or first run:** Running `build.mjs` without `--design` falls back cleanly to built-in Ember defaults with zero setup. Running `qa.mjs` on a missing or empty `--out` directory exits `1` with a plain message explaining that no Site Engine build was found there yet.
4. **Denied or stuck:** Unreadable files, symlinks, paths outside allowed directories, oversized `design.md` (>64 KB), or invalid frontmatter fail immediately with exit code `1` and leave existing files untouched. In the polish capability, declining a proposed `design.md` edit leaves the prior `design.md` and built site unchanged.
5. **The error message:** Every refusal throws `SiteEngineError` with plain-English text naming the file, field, and what to fix (for example, `"Design colors fail WCAG AA contrast (need 4.5:1): muted #666666 on background #15110f is 3.16:1."` or `"Unknown design field: colors.glow"`), with no stack trace or internal jargon.

## Tests (Must Pass, Run By One Command)

`npm test` inside `packages/site-engine` (Node's built-in test runner, invented businesses only) plus `node packages/capabilities/src/check.mjs docs/skills/*/capability.json`:

1. **Unchanged baseline:** Building Marrow Lane Bakery and Northglass Tutoring without `--design` produces byte-identical output to the existing standalone build; all existing `tests/build.test.mjs` and `tests/diff.test.mjs` pass unchanged.
2. **Valid `design.md`:** A valid `design.md` builds cleanly across layout variants (`editorial-column`, `banded`, `cards`), produces byte-identical output on repeated runs, and respects `facts.brand` precedence over `design.md` colors.
3. **Prose isolation (privacy gate):** A canary marker string placed inside `design.md`'s Markdown body sections never appears anywhere in `index.html`, `site.css`, `sitemap.xml`, or `robots.txt`.
4. **Closed-schema & injection refusals:** Unknown frontmatter keys, YAML anchors/aliases, out-of-range numbers, invalid hex colors, `http://`, `https://`, `url(...)`, `@import`, `data:`, `javascript:`, `<script`, symlinked `design.md`, and >64 KB `design.md` each fail before touching `--out`.
5. **Contrast enforcement:** Any resolved `text`, `muted`, or `accent` pair on `background` or `surface` below `4.5:1` fails with a plain message naming the pair and ratio.
6. **Motion safety:** Setting `motion.transitions: subtle` emits `@media (prefers-reduced-motion: reduce)` in `site.css`.
7. **Deterministic QA pass & defect catches (`qa.mjs`):**
   - Clean built sites (with and without `--design`) return `passed: true` (`P0 = 0`, `P1 = 0`, exit `0`).
   - Mutated copies of a built site fail (`passed: false`, exit `1`) for: an injected CDN URL, a second `<script>` tag, corrupted JSON-LD, unstripped image metadata, missing `<html lang>`, skipped heading level, missing `alt`, raw un-tokenized hex color outside `:root`, missing `prefers-reduced-motion` when a transition is present, and craft-floor violations (gradient text, glow halo).
   - Running `qa.mjs` never modifies any byte or mtime in `--out`.
8. **Design diff (`diff.mjs`):** Comparing two `design.md` files reports plain-English changes in deterministic order, prints `"Nothing on the site changes."` when identical, and refuses invalid design files before reporting any changes.
9. **Capability contract check:** `node packages/capabilities/src/check.mjs docs/skills/site-design-polish/capability.json` prints `ok` and exits `0`.

## Out Of Scope For Pass 1

- Pass 2 visual editing UI (click-to-dictate element mapping, drag-and-drop schema-strict section composition, Save as Template vs. Promote to `design.md` UI controls in the Desk).
- Tier 2 headless browser / `axe-core` rendered viewport runner (waits for the Desk inline preview pane).
- ScrollCraft scroll-driven sections (separate later capability).
- Publishing, hosting accounts, Cloudflare Pages, domains, forms, booking, payments, blogs, or multi-page sites.
- Any changes to `apps/mac`, `apps/desk`, `PLAN.md`, `facts.schema.json`, or `CODEOWNERS`-protected paths.
- Real business facts files or live owner sites (invented fixtures only in this repository).

## Pull Request Breakdown (Once Plan Merges)

1. **PR 1 (this PR, docs-only):** `docs/plans/site-engine-polish-pass-1.md`.
2. **PR 2 (code):** `packages/site-engine` Part 1 (`schema/design.schema.json`, `src/design.mjs`, `--design` wiring in `build.mjs`/`render.mjs`/`contrast.mjs`/`diff.mjs`, and tests).
3. **PR 3 (code):** `packages/site-engine` Part 2 (`src/qa.mjs`, CLI + `auditSite` library, and tests).
4. **PR 4 (docs/capability):** `docs/skills/site-design-polish/` (`SKILL.md`, `capability.json`, `examples.md`, `THIRD-PARTY-NOTICES.md`), `docs/skills/README.md` table entry, and the root `AGENTS.md` map entry (with the owner's quoted yes), verified by `packages/capabilities/src/check.mjs` and `.github/scripts/tests/rules-map.test.mjs`.

## Finish Line

1. This plan PR passes `tests` (including map/risk checks), Codex review, and independent review, and merges on the owner's quoted yes.
2. PRs 2, 3, and 4 pass `npm test` in `packages/site-engine`, `packages/capabilities` validation, Codex review (`👍`), and independent review, and merge cleanly.
3. The owner opens before/after sample builds of Marrow Lane Bakery (default Ember vs. a polished `design.md` preset) on a phone and Mac and confirms the visual polish and plain-English QA output.
