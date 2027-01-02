# Status

Updated November 2, 2026. The short version of where the build is. The full
plan is in [PLAN.md](PLAN.md).

## Now

**Step 2: Protected storage on the Mac.** Scope:
[docs/plans/step-2-protected-storage.md](docs/plans/step-2-protected-storage.md).

| Part | State |
| --- | --- |
| PR 1: Keychain key for the Desk store | Merged (#17) |
| PR 2 and 2b: Desk store encrypted, reopens after restart | Merged (#18, #20) |
| PR 3 and 3b: Recovery key and its screens | Merged (#23, #25, #29) |
| PR 4: Dictation words and word fixes sealed on disk | Merged (#30) |
| PR 4b: Dictation archive key under the same recovery key | Merged (#32) |
| PR 4c: Kept recordings sealed | Merged (#34, #35) |
| PR 5: Scripted kill-and-reopen proof | Merged (#36) |
| PR 5: Owner's trial in True Convo Test ([checklist](docs/plans/step-2-owner-trial.md)) | First run October 31: the Desk passed all five checks and dictations are sealed on disk; Archive History was blocked by a bug. F1 to F3 fixed (#270) and passed the November 5 re-check, but every dictation's text in Archive History is empty (F13), and dictation into the Desk's chat box doesn't work (F14) |

Until the owner's trial passes, the installed Desk is for invented data only.

**Step 3: One real conversation, local first.** Started October 15 with
invented chats only, while the step 2 trial is pending. Scope:
[docs/plans/step-3-local-conversation.md](docs/plans/step-3-local-conversation.md).

| Part | State |
| --- | --- |
| PR 1: Scope | Merged (#37) |
| PR 2: Contract revision 4 and the page codec | Merged (#38) |
| PR 3a: Ollama client, chat runs and alias binding (inactive) | Merged (#42) |
| PR 3b: Local models in availability, preparation and storage (inactive) | Merged (#48) |
| PR 3c: Local start, alias lifecycle, lock and quit (inactive) | Merged (#50) |
| PR 4a: Desk wiring: local model picker, context, reply, Stop, Retry (nothing turned on) | Merged (#54) |
| PR 4b: Turn on the local route in the Mac app (True Convo Test only), default `qwen3:8b` | Merged (#61) |
| PR 4c: Fake-Ollama host cases in the shared local vectors (26 cases, both sides) | Merged (#62) |
| PR 5: Scripted kill-mid-reply proof | Merged (#65) |
| PR 5: Owner's trial in True Convo Test ([checklist](docs/plans/step-3-owner-trial.md)) | Check 8 (quit mid-reply) passed November 5 with the F11 fix (#270), from the menu and with Command-Q; one run quitting with `osascript` left. Follow-ups: F12 and F15 wording, F16 (should Retry send at once? the owner's call) |
| Trial fixes (Stop, Ollama notice) | Merged (#76) |

**Next build: the Claude Code adapter** (right after step 3; invented
chats only). Scope:
[docs/plans/claude-code-adapter.md](docs/plans/claude-code-adapter.md).

| Part | State |
| --- | --- |
| PR 1: Scope | Merged (#75) |
| PR 2: Contract revision 5 and the page codec (invented chats only; started on the owner's yes, October 28) | Merged (#181) |
| PR 3a: Close the contract's pre-activation items (stale replies without a lane, the combined renderer proof, the shared handle rule, the nine page cases; inactive) | Merged (#188) |
| PR 3b: Availability for real: the sign-in check with its network blocked by macOS, Pro and Max only (the owner's D1 choice, October 29; inactive). It reads the plan's code, not its name; Ultra (Max 20x renamed on October 30) reports `max` and passes, and an `ultra` code stays check-failed until a newer pinned Claude Code is re-read (#212). It relies on macOS's deprecated `sandbox-exec`: if an update removes it, Claude reads as unavailable (`check-failed`, `network-block`), not as a bug. Retest the denied services on each major macOS release before relying on the block there | Merged (#195) |
| PR 3c: Context and launch: Claude runs take earlier turns (a local model's or Claude's) in the contract's fixed stdin layout, checked against the first-trial bound and resolved again at start; the app's lane pins Claude to Sonnet 5.5, the owner's choice of October 29; still never available, and the app's launcher still refuses | Merged (#196) |
| PR 3d: The approval state (`host-not-approved`): the owner's approval of Anthropic, saved in the protected store, revocable, read by section 17's owner just before `overflow-unverified`; the Claude vectors file's eight page-level cases run in Swift through the coordinator. Still inactive: nothing in the app builds the owner, and there is no approval screen yet (PR 4a) | Merged (#200) |
| PR 3e: The fake-CLI host cases in the Claude vectors file, in section 19's seeded form, run by the Swift harness; split from 3d to keep each review small. Must pass before PR 4b | Merged (#203) |
| PR 4a: Desk wiring on the page: the Claude entry named "Claude · <model> · Anthropic (not on this Mac)" (built, but still left out of the picker until PR 4b, per the October 16 decision), the line above the message box "Sends this message and N earlier turns to Anthropic" (local turns counted), earlier turns sent by run id within the 4,096-byte trial limit, and Retry for Claude replies. Nothing turned on | Merged (#205) |
| PR 4a-native: the Mac app's "Approve Anthropic once" screen, its approval shown apart from "local checks passed", and the consent proof (no spawn without both gates); split from 4a to keep each review small. Nothing turned on: the window shows the screen only when given it, and the app gives it nothing before PR 4b | Merged (#207) |
| PR 3b follow-up: the plan rename (Ultra reports `max` and passes; an `ultra` code fails closed), with a test for each name | Merged (#212) |
| PR 4-proof: the fake-CLI kill proof. A test copy of the app, wired as PR 4b will wire it (the real owner, coordinator, store, launcher and supervisor, with a fake Claude Code), is killed at four exact points mid-reply: no process is left, the next launch keeps exactly the saved text, sends nothing again, asks for a new paid-usage confirmation, and Retry makes exactly one new run; a graceful quit records `stopped`; and a start with either consent gate closed (not approved, not confirmed, approval withdrawn, confirmation ended) spawns nothing. The app itself still refuses every Claude launch | Merged (#223) |
| PR 4b: Turn it on in True Convo Test (the real app gets nothing). Claude joins the picker; the Desk window gets the "Approve Anthropic once" and paid-usage screens; the lane gets section 17's owner, the open store's approval, the end observers (lock, sleep, logout) from launch, and the 4,096-byte first-trial limit. Until Claude Code's start values (section 16) are recorded, none of it switches on: Claude stays out of the picker and nothing can be sent. To try: picking Claude in a conversation that had local-model turns sends those earlier turns to Anthropic too; the line above the message box says how many | Merged (#228) |
| PR 4b switch-on: Claude Code's start values recorded on the owner's Mac (network blocked) and pinned, so Claude joins True Convo Test's picker. The one plugin it reports, the built-in `agents-md`, was shown to load no `AGENTS.md` under the app's flags; any other start value still stops the run. Plan and contract revised on the owner's yes (November 2). Nothing is sent until he approves Anthropic and confirms paid usage is off, and the real app gets nothing | Merged (#259) |
| PR 5: The live check and your trial ([checklist](docs/plans/claude-code-owner-trial.md)): two tests to build first (Stop during a blocked save, and the real quit path; both in review), then one watched live session of three runs on invented text, then your eight checks | Checklist merged (#273); both tests merged (#274). Live session November 5: step 0 passed (no canary reached a request); runs 1 to 3 ran, but the watch recorded nothing, so they're redone. The check refused the owner's model-menu settings (fix in review) November 9: the first complete attempt did not pass, and an offline follow-up found another Claude session could add text to a run on 2.1.283. Re-pinned to 2.1.319 with the owner's yes (the adapter plan's November 9 revision). Part 2 runs again; Claude stays out of daily use until it passes. |

## Done

- **Step 1: One app (Desk, dictation, HUD).** Built: the pill and the Desk
  switch with the pill's Desk button or a double tap of Right Option. The
  owner recalls trying it in True Convo Test (noted October 14). It has not
  replaced the real True Convo app; that waits for step 2's PR 5.
- **Brought over from True Convo:** clarity library, Desk, Mac app,
  Desk-to-Mac specs, Ember brand, load alarm, four module concept notes.
- **Design notes written:** agent profiles and adapters, Convo Engine, Site
  Engine, Visibility Agent, capabilities and primitives, Sage, durable agents,
  portable capability layer, agents speak for themselves, Atlas wiki and
  status lines on Canvas.

## Next

- The Claude Code adapter (started; see Now).
- Then a thin Canvas/Atlas/Navigator knowledge view.
  - **Cloudwork Canvas & Cloudwork Atlas (neutral scene contract and viewers):** Plan merged (#366, December 10, 2026; [docs/plans/cloudwork-canvas-atlas-scene.md](docs/plans/cloudwork-canvas-atlas-scene.md)) with owner choices D1–D4. PR 1 merged (#372: `CanvasScene`, `AtlasScene`, `packages/atlas-index` `extractAtlasGraph`). PR 2 (in review): replaces the SVG Canvas surface with a lazy-loaded `@xyflow/react` adapter (`ReactFlowCanvas` chunk ~87.6 kB gzip JS / ~2.8 kB gzip CSS, 0 KB added to Nexus Composer initial load), preserves all 4 shapes/locks/CAS/keyboard/fullscreen guarantees, adds `nodrag`/`nopan` clickable actions, emits MIT/ISC/BSD license notices in `dist/licenses/`, and updates `.github/risk-allowlist.json` (waiting on owner approval).
- Engine join, slices 1 and 2: built. True Convo Test starts the engine's
  read-only helper, shows the "Engine:" line and the read-only Runs screen
  (#335, #337, #343, #344, #345); the real app is unchanged. The owner's
  trial passed on December 3 and 5
  ([results](docs/plans/engine-join-owner-trial.md)). Plan:
  [docs/plans/engine-join-runs.md](docs/plans/engine-join-runs.md).
- Engine join, slice 3 (one shared memory): built. True Convo Test starts the
  Contract v2 engine helper against an isolated invented test safe and opens the
  native AppKit Memory window (#353, #354, #355, #358, #359; engine slices 3.1
  to 3.3 are merged in CONVO-CORE); the real app is unchanged. The owner's trial
  passed all 11 checks on December 6 and 7, 2026
  ([results](docs/plans/engine-join-memory-owner-trial.md)). Plan:
  [docs/plans/engine-join-memory.md](docs/plans/engine-join-memory.md),
  contract: [docs/engine-helper-contract-v2.md](docs/engine-helper-contract-v2.md).
- Engine join, slice 4 (one front door — fenced agents and unified Decision
  Inbox): built in True Convo Test only (the real app is unchanged). Engine
  phases A1 to A6 are merged in CONVO-CORE (`e3ab6b6`); app-side PRs 1 to 4
  are wired (#361 plan, Contract v3, 64 pinned shared vectors and 4 Seatbelt
  SBPL parity vectors; #362 Contract v3 Swift client and isolated settings
  guards; #363 native AppKit Decision Inbox and Fence Inspector; #364
  consolidated `CODEOWNERS` supervisor, Swift SBPL verifier, Mach-O Homebrew
  dylib resolver, dead-PID/PGID crash recovery, spend gate, and `EngineJoin`
  wiring; PR 4 switches on the native **Decisions…** button and live Decision
  Inbox bridge in True Convo Test only). Waiting on the owner's trial against
  an isolated invented workspace and local mock vendor server. Plan:
  [docs/plans/engine-join-fence.md](docs/plans/engine-join-fence.md),
  contract: [docs/engine-helper-contract-v3.md](docs/engine-helper-contract-v3.md).
- Engine join, slice 5 (one set of meeting rooms — Desk sessions and engine
  rooms become one): wired in True Convo Test only (the real app is unchanged).
  Engine phases A1 to A3 (AES-256-GCM `TCROOM1\n` encrypted room store, pure
  headless `RoomTurnPlanner`, cumulative Contract v4 `rooms.*` operations with
  Seatbelt `--rooms-dir` protection, and 50 pinned shared vectors) are built,
  independently verified, and merged in CONVO-CORE (`1208caf`); app-side PRs
  1–3 are merged (#375 plan, Contract v4, and 50 pinned shared vectors; #378
  Contract v4 Swift client and isolated settings guards; #379 supervisor
  wiring, `RoomTurnCoordinator`, `LocalOllamaRoomDriver`, and D3 WebView
  boundary; #381 native AppKit Room Manager and Desk multi-seat room UI), and
  PR 4 switches on the native **Rooms** button and Desk **Rooms** tab in True
  Convo Test only. All 8 automated live-helper trial checks passed
  ([trial results](docs/plans/engine-join-rooms-owner-trial.md)); waiting on
  the owner's interactive trial sign-off. Plan:
  [docs/plans/engine-join-rooms.md](docs/plans/engine-join-rooms.md),
  contract: [docs/engine-helper-contract-v4.md](docs/engine-helper-contract-v4.md).
4. Clarity tools in the conversation ("Wait—what?" on a local model).
5. Chosen memory in separate spaces.

## Beside The Main Build

**Front porch API** (public, read-only answers about True Convo for Meta's
connector programs), built by Claude. Plan:
[docs/plans/front-porch-api.md](docs/plans/front-porch-api.md) (#238).
PR 1 (#239, merged): the service, its content, OpenAPI and MCP, with tests.
PR 2 (#246, merged): the owner-approved deploy workflow, the OWASP ZAP API
scan in CI and for staging, and OpenAPI 3.1 validation. Deployed to
Cloudflare November 2, 2026; the staging scan passed and `workers.dev` is off
again, so it has no public address yet. PR 3, in review: the API docs page
(trueconvo.com/api.html) and the privacy policy's API section. Not live: next
come attaching api.trueconvo.com, the path-only rate limit, and the owner's
OK to go live.

**Capability contract, cap and media** (Creator, standalone parts 1 to 3).
Plan:
[docs/plans/media-generation-capability.md](docs/plans/media-generation-capability.md)
(#256). Part 1, merged (#258): the `capability.json` contract and validator
in `packages/capabilities`. Part 2, built and in review (#269): the signed
cap and ledger (GrokBot team C). Next: part 3, `make_media`.

**Site Engine, standalone first slice**, built by an outside builder (GrokBot
builds, Codex reviews). Plan:
[docs/plans/site-engine-standalone.md](docs/plans/site-engine-standalone.md).
Merged (#55, fixes #60 and #64).

**Household lists engine** (Family and Home), built by Codex alongside Site
Engine; P2 follow-up implements the October 17 plan and purge guard; the fixes merged as #71 on October 21. Plan:
[docs/plans/household-lists-engine.md](docs/plans/household-lists-engine.md).
First real use after step 5, synced through iCloud with the owner's approval.

**Habit grid engine** (Personal), merged as #74 on October 21.
Plan: [docs/plans/habit-grid-engine.md](docs/plans/habit-grid-engine.md).

**Annotation rounds checker** (Code), GrokBot (team A) builds, Codex reviews; plan approved (`docs/plans/annotation-rounds.md`); built and merged in #111 (Oct 23).

**Site Engine: what will change** (Business), GrokBot (team B) builds, Codex reviews; merged as #119 on October 23.

**Visibility report** (Business), GrokBot (team C) builds, Codex reviews; plan approved (`docs/plans/visibility-report.md`); built and merged in #112 (Oct 25).

**Sync core** (Personal; first slice of the iPhone and sync line, owner
decision October 22): GrokBot team B builds it as its next module, Codex
reviews. Plan approved (merged as #127 on October 24):
[docs/plans/sync-core.md](docs/plans/sync-core.md). Built and merged as #139 on November 1.

**Email actions preview** (Personal, right after launch), Codex builds through the local Codex CLI, GrokBot or a fresh Claude reviews; plan merged in #138; built through the Codex CLI job (#142) and merged in #144 (Oct 25) (`packages/email-actions/`, `docs/plans/email-actions-preview.md`).

**Tasks and reminders engine** (Personal, day one), GrokBot team A builds, Codex reviews; plan merged in #138; built (issue #141) and merged as #146 (Oct 29) (`packages/tasks/`, `docs/plans/tasks-engine.md`).

**Today agenda** (Personal, day one), GrokBot team C builds, Codex reviews; plan merged in #138; built and merged in #147 (Oct 28) (`packages/today-agenda/`, `docs/plans/today-agenda.md`).

**Email sorting engine** (Personal, launch set), Claude builds (the owner's choice on October 24, in place of Codex), GrokBot or a fresh Claude reviews; plan `docs/plans/email-sorting-engine.md`; merged as #128 on October 24 (`packages/email-sorting/`).

**Calendar merge engine** (Personal, launch set), Claude builds (the owner's choice on October 24, in place of Codex), GrokBot or a fresh Claude reviews; plan approved (`docs/plans/calendar-merge-engine.md`); merged as #130 on October 30 (`packages/calendar-merge/`).

**Calendar through the Mac** (Personal; first slice of the connections layer), Claude builds, GrokBot or a fresh Claude reviews; plan approved October 30 (`docs/plans/calendar-through-the-mac.md`). Reads the Mac's calendars, Google ones included, through Apple's calendar framework, read only.

| Part | State |
| --- | --- |
| PR 1: Calendar reader (calendar access on macOS 13 and 14, read only, the same meeting shown once), fake-store tests, wiring | Merged (#209) |
| PR 2: Desk calendar views (month, week, day), the calendar picker saved in the protected store, the refused-access notice, bridge messages, Today adapter | Next |
| PR 3: Open in Google Maps, travel time (off by default), clash marks | Later |
| PR 4: Owner's trial | Later |

**Setup check engine** (Personal; first slice of the first-run guide), GrokBot team A builds, Codex reviews; plan approved October 30 (`docs/plans/setup-check-engine.md`); build started November 1 (#219).

**Capture inbox engine** (Personal; first slice of the iPhone capture app), GrokBot team C builds (moved from team B by the owner on November 1), Codex reviews; plan approved October 30 (`docs/plans/capture-inbox-engine.md`); build started November 1 (#221).

**Cloudwork Rail Map** (Desk, Cloudwork Nexus), Claude builds; a fifth Nexus view showing this repository's branches, commits and pull requests from a saved snapshot (`apps/desk/scripts/rail-map-snapshot.mjs`); merged October 24 (#132).

**PR history spreadsheet** (all work; owner asked October 29), Claude builds; one row per pull request (builder, dates, areas, Codex rounds and findings, outside review), rebuilt each morning by `.github/workflows/pr-history.yml` onto its own branch, `pr-history-data`, never `main`. The owner's Google Sheet reads its CSV with `IMPORTDATA`; the JSON copy shares the Rail Map's pull fields for Canvas and Atlas. Merged November 1 (#185).

**Status feed** (all work; the Rail Map's Pending view and a plain board), Claude builds, GrokBot or a fresh Claude reviews; plan approved (#285, Nov 4) with the owner's four answers written in (`docs/plans/status-feed.md`); not built yet: one state per open pull request (Blocked, Returned, Needs You, Under Way, Checked, Unknown), computed in code from GitHub's own data onto its own branch, `status-feed-data`, then shown as a Pending tab on the Rail Map and as text for the phone inside #114. Nothing from the creator's "mission control" is installed or copied.

**Skin check** (Personal, new Health module), Claude builds, GrokBot or a fresh Claude reviews; plan approved (`docs/plans/skin-check.md`). Slice 1, the standalone engine in `packages/skin-check/`, is built; the iPhone source joins the iPhone app on the parallel sync line, and the Desk view follows.

**Time mirror** (Personal, the observability layer's first slice; owner asked October 29 to start it ahead of the core order), Codex team A builds the library and then a Claude building session the Mac command (owner's pick, November 1), GrokBot or a fresh Claude reviews; plan approved by the owner on October 29 (`docs/plans/time-mirror.md`): RescueTime daily totals drawn as habit-grid heat maps on the Mac, nothing new leaving the device.

**Prime agent routing engine** (Personal, step 2 of the prime agent plan), Codex team B builds, GrokBot or a fresh Claude reviews; plan approved by the owner on November 1 (`docs/plans/prime-agent-routing.md`): the wait-for-a-yes and hand-off rules as a standalone package in `packages/prime-routing/`, with no model calls, network or storage. Build issue open.

**Atlas index engine** (Personal, the Atlas wiki's index rebuild and link checker), GrokBot team A builds, Codex reviews and the coordinator checks it against the plan; plan approved by the owner on November 2 (`docs/plans/atlas-index-engine.md`): rebuilds a notes folder's index and map and lists broken links, orphans, duplicates and conflicts, as a standalone package in `packages/atlas-index/`, dry run by default. Build issue to open.

**Revisit reminders engine** (Personal, "revisit when" reminders), GrokBot team B builds, Codex reviews and the coordinator checks it against the plan; plan approved by the owner on November 2 (`docs/plans/revisit-reminders-engine.md`): list, add, snooze and finish dated reminders on saved items, as a standalone package in `packages/revisit-reminders/`, with no clock reads, network or writes (the command only reads the file it is given). Build issue to open.

**Family wall board page** (Family, the homemade family wall display), GrokBot team B builds, Codex reviews and the coordinator checks it against the plan; plan approved by the owner on November 3 (`docs/plans/family-wall-board.md`); build issue to open: one self-contained page for a wall screen from each family member's day and the shared lists, as a standalone package in `packages/wall-board/`, with no network, scripts or clock.

**Time mirror slice 2: ActivityWatch** (Personal), Codex team A builds, GrokBot or a fresh Claude reviews; plan approved by the owner on November 3 (`docs/plans/time-mirror-activitywatch.md`); build issue to open: turns the mirror's input into a documented activity source interface (the owner's native-slot rule, November 3), with RescueTime as his default source and ActivityWatch on the Mac (loopback only, never window titles or URLs) as the second, in `packages/time-mirror/`.

**Approval ledger** (Personal, prime agent step 3's first piece), Codex team B builds, GrokBot or a fresh Claude reviews; plan approved by the owner on November 3 (`docs/plans/approval-ledger.md`); build issue to open: the host's hash-chained record of each yes, claimed exactly once before an action starts, as a standalone package in `packages/approval-ledger/`.

**Notes checklist import** (Family and Home, day-one checklists), GrokBot team A builds, Codex reviews and the coordinator checks it against the plan; plan approved by the owner on November 3 (`docs/plans/notes-checklist-import.md`); build issue to open: turns a checklist copied out of Apple Notes as plain text into a household list file, as a standalone package in `packages/notes-import/`, with no network, clock or guessing.

**Recall import** (Personal, the owner's Recall knowledge base into the Atlas wiki), Codex team A builds, GrokBot or a fresh Claude reviews; plan approved November 5, built and merged November 5 (#299); owner trial next (`docs/plans/recall-import.md`): reads Recall's unzipped Markdown export into Atlas source notes behind a documented knowledge source slot (the owner's native-slot rule), as a standalone package in `packages/recall-import/`, with no network, AI or account access.

**Memory spaces engine** (Personal, the rules of PLAN.md step 5), Codex team B builds, GrokBot or a fresh Claude reviews; plan approved November 5, built and merged November 5 (#300); owner trial next (`docs/plans/memory-spaces-engine.md`): propose, keep, correct, forget (30-day Trash) and Undo in separate spaces, only by the person, as a standalone package in `packages/memory-spaces/`, with a sample-only driver and no storage, app or AI.

**Memory recall** (Personal, the read side of PLAN.md step 5), Codex team B builds, GrokBot or a fresh Claude reviews; plan proposed November 5, waiting on the owner's yes (`docs/plans/memory-recall.md`): picks the few kept memories that match one message, through the memory spaces engine's own read, flags old facts to recheck and any memory that claims an approval, and fits them into a hand-off brief, as a standalone package in `packages/memory-recall/` with no storage, network or AI.

**Atlas link repair** (Personal, the Atlas wiki), GrokBot team A builds, Codex reviews and the coordinator checks it against the plan; plan approved November 5, built and merged November 5 (#302); owner trial next (`docs/plans/atlas-link-repair.md`): repairs links broken by a note moved to another folder (or a letter-case change) when exactly one note still carries the name, lists every other broken link for the owner, dry run by default, as a standalone package in `packages/atlas-links/`.

**Atlas search** (Personal, the Atlas wiki), GrokBot team A builds, Codex reviews and the coordinator checks it against the plan; plan proposed November 5, waiting on the owner's yes (`docs/plans/atlas-search.md`): finds notes by the words they contain, best first, with the line that matched and quoted phrases, using plain BM25 and atlas-index's folder-reading rules; read-only, as a standalone package in `packages/atlas-search/`, with no network, AI or saved index.

**Atlas related notes** (Personal, the Atlas wiki; PLAN.md step 7, "Related"), Codex team A builds, GrokBot or a fresh Claude reviews; plan proposed November 5, waiting on the owner's yes (`docs/plans/atlas-related.md`): given one note, lists the other notes that share the most unusual words with it, best first, with the words they share, using plain word weights and atlas-index's folder-reading rules; read-only, as a standalone package in `packages/atlas-related/`, with no network, AI or saved index.

**Creator proof kit** (Creators, the first public-facing project's first slice), GrokBot team B builds, Codex reviews and the coordinator checks it against the plan; plan approved November 5, built from issue #295 and merged November 5 (#301); owner trial next (`docs/plans/creator-proof-kit.md`): a hash-chained local ledger of a creator's original posts, a filled-in report pack for stolen videos, impersonation and fake fundraisers, and a self-contained "real links" page for fans; nothing is fetched, sent or published.

**Creator warning kit** (Creators, slice 2 of the creator protection work), GrokBot team B builds, Codex reviews and the coordinator checks it against the plan; plan proposed November 5, waiting on the owner's yes (`docs/plans/creator-warning-kit.md`): turns the creator's confirmed links into a calm bio line, caption footer, pinned comment and impostor post, checked so they name only the real links and never ask fans to message for money; nothing is posted.

**Public website (trueconvo.com)**, Claude builds, Codex reviews; a home page (with two Desk preview screenshots) and a plain-language privacy policy in `site/`, published by `.github/workflows/pages.yml` from `main` (#153, October 25). For Meta's developer early-access application and regular visitors. The owner turned on Pages and set the custom domain, and the site is published at trueconvo.com (latest deploy October 26).

**Security** (all work; owner asked October 28): plan
[docs/plans/security.md](docs/plans/security.md), in progress.
Baseline in #166: the Desk's Vite patched, Dependabot, `SECURITY.md`, and the
triage judge closed to outside pull requests. The rest of the baseline
(GitHub Actions pinned to commit hashes, `npm audit` in `tests` with an
accepted-risks list, and a guard test that keeps `pull_request_target`
workflows on the default branch) is in its own pull request. The weekly sweep runs Mondays
at 6:37 AM as a scheduled task, like the PR keeper (owner decision,
November 1), and keeps its "Security" comment on issue #52. A security
checklist on every review, controls tied to triggers (sync core first), and
a weekly feed of lessons from followed senders follow.

**Followed sources** (Personal; owner asked October 29), Claude builds, GrokBot or a fresh Claude reviews: plan
[docs/plans/followed-sources.md](docs/plans/followed-sources.md), approved by the owner October 29. True Convo's own version of the
security feed: follow a sender, a links list or videos, get drafted lessons and ideas, and keep only what the
owner picks. Slice 1, the standalone engine in `packages/followed-sources/`, is built; real sources and the
Desk "Followed" view each need a plan revision.

**Desk message actions** (Desk; owner asked November 1), Claude builds, GrokBot or a fresh Claude reviews: plan
[docs/plans/desk-message-actions.md](docs/plans/desk-message-actions.md), approved by the owner November 1; PR 2 (action row, Copy, ratings, reactions) merged (#224); PR 3 (Reply) merged (#245); PR 4 (side chat, opens in place) merged (#247); PR 5 (the full emoji set, added on his ask) merged (#248); his trial in True Convo Test is next. Copy,
thumbs up and down, reactions, reply with a quote, a side chat and any standard emoji on each message; ratings and reactions stay on the Mac. Next: [docs/plans/desk-shared-reactions.md](docs/plans/desk-shared-reactions.md), approved November 2 (#249): agents see his reactions, with a per-chat switch, and react back. PR 2 (the switch and the reactions note) merged (#250); PR 3 (agents react back) in review; his trial in True Convo Test after that.

**Desk opens on a blank session** (Desk; owner asked November 2), Claude builds, GrokBot or a fresh Claude reviews; no plan (a small screen change he asked to build directly). A newly opened Desk shows the session list (unless he has chosen to hide it) and a fresh blank session in the middle; the session is saved, and gets its row, only when he starts typing. The Nexus view names sit in one compact row, and the details rail starts closed when a new tab opens, so the chat has the room (after that it stays as he leaves it). Known gap: Mac dictation needs a saved session to aim at, so on a blank session it works once the first word is typed; the box says so. Letting dictation start a session needs a change in the Mac app and is a follow-up. In review.

**Syntactic Index** (Personal / Continuity), Antigravity builds, Codex and fresh Claude review: Plan 1 ([docs/plans/syntactic-index-engine.md](docs/plans/syntactic-index-engine.md), #370) and engine (`packages/syntactic-index/`, #371) merged. Plan 2 ([docs/plans/desk-syntactic-index-ui.md](docs/plans/desk-syntactic-index-ui.md), #374) merged; PR 2 (browser-safe `TextEncoder` engine update, exact-file Vite allow, `package_app.sh` dirty check, Desk `syntacticIndex`/`syntacticIndexDrafts` state, and Continuity Syntactic Index viewer) in progress.

**Merge gate**: pull requests merge themselves once tests pass and Codex's
review is clean; protected paths still need the owner. Plan:
[docs/plans/merge-gate.md](docs/plans/merge-gate.md). Switched on for `main`
October 20 after the scratch-branch tests passed. The bot account
(`cloudwork-bot`) exists, and since October 23 every agent works as it, apart
from Codex's GitHub app and the Actions workflows (AGENTS.md "Accounts And
Provenance"). Codex reviews pull requests by
itself, the bot's included (first seen on #120); nobody asks for reviews from
the owner's account.
November 10 ([GitHub app switch](docs/plans/github-app-switch.md), Build
Order step 2, in review): the gate, the rules and the scheduled tasks trust
the agents' app, `cloudwork-agents[bot]`, next to `cloudwork-bot`, and the
tasks' account check accepts the app's token. The push gate is step 3.
November 15: the push gate's code pull request is open (Build Order step 3
of the app switch); the attended trial comes after it merges.
October 20 fix (OC-261020-gate-package-tests): `tests` now also runs
`npm test` for every other folder in `packages/` that a pull request changes
(Site Engine, household lists, and new ones such as the habit grid), found
by folder so new packages are covered automatically.
October 21 (OC-261021-owner-accepts-findings): the owner can accept the
remaining Codex findings on one exact head commit: post a comment containing
only this line, `owner-accepts-findings <full head sha>`. Any other text in
the comment makes it not count. It satisfies only `codex-approved`.
October 29 (risk review, [docs/plans/risk-review.md](docs/plans/risk-review.md)):
`codex-approved` also holds a pull request that adds an outside host, a
dependency, a Mac permission or a key name until the owner approves it
(`.github/risk-allowlist.json` lists what he has already accepted), and every
independent review ends with the privacy and security checklist. Code pull
request merged October 29 (#180); Built once the first real hold and checklist have run.

**Building faster** (more outside modules, parallel lanes, a dogfooding
cadence): approved by the owner October 21. The limit of three outside
modules merged with the plan and was raised to five on October 23 (GrokBot's
teams plus Codex as a builder); each module plan above and the other
changes follow in their own pull requests. Plan:
[docs/plans/scale-up.md](docs/plans/scale-up.md).

## Owner Decisions

Moved to [docs/decisions.md](docs/decisions.md), which only the owner
approves.

## Keeping This File Current

A pull request that changes the step or a part's state updates this file
itself. One that records an owner decision updates
[docs/decisions.md](docs/decisions.md) instead. Keep it under a
page; history belongs in PLAN.md.
