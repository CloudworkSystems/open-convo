# Engine Join, Slice 3 (One Shared Memory): The Owner's Trial

Status: Built (Dec 7, 2026): the owner ran all 11 checks on December 6 and 7, 2026 on a True Convo Test built from `main` at `f2476ae` (after #358 and the layout fix #359); every check passed. See "Results".

Builder: the Antigravity building session from the CONVO-CORE project (`cloudwork-agents[bot]` through `packages/push-gate`). Reviewers: Codex on every pull request, plus fresh Claude independent reviews. Finish line: every check in [engine-join-memory.md](engine-join-memory.md) "Owner Trial Outline" passes on a True Convo Test build from `main`, with results written into this file and `STATUS.md` marking Slice 3 built.

Use **invented work only**. True Convo Test points strictly at an isolated test safe (`~/.tca/test/memory-vault`), an isolated test memory index (`~/.tca/test/memory.db`), and the separate test Keychain service (`convo-core.memory-key.test`). It refuses the real vault (`~/.tca/memory-vault` and any subfolder), the real `memory.db`, and real Keychain mode (`--keys keychain`).

## What Leaves The Mac

Nothing. The helper runs under `NetworkBlockRule` (`(deny network*)`) and only reads/updates the isolated test safe under `~/.tca/test/`. No cloud AI service is called.

## Results

Run by the owner on True Convo Test built from `main` at `59cfcaa` (Check 6a, which caught a vertical Auto Layout collapse on an initialized empty vault) and rebuilt from `main` at `f2476ae` (the merge of the Auto Layout fix, #359, which fixed the collapse and passed all remaining checks). The engine's Contract v2 helper was built from CONVO-CORE `main` (Slices 3.1 through 3.3). The owner ran the isolated test-safe initialization himself, confirmed every UI state in True Convo Test, and reported each check to the builder, who verified process state (`pgrep`) and recorded the results here.

Trial run: December 6 and 7, 2026. Every check passed.

| Check | Result |
| --- | --- |
| 1. App to Agent | Passed: confirmed a waiting proposal in Inbox, edited it, and forgot it; live agent-side queries against the same test safe reflected each change immediately without restarting the bridge. |
| 2. Agent to App | Passed: seeded three invented proposals backed by verbatim quotes from person-authored records; Inbox displayed the exact quote, source room/line, and date for Keep, Edit, or Drop. |
| 3. Cloud, Space, and Sensitive guardrails | Passed: kept memory stayed `cloud: false` until **Allow Cloud Use** was clicked (and **Undo** reversed cloud permission); a `studio` memory stayed hidden from `workshop` until **Share** was clicked; the `sensitive` proposal required clicking **Save Sensitive**. |
| 4. History, Undo, and Trash | Passed: editing a saved memory showed previous wording in **History**; **Forget** moved it to 30-day **Trash** with `30 days left`; **Undo Forget** returned a forgotten item; **Restore** returned another trashed memory to **Memories** and **re-forgetting** it moved it back to **Trash** cleanly. |
| 5. No connection and real-vault refusal | Passed across all cases: (a) pointing `EngineHelperVault` at `~/.tca/memory-vault` or nested `~/.tca/memory-vault/sub`, or pointing `EngineHelperMemoryDb` at `~/.tca/memory.db`, showed *"Engine: not started, check test memory settings"* on Desk and the exact real-vault / real-memory-database refusal message in Memory with zero helper processes started; (b) unsetting `EngineHelperVault` or unsetting `EngineHelperMemoryDb` let **Runs…** continue cleanly in Contract v1 while **Memory…** showed *"Not set up yet..."*; (c) setting a missing helper path (`/tmp/invented-missing/main.js`) showed *"Engine: not found (tried /tmp/invented-missing/main.js)"* on Desk, kept Memory in its stale stopped state without crashing, and created no files or folders at `/tmp/invented-missing`. |
| 6. Missing vault and empty vault | Passed: (6a) pointing at an uninitialized `~/.tca/test/memory-vault` showed the plain *"initialize the test vault once before saving"* message and created zero files on disk; (6b) after initializing the empty test safe (and merging the #359 vertical layout fix), Memory opened at full height and showed *"No memories saved yet. Proposals from your agents will appear here for your Keep, Edit, or Drop."* |
| 7. Locked or damaged vault | Passed: pointing at an invented damaged vault showed the plain locked/unreadable message (*"Nothing was changed or reset"*), kept write actions disabled, and stayed closable. |
| 8. Concurrent edit (`revision-conflict`) | Passed: updating the test safe from another process while an unsaved edit sat in the draft box triggered *"Memory updated elsewhere — review the latest item and try again."* on **Save Edit** while preserving the typed draft in the box. |
| 9. Crash, stuck helper, and quit | Passed: (9a) killing the helper mid-edit kept the list marked old, preserved the unsaved draft, did not auto-restart, and recovered on manual **Retry**; (9b) `--test-stop-answering` timed out after ~5 seconds to `Engine: stopped` with zero leftover processes; (9c) quitting True Convo Test both with **Command-Q** and from the **menu bar** (*True Convo Test → Quit True Convo Test*) left zero helper or app processes running. |
| 10. Version mismatch | Passed: pointing at a Contract v1 helper replying `unsupported-version` showed version 1 vs. version 2 clearly on Desk and in Memory, closed cleanly, and left zero processes running. |
| 11. Clean wording and real app untouched | Passed: every error screen spoke plain English with no raw stack traces, SQLite errors, or Keychain output; the real True Convo app and real `~/.tca/memory-vault` were never touched. |

### Follow-Up Caught During Trial

- During Check 6b on `59cfcaa`, opening the Memory window against an initialized empty vault collapsed the window vertically (~110px) because `splitView` and scroll views lacked minimum height constraints. Fixed in #359 (`f2476ae`) with a regression test covering empty, populated, and notice layouts; the rebuilt True Convo Test passed every check cleanly.

— Antigravity, CONVO-CORE project, thread "261205 SLICE 3"
