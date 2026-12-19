# Engine Helper Contract, Version 5

The wire between True Convo Test and the engine helper when Desk builds are
enabled: strictly cumulative over [Contract v4](engine-helper-contract-v4.md)
(`runs.*` + `memory.*` + `decisions.*` + `fence.*` + `rooms.*`), adding
bounded operations for encrypted build jobs (`factory.*`: Work Order drafting,
one-click start, headless phase planning and claims, metadata-only Runs
updates, dedicated approval cards, two-stage release export, stop, crash
reconciliation, and discard). Plan:
[docs/plans/engine-join-factory.md](plans/engine-join-factory.md).

The shared invented test cases are
[engine-helper-v5.json](engine-helper-v5.json) (120 cases); both Node
(CONVO-CORE) and Swift (OPEN-CONVO) must pass every one byte-for-byte.

Contract v1 ([engine-helper-contract.md](engine-helper-contract.md),
[engine-helper-v1.json](engine-helper-v1.json)), Contract v2
([engine-helper-contract-v2.md](engine-helper-contract-v2.md),
[engine-helper-v2.json](engine-helper-v2.json)), Contract v3
([engine-helper-contract-v3.md](engine-helper-contract-v3.md),
[engine-helper-v3.json](engine-helper-v3.json),
[seatbelt-sbpl-v3.json](seatbelt-sbpl-v3.json)), and Contract v4
([engine-helper-contract-v4.md](engine-helper-contract-v4.md),
[engine-helper-v4.json](engine-helper-v4.json)) stay completely unchanged so
existing Runs, Memory, Decision Inbox, Fence, and Rooms wiring and tests remain
green.

Nothing here connects the Mac app or Desk to the v5 helper yet. Pull requests
2a, 2b, and 3 of the plan do that.

## The Process

- The app starts the helper in Contract v5 mode as:
  `node <helper path> --contract 5 --db <test logbook path> --vault <test vault dir> --memory-db <test memory db path> --decisions-dir <test ledger dir> --decisions-store <test store file> --snapshots-dir <test snapshots dir> --rooms-dir <test rooms dir> --factory-dir <test factory dir> --keys <memory|test-keychain|keychain>`
  with every required flag explicit (and no unknown or duplicate flags), in its
  own process group, under the unchanged macOS `NetworkBlockRule`
  (`sandbox-exec` with `(deny network*)`).
- `--factory-dir` is **required** when `--contract 5` is passed and **rejected**
  (exit code `2`) on `--contract 1`, `2`, `3`, or `4` (including `--contract 1`,
  which otherwise ignores unknown flags, and `--factory-dir=<value>` forms).
- `--factory-dir` MUST be an absolute, non-symlink path outside broad roots,
  protected home folders, and cloud-synced folders, and strictly
  non-overlapping (bidirectional APFS case-insensitive NFC prefix check) with
  every other helper store (`--db`, `--vault`, `--memory-db`,
  `--decisions-dir`, `--decisions-store`, `--snapshots-dir`, `--rooms-dir`)
  and with every project, staging, or worker directory.
- `--factory-dir` is automatically included in `fence.profile.plan`'s
  `protectedDirs` and refused as a `workDir` overlap in
  `fence.snapshots.create`, so fenced workers can never read or modify the
  encrypted build safe and project Undo can never roll back build records.
- `--keys` keeps the exact Contract v2 to v4 semantics (`memory`,
  `test-keychain`, `keychain`), using Keychain service
  `convo-core.factory-key` (or `convo-core.factory-key.test` under
  `--keys test-keychain`, refusing non-`*.test` service names). Passing
  `--keys keychain` while `TCA_TEST_MODE=1` is **rejected immediately (exit
  code `2`) before opening any Keychain provider** across **every** contract
  `>= 2` (v2, v3, v4, and v5). When `--keys test-keychain` or
  `TCA_TEST_MODE=1` is active, Test path guards refuse real `~/.tca/*` and
  `~/.dpi/*` paths.
- Read and probe operations (`hello`, `factory.list`, `factory.get`, and
  `factory.reconcile` on a missing store) open strictly with
  `createIfMissing: false` and create **zero** files, directories, lock files,
  or Keychain items on disk.
- Encrypted build files live under `--factory-dir` with header `TCFACT1\n`,
  AES-256-GCM, a fresh 12-byte random nonce per write, AAD bound to store and
  job identity, `0700` directory mode, `0600` file mode,
  `.metadata_never_index`, fail-closed `tmutil addexclusion`, `O_NOFOLLOW`, and
  atomic temp-plus-rename writes. `store.json` stores `format:
  "convo-core.factory.v1"`, `storeId`, and a `keyCheck` tag authenticated
  before any read or write. Missing or wrong 32-byte keys fail closed with
  `factory-locked`, and damaged or symlinked files fail closed with
  `factory-unreadable` without overwriting.
- Multi-process coordination uses exclusive locks (`factory.lock`,
  `active-job.lock`, and `coordination.lock` inside the shared coordination
  folder `.convo-core-factory-coord` or `.convo-core-factory-coord-test`) with
  live-PID verification (never age-evicting a live lock). Cross-process folder
  holds live in `reservations.json` (active builds) and `external-holds.json`
  (room changes, snapshots, Undo operations, and jobs with active snapshots):
  - Both shared lists are capped at `1 MiB` (`MAX_COORDINATION_BYTES =
    1,048,576` bytes). Pre-write overflow refuses new holds with
    `factory-busy` and leaves the existing file untouched.
  - Oversized `external-holds.json` files up to `4 MiB`
    (`MAX_EXTERNAL_HOLDS_RECOVERY_BYTES = 4,194,304` bytes) support bounded
    shrink-only recovery when dead entries can be removed safely; any damaged
    or unshrinkable list fails closed with `factory-unreadable` and leaves the
    exact bytes, inode, and mtime intact.
  - Hold paths are sealed with the owning store's existing key when a store
    exists (`storeId` + `sealedPath`), keeping key lookups local to a single
    operation (one lookup per store per operation).
  - Ancestry and folder-number validation runs for every entry whose owning
    process is still alive (even if marked ended in this process), never
    marking a hold ended on a damaged list, and validating nested unsealed
    descendants inside the queried folder before trusting any recorded
    overlap (for both external holds and foreign build reservations).
  - Exited-owner holds (`!isPidAlive`) compare path hashes only so stale
    folder identities after a Mac reboot or folder replacement can recover
    cleanly.
  - Folder searches for unsealed holds are bounded to `2,000` folders and `12`
    levels (`MAX_SEARCH_FOLDERS = 2_000`, `MAX_SEARCH_DEPTH = 12`).
- Internal phase snapshots created during builds use snapshot IDs matching
  `/^fc-/i` (`fc-<sha256(jobId:phase:attempt).slice(0,24)>`). They remain
  visible in `fence.snapshots.list` for startup crash recovery while direct
  owner `fence.snapshots.undo` on any `/^fc-/i` ID is refused with
  `rule-refused`.
- Metadata-only Runs logbook writer (`factory-logbook.ts`): `logbook.ts`
  (`runs.list`, `runs.get`) stays strictly read-only. Authorized `factory.*`
  transitions write only fixed words, counts, timestamps, and short failure
  codes into `runs`, `phases`, and `gate_results` inside a single
  transaction:
  - `runs.task`: `Desk Build #<first 4 hex chars of sha256(jobId)>`
  - `runs.workdir`: `"(private)"`
  - `runs.kind`: `"build-review"` | `"build-test"`
  - `runs.status`: `"running"` | `"waiting-approval"` | `"exporting"` |
    `"exported"` | `"declined"` | `"failed"` | `"stopped"` | `"unknown"` |
    `"discarded"` | `"disputed"`
  - `runs.failure`: `null` or one of `"tests-modified"`, `"zero-tests-ran"`,
    `"checks-failed"`, `"budget-exceeded"`, `"stopped-by-owner"`,
    `"interrupted"`, `"export-failed"`, `"disputed"`, `"no-valid-changes"`,
    `"report-unverified"`, `"unsafe-file"`, `"candidate-changed"`,
    `"project-changed"`, `"proof-not-done"`, `"staging-failed"`,
    `"provider-unavailable"`, `"step-failed"`
  - `phases.status`: `"running"` | `"pass"` | `"fail"` | `"waiting"` |
    `"skipped"`
  - `phases.name`: `"build"`, `"test_1"`, `"fix_1"`, `"test_2"`, `"fix_2"`,
    `"test_3"`, `"review_1"`, `"revise_1"`, `"review_2"`, `"revise_2"`,
    `"review_3"`, `"await-approval"`, `"export"`
  - `gate_results`: fixed gate labels `"diff_verified"`, `"allowed_paths_ok"`,
    `"tests_unmodified"`, `"tests_nonzero"`, `"checker_independent"`,
    `"requirements_covered"`, `"export_verified"`
  - `lanes_json`: role keys `"builder"`, `"reviewer"`, `"runner"` mapped to
    fixed codes `"claude"`, `"codex"`, `"gemini"`, `"grok"`, `"muse"`,
    `"simulated"`, `"swift-test"`, `"node-test"`, `"pytest"`, or `"other"`.
  - A missing logbook is initialized only in Test mode; symlinked,
    multi-linked, damaged, or unexpected-schema logbooks are refused and left
    untouched.

## The Envelope

Requests have exactly `{v, requestId, operation, payload}`:

- `v` is `5`. Sending `v: 1`, `v: 2`, `v: 3`, `v: 4`, `v: 6`, or any other
  version to a `--contract 5` helper is refused with `unsupported-version`.
- `requestId` is a non-empty string of at most 128 characters.
- `operation` is one of the **67 cumulative operations**:
  - 4 core/runs operations from Contract v1 (`hello`, `runs.list`, `runs.get`,
    `bye`)
  - 17 `memory.*` operations from Contract v2
  - 7 `decisions.*` operations from Contract v3 (with generic factory bypass
    refusal below)
  - 9 `fence.*` operations from Contract v3 (with `--factory-dir` protection,
    `/^fc-/i` Undo guard, and shared folder holds below)
  - 16 `rooms.*` operations from Contract v4 (with v5 `"build this"` proposal
    drafting, `rooms.get` `surface`, and shared folder holds below)
  - 14 `factory.*` operations (`factory.list`, `factory.get`,
    `factory.prepare`, `factory.start`, `factory.next`, `factory.phase.claim`,
    `factory.phase.record`, `factory.stop`, `factory.reconcile`,
    `factory.approval.reissue`, `factory.export.decide`,
    `factory.export.begin`, `factory.export.finish`, `factory.discard`)
- `payload` is a JSON object. Unknown fields in the envelope or payload are
  refused (`unknown-field`), never ignored.
- Request lines over `64 KiB` (`65,536` UTF-8 bytes) are refused
  (`payload-too-large`) without being parsed.

Replies have `v: 5`, echo `requestId` and `operation`, and add `outcome`:

- `ok`, with the operation's fields below.
- `refused`, with `reason` (plus optional bounded details on `factory.*`
  refusals: `message`, `job: {jobId, status, jobRevision}`, `ledgerPending`,
  `recoveryPending: true`, and native-only `path`; `factory.list`,
  `factory.get`, and `factory.stop` never include `path`). A reply exceeding
  `1 MiB` (`1,048,576` UTF-8 bytes) is downgraded to `payload-too-large`
  (preserving `job: {jobId, status, jobRevision}` when available).

Refusal reasons (cumulative over v4):

```
malformed-envelope unsupported-version unknown-operation unknown-field
invalid-payload payload-too-large run-not-found logbook-missing
logbook-unreadable vault-missing vault-locked vault-unreadable vault-busy
revision-conflict proposal-not-found memory-not-found sensitive-requires-save
decisions-unreadable decisions-busy decision-not-found decision-conflict
snapshots-unreadable snapshot-not-found workspace-busy undo-conflict
rule-refused rooms-missing rooms-locked rooms-unreadable rooms-busy
room-not-found room-exists build-deferred-slice-6 reply-too-long
invalid-transition factory-missing factory-locked factory-unreadable
factory-busy job-not-found job-active proof-not-done runner-unsupported
tests-modified zero-tests-ran export-destination-exists
export-candidate-changed export-unsafe-file
```

Store-internal codes `factory-symlink`, `factory-path-refused`,
`factory-key-error`, and `job-exists` map into the wire reasons above.

## Changes To Earlier Domains Under Contract v5

| Operation / Domain | Contract v5 Change |
| --- | --- |
| `hello` | Reports `contractVersion: 5`, `operations` (all 67 names), and adds `factory` (`ready` \| `missing` \| `locked` \| `unreadable` \| `busy`) alongside `logbook`, `memoryVault`, `vaultRevision`, `decisions`, `snapshots`, and `rooms`. Writes nothing. |
| `decisions.*` | Adds two internal kinds: `factory-start` (action kind `"setting"`, expiry `15 * 60 * 1000` ms, hidden from `decisions.inbox`) and `factory-export` (action kind `"publish"`, expiry `24 * 60 * 60 * 1000` ms, shown in `decisions.inbox`). Descriptions follow `[factory-start] <target>` / `[factory-export] <target>` in `parseAuthoritativeAction`. Generic `decisions.ask` refuses `fenceKind` of `factory-start` or `factory-export`, and generic `decisions.decide` (including `deferMode: "withdraw"`), `decisions.claim`, and `decisions.finish` refuse any factory card with `rule-refused`. |
| `fence.*` | `--factory-dir` is added to `protectedDirs` and rejected as a `workDir` overlap. `fence.snapshots.undo` refuses any `/^fc-/i` job ID with `rule-refused`. `fence.snapshots.create`, `fence.snapshots.finish`, and `fence.snapshots.undo` participate in the shared folder-hold list (returning `factory-busy` or `factory-unreadable` on conflict or damage). `fence.snapshots.list` stays byte-identical to v3/v4. |
| `rooms.say` | On v5 (`--contract 5` with `--factory-dir`), `"build this"` parses as plain task text (so phrases like `"build this with a dark theme"` never misparse a recipe word) and routes strictly to the room lead alone, ignoring other `@name` mentions. Contract v4 keeps `build-deferred-slice-6`. |
| `rooms.delivery.record` | When completing a v5 lead draft turn (`status: "delivered"`), returns `proposal` (`{provenance: {proposalId, roomId, roomRevision, ownerMessageSeq, leadSeat, deliveryAttempt}, status, task, proof, drafter, lead, notice}`). |
| `rooms.get` | Accepts optional `surface: "native" \| "webview"` on v5 and adds `buildProposals` for proposals whose owner message appears on the page. When `surface` is omitted or `"webview"`, each entry carries metadata only (`proposalId`, `roomId`, `roomRevision`, `ownerMessageSeq`, `leadSeat`, `deliveryAttempt`, `status`, `drafter`, `hasTask`, `proofCount`). Only `surface: "native"` adds `lead`, `notice`, `task`, and `proof`. |
| `rooms.attach`, `rooms.member.add` | Participate in the shared folder-hold list under v5 (returning `factory-busy` or `factory-unreadable` on conflict or damage). |

## Build Operations (`factory.*`)

Job IDs match `/^job-[0-9a-f]{24}$/`. Room IDs match `/^[a-z][a-z0-9_-]{0,79}$/`.
Revisions and attempts are positive safe integers. Digests are 64 lowercase
hex characters. Folder paths must start with `/`, contain no NUL bytes, and be
at most 4,096 characters.

The encrypted store defines 12 job statuses (`draft`, `running`, `stopping`,
`waiting-approval`, `exporting`, `exported`, `declined`, `failed`, `stopped`,
`unknown`, `disputed`, `discarded`); active statuses blocking a second build
are `running`, `stopping`, and `exporting`.

One operation runs at a time (`inTurn`), and the helper never writes a ledger
note (`tellLedger`) while a start, a `sent` step, an export, or another live
process holds the build. Replies from mutating operations include
`ledgerPending` (boolean) and the updated `jobRevision`.

| Operation | Surface | Payload | Fields added to an `ok` reply |
| --- | --- | --- | --- |
| `factory.list` | Native + WebView (read) | `{roomId?, cursor?, limit?}` (`limit`: `1..50`, default `20`; `cursor`: `<= 512` chars) | `jobs` (metadata-only summaries), `truncated` (boolean), `nextCursor` (string or `null`). Dynamically halves `limit` to stay within `1 MiB`. Opens with `createIfMissing: false`. |
| `factory.get` | Native + WebView (read) | `{jobId, surface?, include?, afterCursor?, limit?}` (`surface`: `"native"` \| `"webview"`, default `"webview"`; `include`: `"diff"` \| `"export-files"`; `limit`: `1..200`, default `200`) | **WebView** (refuses `include`, `afterCursor`, `limit` with `invalid-payload`): `surface: "webview"`, `job` (`jobId`, `title`, `roomId`, `kind`, `status`, `jobRevision`, `phase`, `round`, `steps: {total, passed, failed}`, `changedFileCount`, `testsRun`, `testsPassed`, `failure`, `canOpenBuild`, `createdAt`, `updatedAt`). **Native default/diff**: `surface: "native"`, `job` (adds `workOrder`, `workOrderDigest`, `readyToStart`, `blockers`, `proposal`, `startedFrom`, `baseCommit`, `branch`, `stagingPath`, `agentCalls`, `phases`, `exportAttempt`, `participation` capped at last 200, `leftAlone` capped at 200, `approval` with `{kind, decisionId, jobId, digest, description, askedAt, expiresAt, state, isExpired}`, and `diff` with `{manifestDigest, changedFileCount, testFilesTouched (<= 200), testFilesTouchedCount, entries, nextCursor}`). **Native `include: "export-files"`** (only while `status === "exporting"` and candidate still matches `manifestDigest`): `surface: "native"`, `include: "export-files"`, `jobId`, `jobRevision`, `exportAttemptId`, `manifestDigest`, `tempPath`, `destinationPath`, `fileCount`, `files`, `filesTruncated`, `nextFileCursor`. Opens with `createIfMissing: false`. |
| `factory.prepare` | Native AppKit only | **Draft / edit:** `{roomId, workOrder, jobId?, expectedRevision?, proposal?, drafter?, ownerAdopted?, seeders?}` (`jobId` and `expectedRevision` must be supplied together or both omitted; `workOrder` requires `outcome`, `allowedPaths`, `requirements`, optional `recipe`, `projectPath`, `forbiddenPaths`, `builder`, `checker`, `runnerId`, `limits`, `needsSeparateChecker`). **Start Over:** `{startOverFrom, expectedRevision}`. | Creates or updates a `draft` (or creates a new `draft` carrying participation history on `startOverFrom`), validates proof lines, role separation (`proof-not-done`), and runner allowlist (`runner-unsupported`), computes `workOrderDigest`, and returns draft summary/position fields (`jobId`, `jobRevision`, `workOrderDigest`, `readyToStart`, `blockers`, etc.). Initializes `--factory-dir` only when empty. |
| `factory.start` | Native AppKit only | `{jobId, expectedRevision, workOrderDigest, stagingRoot}` | Enforces single-job exclusivity (`job-active`), acquires shared project reservation, freezes test digests for `build-test`, atomically records/confirms/claims `factory-start` in `approval-ledger`, writes Runs start metadata, and returns transition fields plus `decisionId`, `ledgerPending`, and `plan` (with `planRevision`). |
| `factory.next` | Native coordinator only | `{jobId, expectedRevision}` | Brings pending ledger notes up to date first (`ready`). Returns `{kind, jobId, jobRevision, ...}`: either `{kind: "phase", plan}` (measuring projected claim size against `1 MiB` before offering), `{kind: "waiting", phase, attempt}`, or `{kind: "ended", ...transition, ledgerPending, approval}`. |
| `factory.phase.claim` | Native coordinator only | **Claim step:** `{jobId, expectedRevision, phase, attempt, planRevision, coordinatorPid}`. **Register workers:** add `workerPids` (1 to 100 positive PIDs) while step is `sent` and owned by `coordinatorPid`. | On claim: reserves call budget, marks step `sent` atomically, verifies reply fits within `1 MiB`, and returns `{jobId, jobRevision, recorded, workersRegistered: false, authorization, plan}` (`recorded: true` only for the winning launch; `plan.test` always includes `runnerId`, `args`, `env`, `testFiles`). On `workerPids`: registers active worker PIDs and returns `{jobId, jobRevision, recorded: false, workersRegistered: true, authorization: null, plan: null}`. |
| `factory.phase.record` | Native coordinator only | `{jobId, expectedRevision, phase, attempt, status: "pass" \| "fail" \| "unknown", failureCode?, findings?, disputes?, testsRun?, testsPassed?, summary?}` | Verifies real diff, `allowedPaths`, frozen-test integrity (`tests-modified`), non-zero test count (`zero-tests-ran`), and per-`reqId` checker evidence; writes Runs metadata; files a 24h `factory-export` card on final pass. Identical duplicate reports are idempotent; conflicting reports refuse with `invalid-transition`. Returns transition fields, `ledgerPending`, and `approval`. |
| `factory.stop` | Native + WebView (stop) | `{jobId, expectedRevision}` | Marks active job `stopped`, writes Runs metadata, settles ledger notes, and returns transition fields plus `ledgerPending` (coordinator terminates active worker/test process groups immediately without blocking on helper stdin/stdout). Idempotent on an already-stopped job. |
| `factory.reconcile` | Native coordinator only | `{}` | Opens with `createIfMissing: false`. Retires closed authorizations, settles dead-PID `sent` phases, orphaned `factory-start` claims, and interrupted `exporting` jobs without touching live other-process leases, and closes stale open factory cards. Returns `{factory, reconciled, activeJobs, problems, ledgerPending, isLedgerReadable, truncated}` trimmed to fit within `1 MiB`. Never auto-resends or auto-exports. |
| `factory.approval.reissue` | Native AppKit only | `{jobId, expectedRevision, decisionId, manifestDigest}` | Refuses open cards (`invalid-transition`). For an expired `waiting-approval` card with unchanged `manifestDigest`, files one fresh 24h `factory-export` card and returns transition fields, `ledgerPending`, and `approval`. |
| `factory.export.decide` | Native AppKit only | `{jobId, expectedRevision, decisionId, manifestDigest, action: "approve" \| "decline", diffReviewed?}` | Refuses `approve` when `diffReviewed` is not `true` (`rule-refused`) or when `manifestDigest` mismatches (`export-candidate-changed`). On `approve`, records owner approval on the ledger card; on `decline`, transitions to `declined` and returns `ledgerPending`. |
| `factory.export.begin` | Native coordinator only | `{jobId, expectedRevision, decisionId}` | Requires an approved `factory-export` card (`rule-refused` otherwise). Claims the card once (`claimId`), acquires exclusive project/destination reservation, transitions `waiting-approval -> exporting` with `exportAttemptId`, checks destination absence (`export-destination-exists`) and symlink/safety rules (`export-unsafe-file`), re-verifies candidate digest (`export-candidate-changed`), and returns transition fields, `ledgerPending: false`, `exportAttemptId`, `claimId`, `manifestDigest`, `tempPath`, `destinationPath`, `fileCount`, `files`, `filesTruncated`, and `nextFileCursor`. |
| `factory.export.finish` | Native coordinator only | `{jobId, expectedRevision, exportAttemptId, claimId, outcome: "done" \| "failed" \| "unknown", destinationManifestDigest?}` | Refuses `outcome: "done"` without `destinationManifestDigest` (`invalid-payload`). Marks `exported` only when destination digest matches `manifestDigest`, finishes the ledger claim (`"done" | "failed" | "unknown"`), releases the reservation, updates Runs metadata, and returns transition fields, `ledgerPending`, `ledgerOutcome`, and `approval`. |
| `factory.discard` | Native AppKit only | `{jobId, expectedRevision}` | Disposes `draft`, `failed`, `stopped`, `unknown`, `disputed`, or `declined` jobs (refusing `exported` with `invalid-transition`), closes any open ledger card, updates Runs metadata to `discarded`, and returns transition fields plus `ledgerPending`. |

## Limits

- Request line: `64 KiB` (`65,536` UTF-8 bytes).
- Reply line: `1 MiB` (`1,048,576` UTF-8 bytes, newline excluded).
- `factory.list` `limit`: `1..50` (default `20`); `cursor`: `<= 512` chars.
- `factory.get` diff / `export-files` `limit`: `1..200` (default `200`).
- `participation`, `leftAlone`, `testFilesTouched`, and `disputes` arrays:
  capped at `200` entries shown (counts always report totals).
- `workOrder.outcome`, `summary`, and dispute `reason`: `<= 64 KiB` input
  (`MAX_EVIDENCE_CHARS = 4_000`, `MAX_SUMMARY_CHARS = 8_000` enforced by the
  planner).
- `allowedPaths`, `forbiddenPaths`, `requirements`: up to `1,000` entries each
  (`<= 4,096` chars each).
- `workerPids`: `1..100` positive PIDs per call.
- Staging bounds: `MAX_STAGING_BYTES = 512 MiB`, `MAX_STAGING_FILES = 25,000`,
  `MAX_STAGING_DEPTH = 32`, `MIN_FREE_RESERVE_BYTES = 256 MiB`, `MAX_LINK_HOPS
  = 40`.
- Sealed job file: `MAX_SEALED_JOB_BYTES = 32 MiB`.
- Shared coordination lists (`reservations.json`, `external-holds.json`):
  `MAX_COORDINATION_BYTES = 1 MiB`; bounded shrink-only recovery on
  `external-holds.json` up to `MAX_EXTERNAL_HOLDS_RECOVERY_BYTES = 4 MiB`.
- Unsealed folder search: `MAX_SEARCH_FOLDERS = 2,000`, `MAX_SEARCH_DEPTH =
  12`.
- Approval expiry: `factory-start` `15 min` (`900,000` ms); `factory-export`
  `24 hours` (`86,400,000` ms).
- Registered offline test runners: `swift-test`, `node-test`, `pytest` only
  (`npm-test` is refused with `runner-unsupported`).

## What Never Crosses The Wire

- Real API keys, OAuth tokens, Keychain material, encryption keys, recovery
  keys, or `.env` values.
- Project file contents (`INVENTED-V5-FILE-TEXT-MUST-NOT-APPEAR` in the shared
  fixture) in any reply.
- Work Order prompts, task text, file paths, diffs, or checker findings on
  `webview` projections (`surface !== "native"`), `factory.list`,
  `factory.stop`, `rooms.get` without `surface: "native"`, or `trace.db`.
- Raw Seatbelt SBPL strings, Node stack traces, or SQLite errors.
- Anything from real `~/.tca/*`, real `~/.dpi/*`, or non-`*.test` Keychain
  items when running in True Convo Test.

## The Shared Cases

**[engine-helper-v5.json](engine-helper-v5.json)** holds **120 invented
cases** run deterministically at fixed clock `2026-01-15T12:00:00.000Z` with
`mustNotAppear: ["INVENTED-V5-FILE-TEXT-MUST-NOT-APPEAR"]` and
`nativeOnly: ["INVENTED-V5-TASK-TEXT-NATIVE-ONLY"]`:

- Envelope & version guards (cases 1 to 4): malformed JSON, `v: 4` on v5
  (`unsupported-version`), unknown envelope field, and unknown operation
  `factory.approve`.
- Empty, locked, and damaged build stores (cases 5 to 12): `hello`,
  `factory.list`, `factory.get`, and `factory.reconcile` against `missing`,
  `locked`, and `unreadable` targets with zero store creation.
- Room setup, `"build this"` drafting, and proposal visibility (cases 13 to
  24): three-seat room (`fit`), `"build this with a dark theme"` routed to the
  lead alone (ignoring a second seat mention), proposal delivery, `rooms.get`
  metadata-only vs `surface: "native"`, `factory.prepare` from proposal, and
  `factory.discard`.
- Work Order validation, folderless draft, one-click start, & folder holds
  (cases 25 to 38): unknown field, vague proof, self-check (`proof-not-done`),
  unregistered runner `npm-test` (`runner-unsupported`), folderless draft +
  refused start, owner edit, `hello` (`factory: "ready"`), stale revision,
  `factory.start`, `decisions.status` (`used`), `decisions.inbox` (no second
  start card), `fence.snapshots.create` / `rooms.attach` refused
  (`factory-busy`), and `fence.snapshots.undo` on `fc-*` refused
  (`rule-refused`).
- Full `build-review` cycle, pagination, & generic-approval bypass refusal
  (cases 39 to 67): `factory.next`, single-winner `factory.phase.claim`,
  builder pass + idempotent repeat + conflicting report refusal, fail review,
  revise, pass review filing export card, `decisions.inbox`, `factory.get`
  (`webview` vs `native`), `factory.list` cursor pagination, and all generic
  `decisions.decide` (`approve`/`deny`/`defer`/withdraw), `decisions.claim`,
  `decisions.finish`, and `decisions.ask` refusals (`rule-refused`).
- Two-stage atomic export, `export-files` paging, & Runs metadata (cases 68 to
  86): open-card reissue refusal, unapproved begin refusal, `diffReviewed:
  false` refusal, mismatched digest (`export-candidate-changed`), approve,
  `export-destination-exists` recovery + re-approval, `factory.export.begin`,
  `include: "export-files"` paging + invalid cursor / webview / unknown
  include refusals, `done` without digest refusal, `factory.export.finish`,
  post-export `export-files` refusal, `runs.get` metadata outline, and
  discarding an exported build refused.
- `build-test` guards, `Start Over`, `factory.stop`, `export-unsafe-file`,
  decline, & shutdown (cases 87 to 120): `node-test` build, `job-active`
  exclusivity, `zero-tests-ran`, `Start Over` + `tests-modified`,
  `factory.stop` (twice) + `factory.discard`, final `build-review` with
  outside symlink (`export-unsafe-file`), owner decline, `job-not-found`,
  `factory.reconcile`, and `bye`.

- Pinned SHA-256 of [engine-helper-v5.json](engine-helper-v5.json):
  `3986f692ae6e6cae93a87a8d98d003fa9574fb3a9918f44f24ba3ef5d291d6d4`
  (byte-identical to CONVO-CORE
  `tca/bridge/scripts/fixtures/engine-helper-v5.json`, verified by
  `tca/bridge/scripts/helper-vectors-v5.mts`).
- All 5 earlier pinned fixtures remain unchanged:
  - `engine-helper-v1.json` (20 cases):
    `955abe5153593eabb3c2587493335ed1c2d2c69b957afef1e52b3d84f9b72853`
  - `engine-helper-v2.json` (48 cases):
    `771de578f5a6cc1dde69e3fe55b335f1463bc87470879b601aab27c78737bdc6`
  - `engine-helper-v3.json` (64 cases):
    `cb8941117ec2c5184f4c929fb5e003cc27567779d8be2a8e74610edac731e636`
  - `engine-helper-v4.json` (50 cases):
    `efe41088add33b0e8a15b6adb3afcc34cead1aec81be1a1cb8a04e72f50aae7a`
  - `seatbelt-sbpl-v3.json` (4 cases):
    `97fb7f376290cd6e48245f0b7ea06f2a4a0ed56faeec7615834dd10a5a1b49f1`

Changing the wire rules means updating the contract version / vectors and both
sides in step.
