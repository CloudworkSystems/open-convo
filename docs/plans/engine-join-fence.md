# Engine Join, Slice 4: One Front Door (Fenced Agents & Unified Decision Inbox)

Status: Built (Dec 9, 2026): approved by the owner ("1: yes. 2: start. 3: yes" in Antigravity thread "Multi-harness orchestration & Join Slice 4", Dec 7–8, 2026; PR #364 CODEOWNERS approved on GitHub, Dec 9, 2026). All code PRs (#361, #362, #363, #364, #365) are merged to `main` (`9b2a8b3`), and the owner's trial passed all 10 checks in True Convo Test on December 9, 2026 ([results](engine-join-fence-owner-trial.md)).

Builder: an Antigravity building session from the owner's CONVO-CORE project
(`cloudwork-agents[bot]` through `packages/push-gate`), starting code pull
requests only after this plan merges on the owner's quoted yes (and coordinating
the single `CODEOWNERS`-protected wiring pull request with any active `apps/mac`
claims). Reviewers: Codex on every pull request, plus an independent review
(GrokBot using a non-Gemini model, or a fresh Claude review standing in after
60 minutes), as [AGENTS.md](../../AGENTS.md) "Independent reviews" sets out.
Finish line: under "Finish Line" below.

Written December 7, 2026, after Join Slice 3 (one shared memory) merged and
passed all 11 owner trial checks (PRs #353, #354, #355, #358, #359, #360;
[results](engine-join-memory-owner-trial.md)). All five engine-side phases
(A1 through A5: strict default-deny Seatbelt read allowlist + Keychain Mach and
local Unix-socket denials, 30-day crash-safe APFS Undo with `conflictStateHash`
review binding, active-job Undo refusal, cloud-sync/Time Machine destination
verification, damaged-manifest fail-closed checks, and exclusive writable-folder
isolation, cumulative `engine-helper` Contract v3 with 58 pinned v3 vectors and
4 pinned SBPL parity vectors, Stage 4B loopback Key Broker + Test-confined
single-use Internet Gatekeeper + proxy-locked Codex, approval-ledger overlap
guards, read-only `extra-folder` scope, and unambiguous full-path override
cards) are already built, verified with live macOS `sandbox-exec` proofs, and
ready in CONVO-CORE (`main`: A1–A6 engine implementation and pinned v3/SBPL
shared test vectors at `b566502`). This plan brings the app half
into OPEN-CONVO through the normal plan-before-code process.

## In Plain Words

Slices 1 through 3 built the **doorbell** (starting and stopping the engine
helper), the **window** (the read-only Runs window), and **one notebook** (one
shared encrypted memory safe).

Slice 4 builds **one front door** so every spawned AI CLI worker (Claude,
Codex, Gemini, Grok, and Muse) comes in past the same operating-system safety
guard and asks for permission in one native **Decision Inbox** (existing local
Ollama chat in `LocalConversationLane` over `127.0.0.1:11434` stays unchanged
under its Step 3 contract, outside Slice 4's spawned-worker fence scope):

- Today, OPEN-CONVO's Mac app (`ParticipantSupervisor`) can only launch one
  pinned Claude CLI (no tools, empty `0700` folder) or the network-blocked
  `engine-helper`, while multi-model engine jobs and approval cards live outside
  the Mac app.
- With Slice 4 finished in **True Convo Test** (on an isolated invented
  workspace, isolated provider `toolHome` settings folder, isolated approval
  ledger, isolated snapshots folder, local simulated vendor server, and `*.test`
  Keychain allowlist — never touching the real True Convo app or real
  `~/.tca/*` files):
  1. **Every AI worker runs inside the OS fence by default** — locked to its
     project folder, blind to `/Users/Shared`, other user folders, `.env`/keys,
     Keychain, and real provider config folders (`~/.claude`, `~/.codex`,
     `~/.gemini`), with 30-day crash-safe APFS Undo snapshots created before
     any writable launch.
  2. **Every safety permission ask goes to one native AppKit Decision Inbox**
     (extra folder access, internet uploads/installs, first-use Keychain key
     broker access, single-job unfenced override, and delegation escalations) —
     never hidden inside WebView JavaScript.
  3. **Every cloud worker runs through the enforcing loopback proxy**
     (`network: "proxy"` pinned strictly to per-job loopback ports) with
     explicit per-provider one-time host approvals (persisted) and per-launch
     in-memory paid-key confirmations (never persisted across relaunches), with
     zero silent spending.

## Settled Design Decisions

These five architecture choices govern the engine and Mac app implementation:

1. **D1 — Proxy-enforced delivery with two-layer Codex lock:**
   - Because the Stage 4B loopback Key Broker and HTTP/CONNECT Internet
     Gatekeeper are already built and live-verified in CONVO-CORE, **every
     cloud-capable worker launched by True Convo Test in Slice 4 runs strictly
     under `network: "proxy"`** (pinned per-job loopback ports + XPC Mach
     denials) — True Convo Test never enables unfiltered `network: "on"` for
     cloud workers. Offline-only tools run with `network: "none"`.
   - **Read-only locked Codex mode** uses two-layer enforcement: (1) OS
     Seatbelt resolves the real native `codex` executable outside the fence,
     mounts the project folder `read_only` with an isolated scratch `work_dir`
     and isolated `toolHome`, pins `network: "proxy"` (or `"none"`), and denies
     subprocess execution (`(deny process-exec)` allowing only the pinned native
     binary, verified live on macOS); (2) CLI flags disable shell/tool
     execution (`--disable shell_tool --disable unified_exec --disable
     code_mode_host --disable browser_use --disable computer_use --disable apps
     --disable plugins --ignore-rules -s read-only`).
   - **Proxy-locked writable Codex mode** lifts `(deny process-exec)` **only**
     when `network === "proxy"` with valid pinned `proxyPorts` and
     `denySubprocessExec !== true`, so any Codex shell command can reach only
     its job's pinned loopback gatekeeper/broker ports.
2. **D2 — Sequential cumulative `engine-helper` contracts:** Contract v3
   (`--contract 3`) is strictly cumulative over Contract v2 (`runs.*` +
   `memory.*` + `decisions.*` + `fence.*`), so `EngineJoin`'s single helper
   process serves everything cleanly while keeping Contract v1 (20 vectors) and
   Contract v2 (48 vectors) byte-identical.
3. **D3 — Reverse-proxy base URLs + Test-confined, single-use HTTP/CONNECT
   gatekeeper:** The Key Broker and Internet Gatekeeper use per-job local
   loopback reverse-proxy base URLs (`http://127.0.0.1:<port>/svc/<service>`,
   where the broker terminates HTTP locally, inspects method/headers/body,
   injects the Keychain secret outside the fence, and sends HTTPS upstream)
   plus an HTTP/CONNECT gatekeeper — zero macOS MITM CA certificate setup
   required.
   - **Strict Test-mode confinement:** In True Convo Test (`testMode: true`),
     the gatekeeper enforces `strictAllowedTargets` (the configured local mock
     server `host:port` list ONLY) and rejects every other destination —
     including public websites and unlisted loopback ports — with `403
     test_target_not_allowed` **before** DNS lookup or forwarding.
   - **Single-use upload grants and no opaque tunnels on upload-gated
     destinations:** Because an opaque HTTPS `CONNECT` tunnel hides request
     methods and bodies once opened (allowing multiple uploads over one reused
     connection), **the gatekeeper refuses opaque `CONNECT` tunnels to any
     destination requiring per-upload approval and forces traffic onto the
     inspected broker or HTTP proxy route**. Host read approval
     (`approvedHosts`) unlocks inspected reads only; every upload
     (`POST`/`PUT`/`PATCH`/`DELETE`) requires a **single-use** grant consumed
     on one matching request (`method`, `host`, `port`, `path`) backed by a
     single-use `decisions.claim` so a second upload pauses again for a new
     Decision Card.
4. **D4 — Native AppKit trust wall:** All safety-fence, credential,
   host-approval, undo, and permission decisions stay strictly in native AppKit
   (`DeskWindowKit/DeskDecisionInboxWindowController`), matching Slice 3's
   native Memory trust wall. WebView `apps/desk` receives only read-only status
   badges and an entry button; inline WebView decision cards stay strictly for
   non-security choices.
5. **D5 — Generalized provider host & separate in-memory metered-spend consent:**
   Generalize `DeskHostApprovalControlling` / `HostApprovalDeskControls`
   (`DeskHostApprovalControls.swift`, *"Approve Anthropic once"*) into
   per-provider one-time host approvals (Anthropic, OpenAI, Google, xAI, Meta)
   saved in the protected store using generic protocol-driven Swift types. Keep
   Claude's existing `PaidUsageConfirmationOwner` strictly to its contract
   meaning (confirming that paid usage is **off** for a Claude subscription, per
   [desk-native-participant-contract.md](../desk-native-participant-contract.md)
   section 17), and gate metered/chargeable API-key routes (Gemini CLI,
   pay-as-you-go Muse) behind a **separate** per-provider in-memory
   `MeteredRouteSpendConfirmation` naming the specific provider and chargeable
   route — strictly **in-memory per launch only** (never persisted across app
   restarts, never satisfied by an active Claude `PaidUsageConfirmationOwner`,
   and revoked on lock/sleep/logout via `PaidUsageEndSignals`).

## Core macOS Process & Trust Boundaries

`engine-helper` runs inside `NetworkBlockRule` (`(deny network*)`), and macOS
`sandbox-exec` forbids nested sandboxes (one Seatbelt profile per process
tree). Therefore:

1. **`engine-helper` (Contract v3) stays strictly `(deny network*)`** and
   handles all local governance over private app stdio: Runs, Memory,
   `packages/approval-ledger` Decision Inbox (`decisions.inbox`, `history`,
   `status`, `ask`, `decide`, `claim`, `finish` with explicit non-overlapping
   `--decisions-dir <ledgerDir>` and `--decisions-store <storeFile>`), APFS
   Undo snapshots (`fence.snapshots.create`, `finish`, `list`, `inspect`,
   `undo`, `prune` under `--snapshots-dir <snapshotsDir>`), per-job key-name
   toggles (`fence.keys.list`, `toggle`), and structured fence profile
   parameters (`fence.profile.plan`).
2. **The Mac app (`ParticipantSupervisor` + `ParticipantProcessSpawner`)
   directly spawns each fenced AI worker** in its own process group:
   - **Exclusive writable-folder isolation, non-synced destination proof, &
     mandatory pre-launch snapshots:**
     Because an APFS snapshot covers the whole project folder, two concurrent
     writers in overlapping folders (same folder or parent/child) would mix
     their edits into one job's `postInventory`. Therefore, `engine-helper`
     enforces an exclusive lock (`workspace-busy`) preventing a second active
     job or concurrent Undo on any overlapping writable folder — parallel
     writers must use separate isolated workspaces or worktrees. Before copying
     any project data, `fence.snapshots.create` verifies that `--snapshots-dir`
     is not inside a cloud-synced folder (iCloud `Mobile Documents`,
     `CloudStorage`, `Dropbox`, `OneDrive`, `Google Drive`), fails closed on
     macOS if Time Machine backup exclusion cannot be applied, verifies no
     existing snapshot record is damaged (`snapshots-unreadable`), and refuses
     any `workDir` overlapping `--decisions-dir` or `--decisions-store` (so
     Undo can never roll back consumed approval records). Before spawning any
     writable worker, `ParticipantSupervisor` MUST call
     `fence.snapshots.create` and **refuse the launch if snapshot creation
     fails**.
   - **Normal completion, interrupted/killed exit, sleep teardown, & crash
     recovery:**
     - On a normal clean worker exit (exit status `0`, no signal or timeout),
       the supervisor calls `fence.snapshots.finish({ jobId, status:
       "completed" })` to record `postInventory`.
     - When a worker exits abnormally (killed by signal, non-zero exit, or
       timeout) OR when macOS puts the Mac to sleep
       (`NSWorkspace.willSleepNotification`), `ParticipantSupervisor`
       explicitly terminates the worker process group and loopback proxy
       sidecar and calls `fence.snapshots.finish({ jobId, status: "interrupted"
       })` — leaving `postInventory: null`, marking `status: "interrupted"`,
       releasing the active-writer lock, and keeping `jobInterrupted: true` on
       Undo.
     - `fence.snapshots.undo` **always refuses** a snapshot still marked
       `status: "active"` with `workspace-busy` so Undo can never run while the
       worker is still writing. After a real app crash, on restart
       `ParticipantSupervisor` verifies no worker PID for that job is still
       alive and recovers the dead job by calling `fence.snapshots.finish({
       jobId, status: "interrupted" })` — which lets the owner either keep the
       edits and start a new job OR run confirmed Undo.
   - **Protecting owner edits made while a job runs:** Because the exclusive
     lock covers other engine jobs and not the owner's own editor, writable
     jobs should run in an isolated job copy/worktree whenever the owner edits
     in parallel; for any in-place writable job, `DeskDecisionInboxWindowController`
     MUST call `fence.snapshots.inspect` first and present the exact
     `changesToRevert` file list (along with any post-job `conflicts` or
     interruption warning) bound to `expectedConflictStateHash` for explicit
     owner review before calling `fence.snapshots.undo`, so an edit saved while
     the worker ran can never be silently discarded.
   - **Automatic 30-day snapshot cleanup lifecycle:** True Convo Test calls
     `fence.snapshots.prune({ retentionDays: 30 })` automatically on app
     startup (once `hello` confirms `snapshots: "ready"`) and once every 24
     hours while open, removing expired completed snapshots while never pruning
     `active` snapshots or snapshots with `.undo-in-progress.json`.
   - **`ParticipantSupervisor` compiles and verifies the Seatbelt SBPL directly
     in Swift from the full structured `fence.profile.plan` wire reply** (which
     returns all canonical inputs: `home`, `workDir`, `readOnly`, `fenceCode`,
     `tool`, `toolHome`, `toolDirs`, `runtimeDirs`, `protectedNames`,
     `protectedDirs` including `--decisions-dir` and `--decisions-store`,
     `network`, `proxyPorts`, `denySubprocessExec`, and `allowedExecBinary`),
     independently validates every path and port in Swift, matches
     [seatbelt-sbpl-v3.json](../seatbelt-sbpl-v3.json) byte-for-byte, and
     **never** blindly executes an opaque `-p <sbpl>` string sent by Node.
   - **Default-deny read allowlist, Keychain, and local-socket isolation inside
     Seatbelt:** Seatbelt starts with strict global `(deny file-read-data)` —
     blocking **every** unlisted data path anywhere on disk (including
     `/Users/*`, `/Users/Shared`, `/opt/*`, `/usr/local/*`, `/Volumes/*`,
     `/private/tmp`, and `/private/var/folders`) — and allows reads ONLY for
     minimal macOS runtime roots (`SYSTEM_READ_ROOTS`), minimal traverse
     literals (`SYSTEM_TRAVERSE_LITERALS`), the job's `work_dir`, approved
     `read_only` folders, isolated `tool_dirs`, `fence_code`, `runtime_dirs`,
     and `.GlobalPreferences.plist`. Protected secret names, sensitive home
     folders, and the approval-ledger/store paths stay denied after all allow
     rules. Every worker profile unconditionally denies direct Keychain Mach
     service lookups (`com.apple.SecurityServer`, `com.apple.securityd.xpc`,
     `com.apple.security.agent`, `com.apple.secd`,
     `com.apple.ctkd.token-client`, `com.apple.security.authhost`) so Keychain
     access stays strictly on the broker side. Every worker profile also
     unconditionally denies Apple Events (`(deny appleevent-send)` +
     `com.apple.coreservices.appleevents`) and clipboard/pasteboard Mach
     services (`com.apple.pasteboard.1`, `com.apple.pboard`) so a fenced worker
     cannot use `/usr/bin/osascript` to drive Terminal/Finder/System Events
     outside the fence or read the owner's clipboard. Local Unix domain sockets
     (including `/var/run/mDNSResponder` and unrelated local services) are
     **denied by default** in both `network: "none"` and `network: "proxy"` —
     no broad `(local unix)` rule is emitted. In True Convo Test, every
     provider worker uses an isolated secret-free `toolHome` inside the
     invented workspace while real `~/.claude`, `~/.codex`, `~/.gemini`,
     `~/.grok`, and `~/.config/muse*` stay strictly denied in `protected_dirs`.
3. **Loopback Gatekeeper & Key Broker:** Runs outside the sandbox (inside the
   Mac app process or as a per-job supervised sidecar that dies with the
   job/app and on macOS sleep — zero persistent background service). In
   Seatbelt, `network: "proxy"` pins **only the job's exact loopback TCP
   ports** (`(allow network-outbound (remote tcp "localhost:<port>"))`, never
   `*`, matching Apple's Seatbelt compiler requirement), denies local Unix
   sockets, and denies XPC network Mach lookups (`com.apple.nsurlsessiond`,
   `com.apple.coreservices.launchservicesd`, `com.apple.dnssd.service`) on both
   `none` and `proxy`. The running Key Broker checks
   `<snapshotsDir>/.job-keys.json` (`O_NOFOLLOW`, fail-closed on
   symlink/corrupt or any `false` entry on either `envKey` or `serviceId`) on
   every request (both before and after async waits), so toggling a key off via
   `fence.keys.toggle` takes effect immediately before the next request reaches
   any upstream. In the Internet Gatekeeper, Test mode restricts all traffic
   strictly to `strictAllowedTargets` (the mock vendor `host:port` only) before
   DNS or forwarding; read-only host approval covers inspected reads only;
   opaque `CONNECT` tunnels to any upload-gated destination (including the mock
   vendor host) are refused outright so no approval card or grant can open a
   reusable tunnel there; and each inspected upload
   (`POST`/`PUT`/`PATCH`/`DELETE`) consumes a strictly single-use grant tied to
   exact `(method, host, port, path)`.
4. **Simulated outside actions until backup-proof approval counter exists:**
   Per [approval-ledger.md](approval-ledger.md), an ordinary file-backed
   approval store must **not** authorize real live outside actions until a
   counter kept outside backups is available (restoring both files together
   could make a consumed approval look unused). Therefore, True Convo Test's
   Slice 4 trial runs all vendor, upload, and install checks strictly against a
   **local simulated/mock vendor server**; authorizing real live outside
   actions from the approval ledger waits explicitly on the backup-proof
   protected counter prerequisite.

## Where This Sits

- [PLAN.md](../../PLAN.md) stays the authority on build order. This advances the
  engine join started in [engine-join-runs.md](engine-join-runs.md) and
  [engine-join-memory.md](engine-join-memory.md).
- Pull request 1 (this plan,
  [engine-helper-contract-v3.md](../engine-helper-contract-v3.md),
  [engine-helper-v3.json](../engine-helper-v3.json),
  [seatbelt-sbpl-v3.json](../seatbelt-sbpl-v3.json), and `STATUS.md`) is
  docs-only and touches no code or `CODEOWNERS` paths.
- Pull request 2a (`EngineHelperClient` Contract v3 Swift client + settings
  guards) and Pull request 3 (`DeskWindowKit` native AppKit Decision Inbox)
  touch zero `CODEOWNERS` paths and zero active `apps/mac` claims.
- Pull request 2b consolidates all `CODEOWNERS`-protected supervisor, spawner,
  SBPL compiler/verifier, provider host-approval persistence (with
  in-memory-only paid-usage confirmation), and `EngineJoin` wiring into a
  single minimal pull request that merges only with the owner's GitHub
  approval.
- No new outside hosts or third-party dependencies are added in PR 1. Any
  outside host introduced in later wiring triggers the risk hold for the
  owner's explicit approval.

## Finish Line

In **True Convo Test** only (pointing at an isolated invented workspace,
isolated provider `toolHome`, isolated `--decisions-dir`, `--decisions-store`,
`--snapshots-dir`, local simulated/mock vendor server, and
`--keys test-keychain` allowing **only `*.test` Keychain service names and
disabling 1Password `op read` fallback completely** — never touching the real
True Convo app or real `~/.tca/*`):

1. **Multi-model proxy-fenced launch & boundary isolation:** Start a Claude run
   and a second-model run from True Convo Test inside an invented project
   folder with isolated `toolHome` and `network: "proxy"`. Both run inside OS
   sandboxes supervised by `ParticipantSupervisor`; attempting to read an
   unlisted invented document outside `/Users` (e.g. under `/opt` or
   `/usr/local`), `/Users/Shared`, `~/.ssh`, real `~/.claude` / `~/.codex`, an
   invented `.env`, the approval-ledger/store paths, an invented temporary
   Keychain item directly from inside the worker, an outside local Unix domain
   socket, Apple Events via `/usr/bin/osascript` (Finder / System Events), a
   clipboard read via `/usr/bin/pbpaste`, or any host outside the local mock
   server (including public websites) fails closed and appears in the trace.
2. **Fenced Codex locked end-to-end:** Read-only locked Codex runs under
   Seatbelt `(deny process-exec)` + disabled tool flags + pinned proxy ports;
   writable proxy-locked Codex lifts `(deny process-exec)` only when pinned to
   its job's loopback proxy ports (`(remote tcp "localhost:<port>")`) and
   isolated `toolHome`.
3. **Unified Decision Inbox, authoritative targets, & canonical single-use
   claim:** Every ask displays the helper-generated authoritative
   `actionTarget` derived directly from the validated hashed action details
   (including destination `port` on `upload`, full scrubbed folder path on
   `unfenced-override`, and strictly `read-only` scope on `extra-folder`)
   inside native AppKit `DeskDecisionInboxWindowController` with Approve
   (`yes`), Deny (`no`), and Defer (`keep-pending` / `withdraw`) backed by
   `packages/approval-ledger`. Denying keeps the fence locked; approving writes
   `source: "person"`, `decisions.claim` succeeds once using the exact
   canonical action ID and digest, a second claim fails with
   `decision-conflict`, and `decisions.finish` returns `completionOutcome`
   distinct from envelope `outcome: "ok"`.
4. **30-day crash-safe APFS Undo, concurrent-writer isolation, & review-bound
   restore:** `fence.snapshots.create` verifies a non-synced destination with
   confirmed Time Machine backup exclusion, rejects overlap with approval
   records, enforces exclusive writable-folder locking (`workspace-busy`), and
   runs before any writable launch; `fence.snapshots.finish` records `status:
   "completed"` on clean exit or `status: "interrupted"` on abnormal/killed
   exit or macOS sleep (and `fence.snapshots.undo` refuses `"active"` jobs
   until the supervisor confirms the worker stopped). True Convo Test runs
   `fence.snapshots.prune({ retentionDays: 30 })` automatically on startup and
   every 24 hours. Before restoring any in-place job, the Decision Inbox
   presents `changesToRevert` (protecting edits saved while the worker ran) and
   any post-job `conflicts` or interruption warning bound to
   `expectedConflictStateHash` — if any file changes while the review sheet is
   open, Undo refuses overwrite (`conflictStateChanged: true`) and shows a
   fresh warning.
5. **Per-job off switch (simulated worker only — real workers refused before
   spawn):** Turning the job fence off for one job shows a plain-English risk
   warning, requires an approved single-use `decisions.claim`, records an
   unfenced event in the logbook, and automatically re-arms the fence on the
   next job (zero global off switch). In True Convo Test on the owner's Mac,
   the Test launcher **refuses the unfenced override for any real provider
   worker before spawning it** and permits the override exclusively for the
   isolated simulated/fake worker; real-worker refusal is proven in automated
   PR 2b unit tests using a non-spawning recording test-double spawner (passed
   an otherwise valid, approved override, asserting zero spawn calls and
   refusal specifically for selecting a real provider) so even a broken check
   can never launch a real CLI unfenced on the owner's Mac.
6. **Provider consent & zero silent spending:** Each cloud provider requires
   its own one-time host approval (persisted across relaunches in the protected
   store); metered/chargeable routes require a **separate** per-provider
   `MeteredRouteSpendConfirmation` naming the provider and chargeable route
   (never satisfied by Claude's "paid usage is off"
   `PaidUsageConfirmationOwner`), kept strictly **in memory per launch**
   (cleared on relaunch and revoked on lock/sleep/logout via
   `PaidUsageEndSignals`) and never firing on automatic fallback.
7. **Key Broker, live key toggles, & Test-confined single-use Gatekeeper
   (simulated vendor):** Against a local mock vendor server routed through the
   broker/HTTP-inspected proxy endpoint, a fenced worker receives only
   `tca-placeholder-*` env values and pinned `127.0.0.1:<port>` URLs (zero real
   tokens inside the sandbox); any attempt to contact a real public website or
   unlisted port is rejected immediately (`403 test_target_not_allowed`);
   approved reads succeed via the proxy and approved broker calls inject the
   test secret outside the fence with echoed secrets scrubbed; toggling a key
   off in the Decision Inbox immediately blocks the very next broker request
   (`403 key_disabled`); an opaque `CONNECT` tunnel attempt to the
   upload-gated mock host is **refused outright** with no approval card or
   grant able to open a tunnel there; and an unapproved inspected `POST` upload
   (even to an already read-approved mock host), a second `POST` after one
   upload approval was consumed, or a package install pauses for a Decision
   Inbox card displaying the exact authoritative destination and port.
8. **Real app, real files, and real Keychain untouched:** True Convo Test
   refuses real `~/.tca/*` paths (`realpath` prefix check, including symlinked
   `~/.tca` targets), keeps real provider folders denied via isolated
   `toolHome`, refuses non-`*.test` Keychain service names, disables 1Password
   `op read` fallback, and makes zero live outside API calls from the
   file-backed approval ledger.

## In And Out

**In:**

- Cumulative Contract v3
  ([engine-helper-contract-v3.md](../engine-helper-contract-v3.md)), 58 pinned
  shared Contract v3 vectors ([engine-helper-v3.json](../engine-helper-v3.json),
  SHA-256 `17857760f70c8850814c5604348a831716751d54446722bcc36ff4b17a4faf4d`),
  and 4 pinned Seatbelt SBPL parity vectors
  ([seatbelt-sbpl-v3.json](../seatbelt-sbpl-v3.json), SHA-256
  `97fb7f376290cd6e48245f0b7ea06f2a4a0ed56faeec7615834dd10a5a1b49f1`), leaving
  Contract v1 (20 vectors) and Contract v2 (48 vectors) byte-identical.
- `EngineHelperClient` Contract v3 Swift client (all 37 operations: `runs.*`,
  `memory.*`, `decisions.*` including `claim`/`finish`, and `fence.*` including
  `snapshots.create`/`finish`, with tiered 5s / 60s operation timeouts covering
  all 5 filesystem-scanning snapshot operations) and
  `EngineHelperFenceSettings` (`realpath` refusal of real `~/.tca/*`,
  non-overlapping `--decisions-dir` and `--decisions-store`, isolated
  `toolHome`, and `*.test` Keychain service allowlist).
- Single consolidated `CODEOWNERS`-protected wiring pull request (PR 2b) adding
  `FencedAgentCommandLineRule`, `FencedWorkingFolderRule`,
  `FencedAgentEnvironmentRule`, Swift-side Seatbelt SBPL compiler/verifier
  validating and compiling directly from actual `fence.profile.plan` wire
  replies and matching `seatbelt-sbpl-v3.json`, `FencedAgentProcessLaunch`
  (with mandatory pre-launch `fence.snapshots.create` refusal-on-failure,
  exclusive writable-folder isolation, and clean vs. interrupted
  `fence.snapshots.finish`), `--contract 3` support in `EngineJoin` (True Convo
  Test only), persisted per-provider host approvals (keeping
  `PaidUsageConfirmationOwner` strictly in-memory per launch), and minimal
  `VoiceCursorMac/main.swift` hook if needed.
- Native AppKit Decision Inbox (`DeskDecisionInboxWindowController`) and fence
  inspector / 30-day Undo controls in `DeskWindowKit` (protocol-driven, generic
  provider identifiers, zero provider-named or secret-named files) with
  fake-helper unit tests covering every failure state.
- Switching on in True Convo Test only and running the owner trial against a
  local simulated vendor server.

**Out, on purpose:**

- Re-implementing `packages/approval-ledger`, `packages/prime-routing`, or APFS
  snapshot logic in Swift. `engine-helper` runs the canonical JS engine.
- Wrapping or altering the existing local Ollama service (`LocalConversationLane`
  / `OllamaClient` on `127.0.0.1:11434` from Step 3), which does not spawn a
  CLI worker process and stays outside Slice 4's process-fenced worker claim.
- Authorizing real live outside API calls from the file-backed approval ledger
  before a backup-proof protected counter exists
  ([approval-ledger.md](approval-ledger.md)).
- Enabling unfiltered `network: "on"` for cloud workers in True Convo Test.
- Persisting paid-usage confirmation across app launches.
- Exposing `decisions.decide`, `decisions.claim`, `fence.snapshots.*`,
  `fence.keys.toggle`, or unfenced override tools on the agent-facing MCP
  bridge or `DeskHostProtocol`.
- Any macOS MITM CA certificate installation or persistent LaunchDaemon /
  background proxy service outside a job's lifetime.
- Any change to the real True Convo app or automatic migration of real user
  data.

## The Engine Half (Already Built In CONVO-CORE)

All engine phases (A1–A6 plus PR #361 review hardening) are built, independently
verified (`PASS`, 0 P0/P1/P2), and merged to local CONVO-CORE `main`
(`b566502`):

- **Phase A1 (`c1cfe2e`):** Vendored `packages/approval-ledger` and
  `packages/prime-routing`; upgraded `tools/fence/{profile,seatbelt,bwrap,mask}.mjs`
  (`NETWORK_LEVELS`, pinned `proxyPorts`, XPC Mach egress denials,
  `(deny process-exec)`, `narrowForHostDelegation()`); flipped `CliLane` to
  fenced by default; locked read-only Codex to native Mach-O binary +
  `(deny process-exec)` + 7 disabled features; gated metered logins behind
  `paidUsageConfirmed` and Test-mode `*.test` Keychain isolation (disabling
  1Password `op read`).
- **Phase A2 (`db3b767`):** Built `tools/fence/snapshot.mjs` (30-day APFS
  `cp -cRPp` clones under `0700` dir excluded from Time Machine/iCloud backups,
  pre-clone git marker, SHA-256 integrity checks, conflict-checked byte-for-byte
  `undoJob()`, 30-day `pruneSnapshots()`) and `approval-ledger`-backed
  single-job unfenced override with pre-spawn automatic re-arm and logbook
  tracing.
- **Phase A3 (`660e4f7`):** Built cumulative `engine-helper` Contract v3
  (`--contract 3`) leaving Contract v1 (20 vectors) and v2 (48 vectors)
  byte-identical.
- **Phase A4 (`8d44e49`):** Built Stage 4B `tools/fence/broker.mjs`
  (reverse-proxy Keychain Key Broker with placeholder swap, governance
  re-checks across awaits, non-identity `content-encoding` fail-closed, and
  literal + encoded secret scrubbing), `tools/fence/gatekeeper.mjs` (loopback
  HTTP/CONNECT gatekeeper with SSRF/metadata/DNS-rebinding blocks, read-only
  body denial, secret-exfiltration scanning, and upload/install Decision Card
  asks), `tca/bridge/src/fence/proxy.ts`, proxy-locked `CodexLane`, and live
  macOS `/usr/bin/sandbox-exec` proofs.
- **Phase A5 (`a1d117a`):** Closed every pre-PR-1 hardening gap caught by local
  cross-model review: strict default-deny `(deny file-read-data)` allowlist,
  direct Keychain Mach service denials, and default local Unix-socket denial in
  `seatbelt.mjs` (live-tested with unlisted paths, an invented temporary
  keychain, and an outside Unix socket); Test-mode strict target confinement
  (`test_target_not_allowed`) and single-use upload/tunnel grants in
  `gatekeeper.mjs`; approval-ledger/store overlap refusal and protection in
  `fence.ts` and `profile.mjs`; authoritative per-`fenceKind` validated action
  targets (including upload `port`, full scrubbed `unfenced-override` folder
  path, read-only `extra-folder` enforcement, and `completionOutcome`) in
  `decisions.ts` and `override.ts`; `conflictStateHash` review binding,
  `changesToRevert` inspection list, active-job Undo refusal
  (`workspace-busy`), cloud-sync/Time Machine exclusion fail-closed checks,
  damaged-manifest `snapshots-unreadable` enforcement, dead-PID lock reaping,
  killed-worker `status: "interrupted"` completion, and crash-safe
  `.undo-in-progress.json` recovery in `snapshot.mjs`; full structured
  `fence.profile.plan` wire inputs for Swift SBPL compilation; live
  `<snapshotsDir>/.job-keys.json` enforcement on every broker request; isolated
  `toolHome` support; and re-pinned 55 Contract v3 + 4 SBPL parity vectors.
- **Phase A6 & PR #361 review hardening (`580077c`, `b566502`):** Implemented
  all 12 engine-side carried requirements (#1–#5, #7–#8, #11–#12, #14, #16–#17)
  plus PR #361 independent-review fixes: unconditional `(deny appleevent-send)`
  and `AUTOMATION_AND_CLIPBOARD_MACH_SERVICES` (`com.apple.coreservices.appleevents`,
  `com.apple.pasteboard.1`, `com.apple.pboard`) denials live-tested with
  `/usr/bin/osascript` and `/usr/bin/pbpaste`; real canonical SHA-256 digests on
  `unfenced-override` vectors (plus negative wrong-`workDir` claim refusal);
  `invalid-payload` refusal of `method: "CONNECT"` in `decisions.ask(upload)`;
  non-empty `changesToRevert` inspection vector for an interrupted job; live
  MCP `tools/list` authority-boundary test for `tca-bridge`; and re-pinned 58
  Contract v3 + 4 SBPL parity vectors.

## The Safety Model

1. **OS-enforced isolation:** Every worker launch uses `/usr/bin/sandbox-exec`
   compiled and verified in Swift from structured fence parameters, never prompt
   obedience. Seatbelt denies `/Users` broadly (blocking `/Users/Shared` and
   other user homes), denies real provider settings folders when `toolHome` is
   isolated, and pins cloud workers strictly to `network: "proxy"` loopback TCP
   ports + XPC Mach denials. Sub-agents only narrow parent permissions and
   cannot widen `tool_home`.
2. **Out-of-band human authority only:** The agent MCP bridge never exposes
   `decisions.decide`, `decisions.claim`, `fence.snapshots.*`,
   `fence.keys.toggle`, or unfenced override tools. Every decision is recorded
   in `packages/approval-ledger` with `source: "person"` stamped internally
   inside `engine-helper` and triggered exclusively from native AppKit
   (`DeskWindowKit`).
3. **Zero secret leakage:** Real Keychain tokens never cross stdio, logs, Desk
   WebView JS, or child process environments (in proxy mode, workers receive
   only `tca-placeholder-*` values). All trace, card, and error text passes
   through secret scrubbing.
4. **True Convo Test isolation:** `EngineHelperFenceSettings` resolves symlinks
   with `realpath` (including symlinked `~/.tca` targets) and refuses real
   `~/.tca/*` paths for `--decisions-dir`, `--decisions-store`,
   `--snapshots-dir`, `toolHome`, and fenced project `workDir`/`readOnly`/
   `allowedExecBinary` paths; requires `--decisions-store` outside
   `--decisions-dir`; hardcodes `--keys test-keychain`; allows only `*.test`
   Keychain service names; disables 1Password `op read` fallback completely;
   and runs Trial vendor/upload/install checks against a local mock vendor
   server while refusing the single-job unfenced override for real workers at
   launch and permitting it exclusively for the isolated simulated worker.
5. **Owner-protected Mac paths:** Existing `CLICommandLineRule`,
   `WorkingFolderRule`, `CLIEnvironmentRule`, Contract v1, and Contract v2 stay
   byte-for-byte unchanged. All protected supervisor/spawner/wiring additions
   land in one consolidated `CODEOWNERS`-reviewed pull request (PR 2b).

## When It Goes Wrong

Every failure state fails closed (never launching an AI worker unfenced, never
starting a writable worker without a verified pre-job snapshot, and never
silently overwriting user edits) and speaks plain English in the Decision
Inbox:

1. **No connection (engine helper missing or fence settings unset):**
   - When `--decisions-dir`, `--decisions-store`, or `--snapshots-dir` is unset
     while Runs and Memory settings are valid, the Decision Inbox shows *"Not
     set up yet"*, no worker can launch unfenced, and Runs and Memory continue
     working cleanly.
   - When the helper binary is missing or disconnected, the Decision Inbox
     shows *"Engine is not connected"* with one manual Retry button, and no
     worker can launch unfenced.
2. **Interrupted (crash, macOS sleep, or force-quit mid-job or mid-Undo):**
   - `ParticipantSupervisor`'s lifeline pipe tears down the worker process
     group on app exit, AND an explicit macOS sleep observer
     (`NSWorkspace.willSleepNotification`) stops any running worker process
     group and loopback proxy sidecar when the Mac sleeps and records
     `fence.snapshots.finish({ jobId, status: "interrupted" })`; pending
     Decision Cards survive restart cleanly in `packages/approval-ledger`.
   - `fence.snapshots.undo` refuses any job still marked `status: "active"`
     with `workspace-busy` so Undo can never run while the worker is still
     writing. After a crash, restart recovery confirms the worker PID is dead
     and marks the job `status: "interrupted"` (releasing the active-writer
     lock so the owner can keep the edits and run a new job if they choose, or
     run confirmed Undo with `jobInterrupted: true` and `conflictStateHash`
     protecting edits made after the crash).
   - If the helper is killed mid-Undo, `.undo-in-progress.json` remains beside
     the strictly untouched pre-job APFS snapshot (`undoInterrupted: true`),
     stale dead-PID `.snapshots.lock` files are reaped safely, and re-running
     Undo completes byte-for-byte restoration cleanly.
3. **Empty or first run:**
   - Missing or empty decisions store shows *"Nothing waiting for your
     decision."* and creates zero files on reads.
   - Missing or empty snapshots folder shows *"No recent jobs to undo yet."* and
     creates zero files on reads.
   - Missing dirs never silently create real `~/.tca/*` paths in True Convo Test.
4. **Denied, locked, slow, or stuck:**
   - **Denied card:** The job receives a structured refusal without retrying in
     a loop.
   - **Conflicting file edits before Undo (`undo-conflict`):** Whether edited
     after a completed job, after a killed/crashed job, after a prior Undo, or
     after an interrupted Undo, Undo returns a `conflictStateHash`, warns in
     plain English, and refuses silent overwrite until the owner confirms that
     exact `conflictStateHash` (`expectedConflictStateHash`). If any file
     changes while the warning sheet is open, Undo refuses again with
     `conflictStateChanged: true` and a fresh warning so later edits are never
     silently discarded.
   - **Overlapping active writer (`workspace-busy`):** Starting a second active
     job or running Undo while another job holds an active snapshot on an
     overlapping writable folder is refused with `workspace-busy`; concurrent
     writers must use separate isolated workspaces or worktrees.
   - **Busy or damaged ledger/snapshots (`decisions-busy`,
     `decisions-unreadable`, `snapshots-unreadable`):** Disables writes,
     preserves all files on disk without resetting anything, offers one manual
     Retry button, and keeps the window closable.
   - **Slow snapshot op vs. stuck helper:** Fast read, decision, profile-plan,
     and key-toggle operations use a `5-second` stuck deadline; all five
     filesystem-scanning snapshot operations (`fence.snapshots.create`,
     `fence.snapshots.finish`, `fence.snapshots.inspect`,
     `fence.snapshots.undo`, `fence.snapshots.prune`) use a bounded
     `60-second` deadline so large projects that take >5 seconds to hash do
     not trip a false stuck kill mid-finish, mid-inspect, or mid-restore. If a
     helper truly exceeds its deadline or mismatches contract versions, the
     app stops the helper process group cleanly and displays *"Engine stopped"*
     with one manual Retry button or shows the mismatched contract versions.
     The owner can always close the window or quit the app cleanly.
5. **The error message:** Plain English naming what happened and what the owner
   can do next — never raw SBPL dumps, Node stack traces, SQLite errors,
   Keychain output, or secret values.

## Build Requirements Carried Into Code Pull Requests

The following build-level requirements (surfaced during pre-push cross-model
review) MUST be implemented and tested across PR 2a, PR 2b, PR 3, and their
companion CONVO-CORE helper updates before PR 4's owner trial:

1. **Complete in-place Undo review past 100 files (PR 2a / PR 3 / engine):**
   `fence.snapshots.inspect` must either support state-bound paging tied to
   `conflictStateHash` so the owner can inspect every changed file, OR
   `DeskDecisionInboxWindowController` must disable in-place Undo whenever
   `truncated: true` rather than restoring unshown files. Verify with a test
   containing an owner edit beyond entry 100.
2. **Exact mock destination confinement on BOTH Key Broker and Gatekeeper in
   Test mode (PR 2b / engine):** Require both `startKeyBroker`
   (`validateUpstreamOrigin`) and `startInternetGatekeeper` to refuse startup
   in Test mode without an explicit `strictAllowedTargets` mock destination
   list, and reject any other route or loopback port before reading a key or
   forwarding a request.
3. **Upload approvals enforced on BOTH proxy routes (PR 2b / engine):** Either
   consume single-use upload grants inside the Key Broker for upload requests,
   or restrict Key Broker routes strictly to explicitly authorized model API
   endpoints and route file uploads exclusively through the Internet
   Gatekeeper. Test a second upload attempt on the broker route itself.
4. **Per-provider host approval enforced before inspected reads (PR 2b /
   engine):** Require `approvedReadHostSet` verification in the Internet
   Gatekeeper before forwarding ordinary `GET`/`HEAD`/`OPTIONS` reads (being
   the configured mock server is not the owner's per-provider approval), and
   test the same read both before and after host approval in the owner trial.
5. **Package- and port-specific single-use install grants (PR 2a / PR 2b /
   engine):** Extend `decisions.ask(install)` to carry `port` and require
   package/destination specificity, and make gatekeeper install approvals
   single-use grants consumed on one matching `(host, port, package)` request
   rather than calling `approveHost(host)` for the entire registry.
6. **Full worker process-group teardown before lock release (PR 2b):** Keep the
   writable workspace locked until `ParticipantRun` confirms `groupCleared`
   (the entire worker process group — not only the leader PID — has stopped,
   including during restart crash recovery) before calling
   `fence.snapshots.finish` or admitting another writer/Undo. Exercise the
   uncleared-group case in the interruption trial.
7. **Protect ALL configured helper stores from worker access and Undo overlap
   (PR 2a / PR 2b / engine):** Extend overlap refusal and `protectedDirs`
   beyond `--decisions-dir` and `--decisions-store` to cover every configured
   helper store and companion file: `--db` (logbook `trace.db` + WAL/SHM),
   `--memory-db` (`memory.db` + WAL/SHM), `--vault`, and `--snapshots-dir`.
8. **Crash-recoverable automatic pruning (PR 2b / engine):** In
   `pruneSnapshots`, atomically rename each expired snapshot directory into a
   hidden cleanup staging folder (e.g. `.trash-<jobId>`) before recursive
   deletion, and resume `.trash-*` cleanup on startup without treating
   unrelated damaged manifests as valid.
9. **Local Ollama scope (clarified above):** Existing `LocalConversationLane`
   (`OllamaClient` on `127.0.0.1:11434` from Step 3) stays unchanged outside
   Slice 4's spawned-worker process fence scope.
10. **Installed tool runtime resolution in profile planning (PR 2b / engine):**
    Have trusted Mac launch code resolve and validate the selected CLI tool's
    installed runtime directories (e.g. a Homebrew Node CLI's own modules/libs
    without reopening all of `/opt/homebrew`), pass them into validated profile
    planning, and test worker startup directly from a real `fence.profile.plan`
    wire reply.
11. **Fast startup with accumulated snapshot history (PR 2a / PR 2b / engine):**
    Avoid full-manifest inventory parsing during `hello` and
    `fence.snapshots.list` (use a lightweight metadata/integrity index or
    appropriate bounded deadline) and test startup against accumulated
    multi-job snapshot history so Runs and Memory never time out.
12. **Retire per-job key switches cleanly (PR 2b / engine):** Clean up retired
    entries in `.job-keys.json` after the corresponding job's broker is
    confirmed stopped (or reserve capacity pre-launch and refuse launch if a
    job's key cannot be disabled) so the 500-job cap can never block disabling
    a key on future jobs.
13. **Platform-independent wire vector replay for Linux CI + macOS (PR 2a /
    engine):** Use a deterministic snapshot adapter for cross-platform Contract
    v3 wire parity tests (so Linux CI `copy` / `backupExcluded: false` never
    conflicts with macOS `apfs-clone` / `true`) while keeping macOS-specific
    tests verifying real APFS copy-on-write cloning and Time Machine exclusion.
14. **Clickable graphical choice cards, keyboard batch triage, & long-queue
    reachability (PR 2a / PR 3 / engine / Memory Keeping follow-up):** Present
    every Decision Inbox choice with one consistent, human-scannable graphical
    card layout (clear clickable Approve / Deny / Defer buttons — never mixed
    plain-text prompt patterns) paired with full keyboard navigation (Up/Down
    arrow selection, Enter to confirm, and explicit keyboard shortcuts for
    rapid batch review), establishing the shared interaction pattern reused for
    passive permissioning and large Memory Keeping review lists. Two safety and
    reachability requirements apply in PR 3 (and its companion engine/client
    update):
    - **One physical keypress per permission decision:** Ignore OS key-repeat
      events (`NSEvent.isARepeat`) and bind each non-repeat confirmation
      keypress strictly to the card active when the key went down (requiring a
      fresh key-down after the next card takes focus), with a unit test holding
      the confirmation key across the transition between two pending cards so
      key repeat can never accidentally record a second `source: "person"`
      approval.
    - **Reach every pending card AND every retained snapshot when `truncated`
      is true (keyset cursor, never numeric offset):** Extend BOTH
      `decisions.inbox` (`(askedAt, requestId)`) AND `fence.snapshots.list`
      (`(createdAt, jobId)`) across helper + PR 2a client + PR 3 inbox UI with
      stable keyset cursor pagination (`afterCursor` / `nextCursor`, never a
      numeric `offset`) so when more than 200 pending decisions or 200 retained
      30-day snapshots exist, the owner can page through to card/snapshot 201+
      without resolving/removing earlier entries AND without skipping entries
      when an earlier card expires or settles between page loads; include tests
      reaching card 201 (both unchanged and after an earlier card expires) and
      reaching the oldest snapshot out of 201 retained jobs.
15. **Separate metered-provider spend consent from Claude's "paid usage is off"
    confirmation (PR 2b / PR 3):** Keep `PaidUsageConfirmationOwner` strictly
    scoped to verifying that Claude's paid usage is switched off (section 17 of
    [desk-native-participant-contract.md](../desk-native-participant-contract.md)),
    introduce a separate in-memory per-launch `MeteredRouteSpendConfirmation`
    naming the specific provider and chargeable route for metered Gemini / Muse
    keys (revoked on relaunch and `PaidUsageEndSignals`), and test that an
    active Claude `PaidUsageConfirmationOwner` leaves metered Gemini/Muse
    routes blocked.
16. **Refuse opaque `CONNECT` tunnels on upload-gated destinations (PR 2b /
    engine):** In the Internet Gatekeeper, refuse opaque `CONNECT` tunnels
    outright to any destination that requires per-upload approval (including
    the mock upload host) — no approval card or grant may open a `CONNECT`
    tunnel to that host, forcing traffic onto the inspected broker/HTTP proxy
    endpoint so a reused tunnel can never carry multiple uploads. Test that
    attempting `CONNECT` to the mock upload host is refused without issuing an
    approval card or grant, that `decisions.ask(upload)` refuses
    `method: "CONNECT"` with `invalid-payload`, and that inspected single-use
    `POST` uploads prompt once per request.
17. **Preserve the exact entry displaced or removed during Undo (PR 2b / PR 3 /
    engine):** Because the workspace lock excludes other engine jobs and not
    the owner's own editor, `undoJob()` must either restore into an isolated
    copy when external writers cannot be excluded, OR atomically move
    (`rename()`) each exact live workspace entry being replaced or removed
    (both modified files and post-job files being deleted — never copy-then-
    overwrite) into a recoverable pre-undo directory inside `--snapshots-dir`
    AND stage each restored file completely into a hidden temporary file on the
    destination volume before publishing it atomically at the destination path
    only if still absent (`renamex_np(..., RENAME_EXCL)` / `link()` +
    `unlink()`, never writing directly into the live path with
    `O_CREAT | O_EXCL`, and stopping with a conflict if `EEXIST` occurs because
    an editor saved into the gap). Test an editor save landing both during the
    temporary-file copy and between the backup rename and atomic placement so
    the latest saved version can never be partially or silently overwritten.
18. **Automated authority-boundary tests on MCP bridge and `DeskHostProtocol`
    (PR 2b / PR 3 / engine):** Test that the agent-facing MCP bridge
    (`tca-bridge`, checked via live MCP `tools/list` in CONVO-CORE) and the
    web-facing `DeskHostProtocol` (checked in OPEN-CONVO Swift tests) expose
    **none** of `decisions.decide`, `decisions.claim`, `decisions.finish`,
    `fence.snapshots.*`, `fence.keys.toggle`, or unfenced override — or any
    path to approve, claim, undo, toggle keys, or turn the fence off.

## Pull Requests, In Order

1. **Plan, Contract v3, and pinned shared vectors (this pull request, zero
   `CODEOWNERS`):** Adds `docs/plans/engine-join-fence.md`,
   `docs/engine-helper-contract-v3.md`, `docs/engine-helper-v3.json` (58 cases),
   `docs/seatbelt-sbpl-v3.json` (4 cases), and updates `STATUS.md`. Merges on
   the owner's quoted yes.
2. **PR 2a — Contract v3 Swift client & settings guards (zero `CODEOWNERS`):**
   Extends `EngineHelperClient` with cumulative Contract v3 types (all 37
   operations + tiered 5s/60s operation timeouts covering all 5 filesystem
   snapshot ops, including a test proving a >5-second scan completes cleanly),
   passes all 58 vectors in `docs/engine-helper-v3.json` (keeping all 20 v1 and
   48 v2 vectors passing unchanged), and adds `EngineHelperFenceSettings`
   (`realpath` refusal of real `~/.tca/*`, non-overlapping ledger/store/workDir
   checks, cloud-sync snapshot destination refusal, isolated `toolHome`, and
   `*.test` Keychain service allowlist).
3. **PR 2b — Single consolidated `CODEOWNERS`-protected supervisor & wiring PR:**
   Adds `FencedAgentCommandLineRule`, `FencedWorkingFolderRule`,
   `FencedAgentEnvironmentRule`, Swift-side Seatbelt SBPL compiler/verifier
   passing all 4 vectors in `docs/seatbelt-sbpl-v3.json` AND testing
   validation + compilation starting directly from an actual
   `fence.profile.plan` wire reply (including strict default-deny
   `(deny file-read-data)` allowlist, Keychain Mach denials, Apple Events
   `(deny appleevent-send)` + pasteboard Mach denials, local Unix-socket
   denial, approval-ledger/store `protectedDirs`, and isolated `toolHome`),
   `FencedAgentProcessLaunch` (with mandatory pre-launch
   `fence.snapshots.create` refusal-on-failure, exclusive writable-folder
   isolation, `NSWorkspace.willSleepNotification` worker teardown, restart
   crash recovery marking dead active jobs `"interrupted"`, clean `"completed"`
   vs. killed `"interrupted"` `fence.snapshots.finish`, and automatic startup +
   24-hour `fence.snapshots.prune`), `--contract 3` support in `EngineJoin`
   (True Convo Test only), persisted per-provider host approvals (leaving
   `PaidUsageConfirmationOwner` strictly in-memory per launch — never persisted
   to disk), automated authority-boundary test proving `DeskHostProtocol`
   exposes no human-only decision/snapshot/key-toggle/override operations, and
   minimal `VoiceCursorMac/main.swift` hook if needed. Leaves
   existing Claude Code rules, v1/v2 helper wiring, and the real app unchanged.
   Merges only with the owner's approval on GitHub.
4. **PR 3 — Native AppKit Decision Inbox (`DeskWindowKit`, zero `CODEOWNERS`):**
   Builds protocol-driven `DeskDecisionInboxWindowController` and
   `DeskFenceInspectorView` (pending Decision Cards with one consistent
   clickable Approve/Deny/Defer card layout plus full Arrow-key + Enter /
   single-key keyboard navigation for fast batch triage, establishing the shared
   pattern reused for passive permissioning and Memory Keeping review; history
   log; 30-day APFS Undo list with conflict & interrupted-job confirmation
   sheet; per-job key-name toggles; generic provider identifiers only — zero
   provider-named or secret-named files) backed by fake-helper unit tests
   covering every happy and `"When It Goes Wrong"` state.
5. **PR 4 — Switch on in True Convo Test & owner trial:** Switches on the
   Decision Inbox and fenced agent controls in True Convo Test only (real app
   untouched), runs every check in "Owner Trial Outline" below against a local
   simulated vendor server (plus automated GUI pre-trial verification where
   available), records results in `docs/plans/engine-join-fence-owner-trial.md`,
   and marks this plan Built.

## Proofs

- CONVO-CORE unit and live macOS `/usr/bin/sandbox-exec` proofs for Phases
  A1–A6 (`tools/fence/test.mjs` 15/15 including live `/Users/Shared`, isolated
  `toolHome`, invented temporary Keychain Mach denial, Apple Events
  `/usr/bin/osascript` denial, clipboard `/usr/bin/pbpaste` denial, and outside
  local Unix socket denial; `test:fence`; `test:snapshot` 9/9 including
  `conflictStateHash` staleness refusal, exclusive overlapping-folder
  `workspace-busy` lock, killed-worker `"interrupted"` completion, post-undo,
  and mid-restore crash recovery; `test:helper` including live MCP `tools/list`
  authority-boundary proof on `tca-bridge`; `test:broker` including live
  `.job-keys.json` revocation and separated read/upload/tunnel gatekeeper
  checks; and `test:slice4-a1` through `test:slice4-a6`), independently checked
  (`PASS`).
- All 20 Contract v1 vectors and 48 Contract v2 vectors unchanged and passing,
  plus all 58 Contract v3 vectors (`engine-helper-v3.json`) and 4 Seatbelt SBPL
  parity vectors (`seatbelt-sbpl-v3.json`) passing identically in Node
  (CONVO-CORE) and Swift (OPEN-CONVO), plus Swift compilation verified directly
  from an actual `fence.profile.plan` wire reply.
- Existing `ParticipantProcessTests` and kill-proof suite passing unchanged
  after PR 2b, plus unit tests proving `realpath` refusal of real `~/.tca/*`
  paths, isolated `toolHome`, non-`*.test` Keychain refusal, mandatory
  pre-launch `fence.snapshots.create`, >5-second snapshot finish/inspect scans
  succeeding within the 60-second filesystem deadline, and non-persistence of
  paid-usage confirmations across relaunch.
- Native AppKit `DeskDecisionInboxWindowController` fake-helper unit tests
  covering every failure state in "When It Goes Wrong".
- The owner trial below.

## Owner Trial Outline

In **True Convo Test** only, pointing at an isolated invented project folder,
isolated provider `toolHome`, isolated `--decisions-dir`, `--decisions-store`,
`--snapshots-dir`, a **local simulated/mock vendor server** (zero real live
outside API calls), and `--keys test-keychain` (`*.test` Keychain services
only):

1. **Multi-model proxy-fenced launch & boundary isolation:** Launch a Claude
   run and a second-model run inside the invented project folder with isolated
   `toolHome` and `network: "proxy"`. Verify both run inside OS sandboxes, and
   that attempting to read an invented document outside `/Users` (under `/opt`
   or `/usr/local`), `/Users/Shared`, `~/.ssh`, real `~/.claude` / `~/.codex`,
   an invented `.env`, the approval-ledger/store paths, an invented temporary
   Keychain item directly from inside the worker, an outside local Unix domain
   socket, Apple Events via `/usr/bin/osascript` (Finder / System Events), a
   clipboard read via `/usr/bin/pbpaste`, or any host outside the local mock
   server (including a public website) fails closed.
2. **Fenced Codex (read-only locked & proxy-locked):** Verify read-only locked
   Codex runs under Seatbelt `(deny process-exec)` + disabled tool flags +
   isolated `toolHome`; verify proxy-locked Codex can reach only its pinned
   loopback proxy ports (`(remote tcp "localhost:<port>")`) and never real
   `~/.codex`, Keychain, or outside local Unix sockets.
3. **Unified Decision Inbox, authoritative action targets, & canonical
   single-use claim:** Trigger a `read-only` extra-folder ask (confirming
   `read-write` is rejected), an upload ask (including one whose caller prose
   names a different host than its validated `details.host` and `port`), and a
   single-job unfenced override ask; verify the card in native AppKit
   `DeskDecisionInboxWindowController` displays the authoritative
   `actionTarget` (including destination `port` on upload and full scrubbed
   folder path on unfenced override, never just the basename); verify **Deny**
   keeps the fence locked without retry loops, **Defer** leaves pending or
   withdraws cleanly, **Approve** writes `source: "person"`, `decisions.claim`
   succeeds once with the canonical action ID and digest, a second claim is
   refused with `decision-conflict`, and `decisions.finish` returns
   `completionOutcome`.
4. **30-day APFS Undo, concurrent-writer isolation, review-bound restore, &
   automatic startup prune:**
   - Verify launching a writable worker calls `fence.snapshots.create` before
     spawn (refusing launch if snapshot creation fails, if `--snapshots-dir`
     sits in a cloud-synced folder, or if `workDir` overlaps the approval
     ledger/store), blocks a second concurrent writer on an overlapping folder
     with `workspace-busy` while allowing a concurrent writer in a separate
     isolated folder, and refuses Undo (`workspace-busy`) while the job is
     still `active`.
   - Verify clean worker exit calls `fence.snapshots.finish({ status:
     "completed" })`; have a fenced worker edit and delete files inside the
     invented project folder (and test an owner edit saved in-place during a
     run), click **Undo this job**, verify the review sheet explicitly lists
     every file in `changesToRevert` before restoring, and verify byte-for-byte
     restoration after confirming.
   - Edit a file manually after a completed job ends (and after an earlier
     Undo); verify Undo warns with the conflicting filename and
     `conflictStateHash`. While the warning sheet is open, edit a second file
     and confirm the stale warning: verify Undo refuses with
     `conflictStateChanged: true` without erasing that new edit and shows a
     fresh warning, then restores cleanly once the updated state is confirmed.
   - Seed an expired (>30-day) completed snapshot in `--snapshots-dir`, restart
     True Convo Test, and verify automatic startup cleanup
     (`fence.snapshots.prune`) removes the expired snapshot without manual
     helper invocation while keeping active or recent snapshots intact.
5. **Per-job off switch (simulated worker in owner trial; real-worker refusal
   verified via non-spawning test double):** First verify via PR 2b's automated
   test suite (using a recording test-double spawner that cannot launch any
   real process, given an otherwise valid approved override) that selecting a
   real provider worker results in zero spawn calls and is refused specifically
   because the worker is real rather than missing approval (never attempting a
   live real-provider unfenced spawn during the manual trial). Then, in True
   Convo Test, turn off the job fence for one isolated simulated/fake worker
   (keeping real `~/.tca/*`, real home files, live network hosts, and real
   Keychain strictly inaccessible on the owner's Mac), verifying the
   plain-English risk warning appears, single-use `decisions.claim` is
   consumed, an unfenced event is logged, and the next job automatically runs
   fenced again.
6. **Provider host persistence vs. separate per-launch metered-spend
   confirmation:** Verify each cloud provider requires its own one-time host
   approval, that an active Claude "paid usage is off"
   `PaidUsageConfirmationOwner` still leaves metered Gemini/Muse routes
   blocked, and that metered routes require their own per-provider
   `MeteredRouteSpendConfirmation`. Quit and relaunch True Convo Test: confirm
   provider host approval persists while metered-spend confirmation is
   **reset** and must be confirmed again (and also resets on
   lock/sleep/logout), and automatic fallback never silently switches to a paid
   route.
7. **Key Broker, live key toggle revocation, & Test-confined single-use
   Gatekeeper (simulated vendor):** Against the local mock vendor server over
   the broker/HTTP-inspected proxy endpoint, verify a fenced worker sees only
   `tca-placeholder-*` env values (zero real secrets), any attempt to reach a
   public website or unlisted loopback port is rejected immediately (`403
   test_target_not_allowed`), approved broker requests succeed with echoed
   secrets scrubbed, and switching a key off in the Decision Inbox immediately
   blocks the very next broker request (`403 key_disabled`) while direct
   Keychain access from inside the worker stays denied. Approve the mock vendor
   host for reads (`approvedHosts`) and verify an inspected `GET` succeeds, an
   opaque `CONNECT` tunnel to that upload-gated mock host is **refused outright**
   with no approval card or grant able to open a tunnel there (preventing
   multi-upload tunnel reuse), and an unapproved inspected `POST`
   upload to that **same already-approved host** still pauses for a Decision
   Inbox card showing the exact authoritative destination and port; approve ONE
   `POST` upload and verify the first `POST` succeeds while a **second `POST`**
   (same or different path) pauses again for a new card (single-use grant
   consumed), and a package install pauses for an `install` card.
8. **No connection, empty state, and real-path refusal:**
   - **Unset fence paths:** Leave `--decisions-dir`, `--decisions-store`, or
     `--snapshots-dir` unset while Runs and Memory settings are valid; verify
     the Decision Inbox shows *"Not set up yet"*, no worker can launch unfenced,
     and Runs and Memory continue working cleanly.
   - **Missing helper:** Point at a missing or non-existent helper path; verify
     the Decision Inbox shows *"Engine is not connected"* with one manual Retry
     button, and no worker can launch unfenced.
   - **Empty invented dirs:** Point at empty invented dirs and verify *"Nothing
     waiting for your decision."* and *"No recent jobs to undo yet."* appear
     with zero files created.
   - **Real-path / Keychain refusal:** Enter real `~/.tca/*` paths (including a
     symlink pointing into `~/.tca`) or a non-`*.test` Keychain service and
     verify True Convo Test refuses them and leaves real files untouched.
9. **Busy ledger vs. damaged ledger and snapshots:**
   - **Busy ledger (`decisions-busy`):** Hold the test ledger lock from another
     process and verify the Decision Inbox disables writes, leaves all files on
     disk untouched, offers one manual Retry button, recovers cleanly once the
     lock is released, and stays closable.
   - **Damaged or symlinked stores (`decisions-unreadable` and
     `snapshots-unreadable`):** Point separately at a damaged or symlinked test
     ledger, a symlinked test snapshots folder, AND a corrupted `manifest.json`
     inside an otherwise valid snapshots folder; verify the damaged manifest is
     reported as `snapshots-unreadable` (never silently omitted and never
     allowing a second writer onto the folder), writes stay disabled, no files
     are reset or overwritten, one manual Retry button is offered, and the
     Decision Inbox window stays closable.
10. **Killed worker, macOS sleep/wake, force-quit app, crash recovery without
    Undo, crash-interrupted Undo, stuck helper, version mismatch, and clean
    wording:**
    - **Worker killed alone (supervisor survives):** Kill a running worker
      mid-job with `SIGKILL`; verify the supervisor calls
      `fence.snapshots.finish({ jobId, status: "interrupted" })` (NOT
      `"completed"`), leaving `postInventory: null`. Manually edit a file in
      the invented workspace before clicking Undo and verify Undo reports
      `jobInterrupted: true` and refuses to overwrite that later edit without
      explicit confirmation matching `conflictStateHash`.
    - **macOS sleep/wake while a job is running:** Trigger
      `NSWorkspace.willSleepNotification` (or real Mac sleep/wake) during an
      active job; verify `ParticipantSupervisor` terminates the worker process
      group and proxy sidecar immediately, records `status: "interrupted"`, and
      the worker does not resume editing files on wake.
    - **App/supervisor force-quit mid-job:** Force-quit True Convo Test mid-job
      before `finish` can run; verify the lifeline pipe cleans up the worker
      process group (and any proxy sidecar), pending cards survive restart, and
      restart recovery marks the dead job `status: "interrupted"` — verifying
      BOTH that (a) the owner can choose to keep the partial edits and launch a
      new job on that folder, AND (b) clicking Undo reports `jobInterrupted:
      true` and protects post-crash edits until confirmed.
    - Verify a simulated mid-restore crash (`.undo-in-progress.json` + dead-PID
      `.snapshots.lock` present) reports `undoInterrupted: true`, reaps the
      dead lock safely, and finishes restoring cleanly from the intact pre-job
      APFS snapshot once confirmed.
    - Hang the helper (`--test-stop-answering`) and test a contract version
      mismatch; verify clean 5s stop (*"Engine stopped"* with one manual Retry
      button) / mismatch notice, window stays closable, clean Command-Q exit,
      and plain-English messages with zero raw SBPL, stack traces, or Keychain
      output.

— Antigravity, CONVO-CORE project, thread "Multi-harness orchestration & Join Slice 4"
