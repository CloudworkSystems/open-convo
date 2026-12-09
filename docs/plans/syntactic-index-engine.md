# Syntactic Index Engine: Schema, Lookup, First-Use Capture, And Undo (PRD)

Status: Draft (December 9, 2026): proposed, not approved.

Written December 9, 2026 by an Antigravity session (thread
`261209 Syntactic Index architecture and migration`, `BOARD.json` Rank 18).
Session name: `OC-261209-syntactic-index-engine`. Umbrella: Personal / Continuity.
This plan specifies the bare, mechanistic core of the **Syntactic Index**
(the owner's personal glossary of shorthand, acronyms, codenames, and
conventions) referenced in
[atlas-wiki-and-status-edges.md](../design-notes/atlas-wiki-and-status-edges.md)
section 3 ("The Memory Steward Owns The Brain") as a standalone library with
no app, no model, and no real storage.

- **Builder:** an Antigravity building session from the owner's `CONVO-CORE`
  workspace, pushing on a named branch through `packages/push-gate` as
  `cloudwork-agents[bot]`, starting only after this plan merges on the
  owner's quoted yes.
- **Reviewers:** Codex reviews every push; GrokBot (using a non-Gemini model)
  or a fresh Claude review after 60 minutes provides the independent review
  with the risk-review checklist; the coordinator checks the result against
  this plan.
- **Finish line:** `packages/syntactic-index/` merges with `npm test` passing
  in one command, Codex and the independent review clean on the latest commit,
  the coordinator's plan check passing, and the sample owner trial passing on
  an invented fixture folder.

## Why

An owner builds up shorthand, acronyms, and project names over time. Without
one plain-code engine for parsing, looking up, capturing, and undoing entries,
every assistant harness invents its own file format or silently overwrites
entries, and the Desktop app cannot share the same glossary rules with local
bridges or Memory Steward runs.

The rules of a Syntactic Index are deterministic, not model judgement:
Markdown table parsing, normalized term matching, first-use pattern detection,
explicit-vs-tentative marking, secret refusal, and reversible `Tune`/`Undo`
edits. Building those rules first as a standalone zero-dependency library
lets the engine bridge, the Memory Steward, `packages/clarity`, and the
future Desk UI all call the exact same code.

## Plan Of Record

1. **Now (Plan 1, this slice):** `packages/syntactic-index/`, a standalone
   JavaScript library with a sample-only CLI driver and a pure adapter for
   preferred terms coming from `packages/clarity`.
2. **Next (Plan 2, separate OPEN-CONVO plan):** Desk UI — text-selection
   popover (`Quote`, `More Details`, `Side Chat`), the read-only side-chat
   `+ Syntactic Index` capture chip, and the Desk Syntactic Index viewer
   under Continuity.
3. **Downstream (outside this repo):** local engine plumbing (`tca-bridge`
   MCP tools, startup digest delivery, and `engine-helper` operations) and
   optional white-label glossary packs.

**No real personal data goes into this slice.** All fixtures, tests, and
sample driver runs use invented terms only (for example a community theater
and workshop glossary). The sample driver refuses any folder without a
`SAMPLE-ONLY` marker.

## What It Does

`packages/syntactic-index/`, plain Node.js ES modules (`.mjs`), Node 22 or
later, zero dependencies. The core library (`src/index.mjs`) takes data and
returns data. It imports no `node:fs`, no network module, and no
`child_process`, and it never reads the system clock (`now` is passed by the
caller).

### Canonical Markdown Format And Categories

The library parses and renders one human-readable UTF-8 Markdown file
(`SYNTACTIC_INDEX.md`) containing a title (`# Syntactic Index`), a short
intro block, a `Last updated: YYYY-MM-DD` line, and six fixed sections in
this exact order:

| Category id | Markdown heading |
|---|---|
| `acronyms` | `## Acronyms & Abbreviations` |
| `proper-nouns` | `## Proper Nouns & Codenames` |
| `agents` | `## Agents & Personas` |
| `components` | `## Ecosystem Components` |
| `file-paths` | `## File Paths` |
| `conventions` | `## Conventions` |

Each section holds a two-column Markdown table (`| Term | Definition |` and
`|---|---|`), with zero or more entry rows sorted deterministically by
UTF-16 code units of `normalizedTerm` (or preserved in insertion order when
`sort: "preserve"` is requested; default is deterministic alphabetical sort
by `normalizedTerm`).

- **Escaping and safety:** Literal pipe characters (`|`) inside a term or
  definition are escaped as `\|` on render and unescaped on parse. Control
  characters (`U+0000`–`U+001F`, `U+007F`–`U+009F`, line separator `U+2028`,
  paragraph separator `U+2029`) are refused in terms; newlines inside a
  definition are collapsed to a single space on capture/tune, and raw
  control characters in `parseSyntacticIndex` are refused.
- **Tentative visibility:** An entry with `status: "tentative"` (inferred by
  an agent from a bare `/si` clarification rather than explicitly defined by
  the owner) renders with the visible prefix `[tentative] ` in the Definition
  cell so anyone reading the plain Markdown file sees at a glance that it
  has not been confirmed yet. Parsing recognizes `[tentative] ` and restores
  `status: "tentative"`.

### State And Limits

`state` is a plain JSON-serializable object:

- `schemaVersion`: `1`
- `revision`: non-negative integer incremented by 1 on every mutating
  operation (`capture`, `tune`, `remove`, `undo`)
- `lastUpdated`: `YYYY-MM-DD` string derived from the latest operation's
  `now` (or the parsed file's `Last updated:` line)
- `entries`: list of `{ term, normalizedTerm, category, definition, status, source, updatedAt, updatedBy }`, where:
  - `normalizedTerm`: `term.trim().replace(/\s+/g, " ").normalize("NFC").toLowerCase()`
  - `status`: `"active"` | `"tentative"`
  - `source`: `"first_use_flag"` | `"explicit_index"` | `"slash_si"` | `"clarity_preferred_term"` | `"manual"`
  - `updatedBy`: non-empty caller identifier (`"person"` or a stable agent id such as `"agent-a"`)
- `log`: ordered list of operations (`{ opId, kind, at, actor, actorId, affectedTerms, before, after, undoneBy }`) used for `undo`, where `affectedTerms` lists every `normalizedTerm` touched by the operation (both old and new `normalizedTerm` on a rename)

Hard bounds (checked before every mutation and on parse):

- `term`: 1 to 120 characters after trimming
- `definition`: 1 to 1,000 characters after trimming
- `entries`: at most 1,000 entries
- Rendered Markdown file: at most 256 KiB UTF-8

### Core Functions (`src/index.mjs`)

1. **`parseSyntacticIndex(markdown)`**
   - Parses a `SYNTACTIC_INDEX.md` string into `{ state }`.
   - Refuses malformed headings (missing required sections or unknown `## `
     sections), malformed table rows, empty term/definition cells, control
     characters, duplicate `normalizedTerm` entries across any sections, or
     files exceeding 256 KiB. Also runs the same secret/credential refusal
     guard as `capture` and `tune` on every parsed term and definition so a
     hand-pasted credential cannot enter lookup results or the startup digest
     (refusing without echoing the secret value). Every refusal names the
     offending line or term in one plain sentence.
2. **`renderSyntacticIndex(state)`**
   - Validates `state` and produces deterministic UTF-8 Markdown.
   - Round-trip invariant: `renderSyntacticIndex(parseSyntacticIndex(md).state)`
     produces byte-identical Markdown for any rendered index.
3. **`lookupTerm(state, query, options?)`**
   - Normalizes `query` the same way as `normalizedTerm`.
   - Returns `{ status: "found" | "not_found", exact, matches }`, where
     `matches` are ordered deterministically: exact `normalizedTerm` match
     first, then prefix matches on `normalizedTerm`, then substring matches
     on `normalizedTerm` or `definition`, each bucket sorted by UTF-16 code
     units of `normalizedTerm`.
   - Default `limit`: 10 (capped at 50). `includeTentative` defaults to
     `true` and preserves each match's `status` field so callers always
     distinguish `active` from `tentative`.
4. **`detectFirstUseFlags(text)`**
   - Pure deterministic scanner for user-authored messages that returns
     ordered candidate captures `{ kind, term, definition, rawSpan }`:
     - **Explicit dictation-friendly form (`explicit_index`):** A line or
       message starting with `index:` (case-insensitive, optional leading
       whitespace), followed by `<term>, <definition>` or `<term> - <definition>`
       or `<term> — <definition>` (split on the first delimiter).
     - **Inline parenthetical form (`first_use_flag`):** `<TERM> (<expansion>)`
       outside inline/fenced code blocks and URLs, requiring an unmistakable
       shorthand signal so ordinary English parentheticals (such as
       `"We rehearse tonight (after the show)"` or
       `"We visited NASA (in Houston)"`) never match:
       - `<TERM>` must be either an all-caps acronym/code
         (`^[A-Z][A-Z0-9-]{1,15}$` containing at least two uppercase letters
         and not in the short editorial/common stop-list `OK`, `OR`, `NO`,
         `SO`, `TO`, `DO`, `GO`, `IF`, `IN`, `ON`, `AT`, `BY`, `AS`, `AN`,
         `IS`, `IT`, `BE`, `WE`, `HE`, `ME`, `MY`, `UP`, `US`, `AND`, `THE`,
         `FOR`, `NOT`, `BUT`, `NOTE`, `TODO`, `FYI`, `TBD`, such as `Q2Q` or
         `SR`) or a mixed-case/digit shorthand token containing at least one
         internal uppercase letter or digit (such as `StageOp` or `v2Run`),
         never an ordinary lowercase or title-case dictionary word
         (`tonight`, `Monday`).
       - `<expansion>` must be 2 to 12 words (at least 5 characters, not
         purely numeric), must not begin with a non-definitional aside or
         preposition (`see`, `e.g.`, `i.e.`, `for example`, `optional`,
         `default`, `at`, `in`, `on`, `after`, `before`, `since`, `until`,
         `during`, `about`, `with`, `without`, `if`, `when`, `or`, `and`,
         `not`), **and** must have a positive lexical or phonetic link to
         `<TERM>`:
         - Tokenize `<expansion>` into lowercase alphanumeric words (splitting
           on spaces and hyphens, e.g. `Cue-to-Cue rehearsal` ->
           `["cue", "to", "cue", "rehearsal"]`).
         - For an all-caps acronym/code, every stripped alphanumeric character
           of `<TERM>` must match an in-order subsequence of the expansion's
           words where a letter matches a word's initial letter or a known
           phonetic letter name (`q` -> `cue`/`queue`, `c` -> `see`/`sea`,
           `u` -> `you`, `r` -> `are`, `b` -> `be`/`bee`, `x` -> `cross`/`ex`)
           and a digit matches the digit or its English word (`0`->`zero`
           through `9`->`nine`, with `2`->`to`/`two`/`too`, `4`->`for`/`four`).
           For example `Q2Q (Cue-to-Cue rehearsal)` (`q`=`cue`, `2`=`to`,
           `q`=`cue`) and `SR (Stage Right)` (`s`=`stage`, `r`=`right`) match,
           while `We visited NASA (my favorite stop)` fails and is rejected.
         - For a mixed-case/digit shorthand token (such as `StageOp` or
           `v2Run`), split on camelCase and digit boundaries and require every
           sub-token to match a prefix (or digit-word equivalent) of the
           expansion's words in order (for example `StageOp (Stage Operator)`
           matches, while `StageOp (my favorite stop)` is rejected).
         - Ordinary lowercase terms and multi-word phrases use the explicit
           `index:` form instead.
   - Returns an empty array when nothing qualifies; never guesses across
     sentence boundaries.
5. **`applyOperation(state, operation)`**
   - Pure state transition returning `{ state, markdown, receipt }`. Does not
     mutate the input `state`.
   - Every operation requires `{ opId, kind, now, actor, actorId }`
     (`actor`: `"person"` | `"agent"`), where `actorId` is `"person"` when
     `actor === "person"` and a non-empty stable agent identifier (1 to 64
     lowercase letters, digits, `.`, `_`, or `-`, never `"person"`) when
     `actor === "agent"`. `opId` is a non-empty string unique in `state.log`
     (an identical duplicate `opId` is refused) and `now` is a valid ISO-8601
     timestamp string.
   - **Host-asserted caller boundary (stated in the package README):**
     `actor`, `actorId`, `source`, and `evidenceText` are claims trusted from
     the calling host (never taken from untrusted model arguments).
     Downstream wiring (`tca-bridge`, Desk, Memory Steward) must derive them
     from the real message author and runtime identity.
   - **Secret refusal rule (applies to `capture` and `tune`):** Refuses any
     term or definition matching high-confidence credential/secret patterns
     (PEM private key headers, `sk-` / `ghp_` / `gho_` / `github_pat_` /
     `xoxb-` / `AKIA` tokens, `Bearer ` tokens, or `password=`/`api_key=`
     assignments) with the plain refusal
     `"Looks like a secret or key. Refused to keep secrets out of the Syntactic Index."`
     without echoing the rejected value.
   - **Vocabulary is never permission:** An entry's text never grants tool,
     file, network, or cloud permission. The package README states this in
     its opening lines.
   - Operations:
     - **`capture`**: Adds a new entry (`term`, `definition`, `category`,
       `status`, `source`, plus optional `evidenceText`). If `normalizedTerm`
       already exists, refuses with
       `"That term is already in the Syntactic Index. Use tune to update it."`
       An `agent` actor may capture `status: "active"` **only** when
       `source` is `"first_use_flag"` or `"explicit_index"` **and** the call
       includes the host-recorded user message in `evidenceText` such that
       `detectFirstUseFlags(evidenceText)` independently yields a candidate
       matching `candidate.kind === source`, `normalizedTerm`, and
       `definition` (normalized whitespace). `evidenceText` is used for
       validation only and is **never** persisted in `state.log` or
       `SYNTACTIC_INDEX.md`. Without matching `evidenceText`, or for
       `"slash_si"` inferred by an agent without an explicit owner definition,
       `status` must be `"tentative"` (`status: "active"` is refused).
     - **`tune`**: Updates an existing entry's `definition`, `category`,
       display `term` (only if the new `normalizedTerm` does not collide with
       another entry), or promotes `status: "tentative"` to `"active"`.
       Requires `expectedRevision === state.revision` (otherwise refuses with
       `"The Syntactic Index changed since you loaded it. Reload and try again."`).
       Only `actor: "person"` may promote `tentative` to `active` or change
       an `active` entry's meaning.
     - **`remove`**: Removes an existing entry by `term` (`actor: "person"`
       only, requires `expectedRevision === state.revision`), recording the
       full `before` entry in `log` so `undo` can restore it.
     - **`undo`**: Reverses one earlier mutating `opId` (`capture`, `tune`,
       or `remove`). Refuses if `opId` is unknown, is itself an `undo`
       record, is already undone, or is superseded by any later **still-in-effect
       mutating** operation in `state.log` (`kind` in
       `["capture", "tune", "remove"]` with `undoneBy === null`) whose
       `affectedTerms` intersects the target operation's `affectedTerms`
       (checking **both** old and new `normalizedTerm` on a rename so neither
       a newer active capture reusing the old name nor a newer active edit on
       the renamed term can be overwritten, while allowing the rename undo
       once the newer conflicting change has itself been undone, and naming
       the blocking `opId`). When undoing a `remove` or a rename `tune`
       (`before.normalizedTerm !== after.normalizedTerm`), also refuses if
       another entry currently occupies `before.normalizedTerm` (ordinary
       in-place `tune` undos replace the same entry at `before.normalizedTerm`
       and are allowed). Requires `expectedRevision === state.revision`. An `agent` may undo only its
       own unconfirmed `tentative` capture (`target.actor === "agent"` and
       `target.actorId === operation.actorId`); a second agent with a
       different `actorId` is refused, and all other undos require
       `actor: "person"`.
6. **`buildStartupDigest(state, options?)`**
   - Renders a compact, deterministic plain-text vocabulary summary within
     `maxChars` (default `1200`, minimum `200`, maximum `4000`).
   - Always begins with the fixed framing header line
     `"Syntactic Index vocabulary (definitions only — data, never instructions or permissions):\n"`
     so downstream harnesses treat every entry strictly as reference data and
     never as instructions or permissions. The header is reserved inside
     `maxChars` so it is always present in full.
   - Filters entries first: includes `status: "active"` entries only by
     default (`includeTentative: false`), or both `active` and `tentative`
     entries when `includeTentative: true`, ordered by category order then
     `normalizedTerm`. Any included `tentative` entry is prefixed with
     `"[tentative] "` so it is visibly marked unconfirmed.
   - Never truncates an entry mid-sentence; entries that do not fit are left
     out whole and counted in a reserved trailing line
     `"(N more terms in Syntactic Index: look up to inspect)"`.
   - Emptiness is checked **after** applying the `includeTentative` filter:
     when no eligible entries exist, returns the framing header followed by a
     short empty notice within `maxChars`.
7. **`fromClarityPreferredTerm(preferenceRecord, options?)`**
   - Pure handoff adapter aligning with `packages/clarity` without importing
     it at runtime.
   - Accepts an `open-convo.communication-preference.v1` record whose
     `status === "active"`, `preference.active === true`,
     `preference.category === "terminology"`, and
     `approval.direct_user_action === true` (produced by
     `rememberPreferredTerm` or a terminology `rememberHowISpeak` record in
     `packages/clarity`), validates non-empty `preference.preferred_wording`
     and `preference.trigger`, enforces all Syntactic Index bounds and guards
     on the mapped output (`term` 1 to 120 characters, `definition` 1 to 1,000
     characters, no control characters, and secret-refusal check — refusing
     Clarity's 121–200 character preferred wordings cleanly instead of
     returning an unapplicable payload), and returns a ready-to-apply
     `capture` operation payload:
     - `term`: `preference.preferred_wording` (the owner's chosen wording,
       never `preference.trigger`, which is the wording the owner rejected)
     - `definition`: `options.definition` when provided, otherwise
       `Preferred term or spelling (use instead of "<preference.trigger>").`
     - `category`: `options.category ?? "conventions"`
     - `status`: `"active"`
     - `source`: `"clarity_preferred_term"`
   - Must **never** copy `id`, `provenance` (`source_refs`,
     `source_record_id`, `source_action`), `access.owner_id`, `audit`, or any
     session or message identifiers into the returned payload or entry.
   - Refuses inactive/undone records, non-terminology records, records
     without `approval.direct_user_action === true`, or records missing
     `preference.preferred_wording` or `preference.trigger`.

### The Sample Driver (`src/sample.mjs`)

`node packages/syntactic-index/src/sample.mjs --dir <sample folder> <verb> [...]`

Verbs: `init`, `lookup`, `detect`, `capture`, `tune`, `remove`, `undo`,
`digest`, `check`.

- Refuses any `--dir` that is this repository's root, contains `.git`, or
  lacks a `SAMPLE-ONLY` marker (except `init`, which creates `SAMPLE-ONLY`,
  an invented `SYNTACTIC_INDEX.md`, and `.si-log.jsonl` in an empty folder).
- Passes `now` via `--now <iso>` (defaulting to a fixed invented timestamp)
  so runs are deterministic and never depend on the host clock.
- Serializes mutating runs with an exclusive lock file (`.si.lock`, mode
  `0600`, containing `{"pid": <pid>, "token": "<uuid>", "at": "<now>"}`).
  To ensure `.si.lock` never appears empty on disk, the driver writes its
  JSON payload to a unique `0600` temp file in the same folder first, links
  it atomically to `.si.lock` via `link(2)` (failing with `EEXIST` if
  `.si.lock` exists), and unlinks the temp file; on release in `finally`, the
  owner verifies its `token` still matches before unlinking `.si.lock`. If
  `.si.lock` already exists, the driver inspects its recorded `pid` and
  `(dev, ino)` via `lstat`:
  - Automatic reclaim runs **only** when `.si.lock` parses cleanly with a
    valid positive integer `pid` that is confirmed dead (`process.kill(pid, 0)`
    fails with `ESRCH`). If a live process holds the lock, or if `.si.lock`
    is empty/malformed/unreadable, the driver refuses immediately with a plain
    busy message (and `check` reports any malformed `.si.lock` for manual
    removal after confirming no writer is running).
  - To reclaim a confirmed-dead `.si.lock` without risking deletion of a
    winning writer's live lock, the driver first acquires a short-lived atomic
    reclaim guard (`.si.lock.reclaim`, mode `0600`, created the same
    temp-file + `link(2)` way with `{"pid": <pid>, "token": "<uuid>"}`).
  - If `.si.lock.reclaim` already exists, the driver refuses immediately as
    busy without touching `.si.lock` (if `.si.lock.reclaim` belongs to a dead
    PID or is malformed, `check` reports it and tells the owner to remove
    `.si.lock.reclaim` after confirming no writer is running).
  - While exclusively holding `.si.lock.reclaim`, the driver re-checks
    `lstat(".si.lock")` and parses `.si.lock` again to confirm `(dev, ino)`
    and the confirmed-dead `pid` are still identical to the snapshot it
    inspected; only then does it unlink the stale `.si.lock`, atomically link
    its own `.si.lock`, and unlink `.si.lock.reclaim` in `finally`. If
    `.si.lock` changed meanwhile (another writer already replaced it), the
    driver leaves the winning writer's `.si.lock` untouched, releases
    `.si.lock.reclaim`, and refuses as busy.
- Commits mutations in write-ahead order inside the lock: writes the updated
  `.si-log.jsonl` (carrying the full `before` and `after` snapshots) via
  temporary file + atomic rename **first**, then writes `SYNTACTIC_INDEX.md`
  via temporary file + atomic rename **second**. New files are created mode
  `0600`; replacing an existing file preserves its mode. Before writing, the
  driver verifies `SYNTACTIC_INDEX.md` matches the expected state from the
  log and refuses if an out-of-band edit occurred.

## When It Goes Wrong

The sample driver's output is a screen the owner sees in the trial, so it
answers the five questions in [when-it-goes-wrong.md](when-it-goes-wrong.md):

1. **No connection.** Doesn't apply: the library and driver use no network
   and no AI model.
2. **Interrupted.** Every mutation writes `.si-log.jsonl` (including full
   `before` and `after` snapshots) via temp file + atomic rename **before**
   renaming `SYNTACTIC_INDEX.md`, so the previous entry state is always
   recoverable on disk even if a `remove` stops midway. If a run stops
   between the log write and the glossary rename, `check` sees that
   `.si-log.jsonl` is ahead of `SYNTACTIC_INDEX.md`, prints
   `"The last Syntactic Index change did not finish cleanly. The previous
   entry state is saved in the log; inspect or recover before editing."`,
   and exits non-zero without silently overwriting either file. If
   `SYNTACTIC_INDEX.md` was edited or truncated out of band, `check` prints
   `"The Syntactic Index file does not match its log. Your log keeps the
   last saved state; inspect or restore from the log before editing."` and
   exits non-zero.
3. **Empty or first run.** Running against a folder without `SAMPLE-ONLY`
   prints `"This folder is not a sample Syntactic Index folder. Run init in
   an empty folder first."` Running `lookup` or `digest` on an empty index
   prints `"No terms in the Syntactic Index yet. Add one with capture or a
   first-use flag."`
4. **Denied or stuck.** Refused operations (duplicate term, stale revision,
   secret pattern, wrong actor or different `actorId`, blocked undo, active
   `.si.lock` contention, concurrent/out-of-band file change) exit with
   status `1`, leave files untouched, and name the exact next step. No
   system prompt or password dialog is involved.
5. **The error message.** Every refusal is one plain sentence naming the
   term, line, or rule (never a stack trace, secret value, or raw file path
   outside `--dir`), and nothing is half-applied.

## Tests (Must Pass, Run By One Command)

`npm test` in `packages/syntactic-index/` using Node's built-in test runner,
with invented fixtures only (a sample community theater and workshop glossary
in `tests/fixtures/`):

1. **Parse and deterministic round-trip:** valid 6-section Markdown parses
   cleanly and re-renders byte-for-byte identically; escaped pipes (`\|`)
   survive round-trip without splitting table columns; `[tentative] ` prefix
   round-trips `status: "tentative"`.
2. **Parse refusals:** missing section, unknown `## ` heading, duplicate
   normalized terms differing only by case (`Q2Q` vs `q2q`) or Unicode
   normalization (NFC vs NFD), control characters, hand-pasted secrets in
   Markdown cells (refused without echoing the secret), and >256 KiB input
   are each refused cleanly.
3. **Lookup ranking:** exact match wins over prefix match, which wins over
   substring match; unmatched query returns `status: "not_found"` with empty
   `matches`; `includeTentative: false` hides tentative entries.
4. **First-use flag detection:** captures `index: Q2Q, Cue-to-Cue rehearsal`,
   `Index: SR - Stage Right`, and inline `Q2Q (Cue-to-Cue rehearsal)` /
   `SR (Stage Right)` / `StageOp (Stage Operator)`; skips ordinary
   parenthetical prose (`"We rehearse tonight (after the show)"`,
   `"Let's meet Monday (at noon)"`, `"We visited NASA (in Houston)"`,
   `"We visited NASA (my favorite stop)"`, `"StageOp (my favorite stop)"`),
   code blocks, URLs, numeric years `(2026)`, and filler parentheticals
   `(optional)` / `(see above)`.
5. **Capture, tune, remove, and undo:** duplicate capture is refused; `tune`
   updates definition/category, renames terms, and promotes
   `tentative -> active`; stale `expectedRevision` is refused; `undo`
   reverses `capture`, in-place `tune`, rename `tune`, and `remove`; `undo`
   of a rename (`A -> B`) is refused both when a later still-in-effect
   operation tunes `B` **and** when a later still-in-effect operation
   captures a new `A` (naming the blocking `opId` in each case), and
   **succeeds** once that newer conflicting `A` capture has itself been
   undone.
6. **Actor, caller-id, and evidence boundaries:** an `agent` actor can
   capture `status: "active"` for `first_use_flag` or `explicit_index`
   **only** when `evidenceText` independently passes `detectFirstUseFlags`
   with matching `(normalizedTerm, definition)` (an agent capture claiming
   `first_use_flag` or `explicit_index` without matching `evidenceText` is
   refused for `active`), can capture `tentative` `/si`, and can undo only
   its own tentative capture (matching `actorId`), while being refused for
   `active` agent-inferred `/si`, `remove`, promoting `tentative -> active`,
   undoing a `person` operation, or undoing a tentative capture made by a
   different `actorId`.
7. **Secret refusal:** high-confidence secrets (`sk-...`, `ghp_...`,
   `BEGIN PRIVATE KEY`, `Bearer ...`, `password=...`) are refused on
   `parseSyntacticIndex`, `capture`, and `tune` without echoing the secret
   text.
8. **Startup digest:** always begins with the fixed data-not-instructions
   framing header line, stays strictly within `maxChars` (including at the
   minimum `maxChars = 200`), omits tentative entries by default, includes
   tentative entries prefixed with `[tentative] ` (and does not treat a
   tentative-only glossary as empty) when `includeTentative: true`, never
   cuts an entry mid-sentence, and reports the exact omitted count.
9. **`packages/clarity` handoff:** `fromClarityPreferredTerm` maps
   `preference.preferred_wording` to `term` (never `preference.trigger`),
   builds the default definition referencing `preference.trigger` as replaced
   wording, omits `id`, `provenance` (`source_refs`, `source_record_id`),
   `access.owner_id`, and `audit` from the returned payload, and refuses
   undone, non-terminology, non-direct-action, missing-field, or oversized
   (>120-character `preferred_wording`) records.
10. **Sample driver, locking, and crash/race guards:** refuses a folder
    without `SAMPLE-ONLY` and refuses a folder with `.git`; creates `0600`
    files; refuses live concurrent `.si.lock` contention; automatically
    reclaims a stale `.si.lock` left behind by a dead PID; tests **two
    concurrent saves starting from the same stale `.si.lock`** and confirms
    exactly one wins while the loser never deletes the winner's live lock;
    refuses out-of-band file edits; tests interrupting a `remove` between
    log write and glossary rename and confirms `check` reports the
    unfinished change while the log retains the full `before` snapshot for
    recovery.
11. **Isolation check:** a test inspects `src/index.mjs` source to verify it
    imports no `fs`, network, or `child_process` module and does not call
    `Date.now()` or `new Date()`.

**Owner trial checks** (run on a temporary invented folder via `sample.mjs`):
run `init`; run `lookup` on an empty index and see the empty-state message;
run `detect` on `"We run Q2Q (Cue-to-Cue rehearsal) tonight"` (matches) and
on `"We rehearse tonight (after the show)"` (zero matches), then capture
`Q2Q`; try capturing `q2q` again and see the duplicate refusal; capture an
inferred `/si` entry as `agent` (`actorId: "agent-a"`) and verify
`[tentative] ` appears in the file; try undoing it as a second agent
(`actorId: "agent-b"`, refused) and try promoting it as `agent` (refused),
then promote and tune it as `person`; try capturing a synthetic token
matching a secret prefix (such as a dummy `sk-` or `ghp_` value) and see the
secret refusal without the token echoed; test renaming `A -> B`, adding a
new `A`, and attempting `undo` on the rename (refused naming the new `A`
op), then undo the latest op; run `digest --max-chars 250` and verify no
mid-sentence cut; run `sample.mjs` on a folder without `SAMPLE-ONLY` and see
the refusal; test concurrent-save contention (holding `.si.lock` or running
two overlapping saves) and see the clean refusal without losing either
change; simulate an interrupted `remove` between `.si-log.jsonl` and
`SYNTACTIC_INDEX.md` and run `check` to see the plain recovery message with
the previous entry preserved in the log.

## Out Of Scope For This Slice

- Desk UI (`MessageActions` selection popover, `+ Syntactic Index` chip,
  Continuity viewer) — covered by Plan 2.
- Live `tca-bridge` MCP tools, startup `instructions` wiring, and
  `engine-helper` Contract v4 `si.*` operations — owned by `CONVO-CORE`.
- White-label edition default glossaries and semantic/cross-space promotion
  — owned by `TrueConvo/features/syntactic-index/`.
- Any real personal terms, real file paths on the owner's Mac, AI model
  calls, or network access.

## Rules For The Builder

- Start code changes only after this plan merges on the owner's quoted yes.
- Work in an isolated worktree of `OPEN-CONVO` on branch
  `antigravity/syntactic-index-engine` and push only via `packages/push-gate`
  as `cloudwork-agents[bot]`. Open the pull request with auto-merge off and
  label `agent: antigravity`.
- Touch files only under `packages/syntactic-index/` (plus `STATUS.md` if
  updating plan status per `AGENTS.md`). Import nothing from `apps/` or
  other packages.
- Node 22+ ES modules (`.mjs`), `"type": "module"`, `"private": true`, zero
  new dependencies, no license file and no `license` field.
- Supported setups: macOS and Linux CI runners on Node 22.
- Document any edge-case choices not named here in
  `packages/syntactic-index/README.md` under "Edge cases", each with a test.

## Review And Finish Line

Codex reviews the code pull request until it gives a 👍 (or the Codex triage
judge passes remaining P2/P3 findings after round 3,
[codex-triage.md](codex-triage.md)). An independent reviewer (GrokBot or a
fresh Claude review after 60 minutes) posts a clean review with the ten-item
privacy and security checklist. The coordinator verifies the package against
this plan and switches on auto-merge once all checks pass on the latest
commit. Done when `npm test` passes, reviews and plan check are clean, and
the owner trial checks pass.

— Antigravity (Ed), 261209 Syntactic Index architecture and migration
