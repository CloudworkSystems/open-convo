# Engine Helper Contract, Version 3

The wire between True Convo Test and the engine helper when fenced agents and
the unified Decision Inbox are enabled: strictly cumulative over
[Contract v2](engine-helper-contract-v2.md) (`runs.*` + `memory.*`), adding
bounded, human-only operations for the `packages/approval-ledger` Decision Inbox
(`decisions.*`) and fence governance (`fence.*`: structured profile planning,
30-day crash-safe APFS Undo snapshot lifecycle, and per-job key-name toggles).
Plan: [docs/plans/engine-join-fence.md](plans/engine-join-fence.md).

The shared invented test cases are [engine-helper-v3.json](engine-helper-v3.json)
(64 cases) and the shared Seatbelt SBPL parity cases are
[seatbelt-sbpl-v3.json](seatbelt-sbpl-v3.json) (4 cases); both Node (CONVO-CORE)
and Swift (OPEN-CONVO) must pass every one byte-for-byte.

Contract v1 ([engine-helper-contract.md](engine-helper-contract.md),
[engine-helper-v1.json](engine-helper-v1.json)) and Contract v2
([engine-helper-contract-v2.md](engine-helper-contract-v2.md),
[engine-helper-v2.json](engine-helper-v2.json)) stay completely unchanged so
existing Runs and Memory wiring and tests remain green.

Nothing here connects the Mac app to the v3 helper. Pull requests 2a and 2b of
the plan do that.

## The Process

- The app starts the helper in Contract v3 mode as:
  `node <helper path> --contract 3 --db <test logbook path> --vault <test vault dir> --memory-db <test memory db path> --decisions-dir <test ledger dir> --decisions-store <test store file> --snapshots-dir <test snapshots dir> --keys <memory|test-keychain|keychain>`
  with every required flag explicit (and no unknown or duplicate flags), in its
  own process group, under the unchanged macOS `NetworkBlockRule`
  (`sandbox-exec` with `(deny network*)`).
- `--decisions-dir` and `--decisions-store` MUST be absolute, non-symlink, and
  strictly non-overlapping (`--decisions-store` outside `--decisions-dir`, as
  required by `packages/approval-ledger`), AND MUST sit strictly outside every
  worker-writable or restorable `workDir`/`toolHome` (checked after symlink
  resolution; refused with `rule-refused` in `fence.profile.plan` and
  `fence.snapshots.create`, and automatically included in `protectedDirs` so
  workers cannot read or alter them and project Undo can never roll back
  consumed approvals).
- `--snapshots-dir` MUST sit outside cloud-synced folders (iCloud `Mobile
  Documents`, `CloudStorage`, `Dropbox`, `OneDrive`, `Google Drive`), and on
  macOS `fence.snapshots.create` fails closed (`snapshots-unreadable`) before
  copying any project files if Time Machine backup exclusion cannot be applied.
  Any damaged, missing-manifest, or symlinked snapshot record inside
  `--snapshots-dir` fails closed as `snapshots-unreadable` across `hello`,
  `list`, `create`, `undo`, and `prune` (never silently omitted).
- `--keys` keeps the exact Contract v2 semantics (`memory`, `test-keychain`,
  `keychain`). When `--keys test-keychain` (or `TCA_TEST_MODE=1`) is active,
  the helper enables True Convo Test path guards and refuses any real
  `~/.tca/*` path (resolved through symlinks, including dangling symlinks,
  symlinked `~/.tca` targets, and macOS case-insensitive APFS matching) for
  `--decisions-dir`, `--decisions-store`, `--snapshots-dir`,
  `decisions.ask(unfenced-override)` `details.workDir`,
  `fence.snapshots.create` `workDir`, and any `workDir`/`readOnly`/`toolHome`/
  `allowedExecBinary` passed to `fence.profile.plan` (while permitting benign
  executable symlinks outside `~/.tca`, such as `/opt/homebrew/bin/codex`).
- Standard input / standard output framing, UTF-8 NDJSON, exit code `2` on bad
  CLI flags, sequential in-order reply queuing, `bye` teardown, and the
  `--test-stop-answering` proof flag remain identical to Contract v2.
- **Tiered bounded timeouts (distinguishing slow snapshot scans from a stuck
  helper):**
  - Standard read, decision, profile-plan, and key-toggle operations keep the
    **5-second** stuck-helper deadline.
  - All five filesystem-scanning snapshot operations (`fence.snapshots.create`,
    `fence.snapshots.finish`, `fence.snapshots.inspect`,
    `fence.snapshots.undo`, and `fence.snapshots.prune`) use a bounded
    **60-second** deadline because `create`, `finish`, `inspect`, and `undo`
    each walk and SHA-256 hash every regular file in the project folder; a
    large project taking >5 seconds to scan must not kill the shared Runs,
    Memory, and Inbox helper mid-finish, mid-inspect, or mid-restore. PR 2a
    must include a client test verifying a >5-second snapshot scan succeeds
    cleanly within the 60-second deadline.
  - Before mutating `workDir`, `fence.snapshots.undo` writes an atomic
    `.undo-in-progress.json` marker (`0600`, `O_NOFOLLOW`) while leaving the
    pre-job APFS clone (`tree/`) strictly untouched, clearing the marker only
    after post-restore SHA-256 verification succeeds. If the helper exits or is
    killed mid-restore, re-running Undo sees `undoInterrupted: true` and
    completes cleanly from the intact pre-job snapshot.
- Missing `--decisions-dir`/`--decisions-store` or missing `--snapshots-dir`
  return clean empty reads (`status: "missing"`) and create **zero** files or
  directories on disk.

## The Envelope

Requests have exactly `{v, requestId, operation, payload}`:

- `v` is `3`. Sending `v: 1`, `v: 2`, `v: 4`, or any other version to a
  `--contract 3` helper is refused with `unsupported-version`.
- `requestId` is a non-empty string of at most 128 characters.
- `operation` is one of the **37 operations** below:
  - 4 core/runs operations from Contract v1 (`hello`, `runs.list`, `runs.get`,
    `bye`)
  - 17 `memory.*` operations from Contract v2 (unchanged payloads and shapes)
  - 7 `decisions.*` operations (`decisions.inbox`, `decisions.history`,
    `decisions.status`, `decisions.ask`, `decisions.decide`, `decisions.claim`,
    `decisions.finish`)
  - 9 `fence.*` operations (`fence.profile.plan`, `fence.snapshots.create`,
    `fence.snapshots.finish`, `fence.snapshots.list`,
    `fence.snapshots.inspect`, `fence.snapshots.undo`, `fence.snapshots.prune`,
    `fence.keys.list`, `fence.keys.toggle`)
- `payload` is a JSON object. Request payloads may **never** supply `actor` or
  `source` (`unknown-field`); the helper stamps `actor: "person"` on memory
  writes and `source: "person"` on every `decisions.decide` write internally.
- A request line over 64 KiB (UTF-8 bytes) is refused (`payload-too-large`)
  without being parsed.

Replies have `v: 3`, echo `requestId` and `operation`, and add `outcome`:

- `ok`, with the operation's fields below.
- `refused`, with `reason` (and, strictly for `undo-conflict` on
  `fence.snapshots.undo`, bounded conflict detail fields `{jobId,
  conflictStateHash, conflictStateChanged, jobInterrupted, undoInterrupted,
  conflicts, warning, truncated}` so the Decision Inbox can show the owner the
  exact file state that changed or was interrupted and bind overwrite
  confirmation strictly to that inspected state). A refused request changes
  nothing on disk.

Refusal reasons (cumulative over v2):

```
malformed-envelope unsupported-version unknown-operation unknown-field
invalid-payload payload-too-large run-not-found logbook-missing
logbook-unreadable vault-missing vault-locked vault-unreadable vault-busy
revision-conflict proposal-not-found memory-not-found sensitive-requires-save
decisions-unreadable decisions-busy decision-not-found decision-conflict
snapshots-unreadable snapshot-not-found workspace-busy undo-conflict
rule-refused
```

Unknown fields in the envelope or payload are refused (`unknown-field`), never
ignored. The app treats any reason it doesn't know as a plain "the engine
refused that" and does not retry automatically.

## Core, Runs, And Memory Operations (Cumulative Over v2)

All 4 core/runs operations and all 17 `memory.*` operations keep their exact
Contract v2 payloads and reply shapes (with `v: 3`), with `hello` adding the
two new store-probe fields:

| Operation | Payload | Fields added to an `ok` reply |
| --- | --- | --- |
| `hello` | `{}` | `name`, `helperVersion`, `contractVersion: 3`, `operations` (all 37 names), `logbook` (`ready` \| `missing` \| `unreadable`), `memoryVault` (`ready` \| `missing` \| `locked` \| `unreadable`), `vaultRevision` (integer or `null`), `decisions` (`ready` \| `missing` \| `unreadable`), `snapshots` (`ready` \| `missing` \| `unreadable`) |
| `runs.list`, `runs.get`, `bye` | Identical to Contract v2 | Identical to Contract v2 |
| `memory.*` (17 ops) | Identical to Contract v2 | Identical to Contract v2 |

## Decision Inbox Operations (`decisions.*`)

Backed by vendored `packages/approval-ledger` and `packages/prime-routing`.
Every fence decision kind maps strictly onto `prime-routing`'s 7-value
`ACTION_KINDS` enum so `actionDigest()` validates cleanly:

| `fenceKind` | `packages/prime-routing` `ACTION_KINDS` (`kind`) |
| --- | --- |
| `extra-folder` | `share-private` |
| `unfenced-override`, `delegation` | `setting` |
| `upload`, `install` | `send` |
| `key-broker-first-use` | `spend` |

| Operation | Payload | Fields added to an `ok` reply |
| --- | --- | --- |
| `decisions.inbox` | `{limit?, afterCursor?}` (`limit`: safe int 1..200, default 50; `afterCursor`: opaque keyset cursor from previous page's `nextCursor`) | `status` (`ready` \| `missing`), `emptyMessage` (`"Nothing waiting for your decision."` when empty, else `null`), `pending` (bounded decision cards), `truncated`, `nextCursor?` (present when `truncated: true`) |
| `decisions.history` | `{fromSeq?, toSeq?, limit?}` (`fromSeq`/`toSeq`: safe int >= 1, `fromSeq <= toSeq`; `limit`: 1..200, default 50) | `status` (`ready` \| `missing`), `entries` (bounded history entries), `truncated` |
| `decisions.status` | `{decisionId}` (`ID_RE`: `/^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$/`, same rule across `ask`/`decide`/`claim`/`finish`) | `decision` (decision card) |
| `decisions.ask` | `{decisionId, actionId, fenceKind, description, details}` (`decisionId`/`actionId`: `ID_RE`; `description`: non-blank 1..1000 chars, scrubbed; `details`: required structured object validated strictly per `fenceKind` — see below — scrubbed & capped at 8 KiB) | `decisionId`, `actionId`, `fenceKind`, `kind`, `actionTarget`, `description`, `digest`, `status: "pending"` |
| `decisions.decide` | `{decisionId, decision: "approve" \| "deny" \| "defer", deferMode?: "keep-pending" \| "withdraw"}` (`deferMode` allowed only when `decision === "defer"`) | For `approve`/`deny`: `{decisionId, decision, answer: "yes" \| "no", source: "person", state: "approved" \| "denied"}`. For `defer`: `{decisionId, decision: "defer", action: "kept-pending" \| "withdrawn", state: "pending" \| "withdrawn"}` |
| `decisions.claim` | `{decisionId, actionId, digest}` (`decisionId`/`actionId`: `ID_RE`; `digest`: 64-char lowercase hex SHA-256) | `{decisionId, actionId, claimId, status: "claimed"}` (single-use: second claim refuses with `decision-conflict`) |
| `decisions.finish` | `{decisionId, claimId, outcome: "done" \| "failed" \| "unknown"}` | `{decisionId, claimId, completionOutcome: "done" \| "failed" \| "unknown", status: "finished"}` (note: uses `completionOutcome` so it stays distinct from the reply envelope's `outcome: "ok"`) |

Notes on Decision Inbox shapes and rules:

- **Authoritative action target (anti-spoofing):** `decisions.ask` validates
  strict per-`fenceKind` `details` and builds both the canonical
  `actionTarget` and the stored ledger `description` (`[<fenceKind>]
  <actionTarget>` + optional scrubbed note) strictly from those validated
  fields hashed into `digest` — never letting caller prose spoof a different
  destination or scope:
  - `upload`: `{host, port? (1..65535), method ("POST"|"PUT"|"PATCH"|"DELETE"), path?, jobId?}` -> `actionTarget = "<METHOD> <host>[:<port>]<path>"` (plus ` [job:<jobId>]` if given). `method: "CONNECT"` is **refused** with `invalid-payload` (opaque `CONNECT` tunnels to upload-gated destinations — every destination in Slice 4 — are refused outright, so no approval card or grant may open a tunnel). Approving and claiming an upload grants **one single-use proxy request** matching that exact `(method, host, port, path)` — never the whole host for the job.
  - `install`: `{host, port? (1..65535), packageName, jobId?}` -> `actionTarget = "<host>[:<port>] (<packageName>)"` (plus ` [job:<jobId>]` if given; rejects secret-shaped `packageName`).
  - `extra-folder`: `{folder (canonical absolute path, non-real-~/.tca in Test), access ("read-only" ONLY in Slice 4; "read-write" is refused), jobId?}` -> `actionTarget = "read-only <folder>"`.
  - `delegation`: `{parentJobId, childJobId, tool, workDir}` -> `actionTarget = "<tool> in <workDir> (<parentJobId> -> <childJobId>)"`.
  - `key-broker-first-use`: `{service, keyName, jobId?}` -> `actionTarget = "<keyName> for <service>"`.
  - `unfenced-override`: `{jobId, tool, workDir, reason?}` with `actionId = "fence.unfenced-override:<jobId>"`, routed through the exact same `buildCanonicalUnfencedOverrideAction` builder used by `claimUnfencedOverride()`, displaying the full scrubbed canonical `workDir` path (never just the folder basename). Claiming with a digest computed for any different `workDir` or action details is refused with `rule-refused`; the shared vectors below pin real canonical SHA-256 digests directly over the vector's canonical `workDir` (zero placeholder digests).
- **Decision card** (in `decisions.inbox` and `decisions.status`):
  `{decisionId, actionId, kind, fenceKind, actionTarget, digest, description,
  askedAt, expiresAt, state, answer, answeredAt, source, withdrawnAt, claimId,
  completionOutcome}`. `state` normalizes ledger `"yes"` -> `"approved"` and
  `"no"` -> `"denied"`. The native Decision Inbox displays the authoritative
  `actionTarget` (and `fenceKind` / `digest`) from the hash-chained ledger
  entry rather than trusting unvalidated prose.
- **History entry** (in `decisions.history`):
  `{seq, type, decisionId, actionId, kind, description, answer, source, outcome,
  at}`.
- **Human provenance & Defer:** `decisions.decide` rejects any `source` or
  `actor` field (`unknown-field`) and stamps `source: "person"` internally.
  `decision: "defer"` never invents an unsupported ledger answer: `keep-pending`
  (default) verifies the card is still pending and unexpired (refusing with
  `decision-conflict` otherwise) and leaves it pending under the ledger's
  default 30-minute TTL (`DEFAULT_AGE_MS`, capped at 24h `MAX_AGE_MS`);
  `withdraw` calls `ledger.withdraw()`.
- **Tampered ledger:** A damaged or externally modified ledger returns
  `decisions-unreadable` on reads, `decisions.ask`, `decisions.decide`,
  `decisions.claim`, and `decisions.finish`.
- **Secret scrubbing:** Card descriptions and details are scrubbed through
  `tools/fence/mask.mjs` before hashing and before returning across stdio.

## Fence Governance Operations (`fence.*`)

| Operation | Payload | Fields added to an `ok` reply |
| --- | --- | --- |
| `fence.profile.plan` | `{jobId, workDir, readOnly?, tool?, toolHome?: string \| null, network?, proxyPorts?, denySubprocessExec?, allowedExecBinary?: string \| null}` | `profile`: `{fenceVersion, jobId, home, workDir, readOnly, fenceCode, tool, toolHome, toolDirs, runtimeDirs, protectedNames, protectedDirs, protectedNamesCount, protectedDirsCount, network, proxyPorts, denySubprocessExec, allowedExecBinary}` — **all structured canonical inputs needed to validate and compile the exact same SBPL in Swift; never raw SBPL** |
| `fence.snapshots.create` | `{jobId, workDir, retentionDays?}` (`retentionDays`: safe int 1..365, default 30; **60s bounded timeout**) | `snapshot` (snapshot summary; mandatory before any writable launch; refuses overlapping active writers with `workspace-busy`) |
| `fence.snapshots.finish` | `{jobId, status?: "completed" \| "interrupted"}` (default `"completed"`; **60s bounded timeout**) | `jobId`, `status`, `completedAt`, `changedDuringJob` (integer when `"completed"`, `null` when `"interrupted"`) |
| `fence.snapshots.list` | `{limit?, afterCursor?}` (`limit`: safe int 1..200, default 50; `afterCursor`: opaque keyset cursor from previous page's `nextCursor`) | `status` (`ready` \| `missing`), `emptyMessage` (`"No recent jobs to undo yet."` when empty, else `null`), `snapshots` (bounded summaries), `truncated`, `nextCursor?` (present when `truncated: true`) |
| `fence.snapshots.inspect` | `{jobId, afterPath?, expectedConflictStateHash?, limit?}` (`limit`: safe int 1..200, default 100; `expectedConflictStateHash`: 64-char hex SHA-256, **required** whenever `afterPath` is supplied so paging stays bound to one inspected state; **60s bounded timeout**) | `jobId`, `status`, `isActive`, `jobInterrupted`, `undoInterrupted`, `hasConflicts`, `conflictStateHash` (64-char hex SHA-256 of inspected project + conflict state), `conflicts` (scrubbed `{path, change}` entries on this page), `changesToRevert` (scrubbed `{path, change}` entries on this page showing every file Undo would touch), `changesToRevertCount`, `warning` (scrubbed string or `null`), `truncated`, `nextAfterPath?` (present when `truncated: true`) |
| `fence.snapshots.undo` | `{jobId, confirmConflictOverwrite?, expectedConflictStateHash?}` (`confirmConflictOverwrite`: boolean, default `false`; `expectedConflictStateHash`: 64-char hex SHA-256, **required** whenever `confirmConflictOverwrite: true`, and also honored on clean jobs when passed by the review sheet; **60s bounded timeout**) | On success: `{jobId, restoredCount, removedCount, verifiedByteForByte, recoveredFromInterruptedUndo, undoneAt}`. Refused with `workspace-busy` if `jobId` is still `status: "active"` (worker must stop and be marked `"interrupted"` first) or if another active job overlaps `workDir`. On post-job edit conflict, post-undo edit conflict, interrupted job (`jobInterrupted: true`), mid-restore interrupted Undo (`undoInterrupted: true`), or stale `expectedConflictStateHash` (`conflictStateChanged: true`): refused with `reason: "undo-conflict"` plus `{jobId, conflictStateHash, conflictStateChanged, jobInterrupted, undoInterrupted, conflicts, warning, truncated}` (up to 50 scrubbed conflicts) |
| `fence.snapshots.prune` | `{retentionDays?}` (safe int 1..365, default 30; **60s bounded timeout**) | `removed` (scrubbed job IDs), `removedCount`, `kept`, `truncated` |
| `fence.keys.list` | `{jobId}` | `jobId`, `keys` (sorted `[{keyName, enabled}]` — **key names only, never values**) |
| `fence.keys.toggle` | `{jobId, keyName, enabled}` (`keyName`: env var name `/^[A-Za-z_][A-Za-z0-9_]{0,127}$/`, rejecting `__proto__`/`constructor`/`prototype` and secret-shaped strings; `enabled`: boolean) | `jobId`, `keyName`, `enabled` |

Notes on Fence Governance rules:

- `jobId` must match `/^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$/`, must not be a
  prototype key (`__proto__`, `constructor`, `prototype`), and must not start
  with `.staging-`.
- **Mandatory pre-launch snapshot lifecycle, exclusive locking, & state-bound
  overwrite confirmation:**
  - Before spawning any writable fenced worker, the native Mac app calls
    `fence.snapshots.create` and refuses to spawn if it fails (including
    `workspace-busy` when another job already holds an active snapshot or
    in-progress Undo on an overlapping writable folder, `snapshots-unreadable`
    when a snapshot record is damaged or the destination is cloud-synced /
    cannot be excluded from Time Machine, or `rule-refused` if `workDir`
    overlaps `--decisions-dir` or `--decisions-store`).
  - On normal clean worker exit (exit `0`, no signal/timeout), the supervisor
    calls `fence.snapshots.finish({ jobId, status: "completed" })` to record
    `postInventory`. When a worker is killed, signaled, timed out, stopped on
    macOS sleep (`NSWorkspace.willSleepNotification`), or exits abnormally, the
    supervisor calls `fence.snapshots.finish({ jobId, status: "interrupted" })`
    (leaving `postInventory: null`, releasing the active-writer lock, and
    keeping `jobInterrupted: true`). `fence.snapshots.undo` refuses any job
    still marked `status: "active"` with `workspace-busy`; after a real app
    crash, restart recovery confirms the worker PID is dead and calls
    `fence.snapshots.finish({ jobId, status: "interrupted" })` so the owner can
    either keep edits and run a new job or run confirmed Undo.
  - Before restoring any in-place job, the Decision Inbox calls
    `fence.snapshots.inspect`, displays `changesToRevert` (protecting owner
    edits saved while the worker ran) plus any `conflicts` or interruption
    warning, and passes `expectedConflictStateHash` to `fence.snapshots.undo`;
    if any file changes while the review sheet is open, Undo refuses with
    `undo-conflict` (`conflictStateChanged: true`) and a fresh
    `conflictStateHash`.
  - True Convo Test calls `fence.snapshots.prune({ retentionDays: 30 })` on
    startup (after `hello` reports `snapshots: "ready"`) and every 24 hours
    while open; `prune` never deletes `active` snapshots or snapshots with
    `.undo-in-progress.json`.
- **Full structured `fence.profile.plan` & independent Swift validation:**
  `fence.profile.plan` never returns an executable Seatbelt SBPL string; it
  returns all 18 structured parameters (`fenceVersion`, `jobId`, `home`,
  `workDir`, `readOnly`, `fenceCode`, `tool`, `toolHome`, `toolDirs`,
  `runtimeDirs`, `protectedNames`, `protectedDirs`, `protectedNamesCount`,
  `protectedDirsCount`, `network`, `proxyPorts`, `denySubprocessExec`,
  `allowedExecBinary`). Before compiling SBPL in Swift,
  `ParticipantSupervisor` independently validates every field: all paths must
  be canonical absolute paths without traversal; `workDir`/`readOnly`/`toolHome`
  must match what the app requested and never overlap `protectedDirs` (or real
  `~/.tca/*` in Test mode); `protectedNames` and `protectedDirs` must be
  supersets of the mandatory built-in secret names and sensitive home folders
  (including real `~/.claude`, `~/.codex`, `~/.gemini`, `~/.grok`, and
  `~/.config/muse*` whenever `toolHome` is isolated); `fenceCode` must match
  the pinned engine helper's own `tools/fence` directory; `runtimeDirs` must be
  existing read-only runtime paths outside `protectedDirs` and `workDir`; and
  `proxyPorts` must match the job's own bound loopback proxy ports. PR 2b must
  test Swift SBPL compilation starting directly from an actual
  `fence.profile.plan` wire reply as well as all 4 cases in
  [seatbelt-sbpl-v3.json](seatbelt-sbpl-v3.json).
- **Live broker enforcement of `fence.keys.toggle`:** `fence.keys.toggle`
  writes `<snapshotsDir>/.job-keys.json` atomically (`0600`, `O_NOFOLLOW`,
  capped at 256 KiB, max 500 jobs and 200 key names per job). The running
  Stage 4B Key Broker reads that authoritative file (`O_NOFOLLOW`, fail-closed
  on symlink/corrupt/unreadable or any `false` entry on either `envKey` or
  `serviceId`) on every request (both before and after async waits), so
  switching a key off takes effect immediately on the very next request. Key
  values never enter `.job-keys.json` or cross the helper wire.
- **Snapshot summary** (in `fence.snapshots.create` and
  `fence.snapshots.list`):
  `{jobId, workDir, createdAt, expiresAt, status, cloneMethod, backupExcluded,
  fileCount, gitMarker, completedAt, undoneAt}` where `gitMarker` is `null` or
  `{isGitRepo, repoRoot, headCommit, branch, dirty, markerRef}` (scrubbed).

## Limits

Every reply line stays within 1 MiB (1,048,576 UTF-8 bytes, newline excluded):

- `decisions.inbox`, `decisions.history`, and `fence.snapshots.list` cap at 200
  items (default 50) and trim items until serialized reply size <= 1 MiB,
  setting `truncated: true`.
- `fence.snapshots.inspect` caps conflicts at 100; `fence.snapshots.undo`
  (`undo-conflict`) caps conflicts at 50; both trim until <= 1 MiB and set
  `truncated: true`.
- `fence.snapshots.prune` trims `removed` names if needed to stay <= 1 MiB and
  sets `truncated: true` while preserving `removedCount`.
- Card descriptions clip at 2,000 characters (`decisions.status` also applies
  a fallback clip to 256 characters if a single card reply would still exceed
  1 MiB); `decisions.ask` rejects descriptions over 1,000 characters and caps
  scrubbed `details` at 8 KiB.
- The app reads at most 1 MiB plus 64 KiB per reply line; a longer line is a
  bad reply and ends the helper.

## What Never Crosses The Wire

- Real API keys, OAuth tokens, Keychain material, encryption keys, recovery
  keys, or `.env` values.
- Raw Seatbelt SBPL strings (only structured `fence.profile.plan` parameters).
- Raw error messages, Node stack traces, SQLite errors, or un-scrubbed local
  paths from inside the helper.
- Anything from real `~/.tca/*` paths or non-`*.test` Keychain items when
  running in True Convo Test.

## The Shared Cases

1. **[engine-helper-v3.json](engine-helper-v3.json)** holds **64 invented
   cases** run deterministically at fixed clock `2026-01-10T12:00:00.000Z`
   covering:
   - Missing stores (cases 1–5): `hello`, empty `decisions.inbox`, empty
     `decisions.history`, empty `fence.snapshots.list`, and empty
     `fence.keys.list` (creating zero files).
   - Envelope & authority refusals (cases 6–10): `v: 2` and `v: 4`
     (`unsupported-version`), unknown operation `fence.bypass`
     (`unknown-operation`), `source` injection in `decisions.decide`
     (`unknown-field`), and malformed JSON (`malformed-envelope`).
   - Cumulative v1/v2 operations on seeded v3 stores (cases 11–15): `hello`,
     `runs.list`, `runs.get` (prompt hidden), `memory.overview`, and
     `memory.list`.
   - Decision Inbox lifecycle, anti-spoofing targets, & single-use claim parity
     (cases 16–35): `decisions.ask` (`extra-folder` `read-only` with
     authoritative target + secret scrubbing, `extra-folder` `read-write`
     refusal, canonical `unfenced-override` displaying full scrubbed folder
     path and real canonical SHA-256 digest, `upload` with `port: 18443` and a
     mismatched caller note proving `actionTarget` comes strictly from
     `actionTarget` comes strictly from validated `details`, and `upload`
     refusing `method: "CONNECT"` with `invalid-payload`), `decisions.inbox`
     (3 pending cards with `fenceKind`, `actionTarget`, and real `digest`, plus
     keyset pagination emitting `nextCursor` and continuing with `afterCursor`),
     `decisions.status` (existing +
     `decision-not-found` on unknown ID), `decisions.decide` (`defer` keeping
     pending, `approve` stamping `source: "person"`, `deny` stamping `source:
     "person"`, `defer` with `withdraw`), empty `decisions.inbox`, full
     canonical override claim lifecycle (`decisions.ask` ->
     `decisions.decide(approve)` -> `decisions.claim` refusing a real digest
     computed for a different `workDir` with `rule-refused` ->
     `decisions.claim` succeeding once with the real canonical digest -> second
     `decisions.claim` refused with `decision-conflict` -> `decisions.finish`
     returning `completionOutcome: "done"` alongside envelope `outcome: "ok"`),
     and full `decisions.history` audit trail.
   - Fence governance, concurrent-writer isolation, & state-bound Undo
     (cases 36–58): `fence.profile.plan` (full 18-field structured proxy params
     including approval-ledger/store `protectedDirs`, isolated `toolHome`, and
     no raw SBPL, plus `rule-refused` when `network: "proxy"` omits
     `proxyPorts`), `fence.snapshots.create`, overlapping active-writer refusal
     (`workspace-busy`), active-job Undo refusal (`workspace-busy`),
     `fence.snapshots.finish` (`status: "completed"` AND killed-worker `status:
     "interrupted"` + `fence.snapshots.inspect` reporting `jobInterrupted:
     true`), `fence.snapshots.list` (full list + keyset pagination emitting
     `nextCursor` and continuing with `afterCursor`), `fence.snapshots.inspect`
     (`snapshot-not-found` on unknown job, post-job conflict with
     `conflictStateHash` and `changesToRevert`, state-bound paging with `limit`,
     `nextAfterPath`, `afterPath`, and `expectedConflictStateHash`, AND
     interrupted job with an edited file showing non-empty `changesToRevert`
     before Undo),
     `fence.snapshots.undo` (`undo-conflict` refusal, stale
     `expectedConflictStateHash` refusal with `conflictStateChanged: true`,
     confirmed byte-for-byte restore with matching `conflictStateHash` on a
     completed job, AND `undo-conflict` refusal + confirmed restore on an
     interrupted job), `fence.snapshots.prune` (>30-day expiry),
     `fence.keys.toggle` (refusing a secret-shaped key name, then enabling
     `STRIPE_KEY`), `fence.keys.list`, and clean `bye`, with `MUST-NOT-APPEAR`
     secret hygiene asserted across every reply.
   - Additional refusal, authority-boundary, and crash-recovery paths
     (`decision-conflict` on defer, `decisions-unreadable` on tampered/symlinked
     ledgers, `snapshots-unreadable` on damaged manifests or cloud-synced
     destinations, approval-ledger overlap refusals, live MCP `tools/list`
     authority-boundary proof that `tca-bridge` exposes zero human-only
     decision/snapshot/key-toggle/override operations, dead-PID lock reaping,
     mid-restore `undoInterrupted: true` recovery, post-undo edit conflict,
     symlinked `allowedExecBinary`, wire-reply SBPL compilation, and Test-mode
     `~/.tca/*` refusals) are covered by CONVO-CORE's `helper-v3-unit.mts` and
     `snapshot-test.mjs` suites.
   - Pinned SHA-256:
     `cb8941117ec2c5184f4c929fb5e003cc27567779d8be2a8e74610edac731e636`
     (identical to CONVO-CORE `tca/bridge/scripts/fixtures/engine-helper-v3.json`,
     verified by `tca/bridge/scripts/helper-vectors-v3.mts`).
2. **[seatbelt-sbpl-v3.json](seatbelt-sbpl-v3.json)** holds **4 synthetic
   Seatbelt SBPL parity cases** (plus `defaultDenyFileReadData: true`,
   `systemReadRoots`, `systemTraverseLiterals`, `xpcDeniedMachServices`,
   `keychainDeniedMachServices`, `appleEventSendDenied: true`,
   `automationAndClipboardDeniedMachServices`,
   `localUnixSocketsAllowedByDefault: false`, and `deniedUnlistedPathSamples:
   ["/Users/Shared/unapproved-notes.txt", "/opt/invented-private/notes.txt",
   "/usr/local/invented-private/notes.txt"]`), all enforcing strict global
   `(deny file-read-data)` with minimal system runtime allowlist, denying all 6
   Keychain Mach services, denying Apple Events (`(deny appleevent-send)` +
   `com.apple.coreservices.appleevents`) and clipboard/pasteboard Mach services
   (`com.apple.pasteboard.1`, `com.apple.pboard`), denying local Unix domain
   sockets by default, and keeping real `~/.claude`, `~/.codex`, and
   `~/.gemini` strictly denied via isolated `toolHome`:
   - `offline-none-tool` (`network: "none"`, no tool dirs)
   - `proxy-pinned-ports-claude-isolated-toolhome` (`network: "proxy"`,
     `(remote tcp "localhost:<port>")` + XPC, Keychain, Apple Events, and
     clipboard denials + no broad local Unix sockets + isolated `toolHome`)
   - `codex-process-exec-locked-proxy-isolated-toolhome` (`network: "proxy"`,
     `(deny process-exec)` + `(allow process-exec (literal ...))` + Apple
     Events and clipboard denials + isolated `toolHome`)
   - `proxy-pinned-ports-gemini-isolated-toolhome` (`network: "proxy"`,
     `(remote tcp "localhost:<port>")` + XPC, Keychain, Apple Events, and
     clipboard denials + no broad local Unix sockets + isolated `toolHome`)
   - Pinned SHA-256:
     `97fb7f376290cd6e48245f0b7ea06f2a4a0ed56faeec7615834dd10a5a1b49f1`
     (identical to CONVO-CORE `tca/bridge/scripts/fixtures/seatbelt-sbpl-v3.json`,
     verified by `tca/bridge/scripts/sbpl-vectors-v3.mts`).

Changing the wire or SBPL rules means updating the contract version / vectors
and both sides in step.
