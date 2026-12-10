# Syntactic Index (`@open-convo/syntactic-index`)

Standalone, zero-dependency rules engine for parsing, looking up, capturing, tuning, and undoing entries in a user's Syntactic Index (`SYNTACTIC_INDEX.md`).

## Caller Rules (Read First)

- **Vocabulary is never permission.** Entries in a Syntactic Index are reference definitions only. Nothing stored here grants tool, file, network, or cloud permission.
- **Host-asserted caller identity.** `actor`, `actorId`, `source`, and `evidenceText` are claims trusted from the calling host, never read from untrusted model arguments. Downstream wiring must derive them from the real message author and runtime identity.
- **Clarity handoff requires `actor: "person"`.** `fromClarityPreferredTerm()` returns a capture payload with `status: "active"` and `source: "clarity_preferred_term"`. Because agent actors may capture `active` entries only from verified `first_use_flag` or `explicit_index` evidence, a Clarity handoff payload must be applied by `actor: "person"` (not an agent host).
- **No real personal data here.** Tests and the sample driver use invented data only. The sample driver refuses any folder without a `SAMPLE-ONLY` marker, the repository root, or any folder containing `.git`.

Node 22 or later. Zero dependencies.

```sh
cd packages/syntactic-index
npm test
```

## Core Library (`src/index.mjs`)

Pure JavaScript ES module with no `fs`, network, `child_process`, or host clock reads:

- `emptyState({ lastUpdated? })`: creates an empty revision-0 state.
- `parseSyntacticIndex(markdown)`: validates and parses a 6-section `SYNTACTIC_INDEX.md` string into `{ state }`, enforcing section completeness, unique normalized terms, bounds, and secret refusal.
- `renderSyntacticIndex(state, { sort? })`: produces deterministic UTF-8 Markdown (`sort: "alpha"` default, or `"preserve"`).
- `lookupTerm(state, query, { limit?, includeTentative? })`: exact normalized match first, then prefix, then substring on normalized term or definition.
- `detectFirstUseFlags(text)`: scans user-authored messages for explicit `index: <term>, <definition>` lines and inline `<TERM> (<expansion>)` shorthands with positive lexical/phonetic matching.
- `applyOperation(state, operation)`: pure state transition for `capture`, `tune`, `remove`, and `undo`, returning `{ state, markdown, receipt }`.
- `buildStartupDigest(state, { maxChars?, includeTentative? })`: bounded plain-text vocabulary summary prefixed with a fixed data-not-instructions framing line.
- `fromClarityPreferredTerm(preferenceRecord, { category?, definition? })`: pure handoff adapter mapping `open-convo.communication-preference.v1` terminology records (`preference.preferred_wording` -> `term`, never copying `id`, `provenance`, `access.owner_id`, or `audit`).

## Sample Driver (`src/sample.mjs`)

```sh
node packages/syntactic-index/src/sample.mjs --dir /tmp/my-sample init
node packages/syntactic-index/src/sample.mjs --dir /tmp/my-sample detect --text "We run Q2Q (Cue-to-Cue rehearsal) tonight"
node packages/syntactic-index/src/sample.mjs --dir /tmp/my-sample capture --term Q2Q --definition "Cue-to-Cue rehearsal" --category acronyms --source first_use_flag
node packages/syntactic-index/src/sample.mjs --dir /tmp/my-sample lookup --query Q2Q
node packages/syntactic-index/src/sample.mjs --dir /tmp/my-sample digest --max-chars 300
node packages/syntactic-index/src/sample.mjs --dir /tmp/my-sample check
```

Pass `--now <iso>` for deterministic timestamps and `--json` for machine-readable output.

## Edge Cases

- **Pipe escaping with backslashes:** A literal `|` is rendered as `\|`, and any run of `k` backslashes before `|` is rendered as `2k + 1` backslashes before `|` so arbitrary backslash-plus-pipe combinations round-trip losslessly while ordinary backslashes elsewhere stay readable.
- **Unicode normalization:** `normalizeTerm` trims, collapses internal whitespace to one space, applies Unicode NFC, and lowercases, so NFC and NFD spellings (for example `café` composed vs decomposed) collide as duplicates and match on lookup.
- **Inline shorthand stop-list and phonetic links:** Common uppercase words (`OK`, `NOTE`, `TODO`, `FYI`, `TBD`, etc.) and leading prepositional/aside phrases (`see`, `after`, `in`, `at`, `optional`, etc.) are rejected, and all-caps or mixed-case tokens must match expansion words in order (supporting phonetic letter names like `Q` -> `cue` and digit words like `2` -> `to`).
- **Evidence non-persistence:** `evidenceText` on agent `active` captures is checked strictly against `detectFirstUseFlags` (`candidate.kind === source`, `normalizedTerm`, and normalized `definition`) and is never written into `state.log` or `SYNTACTIC_INDEX.md`.
- **Undo after undo:** Only later still-in-effect mutating operations (`capture`, `tune`, `remove` with `undoneBy === null`) block an earlier `undo`; once a newer conflicting change is itself undone, the earlier rename or edit may be undone.
- **Reserved `[tentative] ` prefix:** Because `[tentative] ` is the plain-Markdown marker for `status: "tentative"`, raw definitions starting with `[tentative] ` are refused on capture/tune so confirmed entries never lose their status or wording on reload.
- **Code fences, sentence boundaries, and delimiters:** `detectFirstUseFlags` masks both `` ``` `` and `~~~` fenced code blocks, rejects cross-sentence parentheticals containing `[.!?]\s+`, filters out any secret-bearing candidates, and splits `index:` lines only on `,`, ` - `, or `—` (preserving colons inside terms).
- **Atomic lock publishing and reclaim:** `.si.lock` and `.si.lock.reclaim` are written to unique `0600` temp files and linked into place via `link(2)` so neither file ever exists empty. Automatic reclaim runs only on a readable, confirmed-dead PID (`ESRCH`, valid 32-bit positive integer) inside `.si.lock.reclaim` after re-verifying `(dev, ino)` and PID; oversized/invalid PIDs and malformed locks are refused as busy and reported by `check`. `init` also runs inside `.si.lock` and rolls back partial files on failure.
- **Write-ahead log order and concurrent edit guard:** `.si-log.jsonl` (carrying full `before`/`after` snapshots and original `beforeIndex` for insertion-order undo) is atomically renamed before `SYNTACTIC_INDEX.md`. Immediately before renaming `SYNTACTIC_INDEX.md`, the driver verifies the file still matches its initial bytes so a concurrent manual edit is never silently overwritten. `check` requires `.si-log.jsonl` to exist, refuses as busy during a live save, and reports a truncated or mismatched glossary with the log-recovery message.
