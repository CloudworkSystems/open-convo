# Desk Syntactic Index UI: Selection Actions, Side-Chat Capture, And Continuity Viewer

Status: Approved (December 10, 2026): owner's yes in Antigravity thread "261209 Syntactic Index architecture and migration" ("Approve Plan 2 and push/open its OPEN-CONVO PR quoting my yes today", December 10, 2026); not started.

Written December 10, 2026 by an Antigravity session (thread
`261209 Syntactic Index architecture and migration`, `CONVO-CORE` `BOARD.json`
Rank 18). Session name: `OC-261210-desk-syntactic-index-ui`. Umbrella:
Personal / Continuity.

This plan is **Plan 2** of the Syntactic Index track, building directly on:

- **Plan 1 (merged #370, code PR #371):**
  [syntactic-index-engine.md](syntactic-index-engine.md) (`packages/syntactic-index/`,
  the zero-dependency schema, Markdown parser/renderer, lookup, first-use
  detector, secret filter, and `Tune`/`Undo` engine).
- **Desk Message Actions (built):**
  [desk-message-actions.md](desk-message-actions.md) (whole-message `Copy`,
  `Reply`, and in-place `Side chat` in `apps/desk/`).

- **Builder:** an Antigravity building session pushing on a named branch
  through `packages/push-gate` as `cloudwork-agents[bot]`, starting only after
  this plan merges on the owner's quoted yes and PR #371 (`packages/syntactic-index/`)
  is on `main`.
- **Reviewers:** Codex reviews every push; GrokBot (non-Gemini model) or a
  fresh Claude review after 60 minutes provides the independent review with
  the 10-question risk checklist; the coordinator checks each pull request
  against this plan.
- **Finish line:** both implementation pull requests merge with
  `apps/desk` `npm run check` (`build`, unit tests, Playwright browser tests,
  and `test:native-proof`) and `packages/syntactic-index` `npm test` passing,
  Codex and the independent review clean on the latest commit, the
  coordinator's plan check passing, and the owner trial checks passing on
  invented sample data in Start Desk.

## Why

Plan 1 delivers the deterministic Syntactic Index engine in
`packages/syntactic-index/`, but the owner has no way inside the Desk to view,
search, confirm, edit, or undo glossary entries, nor to act on one confusing
passage inside a reply without quoting the whole message.

Today the Desk already offers whole-message `Reply` and `Side chat` under each
message (`apps/desk/src/features/MessageActions.tsx`) and a Continuity screen
(`apps/desk/src/features/MemoryPage.tsx`). Adding a focused passage-selection
popover (`Quote`, `More Details`, `Side Chat`), a human-clicked
`+ Syntactic Index` capture chip inside side chats, `Add to parent thread draft`
to return a takeaway without auto-sending, and a `Syntactic Index` sub-view
under Continuity gives the owner one consistent terminology workflow backed by
the exact same `packages/syntactic-index/` rules.

## Rules

1. **Single browser-compatible engine, zero duplicated glossary rules.**
   `apps/desk/` imports `packages/syntactic-index/src/index.mjs` directly for
   parsing, rendering, term normalization, lookup, first-use flag detection,
   secret refusal, and `applyOperation` (`capture`, `tune`, `remove`, `undo`).
   `apps/desk/` never re-implements regexes, secret rules, or Markdown table
   parsing.
   - **Browser runtime compatibility:** In PR 2, replace Node-only
     `Buffer.byteLength(..., 'utf8')` in `packages/syntactic-index/src/index.mjs`
     with standard `TextEncoder` (`new TextEncoder().encode(...).byteLength`)
     so the engine works identically in Node 22 and browser runtimes with no
     Node globals or polyfills. Add a unit test executing empty rendering,
     parsing, and capture with `Buffer` unavailable (`undefined`), and verify
     both compiled Desk builds (`npm run build` and `npm run build:native-proof`).
   - **Narrow Vite file access, isolated build-boundary test, and Mac packaging dirty check:**
     `apps/desk/vite.config.ts` adds only the exact single file
     `../../packages/syntactic-index/src/index.mjs` (resolved from `appRoot`,
     never its parent directory or the repository root) to `server.fs.allow`,
     keeping `fs.strict: true` and every existing `fs.deny` rule unchanged. In
     the same PR, update `apps/desk/scripts/development-source.mjs` and
     `apps/desk/tests/foundation/dev-boundary.test.mjs` to explicitly stage
     the single reviewed engine file (`packages/syntactic-index/src/index.mjs`)
     at its expected relative path, place a sibling file beside it in the
     isolated test fixture to prove Vite refuses sibling files (such as
     `sample.mjs`), and list all new Desk files in `DEVELOPMENT_SOURCE_FILES`.
     Also update `apps/mac/scripts/package_app.sh` so its uncommitted-changes
     check before stamping `TCDeskSourceCommit` covers
     `packages/syntactic-index/src/index.mjs` alongside `apps/desk`, with a
     packaging test where only `packages/syntactic-index/src/index.mjs` has an
     uncommitted edit.
   - **Strict TypeScript adapter:** Provide typed declarations for
     `packages/syntactic-index/src/index.mjs` and a small typed wrapper
     (`apps/desk/src/domain/syntactic-index.ts`) so `npm run typecheck`,
     `npm run build`, and `npm run build:native-proof` pass with zero `any`
     types and zero new npm dependencies.
2. **Invented data only; no real personal files or Mac protected-store edits.**
   Like `MemoryPage.tsx` and the rest of the Desk browser preview, all entries
   in this plan are invented sample terms saved in the Desk store
   (`DeskState`). Real `~/.tca/syntactic-index/SYNTACTIC_INDEX.md` storage
   stays outside this plan until native `engine-helper` Contract v4 arrives.
   - `DeskState` gains two **optional** top-level fields:
     `syntacticIndex?: SyntacticIndexState` (matching the exact `schemaVersion: 1`
     state shape of `packages/syntactic-index/src/index.mjs`) and
     `syntacticIndexDrafts?: Record<string, SyntacticIndexDraft>` (recoverable
     unsent capture forms keyed by scope: `"continuity"` for the Continuity
     form, and `<sessionId>` for each side chat's capture drawer so opening a
     side-chat suggestion never overwrites an unfinished draft in Continuity
     or another side chat).
   - Both fields remain absent on earlier saves and on fresh revision-0 seeds;
     opening Continuity never mutates state to initialize them. Existing
     `apps/mac` `ProofStore.swift` opaque workspace persistence and shared
     fixtures stay valid without touching any `CODEOWNERS`-protected Mac file.
   - `apps/desk/src/domain/validation.ts` validates both optional fields
     strictly on load (schema version, categories, normalized terms, statuses,
     hard bounds from `packages/syntactic-index`, no secret-like strings in
     entries, logs, or drafts, valid ISO timestamps not after `state.updatedAt`,
     and valid `log` entries).
3. **Secret check before any draft enters Desk state.**
   Because Desk's browser repository retains a failed save's `attemptedState`
   for recovery download (`apps/desk/src/adapters/browser-repository.ts`),
   every capture form runs the engine's secret check on typing, paste, and
   prefill **before** updating `syntacticIndexDrafts` in `DeskState`.
   - If secret-like text is typed, pasted, or present in a prefill candidate,
     it is refused immediately before entering `DeskState`, the plain no-echo
     warning is shown, and the previous safe draft remains intact.
   - Automated tests verify that rejected secret text never appears in saved
     state or in downloadable recovery state (`attemptedState`) and that the
     previous safe draft survives.
4. **Whole-workspace size guard and confirmed-only "Saved" feedback.**
   The engine's 256 KiB cap guards rendered Markdown, while native Desk
   enforces a 1 MiB ceiling on the entire serialized `DeskState` (including
   conversations and glossary undo history;
   `apps/desk/src/adapters/native-host-codec.ts`).
   - Before committing any glossary or draft mutation (including the first
     edit on a revision-0 workspace), check the serialized UTF-8 byte length
     of the proposed `DeskState` against the workspace limit. If it would
     exceed the budget, refuse cleanly without mutating saved state, keep the
     previous glossary and the editable form text, and display a plain refusal.
   - Show `"Saved \"<term>\" to Syntactic Index"` (and Continuity confirmation
     notices) **only after** the Desk save queue confirms storage succeeded
     for that revision — never optimistically before persistence completes. If
     storage fails or rejects, show the save-failure notice and keep the
     editable draft intact.
5. **Human click writes; side-chat AI stays read-only.** Side chats never
   auto-write to `syntacticIndex`, `memories`, or parent drafts. Every
   Syntactic Index capture, confirmation, edit, removal, or undo in the Desk
   runs with `actor: "person"` and `actorId: "person"` only after an explicit
   human submit/click.
6. **No silent spending and exact visible outgoing text.**
   - Saving, editing, or viewing a Syntactic Index entry never sends data to
     any model, never adds an outside permission, and never injects hidden
     text into a conversation prompt.
   - Every outgoing message sent from a conversation or side chat matches the
     exact visible text in `#message-draft` before Send
     (`desk-message-actions.md` Rule 3 and
     `apps/desk/src/domain/conversation-workspace.ts`). The Desk never
     silently rewrites or appends instructions on Send.
   - `Quote` and `Add to parent thread draft` append visible, editable quote
     blocks to the parent draft box and never auto-send.
   - `More Details` starts a linked side chat with the selected passage and a
     plain-English explanation prompt **already visible** in the side-chat
     draft box. In demo mode (no model connected) or when an already-available
     local/free participant requires no consent step, it may submit that exact
     visible draft immediately. For any paid or external participant (or
     whenever confirmation is pending, availability is unconfirmed, or saving
     is blocked), `More Details` leaves that visible prompt in the draft box
     and waits for the owner to click Send so no money is spent and no text
     leaves the Mac without explicit Send.
7. **Read-only and unsaved states (`desk-message-actions.md` Rule 6).** While
   saving is paused or blocked (`saveBlockedReason` / `readOnly`), every
   action that changes saved state (`+ Add term`, `Load sample glossary`,
   `Confirm`, `Tune`, `Remove`, `Undo`, `Quote`, `More Details`, `Side Chat`,
   `+ Syntactic Index` save, and `Add to parent thread draft`) stays disabled
   with a plain reason shown. Reading, searching, `Copy`, and `Copy Markdown`
   still work.
8. **Keyboard and screen-reader accessible.** Every tab, form, selection
   action, side-chat chip, and inline edit control is reachable by keyboard,
   announces confirmed saves/edits/errors via polite live regions, and
   restores focus to its trigger when closed with `Escape` or Cancel.

## What The Owner Gets

### Surface 1: Continuity -> Syntactic Index Viewer And Editor

Under the existing top-level `CONTINUITY` (`memory`) route (no fourth
top-level rail item), the Desk adds a compact two-tab bar at the top of the
page:

- **Chosen memories** (existing `MemoryPage.tsx`, unchanged behavior)
- **Syntactic Index** (new `SyntacticIndexPage.tsx`)

The `Syntactic Index` tab contains:

1. **Storage banner:** accurately scoped to glossary storage (never claiming
   the whole native Desk lacks a participant model):
   - Browser preview: `"Invented-data preview · unencrypted browser storage. Glossary entries stay in this workspace and are not sent to any AI model."`
   - Native proof mode: `"Invented native workspace · private use unavailable. Glossary entries stay in this workspace, never open your personal glossary file, and are not sent to any AI model."`
2. **Search and category filter:** a search input backed by
   `packages/syntactic-index` `lookupTerm` plus normalized substring matching
   across terms and definitions, paired with an `All categories` / 6-category
   filter (`Acronyms & Abbreviations`, `Proper Nouns & Codenames`,
   `Agents & Personas`, `Ecosystem Components`, `File Paths`, `Conventions`).
3. **Add term form:** Term (1 to 120 characters on one line), Category
   (default `Acronyms & Abbreviations`), and Definition (1 to 1,000
   characters, matching `packages/syntactic-index/src/index.mjs`) fields
   backed by recoverable `syntacticIndexDrafts["continuity"]` (secret-checked
   before entering state; with `data-preview-refresh-hold` while non-empty),
   saving via `applyOperation` with `kind: "capture"`, `status: "active"`,
   `source: "manual"`.
4. **Empty state with optional sample load:** When no entries exist yet,
   show plain guidance plus an explicit `"Load sample glossary"` button that
   loads a small invented set (derived from the invented theater terms in
   `packages/syntactic-index`, including both `active` entries and one
   `tentative` entry so the owner can immediately try Search, Confirm, Tune,
   Remove, and Undo without mutating fresh workspaces automatically).
5. **Grouped glossary cards:** entries grouped in the six canonical section
   headings in fixed order (hiding empty sections when at least one entry
   exists). Each entry shows:
   - Term, definition, category, source label, and a visible `Tentative` badge
     when `status === "tentative"`.
   - **Confirm** button on tentative entries (promotes `tentative` to `active`
     via `tune`).
   - **Tune** button opening an inline edit form for term, category, and
     definition (`applyOperation` `tune`, secret-checked before save).
   - **Remove** button (`applyOperation` `remove`).
   - **Undo** button when the latest non-undone log record for that term (or
     the most recent removal in the section banner) can be undone via
     `applyOperation` `undo`.
6. **Preview Markdown disclosure:** a collapsible `<details>` block showing
   the exact output of `renderSyntacticIndex(state)` in a read-only monospace
   view plus a `Copy Markdown` button.

### Surface 2: Passage Selection Popover, Side-Chat `+ Syntactic Index`, And `Add To Parent Thread Draft`

Inside finished assistant messages in `Conversation.tsx` and
`RunTranscript.tsx`:

1. **Selection popover (3 actions):** Selecting a non-empty text range fully
   within a single finished assistant message body opens a compact popover
   above the selection (also triggerable from a keyboard selection inside a
   focused message via `Shift+F10` or a visible `"Selection actions"` control
   when text is selected):
   - **Quote:** appends the selected passage (trimmed with `…` to the existing
     `reply-quote.ts` limit) into the conversation's draft via `onReply` and
     focuses `#message-draft`.
   - **More Details:** opens a linked side chat (`sideOf` with optional
     `selection` excerpt) seeded with the selected passage and a visible
     plain-English explanation prompt in the draft box (auto-sending only
     under Rule 6's zero-cost/local guard; otherwise waiting in the box for
     Send).
   - **Side Chat:** opens a linked side chat (`sideOf` with optional
     `selection` excerpt) seeded with the selected passage quoted in the draft
     and focuses `#message-draft`. A quiet helper button beside the composer
     (`"Insert plain-English prompt"`) lets the owner visibly add the
     explanation prompt before Send; clicking Send always sends the exact text
     shown in the box.
2. **Side-chat `+ Syntactic Index` capture chip:** Inside the side-chat anchor
   footer (`Conversation.tsx`, visible only when `session.sideOf` is present),
   a quiet `+ Syntactic Index` button opens an inline capture drawer backed by
   `syntacticIndexDrafts[session.id]` (isolated from `"continuity"` and from
   other side chats):
   - **Resuming vs. prefilling:** If `syntacticIndexDrafts[session.id]`
     already holds an unfinished draft, reopen that draft untouched (never
     silently overwriting it; if a newer candidate was detected, show a
     secondary `"Use suggested term"` button). Otherwise prefill from
     `detectFirstUseFlags` (after running the Rule 3 secret check) on the
     latest finished side-chat reply or quoted passage, or prefill Term from a
     short safe selection (up to 80 characters) and focus the first empty
     field.
   - **Existing-term handling (matching engine rules):** Look up the candidate
     term in `state.syntacticIndex` by `normalizedTerm`:
     - If **absent**: highlight the chip softly as
       `Add "<term>" to Syntactic Index`; saving calls `capture`
       (`actor: "person"`, `status: "active"`, `source: "slash_si"`).
     - If **tentative**: highlight the chip as
       `Confirm or tune "<term>"`; the drawer opens in Confirm/Tune mode and
       saving calls `tune` (`actor: "person"`, `status: "active"`), never
       `capture` (which refuses existing normalized terms).
     - If **already active**: do not show an Add nudge; clicking
       `+ Syntactic Index` still opens the drawer so the owner can add a
       different term or choose `Tune existing entry`.
   - No modal auto-opens and nothing auto-saves. After storage confirms the
     save (Rule 4), show `"Saved \"<term>\" to Syntactic Index"` (or
     `"Confirmed \"<term>\" in Syntactic Index"`) with a
     `"View in Continuity"` link, leaving the parent conversation's context
     untouched.
3. **`Add to parent thread draft` action:** Under each finished assistant
   reply inside a side chat (`session.sideOf` present), a compact button beside
   `Copy` labeled `Add to parent thread draft` (tooltip
   `Add to "<parent title>" draft`) appends that reply (or an active
   selection inside it) as an editable quote block at the end of
   `state.drafts[parentSessionId]`, separated by a blank line so existing
   unsent text in the parent draft is never overwritten. After storage
   confirms, shows `"Added to \"<parent title>\" draft"` and never auto-sends.

## Proposed Pull Requests, In Order

1. **PR 1 — Plan** (this document, `docs/plans/desk-syntactic-index-ui.md`).
2. **PR 2 — Browser-safe engine update, Desk Syntactic Index state, and Continuity viewer.**
   - Update `packages/syntactic-index/src/index.mjs` to use `TextEncoder`
     instead of Node-only `Buffer.byteLength`, with a `Buffer`-unavailable
     unit test (`packages/syntactic-index` `npm test` stays green).
   - Wire `packages/syntactic-index/src/index.mjs` into `apps/desk/` with
     exact-file `vite.config.ts` `server.fs.allow`, updated
     `apps/desk/scripts/development-source.mjs` and
     `apps/desk/tests/foundation/dev-boundary.test.mjs` (including a sibling-file
     refusal check), updated `apps/mac/scripts/package_app.sh` dirty-tree check
     plus its packaging test for `packages/syntactic-index/src/index.mjs`, and
     strict TypeScript types.
   - Add optional `syntacticIndex` and `syntacticIndexDrafts` to `DeskState`,
     strict `validation.ts` checks, pre-state secret checks on drafts,
     whole-workspace 1 MiB size checks, confirmed-only save announcements, and
     `DeskCommand` handlers delegating to `applyOperation`.
   - Build `SyntacticIndexPage.tsx` under the `CONTINUITY` (`memory`) route
     alongside `MemoryPage.tsx` (tabs: `Chosen memories`, `Syntactic Index`)
     including the optional `"Load sample glossary"` button in the empty state.
   - Add unit tests (`apps/desk/tests/foundation/syntactic-index.test.ts`),
     Playwright browser tests covering add, search, load sample, confirm
     tentative, tune, remove, undo, secret refusal on paste (absent from saved
     and recovery download state), workspace size refusal, persistence across
     reload, and read-only save-blocked behavior, plus `npm run test:native-proof`.
3. **PR 3 — Selection popover, side-chat `+ Syntactic Index` capture, and `Add to parent thread draft`.**
   - Extend `Session.sideOf` with optional `selection?: string` (validated in
     `validSideChatLinks` and `validation.ts` with a length bound).
   - Add passage selection popover (`Quote`, `More Details`, `Side Chat`) on
     finished assistant messages in `Conversation.tsx` and `RunTranscript.tsx`,
     plus the side-chat `"Insert plain-English prompt"` composer helper.
   - Add the side-chat `+ Syntactic Index` capture chip/drawer backed by
     per-session `syntacticIndexDrafts[session.id]`, tentative-term Confirm/Tune
     mode, pre-state secret check, confirmed-only save notice, and
     `Add to parent thread draft` beside `Copy` under side-chat replies.
   - Add unit and Playwright browser tests verifying selection boundaries,
     paid-participant non-auto-send guard, exact visible Send text, isolated
     draft preservation between Continuity and side chats across reload,
     tentative Confirm/Tune nudge, append-only parent draft preservation and
     length-limit refusal, secret refusal without echo, orphan side-chat
     handling, and save-blocked guards.

Each implementation pull request updates `STATUS.md`.

## When It Goes Wrong

The five questions of [when-it-goes-wrong.md](when-it-goes-wrong.md) for both
Desk surfaces:

### A. Continuity -> Syntactic Index Viewer And Editor

1. **No connection.** Doesn't require a connection: `packages/syntactic-index`
   runs locally inside the Desk with zero network calls. Searching, adding,
   loading the invented sample set, confirming, tuning, removing, undoing, and
   copying Markdown all work offline.
2. **Interrupted.** Every confirmed save, tune, removal, or undo writes to the
   Desk store immediately, and confirmation appears only after storage
   confirms. An unsent `+ Add term` draft is saved in
   `syntacticIndexDrafts["continuity"]` and restored on reload (holding
   automatic preview refresh while active). Closing or reloading midway
   through an unsaved inline `Tune` form discards only the unsaved edit and
   leaves the saved entry intact.
3. **Empty or first run.** Before any entry is saved, the tab shows
   `"No terms saved yet. Add a sample shorthand, acronym, or project name above, load the invented sample glossary, or capture one from a side chat."`
   with the `+ Add term` form and `"Load sample glossary"` button ready. A
   search with no matches shows `"No terms match \"<query>\"."` and a
   `Clear search` button.
4. **Denied or stuck.** There is no OS permission or password prompt. Pressing
   `Escape` or `Cancel` closes an open inline `Tune` form and returns focus to
   its `Tune` button. While saving is blocked (`readOnly` / save problem), all
   mutating controls (`Save term`, `Load sample glossary`, `Confirm`, `Tune`,
   `Remove`, `Undo`) stay disabled with the reason shown, while reading,
   searching, and `Copy Markdown` still work.
5. **The error message.** Plain words, no code jargon, never echoing blocked
   secrets:
   - Secret-like input (on typing, paste, or submit): `"That text looks like a password, token, or private key, so it was not saved. Remove the secret and try again."`
   - Duplicate term on Add: `"\"<term>\" is already in your Syntactic Index. Use Tune on that entry to update it."`
   - Invalid length or control characters: `"Terms must be 1 to 120 characters on one line, and definitions must be 1 to 1,000 characters."`
   - Workspace size limit reached: `"This workspace is at its size limit, so that glossary change was not saved. Remove older items or start a fresh workspace before trying again."`
   - Undo blocked by a newer edit on the same term: `"Can't undo that change because a newer edit replaced it."`
   - Saving blocked: `"Editing the Syntactic Index is off until saving works again."`

### B. Passage Selection Popover, Side-Chat `+ Syntactic Index`, And `Add To Parent Thread Draft`

1. **No connection.** Highlighting a passage, `Quote`, opening `Side Chat`,
   opening or saving `+ Syntactic Index`, and `Add to parent thread draft` all
   work offline. Sending inside a side chat follows normal conversation
   availability rules: if the participant is unavailable, the line above the
   message box says so and the draft stays intact.
2. **Interrupted.** Starting a side chat saves the linked session and its
   quoted draft right away, so a quit or reload restores the side chat under
   its parent with its anchor note. Closing the `+ Syntactic Index` drawer
   before Save leaves saved glossary entries unchanged; unsent text in the
   drawer is kept in `syntacticIndexDrafts[session.id]` across reload (never
   clobbering Continuity's draft or another side chat's draft) until saved or
   explicitly discarded.
3. **Empty or first run.** Selecting whitespace only, selecting inside a
   streaming reply, or dragging across two messages does not open the
   popover. Opening `+ Syntactic Index` when no shorthand candidate was
   detected opens the form cleanly with the Term box focused.
4. **Denied or stuck.** Clicking outside, clearing the selection, or pressing
   `Escape` closes the selection popover or capture drawer and returns focus.
   If the parent conversation is gone (orphan side chat), `Add to parent
   thread draft` is disabled with a plain reason while `Copy`, reading, and
   `+ Syntactic Index` still work. While saving is blocked, `Quote`,
   `More Details`, `Side Chat`, `+ Syntactic Index` save, and `Add to parent
   thread draft` stay disabled with the reason shown, while `Copy` still works.
5. **The error message.**
   - Reply still streaming: `"Wait until this reply has ended to quote, explain, or start a side chat from it."`
   - Saving blocked: `"Quoting, side chats, and Syntactic Index saves are off until saving works again."`
   - Missing parent conversation: `"The parent conversation is no longer shown, so nothing was added to its draft."`
   - Parent draft full: `"The parent draft is already at its length limit. Trim it first, or copy this reply instead."`
   - Secret-like text in `+ Syntactic Index`: `"That text looks like a password, token, or private key, so it was not saved. Remove the secret and try again."`
   - Workspace size limit reached: `"This workspace is at its size limit, so that glossary change was not saved. Remove older items or start a fresh workspace before trying again."`

## Owner Trial Checks

Added to the Desk owner trial once PR 2 and PR 3 merge (invented data only),
covering every promised behavior in **When It Goes Wrong**:

- **Empty state & sample load:** Open `CONTINUITY`, switch to
  `Syntactic Index` on an empty workspace, confirm the empty guidance and
  accurate storage banner appear, search for a non-matching query and use
  `Clear search`, then click `Load sample glossary` to load the invented
  sample set (including a tentative entry).
- **Add, 500+ char definition, search, tune, remove, undo, reload:** Add an
  invented term with a 550-character definition (verifying definitions up to
  1,000 characters work), search for it, tune its definition, remove it, click
  `Undo` to restore it, reload the Desk, and confirm it persists.
- **Unfinished Tune discard & Escape focus:** Open `Tune` on an entry, type an
  unsaved change, press `Escape` (confirm focus returns to `Tune` and the
  saved entry is unchanged); reopen `Tune`, type an unsaved change, reload,
  and confirm the saved entry is still unchanged.
- **Tentative offer in side chat, then confirmation:** Before confirming the
  loaded sample tentative entry, open a side chat whose reply mentions that
  tentative term and verify the chip offers `Confirm or tune "<term>"` rather
  than failing on duplicate `Add`; then confirm the entry (via the drawer or
  Continuity `Confirm`) and check that its `Tentative` badge clears.
- **Workspace 1 MiB size limit:** Fill a test workspace near its 1 MiB limit,
  attempt a glossary addition that would cross the limit, and confirm the
  plain size-limit refusal appears while the previous glossary and the
  editable capture draft survive intact.
- **Pre-state secret refusal:** Start typing a safe term in `+ Add term`, then
  paste a dummy token (such as `sk-1234567890abcdefghijklmnop`), confirm the
  plain no-echo refusal appears, confirm the earlier safe draft survives, and
  confirm the token is absent from saved and downloadable recovery state.
- **Markdown preview & offline copy:** Open `Preview Markdown` and click
  `Copy Markdown` both normally and while saving is blocked.
- **Isolated draft recovery across surfaces:** Start typing an unsent term in
  Continuity (`+ Add term`), navigate to a side chat, open `+ Syntactic Index`
  with a suggested term, reload the Desk, and confirm both the Continuity
  draft and the side-chat draft survived independently.
- **Selection boundaries, popover & paid-AI guard:** Select whitespace only
  and drag a selection across two messages to confirm the selection popover
  does not open; then highlight one sentence inside a finished reply, press
  `Escape` to verify popover dismissal and focus return, re-select and click
  `Quote` (appends without sending), and click `More Details` (opens a linked
  side chat with the visible explanation prompt in the draft box and never
  auto-sends on a paid/external participant).
- **Offline / unavailable participant in side chat:** With the participant
  unavailable, open a side chat, verify the availability notice shows above
  the message box and the draft stays intact while `+ Syntactic Index` save
  and `Copy` still work offline.
- **Side-chat `+ Syntactic Index` capture (with and without suggestion):**
  Inside a side chat with no detected shorthand, click `+ Syntactic Index` and
  confirm the empty form opens cleanly with the Term box focused; then in a
  side chat with a detected term, click `+ Syntactic Index`, tweak the
  pre-filled term and save it, confirm `"Saved"` appears only after storage
  confirms, and click `View in Continuity` to see it listed.
- **Parent draft append & full-draft guard:** In a side chat, click
  `Add to parent thread draft` while the parent conversation already has unsent
  text and confirm it appends below a blank line without overwriting or
  auto-sending; then fill the parent draft to its limit, click
  `Add to parent thread draft` again, and confirm the full parent draft is
  preserved and the plain limit message appears.
- **Blocked & orphan states:** Verify that when saving is blocked or the parent
  conversation is gone, the blocked actions are disabled with their plain
  reasons while `Copy` still works.

## Later, Not In This Plan

- Reading and writing the owner's real personal
  `~/.tca/syntactic-index/SYNTACTIC_INDEX.md` via `engine-helper` Contract v4
  (`si.*` operations) and native host storage.
- `Promote to thread` (forking a side chat into a standalone top-level
  conversation), `+ Memory` side-chat capture chip, `Pin to passage`,
  `+ Atlas Note`, close-rescue toast, and split-pane side-chat layout.
- Injecting Syntactic Index startup digests into local or paid AI participant
  prompts (requires explicit per-participant consent/disclosure wiring).
- `packages/clarity` "Wait—what?" UI controls using `fromClarityPreferredTerm`.

## Finish Line

In Start Desk (browser preview and native-proof build, invented data only),
the owner can manage an invented Syntactic Index under `CONTINUITY`, highlight
any passage in a finished reply to `Quote`, ask for `More Details`, or open a
`Side Chat`, capture or confirm a term via `+ Syntactic Index` in one click,
and append a side-chat reply to its parent draft without auto-sending, with
browser-safe `packages/syntactic-index`, isolated dev-boundary checks,
pre-state secret refusal, whole-workspace size checks, confirmed-only save
feedback, reload persistence, and all `When It Goes Wrong` checks verified by
automated tests and the owner trial.
