# Inline Progressively Passive Permissioning (PPP) Decision Cards

Status: Draft (December 5, 2026): proposed for owner review after design choices D4 and D5 (December 5, 2026); not yet merged or started.

Builder: a Desk building session, starting only once the build reaches PLAN.md step 6 / engine join slice 4 (or a separate owner-approved revision of PLAN.md moves Phase 1 UI earlier), active `apps/desk` and `apps/mac` claims clear, and `main` is current. Reviewers: Codex on every push, plus an independent review (GrokBot, or a fresh Claude review standing in), and a coordinator check against this plan. Finish line: under "Finish Line" below.

## In Plain Words

When an agent needs a human decision today, the owner faces either raw Terminal prompts or long blocks of chat prose. Progressively Passive Permissioning (PPP) makes routine decisions fast without surrendering control:

1. **Pre-selected leans first, zero silent writes:** The agent presents a compact decision card (or batch pile of cards) inside the conversation with its recommended lean pre-selected on each item. Nothing executes until the owner confirms with one click, or leaves the pile alone.
2. **Trust is earned on routine work only:** When the owner confirms the agent's lean cleanly several times in a row (`earnAfter`), low-risk routine continuations can graduate into a visible countdown window (`settleHours`) where silence counts as approval under a standing rule, with one-tap override before the timer ends and one-tap **Object** after the fact.
3. **High-risk actions always stop:** Spending, external sending or publishing, credential access, widening a sandbox folder or network boundary, cloud memory sharing, interrupts, agent-added work, revision results, and closing a job never go passive and always wait for explicit confirmation.

## Where This Sits

- [PLAN.md](../../PLAN.md) stays the authority on build order. This plan does not alter `PLAN.md`: Phase 1 (invented-data Desk UI) and Phase 2 (engine and ledger wiring) align with step 6 (agents working together, [durable-agents.md](../design-notes/durable-agents.md)) and engine join slice 4 (unified Decision Inbox and safety fence), unless the owner first approves a separate `PLAN.md` revision moving Phase 1 earlier.
- Reuses [packages/approval-ledger](../../packages/approval-ledger/README.md) unchanged as the record of human versus standing-rule approvals, and pairs with the Nexus Navigator sidebar controls plan (`Needs you` status, unread dots, `Auto Pin`, and scheduled automations).
- Follows [docs/foundations.md](../foundations.md): explicit approval gates and visible standing rules (principle 1), truthful status words (principle 2), showing is not permitting (principle 9), fail closed and save first (principle 7), and durable session provenance (principle 17).
- Uses invented data only until step 2's owner trial passes, with no new outside hosts, network calls, or third-party dependencies.

## What The Owner Gets

### 1. Conversation Surface: One Card Grammar, Two Layouts

Rendered inline inside `apps/desk/src/features/Conversation.tsx`, using one consistent card frame:

1. **Batch Decision Pile (multi-item triage):**
   - Header (`<Pile title> — N items`) plus one-line rule caption (`"Tap a choice on each card, then confirm below. Defaults are set to my leans. Nothing changes until you confirm."`).
   - Stacked item cards, each showing: bold title, 2 to 3 lines of plain-English impact, and mutually exclusive choice pills with the agent's lean pre-selected. Selecting a choice other than the lean opens an optional one-line `"Why? (optional)"` input without blocking submission.
   - One bottom confirmation bar: **`Record these choices`** (submits the entire pile in one atomic decision) and **`Leave the whole pile for now`** (defers safely with zero side effects).

2. **Single Decision Card (chunk review, fence ask, or single action):**
   - Plain title, short summary of what finished or what access is requested, and action pills (`Approve`, `Revise` with a required short note, `Park`, `Reject`, or exact scope choices).
   - **Exactly one PPP status banner:**
     - **Hard stop (always waits):** `"Always waits for you because <plain reason>."` Never shows a settle countdown.
     - **Earning trust (active):** `"I lean toward <choice>. Passive mode is not earned yet (<streak> of <earnAfter> right in a row). Nothing runs until you confirm."`
     - **Settling (passive earned):** `"I lean toward <choice>. If you do nothing, this goes ahead at <time> under your standing rule."` Shows **`Confirm now`**, **`Override`**, **`Park`**, and an inline **`Pause passive mode`** switch.

### 2. Right Rail: Tabbed Trust & Activity Inspector

Upgrades `apps/desk/src/features/GoalPanel.tsx` with four compact icon tabs at the top of the right rail:

1. **Activity (default):** Existing folder and session intent plus a chronological activity log (`Today`, `Yesterday`, dates) distinguishing direct owner decisions from actions that advanced passively under a standing rule. Every passively settled item includes an inline **`Object`** button that records a correction, resets `streak` to `0`, and raises a hard stop if queued work remains.
2. **Trust & Rules (shield):** Displays the session or job's PPP settings (`earnAfter` 0–20, `settleHours` 0–168, `askEveryChunk` 0–1, `approvalHours` 1–24), current right-in-a-row `streak`, active sandbox/fence scope, and one-click **`Pause passive mode`** or **`Revoke standing rule`**. This tab inspects, narrows, or revokes rules; it never silently widens access.
3. **Scheduled (clock, Phase 3):** Lists upcoming scheduled runs for this folder or space (for example `"Morning briefing · in 13 min · Daily"`) with Pause and Skip controls once connected to scheduled triggers.
4. **Memories (fingerprint, Phase 3):** Read-only view of memories scoped to the current Space or folder plus pending Noticed corrections awaiting explicit owner confirmation in `CONTINUITY`.

### 3. Sidebar Signals (Integration With Nexus Navigator)

- A session holding an unanswered **Hard stop** or **Active** PPP card reports **`Needs you`** status (triggering unread indicator and optional `Auto Pin` once Nexus Navigator Stage 2 is present).
- A session holding a **Settling** PPP card shows a compact countdown indicator so the owner can inspect or override before `settlesAt`.
- Clicking **`Object`** in the right rail immediately returns an active job to **`Needs you`** and resets `streak` to `0`.

## Card States, Transitions, And Rules

1. **Card lifecycle states:**
   - `pending-hard-stop` -> transitions only via direct owner action (`confirmed`, `deferred`, or `withdrawn` if the underlying plan changed before confirmation).
   - `pending-active` -> transitions via direct owner action (`confirmed`, `deferred`, or `withdrawn`).
   - `settling` -> transitions via direct owner action (`confirmed`, `deferred`), owner pause (`pending-active`), expiry/plan change (`withdrawn` -> new `pending-hard-stop`), or clock reaching `settlesAt` without opposition (`settled-passive`).
   - `settled-passive` -> may transition to `objected` via the owner's **`Object`** action in the right rail.
   - `confirmed`, `deferred`, `objected`, `expired`, and `withdrawn` are terminal display records kept in the conversation log with their exact choices and timestamps.
2. **Immutable hard-stop floor:** A card is forced to `pending-hard-stop` (`settlesAt = null`) whenever it involves spending or paid fallback, external sending or publishing, credentials or Keychain access, widening folder or network fence boundaries, cloud memory sharing, irreversible deletion, an interrupted/crashed run, agent-added work, a revision result, closing a job, or a batch pile with no prior earned rule.
3. **Honest ledger attribution and digest lock:**
   - Every direct owner confirmation in the Desk UI writes a `source: 'person'` answer to `approval-ledger` bound to an exact `planDigest` and `expiresAt`.
   - Every passive continuation after `settlesAt` writes `source: 'system'` (`standing-rule`), never `source: 'person'`, and verifies `planDigest` before execution. If the plan changed or `approvalHours` elapsed, execution is refused and a fresh `pending-hard-stop` card is raised.
4. **Correction capture:** Whenever the owner picks a choice other than the card's pre-selected lean, or clicks **`Object`** on a `settled-passive` item, the Desk records `{ cardId, itemId?, predicted, chose, words?, at }` and resets `streak = 0`. In Phase 3, corrections are surfaced as Space-bounded unconfirmed Noticed memory proposals and never activate without explicit owner Save.
5. **Human-only authority:** No agent tool, MCP call, or prompt text may confirm a card, toggle `askEveryChunk` off, lower `earnAfter`, or claim an approval.
6. **Keyboard and accessibility:** Every pill, batch confirmation button, right-rail tab, `Pause passive mode` switch, and `Object` button is reachable by keyboard (`Tab`, `Enter`, `Space`, arrow keys within radio pill groups), announces state changes via polite live regions, and preserves focus cleanly on submit or cancel.

## Storage And Schema Boundaries

1. **Optional `DeskState` records (legacy-safe):** Phase 1 adds strictly optional `decisionCards?: DecisionCard[]` and `decisionCorrections?: DecisionCorrection[]` validated via `withOptional` in `apps/desk/src/domain/validation.ts`, with bounded text limits matching `WORKSPACE_TEXT_LIMIT_BYTES`. Pre-existing workspaces and all `apps/desk/tests/fixtures/*.json` files have neither field and load untouched with zero migration writes and zero `apps/mac` changes.
2. **Draft selections before confirm stay recoverable without executing:** Changing pills inside a pending Batch Decision Pile updates only the card's pending selection draft; nothing executes and no `approval-ledger` answer is written until **`Record these choices`** is clicked.
3. **Read-only guard:** While the Desk has a save problem (`readOnly`), decision cards and right-rail tabs remain readable, while **`Record these choices`**, **`Approve`**, **`Revise`**, **`Park`**, **`Reject`**, **`Object`**, and **`Pause passive mode`** stay disabled with a plain explanation until saving recovers. No confirmation is ever kept in memory only.

## Pull Requests, In Order

1. **PR 1 — Plan (this document):** Merges on the owner's quoted yes. Touches no code, `PLAN.md`, or claimed files.
2. **PR 2 — Phase 1 (Desk UI and invented-data PPP flow):** Gated on reaching [PLAN.md](../../PLAN.md) step 6 / engine join slice 4 (or a separate owner-approved `PLAN.md` revision moving Phase 1 earlier), active `apps/desk` and `apps/mac` claims clearing, and local `main` being fast-forwarded. Adds `apps/desk/src/domain/decision-cards.ts`, inline Batch Pile and Single PPP Decision Cards in `Conversation.tsx`, right-rail `Activity` and `Trust & Rules` tabs in `GoalPanel.tsx`, strict validation via `withOptional`, and unit plus Playwright browser tests on invented data. Zero changes to `apps/mac` or existing shared fixtures.
3. **PR 3 — Phase 2 (Engine Join Slice 4 — Unified Decision Inbox):** Connects Desk decision cards to `packages/approval-ledger`, durable-work chunk reviews, and safety-fence ask-for-more prompts (`extra folder`, `internet post`, `key broker first use`) through the joined engine helper, keeping `source: 'person'` strictly human-triggered.
4. **PR 4 — Phase 3 (Memory proposals and Scheduled tasks):** Routes override corrections into Space-bounded unconfirmed Noticed memory proposals (after Join Slice 3) and wires scheduled triggers into the right-rail `Scheduled` tab and `Memories` tab (after Join Slice 5/6).

Each code pull request updates [STATUS.md](../../STATUS.md).

## When It Goes Wrong

Answering the five questions of [when-it-goes-wrong.md](when-it-goes-wrong.md):

1. **No connection:** Reviewing pending decision cards, overriding pre-selected leans, deferring a pile, pausing passive mode, and objecting to a passive action all run locally and need no network or AI model. If a model or external service is offline when the owner confirms a card that needs it, the confirmed choice stays recorded and the follow-up run reports that the model is offline without losing the decision or double-running.
2. **Interrupted:** If the app quits, crashes, or the Mac sleeps while the owner has adjusted pills in a Batch Decision Pile without clicking **`Record these choices`**, nothing executes and the pending card reopens intact (retaining saved draft pill selections if saved, or clean defaults if not). If the Mac sleeps past a `settling` card's `settlesAt` time, passive settlement runs only for eligible low-risk continuations whose `planDigest` still matches, records `source: 'system'`, and shows in the right rail with **`Object`**; hard-stop cards always remain waiting after any interruption.
3. **Empty or first run:** On a fresh session with no decision cards, no passive history, and no scheduled tasks, the conversation shows its normal empty state and the right-rail tabs show plain single-line states (for example `"No decisions waiting."`, `"Passive mode is off until earned."`, and `"No scheduled tasks for this folder."`) with no phantom badges.
4. **Denied or stuck:** If an approval expires (`approvalHours` elapsed), the underlying plan changes (`planDigest` mismatch), or `approval-ledger` reports tampered/corrupt state, execution is refused fail-closed, the stale card is marked `expired` or `withdrawn`, and a plain message explains what happened and offers a fresh review (or ledger recovery). While the Desk is read-only after a save failure, all action buttons stay disabled with a plain reason while the owner can still read cards, switch tabs, and navigate away.
5. **The error message:** Plain words with no internal field names or stack traces, for example: `"Decision actions are off until saving works again."`, `"This plan changed since you reviewed it, so nothing ran. Review the updated card to continue."`, `"This approval expired before it was used. Review again to run."`, and `"The approval record needs attention before anything can run."`

## Finish Line

1. `npm run check` (unit tests, type-check, build, and Playwright browser tests) passes in `apps/desk` for Phase 1 with zero changes to `apps/mac` or `apps/desk/tests/fixtures/`, and Phase 2 passes both Desk and `approval-ledger` verification tests.
2. Owner trial checks (one check for every behavior promised above and in "When It Goes Wrong"):
   - **Legacy workspace compatibility:** Open a pre-Phase-1 workspace with no `decisionCards` field; confirm it loads cleanly with zero migration writes and zero phantom badges.
   - **Batch Decision Pile:** Open a sample 4-item pile with pre-selected leans, change one item's choice with an optional note, verify nothing executes before confirmation, then click **`Record these choices`** and confirm all 4 choices and the 1 override correction save atomically; repeat on a second pile with **`Leave the whole pile for now`** and confirm zero changes occur.
   - **Hard-stop vs earning vs settling cards:** Verify a hard-stop card shows `"Always waits for you..."` with no timer, an earning card shows `<streak> of <earnAfter>` and waits, and a settling card shows its countdown, lets **`Pause passive mode`** switch it back to active wait, and logs `source: 'system'` when settled unopposed.
   - **Right-rail `Object` and streak reset:** Click **`Object`** on a passively settled item in the right rail; confirm a correction is recorded, `streak` resets to `0`, and queued work returns to **`Needs you`**.
   - **No connection / offline model:** Go offline (or stop Ollama); verify cards can still be inspected, deferred, paused, and objected to locally, and confirming a card whose model is offline keeps the decision without double-running.
   - **Interrupted (quit, crash, sleep):** Adjust pills in a pending pile without confirming, then quit and reopen; confirm nothing executed and the card reopens cleanly. Verify a hard-stop card remains waiting after sleep/reopen and a passively settled item appears in the right rail with **`Object`**.
   - **Empty or first run:** Open a fresh workspace with zero cards and zero scheduled tasks; confirm clean plain-language empty states in the right-rail tabs.
   - **Expired approval, changed plan, and read-only save state:** Trigger (a) an expired approval, (b) a changed `planDigest`, and (c) a read-only save failure; verify each fails closed with its plain message, blocks execution/confirmation, and keeps cards readable and navigation unstuck.
   - **Keyboard access:** Complete a full Batch Decision Pile override + confirm and switch all right-rail tabs using keyboard navigation only.

— Antigravity (TCA Prime), PPP Decision Cards design thread
