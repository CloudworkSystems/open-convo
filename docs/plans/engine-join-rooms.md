# Engine Join, Slice 5: One Set of Meeting Rooms (Desk Sessions & Engine Rooms Become One)

Status: Built (Dec 14, 2026): PRs 1, 2a, 2b, 3, and 4 merged (#375, #378, #379, #381, #384); owner signed off live on Trial Checks 1 and 2 Dec 14 and accepted the Dec 12 automated pass for Checks 3 to 8 (two minor Room Manager polish items folded into Join Slice 6 PR 3).

Builder: an Antigravity building session from the owner's CONVO-CORE project
(`cloudwork-agents[bot]` through `packages/push-gate`), starting code pull
requests only after this plan merges on the owner's quoted yes (and coordinating
the single `CODEOWNERS`-protected wiring pull request with any active `apps/mac`
claims). Reviewers: Codex on every pull request, plus an independent review
(GrokBot using a non-Gemini model, or a fresh Claude review standing in after
60 minutes), as [AGENTS.md](../../AGENTS.md) "Independent reviews" sets out.
Finish line: under "Finish Line" below.

Written December 10, 2026, after Join Slice 4 (one front door — fenced agents
and unified Decision Inbox) merged into True Convo Test (PRs #361–#365;
[plan](engine-join-fence.md)). All three engine-side phases in CONVO-CORE
(Phase A1: AES-256-GCM encrypted room store with `TCROOM1\n` framing, `0700`
directory hygiene, Spotlight and fail-closed macOS Time Machine exclusion,
dead-PID-reaping lock, `O_NOFOLLOW` symlink refusal, cross-seat `readFirst`
isolation, and `PROFILE-HIERARCHY-PLAN.md` bumped to `--contract 5`; Phase A2:
pure headless `RoomTurnPlanner` with deterministic `<= 80`-character `jobId`,
strict `none | retry-pending -> sent -> delivered | unknown` state transitions,
crash/force-quit dangling-`"sent"` reconciliation without auto-resend,
single-counted retried turns, `reply-too-long` refusal without truncation,
subthread opener-only folder inheritance, and log-preserving `"build this"`
refusal; Phase A3: cumulative `engine-helper` Contract v4 with all 16 `rooms.*`
operations, Seatbelt `protectedDirs` inclusion of `--rooms-dir`, dynamic 1 MiB
page trimming, Test-mode `rooms.importLegacy` hard refusal, and 50 pinned shared
vectors) are built, independently verified (`PASS`), and merged on CONVO-CORE
`main` (`f33bf53`). This plan brings the app and Desk half into OPEN-CONVO
through the normal plan-before-code process.

## In Plain Words

Slices 1 through 4 built the **doorbell** (starting and stopping the engine
helper), the **window** (the read-only Runs screen), **one notebook** (one
shared encrypted memory safe), and **one front door** (OS-fenced workers and one
native Decision Inbox).

Slice 5 builds **one set of meeting rooms** so a Desk conversation with more
than one AI participant and an engine room become the same thing — and a
**three-project room** (for example, three project seats each reading its own
project folder) runs directly in the app instead of the Terminal:

- Today, engine rooms live as plaintext JSONL files outside the app and start
  seats from the command line, while OPEN-CONVO's Desk (`apps/desk` and
  `apps/mac`) runs single-participant conversations (one local Ollama model or
  one Claude seat) with no multi-seat room orchestration, per-seat folder
  attachment, or room-level turn budget.
- With Slice 5 finished in **True Convo Test** (against an isolated invented
  `--rooms-dir`, isolated invented project folders, and `--keys test-keychain`
  allowing only `*.test` Keychain service names — never touching real
  `~/.tca/*`, real `~/.dpi/*`, or the real True Convo app):
  1. **One encrypted room safe:** Room metadata, seat rosters, attachments,
     messages, delivery records, and subthread verdicts live in an AES-256-GCM
     encrypted room store (`TCROOM1\n` format, `0700` directory permissions,
     Spotlight and Time Machine excluded, and denied inside Seatbelt
     `protectedDirs`) — no plaintext room transcripts on disk and no fenced
     worker can read the room safe directly.
  2. **Every room seat enters through a strictly read-only front door:** Each
     CLI seat (Claude, Gemini, Grok, Codex, Muse) runs **strictly read-only**
     inside macOS Seatbelt (`ParticipantSupervisor` + Slice 4 fenced launcher),
     locked to its own attached folder (pairwise disjoint from `room.folder`
     and every other seat's private folder, or an isolated empty read-only
     directory when folderless), with per-provider host approvals and
     metered-spend consent. Local Ollama seats (`transport: "local-ollama"`)
     run through OPEN-CONVO's existing toolless `OllamaClient`
     (`127.0.0.1:11434`, zero filesystem/shell tools, zero internet).
  3. **Words are shown, never obeyed:** Other members' messages reach a seat as
     JSON-quoted data under their author's name. Only the owner adds or removes
     seats, attaches folders, sets domains, nesting, or lead (chat mentions
     never overwrite the lead), or confirms or corrects lead-opened subthreads
     (unconfirmed subthreads refuse `rooms.say` until native confirmation) —
     exclusively from **native AppKit controls**, never from WebView JavaScript
     or agent replies.
  4. **No runaway loops or double billing:** Every owner message buys at most
     **3 agent turns** by default (configurable `1..5`, then halts until the
     owner speaks), every delivery records a crash-safe `"sent"` event with a
     fixed `deliveryRequestId` (`room-<roomId>-<seq>-<seat>`) *before*
     spawning, and any dangling `"sent"` delivery after a crash or force-quit is
     reconciled to `"unknown"` on relaunch — never auto-resent until the owner
     explicitly clicks **Retry**.
  5. **Read-only consultation only:** `"build this"` recipe execution stays
     deferred to **Join Slice 6** (refused cleanly with a plain-English notice
     and zero log mutation in Slice 5).

## Settled Design Decisions

These four architecture choices govern the engine, Mac app, and Desk
implementation:

1. **D1 — Encrypted room event logs from day one:**
   - Room event logs under `--rooms-dir <roomsDir>` are sealed with
     **AES-256-GCM** using the same custody and AAD model as Join Slice 3's
     memory safe (`TCROOM1\n` header, fresh 12-byte nonce per write, AAD bound
     to `storeId + roomId`, Keychain service `convo-core.rooms-key` /
     `convo-core.rooms-key.test`, `MemoryKeyProvider` in unit tests, `0700`
     directory permissions, `.metadata_never_index`, and fail-closed macOS
     `tmutil addexclusion`).
   - Read and probe operations (`hello`, `rooms.list`, `rooms.get`,
     `rooms.resume` on a missing store) open strictly with `createIfMissing:
     false` (creating zero files or Keychain items). `rooms.create` initializes
     `store.json` (with an AES-256-GCM `keyCheck` tag bound to `storeId`) and
     the Keychain key **only** when `--rooms-dir` contains neither `store.json`
     nor any `*.sealed` room files; whenever `store.json` already exists, the
     loaded 32-byte key is authenticated against `keyCheck` (or an existing
     sealed file) before any write, failing closed with `rooms-locked` and
     leaving the directory untouched on a missing or wrong key. Every sealed
     room write verifies `<= 32 MiB` before atomic replacement
     (`payload-too-large` on overflow, preserving the last readable history).
   - `--rooms-dir` is protected from all fenced workers via Seatbelt
     `protectedDirs` (and refused as a `workDir` overlap in
     `fence.snapshots.create`), refused on broad roots, leaf symlinks,
     cloud-synced folders, and overlapping store directories, and refused on
     real `~/.tca/*` or `~/.dpi/*` in True Convo Test.
   - Legacy `~/.dpi/tca-rooms` import (`rooms.importLegacy`) is strictly opt-in,
     read-only on legacy files, scrubbed and sanitized before creating encrypted
     rooms, native-only, and **hard-refused in True Convo Test**.
2. **D2 — Cumulative `--contract 4` for Join Slice 5:**
   - Contract v4 (`--contract 4 --rooms-dir <roomsDir>`) is strictly cumulative
     over Contract v3 (`runs.*` + `memory.*` + `decisions.*` + `fence.*` +
     `rooms.*`), keeping Contract v1 (20 vectors), Contract v2 (48 vectors), and
     Contract v3 (64 vectors + 4 SBPL vectors) byte-identical.
   - Downstream profile-hierarchy contract work moves to `--contract 5` so no
     two plans share Contract v4.
3. **D3 — Desk WebView chat + Native AppKit trust wall:**
   - **Desk WebView (`apps/desk`)** renders the multi-seat meeting room
     conversation: room tree/list with domain badges, seat roster pills showing
     `speaksFor`, message timeline under each author's name, `@name` composer
     autocomplete, turn-budget indicator, Stop button, *"Retry interrupted
     reply"* trigger, read-only subthread status banners, and a zero-arg
     *"Manage room…"* button (`rooms.manageOpen`).
   - **Native AppKit (`DeskWindowKit`)** strictly owns all authority mutations:
     creating rooms, adding/removing seats, attaching room or per-seat folders
     (`NSOpenPanel`), setting `read-first` files, setting domains/nesting/lead,
     confirming/correcting lead-opened subthreads, legacy import, and Slice 4
     provider/fence approvals.
   - `DeskHostWebKit` advertises and admits WebView room calls **only** when
     `EngineJoin` is active in True Convo Test, returning `unknown-operation`
     for all `rooms.*` calls in the real app.
4. **D4 — Strictly read-only consultation in Slice 5 (`"build this"` in Slice 6):**
   - Slice 5 seats run 100% read-only (project folder mounted `read_only` — or
     an isolated empty read-only directory when folderless — plus an isolated
     empty scratch `work_dir`, zero write/edit/build tools).
   - Any `"build this"` phrase in `rooms.say` returns `outcome: "refused",
     reason: "build-deferred-slice-6"` **without mutating the encrypted room
     log**, explaining that room-triggered builds arrive in Join Slice 6.

## Core macOS Process & Trust Boundaries

Just like Join Slice 4, `engine-helper` runs inside `NetworkBlockRule` (`(deny
network*)`) and macOS `sandbox-exec` forbids nested sandboxes. Therefore:

1. **`engine-helper` (`--contract 4`) stays strictly `(deny network*)` and
   never spawns AI CLIs.** It owns:
   - The encrypted room store (`--rooms-dir`, sealed with `TCROOM1\n`
     AES-256-GCM) and adding `--rooms-dir` (alongside `--decisions-dir`,
     `--decisions-store`, `--db`, `--memory-db`, `--vault`, and
     `--snapshots-dir` plus SQLite `-wal`/`-shm` and `.journal.json` sidecars)
     to Seatbelt `protectedDirs` and snapshot overlap checks.
   - Pure deterministic routing (`@name`, spoken `@ name`, lead assignment,
     unknown-name refusal, 3-turn budget tracking folded by
     `deliveryRequestId`, newcomer brief vs. catchup prompt assembly,
     `O_NOFOLLOW` + `fstat().isFile()` + bounded 64 KiB read + secret-scrubbed
     `readFirst` loading, JSON-quoted peer data wrapping, and subthread
     proposal parsing / depth checks preserving only `opener.folder` and
     `opener.speaksFor`).
   - Returning a structured `deliveryPlan` (`deliveryRequestId` =
     `room-<roomId>-<seq>-<seat>`, 1-based `attempt`, deterministic `<= 80`-char
     `jobId` unique to `(deliveryRequestId, attempt)` so Retry never collides
     with an earlier launch's snapshot ID, `roomId`, `roomRevision`,
     `messageSeq`, seat metadata, bounded read-only prompt text capped at 20
     `readFirst` files / 60,000 cumulative `readFirst` chars / 256 KiB history
     so replies stay safely within the 1 MiB wire budget, and structured Slice 4
     `fencePlan` inputs with `transport: "fenced-cli" | "local-ollama"`,
     `writable: false`, seat/room folder mounted strictly `read_only`,
     `needsIsolatedReadOnlyDir`, `network`, `denySubprocessExec`,
     `requiresProviderHostApproval`, and `requiresMeteredSpendConfirmation`).
2. **The Mac app (`RoomTurnCoordinator` + Slice 4's `ParticipantSupervisor` and
   `FencedAgentProcessLaunch`) executes each seat turn:**
   - Holds an in-memory **per-room turn serializer / floor lock** with
     **atomic stored-revision and cross-process lease checks before stopping
     any active worker**:
     - When an interrupting `rooms.say` arrives while a seat turn is active,
       `RoomTurnCoordinator` submits `rooms.say(roomId, body,
       expectedRevision)` to `engine-helper` **first**, while the active worker
       is still running. `engine-helper` atomically checks `expectedRevision`
       against the stored room revision under `rooms.lock` (plus `"build
       this"`, `body`, unconfirmed subthread rules, and cross-process PID
       leases). If any check fails (including a concurrent edit from Window B
       making Window A's `expectedRevision` stale, a different live app process
       owning the active delivery -> `rooms-busy`, or a 32 MiB append failure
       where deferred lease commits preserve the active lease), `rooms.say`
       refuses with zero log or lease mutation and the active worker keeps
       running untouched. Only when `rooms.say` returns `outcome: "ok"` (same
       owning process, having atomically closed the superseded delivery as
       `"unknown"` / `"interrupted-by-owner"` and appended the new owner
       message in one transaction) does `RoomTurnCoordinator` terminate its
       local superseded worker process group cleanly, discard any late output,
       and proceed to the new `nextDeliveryPlan`.
     - Native `rooms.member.remove` follows the exact same atomic rule:
       `engine-helper` validates stored `expectedRevision` and cross-process
       leases **first** (refusing stale removals with `revision-conflict` and
       other-process live turns with `rooms-busy` without stopping anything),
       atomically marks any same-process active delivery for that seat
       `"unknown"` / `"seat-removed"` and appends `left`, and only on `outcome:
       "ok"` does the owning `RoomTurnCoordinator` stop that seat's worker.
     - Clicking **Stop** (`rooms.stop`) works both after dispatch (`sent ->
       unknown`) and while a retry is waiting for approval (`retry-pending ->
       unknown`, clearing the lease and bumping `roomRevision` so any late
       approval is refused and the owner can click Retry again).
   - **Folderless room, local Ollama, per-job Test mock proxy, & no-history CLI
     enforcement:**
     - For `transport: "fenced-cli"`, whenever
       `fencePlan.needsIsolatedReadOnlyDir == true`, `RoomTurnCoordinator`
       provisions an isolated empty read-only directory (disjoint from scratch
       `workDir` and `--rooms-dir`) as `readOnly[0]`.
     - Every supported `fenced-cli` lane MUST launch in a verified **no-history
       / no-session-persistence mode** (such as `--no-session-persistence` for
       Claude and `--ephemeral` / no-history flags for other supported CLIs);
       any lane lacking a verified no-history launch mode is refused before
       spawn, and each job's isolated scratch `workDir` and ephemeral
       `toolHome` are wiped on exit/teardown so no plaintext room transcript
       persists outside the encrypted room store.
     - **True Convo Test local mock proxy wiring:** Because Slice 4's Test
       Internet Gatekeeper rejects every destination except the configured
       local mock server (`strictAllowedTargets`), PR 2b's `RoomTurnCoordinator`
       provisions a per-job loopback proxy sidecar (using Slice 4's Key Broker
       / HTTP Gatekeeper pinned to that job's loopback ports and configured
       strictly for the local mock provider `host:port`, never public provider
       traffic), passes those exact `proxyPorts` to `FencedAgentLauncher`, and
       routes any required host approval, metered-spend consent, or single-use
       upload approval through Slice 4's native AppKit Decision Inbox so the
       three-seat trial runs end-to-end locally with zero external internet
       calls.
     - For `transport: "local-ollama"`, `RoomTurnCoordinator` dispatches the
       helper-assembled read-only prompt through OPEN-CONVO's existing toolless
       local `OllamaClient` (`127.0.0.1:11434`, zero filesystem/shell tools,
       zero internet, no cloud host approval or metered-spend prompt).
   - Before spawning a `fenced-cli` seat, verifies D5 provider host approval
     (for cloud seats) and per-launch in-memory `MeteredRouteSpendConfirmation`
     (when `requiresMeteredSpendConfirmation == true`) and compiles/verifies
     Seatbelt SBPL in Swift from the structured `fence.profile.plan` wire reply
     with `--rooms-dir` included in `requiredProtectedStorePaths`.
   - Calls `rooms.delivery.record(status: "sent", deliveryRequestId,
     planRevision: plan.roomRevision)` **before** spawning a worker or sending
     an `OllamaClient` request, and **dispatches ONLY when the reply returns
     `outcome: "ok"` AND `recorded === true`** (guaranteeing both atomic
     revalidation that folder access / seat roster / `readFirst` did not change
     while approval was open — refusing stale plans with `revision-conflict` —
     and single-winner mutual exclusion if two windows race for the same
     delivery plan).
   - Collects the bounded reply (capped at `MAX_BODY = 20_000` characters; if
     exceeded, tears down the worker and records `"unknown"` with `error:
     "reply-too-long"` instead of silently truncating), tears down the worker
     process group cleanly on Stop / window close / macOS sleep / app quit /
     timeout, and calls `rooms.delivery.record(status: "delivered" | "unknown",
     ...)`.
   - On relaunch after crash or force-quit, calls `rooms.resume`, which checks
     `.delivery-leases.json` (written on both `rooms.delivery.retry` and
     `rooms.delivery.record(status: "sent")`) so any live `retry-pending` or
     `sent` delivery owned by a different running process is left untouched
     (`activeDeliveries`) and only dead-PID or same-process dangling deliveries
     reconcile to `"unknown"` (`error: "interrupted-before-completion"`) —
     **never auto-resending**. The owner explicitly clicks **Retry**
     (`rooms.delivery.retry`) to re-dispatch using the exact same
     `deliveryRequestId` (no double-counted turn budget) and a fresh `attempt`
     + `jobId` (no snapshot-ID collision).
   - Loops while `rooms.delivery.record` returns a `nextDeliveryPlan` until the
     turn budget is spent (`halted`), Stop is clicked, or all addressed seats
     answer — zero automatic reply loops.
3. **Strict WebView vs. Native AppKit Authority Boundary (D3) & Real-App Gating:**
   - `DeskHostWebKit` advertises and admits **only** these WebView room
     operations — and **only** when `EngineJoin` is active in True Convo Test
     (returning `unknown-operation` in the real app):
     - `rooms.list` (read), `rooms.get` (read)
     - `rooms.say` (owner message -> triggers `RoomTurnCoordinator`)
     - `rooms.stop` (native coordinator control terminating the active worker
       process group and recording `"unknown"` via `rooms.delivery.record`)
     - `rooms.delivery.retry` (explicit owner Retry on an `"unknown"` delivery
       -> triggers `RoomTurnCoordinator`)
     - `rooms.manageOpen` (zero-arg signal telling native AppKit to focus
       `DeskRoomManageWindowController` for the selected room)
   - `rooms.delivery.record` and `rooms.resume` are **native
     `RoomTurnCoordinator`-only** (never callable from WebView JavaScript).
   - All authority mutations (`rooms.create`, `rooms.member.add`,
     `rooms.member.remove`, `rooms.attach`, `rooms.readFirst.set`,
     `rooms.label.set`, `rooms.nest.set`, `rooms.lead.set`,
     `rooms.subthread.decide`, `rooms.importLegacy`) are wired **exclusively**
     to native AppKit controls (`DeskRoomManageWindowController` /
     `DeskWindowController`), never reachable from any WebKit handler or agent
     MCP tool.
4. **Cumulative v4 Startup Rule (`EngineHelperConnection.startInOrder`):**
   - If `--rooms-dir` is unset (`.notSet`), `EngineHelperConnection.startInOrder`
     **preserves the exact existing v1 / v2 / v3 version selection** (Contract
     v1 for logbook only, Contract v2 when memory is configured, Contract v3
     when both memory and fence settings are configured) and Rooms UI shows
     *"Rooms are not set up yet"*.
   - If `--rooms-dir` **is** explicitly configured while required v4
     prerequisites (`--vault`, `--memory-db`, `--decisions-dir`,
     `--decisions-store`, `--snapshots-dir`) are missing or invalid, startup
     **refuses half-configured v4** cleanly instead of silently downgrading.

## Where This Sits

- [PLAN.md](../../PLAN.md) stays the authority on build order. This advances the
  engine join started in [engine-join-runs.md](engine-join-runs.md),
  [engine-join-memory.md](engine-join-memory.md), and
  [engine-join-fence.md](engine-join-fence.md).
- Pull request 1 (this plan,
  [engine-helper-contract-v4.md](../engine-helper-contract-v4.md),
  [engine-helper-v4.json](../engine-helper-v4.json), and `STATUS.md`) is
  docs-only and touches no code or `CODEOWNERS` paths.
- Pull request 2a (`EngineHelperClient` Contract v4 Swift client and settings
  guards) and Pull request 3 (`DeskWindowKit` native AppKit Room Manager + Desk
  multi-seat room UI) touch zero `CODEOWNERS` paths.
- Pull request 2b consolidates all `CODEOWNERS`-protected supervisor launch
  rules, `EngineJoin` v4 startup wiring, `RoomTurnCoordinator`, gated
  `DeskHostWebKit` hooks, and minimal `DeskSession.swift` /
  `VoiceCursorMac/main.swift` hook into a single minimal pull request that
  merges only with the owner's GitHub approval.
- No new outside hosts or third-party dependencies are added in PR 1.

## Finish Line

In **True Convo Test** only (isolated invented `--rooms-dir`, three invented
project folders simulating three separate repositories, `--keys test-keychain`
allowing only `*.test` Keychain service names, zero writes to real `~/.tca/*`,
real `~/.dpi/*`, or the real True Convo app):

1. **Three-project room creation (Native AppKit authority):** Open the native
   Rooms manager in True Convo Test, create a room (*"Three-Project Trial
   Room"*), add 3 read-only seats each pointing at its own invented project
   folder with distinct `speaksFor` labels (`oc`, `tc`, `cc`), and attach an
   invented `read-first` brief (contained outside private seat folders). Verify
   Desk WebView shows the room and roster pills, confirm WebView JavaScript has
   no authority bridge to mutate seats or folders, and confirm the real app
   returns `unknown-operation` for all `rooms.*` calls.
2. **Encrypted at rest (`TCROOM1\n`), no plaintext CLI transcripts, &
   Seatbelt-protected:** Inspect the isolated `--rooms-dir` on disk and confirm
   room files start with `TCROOM1\n` (zero plaintext message bodies or folder
   contents on disk), directory mode is `0700`, Spotlight and Time Machine
   exclusions are applied, a fenced worker attempting to read `--rooms-dir` is
   denied by Seatbelt `protectedDirs`, every supported CLI launches in a
   verified no-history mode, and searching the worker's writable scratch and
   isolated `toolHome` directories for an invented canary message after both a
   normal turn and a `SIGKILL` force-quit finds zero plaintext transcripts.
3. **Multi-seat `@name` routing, folderless room & fenced read-only isolation:**
   Send a message addressing `@oc` and `@tc` from the Desk room view. Both seats
   run through Slice 4's `ParticipantSupervisor` OS Seatbelt fence, read their
   own invented project folder (verified via invented canary tokens unique to
   each folder), fail closed if prompted to read each other's folder or
   `~/.ssh`, `.env`, or `--rooms-dir`, and return labeled replies under their
   own names. Also verify a folderless room runs cleanly with an isolated empty
   read-only directory.
4. **3-turn budget halt & unknown `@name` refusal:** Trigger a room exchange
   that hits the 3-turn budget and verify the room halts cleanly with a
   plain-English notice until the owner speaks again; send `@nobody` and verify
   it reports `unavailable` without guessing or creating a seat.
5. **Lead-opened subthread + owner `confirm`/`correct`:** Have the lead seat
   emit a `subthread` proposal; verify it pauses as pending (never
   auto-starting), inherits only the opener's `folder` and `speaksFor`, starts
   its first turn immediately upon native AppKit `confirm` or `correct`, and
   feeds the owner's lesson into the lead's next brief.
6. **`"build this"` refusal (Slice 5 boundary):** Send `"build this"` in the
   room and verify a clean plain-English refusal (`build-deferred-slice-6`, zero
   log mutation, zero recipe or writable worker spawned).
7. **Crash / Stop / Force-Quit recovery (`unknown` safety & explicit Retry):**
   Click **Stop** mid-turn and force-quit (`SIGKILL`) mid-turn in a separate
   check; verify worker process groups die cleanly (`pgrep` clean), relaunch
   reconciles any dangling `"sent"` delivery to `"unknown"` via `rooms.resume`
   (never auto-resending or double-billing), and clicking **Retry**
   (`rooms.delivery.retry`) resumes cleanly with the same `deliveryRequestId`
   without double-counting the 3-turn budget.
8. **Failure & isolation checks:** Unset `--rooms-dir` shows *"Rooms are not set
   up yet"* while existing Runs, Memory, and Decisions setups keep working on
   Contract v1, v2, or v3;
   half-configured v4 fails closed cleanly; pointing `--rooms-dir` or any
   seat/room folder at real `~/.tca/*`, `~/.dpi/*`, broad roots, symlinks,
   cloud-synced folders, or overlapping stores is refused before helper launch;
   corrupting a room file fails closed with *"Room store is unreadable"* without
   overwriting or resetting it; `rooms.importLegacy` is hard-refused in Test
   mode; `Command-Q` exits with zero leftover processes.

## In And Out

**In:**

- Cumulative Contract v4
  ([engine-helper-contract-v4.md](../engine-helper-contract-v4.md)) and 50
  pinned shared Contract v4 vectors
  ([engine-helper-v4.json](../engine-helper-v4.json), SHA-256
  `efe41088add33b0e8a15b6adb3afcc34cead1aec81be1a1cb8a04e72f50aae7a`), leaving
  Contract v1 (20 vectors), Contract v2 (48 vectors), and Contract v3 (64
  vectors + 4 SBPL parity vectors) unchanged.
- `EngineHelperClient` Contract v4 cumulative Swift client and
  `EngineHelperRoomsSettings` path/overlap/Test-mode guards.
- `RoomTurnCoordinator`, `--contract 4 --rooms-dir` launch rule, cumulative v4
  startup/fallback rule, and gated `DeskHostWebKit` room operations (True Convo
  Test only; `unknown-operation` in the real app).
- Native AppKit `DeskRoomManageWindowController` (all authority mutations) and
  Desk WebView multi-seat room UI (read, say, stop, retry, open native manager).
- Automated unit tests across Swift and Desk plus the 8-check owner trial in
  True Convo Test.

**Out (deferred or unchanged):**

- `"build this"` recipe execution and writable room workers (Join Slice 6).
- Turning Rooms on in the real shipping True Convo app (waits until after the
  owner trial passes).
- Profile hierarchy (`--contract 5`, `profiles.*`).
- Automatic legacy migration on startup (`rooms.importLegacy` is opt-in,
  native-only, and hard-refused in True Convo Test).
- Changing existing single-seat Ollama or Claude Code conversations in Desk.

## When It Goes Wrong

Required plain-English behaviors across all five failure modes (every one
covered by automated fake-helper tests in PR 3 and checked in the owner trial):

1. **No connection / engine disconnected or not set up:**
   - **Unset `--rooms-dir`:** Rooms UI shows *"Rooms are not set up yet"* with a
     Retry button while existing Runs, Memory, and Decisions setups continue
     working normally on Contract v1, v2, or v3.
   - **Half-configured v4 (`--rooms-dir` set while v3 paths are missing or
     invalid):** Fails closed with a plain-English setup error naming what is
     missing instead of silently downgrading.
   - **Missing helper / engine disconnected / stuck (>5s) / version mismatch:**
     Shows *"Engine is not connected"* or *"Engine stopped"* (with expected
     contract version `4` on mismatch) and one manual Retry button; never
     launches an unfenced or unrecorded seat; the window stays closable.
2. **Interrupted mid-action (Stop, window close, macOS sleep, crash, or
   force-quit):**
   - `RoomTurnCoordinator` terminates the active seat worker process group
     immediately and records `"unknown"` via `rooms.delivery.record`.
   - After an app crash or force-quit, relaunch calls `rooms.resume`, which
     reconciles every dangling `"sent"` delivery to `"unknown"` (`error:
     "interrupted-before-completion"`).
   - Rooms UI shows *"Reply was interrupted — unsure if it finished"* with an
     explicit owner **Retry** button (`rooms.delivery.retry`). The app **never**
     auto-resends an interrupted turn on relaunch, and retrying reuses the exact
     same `deliveryRequestId` without double-counting the turn budget.
   - If a seat reply exceeds `MAX_BODY` (20,000 characters), the worker is torn
     down and `"unknown"` is recorded with `error: "reply-too-long"` instead of
     silently truncating the reply.
3. **Empty / first run:**
   - When `--rooms-dir` does not exist yet, `hello` reports `rooms: "missing"`,
     `rooms.list` returns `rooms: []`, and `rooms.resume` returns
     `reconciled: []` — all with `createIfMissing: false` (zero files or
     Keychain items created). Rooms UI shows *"No meeting rooms yet"* with a
     button to open native Room Manager and create the first room.
   - When a room has no seats or no messages yet, Desk shows a plain empty state
     and never guesses a recipient; addressing an unknown `@name` reports it as
     `unavailable` without creating a seat.
4. **Denied, locked, busy, or refused:**
   - **Locked room safe (`rooms-locked`):** Shows *"Your room safe is locked"*
     (missing key) without wiping, recreating, or resetting any store files.
   - **Damaged or symlinked room store (`rooms-unreadable`):** Shows *"Room
     store is unreadable"* without overwriting or resetting existing files,
     disables room writes, offers one manual Retry button, and stays closable.
   - **Busy room store (`rooms-busy`):** Shows *"Room store is busy in another
     window"* with one manual Retry button; leaves files untouched.
   - **Denied provider host approval or metered spend confirmation:** Pauses the
     seat cleanly with a plain-English link to approve the host or confirm
     metered usage in native AppKit; already-delivered replies from other seats
     stay intact.
   - **Stale revision (`revision-conflict`):** Refreshes room state and asks the
     owner to review before re-sending, never silently clobbering changes from
     another window.
   - **`"build this"` in Slice 5 (`build-deferred-slice-6`):** Shows a
     plain-English notice that room-triggered builds arrive in Join Slice 6 and
     leaves the encrypted room log unchanged.
   - **Real-path / Test-mode / legacy-import refusal (`rule-refused`):**
     Refuses `~/.tca/*`, `~/.dpi/*`, broad roots, symlinks, cloud-synced
     folders, overlapping stores, and `rooms.importLegacy` in True Convo Test
     with a clear reason and zero file writes.
5. **Error message wording:**
   - Every failure notice uses plain English naming what happened and what the
     owner can do next — never raw Seatbelt SBPL dumps, Node stack traces,
     Keychain output, raw file descriptors, or secret values.

## Requirements For Code Pull Requests

1. **Cumulative Contract v4 parity (PR 2a):** Swift `EngineHelperClient` must
   replay all 50 cases in [engine-helper-v4.json](../engine-helper-v4.json)
   byte-for-byte while keeping all 20 v1, 48 v2, and 64 v3 cases passing
   unchanged.
2. **Symmetric path & overlap guards (PR 2a):** `EngineHelperRoomsSettings`
   must include `--rooms-dir` in `requiredProtectedStorePaths` and
   `otherProtectedStorePaths`, enforce bidirectional APFS case-insensitive NFC
   overlap checks across all store paths (and pairwise disjointness between
   seat folders and room folders), refuse broad roots, leaf symlinks,
   cloud-synced folders, and real `~/.tca/*` / `~/.dpi/*` in True Convo Test,
   allow only `*.test` Keychain services in Test mode, and use zero `*Keychain*`
   or provider-named filenames outside `CODEOWNERS` PR 2b.
3. **Zero WebView authority surface (PR 2b / PR 3):** Automated Swift tests
   must prove `DeskHostProtocol` / `DeskHostWebKit` admits **only**
   `rooms.list`, `rooms.get`, `rooms.say`, `rooms.stop`,
   `rooms.delivery.retry`, and `rooms.manageOpen` when `EngineJoin` is active,
   returns `unknown-operation` for all `rooms.*` operations in the real app, and
   exposes **none** of `rooms.delivery.record`, `rooms.resume`, `rooms.create`,
   `rooms.member.*`, `rooms.attach`, `rooms.readFirst.set`, `rooms.label.set`,
   `rooms.nest.set`, `rooms.lead.set`, `rooms.subthread.decide`, or
   `rooms.importLegacy` to WebView JavaScript.
4. **Strict read-only fenced seat execution, atomic stored-revision &
   cross-process interrupt/removal, single-winner `recorded: true` +
   `planRevision` claim, Stop during retry approval, per-job Test mock proxy,
   no-history CLI mode, Retry through real launcher, & local Ollama test
   (PR 2b):**
   `RoomTurnCoordinator` must serialize turns per room, submit interrupting
   `rooms.say` and `rooms.member.remove` against the stored room revision
   **before** stopping an active worker (tested across both two windows and
   two separate processes so stale sends/removals leave the active turn running
   untouched, cross-process sends/removals refuse with `rooms-busy`, and
   current same-process commands atomically close the superseded delivery and
   stop the local worker only on `outcome: "ok"`), support `rooms.stop` during
   both active runs (`sent -> unknown`) and pre-dispatch retry approval
   (`retry-pending -> unknown`, invalidating any late approval), pass
   `planRevision: plan.roomRevision` on `rooms.delivery.record(status: "sent")`
   and dispatch a CLI or Ollama request **only when `recorded === true`**
   (tested with two coordinators racing for the same plan and with a folder
   detached between planning and `"sent"`), provision an isolated empty
   read-only directory when `fencePlan.needsIsolatedReadOnlyDir == true`,
   enforce a verified no-history launch mode on every supported CLI lane
   (refusing lanes without one and wiping scratch/ephemeral `toolHome` on
   teardown, with self-contained stateless prompts carrying the active task and
   confirmed/corrected brief), wire Slice 4's per-job loopback proxy sidecar
   targeting strictly the local mock server (`strictAllowedTargets`) plus
   native Decision Inbox host/spend/upload approvals for Test cloud seats,
   route `transport: "local-ollama"` through OPEN-CONVO's toolless
   `OllamaClient` (`127.0.0.1:11434`, tested with an actual local HTTP request
   against a fake local Ollama server), pass `--rooms-dir` into
   `requiredProtectedStorePaths` for Swift SBPL compilation, exercise
   `rooms.delivery.retry` through the real `FencedAgentLauncher` proving the
   fresh per-attempt `jobId` succeeds after an interrupted attempt, tear down
   workers on Stop / window close / `NSWorkspace.willSleepNotification` / app
   quit / reply exceeding `MAX_BODY` (20,000 chars), run `rooms.resume` on
   startup without auto-resending (respecting `activeDeliveries` for both
   `sent` and `retry-pending` owned by another live process), and enforce
   Slice 4's D5 provider host approval and in-memory
   `MeteredRouteSpendConfirmation`.
5. **Preserve v1 / v2 / v3 startup & half-configured v4 refusal (PR 2b):** Unit
   tests must verify that when `--rooms-dir` is `.notSet`,
   `EngineHelperConnection.startInOrder` preserves all three existing modes
   (v1 logbook-only, v2 logbook+memory, v3 logbook+memory+fence), while setting
   `--rooms-dir` with missing or invalid v4 prerequisites refuses startup
   cleanly instead of silently downgrading.
6. **Code-PR hardening requirements carried into PR 2a / PR 2b & engine follow-up
   (must be satisfied and unit-tested before PR 2b merges):**
   - **No production Keychain in Test mode:** Reject `TCA_TEST_MODE=1` combined
     with `--keys keychain` with exit code `2` before opening any Keychain
     provider (enforced in CONVO-CORE `helper/main.ts` and tested without
     accessing Keychain).
   - **Verified local-only Ollama model & reserved output budget:** On every
     `transport: "local-ollama"` dispatch and retry, verify via `OllamaCatalog`
     and `OllamaClient.bind` that the selected model is genuinely local (not
     cloud-backed or silently changed — refusing to send any prompt if
     cloud-backed or changed) and enforce a per-transport prompt budget inside
     `LocalChatCore`'s 262,144-byte combined input+output limit that reserves
     output space while retaining the addressed message (tested with a long
     room history and a cloud-backed/changed model refusal).
   - **Helper-restart vs. app-crash ownership & attempt-bound terminal
     reports:** Track the active native coordinator/worker lifecycle separately
     from `engine-helper`'s PID so an engine-helper timeout/restart never makes
     a still-running supervised CLI or native Ollama turn retryable until the
     worker is confirmed stopped (tested separately from full app crash); bind
     terminal `delivered`/`unknown` reports to the active `attempt` / `jobId`
     under `rooms.lock` so a delayed result from attempt 1 can never finish or
     cancel attempt 2; and keep room-event and ownership commits recoverable
     together (testing a simulated failure on the second write so a failed
     removal never leaves the seat gone while its worker keeps running).
   - **Durable multi-seat Stop across relaunch:** Record Stop durably on the
     owner turn so stopping seat 1 of a two-seat message pauses the entire
     owner turn without spending seat 2's turn and stays stopped after
     reopening the app (tested in PR 2b and verified in Owner Trial Check 7).

## Pull Requests, In Order

1. **PR 1 — Plan, Contract v4, and pinned shared vectors (this pull request,
   zero `CODEOWNERS`):** Adds `docs/plans/engine-join-rooms.md`,
   `docs/engine-helper-contract-v4.md`, `docs/engine-helper-v4.json` (50 cases,
   SHA-256 `efe41088add33b0e8a15b6adb3afcc34cead1aec81be1a1cb8a04e72f50aae7a`),
   and updates `STATUS.md`. Merges on the owner's quoted yes.
2. **PR 2a — Contract v4 Swift client & rooms settings guards (zero
   `CODEOWNERS`):** Extends `EngineHelperClient` with cumulative Contract v4
   types (all 53 operations), passes all 50 shared v4 vectors (keeping all v1,
   v2, and v3 vectors passing unchanged), and adds `EngineHelperRoomsSettings`
   (bidirectional APFS NFC overlap, broad-root, leaf-symlink, cloud-sync,
   `~/.tca/*` and `~/.dpi/*` refusal, and `requiredProtectedStorePaths`
   inclusion).
3. **PR 2b — Single consolidated `CODEOWNERS`-protected supervisor & wiring
   PR:** Adds `--contract 4 --rooms-dir` launch rule in
   `ParticipantSupervisor/Core/LaunchRules.swift`, cumulative v4 startup and
   half-configured refusal rule in `EngineHelperConnection.startInOrder`,
   `RoomTurnCoordinator` (per-room turn serializer, folderless empty read-only
   directory provisioning, Slice 4 `FencedAgentProcessLaunch` + D5 provider and
   metered-spend gates, pre-spawn `"sent"`, Stop/sleep/quit teardown,
   `rooms.resume` reconciliation), gated `DeskHostWebKit` room handlers
   (`unknown-operation` in the real app) with automated authority-boundary
   tests, and the minimal `DeskSession.swift` / `VoiceCursorMac/main.swift` hook
   to open `DeskRoomManageWindowController` (True Convo Test only). Leaves
   v1–v3, existing single-seat Claude/Ollama rules, and the real app unchanged.
   Merges only with the owner's approval on GitHub.
4. **PR 3 — Native AppKit Room Manager + Desk Multi-Seat Room UI (zero
   `CODEOWNERS`):**
   - Native AppKit `DeskRoomManageWindowController` in `DeskWindowKit` (create
     room, add/remove seats, attach per-seat/room folders via `NSOpenPanel`,
     `read-first`, domains/nesting/lead, subthread `confirm`/`correct` —
     reusing the unified clickable card and keyboard triage pattern from Slice 4
     PR 3) with fake-helper unit tests covering every "When It Goes Wrong"
     state.
   - Desk WebView multi-seat room UI in `apps/desk` (room tree, seat roster
     pills, multi-author message stream, `@name` autocomplete, 3-turn budget
     badge, Stop button, *"Retry interrupted reply"* prompt, and *"Manage
     room…"* button calling `rooms.manageOpen`) with unit tests.
5. **PR 4 — Switch on in True Convo Test & owner trial:** Switches on Rooms in
   True Convo Test only (real app untouched), runs the 8-check Three-Project
   Room Owner Trial below, records results in
   `docs/plans/engine-join-rooms-owner-trial.md`, and updates `STATUS.md`.

## Proofs

- CONVO-CORE unit and contract-vector proofs for Phases A1–A3
  (`test:slice5-a1`: 10 encrypted-store unit tests + 30 existing room tests;
  `test:slice5-a2`: 10 headless planner tests + 10 encrypted-store tests + 30
  existing room tests; `test:slice5-a3`: 6 live/unit Contract v4 helper tests +
  50 pinned v4 shared vectors; full `test:helper` confirming v1 20, v2 48, v3
  64, SBPL 4, and v4 50 all pass together), independently verified (`PASS`,
  CONVO-CORE `main` `0341fa3`).
- All 20 Contract v1 vectors, 48 Contract v2 vectors, 64 Contract v3 vectors,
  and 4 Seatbelt SBPL parity vectors unchanged and passing, plus all 50 Contract
  v4 vectors (`engine-helper-v4.json`) passing identically in Node (CONVO-CORE)
  and Swift (OPEN-CONVO).
- Automated Swift authority-boundary tests proving WebView JS has zero access to
  room mutations, `rooms.delivery.record`, or `rooms.resume`, and that the real
  app returns `unknown-operation` for all `rooms.*` calls.
- Automated Swift tests covering nested-folder disjointness refusal,
  `planRevision` refusal after folder detach, two-coordinator `recorded: true`
  single-winner race, two-window stale-revision `rooms.say` leaving an active
  worker running, Retry through the real `FencedAgentLauncher` with fresh
  per-attempt `jobId`, no-history CLI launch flags, per-job Test mock proxy
  routing, local Ollama HTTP dispatch against a fake `127.0.0.1` Ollama server,
  and v1/v2/v3 startup preservation when `--rooms-dir` is unset.
- Native AppKit `DeskRoomManageWindowController` and Desk WebView unit tests
  covering every failure state in "When It Goes Wrong".
- The owner trial below.

## Owner Trial Outline

In **True Convo Test** only, pointing at an isolated invented `--rooms-dir`,
three invented project folders, Slice 4's local simulated/mock provider server
(zero external internet calls), and `--keys test-keychain` (`*.test` Keychain
services only):

1. **Empty first-run screen, three-project room setup, & nested-folder
   isolation (Native AppKit authority):** Start True Convo Test with a fresh,
   missing invented `--rooms-dir`; verify Desk shows the empty *"No meeting
   rooms yet"* screen (with zero files created on disk) and clicking its button
   opens native `DeskRoomManageWindowController`. Create *"Three-Project Trial
   Room"*, add seats `@oc`, `@tc`, and `@cc` pointing at three separate
   invented project folders with distinct `speaksFor` labels, set `@oc` as
   lead, and attach an invented `read-first` brief outside private seat
   folders. Verify attempting to attach a nested private seat folder inside a
   room folder (or overlapping another seat's folder) is refused. Verify Desk
   renders the room and roster pills, WebView JS cannot mutate seats/folders,
   addressing `@tc` in chat does not replace `@oc` as lead, and the real app
   returns `unknown-operation` for `rooms.*`.
2. **Encrypted at rest (`TCROOM1\n`), zero plaintext CLI transcripts, &
   Seatbelt-protected:** Confirm room files on disk start with `TCROOM1\n` (no
   plaintext bodies), directory mode is `0700`, Spotlight/Time Machine
   exclusions exist, a fenced worker attempting to read `--rooms-dir` is denied
   by Seatbelt `protectedDirs`, and scanning the worker's writable scratch and
   isolated `toolHome` directories for an invented canary message after both a
   normal turn and a `SIGKILL` force-quit finds zero plaintext transcripts.
3. **Multi-seat `@name` routing (via local mock proxy), folderless room, local
   Ollama seat, & read-only isolation:** Address `@oc` and `@tc` from Desk
   (approving host / spend / single-use upload in native Decision Inbox against
   the local mock server, with zero public internet calls); verify each reads
   only its own folder's canary, fails closed on the other seat's folder,
   `~/.ssh`, `.env`, and `--rooms-dir`, and returns labeled replies. Also
   verify a folderless room runs cleanly with an isolated empty read-only
   directory, and an Ollama room seat answers over local `127.0.0.1:11434`
   without internet access or cloud host prompts.
4. **3-turn budget halt & unknown `@name`:** Hit the 3-turn budget and confirm a
   clean halt until the owner speaks again; send `@nobody` and confirm
   `unavailable` without guessing or creating a seat.
5. **Lead-opened subthread + unconfirmed refusal + owner `confirm`/`correct`:**
   Have the lead propose a subthread; confirm it stays pending, refuses
   `rooms.say` (`rule-refused`, zero log mutation) before native confirmation,
   inherits only the opener's `folder`/`speaksFor`, dispatches its first turn
   immediately upon native AppKit `confirm`/`correct`, and passes the owner's
   lesson into the lead's next brief.
6. **`"build this"` refusal & validate-before-stop:** Send `"build this"` both
   while idle and while another seat turn is in progress; verify
   `build-deferred-slice-6`, plain-English notice, zero log mutation, zero
   writable worker launched, and that the active turn is NOT interrupted by a
   refused `"build this"` message.
7. **Stop (during dispatch, during retry approval, AND across relaunch in a
   two-seat room) / Force-Quit / Helper-Restart recovery, explicit Retry, &
   oversized reply:** Test clicking **Stop** mid-turn on seat 1 of a two-seat
   message and reopening the app (confirming seat 2 stays paused and does not
   auto-start on relaunch), clicking **Stop** while a retry is waiting on
   approval (`retry-pending -> unknown`, confirming Retry works again and any
   late approval is ignored), force-killing (`SIGKILL`) the app mid-turn,
   restarting only `engine-helper` while a supervised seat is active
   (confirming it is not offered for duplicate Retry while still running), and
   a seat returning a reply exceeding 20,000 characters (`reply-too-long`);
   confirm worker process groups exit cleanly, relaunch reconciles dangling
   `"sent"` -> `"unknown"` via `rooms.resume` without auto-resending (and
   leaves any delivery owned by another live process untouched), oversized
   replies record `"unknown"` without truncating, and clicking **Retry**
   re-dispatches cleanly through `FencedAgentLauncher` with the same
   `deliveryRequestId` (no double-counted turn budget) and a fresh per-attempt
   `jobId`.
8. **Failure, consent, conflict, & isolation checks (covering every "When It
   Goes Wrong" outcome):**
   - **Unset `--rooms-dir`, half-configured v4, stuck helper, & version
     mismatch:** Verify unset `--rooms-dir` shows *"Rooms are not set up yet"*
     while v1/v2/v3 setups continue working unchanged; verify half-configured
     v4 refuses cleanly with a plain-English setup error; hang a configured
     helper (`--test-stop-answering`, >5s timeout) and test a contract version
     mismatch (`expected 4`), verifying *"Engine stopped"* / version-mismatch
     notice, manual Retry recovery, and that the disconnected Rooms window
     stays closable without launching any seat.
   - **Denied provider approval / metered spend:** Deny a seat's cloud host
     approval or metered-spend prompt; verify the seat pauses cleanly with a
     plain-English link to approve in native AppKit while earlier replies stay
     intact.
   - **Stale revision (`revision-conflict`) on send & seat removal:** Trigger a
     stale `expectedRevision` on BOTH `rooms.say` and `rooms.member.remove`
     while a turn is active (two windows); verify `revision-conflict` refreshes
     state cleanly without clobbering or stopping the active turn.
   - **Locked (`rooms-locked`), busy (`rooms-busy`), & unreadable
     (`rooms-unreadable`) stores:** Remove/swap the test Keychain key ->
     *"Your room safe is locked"* (and `rooms.create` refuses without writing a
     mixed-key file); hold `rooms.lock` -> *"Room store is busy in another
     window"* with Retry; corrupt a `.sealed` file -> *"Room store is
     unreadable"* without overwriting or resetting it.
   - **Path guards, legacy import, & clean exit:** Real `~/.tca/*`, `~/.dpi/*`,
     broad roots, symlinks, cloud-synced folders, and overlapping stores are
     refused; `rooms.importLegacy` is hard-refused in Test mode; `Command-Q`
     leaves zero stray processes.

— Antigravity, CONVO-CORE project, thread "261209 SLICE 5"
