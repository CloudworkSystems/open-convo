# Engine Helper Contract, Version 4

The wire between True Convo Test and the engine helper when encrypted meeting
rooms are enabled: strictly cumulative over
[Contract v3](engine-helper-contract-v3.md) (`runs.*` + `memory.*` +
`decisions.*` + `fence.*`), adding bounded operations for AES-256-GCM encrypted
multi-seat meeting rooms (`rooms.*`: room management, `@name` routing, pure
headless turn planning with read-only Slice 4 fence inputs, crash-safe delivery
tracking, explicit owner retry, lead-opened subthreads, and opt-in legacy
import). Plan: [docs/plans/engine-join-rooms.md](plans/engine-join-rooms.md).

The shared invented test cases are
[engine-helper-v4.json](engine-helper-v4.json) (49 cases); both Node
(CONVO-CORE) and Swift (OPEN-CONVO) must pass every one byte-for-byte.

Contract v1 ([engine-helper-contract.md](engine-helper-contract.md),
[engine-helper-v1.json](engine-helper-v1.json)), Contract v2
([engine-helper-contract-v2.md](engine-helper-contract-v2.md),
[engine-helper-v2.json](engine-helper-v2.json)), and Contract v3
([engine-helper-contract-v3.md](engine-helper-contract-v3.md),
[engine-helper-v3.json](engine-helper-v3.json),
[seatbelt-sbpl-v3.json](seatbelt-sbpl-v3.json)) stay completely unchanged so
existing Runs, Memory, Decision Inbox, and Fence wiring and tests remain green.

Nothing here connects the Mac app or Desk to the v4 helper. Pull requests 2a,
2b, and 3 of the plan do that.

## The Process

- The app starts the helper in Contract v4 mode as:
  `node <helper path> --contract 4 --db <test logbook path> --vault <test vault dir> --memory-db <test memory db path> --decisions-dir <test ledger dir> --decisions-store <test store file> --snapshots-dir <test snapshots dir> --rooms-dir <test rooms dir> --keys <memory|test-keychain|keychain>`
  with every required flag explicit (and no unknown or duplicate flags), in its
  own process group, under the unchanged macOS `NetworkBlockRule`
  (`sandbox-exec` with `(deny network*)`).
- `--rooms-dir` is **required** when `--contract 4` is passed and **rejected**
  (exit code `2`) on `--contract 2` or `3` (Contract v1 retains its untouched
  legacy flag parser).
- `--rooms-dir` MUST be an absolute, non-symlink path outside broad roots
  (`/`, `/Users`, `/private/tmp`, `/tmp`, `/var`, `/private/var`, home root),
  outside protected home folders (`~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.kube`,
  `~/.config`, `~/Library/Keychains`, etc.), outside cloud-synced folders
  (iCloud `Mobile Documents`, `CloudStorage`, `Dropbox`, `OneDrive`, `Google
  Drive`), and strictly non-overlapping (bidirectional APFS case-insensitive
  NFC prefix check) with `--db`, `--vault`, `--memory-db`, `--decisions-dir`,
  `--decisions-store`, `--snapshots-dir`, and every worker `workDir` or
  `readOnly` folder.
- `--rooms-dir` (along with `--db`, `--memory-db`, `--vault`,
  `--decisions-dir`, `--decisions-store`, `--snapshots-dir`, and SQLite
  `-wal`/`-shm`/`.journal.json` sidecars) is automatically included in
  `fence.profile.plan`'s `protectedDirs` and refused as a `workDir` overlap in
  `fence.snapshots.create`, so fenced workers can never read or modify the
  encrypted room safe and project Undo can never roll back room logs.
- `--keys` keeps the exact Contract v2/v3 semantics (`memory`, `test-keychain`,
  `keychain`), using Keychain service `convo-core.rooms-key` (or
  `convo-core.rooms-key.test` under `--keys test-keychain`, refusing non-`*.test`
  service names). When `--keys test-keychain` (or `TCA_TEST_MODE=1`) is active,
  the helper enables True Convo Test path guards and refuses real `~/.tca/*`
  and `~/.dpi/*` paths (resolved through symlinks, including dangling symlinks
  and macOS case-insensitive APFS matching) for `--rooms-dir`, room attachments,
  seat folders, and `readFirst` files, and **hard-refuses `rooms.importLegacy`**
  with `rule-refused`.
- Read and probe operations (`hello`, `rooms.list`, `rooms.get`, and
  `rooms.resume` on a missing store) open strictly with `createIfMissing: false`
  and create **zero** files, directories, or Keychain items on disk.
- `rooms.create` initializes `store.json` (`0600`), the `0700` directory,
  `.metadata_never_index`, fail-closed macOS Time Machine exclusion
  (`tmutil addexclusion`), and the Keychain room key **only** when
  `--rooms-dir` has neither `store.json` nor any `*.sealed` files; if store
  files already exist without a valid key, it fails closed with `rooms-locked`
  or `rooms-unreadable`.
- Multi-process concurrency uses an exclusive lock (`rooms.lock`, `O_CREAT |
  O_EXCL`) with dead-PID reaping on write operations and a read-only `"busy"`
  probe on `hello`.
- Standard input / standard output framing, UTF-8 NDJSON, exit code `2` on bad
  CLI flags, sequential in-order reply queuing, `bye` teardown, tiered 5s /
  60s operation timeouts (60s for the five filesystem-scanning
  `fence.snapshots.*` ops; 5s for standard and `rooms.*` ops), and the
  `--test-stop-answering` proof flag remain identical to Contract v3.

## The Envelope

Requests have exactly `{v, requestId, operation, payload}`:

- `v` is `4`. Sending `v: 1`, `v: 2`, `v: 3`, `v: 5`, or any other version to a
  `--contract 4` helper is refused with `unsupported-version`.
- `requestId` is a non-empty string of at most 128 characters. Wire
  `envelope.requestId` identifies each NDJSON request/reply line; room delivery
  idempotency uses `payload.deliveryRequestId`.
- `operation` is one of the **53 operations** below:
  - 4 core/runs operations from Contract v1 (`hello`, `runs.list`, `runs.get`,
    `bye`)
  - 17 `memory.*` operations from Contract v2 (unchanged payloads and shapes)
  - 7 `decisions.*` operations from Contract v3 (unchanged payloads and shapes)
  - 9 `fence.*` operations from Contract v3 (unchanged payloads and shapes,
    with `--rooms-dir` included in `protectedDirs` and snapshot overlap guards)
  - 16 `rooms.*` operations (`rooms.list`, `rooms.get`, `rooms.say`,
    `rooms.delivery.record`, `rooms.delivery.retry`, `rooms.resume`,
    `rooms.create`, `rooms.member.add`, `rooms.member.remove`, `rooms.attach`,
    `rooms.readFirst.set`, `rooms.label.set`, `rooms.nest.set`,
    `rooms.lead.set`, `rooms.subthread.decide`, `rooms.importLegacy`)
- `payload` is a JSON object. Unknown fields in the envelope or payload are
  refused (`unknown-field`), never ignored.
- A request line over 64 KiB (UTF-8 bytes) is refused (`payload-too-large`)
  without being parsed.

Replies have `v: 4`, echo `requestId` and `operation`, and add `outcome`:

- `ok`, with the operation's fields below.
- `refused`, with `reason` (plus bounded conflict detail fields strictly for
  `undo-conflict` on `fence.snapshots.undo`, unchanged from Contract v3). A
  refused request changes nothing on disk.

Refusal reasons (cumulative over v3):

```
malformed-envelope unsupported-version unknown-operation unknown-field
invalid-payload payload-too-large run-not-found logbook-missing
logbook-unreadable vault-missing vault-locked vault-unreadable vault-busy
revision-conflict proposal-not-found memory-not-found sensitive-requires-save
decisions-unreadable decisions-busy decision-not-found decision-conflict
snapshots-unreadable snapshot-not-found workspace-busy undo-conflict
rule-refused rooms-missing rooms-locked rooms-unreadable rooms-busy
room-not-found room-exists build-deferred-slice-6 reply-too-long
invalid-transition
```

The app treats any reason it doesn't know as a plain "the engine refused that"
and does not retry automatically.

## Core, Runs, Memory, Decisions, And Fence Operations (Cumulative Over v3)

All 4 core/runs operations, 17 `memory.*` operations, 7 `decisions.*`
operations, and 9 `fence.*` operations keep their exact Contract v3 payloads
and reply shapes (with `v: 4`), with `hello` adding the `rooms` probe field:

| Operation | Payload | Fields added to an `ok` reply |
| --- | --- | --- |
| `hello` | `{}` | `name`, `helperVersion`, `contractVersion: 4`, `operations` (all 53 names), `logbook` (`ready` \| `missing` \| `unreadable`), `memoryVault` (`ready` \| `missing` \| `locked` \| `unreadable`), `vaultRevision` (integer or `null`), `decisions` (`ready` \| `missing` \| `unreadable`), `snapshots` (`ready` \| `missing` \| `unreadable`), `rooms` (`ready` \| `missing` \| `locked` \| `unreadable` \| `busy`) |
| `runs.list`, `runs.get`, `bye` | Identical to Contract v3 | Identical to Contract v3 |
| `memory.*` (17 ops) | Identical to Contract v3 | Identical to Contract v3 |
| `decisions.*` (7 ops) | Identical to Contract v3 | Identical to Contract v3 |
| `fence.*` (9 ops) | Identical to Contract v3 (`--rooms-dir` included in `protectedDirs` & snapshot overlap checks) | Identical to Contract v3 |

## Meeting Room Operations (`rooms.*`)

All room IDs, member names, and domain labels match
`/^[a-z][a-z0-9_-]{0,79}$/`. Owner-initiated mutations require
`expectedRevision` (positive safe integer matching the room's monotonic
`roomRevision`) so concurrent windows never silently clobber each other
(mismatches refuse with `revision-conflict`).

| Operation | Authority Surface | Payload | Fields added to an `ok` reply |
| --- | --- | --- | --- |
| `rooms.list` | Native + WebView (read) | `{domain?, parent?, cursor?, limit?}` (`limit`: safe int `1..100`, default `50`; `parent`: roomId or `null`; `cursor`: opaque base64url keyset cursor from previous `nextCursor`) | `rooms` (array of `{roomId, roomRevision, title, lead, memberCount, domains, parent, hasFolder, pendingSubthread}` — metadata only, no message bodies), `truncated` (boolean), `nextCursor` (string or `null`) |
| `rooms.get` | Native + WebView (read) | `{roomId, afterSeq?, limit?}` (`afterSeq`: safe int `>= 0`, default `0`; `limit`: safe int `1..100`, default `50`) | `roomId`, `roomRevision`, `title`, `agentsMayAddress`, `turnBudget`, `turnsUsed`, `lead`, `folder`, `domains`, `parent`, `readFirst`, `origin`, `intent`, `members`, `halted`, `pendingDeliveries`, `unknownDeliveries`, `pendingSubthreads`, `events`, `truncated`, `nextAfterSeq` (integer or `null`) |
| `rooms.say` | Native + WebView (owner text) | `{roomId, body, expectedRevision}` (`body`: non-empty `<= 20_000` chars) | `roomRevision`, `message` (appended owner message event), `unavailable` (unknown/missing `@name` strings), `unrouted` (boolean), `nextDeliveryPlan` (`RoomDeliveryPlan` or `null`), `halted` (pending seat names array or `null`). Refuses `"build this"` with `build-deferred-slice-6` and zero log mutation |
| `rooms.delivery.record` | Native `RoomTurnCoordinator` only | `{roomId, deliveryRequestId, messageSeq, seat, status: "sent" \| "delivered" \| "unknown", body?, error?}` | `roomRevision`, `recorded` (boolean), `replyMessage` (message event or `null`), `subthreadProposed` (`{childId, title, by}` or `null`), `subthreadRefusedReason` (string or `null`), `nextDeliveryPlan` (`RoomDeliveryPlan` or `null`), `halted` (string array or `null`). Refuses `body.length > 20_000` with `reply-too-long` without truncating |
| `rooms.delivery.retry` | Native + WebView (explicit owner Retry) | `{roomId, deliveryRequestId, expectedRevision}` (delivery must currently be in `"unknown"` state) | `roomRevision`, `nextDeliveryPlan` (`RoomDeliveryPlan` reusing the exact `deliveryRequestId` without double-counting the turn budget) |
| `rooms.resume` | Native `RoomTurnCoordinator` only | `{roomId?}` (optional single room; omit to reconcile all rooms; opens with `createIfMissing: false`) | `reconciled` (array of `{roomId, messageSeq, seat, deliveryRequestId}` transitioned from dangling `"sent"` or `"retry-pending"` -> `"unknown"` with `error: "interrupted-before-completion"`), `nextDeliveryPlan` (`RoomDeliveryPlan` or `null`: returned only for genuinely unstarted `"none"` deliveries within budget; always `null` for dangling or `"unknown"` deliveries — never auto-resends) |
| `rooms.create` | Native AppKit only | `{roomId, title?, agentsMayAddress?, turnBudget?, domains?, parent?}` (`turnBudget`: safe int `1..5`, default `3`) | `roomId`, `roomRevision`, `title`, `turnBudget`, `domains`, `parent`, `members` |
| `rooms.member.add` | Native AppKit only | `{roomId, expectedRevision, name, lane, model?, folder?, speaksFor?}` (`name` != `"owner"`) | `roomId`, `roomRevision`, `members` (rejoining bumps `generation` so returning seats get a fresh brief) |
| `rooms.member.remove` | Native AppKit only | `{roomId, expectedRevision, name}` | `roomId`, `roomRevision`, `lead`, `members` |
| `rooms.attach` | Native AppKit only | `{roomId, expectedRevision, folder}` (`folder`: canonical absolute path or `null` to clear) | `roomId`, `roomRevision`, `folder` |
| `rooms.readFirst.set` | Native AppKit only | `{roomId, expectedRevision, files}` (`files`: array of canonical absolute file paths, bounded by the 64 KiB request line limit) | `roomId`, `roomRevision`, `readFirst` |
| `rooms.label.set` | Native AppKit only | `{roomId, expectedRevision, domains}` (`domains`: array of domain labels) | `roomId`, `roomRevision`, `domains` |
| `rooms.nest.set` | Native AppKit only | `{roomId, expectedRevision, parent}` (`parent`: parent roomId or `null`; cycle-checked and subtree depth `<= 3`) | `roomId`, `roomRevision`, `parent` |
| `rooms.lead.set` | Native AppKit only | `{roomId, expectedRevision, name}` (`name` must be an active non-owner member) | `roomId`, `roomRevision`, `lead` |
| `rooms.subthread.decide` | Native AppKit only | `{roomId, expectedRevision, verdict: "confirmed" \| "corrected", note?}` | `roomRevision`, `message` (owner verdict message appended to subthread), `nextDeliveryPlan` (`RoomDeliveryPlan` or `null`), `halted` (string array or `null`) |
| `rooms.importLegacy` | Native AppKit only (refused in Test mode) | `{roomId?, legacyDir?}` (`legacyDir` defaults to `~/.dpi/tca-rooms`; **hard-refused with `rule-refused` in `testMode`**) | `imported` (imported room IDs), `skipped` (already-existing room IDs) |

### Structured `RoomDeliveryPlan` & Read-Only `RoomSeatFencePlan`

Because `engine-helper` stays strictly `(deny network*)` and never spawns AI
CLIs, `rooms.say`, `rooms.delivery.record`, `rooms.delivery.retry`, and
`rooms.subthread.decide` return a structured `RoomDeliveryPlan`:

```json
{
  "roomId": "fit",
  "roomRevision": 8,
  "messageSeq": 8,
  "seat": "oc",
  "lane": "claude",
  "model": null,
  "speaksFor": "Project A",
  "generation": 1,
  "deliveryRequestId": "room-fit-8-oc",
  "jobId": "rm-0123456789abcdef01234567",
  "prompt": "...",
  "fencePlan": {
    "jobId": "rm-0123456789abcdef01234567",
    "writable": false,
    "tool": "claude",
    "readOnly": ["/INVENTED_ROOT/invented-proj-a"],
    "needsIsolatedReadOnlyDir": false,
    "network": "proxy",
    "denySubprocessExec": false,
    "requiresProviderHostApproval": true,
    "requiresMeteredSpendConfirmation": false
  }
}
```

- **`jobId`:** Deterministic `rm-<sha256(deliveryRequestId).slice(0, 24)>`
  (27 characters, always fitting Slice 4's `JOB_ID_RE` 80-character bound).
- **Lane-to-fence mapping (strictly read-only `writable: false`):**

| Seat `lane` | `tool` | `network` | `denySubprocessExec` | `requiresProviderHostApproval` | `requiresMeteredSpendConfirmation` |
| --- | --- | --- | --- | --- | --- |
| `claude` | `claude` | `proxy` | `false` | `true` | `false` |
| `codex` | `codex` | `proxy` | `true` | `true` | `false` |
| `gemini` | `gemini` | `proxy` | `false` | `true` | `true` |
| `grok` | `grok` | `proxy` | `false` | `true` | `true` |
| `muse` | `muse` | `proxy` | `false` | `true` | `true` |
| `ollama`, `muse-echo`, `simulated`, `fake`, or any unknown lane (fail-closed) | `none` | `none` | `false` | `false` | `false` |

- **Folderless rooms:** When neither `member.folder` nor `room.folder` is
  attached, `fencePlan.readOnly` is `[]` and `needsIsolatedReadOnlyDir` is
  `true`; the native Mac `RoomTurnCoordinator` provisions an isolated empty
  read-only directory disjoint from scratch `workDir` and `--rooms-dir`.

### Delivery State Machine, Crash Recovery, & Turn Budget

- Every delivery is keyed by `deliveryRequestId` (`room-<roomId>-<seq>-<seat>`).
- Legal transitions enforced by `rooms.delivery.record` and
  `rooms.delivery.retry` (any other transition refuses with
  `invalid-transition`):
  - `none` -> `sent` (recorded by native coordinator **before** spawning worker)
  - `sent` -> `delivered` | `unknown`
  - `unknown` -> `retry-pending` (ONLY via explicit owner `rooms.delivery.retry`)
  - `retry-pending` -> `sent`
- `rooms.delivery.record` accepts benign metadata `roomRevision` bumps while an
  active `sent` `deliveryRequestId` is in flight, without dropping the active
  turn.
- Turn budget (`turnBudget`, `1..5`, default `3`) counts **distinct
  `deliveryRequestId`s** across all delivery states within the current owner
  turn window, so retrying an `"unknown"` delivery never double-counts and
  in-flight/interrupted turns cannot bypass the budget.
- On app relaunch, `rooms.resume` transitions any dangling `"sent"` or
  `"retry-pending"` delivery to `"unknown"` (`error:
  "interrupted-before-completion"`) and returns `nextDeliveryPlan`
  (`RoomDeliveryPlan` or `null`) only for genuinely unstarted `"none"`
  deliveries within budget — never auto-resending dangling or `"unknown"`
  deliveries.

### Encryption, Path Isolation, & `readFirst` Hygiene

- **At-rest encryption:** Each room's event log is stored at
  `<roomsDir>/<roomId>.sealed` with header `TCROOM1\n`, AES-256-GCM, a fresh
  12-byte random nonce on every atomic write (`O_NOFOLLOW`, `0600`), and AAD
  bound to `storeId + roomId` (prevents cross-room or cross-store file
  swapping). Missing/wrong keys refuse with `rooms-locked`; corrupt/tampered or
  symlinked files refuse with `rooms-unreadable`.
- **`readFirst` cross-seat isolation:** Every `readFirst` file must be a regular
  non-symlink file outside `PROTECTED_NAMES` and store sidecars, contained
  within `room.folder` when a room folder is attached, and **never** inside any
  seat's private `member.folder` (re-validated on `rooms.readFirst.set`,
  `rooms.attach`, and `rooms.member.add`). During brief assembly, files are
  opened with `O_NOFOLLOW` + `fstat().isFile()`, read up to a bounded 64 KiB
  raw prefix (capped at 12,000 characters), and scrubbed through
  `tools/fence/mask.mjs`.
- **Subthread inheritance:** Lead-opened subthreads preserve **only** the
  opener's `folder` and `speaksFor` (never other seats' private folders), stay
  pending until native AppKit `rooms.subthread.decide` (`confirmed` or
  `corrected`), and enforce both cycle prevention and subtree depth
  (`ancestors(parent).length + 1 + maxSubtreeDepth(roomId) <= 3`).
- **Legacy import (`rooms.importLegacy`):** Hard-refused (`rule-refused`) in
  True Convo Test (`testMode`). Outside Test mode, reads legacy
  `~/.dpi/tca-rooms/<roomId>/events.jsonl` strictly read-only (`O_NOFOLLOW`,
  `fstat().isFile()`, max 16 MiB), scrubs text, strips unverified legacy
  `attached`/`read-first`/`nested`/`origin` paths, and sanitizes all events
  before creating the encrypted room.

## Limits

Every reply line stays within 1 MiB (1,048,576 UTF-8 bytes, newline excluded):

- `rooms.list` and `rooms.get` cap at `limit <= 100` (default `50`) and
  dynamically trim trailing items until the serialized NDJSON reply fits within
  1 MiB, setting `truncated: true` and emitting `nextCursor` / `nextAfterSeq`.
- Message and reply bodies cap at `MAX_BODY = 20_000` characters (`rooms.say`
  refuses oversized owner messages with `invalid-payload`;
  `rooms.delivery.record` refuses oversized replies with `reply-too-long`
  without truncating).
- `readFirst` file lists stay within the 64 KiB request line limit; brief
  assembly reads at most a 64 KiB raw prefix per file and caps each file at
  12,000 characters.
- `turnBudget` is bounded to `1..5` (default `3`); nesting depth is bounded to
  `<= 3`; request lines stay within 64 KiB (UTF-8 bytes).
- The app reads at most 1 MiB plus 64 KiB per reply line; a longer line is a
  bad reply and ends the helper.

## What Never Crosses The Wire

- Real API keys, OAuth tokens, Keychain material, room encryption keys, recovery
  keys, or `.env` values.
- Raw Seatbelt SBPL strings (only structured `fencePlan` / `fence.profile.plan`
  parameters).
- Raw error messages, Node stack traces, SQLite errors, or un-scrubbed secret
  values from inside the helper.
- Anything from real `~/.tca/*`, real `~/.dpi/*`, or non-`*.test` Keychain items
  when running in True Convo Test.

## The Shared Cases

**[engine-helper-v4.json](engine-helper-v4.json)** holds **49 invented cases**
run deterministically at fixed clock `2026-01-15T12:00:00.000Z` with
`mustNotAppear: ["INVENTED-V4-PROMPT-MUST-NOT-APPEAR",
"pk_test_INVENTED0123456789"]` covering:

- Envelope & version guards (cases 1–4): malformed JSON, `v: 3`
  (`unsupported-version`), unknown operation `rooms.deleteAll`, and unknown
  envelope field.
- Missing stores & cumulative v1–v3 smoke (cases 5–8): `hello` reporting
  `rooms: "missing"` with zero disk writes, empty `rooms.list`, empty
  `rooms.resume` (`createIfMissing: false`), and cumulative `runs.list` with
  prompt hidden.
- Three-project room setup & Native AppKit authority ops (cases 9–19):
  `rooms.create` initializing the encrypted store, `hello` reporting `rooms:
  "ready"`, duplicate `roomId` refusal (`room-exists`), adding `@oc` (Claude /
  Project A), `@tc` (Gemini / Project B), and `@cc` (Codex / Project C),
  refusing real `~/.tca` in Test mode (`rule-refused`), refusing stale
  `expectedRevision` (`revision-conflict`), `rooms.readFirst.set` (with
  secret-scrubbed brief), `rooms.label.set`, and `rooms.lead.set`.
- Secondary folderless room, attach/detach, nesting, & cursor pagination
  (cases 20–26): `rooms.create` (`ops`), `rooms.attach` set + clear (`null`),
  `rooms.nest.set` + cycle refusal, and `rooms.list` `limit: 1` emitting
  `nextCursor` + page 2 via `cursor`.
- `"build this"` refusal & unknown `@name` (cases 27–28): `rooms.say` refusing
  `"build this"` with `build-deferred-slice-6` and zero log mutation, and
  `rooms.say` reporting `unavailable: ["nobody"]` while scrubbing the canary
  secret and planning `@oc`'s turn.
- Full multi-seat delivery cycle, `reply-too-long`, lead subthread proposal, &
  3-turn halt (cases 29–35): `rooms.delivery.record` (`sent`), refusing
  `MAX_BODY + 1` with `reply-too-long`, delivering `@oc`'s reply proposing
  `fit--signing` and addressing `@tc`, delivering `@tc` addressing `@cc`, and
  delivering `@cc` (turn 3) addressing `@oc` -> halting at the 3-turn budget.
- Subthread owner confirmation & `rooms.get` keyset pagination (cases 36–38):
  `rooms.subthread.decide` (`confirmed`) returning `nextDeliveryPlan`, and
  `rooms.get` `limit: 3` emitting `nextAfterSeq` + page 2 via `afterSeq`.
- Crash / force-quit dangling `"sent"` reconciliation, explicit
  `rooms.delivery.retry`, & member removal (cases 39–47): adding folderless
  local `@loc` (`ollama`) on `ops`, planning a folderless turn
  (`needsIsolatedReadOnlyDir: true`), recording `"sent"`, calling
  `rooms.resume` to reconcile `"sent"` -> `"unknown"` without auto-resending,
  refusing direct `"unknown"` -> `"sent"` (`invalid-transition`), authorizing
  retry via `rooms.delivery.retry` reusing the exact `deliveryRequestId`,
  completing the retried delivery in 1 turn, and removing `@loc`.
- Test-mode legacy import refusal & clean shutdown (cases 48–49):
  `rooms.importLegacy` hard-refused (`rule-refused`) in Test mode, and clean
  `bye`.

Additional store, planner, and subprocess proofs (AES-256-GCM tamper/wrong-key/
missing-key fail-closed checks, cross-room AAD swap refusal, dead-PID lock
reaping, `rooms-busy` probe, Seatbelt `protectedDirs` inclusion of
`--rooms-dir`, `fence.snapshots.create` overlap refusal, sidecar `readFirst`
refusal, dynamic 1 MiB page trimming, non-Test scrubbed `rooms.importLegacy`,
and live compiled `node dist/helper/main.js --contract 4` stdio process) are
covered by CONVO-CORE's `room-encrypted-store-unit.mts`,
`room-planner-unit.mts`, and `helper-v4-unit.mts` suites.

- Pinned SHA-256 of [engine-helper-v4.json](engine-helper-v4.json):
  `d257fc582e5ca304ae0b44a7a1aec9b57bea7f441353243a0dc55c84e295cae3`
  (byte-identical to CONVO-CORE
  `tca/bridge/scripts/fixtures/engine-helper-v4.json`, verified by
  `tca/bridge/scripts/helper-vectors-v4.mts`).

Changing the wire rules means updating the contract version / vectors and both
sides in step.
