# Nexus Navigator: Sidebar Organization Controls

Status: Merged plan (December 6, 2026, PR #348), revised December 6, 2026 with owner choice D8 (delineate Nexus Navigator left sidebar from Nexus Composer center default home / Session View while keeping stored `nexusView: 'navigator'` legacy-safe); code stages not yet started.

Builder: a Desk building session, starting only once the build reaches PLAN.md step 7 (or a separate owner-approved revision of PLAN.md moves sidebar organization earlier), active `apps/desk` and `apps/mac` claims clear, and `main` is current. Reviewers: Codex on every push, plus an independent review (GrokBot, or a fresh Claude review standing in), and a coordinator check against this plan. Finish line: under "Finish Line" below.

## In Plain Words

Today the left sidebar in the Desk (`apps/desk/src/features/Navigation.tsx`, the session tree for Nexus Navigator) shows user-created folders and ungrouped sessions in one fixed order. As conversations grow, finding what needs attention, separating active threads from finished ones, or scanning by model or recency takes too much scrolling.

This plan adds one compact **Organize** button (a sliders icon beside the `+` create-folder button in the `SESSIONS` heading) that opens a cascading flyout menu. From that menu, the owner can group, sort, filter, customize row subtitles and decorations, toggle auto-pinning, switch to archived conversations, and mark conversations as read, without changing the underlying folder records or Cloudwork Canvas layout.

## Where This Sits

- [PLAN.md](../../PLAN.md) stays the authority on build order. Navigator search and sorting sits at step 7, and this plan does not alter `PLAN.md`: PR 2 (Stage 1) is gated on reaching step 7 unless the owner first approves a separate `PLAN.md` revision moving sidebar controls earlier. Splitting the build into three small, independent stages keeps Stage 1 and Stage 2 clear of `apps/mac`, shared native fixtures, and in-flight engine-join and first-run work.
- Follows [docs/foundations.md](../foundations.md): view changes never widen permissions or move data between spaces (principles 9 and 15), session identities and provenance remain unchanged (principle 17), and corrupt view settings fail back to defaults cleanly without touching saved workspace data (principle 7).
- Aligns with [docs/design-notes/thread-map.md](../design-notes/thread-map.md) (owner-named folders stay primary, `Needs you` rises first in status grouping, and pull request/output chips belong under optional row decorations).
- Uses invented data only until step 2's owner trial passes, with no new outside hosts, network calls, or third-party dependencies.

## What The Owner Gets

Clicking the sliders button in the `SESSIONS` header opens a portal-rendered cascading flyout menu (using `createPortal` to `document.body` and `onMenuOpenChange`, matching `navigation-row-menu` so the 260px expanded rail never clips it and `hover` or `hidden` rail modes stay open while using it). In compact `icons` rail mode, the button is hidden. In the narrow mobile drawer (`max-width: 999px`), submenus expand inline as vertical accordions instead of floating off-screen.

### Menu Structure

1. **Group By `>`** (single-select radio list with checkmark):
   - **Folders** (default): Preserves the nested `Goal` folder tree plus `Ungrouped sessions`. Pinned top-level folders and top-level sessions float to the top of their own folder without altering nesting (pinned side chats follow rule 3 below).
   - **Status**: Operational state resolved by checking explicit human-wait overrides first, and otherwise selecting the **single globally newest relevant event across both `conversationRuns` and `state.messages` together** (ordered by event timestamp: `closure.at ?? updatedAt ?? createdAt` for a `conversationRun`, and `createdAt` for a `message`; on an exact timestamp tie, `conversationRun` takes precedence over `message`, and later array order breaks ties within the same stream), then mapping that single event to a status:
     1. **Needs you**: any unanswered pending Progressively Passive Permissioning (PPP) decision card or room `waitingForYou` (Stage 3 override); otherwise, the single globally newest event across both streams is a `conversationRun` in `prepared` (conservative mapping matching `apps/desk/src/app/use-conversation-runs.tsx`, where persisted `prepared` runs are `Prepared · not started` or `Prepared · start not confirmed` and must never claim to be actively running), `stopped`, `failed`, or `unknown` (or carrying an unresolved `closure`), or a `message` with status `stopped` or `interrupted`.
     2. **Running**: not `Needs you`, and that same single globally newest event across both streams is a `conversationRun` in `running` (strictly confirmed running, never `prepared`), or a `message` with status `running`.
     3. **Drafting**: neither `Needs you` nor `Running`, and `state.drafts[session.id]` contains non-empty text.
     4. **Idle**: otherwise (including when that single globally newest event is a completed run or completed message, which clears any older stopped, failed, interrupted, or running entry from either stream).
   - **Harness**: Classified in order: explicit `session.participantChoice` (`Local` when `id === 'ollama-local'`, `Claude Code` when `id === 'claude-code'`, plus additional engine lanes and multi-agent rooms in Stage 3); otherwise **`Sample simulation`** when the session has any simulation-provenance message (`messages[].provenance === 'simulation'`) or the workspace runs in `capabilities.provider === 'demo-only'`; otherwise **`Unassigned`**.
   - **Space** (Stage 3): `Personal`, `Business`, `Family`, or `Unassigned`, following `packages/memory-spaces` (`spaces not projects`). Disabled with a plain note until folders or sessions carry space bindings.
   - **Workspace** (Stage 3): Attached local folder or repository path, once rooms or external harness bindings supply it.
   - **None**: Flat sorted list with no folder headers.
   - In every non-folder Group By mode, a collapsible **Pinned** section appears at the top for pinned top-level sessions (with their nested side chats attached beneath them; see rule 3 below).

2. **Sort By `>`** (single-select radio list with checkmark):
   - **Last Updated** (default): Descending by derived `lastActivityAt`, defined as the newest timestamp among `session.updatedAt`, the session's `messages[].createdAt`, and the session's `conversationRuns[]` (`updatedAt`, or `closure.at` if later). This ensures real participant prompts and replies rise to the top even though `prepareConversationRun` and `saveConversationRunCheckpoint` do not advance `session.updatedAt`.
   - **Last Prompt** (Stage 1): Descending by the timestamp of the owner's latest sent message in `messages` or `conversationRuns`, ignoring renames or background updates.
   - **Created** (Stage 1): Descending by `session.createdAt`.
   - **Unread First** (Stage 2): Unread sessions first (sorted by `Last Updated`), followed by read sessions (sorted by `Last Updated`).
   - **Manual Order** (Stage 2): Drag-to-reorder sessions inside a folder or flat list, saved durably alongside existing drag-to-move-between-folders.

3. **Archived Only** (inline toggle switch, Stage 2):
   - Default `Off`: Hides sessions with `archivedAt` set.
   - `On`: Shows only archived sessions under the active Group By and Sort By choices. The per-row `...` context menu gains `Archive` / `Unarchive`.

4. **Advanced** (collapsible disclosure, closed by default):
   - **Filters `>`** (nested flyout):
     - **Last Activity `>`** (`Any time`, `7 days`, `14 days`, `21 days`, Stage 1 from derived `lastActivityAt` above).
     - **Show Side Chats** (toggle, default `On`, Stage 1): Hides nested `sideOf` chats when scanning top-level conversations.
     - **Pinned Only** (toggle, default `Off`, Stage 1).
     - **Unread Only** (toggle, default `Off`, Stage 2).
     - **Show Automations** (toggle, Stage 3): Scheduled triggers and background jobs once connected through the engine.
     - **Show External / Imported** (toggle, Stage 3): Imported external sessions once [PLAN.md](../../PLAN.md) step 8 ([recall-import.md](recall-import.md)) connects imported threads to the Desk.
   - **Subtitle `>`** (single muted line under each session title):
     - `None` (default), `Folder path` (Stage 1), `Session intent` (Stage 1, from `session.intent`), `Harness & model` (Stage 1, from `participantChoice`), `Last message` (Stage 1), `Space` (Stage 3), `Worktree / Workspace` (Stage 3).
   - **Decorations `>`** (independent toggles):
     - `Timestamps` (compact right-aligned age such as `2m`, `1d`, `8mo`, derived from `lastActivityAt`, Stage 1).
     - `Status indicator` (shown only for `Running`, `Needs you`, or `Drafting`, Stage 1).
     - `Harness badge` (Stage 1).
     - `Pin icon` (default `On`, Stage 1).
     - `Unread dot` (right-aligned accent dot when unread, Stage 2).
     - `Space badge` (Stage 3).
     - `Pull Requests & Outputs` (Stage 3, aligning with [thread-map.md](../design-notes/thread-map.md)).
   - **Auto Pin `(i)`** (inline toggle switch plus info tooltip, default `Off`, Stage 2):
     - Owner choice D1 (December 4, 2026): When `On`, automatically sets `pinned: true` on a session when the owner sends a message in it or when a run enters `Needs you` (never on blank unstarted sessions). Manually unpinning sets `autoPinSuppressed: true` on that session so Auto Pin never fights the owner and re-pins it.
   - **Mark All as Read** (action row, Stage 2):
     - Sets `lastReadAt` to the logical command timestamp on all currently visible non-archived sessions (or all non-archived sessions when no filter is active) in one atomic command. Disabled while any save problem is active (`saveBlocked`).

## Row Layout And Accessibility Rules

1. **Right-edge density (owner choice D2, December 4, 2026):** At rest on desktop pointers, `Timestamps` and the `Unread dot` occupy the right edge of a session row so 260px rows stay uncluttered. The `Pin` and `...` buttons appear on row hover or keyboard `:focus-within`. Pinned sessions keep a subtle pinned marker when `Pin icon` is enabled, and coarse-pointer (`pointer: coarse`) or mobile drawer views keep row actions reachable without hover.
2. **Keyboard access:** The Organize button, flyout menu, submenus, toggles, and `Auto Pin` info tooltip are fully reachable by keyboard (`Enter`, `Space`, `ArrowUp`, `ArrowDown`, `ArrowRight` / `ArrowLeft` to open/close submenus, `Escape` to step back or close and restore focus to the trigger).
3. **Side chats stay attached (nesting overrides top-level pin placement):** When `Show Side Chats` is `Off`, side-chat rows (`session.sideOf`) are hidden from the sidebar. When `Show Side Chats` is `On`, nesting takes precedence over top-level pin placement so a side chat never detaches from its parent session:
   - A pinned side chat whose parent is visible stays nested immediately beneath its parent, floats first among sibling side chats of that parent, and keeps its visible pin marker; it does not move into the top-level **Pinned** section or above unpinned top-level sessions on its own.
   - Moving or pinning a parent session moves its nested side chats along with it.
   - Only when `Show Side Chats` is `On` and an active filter (such as `Archived Only` or `Pinned Only`) hides the parent while the side chat itself matches does the side chat appear on its own with a `Side chat of <parent>` subtitle.
4. **Folders, Spaces, and Canvas stay distinct:**
   - **Space** is the memory and privacy boundary (`Personal`, `Business`, `Family`).
   - **Navigator Folder** (`Goal`) is the owner's Finder-like organization tree and intent signal.
   - **Workspace** is an optional attached local directory or repo.
   - Changing `Group By` is strictly a view lens. It never moves `Goal` records or alters `Cloudwork Canvas` geometry (`NexusViews.tsx`).
   - Moving a session into another folder never silently changes an explicit `spaceId` or widens memory visibility.

## Unread State Rules (Stage 2)

1. **Unread-worthy event timestamp (`lastUnreadAt`):** Recorded as an optional ISO timestamp `lastUnreadAt?: string` on `Session` strictly when Stage 2+ incoming content or a run outcome lands on that session: an `assistant` message added to `state.messages`, a `conversationRun` transitioning to `completed`, `stopped`, `failed`, or `unknown` (or recording a `closure`), or (in Stage 3) an incoming room message or pending PPP decision card. Unread state never derives from `session.updatedAt` directly: typing a draft, renaming a session, moving it between folders, pinning or unpinning, archiving, editing session intent, or changing its participant choice never writes `lastUnreadAt` and never marks a session unread.
2. **Legacy rollout baseline and unread predicate:** A session is unread if and only if `session.lastUnreadAt` is present and either `session.lastReadAt` is absent or `session.lastUnreadAt > session.lastReadAt`. Pre-Stage-2 historical sessions have no `lastUnreadAt` field, so opening an existing workspace after Stage 2 ships treats all historical conversations as already read with zero migration writes and zero false unread dots; a legacy session becomes unread only when a new unread-worthy event lands after Stage 2.
3. **Read-on-view transition:**
   - Selecting or opening an unread session while saving is healthy (`!saveBlocked`) and the document is visible automatically dispatches `mark-session-read` with `lastReadAt = session.lastUnreadAt` (clamped at or below logical command `now`), clearing the unread dot immediately.
   - When an assistant reply or run finishes while that session is already selected and visible in the foreground, it sets `lastReadAt` alongside `lastUnreadAt` in the same commit so it does not flash unread. If it finishes while another session is selected or while the Desk is hidden/backgrounded, `lastUnreadAt` advances without advancing `lastReadAt`, so the session stays unread until viewed or cleared.
   - While any save problem is active (`saveBlocked`, covering `failed`, `conflict`, `unknown`, and `unavailable`), viewing a session does not attempt a durable `mark-session-read` write; the unread dot stays truthful until saving recovers.
   - The per-row `...` context menu offers `Mark as read` whenever a session is unread so the owner can clear one session without opening it.

## Storage And Schema Boundaries

1. **View preferences stay out of `DeskState`:** Grouping, sorting, filters, subtitle choice, decoration toggles, and the `Auto Pin` switch are stored in a dedicated browser-local adapter (`apps/desk/src/adapters/navigator-preferences.ts`, modeled on `browser-layout.ts`, using key `true-convo:desk:navigator:v1`, and visit-scoped memory in `native-proof` mode just like `runtime.layout`). This keeps `DeskState` compact and leaves `maximumViewBytes` in `apps/desk/src/domain/conversation-workspace.ts` and shared native fixtures untouched.
2. **Stage 2 durable fields are strictly optional:** `archivedAt?: string`, `lastUnreadAt?: string`, `lastReadAt?: string`, `autoPinSuppressed?: boolean`, and `sortOrder?: number` on `Session` are validated via `withOptional` in `apps/desk/src/domain/validation.ts`. Earlier records and all `apps/desk/tests/fixtures/*.json` files remain valid with zero changes, and `apps/mac/Sources/DeskHost/DeskHost.swift` continues treating `DeskState` as opaque JSON.
3. **Save-problem write guard (`saveBlocked`, not `readOnly` alone):** `App.tsx` passes `readOnly={!!problem && problem.kind !== 'failed'}`, which leaves `readOnly` false during a definite browser save failure while edits wait for Retry. Stage 2 durable sidebar actions (`Archive`, `Unarchive`, `Manual Order` drop, `Mark as read`, `Mark All as Read`, and `Auto Pin` writes) must gate on a dedicated `saveBlocked` signal derived from **every** active save problem (`Boolean(problem)`, matching `MessageActionsContext.saveBlockedReason`), never on `readOnly` alone. View-only controls (Group By, Sort By, Filters, Subtitle, Decorations, Archived Only) still work while `saveBlocked` is true so the owner can locate and read conversations.

## Revision, December 6, 2026: Nexus Navigator vs. Nexus Composer (Owner Choice D8)

`apps/desk/src/features/DeskFoundation.tsx` currently labels the center chat tab `Nexus Navigator` (`Navigator`) while calling the left folder/session tree `Navigation rail`. On December 6, 2026 (thread `"261204 NEXUS NAVIGATOR"`), the owner drew a strict boundary between the two surfaces:

1. **Nexus Navigator (left sidebar, `apps/desk/src/features/Navigation.tsx`):** The persistent Finder/Explorer-style folder, sub-thread, and session tree (plus the Organize menu in this plan). Opens in desktop `expanded` mode by default (`DEFAULT_LAYOUT` in `apps/desk/src/adapters/browser-layout.ts`, while respecting any saved rail mode preference and the narrow-viewport mobile drawer) alongside whichever center view is active, with landmark label `aria-label="Nexus Navigator"`.
2. **Nexus Composer (center default home / Session View, `apps/desk/src/features/Conversation.tsx`):** The primary center workspace for the active conversation, chat composer, side chats, and inline decision cards. It is the default home view when the app opens (for new and returning users) and the primary session target for future `⌘K` jump navigation (`PLAN.md` step 7; the `⌘K` palette itself stays out of Stage 1 and belongs to a separate step 7 search/jump plan).
3. **Center switcher and rail labels (`apps/desk/src/features/DeskFoundation.tsx`, included in PR 2 — Stage 1):** Rename the first center tab and `routeTitle` from `Nexus Navigator` (`Navigator`) to **`Nexus Composer`** (short tab label **`Composer`**), so the center view switcher reads **`Composer`** | `Canvas` | `Atlas` | `Rail Map` | `Roadmap`. Update the disabled right-rail toggle label/tooltip from `"Details rail available in Navigator"` to **`"Details rail available in Composer"`**, and update the corresponding `apps/desk` UI/browser label assertions in the same PR.
4. **Legacy-safe `DeskState` storage (zero schema or fixture churn):** Stage 1 keeps the persisted wire value `state.preferences.nexusView === 'navigator'` unchanged as the stored key for **Nexus Composer** (no changes to `apps/desk/src/domain/types.ts`, `validation.ts`, `apps/desk/tests/fixtures/*.json`, or `apps/mac`). Existing workspaces saved with `nexusView: 'navigator'` open directly into **Nexus Composer** with **Nexus Navigator** expanded on desktop by default and zero migration writes.

## Pull Requests, In Order

1. **PR 1 — Plan (this document):** Merged as PR #348; this revision merges on the owner's quoted yes. Touches no code, `PLAN.md`, or claimed files.
2. **PR 2 — Stage 1 (view-only controls + D8 Nexus Composer labeling):** Gated on reaching [PLAN.md](../../PLAN.md) step 7 (or a separate owner-approved revision of `PLAN.md` moving sidebar controls ahead of step 7), plus active `apps/desk` and `apps/mac` claims clearing and local `main` being fast-forwarded. Adds `apps/desk/src/domain/navigator-view.ts` (pure grouping, sorting, filtering, timestamp formatting), `apps/desk/src/adapters/navigator-preferences.ts`, the sliders icon in `src/ui/Icon.tsx`, the cascading Organize menu and row chrome in `Navigation.tsx` and `shell/nexus.css`, and the D8 UI label updates in `DeskFoundation.tsx` (`Navigator` -> `Composer` / `Nexus Composer`, left rail `aria-label="Nexus Navigator"`, right-rail tooltip `"Details rail available in Composer"`). Zero changes to `DeskState`, `validation.ts`, `tests/fixtures/`, or `apps/mac`.
   - Build requirement carried from Codex review ([PR #348 discussion_r4812274264](https://github.com/CloudworkSystems/open-convo/pull/348#discussion_r4812274264), [discussion_r4812435393](https://github.com/CloudworkSystems/open-convo/pull/348#discussion_r4812435393)): unit tests in `navigator-view.ts` must verify symmetric single-latest-event status resolution across `conversationRuns` and `state.messages` (a newer completed message clears an older failed run, a newer completed run clears an older `running` message, pending PPP / `waitingForYou` remains the top override, and persisted `prepared` runs—both `Prepared · not started` and `Prepared · start not confirmed`—map conservatively to `Needs you` rather than `Running`).
3. **PR 3 — Stage 2 (archive, unread, auto-pin, manual order):** Follows PR 2. Adds optional `Session` fields (`archivedAt`, `lastUnreadAt`, `lastReadAt`, `autoPinSuppressed`, `sortOrder`), commands (`archive-session`, `unarchive-session`, `mark-session-read`, `mark-all-read`, `reorder-session`), strict validation, the unread transition and legacy baseline rules above, `Auto Pin` hook on send / `Needs you`, and browser plus unit tests. Zero changes to `apps/mac` or existing shared fixtures.
4. **PR 4 — Stage 3 (Space, Workspace, Automations, External, Pull Requests):** Starts only after PR 2 and PR 3 merge and pass their owner trials, and each Stage 3 sub-capability is gated on its named `OPEN-CONVO` prerequisite completing its owner trial (controls whose prerequisite has not shipped yet remain disabled with a plain note, or PR 4 splits into one small PR per satisfied prerequisite):
   - `Space` grouping, `Space` subtitle, and `Space badge`: [PLAN.md](../../PLAN.md) step 5 (Chosen memory on real storage) owner trial passed and `DeskState` carrying live space bindings from [memory-spaces-engine.md](memory-spaces-engine.md).
   - Room `waitingForYou` / PPP `Needs you` status, multi-agent `Harness` lanes, attached `Workspace` / worktree bindings, and `Pull Requests & Outputs` decorations: [PLAN.md](../../PLAN.md) step 6 (Agents working together) owner trial passed — including owner-approved follow-up engine plans after [engine-join-runs.md](engine-join-runs.md) (which covers slices 1 and 2 only) and the inline PPP decision-cards plan (PR #351, once merged) — supplying those fields to `DeskState` or runtime snapshots.
   - `Show External / Imported`: [PLAN.md](../../PLAN.md) step 8 (Reading the owner's real old sessions on the Mac, read-only; [recall-import.md](recall-import.md)) owner trial passed.
   - `Show Automations`: an owner-approved scheduled-triggers plan merged and passing its owner trial.
   - Build requirements carried from Codex review ([PR #348 discussion_r4812845474](https://github.com/CloudworkSystems/open-convo/pull/348#discussion_r4812845474), [discussion_r4812845476](https://github.com/CloudworkSystems/open-convo/pull/348#discussion_r4812845476)): verify each Stage 3 gate above is merged and passed before enabling its control, and run the Stage 3 owner trial below before closing PR 4.

Each code pull request updates [STATUS.md](../../STATUS.md).

## When It Goes Wrong

Answering the five questions of [when-it-goes-wrong.md](when-it-goes-wrong.md):

1. **No connection:** Organizing, grouping, sorting, filtering, archiving, and marking read all run locally on the Desk's data and need no network or AI model. If a local or cloud model is offline, sessions keep their saved harness label (`Local`, `Claude Code`) and status without blocking the sidebar.
2. **Interrupted:** If the app quits, crashes, or the Mac sleeps while the Organize menu is open, the menu closes cleanly on reopen. View choices already saved in `localStorage` reopen as left (in `native-proof` mode, visit-scoped preferences reset cleanly to defaults, matching `LayoutPreferences`), and durable archive, pin, read, and manual-order commits follow the existing workspace save barrier with no partial writes.
3. **Empty or first run:** On a fresh workspace with no sessions, or when active filters (such as `Archived Only` or `Last Activity: 7 days`) match zero sessions, the sidebar shows a plain empty state naming why nothing appears (for example, `"No archived sessions."` or `"No sessions match your current filters."`) along with a one-click **Reset filters** button that restores visibility without deleting anything.
4. **Denied or stuck:** There is no permission or password prompt. If `localStorage` is unavailable, quota-full, or holds corrupt JSON for navigator preferences, the Desk falls back to default view settings (`Folders`, `Last Updated`, no filters) and shows a single quiet status notice; sessions and drafts are untouched. Pressing `Escape` or clicking outside always closes the flyout and returns focus cleanly. While any save problem is active (`saveBlocked`, including a definite save failure awaiting Retry), view filters still work while durable actions (`Archive`, `Unarchive`, `Mark as read`, `Mark All as Read`, `Manual Order` drag, and `Auto Pin` writes) stay disabled with a plain explanation.
5. **The error message:** Every warning uses plain words with no code names, for example: `"Sidebar view settings could not be saved. Your sessions and drafts are kept separately."` and `"Archive and read changes are off until saving works again."`

## Finish Line

1. `npm run check` (unit tests, type-check, build, and Playwright browser tests) passes in `apps/desk` for each stage, with zero changes required in `apps/mac` or `apps/desk/tests/fixtures/` for Stages 1 and 2.
2. Owner trial checks (one check for every behavior promised above and in "When It Goes Wrong"):
   - **Nexus Navigator vs. Nexus Composer delineation (D8):** On desktop default layout, open both a fresh workspace and a pre-existing workspace saved with `nexusView: 'navigator'`; confirm the Desk opens in **`Composer`** (`Nexus Composer`) in the center with **Nexus Navigator** expanded on the left, the center switcher reads `Composer | Canvas | Atlas | Rail Map | Roadmap`, switching to `Canvas` shows `"Details rail available in Composer"` on the disabled right-rail toggle, and zero migration writes or fixture changes occur.
   - **Organize & Canvas separation:** Open the Organize menu from the sliders button in `SESSIONS`; switch `Group By` (`Folders`, `Status`, `Harness`, `None`) and `Sort By` (`Last Updated`, `Last Prompt`, `Created`) and verify Cloudwork Canvas layout and folder hierarchy remain unchanged.
   - **Empty / first run and Reset filters:** On a fresh workspace with no sessions, and again with active filters (`Archived Only`, `Last Activity: 7 days`, `Show Side Chats: Off`) matching zero sessions, verify the plain empty-state message appears with **Reset filters** and clicking **Reset filters** restores every session without deleting anything.
   - **Right-edge density:** Verify `Timestamps` and `Unread dot` display cleanly at 260px rail width and that `Pin` and `...` buttons reveal on hover and keyboard focus.
   - **Rail modes, Escape, and outside-click dismissal:** In `expanded`, `hover`, and `hidden` rail modes, open Organize and its nested submenus; confirm the rail does not collapse while interacting inside the menu, `Escape` closes the menu and restores focus, and clicking outside dismisses the menu cleanly.
   - **No connection / offline model:** Take the network offline (or stop Ollama) while using the sidebar; verify grouping, sorting, filtering, archiving, and marking read still work and sessions keep their saved harness label (`Local`, `Claude Code`) and status without blocking the sidebar.
   - **Interrupted (quit, crash, sleep) and atomic durable writes:** Open the Organize menu and quit, force-quit/reload, or sleep the Mac; verify the menu reopens closed, browser view settings persist in browser mode (and reset cleanly to defaults in `native-proof` mode), and durable archive, pin, read, and manual-order commits either land atomically or hold cleanly at the save barrier with no partial write.
   - **Stage 2 individual unread transition & legacy baseline:** Open a pre-Stage-2 workspace whose historical sessions lack `lastUnreadAt` and `lastReadAt` and confirm none appear unread; type a draft, rename, move folders, and pin a session and confirm it stays read; complete a reply or run in an unselected session and confirm its unread dot appears; open that session (and separately use `Mark as read` from the `...` menu on another unread session) and confirm the dot clears and stays cleared after reload.
   - **Stage 2 archive, Auto Pin, and Mark All as Read:** Archive a session, toggle `Archived Only`, unarchive it, trigger `Auto Pin`, manually unpin and confirm Auto Pin does not re-pin it, and run `Mark All as Read`.
   - **Stage 3 grouping, filters, room/PPP status, and decorations (PR 4):** Once PR 4's named prerequisites pass, open a workspace with Stage 3 records across multiple spaces (`Personal`, `Business`, `Family`), attached local workspaces/worktrees, a scheduled automation, an imported external session, a session with a pending PPP card or room `waitingForYou`, and a session with linked pull requests/outputs; verify `Group By: Space` and `Group By: Workspace` organize rows without altering `Goal` folders or `spaceId`, `Subtitle` (`Space`, `Worktree / Workspace`) and `Decorations` (`Space badge`, `Pull Requests & Outputs`) render cleanly, toggling `Show Automations` and `Show External / Imported` hides and restores those rows cleanly, a pending PPP card or room `waitingForYou` holds `Needs you` above completed runs or messages, and any sub-capability whose prerequisite has not yet shipped remains disabled with a plain note.
   - **Corrupt, unavailable, or quota-full browser storage:** Test both (a) corrupt JSON in `true-convo:desk:navigator:v1` and (b) unavailable or quota-full `localStorage`, then reload; verify the Desk opens cleanly with default view settings (`Folders`, `Last Updated`, no filters), shows the plain warning (`"Sidebar view settings could not be saved. Your sessions and drafts are kept separately."`), and leaves all sessions and drafts intact.
   - **Save-problem guard (including definite save failure):** Trigger a definite save failure (`problem.kind === 'failed'`) as well as a save conflict; confirm view grouping, sorting, and filtering still work while `Archive`, `Unarchive`, `Manual Order` drag, `Mark as read`, `Mark All as Read`, and `Auto Pin` writes stay disabled with the plain message (`"Archive and read changes are off until saving works again."`).

— Antigravity (TCA Prime), Nexus Navigator sidebar controls design thread
