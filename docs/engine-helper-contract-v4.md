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
[engine-helper-v4.json](engine-helper-v4.json) (50 cases); both Node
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
  service names). Under `--contract 4`, passing `--keys keychain` while
  `TCA_TEST_MODE=1` is **rejected immediately (exit code `2`) before opening
  any Keychain provider**, so a Test run can never touch the production
  Keychain service. When `--keys test-keychain` (or `TCA_TEST_MODE=1`) is
  active, the helper enables True Convo Test path guards and refuses real
  `~/.tca/*` and `~/.dpi/*` paths (resolved through symlinks, including
  dangling symlinks and macOS case-insensitive APFS matching) for `--rooms-dir`,
  room attachments, seat folders, and `readFirst` files, and **hard-refuses
  `rooms.importLegacy`** with `rule-refused`.
- Read and probe operations (`hello`, `rooms.list`, `rooms.get`, and
  `rooms.resume` on a missing store) open strictly with `createIfMissing: false`
  and create **zero** files, directories, or Keychain items on disk.
- `rooms.create` initializes `store.json` (`0600`, containing `format`,
  `storeId`, and an AES-256-GCM `keyCheck` tag bound to `storeId`), the `0700`
  directory, `.metadata_never_index`, fail-closed macOS Time Machine exclusion
  (`tmutil addexclusion`), and the Keychain room key **only** when
  `--rooms-dir` has neither `store.json` nor any `*.sealed` files. Whenever
  `store.json` already exists, the helper authenticates the loaded 32-byte key
  against `store.json`'s `keyCheck` tag (or an existing `*.sealed` file on a
  legacy store without `keyCheck`) **before** reading or creating any room,
  failing closed with `rooms-locked` and leaving the directory completely
  untouched on a missing or wrong 32-byte key.
- Multi-process concurrency uses an exclusive lock (`rooms.lock`, `O_CREAT |
  O_EXCL`) with dead-PID reaping on write operations and a read-only `"busy"`
  probe on `hello`, plus a `0600` `O_NOFOLLOW` `.delivery-leases.json` lease
  file recording the owning coordinator PID on both `rooms.delivery.retry`
  (`retry-pending`) and `rooms.delivery.record(status: "sent")` (`sent`) so a
  second process calling `rooms.resume` never hijacks another live process's
  healthy retry or in-flight turn.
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
| `rooms.say` | Native + WebView (owner text) | `{roomId, body, expectedRevision}` (`body`: non-empty `<= 20_000` chars) | `roomRevision`, `message` (appended owner message event), `unavailable` (unknown/missing `@name` strings), `unrouted` (boolean), `nextDeliveryPlan` (`RoomDeliveryPlan` or `null`), `halted` (pending seat names array or `null`). Validates `expectedRevision` against the stored room under `rooms.lock` first; refuses `"build this"` with `build-deferred-slice-6`, unconfirmed subthreads with `rule-refused`, stale revisions with `revision-conflict`, and active deliveries owned by a different live process PID with `rooms-busy` — all with zero log or lease mutation. On a valid same-process send, atomically marks any dangling `"sent"`/`"retry-pending"` delivery from the prior turn `"unknown"` (`error: "interrupted-by-owner"`), commits the sealed room file, and only then clears the lease; never assigns or overwrites the room's lead from chat mentions |
| `rooms.delivery.record` | Native `RoomTurnCoordinator` only | `{roomId, deliveryRequestId, messageSeq, seat, status: "sent" \| "delivered" \| "unknown", planRevision?, body?, error?}` (`planRevision`: positive safe integer, **required** when `status === "sent"`, forbidden on `"delivered"`/`"unknown"`) | `roomRevision`, `recorded` (boolean — coordinators MUST launch a worker or Ollama request **only** when `recorded === true`), `replyMessage` (message event or `null`), `subthreadProposed` (`{childId, title, by}` or `null`), `subthreadRefusedReason` (string or `null`), `nextDeliveryPlan` (`RoomDeliveryPlan` or `null`), `halted` (string array or `null`). On `status: "sent"`, atomically verifies `planRevision === stored roomRevision` (refusing stale plans after folder detach or seat removal with `revision-conflict`); on `"unknown"`, accepts both `"sent"` and `"retry-pending"` (refusing with `rooms-busy` if owned by another live PID) so Stop during retry approval cancels cleanly and invalidates any late approval; on `"delivered"`/`"unknown"`, tolerates benign metadata bumps; refuses `body.length > 20_000` with `reply-too-long` without truncating; commits `.delivery-leases.json` PID lease updates only after `writeSealedRoom` succeeds |
| `rooms.delivery.retry` | Native + WebView (explicit owner Retry) | `{roomId, deliveryRequestId, expectedRevision}` (delivery must currently be in `"unknown"` state) | `roomRevision`, `nextDeliveryPlan` (`RoomDeliveryPlan` reusing the exact `deliveryRequestId` without double-counting the turn budget, incrementing `attempt` and emitting a fresh `jobId` for the new launch attempt, and registering the caller's live PID lease in `.delivery-leases.json` immediately after `writeSealedRoom` succeeds so another process's `rooms.resume` cannot cancel the retry while it awaits approval) |
| `rooms.resume` | Native `RoomTurnCoordinator` only | `{roomId?}` (optional single room; omit to reconcile all rooms; opens with `createIfMissing: false`) | `reconciled` (array of `{roomId, messageSeq, seat, deliveryRequestId}` transitioned from dangling `"sent"` or `"retry-pending"` -> `"unknown"` with `error: "interrupted-before-completion"` when owned by a dead or same process), `activeDeliveries` (array of `{roomId, messageSeq, seat, deliveryRequestId}` still owned by another live process PID and left untouched), `nextDeliveryPlan` (`RoomDeliveryPlan` or `null`: returned only for genuinely unstarted `"none"` deliveries within budget in rooms with no `activeDeliveries`; always `null` for dangling or `"unknown"` deliveries — never auto-resends) |
| `rooms.create` | Native AppKit only | `{roomId, title?, agentsMayAddress?, turnBudget?, domains?, parent?}` (`turnBudget`: safe int `1..5`, default `3`) | `roomId`, `roomRevision`, `title`, `turnBudget`, `domains`, `parent`, `members` |
| `rooms.member.add` | Native AppKit only | `{roomId, expectedRevision, name, lane, model?, folder?, speaksFor?}` (`name` != `"owner"`; optional `folder` must be pairwise disjoint from `room.folder` and every other seat's `member.folder`) | `roomId`, `roomRevision`, `members` (rejoining bumps `generation` so returning seats get a fresh brief) |
| `rooms.member.remove` | Native AppKit only | `{roomId, expectedRevision, name}` | `roomId`, `roomRevision`, `lead`, `members` (validates stored `expectedRevision` and cross-process PID leases first — refusing stale edits with `revision-conflict` and live other-PID deliveries with `rooms-busy`; on a valid same-process removal, atomically marks any active delivery for that seat `"unknown"` / `"seat-removed"`, appends `left`, and clears its lease only after `writeSealedRoom` succeeds) |
| `rooms.attach` | Native AppKit only | `{roomId, expectedRevision, folder}` (`folder`: canonical absolute path disjoint from every seat's private `member.folder`, or `null` to clear) | `roomId`, `roomRevision`, `folder` |
| `rooms.readFirst.set` | Native AppKit only | `{roomId, expectedRevision, files}` (`files`: array of canonical absolute file paths; max 20 files, bounded by the 64 KiB request line limit) | `roomId`, `roomRevision`, `readFirst` |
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
  "attempt": 1,
  "jobId": "rm-0123456789abcdef01234567",
  "prompt": "...",
  "fencePlan": {
    "jobId": "rm-0123456789abcdef01234567",
    "transport": "fenced-cli",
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

- **`attempt` and `jobId`:** `deliveryRequestId` (`room-<roomId>-<seq>-<seat>`)
  stays fixed across retries so the 3-turn budget counts each delivery once.
  `attempt` starts at `1` and increments (`2`, `3`, ...) on every
  `rooms.delivery.retry`. `jobId` is derived deterministically per attempt:
  `rm-<sha256(deliveryRequestId).slice(0, 24)>` on attempt `1`, and
  `rm-<sha256(deliveryRequestId + "#attempt=" + attempt).slice(0, 24)>` on
  retries (always 27 characters, fitting Slice 4's `JOB_ID_RE` 80-character
  bound and giving every launch attempt a fresh snapshot/launch ID so Retry
  never collides with a prior attempt's snapshot).
- **Lane-to-fence & transport mapping (strictly read-only `writable: false`):**

| Seat `lane` | `transport` | `tool` | `network` | `denySubprocessExec` | `requiresProviderHostApproval` | `requiresMeteredSpendConfirmation` |
| --- | --- | --- | --- | --- | --- | --- |
| `claude` | `fenced-cli` | `claude` | `proxy` | `false` | `true` | `false` |
| `codex` | `fenced-cli` | `codex` | `proxy` | `true` | `true` | `false` |
| `gemini` | `fenced-cli` | `gemini` | `proxy` | `false` | `true` | `true` |
| `grok` | `fenced-cli` | `grok` | `proxy` | `false` | `true` | `true` |
| `muse` | `fenced-cli` | `muse` | `proxy` | `false` | `true` | `true` |
| `ollama` | `local-ollama` | `none` | `none` | `false` | `false` | `false` |
| `muse-echo`, `simulated`, `fake`, or any unknown lane (fail-closed) | `fenced-cli` | `none` | `none` | `false` | `false` | `false` |

- **Local Ollama seat transport (`transport: "local-ollama"`):** Because
  `OllamaClient` talks to the local Ollama HTTP API on `127.0.0.1:11434` while
  Seatbelt `network: "none"` enforces `(deny network*)` with zero localhost
  access, `ollama` room seats use `transport: "local-ollama"` — executed by
  `RoomTurnCoordinator` through OPEN-CONVO's existing toolless local
  `OllamaClient` (`127.0.0.1:11434`, zero filesystem/shell tools, zero
  internet, prompt assembled exclusively by `engine-helper`), requiring no
  cloud host approval or metered-spend consent **only after** re-verifying the
  exact model is local (not cloud-backed) via `OllamaCatalog` and
  `OllamaClient.bind` on every dispatch and retry, and sizing the prompt within
  `LocalChatCore`'s 262,144-byte combined input+output budget with reserved
  output headroom. All CLI lanes (`fenced-cli`) run through Slice 4's
  `FencedAgentLauncher` inside macOS Seatbelt.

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
  - `retry-pending` -> `sent` | `unknown` (allowing the owning coordinator to
    cancel a retry if the owner clicks Stop while approval is open, clearing
    the lease and bumping `roomRevision` so any late approval is refused)
- Every `.delivery-leases.json` mutation is **deferred until after
  `writeSealedRoom` succeeds** inside `rooms.lock`, so a refused room append
  (such as hitting the 32 MiB room limit) never clears a live worker's lease.
- Because Slice 5 launches stateless no-history CLI workers on every turn,
  `RoomDeliveryPlan.prompt` is always self-contained: it includes recent room
  context (`CATCHUP_MESSAGES = 20`, bounded by `MAX_HISTORY_BYTES = 256 KiB`,
  including a subthread's confirmed/corrected proposal brief and prior replies)
  plus bounded `readFirst` files (`READ_FIRST_TOTAL_MAX_CHARS = 60_000`).
- `rooms.delivery.record(status: "sent")` requires `planRevision` matching the
  stored `roomRevision` under `rooms.lock` (refusing stale plans with
  `revision-conflict` if another window detached a folder or changed seats
  while approval was open) and returns `recorded: true` only for the winning
  claim (`recorded: false` if already `"sent"` — coordinators MUST NOT launch
  unless `recorded === true`). Once `"sent"` is claimed, later `"delivered"`
  and `"unknown"` calls accept benign metadata `roomRevision` bumps without
  dropping the active turn.
- Turn budget (`turnBudget`, `1..5`, default `3`) counts **distinct
  `deliveryRequestId`s** across all delivery states within the current owner
  turn window, so retrying an `"unknown"` delivery never double-counts and
  in-flight/interrupted turns cannot bypass the budget.
- On app relaunch, `rooms.resume` checks `.delivery-leases.json` under
  `rooms.lock`: any dangling `"sent"` or `"retry-pending"` delivery owned by a
  **different live PID** is left untouched and reported in `activeDeliveries`
  (preventing a second app window from interrupting a healthy turn); any
  dangling delivery owned by a dead PID (crashed) or the same process is
  transitioned to `"unknown"` (`error: "interrupted-before-completion"`).
  `nextDeliveryPlan` (`RoomDeliveryPlan` or `null`) is returned only for
  genuinely unstarted `"none"` deliveries within budget in rooms with no
  `activeDeliveries` — never auto-resending dangling or `"unknown"` deliveries.

### Encryption, Path Isolation, & `readFirst` Hygiene

- **At-rest encryption & pre-write size guard:** Each room's event log is
  stored at `<roomsDir>/<roomId>.sealed` with header `TCROOM1\n`, AES-256-GCM,
  a fresh 12-byte random nonce on every atomic write (`O_NOFOLLOW`, `0600`),
  and AAD bound to `storeId + roomId` (prevents cross-room or cross-store file
  swapping). `store.json` stores an AES-256-GCM `keyCheck` tag bound to
  `storeId` so a missing or wrong 32-byte key always fails closed with
  `rooms-locked` before reading or creating any room. Before replacing a
  `.sealed` file, the helper verifies the new sealed payload is `<= 32 MiB`
  (`MAX_SEALED_ROOM_BYTES`); an append that would exceed 32 MiB is refused
  with `payload-too-large` while keeping the last readable room file intact.
  Corrupt/tampered or symlinked files refuse with `rooms-unreadable`.
- **Pairwise disjoint seat & room folders:** Every private seat `member.folder`
  must be strictly disjoint (bidirectional APFS case-insensitive NFC prefix
  check) from both `room.folder` and every other seat's `member.folder`,
  enforced on both `rooms.member.add` and `rooms.attach` (`rule-refused`), so a
  seat reading `room.folder` can never read another seat's private project
  subtree.
- **`readFirst` cross-seat isolation:** Every `readFirst` file (max 20 files)
  must be a regular non-symlink file outside `PROTECTED_NAMES` and store
  sidecars, contained within `room.folder` when a room folder is attached, and
  **never** inside any seat's private `member.folder` (re-validated on
  `rooms.readFirst.set`, `rooms.attach`, and `rooms.member.add`). During brief
  assembly, files are opened with `O_NOFOLLOW` + `fstat().isFile()`, read up to
  a bounded 64 KiB raw prefix (capped at 12,000 characters per file and 60,000
  characters cumulative across all `readFirst` files), and scrubbed through
  `tools/fence/mask.mjs`.
- **Subthread inheritance & native-verdict gate:** Lead-opened subthreads
  preserve **only** the opener's `folder` and `speaksFor` (never other seats'
  private folders), refuse `rooms.say` with `rule-refused` (zero log mutation)
  until native AppKit `rooms.subthread.decide` records `confirmed` or
  `corrected`, and enforce both cycle prevention and subtree depth
  (`ancestors(parent).length + 1 + maxSubtreeDepth(roomId) <= 3`). Chat
  mentions in `rooms.say` never assign or overwrite the room's lead; only
  native AppKit `rooms.lead.set` changes the lead.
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
- `readFirst` file lists cap at 20 paths (`MAX_READ_FIRST_FILES = 20`) within
  the 64 KiB request line limit; brief assembly reads at most a 64 KiB raw
  prefix per file, caps each file at 12,000 characters, caps cumulative
  `readFirst` content at 60,000 characters (`READ_FIRST_TOTAL_MAX_CHARS`), and
  caps quoted message history at 256 KiB (`MAX_HISTORY_BYTES`), guaranteeing
  every `RoomDeliveryPlan` reply fits safely inside the 1 MiB reply limit.
- Encrypted room files cap at 32 MiB (`MAX_SEALED_ROOM_BYTES`), checked before
  atomic replacement (`payload-too-large` on overflow, leaving the last
  readable history intact).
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

**[engine-helper-v4.json](engine-helper-v4.json)** holds **50 invented cases**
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
- Subthread unconfirmed guard, owner confirmation, & `rooms.get` keyset
  pagination (cases 36–39): `rooms.say` refused with `rule-refused` on
  unconfirmed `fit--signing` before native verdict (zero log mutation),
  `rooms.subthread.decide` (`confirmed`) returning `nextDeliveryPlan`, and
  `rooms.get` `limit: 3` emitting `nextAfterSeq` + page 2 via `afterSeq`.
- Crash / force-quit dangling `"sent"` reconciliation, explicit
  `rooms.delivery.retry`, & member removal (cases 40–48): adding folderless
  local `@loc` (`ollama`, `transport: "local-ollama"`) on `ops`, planning a
  folderless turn (`needsIsolatedReadOnlyDir: true`, `attempt: 1`), recording
  `"sent"`, calling `rooms.resume` to reconcile `"sent"` -> `"unknown"` with
  `activeDeliveries: []` and no auto-resend, refusing direct `"unknown"` ->
  `"sent"` (`invalid-transition`), authorizing retry via `rooms.delivery.retry`
  reusing the exact `deliveryRequestId` with `attempt: 2` and a fresh `jobId`,
  completing the retried delivery in 1 turn, and removing `@loc`.
- Test-mode legacy import refusal & clean shutdown (cases 49–50):
  `rooms.importLegacy` hard-refused (`rule-refused`) in Test mode, and clean
  `bye`.

Additional store, planner, and subprocess proofs (AES-256-GCM tamper/wrong-key/
missing-key fail-closed checks including `store.json` `keyCheck` auth before
`rooms.create`, cross-room AAD swap refusal, pre-write `MAX_SEALED_ROOM_BYTES`
overflow guard preserving last readable history, pairwise disjoint seat/room
folder isolation, max-20 `readFirst` cap and cumulative 60,000-char total
`readFirst` cap, live other-PID delivery lease protection in `rooms.resume`,
native-only lead preservation on early chat mentions, dead-PID lock reaping,
`rooms-busy` probe, Seatbelt `protectedDirs` inclusion of `--rooms-dir`,
`fence.snapshots.create` overlap refusal, sidecar `readFirst` refusal, dynamic
1 MiB page trimming, non-Test scrubbed `rooms.importLegacy`, and live compiled
`node dist/helper/main.js --contract 4` stdio process) are covered by
CONVO-CORE's `room-encrypted-store-unit.mts`, `room-planner-unit.mts`, and
`helper-v4-unit.mts` suites.

- Pinned SHA-256 of [engine-helper-v4.json](engine-helper-v4.json):
  `efe41088add33b0e8a15b6adb3afcc34cead1aec81be1a1cb8a04e72f50aae7a`
  (byte-identical to CONVO-CORE
  `tca/bridge/scripts/fixtures/engine-helper-v4.json`, verified by
  `tca/bridge/scripts/helper-vectors-v4.mts`).

Changing the wire rules means updating the contract version / vectors and both
sides in step.
