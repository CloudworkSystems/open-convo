# Engine Join, Slice 6: Builds From a Meeting Room (Work Order, Private Copy, Independent Check, and Export)

Status: Draft (Dec 19, 2026): written after engine-side Phases A1 to A3 passed independent verification on CONVO-CORE main (4e826d0, fc98637, b81033b); awaiting review and owner approval before Phase B code pull requests start.

Builder: an Antigravity building session from the owner's CONVO-CORE project
(`cloudwork-agents[bot]` through `packages/push-gate`). Reviewers: Codex on
every pull request, plus an independent review per
[AGENTS.md](../../AGENTS.md) "Independent reviews". Finish line: the 11-check
Owner Trial in True Convo Test under "Finish Line" below.

Written December 19, 2026, after Join Slice 5 (one set of meeting rooms) was
merged into True Convo Test (#375, #378, #379, #381, #384) and signed off by
the owner on December 14, 2026 (live on Checks 1 and 2, accepting the Dec 12
automated pass for Checks 3 to 8; [trial results](engine-join-rooms-owner-trial.md)).
Engine-side Phases A1 to A3 are complete and independently verified (`PASS`,
`0` P0, `0` P1, `0` P2) on CONVO-CORE `main` (`4e826d0`, `fc98637`,
`b81033b`), delivering the encrypted build store, shared cross-process folder
holds, diff/export verifier, headless planner, metadata-only Runs writer,
Contract v5 `"build this"` room drafting, cumulative Contract v5 helper (67
operations), and 120 pinned shared vectors in
[engine-helper-v5.json](../engine-helper-v5.json). This plan brings the Mac
app and Desk half into OPEN-CONVO through the normal plan-before-code process.

## In Plain Words

Slices 1 through 5 built the **doorbell** (starting and stopping the helper),
the **window** (read-only Runs screen), **one notebook** (one shared encrypted
memory safe), **one front door** (OS-fenced workers and native Decision
Inbox), and **one set of meeting rooms** (read-only multi-seat rooms inside
the Desk).

Slice 6 connects **building** to Desk meeting rooms safely, in **True Convo
Test** only (the real shipping app stays unchanged):

1. **Ask in a room, confirm in a native Mac window:** From a Desk meeting
   room, the owner clicks **Build this…** or types `"build this"`. The room
   lead drafts a plain-English Work Order in one read-only turn without
   running code or editing files. The owner reviews and edits the exact
   outcome, proof lines, project folder, allowed paths, builder, checker (or
   test runner), limits, and what leaves the Mac in a dedicated native
   **Build / Work Order** window before anything starts.
2. **Build inside an isolated private copy:** No AI worker ever writes
   directly into the real project folder. Each build prepares an isolated
   private copy under strict size, file-count, and depth limits, holds a
   shared folder reservation while copying inputs and exporting, and gives the
   builder write access only inside that private copy.
3. **Independent checking enforced by code:** Every writing build passes
   either a separate second agent (**A second agent checks it**, default) or a
   registered offline test runner (**Your tests check it**: `swift-test`,
   `node-test`, or `pytest`) against frozen original test files with at least
   one test executed. Self-checking, modified frozen tests, and edits outside
   allowed paths are refused automatically.
4. **Watch live in Rooms and Runs, export only after approving the real
   diff:** Room timelines and the native **Runs** window show live step
   progress without putting prompts, replies, file paths, or file contents
   into plaintext SQLite logs. Checked candidates freeze with a SHA-256
   digest and open in native **Decision Inbox**, where **Export Release (A)**
   triggers two-stage export: `engine-helper` (`factory.export.begin`) copies
   and verifies the release into a same-volume temporary folder (`tempPath`),
   then native Swift verifies that temp folder and manifest, publishes
   `<project>/releases/<runId>/` atomically with
   `renameatx_np(..., RENAME_EXCL)`, and re-hashes the destination before
   `factory.export.finish` re-verifies on disk and marks the job `exported`.
   **Decline (D)** asks confirmation once before deleting the private copy and
   leaves the live project untouched.

All owner-facing on-screen text stays strictly white-label: **Build**, **Work
Order**, **A second agent checks it**, and **Your tests check it**. No
internal codename, billing wording, or network wording appears on screen. For
compatibility with existing stores, internal Keychain service names keep
`convo-core.factory-key` (and `convo-core.factory-key.test` under
`--keys test-keychain`).

## Settled Design Decisions (Owner Approved Dec 15, 2026)

| ID | Decision | Settled Rule |
| --- | --- | --- |
| **D1** | Cumulative `--contract 5` | Add `--contract 5 --factory-dir <factoryDir>` cumulatively over Contracts v1 to v4, keeping v1 (20), v2 (48), v3 (64 + 4 SBPL), and v4 (50) fixtures byte-identical. Reject `--factory-dir` on contracts 1 to 4 (including v1). Extend the `TCA_TEST_MODE=1` + `--keys keychain` immediate exit-code-2 guard to every contract `>= 2`. Protocol presence never encodes paid entitlements. |
| **D2** | Two checking modes only | Support `build-review` (**A second agent checks it**, default: up to 3 review rounds with at most 2 revisions = max 6 build-job agent calls, one evidence-backed finding per `reqId`) and `build-test` (**Your tests check it**: registered offline non-shell runners `swift-test`, `node-test`, `pytest` only, no `npm-test` or `/bin/sh -c`, frozen baseline test files and configs, `testsRun >= 1`, up to 3 test runs with at most 2 fixes = max 3 build-job agent calls). Lead Work Order drafting sits outside build call caps. Enforce separate checking for consequential changes (`needsSeparateChecker`). |
| **D3** | Private copy + two-stage atomic export | Build inside an isolated private staging copy (one active build at a time on this Mac). Never replace the live project folder. Independently compute the real filesystem diff, SHA-256 `manifestDigest`, `allowedPaths` enforcement, symlink/hard-link/special-file/traversal/alias checks, and frozen-test integrity. Export via `waiting-approval -> exporting -> exported`: the helper (`factory.export.begin`) copies verified files via `O_NOFOLLOW` into a same-volume temporary folder (`tempPath`), and native Swift verifies `tempPath` and the manifest, runs `renameatx_np(..., RENAME_EXCL)`, and re-hashes the destination before `factory.export.finish` re-verifies on disk. No git commits, pushes, merges, or deploys. |
| **D4** | Native Work Order window + Start Over / Discard | Add **Build this…** and `"build this"` handling in Desk Rooms opening native `DeskFactoryWorkOrderWindowController` (`DeskWindowKit`) for drafting, editing, **Start Build (S)**, **Correct (E)**, **Not Now (N)**, **Start Over**, **Discard**, **Ask Again**, and **Try Export Again**. Route checked candidates to native **Decision Inbox** (**Export Release (A)**, **Decline (D)**, **Keep Pending (K)** default, Withdraw hidden, Export disabled until all diff pages load). No automatic resend and no mid-run step resume in V1. |
| **D5** | Test/capability gating & white-label copy | Show Build controls only in True Convo Test when the helper advertises Contract v5 `factory` capability. The shipping app keeps Desk rooms disabled and returns `unknown-operation` for `factory.*`. Keep all on-screen copy white-label. |
| **D6** | Slice 5 sign-off & Room Manager polish | Record the owner's Dec 14 Slice 5 sign-off in [engine-join-rooms-owner-trial.md](engine-join-rooms-owner-trial.md) and [engine-join-rooms.md](engine-join-rooms.md) in PR 1. Fold 4 minor Room Manager and wording fixes into Slice 6 PR 3: (1) vertical hugging on `bannerBox`, (2) folder-overlap wording naming both folders, (3) removing internal slice names on screen (*"Building from a room isn't turned on here. Nothing was started."*), and (4) dynamic expected contract version wording. |

## Architecture & Security Boundaries

### 1. Headless Planner vs. Native `FactoryJobCoordinator`
- `engine-helper` (`--contract 5 --factory-dir <factoryDir>`) stays strictly
  under `(deny network*)`, performs short non-blocking NDJSON turns over
  stdin/stdout, and never spawns AI workers or test runners.
- Native Swift `FactoryJobCoordinator` (`EngineHelperAppWiring`) enforces one
  active build at a time on this Mac, uses a dedicated writable builder CLI
  policy (`FactoryBuilderCLILanePolicy`, allowing edits strictly inside the
  private copy with no-history flags and ephemeral `toolHome` cleanup), runs
  checkers strictly read-only (`writable: false`) over the frozen candidate,
  excludes toolless `local-ollama` seats from builder/checker pickers, and
  terminates active worker/test process groups immediately on **Stop Build**
  without blocking on serialized helper stdio.

### 2. Encrypted Build Store, Shared Folder Holds, & Metadata-Only Runs
- `--factory-dir` stores encrypted jobs (`TCFACT1\n`, AES-256-GCM, `0700` dir,
  `0600` files, `.metadata_never_index`, fail-closed `tmutil addexclusion`,
  `O_NOFOLLOW`, `createIfMissing: false` reads, live-PID locks) and is added
  to `fence.profile.plan`'s `protectedDirs`.
- Cross-process folder holds (`reservations.json` and `external-holds.json`,
  capped at `1 MiB` with bounded `4 MiB` shrink-only recovery) coordinate
  `factory.*`, `fence.snapshots.*`, and `rooms.*` by canonical path plus
  `dev:ino`:
  - Acquired before staging copy (`factory.start`), released at
    `waiting-approval` (so **Keep Pending** never locks the project), and
    re-acquired during `exporting`.
  - Paths are sealed with the owning store's existing key (one key lookup per
    store per operation); live-owner ancestry checks verify both folder IDs
    and nested unsealed descendants before trusting any overlap; exited owners
    use path-only checks so stale identities recover cleanly after reboot or
    folder replacement.
  - Ordinary room chat continues freely during a build (*"Messages here don't
    change the running build."*).
- Plaintext `trace.db` receives metadata only (`Desk Build #<short4>`,
  `"(private)"` workdir, fixed lane codes, fixed step/run statuses, fixed
  failure codes, and boolean `gate_results`). `DeskEngineRuns` maps every
  status cleanly, adds **Open Build…**, and removes CLI trace hints on build
  runs.

### 3. Private Staging, Offline Dependencies, & `fc-*` Snapshot Hygiene
- Staging enforces pre-copy and during-copy bounds (`512 MiB`, `25,000` files,
  depth `32`, free space `>= 2x` copy size + `256 MiB`), excluding `.git`
  internals, prior `releases/`, `.env` / protected names, and helper stores.
- Offline dependency folders (`node_modules`, `.venv`) are copied into a
  separate read-only `trustedDepsPath` beside the builder copy (excluding
  `.build` and `.tca`). Disposable test workspaces combine the checked
  candidate with those immutable dependencies under `network: "none"`.
- Outside excluded dependency folders, new/modified/outside symlinks,
  external hard links, special files, path traversal, and case/NFC alias
  collisions are rejected (`export-unsafe-file`).
- Internal phase snapshots use `fc-<sha256(jobId:phase:attempt).slice(0,24)>`
  so startup crash recovery keeps full visibility via `fence.snapshots.list`,
  while Undo Jobs filters `fc-*` out and the helper refuses direct owner Undo
  on `/^fc-/i` (`rule-refused`).

### 4. Registered Offline Test Runners & Frozen Proof (`build-test`)
- Only three direct non-shell runners are allowed under
  `.registeredTestRunner` (`tool: "none"`, `network: "none"`,
  `unfencedOverride` refused, scrubbed env, zero credentials, process-group
  teardown): `swift-test`, `node-test`, and `pytest`.
- Original test files and runner configs are SHA-256 hashed at start; any
  builder modification or deletion stops the build (`tests-modified`). Empty
  test runs (`testsRun === 0`) fail closed (`zero-tests-ran`).

### 5. Work Order Drafting, Small-Room Roles, & Keyboard Safety
- `"build this"` on v5 parses plain task text and routes strictly to the room
  lead alone, refusing with `rooms-busy` (zero log mutation) if an active turn
  is already running so it never interrupts an active reply. Provenance binds
  to `{proposalId, roomId, roomRevision, ownerMessageSeq, leadSeat,
  deliveryAttempt}` and falls back to the owner's own text if the lead omits a
  task block. When a room has no lead (`leadSeat: null`, `deliveryAttempt: 0`),
  the owner writes the task manually in the Work Order window.
- Work Orders require an outcome, project folder (empty draft allowed until
  chosen via `NSOpenPanel`), `allowedPaths`, `forbiddenPaths`, checkable
  *"How we'll know it worked"* proof lines (`req-1`, `req-2`, ...), builder,
  checking mode, checker/runner, limits, return room, and *"What leaves the
  Mac"*. When calling `factory.prepare`, Swift omits `reqId` for new and
  edited proof lines (or echoes a prior `reqId` only when the statement text
  is verbatim unchanged) and never fabricates numeric IDs, so the helper keeps
  unchanged IDs by exact text match, assigns fresh sequential IDs starting at
  `req-1` for every new or edited statement. Because helper auto-numbering
  (`++last`) is uncapped and can still produce `req-100000` (with
  `readyToStart: true`) on a draft whose counter reached `99,999`, Swift MUST
  validate every returned `reqId` against `/^req-[1-9][0-9]{0,4}$/` before
  enabling **Start Build (S)**, and if numbering is exhausted, keep **Start
  Build (S)** disabled and recover by starting a fresh draft (`factory.prepare`
  without `jobId` or `startOverFrom`) and discarding the exhausted draft.
  Whenever the selected project folder is shown (especially when
  pointing at another seat's private folder), the Work Order window names
  every AI provider that will see its staged copy using `providersSeeingCopy`
  returned by `factory.prepare`.
- Direct editing bumps `jobRevision` and recomputes `workOrderDigest`.
  **Correct (E)** requires a note and uses 1 room turn. **Not Now (N)** keeps
  the draft as *"Work Order waiting"*. Shortcuts `S`, `E`, and `N` ignore text
  focus and key repeats, require key-up, and `Return` never activates **Start
  Build**.
- Small-room roles enforce one role per agent `(seatName, providerId,
  modelId)` across Start Over:

| Room setup | A second agent checks it (`build-review`) | Your tests check it (`build-test`) |
| --- | --- | --- |
| 1 seat | Not available. Add a second seat in Room Manager. | Allowed when a supported runner exists |
| 2 seats, `drafter = owner` | Either seat builds, the other checks | Allowed |
| 2 seats, lead drafted | Blocked until owner edits/adopts directly or adds a 3rd seat | Allowed |
| 3 or more seats | Distinct drafter, builder, and checker by default | Allowed |

### 6. Dedicated Approvals, Two-Stage Export, Spend Gates, & Recovery
- `factory-start` (`15 min`, `"setting"`, hidden from `decisions.inbox`) is
  recorded, confirmed, and claimed atomically by **Start Build (S)** inside the
  Work Order window.
- `factory-export` (`24 hours`, `"publish"`, shown in `decisions.inbox`)
  defaults focus to **Keep Pending (K)**, disables **Export Release (A)**
  until every diff page loads, requires confirmation before **Decline (D)**
  deletes staging, hides Withdraw, and routes strictly through
  `factory.export.decide` (`diffReviewed: true` for approve). As soon as
  `factory.export.decide` records `approve` (`approval.state === "approved"`),
  `factory.discard`, `factory.export.decide`, and `factory.approval.reissue`
  all refuse immediately with `job-active` (even before `factory.export.begin`
  starts), so the Mac UI hides or disables **Discard**, **Decline (D)**, and
  **Ask Again** on a `waiting-approval` build once approved until the export
  finishes or settles back to a fresh unapproved `pending` card or terminal
  status.
- Generic `decisions.ask`, `decisions.decide`, `decisions.claim`, and
  `decisions.finish` (including withdraw) refuse factory kinds and cards with
  `rule-refused`.
- Finish outcomes are strictly `"done" | "failed" | "unknown"`.
- Two-stage export splits responsibility cleanly so the release is copied once:
  1. `engine-helper` (`factory.export.begin`) claims `factory-export` once,
     acquires the exclusive project/destination reservation, copies verified
     files via `O_NOFOLLOW` into a same-volume temporary folder (`tempPath`),
     verifies the staged copy against `manifestDigest`, and records the temp
     folder identity before returning `tempPath`, `destinationPath`, and
     paged `files`.
  2. Native Swift (`FactoryJobCoordinator`) verifies the returned `tempPath`
     and manifest (without copying again), publishes
     `<project>/releases/<runId>/` atomically with
     `renameatx_np(..., RENAME_EXCL)`, re-hashes the published destination
     against `manifestDigest`, and calls `factory.export.finish`, where the
     helper inspects and re-hashes the published destination on disk before
     acquiring the store lock (confirming it is this export attempt's folder,
     `tempPath` is gone, and the published files match `manifestDigest`,
     bracketed by project, private-copy, and role checks) and then
     re-validates project identity, private-copy identity, and role separation
     under the store lock before recording `exported` (falling back to
     `unknown` if that locked check fails). If `export-files` pagination,
     `tempPath` verification, `renameatx_np`, or post-rename verification
     fails after `factory.export.begin` succeeds (`status === "exporting"`),
     native Swift MUST settle the open export via `factory.export.finish`
     (`"failed"` or `"unknown"`) before offering recovery actions, and then
     follow all three possible returned statuses: `exported` (including when
     `renameatx_np` succeeded, Swift reported `"failed"` after a transient
     post-rename check error, and the helper verified the destination on disk
     with `ledgerOutcome: "done"`, showing successful completion and
     suppressing recovery actions and **Discard**, which is refused on
     `exported`), `waiting-approval` (with a fresh pending card: approve the
     new card (**Try Export Again**), **Decline (D)** then **Start Over**, or
     **Discard** while unapproved), or `unknown` (with no approval card:
     **Open Build…** -> **Start Over** or **Discard**).
- Single-attempt `FactoryPhaseSpendAuthorization` binds each phase attempt to
  `(jobId, phase, attempt, providerId, chargeableRoute, callCeiling)`, never
  reusing spend confirmation across phases.
- On relaunch, `factory.reconcile` never auto-resends or auto-exports: dead
  `sent` phases and orphaned starts settle to `unknown`; interrupted
  `exporting` jobs inspect `<project>/releases/<runId>/` and settle to
  `exported` (matching digest), `waiting-approval` (absent), or `unknown`
  (partial or mismatched).
- Desk WebView admits only `factory.list`, metadata-only `factory.get`,
  `factory.stop`, and `factory.workOrderOpen` (plus v5 `"build this"` via
  `rooms.say`), and only in True Convo Test. Because `rooms.get` without
  `surface: "native"` omits lead drafting work and proposal text while still
  returning ordinary room/member folders and owner messages, `DeskHostWebKit`
  MUST explicitly filter folder paths and sensitive fields before forwarding
  room responses to Desk WebView.

## When It Goes Wrong

Answers to the five questions in
[when-it-goes-wrong.md](when-it-goes-wrong.md):

1. **No connection.** The helper itself runs offline (`(deny network*)`). If a
   provider or local service is unreachable or signed out, or the helper stops
   answering (>5s timeout) or hits a contract version mismatch (`expected 5`),
   no live project file is touched, earlier replies and drafts stay intact,
   and the window shows **Retry** (or, once the build has stopped or failed,
   **Start Over** with another seat). An
   unset `--factory-dir` falls back cleanly to Contract v4 with Build controls
   hidden.
2. **Interrupted.** On **Stop Build**, `SIGKILL`, crash, quit, or Mac sleep,
   active worker and test process groups terminate immediately, nothing in the
   live project is modified, and the next launch runs `factory.reconcile`:
   interrupted `sent` steps and orphaned starts become `unknown` (never
   auto-resent), and interrupted exports check `<project>/releases/<runId>/`
   (matching digest -> `exported`, absent -> `waiting-approval`, partial or
   mismatched -> `unknown`) without auto-repeating the move. For builds
   settled to `stopped` or `unknown`, owners choose **Start Over** (fresh
   confirmation) or **Discard** (confirmed before cleanup). For interrupted
   exports settled back to `waiting-approval`, owners approve the new card
   (**Try Export Again**), **Decline (D)** (then **Start Over**), or
   **Discard** (while unapproved). For exports settled to `exported`, the
   window shows successful completion and suppresses recovery actions and
   **Discard**.
3. **Empty or first run.** Before any build exists, `hello`, `factory.list`,
   and `factory.reconcile` open with `createIfMissing: false` and create zero
   files, directories, or keys on disk. A folderless room can still draft a
   Work Order with **Start Build** disabled until a folder is chosen via
   `NSOpenPanel`. A no-lead room opens manual task entry. If no supported
   offline test runner matches the folder, **Your tests check it** is disabled
   with a plain explanation.
4. **Denied or stuck.** Denied provider host or metered-spend approval pauses
   before the next step without sending it (noting earlier steps may have
   already sent work to the selected AI provider). From a paused `running`
   build, the owner can **Open Decision Inbox…** to approve later or click
   **Stop Build** (`running -> stopped`) and then **Start Over** or
   **Discard** (never direct **Discard** on a `running` build). Locked
   (`factory-locked`), busy (`factory-busy`), or damaged (`factory-unreadable`)
   stores fail closed without overwriting files, and every Build, Work Order,
   and Rooms window stays closable with **Retry** available (and **Discard**
   once the build is in a discardable status).
5. **The error message.** Every refusal uses plain words saying what happened
   and what to do next, with no code words, stack traces, or private paths
   leaked into WebView or plaintext logs:

| Failure Mode | What the Owner Sees | Next Action |
| --- | --- | --- |
| No folder selected yet or no separate checker available | *"Pick a project folder and a second agent (or supported test suite) to check this build."* | Pick folder / **Open Room Manager…** |
| Lead drafted no task block and owner gave no task text | *"@oc could not tell what to build from the room messages yet."* | Reply with what to build |
| Unsupported test system for `build-test` | *"Your tests check it isn't available for this folder because no supported test runner was found."* | Pick **A second agent checks it** |
| Another build is already running | *"Another build is running right now. Wait for it to finish or stop it first."* | **Open Build…** |
| Folder is busy with an active build or export | *"This folder is busy with a build right now."* | Wait for the active build or export to finish, or **Stop Build** if a build is running |
| Provider host or metered spend approval pending | *"Build paused before the next step. That step was not sent. Earlier steps may have already sent work to the selected AI provider."* | **Open Decision Inbox…**, or **Stop Build** then **Start Over** or **Discard** |
| Provider host or metered spend approval denied | *"Build paused because approval was denied. That step was not sent. Earlier steps may have already sent work to the selected AI provider."* | **Open Decision Inbox…**, or **Stop Build** then **Start Over** or **Discard** |
| Provider signed out or out of quota | *"The AI provider for this step isn't signed in or hit its limit. Your project was not changed."* | Sign in, or **Open Build…** -> **Start Over** with another seat (click **Stop Build** first if paused) |
| Builder modified frozen tests or runner config (`tests-modified`) | *"The build changed the tests that were meant to check it, so it stopped."* | **Open Build…** -> **Start Over** or **Discard** |
| Test suite ran 0 tests (`zero-tests-ran`) | *"No tests ran, so nothing was checked."* | **Open Build…** -> **Start Over** with **A second agent checks it** |
| Builder changed nothing, or edited outside allowed paths | *"The build made no valid changes inside the allowed paths. Your project was not changed."* | **Open Build…** -> **Start Over** or **Discard** |
| Tests failed after 2 fix attempts, checker blocked after 3 reviews, or `disputed` | *"Build did not pass checks. Your project folder was not changed."* | **Open Build…** -> inspect findings, **Start Over** or **Discard** |
| Unreadable checker report (missing/invalid requirement evidence) | *"The checker's report could not be verified. Your project folder was not changed."* | **Open Build…** -> **Start Over** or **Discard** |
| Call or time limit reached | *"Build hit its step or time limit and stopped. Your project folder was not changed."* | **Open Build…** -> **Start Over** or **Discard** |
| Folder too big, staging copy failed, or disk full | *"Could not prepare a private copy of this folder (folder too large or disk space too low). Your project was not changed."* | Free space or narrow folder, edit Work Order and click **Start Build (S)**, or **Discard** |
| Owner clicked **Stop Build** mid-run (`stopped`) | *"Build stopped. Your project folder was not changed."* | **Open Build…** -> **Start Over** or **Discard** |
| App crash, Mac sleep, force-quit, or engine disconnect mid-step (`unknown`) | *"Build was interrupted. We can't tell if the last step finished, and nothing was sent again automatically."* | **Open Build…** -> **Start Over** or **Discard** |
| Work Order out of date (`revision-conflict`) | If refreshed as a draft: *"This Work Order changed elsewhere and has been refreshed. Review it before starting."* If refreshed as running or another status: *"This build changed elsewhere and has been refreshed to its current state."* | If still a startable draft: review and click **Start Build (S)** (or **Discard**). Otherwise show the refreshed build and only the actions permitted for its current status (for example **Open Build…** or **Stop Build** if already running). |
| Export destination already exists (`export-destination-exists`) | *"Cannot export release because `releases/<runId>` already exists. Your project was not changed."* | If refused before or during export begin (`waiting-approval` with a fresh card): move or rename existing folder and approve the new card (**Try Export Again**), or **Decline (D)** (then **Start Over**) or **Discard**. If destination appeared after staging during `exporting`: finish the export first, and follow the settled status (`exported` shows successful completion with recovery and **Discard** suppressed, `unknown` with no approval card offers **Open Build…** -> **Start Over** or **Discard**, and `waiting-approval` offers **Try Export Again**, **Decline (D)**, or **Discard**). |
| Reviewed candidate files changed before export (`export-candidate-changed`) | *"Cannot export release because the reviewed build files changed after checking."* | If `waiting-approval`: **Open Build…** -> **Decline (D)** (then **Start Over**) or **Discard**. If hit after export begin during `exporting` (for example during `export-files` pagination, where **Discard** is refused): finish the export first, then follow the settled status (`exported` shows successful completion with recovery and **Discard** suppressed, `unknown` offers **Start Over** or **Discard**, or `waiting-approval` offers **Decline (D)** or **Discard**). |
| Unsafe file found in candidate (`export-unsafe-file`) | *"Cannot export release because an unsafe file was found (`<path>`). Your project was not changed."* | If `failed`: **Open Build…** -> **Start Over** or **Discard**. If `waiting-approval`: **Decline (D)** (then **Start Over**) or **Discard**. If hit after export begin during `exporting`: finish the export first, then follow the settled status (`exported` shows successful completion with recovery and **Discard** suppressed, `unknown` offers **Start Over** or **Discard**, or `waiting-approval` offers **Decline (D)** or **Discard**). |
| Export interrupted or failed during copy/rename | If settled to `exported` (verified on disk, even after a reported failure): show export success (release saved in `releases/<runId>`). Otherwise: *"The export didn't finish. Your project files were not changed."* | Settle the open export first (`factory.export.finish` or `factory.reconcile`), then follow all three settled statuses. If `exported` (ledger `done`): show completion and suppress recovery actions and **Discard**. If `waiting-approval` (fresh card): approve the new card (**Try Export Again**), **Decline (D)** (then **Start Over**), or **Discard**. If `unknown` (no approval card): **Open Build…** -> **Start Over** or **Discard**. |
| Decision Inbox approval expired (24h TTL) | *"Build approval expired. Your checked release is still waiting."* | **Open Build…** -> **Ask Again** (or **Discard**) |
| Locked (`factory-locked`), busy (`factory-busy`), or damaged (`factory-unreadable`) build safe | *"Your build safe is locked"* / *"Build store is busy"* / *"Build store is unreadable. Nothing was overwritten."* | **Retry** |
| Unset `--factory-dir` / half-configured v5 / version mismatch (`expected 5`) / shipping app | Unset stays on Contract v4 (*"Building from a room isn't turned on here. Nothing was started."*). Half-configured or mismatch fails closed. Shipping app returns `unknown-operation`. | Fix Test defaults or click **Retry** |

## Pull Request Sequence & File Boundaries

- **PR 1 (this PR, docs only, zero `CODEOWNERS`, `STATUS.md` untouched):**
  `docs/plans/engine-join-factory.md`, `docs/engine-helper-contract-v5.md`,
  pinned `docs/engine-helper-v5.json`, and Dec 14 Slice 5 sign-off in
  `docs/plans/engine-join-rooms-owner-trial.md` and
  `docs/plans/engine-join-rooms.md` (Status line only). `STATUS.md` stays
  untouched while overlapping Desk claims are active.
- **PR 2a (zero `CODEOWNERS`):** Cumulative Contract v5 Swift client in
  `apps/mac/Sources/EngineHelperClient/` (all 67 ops, 120 shared v5 vector
  parity, v1 to v4 tests untouched), settings guards, and typed
  `factory-start` / `factory-export` decision enum cases.
- **PR 2b (single consolidated `CODEOWNERS` PR, after clearing parked
  `apps/mac` claims):** `LaunchRules.swift` and
  `ParticipantProcessSpawner.swift` (24/25-arg v5 launch),
  `EngineHelperConnection.startInOrder` and cumulative v5 dispatch,
  `EngineJoinRoomsManager.swift`, `FencedAgentProcessLaunch`
  (`.registeredTestRunner`, `FactoryBuilderCLILanePolicy`, single-attempt
  `FactoryPhaseSpendAuthorization`, `fc-*` snapshot IDs),
  `FactoryJobCoordinator`, gated `DeskHostWebKit` WebView projection (including
  room folder-path filtering), and minimal `DeskSession.swift` / `main.swift`
  hook.
- **PR 3 (zero `CODEOWNERS`, unclaimed files only):** Native
  `DeskFactoryWorkOrderWindowController`, Decision Inbox build export card
  (and `fc-*` Undo filter), `DeskEngineRuns` status mapping and **Open
  Build…**, Slice 5 Room Manager and wording polish (D6), and unclaimed Desk
  Rooms files (`RoomsWorkspaceView.tsx`, `rooms.ts`, `native-rooms-port.ts`,
  `native-host-codec.ts`, `apps/desk/tests/rooms/*`). Never touch files
  claimed in `TrueConvo/CLAIMS.md` by active Desk, Atlas, push-gate, or
  site-engine threads.
- **PR 4 (True Convo Test switch-on & 11-check Owner Trial):** Enables builds
  in True Convo Test only (shipping app untouched), records trial results in
  `docs/plans/engine-join-factory-owner-trial.md`, and updates `STATUS.md`.

## Finish Line (11-Check Owner Trial in True Convo Test)

In **True Convo Test** only (isolated invented `--factory-dir`, isolated
staging root, invented project folder, local `127.0.0.1` mock provider
servers, `--keys test-keychain` allowing only `*.test` Keychain services, zero
real `~/.tca/*` or `~/.dpi/*` writes):

1. **Backward compatibility, empty first run, & strict v5 startup:** All v1
   (20), v2 (48), v3 (64 + 4 SBPL), and v4 (50) shared vectors pass unchanged.
   On a fresh empty `--factory-dir`, `hello`, `factory.list`, and
   `factory.reconcile` create zero files, directories, or keys on disk. Unset
   `--factory-dir` stays on Contract v4 (*"Building from a room isn't turned
   on here. Nothing was started."*). Half-configured v5, `--factory-dir` on v1
   to v4, stuck helper timeout (`--test-stop-answering`, >5s), and contract
   version mismatch (`expected 5`) fail closed while preserving drafts and
   recovering via **Retry**.
2. **Trust wall, generic-approval defense, & prompt injection:** Forged
   WebView `factory.start` / `factory.export.*` calls return
   `unknown-operation`. Generic `decisions.decide` / `claim` / `finish` /
   withdraw refuse factory decision IDs (`rule-refused`). Agent replies or
   quoted messages containing `"build this"` start no builds. WebView
   `factory.get` returns metadata only, and `DeskHostWebKit` filters folder
   paths and restricted fields from `rooms.get` before forwarding to Desk.
   Real shipping app stays untouched.
3. **Work Order flow, provider disclosure, keyboard safety, & zero-leakage
   Runs:** Test `"build this with a dark theme"`, **Build this…**, **Correct
   (E)** (note + 1 room turn), **Not Now (N)** (reopening via **Open Build…**),
   manual drafting in a no-lead room (`leadSeat: null`), `providersSeeingCopy`
   disclosure naming every AI provider that will see another seat's private
   folder copy, typing `S`/`E`/`N` inside text fields without firing buttons,
   and **Start Build (S)** (single native confirmation, no duplicate start
   card). Confirm live updates in Rooms and **Runs** (`Desk Build #<short4>`)
   with zero canary text in `trace.db`, WAL, logs, staging cleanup,
   `--snapshots-dir`, or worker `toolHome`.
4. **OS Seatbelt isolation, unreachable providers, & single-attempt spend
   gates:** Builder writes only inside private staging, checker runs
   `writable: false` over frozen staging, and `build-test` executes a
   registered offline runner on a disposable copy under `network: "none"`.
   Verify an unreachable or signed-out provider preserves the draft and shows
   the plain sign-in / **Start Over** recovery message. Verify denying
   provider or metered-spend approval before the checker step pauses cleanly
   without reusing the builder's spend authorization, shows the white-label
   earlier-usage warning, keeps the window closable, and allows **Open
   Decision Inbox…**, or **Stop Build** followed by **Start Over** or
   **Discard**.
5. **Code-enforced proof, small rooms, unsupported runner, & frozen tests:**
   Test 1-seat, 2-seat, and folderless rooms (picking a folder via
   `NSOpenPanel`). Verify **Your tests check it** is disabled with the plain
   explanation when no supported runner matches the folder. Verify
   self-review, missing `reqId` findings, unreadable checker reports
   (`report-unverified`), edits outside `allowedPaths`, modified frozen tests
   (`tests-modified`), empty test suites (`zero-tests-ran`), call/time limit
   hits, and staging-size / low-disk failure all fail closed with their
   distinct plain recovery messages and next actions. Verify Swift validates
   returned `reqId` values against `/^req-[1-9][0-9]{0,4}$/` before enabling
   **Start Build (S)** and offers fresh-draft recovery if numbering is
   exhausted.
6. **Shared folder holds, room chat, & Undo hygiene:** Verify room chat
   continues freely during a build (*"Messages here don't change the running
   build."*), a second Start refuses (`job-active`), conflicting Undo or
   folder operations block (`factory-busy`), and internal `fc-*` snapshots
   stay hidden from **Undo Jobs** and refuse direct Undo (`rule-refused`).
7. **Diff, symlink, dependency, & export safety:** Verify offline dependency
   folders work without exporting `node_modules`, and verify
   `factory.export.begin` stages `tempPath` once while Swift only verifies,
   renames atomically, and re-hashes (no double copy). Verify new/outside
   symlinks, external hard links, traversal paths, or a destination appearing
   mid-export fail closed (`export-unsafe-file` / `export-destination-exists`
   / `export-candidate-changed`) with their distinct plain messages and
   without modifying the live project. Verify refusals before or during
   `factory.export.begin` (`export-destination-exists`,
   `export-candidate-changed`, `export-unsafe-file`) leave `waiting-approval`
   with valid recovery paths (re-approve after clearing the destination for
   `export-destination-exists`, **Decline (D)** then **Start Over**, or
   **Discard** while unapproved) without offering illegal direct **Start
   Over**. Verify failures after `factory.export.begin` succeeds while
   `status === "exporting"` (a destination appearing after staging before
   rename, or staged files changing during `export-files` pagination where
   **Discard** is refused until settled) first settle via
   `factory.export.finish` and then offer only the actions legal for the
   settled status (**Start Over** or **Discard** when settled to `unknown`
   with no approval card, or **Try Export Again**, **Decline (D)**, or
   **Discard** only if settled back to `waiting-approval`). Also verify the
   post-rename recovery case where `renameatx_np` succeeds, the caller reports
   `factory.export.finish` with `outcome: "failed"`, the helper verifies the
   destination on disk and settles to `exported` (`ledgerOutcome: "done"`),
   and Swift shows successful completion while suppressing recovery actions
   and **Discard** (which is refused on `exported`).
8. **Stop Build, SIGKILL, sleep, helper restart, & export crash recovery:**
   Test **Stop Build** (non-blocking kill -> `stopped`), `SIGKILL` mid-build
   (`unknown`), crash during `exporting` across all three destination states
   in `factory.reconcile` (absent -> `waiting-approval` + **Try Export
   Again**, matching digest -> `exported`, partial or mismatched -> `unknown`
   without auto-repeating export), helper restart with a live worker, **Start
   Over** (new confirmation), and **Discard** (confirmed first). Verify zero
   stray processes and zero automatic resends.
9. **Decision Inbox export card safety, Decline, & Expiry:** Verify build
   export cards default to **Keep Pending (K)**, disable **Export Release
   (A)** until all diff pages load, ignore held keys across cards, show proof
   lines + `testsRun` count + test-change flag, confirm before **Decline (D)**
   deletes staging while preserving live project edits, recover an expired 24h
   card via **Ask Again**, verify that once **Export Release (A)** sets
   `approval.state === "approved"`, **Discard**, **Decline (D)**, and **Ask
   Again** are hidden or disabled until the approval settles (matching the
   helper's immediate `job-active` guard), and export the exact verified
   manifest on **Export Release (A)**.
10. **Store failure modes, conflicts, window closability, & clean exit:**
    Locked (`factory-locked`), busy (`factory-busy`), and damaged
    (`factory-unreadable`) build stores fail closed without overwriting files;
    stale revisions trigger `revision-conflict` refresh wording (offering
    review and **Start Build (S)** when the refreshed job remains a startable
    `draft`, and showing the current build with only its permitted actions,
    never **Start Build (S)**, when the refreshed job has already moved to
    `running` or another non-draft status); every
    affected Build, Work Order, and Rooms window stays closable with **Retry**
    available (and **Discard** available for builds in a discardable status, or
    after **Stop Build** for a running build) after any refusal. `Command-Q`
    and Mac sleep exit
    with zero active workers, proxies, or reusable claims.
11. **Slice 5 Room Manager & wording polish:** Verify Room Manager `bannerBox`
    height stays compact, folder-overlap refusal names both folders, `"Slice
    5"` and `"Join Slice 6"` no longer appear on screen, and contract version
    mismatch displays the dynamic expected version.

— Antigravity, CONVO-CORE project, thread "261214 SLICE 6"
