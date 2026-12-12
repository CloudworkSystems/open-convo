# Site Engine (standalone slice)

Turns one public-facts file into a one-page website. Nothing is published, and
the command does not use the network.

```bash
node packages/site-engine/src/build.mjs --facts <facts.json> --out <folder> [--design <design.md>]
```

From this folder:

```bash
npm install
npm test
node src/build.mjs --facts fixtures/marrow-lane-bakery.facts.json --out /tmp/marrow-lane
```

The fixtures are invented (Marrow Lane Bakery and Northglass Tutoring). A real
business facts file stays outside the repo.

`schema/facts.schema.json` is the only list of fields that may appear on a
page. Any other field stops the build before the output folder is touched.
An optional `--design <design.md>` file supplies visual presentation tokens
(`schema/design.schema.json`: colors, local typography stack, spacing, card
radius, layout variant `editorial-column` / `banded` / `cards`, elevation, and
subtle motion with `prefers-reduced-motion`). Prose below the YAML frontmatter
is never copied into built files, `facts.brand` overrides `design.md` primary
colors, and omitting `--design` keeps the default Ember output byte-identical.
Default colors are the Ember palette (near-black `#15110f`, cream `#f7f2ee`,
coral `#f37a4a`). The page names Atkinson Hyperlegible Next when that font is
already installed, then a system serif. It does not ship font files or request
anything from the network. Photos may be JPEG, PNG, or WebP. AVIF is refused.
Color profiles are removed from photos, because a profile can carry a name
or a device id. On a WebP, only the EXIF, XMP, and color-profile flags are
cleared, so transparency and animation stay. A progressive JPEG keeps every
scan. A plain JFIF header is kept; other APP0 headers are not. Reserved
characters in an email are percent-encoded in the mailto link; the address
on the page stays as written.

`--out` replaces a folder only when that folder is missing, empty, or already
holds `site-engine.txt` from an earlier build. That check runs again on the
folder after it has been moved aside, and the folder is put back when it is
no longer an earlier build. Any other existing folder is left as it is. The
tests use `sharp` (Apache-2.0) only to build and decode sample WebP files.
The build command itself does not import it. Node 20.9 or newer is required.

This slice does not publish, host, take payment, or call a model.

## What will change

```bash
node packages/site-engine/src/diff.mjs --old <old.facts.json> --new <new.facts.json> [--old-design <old.md>] [--new-design <new.md>] [--json]
```

Prints one plain sentence per change the published page would show, or
"Nothing on the site changes." `--json` prints that same list as data
(`schemaVersion` and `changes`). Pass optional `--old-design` and/or
`--new-design` files to include resolved primary color and design-token changes. The command reads the two facts files and
the photos beside them. It does not write a site. A file the build would
refuse is refused here too, and the message names that file as current or new.

Sentences follow the page: name, tagline, description, photos, services,
hours, location, contact, social links, then colors and the site address.
Contact lines are "Phone", "Email", and "Booking link". A social link is
shown as its label and address, and a label change reads "Label of <address>".
The diff does not publish, host, take payment, or call a model.

## Pre-publish QA

```bash
node packages/site-engine/src/qa.mjs --facts <facts.json> --out <folder> [--design <design.md>] [--json]
```

Audits a built site folder offline across five scored dimensions (`/20`,
`P0–P3`): `privacyExport`, `accessibility`, `themingTokens`,
`responsiveMotion`, and `craftFloor`. Exits `0` when there are no `P0` or `P1`
findings and `1` otherwise. Read-only: never modifies `--out`, makes no network
calls, and calls no model.

## Attribution

The `design.md` presentation vocabulary (`schema/design.schema.json`) and
five-dimension QA/craft-floor scoring structure (`src/qa.mjs`) are clean-room
adaptations inspired by `github.com/pbakaus/impeccable` (commit
`2c8eadfe116fd49e53ac8bc7e0b90495758335e5`, Apache-2.0). All code and schemas in
this package were written fresh with zero upstream files copied.
