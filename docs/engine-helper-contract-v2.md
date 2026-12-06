# Engine Helper Contract, Version 2

The wire between True Convo Test and the engine helper when memory is enabled:
the runs doorbell from [Contract v1](engine-helper-contract.md) plus bounded,
human-only operations for the shared encrypted memory vault. Plan:
[docs/plans/engine-join-memory.md](plans/engine-join-memory.md). The shared
invented test cases are [engine-helper-v2.json](engine-helper-v2.json); both
sides must pass every one.

Contract v1 (`engine-helper-contract.md` and `engine-helper-v1.json`) stays
unchanged in default mode (`--contract 1` or no `--contract` flag) so existing
Runs wiring and tests remain green during the transition.

Nothing here connects the app to the v2 helper. Pull request 2 of the plan
does that.

## The Process

- The app starts the helper in Contract v2 mode as:
  `node <helper path> --contract 2 --db <test logbook path> --vault <test vault dir> --memory-db <test memory db path> --keys <memory|test-keychain|keychain>`
  with every required flag explicit (and no unknown or duplicate flags), in its
  own process group, under the macOS network block (`sandbox-exec` with
  `(deny network*)`). Verified on macOS: `/usr/bin/security` Keychain IPC works
  unchanged under the existing network-block profile.
- `--keys` chooses the key provider explicitly:
  - `memory`: process-local RAM keys for single-process unit tests and pinned
    vector replay only; never shared across processes.
  - `test-keychain`: macOS Keychain under the dedicated test service
    `convo-core.memory-key.test`. True Convo Test hardcodes this mode so test
    memories stay completely isolated from real memories.
  - `keychain`: real macOS Keychain service `convo-core.memory-key`. Never
    selectable in True Convo Test; reserved for real-app promotion after the
    owner's trial.
- The helper reads standard input and writes standard output, one JSON object
  per line, UTF-8, ending in a newline. It writes nothing else to standard
  output, and standard error stays empty in normal running. Invalid CLI flags
  write one line to standard error and exit with code `2`.
- One request at a time: the app sends a request and waits for its reply before
  sending the next. The helper answers in order.
- The helper opens the logbook read-only, opens `--memory-db` read-only
  (returning `0` records cleanly if absent, never creating the file or parent
  directories), and opens `--vault` with `createIfMissing: false` (never
  creating a vault behind the user's back). Symlinks in `--vault`,
  `store.json`, `state.sealed`, or `--memory-db`, or a non-directory `--vault`,
  are refused as `vault-unreadable`.
- The helper ends after replying to `bye`, and ends by itself when its standard
  input closes. It ignores any line that follows `bye`.
- No reply within five seconds counts as stuck: the app ends the process group
  (plan, "When It Goes Wrong").
- `--test-stop-answering` makes the helper read and never answer. It exists
  only so the app's stuck handling can be proved. The app never passes it
  outside that proof.

## The Envelope

Requests have exactly `{v, requestId, operation, payload}`:

- `v` is `2`. Sending `v: 1` or any other version to a `--contract 2` helper is
  refused with `unsupported-version`.
- `requestId` is a non-empty string of at most 128 characters. The app uses a
  lowercase UUIDv4.
- `operation` is one of the 21 operations below (the 4 v1 operations plus 17
  `memory.*` operations).
- `payload` is an object. Request payloads may never pass an `actor` field
  (`unknown-field`); the helper stamps `actor: "person"` internally on every
  mutating operation and runs it through `packages/memory-spaces`.

A request line over 64 KiB (UTF-8 bytes) is refused (`payload-too-large`)
without being parsed.

Replies have `v: 2`, echo `requestId` and `operation`, and add `outcome`:

- `ok`, with the operation's fields below.
- `refused`, with exactly one more field, `reason`. A refused request changes
  nothing on disk.

When the line isn't JSON or has no usable `requestId`, the reply's `requestId`
is `null` (or clipped to 128 characters when a string `requestId` was present on
a malformed envelope); `operation` is `null` when it couldn't be read.

Refusal reasons:

```
malformed-envelope unsupported-version unknown-operation unknown-field
invalid-payload payload-too-large run-not-found logbook-missing
logbook-unreadable vault-missing vault-locked vault-unreadable vault-busy
revision-conflict proposal-not-found memory-not-found sensitive-requires-save
rule-refused
```

Unknown fields in the envelope or payload are refused (`unknown-field`), never
ignored. The app treats any reason it doesn't know as a plain "the engine
refused that" and doesn't retry automatically.

## Core And Runs Operations

| Operation | Payload | Fields added to an `ok` reply |
| --- | --- | --- |
| `hello` | `{}` | `name`, `helperVersion`, `contractVersion: 2`, `operations` (all 21 names), `logbook` (`ready`, `missing`, or `unreadable`), `memoryVault` (`ready`, `missing`, `locked`, or `unreadable`), `vaultRevision` (non-negative integer when `memoryVault` is `ready`, else `null`) |
| `runs.list` | `{limit?}`: safe integer 1..200, default 50 | Same fields and limits as Contract v1 (`logbook`, `runs`, `truncated`) |
| `runs.get` | `{runId}`: string 1..200 chars | Same fields and limits as Contract v1 (`run`, `steps`, `events`, `truncated`) |
| `bye` | `{}` | none; the helper closes its handles and exits |

## Memory Read Operations

When the configured vault folder has no `store.json` yet (`vaultStatus:
"missing"`), `memory.overview`, `memory.list`, `memory.inbox`, `memory.trash`,
and `memory.search` return `outcome: "ok"` with `vaultStatus: "missing"`,
`vaultRevision: null`, and empty lists (`abstained: true` for `memory.search`)
— the first-run case, not an error. `memory.get` refuses with `vault-missing`.
A locked vault (`vault-locked`) or damaged/symlinked/unreadable vault
(`vault-unreadable`) is refused on all read operations.

| Operation | Payload | Fields added to an `ok` reply |
| --- | --- | --- |
| `memory.overview` | `{}` | `vaultStatus` (`ready` \| `missing`), `vaultRevision` (integer or `null`), `spaces` (at most 20 `{id, name, kind}` items), `projects` (at most 500 `project -> spaceId` mappings), `counts: {memories, inbox, trash, records}` |
| `memory.list` | `{space?, limit?}` (`limit`: safe integer 1..200, default 100) | `vaultStatus`, `vaultRevision`, `memories` (bounded memory cards), `truncated` |
| `memory.get` | `{memoryId}` (non-empty ID, 1..128 chars, no control chars) | `vaultRevision`, `memory` (memory card plus `history` and `recentUndoableOps`), `truncated` |
| `memory.inbox` | `{limit?}` (`limit`: safe integer 1..200, default 100) | `vaultStatus`, `vaultRevision`, `proposals` (bounded proposal cards), `truncated` |
| `memory.trash` | `{limit?}` (`limit`: safe integer 1..200, default 100) | `vaultStatus`, `vaultRevision`, `items` (bounded trash items), `truncated` |
| `memory.search` | `{query, space?, limit?}` (`query`: non-blank string 1..300 chars, no NUL; `limit`: safe integer 1..50, default 10) | `vaultStatus`, `vaultRevision`, `abstained` (boolean; `true` on `NO_VERIFIED_RECORD` or missing vault), `hits` (bounded search hits), `truncated` |

Notes on read shapes and validation:

- Passing an unknown `space` to `memory.list` or `memory.search` when the vault
  is `ready` is refused with `rule-refused`.
- `memory.search` runs synchronous keyword-only search under `NetworkBlockRule`
  (zero Ollama or network calls), with owner visibility (`PERSON`) and explicit
  `confirmed` labels.
- **Memory card** (in `memory.list`, `memory.get`, and write replies):
  `{id, text, space, subject, shares, cloud, sensitive, label, quote, recordId, keptAt, pinned, historyCount, latestUndoableOpId}`.
  `latestUndoableOpId` is the newest non-reversed undoable op ID for that memory,
  or `null`.
- **`memory.get` detail additions:**
  - `history`: up to 50 newest `{text, actor, at}` entries (matching
    `packages/memory-spaces`).
  - `recentUndoableOps`: up to 20 newest-first `{opId, type, at}` entries of
    non-reversed undoable ops for that memory.
- **Proposal card** (in `memory.inbox`):
  `{id, kind, text, targets, space, subject, sensitive, proposedBy, quote, recordId, source, sourceId, line, sourceAt, createdAt}`.
  `source` (`"room" | "job" | "interview" | "chat"`), `sourceId`, `line`, and
  `sourceAt` (the source record's timestamp) are read from `memory.db` by
  `recordId` so the Memory Inbox can show where and when the person said the
  quote before Keep, Edit, or Drop; each is `null` if the source record is
  absent from `memory.db`.
- **Trash item** (in `memory.trash`):
  `{id, text, forgottenAt, daysRemaining, forgetOpId}`. `daysRemaining` is
  clamped `0..30`. `forgetOpId` is the latest non-reversed `forget` op ID while
  within the 30-day window, or `null` once expired.
- **Search hit** (in `memory.search`):
  `{kind: "memory" | "record", id, text, quote, source, sourceId, line, at, author, authorKind, space, confirmed, cloud}`.

## Human-Only Memory Write Operations

Every write operation requires `expectedRevision` (a safe non-negative integer
matching the current `vaultRevision` on disk under the exclusive `state.lock`).
If another process updated the vault first, the write refuses with
`revision-conflict` without modifying disk. Every successful write increments
`vaultRevision` by `+1` and returns the new `vaultRevision`.

Operations backed by undoable `packages/memory-spaces` op types (`keep`,
`correct`, `forget`, `share`, `move`, `allowCloud`) return `undoableOpIds`
ordered **newest-first (reverse application order)** so multi-step actions
(such as `memory.decide` with `action: "edit"` returning `[correctOpId,
keepOpId]`, or merging duplicates) can be undone step-by-step in order without
dependency refusals. Non-undoable operations (`memory.restore` and
`memory.decide` with `action: "drop"`) return `undoableOpIds: []`; re-forgetting
a restored memory uses `memory.forget`. Metadata writes (`memory.pin`,
`memory.spaceAdd`, `memory.projectAssign`) are not logged as `memory-spaces`
undo ops and omit `undoableOpIds`.

| Operation | Payload (besides `expectedRevision`) | Fields added to an `ok` reply |
| --- | --- | --- |
| `memory.decide` | `{proposalId, action: "keep" \| "edit" \| "drop", text?, space?, subject?, save?}` | `vaultRevision`, `undoableOpIds`, `memory` (memory card, or `null` when dropped or when a `retire` proposal is kept) |
| `memory.correct` | `{memoryId, text}` | `vaultRevision`, `undoableOpIds` (`[opId]`), `memory` |
| `memory.forget` | `{memoryId}` | `vaultRevision`, `undoableOpIds` (`[forgetOpId]`) |
| `memory.restore` | `{memoryId}` | `vaultRevision`, `undoableOpIds: []`, `memory` |
| `memory.undo` | `{opId}` | `vaultRevision`, `undoneOpId` |
| `memory.allowCloud` | `{memoryId}` | `vaultRevision`, `undoableOpIds` (`[opId]`), `memory` |
| `memory.share` | `{memoryId, spaceId}` | `vaultRevision`, `undoableOpIds` (`[opId]`), `memory` |
| `memory.move` | `{memoryId, spaceId, subject?}` | `vaultRevision`, `undoableOpIds` (`[opId]`), `memory` |
| `memory.pin` | `{memoryId, pinned: boolean}` | `vaultRevision`, `memory` |
| `memory.spaceAdd` | `{id, name, kind: "business" \| "family"}` | `vaultRevision`, `space` (`{id, name, kind}`) |
| `memory.projectAssign` | `{project, spaceId: string \| null}` | `vaultRevision`, `projects` (bounded `project -> spaceId` map) |

Payload rules enforced before opening the vault (`invalid-payload`):

- IDs (`memoryId`, `proposalId`, `opId`): non-blank string, 1..128 chars, no
  ASCII control characters other than `\t`, `\n`, `\r`
  (`[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]`).
- `space` / `spaceId` / space `id`: matches `/^[a-z0-9-]{1,80}$/`.
- `subject`: matches `/^[a-z][a-z0-9-]{0,63}$/` and is not `"index"`.
- `text`: non-blank string, at most 2,000 chars, no NUL.
- Space `name`: non-blank string, at most 120 chars, no NUL.
- `project`: non-blank string, at most 200 chars, no NUL; trimmed value must
  not be `"__proto__"`, `"constructor"`, or `"prototype"`.
- `memory.decide`: `action: "edit"` requires at least one of `text`, `space`,
  or `subject`; `action: "drop"` forbids `text`, `space`, `subject`, and
  `save`. Keeping or editing a `sensitive` proposal without `save: true` is
  refused with `sensitive-requires-save`.
- `memory.allowCloud` is explicitly one-way; reversing it uses `memory.undo` on
  the returned op ID.

## Limits

Every reply line stays within 1 MiB (1,048,576 UTF-8 bytes, newline excluded):

- Field clipping: memory/proposal/trash/history `text` at 2,000 chars; search
  hit `text` at 1,000 chars; `quote` at 1,000 chars; `proposedBy`, `author`,
  `actor`, and space `name` at 120 chars; proposal `source` at 80 chars;
  `sourceId` and project keys at 200 chars; `shares` and `targets` at 20
  entries; `spaces` at 20 entries; `projects` at 500 entries.
- List bounds: `memory.list`, `memory.inbox`, and `memory.trash` cap at 200
  items (default 100); `memory.search` caps at 50 hits (default 10). If the
  serialized reply would exceed 1 MiB, trailing items are trimmed until it fits
  and `truncated: true` is set.
- `memory.get` bounds: at most 50 history entries (newest kept) and 20
  `recentUndoableOps` (newest first). If the reply would still exceed 1 MiB,
  oldest history entries then oldest undoable ops are dropped and `truncated:
  true` is set.
- The app reads at most 1 MiB plus 64 KiB per reply line; a longer line is a
  bad reply and ends the helper.

## What Never Crosses The Wire

- Raw Keychain material, encryption keys, recovery keys, or sealed embeddings.
- Raw error messages, Node stack traces, SQLite error strings, or local vault /
  database file paths.
- Logbook event payloads (prompts, replies, command output) or run workdirs.
- Anything from the real memory vault (`~/.tca/memory-vault`), real memory
  database (`~/.tca/memory.db`), real logbook (`~/.tca/trace.db`), or real
  Keychain service (`convo-core.memory-key`) when running in True Convo Test.

The shared test cases plant sentinel strings (`MUST-NOT-APPEAR`), a real
recovery key, raw key hex, sealed embeddings, and temp paths in the fixture
world and verify none of them appear in any reply.

## The Shared Cases

[engine-helper-v2.json](engine-helper-v2.json) holds 48 invented cases run
sequentially at fixed clock `2026-01-10T12:00:00.000Z` against four
deterministic invented fixtures (`sample`, `missing`, `locked`, `unreadable`).
They cover `hello`, `runs.list`, `runs.get`, `bye`, every one of the 17
`memory.*` operations, multi-step `undoableOpIds` ordering, `daysRemaining` and
`forgetOpId` in Trash, `memory.undo` on `allowCloud` and `forget`, 13 refusal
reasons (including `unsupported-version` for `v: 1`, `unknown-field` for
`actor`, `revision-conflict`, `sensitive-requires-save`, `vault-missing`,
`vault-locked`, `vault-unreadable`, `proposal-not-found`, `memory-not-found`,
and `rule-refused` — covering every v2 memory refusal except multi-process
`vault-busy`, which is covered by CONVO-CORE lock tests, while v1 logbook and
line-size refusals remain covered in `engine-helper-v1.json`), and
`MUST-NOT-APPEAR` / secret hygiene.

- The engine replays every case through its helper and pins the file's SHA-256,
  so a change on one side fails the other's tests until both change together.
  The 48-case file's SHA-256 is
  `771de578f5a6cc1dde69e3fe55b335f1463bc87470879b601aab27c78737bdc6`, pinned in
  the engine's copy (CONVO-CORE commit `080e849`,
  `tca/bridge/scripts/helper-vectors-v2.mts`).
- The Swift side (pull request 2) parses every reply into its own types,
  refuses what its types don't allow, and uses the cases as the replies of its
  fake helper.

Changing the wire means a new contract version, a new cases file, and both
sides updated in step.
