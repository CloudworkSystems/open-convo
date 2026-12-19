# Engine Join: The Owner's Trial

Status: Built (Dec 5, 2026): the owner ran it on December 3 and 5, 2026 on a
True Convo Test built from `main` at `33d09d6`; every check passed. See
"Results".

Builder: the Claude building session from the CONVO-CORE project. Reviewers:
Codex, plus the independent review. Finish line: every check below passes on
a True Convo Test build from `main`, with the results written into this
file, and STATUS.md marks the engine join's slices 1 and 2 done.

Use **invented work only**. The job diary Test reads is a plain file, so
nothing private goes into a job's title. Test never reads the engine's real
diary (`~/.tca/trace.db`): it refuses to start if pointed at it.

## What Leaves The Mac

Nothing. The helper runs with its network blocked and only reads the test
diary. The one job you run in check 3 uses the engine's free echo worker,
which makes no request to any AI service.

## Before You Start (Once)

Each line is one Terminal command. Press Return after each.

1. Build the engine's helper. It prints nothing when it works.

   ```bash
   cd ~/CONVO-CORE/tca/bridge && npm run build
   ```

2. Make the folder for the test diary. It prints nothing.

   ```bash
   mkdir -p ~/.tca/test
   ```

3. Tell True Convo Test where Node is. It prints nothing.

   ```bash
   defaults write com.trueconvo.voice-cursor.test EngineHelperNode "$(command -v node)"
   ```

4. Tell it where the helper is. It prints nothing.

   ```bash
   defaults write com.trueconvo.voice-cursor.test EngineHelperScript "$HOME/CONVO-CORE/tca/bridge/dist/helper/main.js"
   ```

5. Tell it where the test diary is. It prints nothing.

   ```bash
   defaults write com.trueconvo.voice-cursor.test EngineHelperLogbook "$HOME/.tca/test/trace.db"
   ```

6. Quit True Convo Test if it is open, and open it again. Open the Desk.

## The Checks

1. **Running.** The Desk window has a line reading "Engine: running" with a
   version in brackets.
2. **Nothing left behind.** Open Activity Monitor and search for `main.js`.
   One `node` process shows while Test runs. Then, three times: quit Test
   from its menu, quit with Command-Q, and force quit it from Activity
   Monitor, reopening Test in between. Each time the `node` process is gone
   within ten seconds.
3. **A job shows up.** Press "Runs…" on the Engine line. With no jobs yet it
   reads "No jobs have run yet". Then run one invented job into the test
   diary (one command; it takes a few seconds and ends at a step that waits
   for approval, which is fine):

   ```bash
   cd ~/CONVO-CORE/tca/bridge && mkdir -p /tmp/invented-job && TCA_TRACE_DB="$HOME/.tca/test/trace.db" ./node_modules/.bin/tsx scripts/recipe.mts scout "Look around this invented folder" --workdir /tmp/invented-job --lane muse-echo
   ```

   Within a few seconds the job appears in the Runs window. Click it: its
   steps show, each with passed or failed. No prompt, reply or command
   output appears anywhere.
4. **The real diary is refused.** Run this, then press Retry on the Engine
   line after quitting and reopening Test:

   ```bash
   defaults write com.trueconvo.voice-cursor.test EngineHelperLogbook "$HOME/.tca/trace.db"
   ```

   The line reads "Engine: not started, set a test logbook", and no `node`
   process starts. Put the test diary back with step 5 of "Before You
   Start", then press Retry: the line reads running again.
5. **Not found.** Set a wrong helper path, then press Retry after the engine
   is stopped (force quit the `node` process in Activity Monitor first):

   ```bash
   defaults write com.trueconvo.voice-cursor.test EngineHelperScript "/tmp/invented-missing/main.js"
   ```

   The line reads "Engine: not found" with that path. Put the right path
   back with step 4 of "Before You Start" and press Retry.
6. **Stopped, old list kept.** With the Runs window open and a job showing,
   force quit the `node` process in Activity Monitor. The line reads
   "Engine: stopped". The Runs window keeps its list and says it is from
   earlier. Nothing restarts by itself. Press Retry, then Refresh: the
   line reads running and the note goes.
7. **Empty.** Point the diary at a file that doesn't exist yet, quit and
   reopen Test, and open Runs:

   ```bash
   defaults write com.trueconvo.voice-cursor.test EngineHelperLogbook "$HOME/.tca/test/empty.db"
   ```

   It reads "No jobs have run yet", with one sentence on what a job is. Put
   the test diary back with step 5 of "Before You Start".
8. **Stuck.** Make the helper stop answering, then quit and reopen Test:

   ```bash
   defaults write com.trueconvo.voice-cursor.test EngineHelperStopAnswering -bool true
   ```

   After about five seconds the line reads "Engine: stopped", and no `node`
   process is left. Then switch it back and press Retry:

   ```bash
   defaults delete com.trueconvo.voice-cursor.test EngineHelperStopAnswering
   ```
9. **Plain words.** None of the lines above showed a raw error.
10. **The real app is unchanged.** Open the real True Convo: its Desk window
    has no Engine line and no Runs button, and no `node` process starts.

11. **Version mismatch** (added December 5, after the first ten ran: the
    plan promises this behaviour, so it gets a check). Point Test at an
    invented helper that says it speaks contract version 2, and open Test
    and its Desk. The line reads "Engine: its version 2 doesn't match this
    app's version 1", with a line under it saying to update the engine or
    the app and that nothing was asked of the engine. No helper process is
    left running. Put the real helper's path back and press Retry: running.

## Results

Run by the owner on a True Convo Test built from `main` at `33d09d6` (the
merge of pull request 6, #345) with the packaging script's test identity,
opened from its own folder, never installed. The engine's helper was built
from the engine's repository at `7c58958` into `~/.tca/engine-helper`, so
check settings pointed there rather than at the path in "Before You Start".
The builder did the "Before You Start" steps and gave the owner each command.
The owner reported what he saw to the builder, who recorded it here.

Part 1, December 3, 2026. The owner reported every check as expected.

| Check | Result |
| --- | --- |
| 1. Running | Passed: "Engine: running (0.1.0)" with the Runs button. |
| 2. Nothing left behind | Passed all three ways: quit from the menu (December 3), a force kill (December 5) and Command-Q with the Desk window in front (December 5; the app closed at once). No helper process was left ten seconds later. |
| 3. A job shows up | Passed: "No jobs have run yet" first; then one invented job, run with the free echo worker, appeared by itself within seconds, with its one step marked failed (the echo worker cannot do the work, as expected). No prompt, reply or command output was shown. |

Part 2, December 5, 2026. The owner reported every step as expected.

| Check | Result |
| --- | --- |
| 4. The real diary is refused | Passed: "Engine: not started, set a test logbook", and no helper started. |
| 5. Not found | Passed: "Engine: not found (tried /tmp/invented-missing/main.js)". |
| 6. Stopped, old list kept | Passed: "Engine: stopped" with Retry; the Runs window kept its job under a line saying the list was from earlier; nothing restarted by itself. |
| 7. Empty | Passed: with a diary that did not exist yet, "No jobs have run yet" with the sentence on what a job is. |
| 8. Stuck | Passed: "Engine: starting", then "Engine: stopped" after about five seconds, and no helper left. |
| 9. Plain words | Passed: the owner saw only plain sentences, never a raw error. |
| 10. The real app is unchanged | Passed: the real True Convo's Desk had no Engine line and no Runs button, and no helper started. |
| 11. Version mismatch | Passed: with an invented helper claiming contract version 2, the line read "Engine: its version 2 doesn't match this app's version 1" with its line on what to do; the helper was closed, not left running; with the real helper's path back, Retry returned to running. |

Two things the trial showed that the checklist above did not say:

- A Runs window opened while the engine is stopped, before any list has
  loaded, says the engine isn't running and what to press. It does not claim
  "No jobs have run yet". That is the intended behaviour; check 6 needs the
  list loaded before the helper is stopped.
- While True Convo Test runs, two processes carry the helper's path: the
  supervisor and the helper. Both go when the app quits or is killed.

One thing the owner met that is not part of this plan: on December 5 True
Convo Test held him up while the real True Convo was running, and he force
quit the real app in Activity Monitor to go on. Looked into afterwards
(correction, December 5): this is the test copy's own warning, working as
built. When the real app is running, True Convo Test shows "Quit True Convo
before testing", because both apps answer the same dictation shortcut, and
it waits for OK; it never quits or signals the real app itself
(`watchForRealAppIfTestCopy` in `main.swift`). An earlier version of this
note said the two ran side by side on December 3. That was not checked: the
real app was most likely not running that day.

— Claude, CONVO-CORE project, thread "Join slices 1 and 2"
