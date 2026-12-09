# Engine Join, Slice 3: One Shared Memory

Status: Built (Dec 7, 2026): all PRs merged (#353, #354, #355, #358, #359) and all 11 owner trial checks passed on True Convo Test built from `main` at `f2476ae` ([results](engine-join-memory-owner-trial.md)).

Builder: an Antigravity building session from the owner's CONVO-CORE project
(`cloudwork-agents[bot]` through `packages/push-gate`), starting code pull
requests only after this plan merges on the owner's quoted yes and active
`apps/mac` claims clear. Reviewers: Codex on every pull request, plus an
independent review (GrokBot using a non-Gemini model, or a fresh Claude review
standing in after 60 minutes), as AGENTS.md "Independent reviews" sets out.
Finish line: under "Finish Line" below.

Written December 5, 2026, after Join Slices 1 and 2 merged and passed the
owner's trial (PR #349, [results](engine-join-owner-trial.md)). The engine-side
slices (3.1 through 3.3) are already built and verified in CONVO-CORE; this
plan brings the app half into OPEN-CONVO through the normal plan-before-code
process.

## In Plain Words

Slices 1 and 2 built the **doorbell** (starting and stopping the engine helper)
and the **window** (the read-only Runs window). Slice 3 builds **one notebook**
so memories live in one encrypted safe and every part of True Convo reads and
updates that same safe:

- Today, confirming a memory from the engine's command line makes it visible to
  agents over the engine bridge, but True Convo Test cannot see it and the
  owner has no visual inbox to review agent proposals without opening Terminal.
- Meanwhile, the Desk web page's current Memory view
  (`apps/desk/src/features/MemoryPage.tsx`) holds separate folder-scoped sample
  memories inside `DeskState`, disconnected from `packages/memory-spaces`,
  quote proofs, agent proposals, and cloud permissions.

With Slice 3 finished, in True Convo Test (on an isolated invented vault):

1. The owner confirms, edits, forgets, restores, undoes, shares, moves, pins,
   or allows cloud use on a memory **in the app**, with zero Terminal commands.
2. Any agent connected to the engine bridge sees that change on its very next
   search — respecting spaces and the cloud rule — without restarting the
   bridge.
3. When an agent proposes a new memory with a verbatim quote from a
   person-authored record, it appears in the app's **Memory Inbox** for Keep,
   Edit, or Drop.

Everything is proved first in **True Convo Test** on an **isolated invented
vault**, never touching the real True Convo app or the owner's real memory
vault until the trial passes.

## What It Is

Why: `packages/memory-spaces` already defines the memory rules (spaces, quote
provenance, cloud-off default, 30-day trash, undo), and CONVO-CORE's memory
store already runs that exact library over an AES-256-GCM encrypted vault with
Keychain custody and multi-process locking. Letting True Convo Test talk to
that same engine helper over a strict v2 wire gives one source of truth so
memory rules can never drift between the app and agents.

How: extend the existing engine helper path (`EngineHelperCommandLineRule`,
`ParticipantProcessSpawner`, `EngineHelperClient`, `EngineHelperDeskControls`,
and `EngineJoin`) to support Contract v2 (`--contract 2`), and add a **native
AppKit Memory window** in `DeskWindowKit` (following the exact pattern of
`DeskEngineRunsWindowController` from Slices 1 and 2, opened from the engine
status strip). Keeping human-only memory controls inside native AppKit rather
than WebView JavaScript leaves `DeskHostProtocol` and
`apps/desk/src/features/MemoryPage.tsx` untouched and ensures web content can
never invoke memory writes.

## Where This Sits

- [PLAN.md](../../PLAN.md) stays the authority on build order. This advances
  step 5 ("Chosen memory in separate spaces") together with the engine join
  work started in [engine-join-runs.md](engine-join-runs.md).
- Pull request 1 (this plan, [engine-helper-contract-v2.md](../engine-helper-contract-v2.md),
  and [engine-helper-v2.json](../engine-helper-v2.json)) is docs-only and
  touches no code or protected paths.
- Pull request 2 changes `CODEOWNERS`-protected Mac supervisor, spawner, and
  wiring files (`LaunchRules.swift`, `ParticipantProcessSpawner.swift`,
  `EngineJoin.swift`, and `main.swift` if touched). It starts only after this
  plan merges on the owner's quoted yes and active `apps/mac` claims clear, and
  it merges only with the owner's approval on GitHub.
- No new outside hosts, network calls, or third-party dependencies are added.

## Finish Line

In **True Convo Test** only (pointing at an isolated invented `--vault`,
`--memory-db`, and hardcoded `--keys test-keychain` service
`convo-core.memory-key.test`, never the real app or real `~/.tca/memory-vault`):

1. **App to Agent:** The owner confirms a waiting proposal (or edits or forgets
   an existing memory) in True Convo Test's Memory window. An agent querying
   the engine bridge against the same test vault sees the confirmed memory — or
   sees the forgotten memory vanish — on its very next search without
   restarting the bridge.
2. **Agent to App:** An agent proposes a new memory with a verbatim quote from
   a person-authored record in the test memory database. The proposal appears
   in True Convo Test's Memory Inbox showing the exact quote, source, and date,
   waiting for Keep, Edit, or Drop.
3. **Cloud and Space Guardrails:** A newly kept memory stays `cloud: false`
   (hidden from cloud-mode search) until the owner explicitly clicks **Allow
   cloud use** in the app (and Undo reverses it cleanly via `memory.undo`). A
   memory in one business space never appears in another business space unless
   explicitly shared. A `sensitive` proposal requires explicit Save.
4. **History, Undo, and Trash:** Opening a kept memory shows its correction
   history; forgetting a memory removes it from search immediately and places
   it in 30-day Trash; Undo reverses any undoable step (`keep`, `correct`,
   `forget`, `share`, `move`, `allowCloud`), including undoing a Forget
   directly from Trash (while `restore` and `drop` are not undoable in
   `packages/memory-spaces`; re-forgetting a restored memory uses
   `memory.forget`).
5. **Real app and real vault untouched:** The real True Convo app, real
   `~/.tca/memory-vault`, real `~/.tca/memory.db`, and real Keychain service
   `convo-core.memory-key` remain completely untouched throughout the trial,
   and True Convo Test actively refuses them if entered in settings.

## In And Out

**In:**

- Contract v2 ([engine-helper-contract-v2.md](../engine-helper-contract-v2.md))
  and 48 pinned invented shared test cases
  ([engine-helper-v2.json](../engine-helper-v2.json)), leaving Contract v1 and
  `engine-helper-v1.json` untouched.
- Extending `ParticipantSupervisor/Core/LaunchRules.swift`
  (`EngineHelperCommandLineRule`),
  `ParticipantProcess/ParticipantProcessSpawner.swift`
  (`EngineHelperProcessLaunch`), and
  `EngineHelperAppWiring/EngineJoin.swift` (plus `VoiceCursorMac/main.swift` if
  touched) to accept the pinned `--contract 2` argv shape under the existing
  `NetworkBlockRule.profile`.
- Extending `EngineHelperClient`, `EngineHelperDeskControls`, and `EngineJoin`
  (True Convo Test only) with `EngineHelperVault` and `EngineHelperMemoryDb`
  settings, hardcoded `--keys test-keychain` in Test, `realpath`-based refusal
  of real `~/.tca/memory-vault` (exact path and any subdirectory prefix),
  `~/.tca/memory.db`, and `--keys keychain`, and graceful fallback so Runs
  keeps working when memory paths are unset.
- A native AppKit Memory window (`DeskEngineMemoryWindowController`) in
  `DeskWindowKit` (matching `DeskEngineRunsWindowController`, opened from the
  status strip in True Convo Test) covering Spaces, Proposal Inbox, Kept
  Memories (Correct, Forget, Pin, Share, Move, Allow-Cloud, History), Trash
  (Restore and Undo), Search, and Undo.
- Switching it on in True Convo Test only and running the owner trial.

**Out, on purpose:**

- Re-implementing `packages/memory-spaces` in Swift. The engine helper runs the
  one canonical JS rule engine.
- Adding any write, confirm, or approve memory tool to the agent-facing MCP
  bridge. Agents may only search, propose, and request.
- Exposing human-only memory actions over `DeskHostProtocol` or changing
  `apps/desk/src/features/MemoryPage.tsx`.
- Semantic/Ollama embeddings inside `engine-helper`'s `memory.search`:
  `NetworkBlockRule` enforces `(deny network*)` (which blocks loopback
  `127.0.0.1:11434`) and the helper enforces a 5-second timeout, so Desk
  `memory.search` runs synchronous keyword-only.
- Recovery-key setup or restore UI inside the helper wire (recovery-key flows
  stay on native Mac / Terminal surfaces and never cross stdio).
- Any change to the real True Convo app or automatic migration of real vaults.

## The Helper (Already Built In CONVO-CORE)

Phase A (engine slices 3.1 through 3.3) is already merged and verified in
CONVO-CORE (`080e849`, `tca/bridge/src/helper/` and `tca/bridge/src/memory/`):

- **Multi-process vault safety (3.1):** Exclusive `state.lock` lockfile with
  stale-PID detection, monotonic `vaultRevision` checked against
  `expectedRevision`, atomic temp-file + `0600` + rename writes,
  `reloadIfChanged()` before reads, `createIfMissing: false`, read-only
  `memory.db`, and `TCA_MEMORY_KEYCHAIN_SERVICE` test-keychain isolation.
- **Contract v2 mode (3.2):** Passing `--contract 2 --db <logbook> --vault
  <vaultDir> --memory-db <memoryDb> --keys <memory|test-keychain|keychain>`
  enables the 21 operations (4 Runs/core + 17 `memory.*`), while default mode
  (`--contract 1` or omitted) remains 100% Contract v1 with zero static
  dependency on memory modules. Verified on macOS: `/usr/bin/security` Keychain
  IPC works unchanged under `OPEN-CONVO`'s `NetworkBlockRule.profile`
  (`sandbox-exec` probe exits `44` on a missing test item), so no Mach lookup
  relaxation or `ClaudeNetworkBlock` parity change is needed in
  `LaunchRules.swift`.
- **Pinned v2 shared vectors (3.3):** 48 deterministic invented cases in
  `engine-helper-v2.json` pinned at SHA-256
  `771de578f5a6cc1dde69e3fe55b335f1463bc87470879b601aab27c78737bdc6`.

## The Safety Model

1. **Two strictly separate doors:**
   - **Agents' door:** The engine MCP bridge exposes only read/propose/request
     tools. Agents cannot confirm, edit, forget, restore, undo, share, move,
     allow cloud use, or modify spaces or project bindings.
   - **Human's door:** `engine-helper` Contract v2 runs over private app stdio
     spawned only by the native Mac app (`EngineJoin`) in its own process group
     under `NetworkBlockRule` (`(deny network*)`). Request payloads may never
     supply `actor`; the helper stamps `actor: "person"` internally and runs
     every mutation through `packages/memory-spaces`.
2. **Native AppKit isolation:** Because the Memory window lives in
   `DeskWindowKit` alongside `DeskEngineRunsWindowController`, human-only
   memory writes stay completely out of WebView JavaScript and out of
   `DeskHostProtocol`.
3. **Keychain custody and Test isolation:**
   - True Convo Test hardcodes `--keys test-keychain`
     (`convo-core.memory-key.test`) in `EngineJoin`, and
     `EngineHelperSettings.refusal` refuses `--keys keychain` as
     defense-in-depth.
   - `EngineHelperSettings.refusal` resolves symlinks with `realpath` and
     refuses real `~/.tca/trace.db`, real `~/.tca/memory-vault` (both exact
     match and any subdirectory prefix `mine == real || mine.hasPrefix(real +
     "/")`), and real `~/.tca/memory.db` in True Convo Test.
   - If `EngineHelperVault` or `EngineHelperMemoryDb` is unset while
     `EngineHelperLogbook` is set, Runs continues working cleanly in Contract
     v1 while the Memory entry reads "Not set up yet".
   - `engine-helper` always opens the vault with `createIfMissing: false` and
     opens `--memory-db` read-only without creating files or directories.
   - Raw Keychain material, encryption keys, recovery keys, and sealed
     embeddings never cross stdio, stderr, or logs.
4. **Concurrency and optimistic locking:** Every mutating operation carries
   `expectedRevision`. If another process changed the vault first, the helper
   refuses with `revision-conflict` without touching disk, and the window keeps
   the owner's draft text so nothing is lost.
5. **Owner-protected Mac paths:** All changes to
   `apps/mac/Sources/ParticipantSupervisor/Core/LaunchRules.swift`,
   `apps/mac/Sources/ParticipantProcess/ParticipantProcessSpawner.swift`,
   `apps/mac/Sources/EngineHelperAppWiring/EngineJoin.swift`, and
   `apps/mac/Sources/VoiceCursorMac/main.swift` (if touched) stay minimal,
   leave Claude Code's launch byte-for-byte unchanged, keep existing
   participant and v1 helper tests passing unchanged, and wait for the owner's
   GitHub approval via `.github/CODEOWNERS`.

## When It Goes Wrong

Every failure state leaves the vault untouched (zero silent resets or
overwrites) and speaks plain English in the Memory window:

1. **No connection (engine missing or test vault path unset):** The status row
   reads "Engine memory is not connected" (or "Not set up yet" when memory
   paths are unset). The rest of the app — including Runs when a test logbook
   is set — stays usable, and nothing is created at unknown paths.
2. **Interrupted (app quits, Mac sleeps, or helper crashes mid-write):** Atomic
   temp-file rename under `state.lock` ensures `state.sealed` is either the
   complete previous state or the complete new state, never half-written. If
   the helper crashes or is killed, the Memory window keeps what it last loaded
   marked as old, preserves any unsaved text the owner typed in an edit box,
   and offers one manual Retry button (no automatic restart loop). On quit or
   crash of the app, the next launch starts the helper fresh with no leftover
   process in its process group.
3. **Empty or first run (missing vault vs. initialized empty vault):**
   - When the configured test vault folder has no `store.json` yet
     (`vaultStatus: "missing"`), reads succeed with empty lists and writes
     refuse with `vault-missing`. The window shows "No memory safe at this path
     yet — initialize the test vault once before saving" and never creates a
     vault behind the owner's back.
   - When the vault is open and empty (`counts.memories == 0 && counts.inbox ==
     0`), the window shows "No memories saved yet. Proposals from your agents
     will appear here for your Keep, Edit, or Drop."
4. **Denied, locked, or stuck:**
   - **Keychain locked or test key missing (`vault-locked`):** Shows "Your
     memory safe is locked because its Mac Keychain key could not be read.
     Nothing was changed or reset." The window stays closable and offers one
     manual Retry button plus plain guidance to the recovery-key restore path.
   - **Vault damaged, symlinked, or wrong key (`vault-unreadable`):** Shows
     "Your memory safe could not be opened. Nothing was changed or reset." All
     writes stay disabled.
   - **Concurrent edit (`revision-conflict` or `vault-busy`):** Keeps the
     owner's draft text in the input box, reloads the latest list, and shows
     "Memory updated elsewhere — review the latest item and try again."
   - **Stuck (>5s timeout) or version mismatch:** Ends the helper process group
     (same as Slices 1 and 2) and shows "Engine stopped" with one manual Retry
     button, or shows the mismatched contract versions and asks nothing else.
     The owner can always close the window or quit the app cleanly.
5. **The error message:** Plain words naming what happened and what the owner
   can do next — never a raw Node stack trace, SQLite error, Keychain output,
   or file path from inside the helper.

## Pull Requests, In Order

1. **Plan, Contract v2, and pinned shared vectors (this pull request):** Adds
   `docs/plans/engine-join-memory.md`, `docs/engine-helper-contract-v2.md`,
   `docs/engine-helper-v2.json` (byte-identical to CONVO-CORE's pinned copy),
   and updates `STATUS.md`. Merges on the owner's quoted yes.
2. **Supervisor, spawner, wiring, and Swift v2 client (`CODEOWNERS`-protected;
   starts after active `apps/mac` claims clear):** Updates
   `LaunchRules.swift` (accepting the pinned `--contract 2` argv under the
   unchanged `NetworkBlockRule.profile`, keeping v1 and Claude Code unchanged),
   `ParticipantProcessSpawner.swift`, `EngineJoin.swift`, and extends
   `EngineHelperClient` and `EngineHelperDeskControls` with all 17 `memory.*`
   operations, `EngineHelperVault` / `EngineHelperMemoryDb` settings, hardcoded
   `--keys test-keychain`, `realpath` directory-prefix refusal of real vault
   and DB paths, and Swift tests passing all 48 vectors in
   `docs/engine-helper-v2.json`. Merges only with the owner's approval on
   GitHub.
3. **Native AppKit Memory window (`DeskWindowKit`):** Builds
   `DeskEngineMemoryWindowController` (opened from the status strip in True
   Convo Test) with Spaces switcher, Proposal Inbox (quote proof, Keep / Edit /
   Drop, sensitive Save), Kept Memories (Correct, Forget, Pin, Share, Move,
   Allow-Cloud + Undo, History via `memory.get`), Trash (Restore and Undo via
   `forgetOpId`), keyword Search, and Undo, backed by fake-helper unit tests
   for every happy and failure state.
4. **Switch on in True Convo Test and owner trial:** Wires the Memory button
   and window in True Convo Test only (leaving the real app unchanged), runs
   every check in "Owner Trial Outline" below, records the results in
   `docs/plans/`, and marks this plan Built.

## Proofs

- Unit and multi-process vault tests in CONVO-CORE (Slices 3.1 through 3.3,
  already passing).
- All 20 Contract v1 vectors (`engine-helper-v1.json`) unchanged and passing,
  plus all 48 Contract v2 vectors (`engine-helper-v2.json`, SHA-256 pinned)
  passing identically in CONVO-CORE (Node) and OPEN-CONVO (Swift).
- Existing participant tests and kill proof passing unchanged after the
  supervisor/spawner extension in PR 2, plus unit tests proving `realpath`
  refusal of real `~/.tca/memory-vault` (exact and subdirectory), real
  `~/.tca/memory.db`, and `--keys keychain` in True Convo Test.
- Native AppKit Memory window unit tests covering every failure state in "When
  It Goes Wrong" (draft preserved on `revision-conflict`, `vault-missing`,
  `vault-locked`, `vault-unreadable`, crash + manual Retry, 5s timeout).
- The owner trial below.

## Owner Trial Outline

In True Convo Test, pointing at an isolated invented test vault, test memory
database, and `--keys test-keychain` (`convo-core.memory-key.test`):

1. **App to Agent:** Confirm a waiting proposal in True Convo Test's Memory
   Inbox, edit it, then forget it; after each step, an agent query against the
   same test vault reflects the change on its very next search without
   restarting the bridge.
2. **Agent to App:** Have an agent propose a new memory with a verbatim quote
   from a person-authored record in the test database; refresh the Memory Inbox
   and verify the exact quote, source, and date appear for Keep, Edit, or Drop.
3. **Cloud, Space, and Sensitive guardrails:** Confirm a regular proposal and
   verify it stays `cloud: false` until **Allow cloud use** is clicked, and
   that Undo reverses cloud permission; confirm a memory in one business space
   never appears in another until shared; attempt to keep a `sensitive`
   proposal and verify explicit Save is required.
4. **History, Undo, and Trash:** Open a corrected memory and confirm its
   history shows previous text; forget a memory and verify it moves to 30-day
   Trash with days remaining; undo a Forget directly from Trash; restore
   another trashed memory and confirm re-forgetting works.
5. **No connection and real-vault refusal:**
   - Leave `EngineHelperVault` or `EngineHelperMemoryDb` unset while
     `EngineHelperLogbook` is set (and also test a wrong helper path): verify
     Memory shows "Not set up yet" (or "Engine memory is not connected"),
     Runs keeps working cleanly when a test logbook is set, and nothing is
     created at unknown paths.
   - Enter real `~/.tca/memory-vault`, a subfolder inside it, or real
     `~/.tca/memory.db` in Test settings and verify True Convo Test refuses to
     start the helper against them and leaves them untouched.
6. **Missing vault and empty vault:** Point at an empty folder (no `store.json`
   yet) and verify reads show the plain "initialize the test vault once"
   message and create no files; point at an initialized empty vault and verify
   the empty-state message appears.
7. **Locked or damaged vault:** Remove/lock the test Keychain key (or point at
   a damaged test vault copy) and verify the plain locked/unreadable message
   appears, writes are disabled, nothing is reset, and the window closes
   cleanly.
8. **Concurrent edit (`revision-conflict`):** Start typing an edit in the
   Memory window, update the test vault from another process, save in the
   window, and verify the typed draft stays in the box alongside the plain
   "Memory updated elsewhere" message.
9. **Crash, stuck helper, and quit:** Start typing an unsaved edit and kill
   the helper: verify the old list stays marked old, the typed draft remains
   in the edit box, and one manual Retry button recovers cleanly. Hang the
   helper (`--test-stop-answering`) and verify it stops after 5 seconds with
   no process left. Quit from the menu and with Command-Q and verify Activity
   Monitor shows no helper left.
10. **Version mismatch:** Point True Convo Test at a mismatched-contract
    helper and verify the window shows the mismatched contract versions, asks
    nothing else, and closes cleanly.
11. **Clean wording and real app untouched:** Confirm no error screen shows a
    raw stack trace, SQLite error, or Keychain output, and confirm the real
    True Convo app and real `~/.tca/memory-vault` are completely unchanged.

— Antigravity, CONVO-CORE project, thread "261205 SLICE 3"
