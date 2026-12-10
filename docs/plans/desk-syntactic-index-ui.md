# Desk Syntactic Index UI: Selection Actions, Side-Chat Capture, And Continuity Viewer

Status: Draft (December 10, 2026): proposed, not approved.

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
  and `test:native-proof`) passing, Codex and the independent review clean on
  the latest commit, the coordinator's plan check passing, and the owner trial
  checks passing on invented sample data in Start Desk.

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

1. **Single engine, zero duplicated glossary rules.** `apps/desk/` imports
   `packages/syntactic-index/src/index.mjs` directly for parsing, rendering,
   term normalization, lookup, first-use flag detection, secret refusal, and
   `applyOperation` (`capture`, `tune`, `remove`, `undo`). `apps/desk/` never
   re-implements regexes, secret rules, or Markdown table parsing.
   - `apps/desk/vite.config.ts` adds only the exact
     `../../packages/syntactic-index/src` directory (resolved from `appRoot`,
     never the repository root) to `server.fs.allow`, keeping `fs.strict: true`
     and every existing `fs.deny` rule unchanged.
   - Strict TypeScript declarations live in a small typed adapter
     (`apps/desk/src/domain/syntactic-index.ts` and declaration module) so
     `npm run typecheck`, `npm run build`, and `npm run build:native-proof`
     bundle with zero `any` types and zero new npm dependencies.
2. **Invented data only; no real personal files or Mac protected-store edits.**
   Like `MemoryPage.tsx` and the rest of the Desk browser preview, all entries
   in this plan are invented sample terms saved in the Desk store
   (`DeskState`). Real `~/.tca/syntactic-index/SYNTACTIC_INDEX.md` storage
   stays outside this plan until native `engine-helper` Contract v4 arrives.
   - `DeskState` gains two **optional** top-level fields:
     `syntacticIndex?: SyntacticIndexState` (matching the exact `schemaVersion: 1`
     state shape of `packages/syntactic-index/src/index.mjs`) and
     `syntacticIndexDraft?: SyntacticIndexDraft` (recoverable unsent capture
     form).
   - Both fields remain absent on earlier saves and on fresh revision-0 seeds;
     opening Continuity never mutates state to initialize them. Existing
     `apps/mac` `ProofStore.swift` opaque workspace persistence and shared
     fixtures stay valid without touching any `CODEOWNERS`-protected Mac file.
   - `apps/desk/src/domain/validation.ts` validates both optional fields
     strictly on load (schema version, categories, normalized terms, statuses,
     hard bounds from `packages/syntactic-index`, no secret-like strings, valid
     ISO timestamps not after `state.updatedAt`, and valid `log` entries).
3. **Human click writes; side-chat AI stays read-only.** Side chats never
   auto-write to `syntacticIndex`, `memories`, or parent drafts. Every
   Syntactic Index capture, confirmation, edit, removal, or undo in the Desk
   runs with `actor: "person"` and `actorId: "person"` only after an explicit
   human submit/click.
4. **No silent spending and truthful context.**
   - Saving or editing a Syntactic Index entry never sends data to any model,
     never adds an outside permission, and never injects hidden text into a
     conversation prompt.
   - `Quote` and `Add to parent thread draft` append visible, editable quote
     blocks to the parent draft box and never auto-send, keeping the composer's
     send-disclosure line and length limit truthful (`desk-message-actions.md`
     Rule 3).
   - `More Details` starts a linked side chat seeded with the selected passage
     and a plain-English clarification prompt. In demo mode (no model
     connected) or when an already-available local/free participant requires no
     consent step, it may submit that prompt immediately. For any paid or
     external participant (or whenever confirmation is pending, availability is
     unconfirmed, or saving is blocked), `More Details` places the prompt in
     the side-chat draft box and waits for the owner to click Send so no money
     is spent and no text leaves the Mac without explicit Send.
5. **Read-only and unsaved states (`desk-message-actions.md` Rule 6).** While
   saving is paused or blocked (`saveBlockedReason` / `readOnly`), every
   action that changes saved state (`+ Add term`, `Confirm`, `Tune`, `Remove`,
   `Undo`, `Quote`, `More Details`, `Side Chat`, `+ Syntactic Index` save, and
   `Add to parent thread draft`) stays disabled with a plain reason shown.
   Reading, searching, `Copy`, and `Copy Markdown` still work.
6. **Keyboard and screen-reader accessible.** Every tab, form, selection
   action, side-chat chip, and inline edit control is reachable by keyboard,
   announces saves/confirmations/errors via polite live regions, and restores
   focus to its trigger when closed with `Escape` or Cancel.

## What The Owner Gets

### Surface 1: Continuity -> Syntactic Index Viewer And Editor

Under the existing top-level `CONTINUITY` (`memory`) route (no fourth
top-level rail item), the Desk adds a compact two-tab bar at the top of the
page:

- **Chosen memories** (existing `MemoryPage.tsx`, unchanged behavior)
- **Syntactic Index** (new `SyntacticIndexPage.tsx`)

The `Syntactic Index` tab contains:

1. **Storage banner:** matching `MemoryPage.tsx`:
   - Browser preview: `"Invented-data preview · unencrypted browser storage. No live personal glossary file or AI model is connected."`
   - Native proof mode: `"Invented native workspace · private use unavailable. No live personal glossary file or AI model is connected."`
2. **Search and category filter:** a search input backed by
   `packages/syntactic-index` `lookupTerm` plus normalized substring matching
   across terms and definitions, paired with an `All categories` / 6-category
   filter (`Acronyms & Abbreviations`, `Proper Nouns & Codenames`,
   `Agents & Personas`, `Ecosystem Components`, `File Paths`, `Conventions`).
3. **Add term form:** Term, Category (default `Acronyms & Abbreviations`), and
   Definition fields backed by recoverable `syntacticIndexDraft` (with
   `data-preview-refresh-hold` while non-empty), saving via `applyOperation`
   with `kind: "capture"`, `status: "active"`, `source: "manual"`.
4. **Grouped glossary cards:** entries grouped in the six canonical section
   headings in fixed order (hiding empty sections when at least one entry
   exists). Each entry shows:
   - Term, definition, category, source label, and a visible `Tentative` badge
     when `status === "tentative"`.
   - **Confirm** button on tentative entries (promotes `tentative` to `active`
     via `tune`).
   - **Tune** button opening an inline edit form for term, category, and
     definition (`applyOperation` `tune`).
   - **Remove** button (`applyOperation` `remove`).
   - **Undo** button when the latest non-undone log record for that term (or
     the most recent removal in the section banner) can be undone via
     `applyOperation` `undo`.
5. **Preview Markdown disclosure:** a collapsible `<details>` block showing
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
     `selection` excerpt) seeded with the selected passage and a plain-English
     explanation request (auto-sending only under Rule 4's zero-cost/local
     guard; otherwise ready in the draft box for Send).
   - **Side Chat:** opens a linked side chat (`sideOf` with optional
     `selection` excerpt) seeded with the selected passage quoted in the draft
     and focuses `#message-draft`. Submitting an unmodified quote-only draft
     applies the same plain-English explanation prompt under Rule 4.
2. **Side-chat `+ Syntactic Index` capture chip:** Inside the side-chat anchor
   footer (`Conversation.tsx`, visible only when `session.sideOf` is present),
   a quiet `+ Syntactic Index` button opens an inline capture drawer:
   - Pre-fills Term, Category, and Definition when `detectFirstUseFlags` from
     `packages/syntactic-index/src/index.mjs` finds a candidate in the latest
     finished side-chat reply or quoted passage; otherwise pre-fills Term from
     a short selection (up to 80 characters) and focuses the first empty field.
   - **Deterministic nudge only:** when `detectFirstUseFlags` finds a candidate
     term in the latest finished side-chat reply that is not yet active in
     `state.syntacticIndex`, the chip highlights softly with
     `Add "<term>" to Syntactic Index`. No modal auto-opens and nothing
     auto-saves.
   - Saving calls `si-capture` (`actor: "person"`, `status: "active"`,
     `source: "slash_si"`), shows `"Saved \"<term>\" to Syntactic Index"` with
     a `"View in Continuity"` link, and leaves the parent conversation's
     context untouched.
3. **`Add to parent thread draft` action:** Under each finished assistant
   reply inside a side chat (`session.sideOf` present), a compact button beside
   `Copy` labeled `Add to parent thread draft` (tooltip
   `Add to "<parent title>" draft`) appends that reply (or an active
   selection inside it) as an editable quote block at the end of
   `state.drafts[parentSessionId]`, separated by a blank line so existing
   unsent text in the parent draft is never overwritten. Shows a brief
   confirmation (`Added to "<parent title>" draft`) and never auto-sends.

## Proposed Pull Requests, In Order

1. **PR 1 — Plan** (this document, `docs/plans/desk-syntactic-index-ui.md`).
2. **PR 2 — Desk Syntactic Index domain state and Continuity viewer.**
   - Wire `packages/syntactic-index/src/index.mjs` into `apps/desk/` with
     narrowed `vite.config.ts` `server.fs.allow` and strict TypeScript types.
   - Add optional `syntacticIndex` and `syntacticIndexDraft` to `DeskState`,
     strict `validation.ts` checks, and `DeskCommand` handlers delegating to
     `applyOperation`.
   - Build `SyntacticIndexPage.tsx` under the `CONTINUITY` (`memory`) route
     alongside `MemoryPage.tsx` (tabs: `Chosen memories`, `Syntactic Index`).
   - Add unit tests (`apps/desk/tests/foundation/syntactic-index.test.ts`),
     Playwright browser tests covering add, search, confirm tentative, tune,
     remove, undo, secret refusal, persistence across reload, and read-only
     save-blocked behavior, and `npm run test:native-proof`.
3. **PR 3 — Selection popover, side-chat `+ Syntactic Index` capture, and `Add to parent thread draft`.**
   - Extend `Session.sideOf` with optional `selection?: string` (validated in
     `validSideChatLinks` and `validation.ts` with a length bound).
   - Add passage selection popover (`Quote`, `More Details`, `Side Chat`) on
     finished assistant messages in `Conversation.tsx` and `RunTranscript.tsx`.
   - Add the side-chat `+ Syntactic Index` capture chip/drawer with
     deterministic `detectFirstUseFlags` pre-fill/nudge and `Add to parent
     thread draft` beside `Copy` under side-chat replies.
   - Add unit and Playwright browser tests verifying selection boundaries,
     paid-participant non-auto-send guard, append-only parent draft preservation,
     secret refusal without echo, orphan side-chat handling, and save-blocked
     guards.

Each implementation pull request updates `STATUS.md`.

## When It Goes Wrong

The five questions of [when-it-goes-wrong.md](when-it-goes-wrong.md) for both
Desk surfaces:

### A. Continuity -> Syntactic Index Viewer And Editor

1. **No connection.** Doesn't require a connection: `packages/syntactic-index`
   runs locally inside the Desk with zero network calls. Searching, adding,
   confirming, tuning, removing, undoing, and copying Markdown all work
   offline.
2. **Interrupted.** Every confirmed save, tune, removal, or undo writes to the
   Desk store immediately, so quitting, reloading, or sleeping keeps the saved
   glossary. An unsent `+ Add term` draft is saved in `syntacticIndexDraft`
   and restored on reload (holding automatic preview refresh while active).
   Closing or reloading midway through an unsaved inline `Tune` form discards
   only the unsaved edit and leaves the saved entry intact.
3. **Empty or first run.** Before any entry is saved, the tab shows
   `"No terms saved yet. Add a sample shorthand, acronym, or project name above, or capture one from a side chat."`
   with the `+ Add term` form ready. A search with no matches shows
   `"No terms match \"<query>\"."` and a `Clear search` button.
4. **Denied or stuck.** There is no OS permission or password prompt. Pressing
   `Escape` or `Cancel` closes an open inline `Tune` form and returns focus to
   its `Tune` button. While saving is blocked (`readOnly` / save problem), all
   mutating controls (`Save term`, `Confirm`, `Tune`, `Remove`, `Undo`) stay
   disabled with the reason shown, while reading, searching, and
   `Copy Markdown` still work.
5. **The error message.** Plain words, no code jargon, never echoing blocked
   secrets:
   - Secret-like input: `"That text looks like a password, token, or private key, so it was not saved. Remove the secret and try again."`
   - Duplicate term on Add: `"\"<term>\" is already in your Syntactic Index. Use Tune on that entry to update it."`
   - Invalid length or control characters: `"Terms must be 1 to 120 characters on one line, and definitions must be 1 to 500 characters."`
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
   before Save changes nothing; unsent text in the open drawer is kept in
   `syntacticIndexDraft` across reload until saved or explicitly discarded.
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

## Owner Trial Checks

Added to the Desk owner trial once PR 2 and PR 3 merge (invented data only):

- Open `CONTINUITY`, switch to `Syntactic Index` on an empty workspace, and
  confirm the empty guidance and invented-data storage banner appear.
- Add an invented term, search for it, tune its definition, remove it, and
  click `Undo` to restore it; reload the Desk and confirm it persists.
- Confirm a tentative entry and check that its `Tentative` badge clears.
- Paste a dummy token (such as `sk-1234567890abcdefghijklmnop`) into Add term
  and confirm the plain secret refusal appears without echoing the token.
- Open `Preview Markdown` and click `Copy Markdown` both normally and while
  saving is blocked.
- Highlight one sentence inside a finished reply, use `Quote`, and confirm the
  excerpt appends to the draft without sending.
- Highlight a shorthand phrase in a reply, click `More Details`, and confirm a
  linked side chat opens with the quoted passage (and never auto-sends on a
  paid/external participant).
- Inside that side chat, click `+ Syntactic Index`, tweak the pre-filled term
  and save it, then click `View in Continuity` and verify it appears.
- In a side chat, click `Add to parent thread draft` on a reply while the
  parent conversation already has unsent text, and confirm the reply appends
  below a blank line without overwriting the existing draft or auto-sending.
- Verify that when saving is blocked or the parent conversation is gone, the
  blocked actions are disabled with their plain reasons while `Copy` still
  works.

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
`Side Chat`, capture a term via `+ Syntactic Index` in one click, and append
a side-chat reply to its parent draft without auto-sending, with all rules,
secret refusals, reload persistence, and `When It Goes Wrong` checks verified
by automated tests and the owner trial.
