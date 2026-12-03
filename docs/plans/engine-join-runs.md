# Engine Join, Slices 1 And 2: The Engine Helper And A Read-Only Runs Screen

Status: In progress (Dec 2, 2026): plan merged (#334) on the owner's yes of Nov 29; the engine side (slice 1) is built in the engine's own repository; pull requests 2 (the contract, #335), 3 (the supervisor's helper launch, the client and the kill proof, #337) and 4 (the status line, #343) are merged; pull request 5, the Runs screen, is open; 6 follows. The wait in "Where This Sits" was lifted by the owner on Nov 29 (see "Revision, November 29: The Wait Is Lifted").

Builder: a Claude building session from the owner's CONVO-CORE project
(`cloudwork-bot`). Reviewers: Codex on every pull request, plus the usual
independent review (GrokBot, or a fresh Claude review standing in), as
AGENTS.md "Independent reviews" sets out. Finish line: "Finish Line" below.

Written November 29, 2026. The owner approved building slices 1 and 2 of the
join plan in the CONVO-CORE project. This file brings that plan into this
repo's road, so it merges here first, on his quoted yes, before any code.

## In Plain Words

Two parts of Cloudwork Nexus don't know about each other yet: this app (the
house) and the agent engine in the owner's CONVO-CORE folder (the workshop).
This plan does the cheapest join that proves they can work together.

- The doorbell: True Convo Test starts the workshop's small helper program,
  checks it answered, and stops it when the app quits. Nothing is left
  running behind the owner's back. The helper itself is already built.
- The window: a new Desk screen, Runs, lists the jobs the owner's AI workers
  ran and, for one job, its steps and whether each passed. The owner can look
  and change nothing.

It runs only in True Convo Test, on invented data, because the job diary is a
plain file that isn't in the protected store yet.

## What It Is

Why: the engine runs multi-step jobs (plan, build, test, wait for the owner's
approval, ship) and writes every step to a diary, the job logbook. Today the
owner reads it from the command line. Showing it in the Desk is the first
useful thing the app and the engine can do together, and it needs no write
path at all.

How: the app already starts Claude Code as a helper program, reads its
replies one line at a time, and proves no process is left after Stop, quit or
crash. The engine helper gets the same treatment, as its own small module so
it doesn't widen the protected participant path. The Desk then asks the
helper for runs and draws a plain list.

## Where This Sits

PLAN.md is the authority on build order. This is a thin, read-only first
slice of PLAN.md's step 6 ("Agents working together: the Pi harness for
agent profiles"): the engine it joins is built on Pi Durable, the foundation
the owner chose on October 21.

Owner decision, November 29, 2026 (thread "Join slices 1 and 2": "3", to
"Right after step 3's trial and the Claude Code adapter's live check pass,
ahead of steps 4 and 5"): pull requests 2 to 6 start only once both of those
have passed. The reason is that pull request 3 changes the same supervisor
the Claude Code adapter runs under, and that adapter's live check has not
passed yet. Until then nothing from this plan is opened against the app, and
the rest of step 6 stays where it is. PLAN.md and STATUS.md carry the same
placement.

## Finish Line

In True Convo Test, never the real app:

1. A status line reads "Engine: running" with the helper's version. After
   quitting from the menu, after Command-Q, and after the app is killed, no
   helper process is left.
2. The owner runs an engine job from the command line, on invented work and
   writing to the test logbook, and sees it appear on the Runs screen within
   a few seconds, with its steps and their pass or fail. Jobs in the real
   logbook never appear.
3. The real True Convo app is unchanged.

## In And Out

In:

- The contract for the helper's four requests, with shared test cases both
  sides must pass.
- A new Mac module that starts, watches and stops the helper.
- A status line and a read-only Runs screen in the Desk.
- Switching these on in True Convo Test only.

Out, on purpose:

- Starting, stopping or approving jobs from the app (a later slice).
- Showing prompts and replies inside a run. The logbook holds them in plain
  text, so they stay off the screen until the logbook moves into the
  protected store.
- Rooms and memory from the engine (later slices, each with its own plan).
- Bundling Node or the engine inside the app. The test copy uses the Node
  already on the Mac. Bundling comes with packaging.
- Any change to the real app.

## The Helper (Already Built)

The helper lives in the engine's repository (`tca/bridge/src/helper/`,
merged there November 29). It reads one JSON request per line on standard
input and writes one reply per line on standard output. It follows the
envelope style of
[desk-native-join-contract.md](../desk-native-join-contract.md):

- Request: exactly `{v:1, requestId, operation, payload}`.
- Reply: echoes `v`, `requestId` and `operation`, and adds `outcome`: `ok`
  with the fields below, or `refused` with one `reason`.
- Unknown versions, fields and operations are refused, never guessed at.
  A request line over 64 KiB is refused.

| Operation | Payload | Fields added to an `ok` reply |
| --- | --- | --- |
| `hello` | `{}` | `name`, `helperVersion`, `contractVersion:1`, `operations`, `logbook` (`ready`, `missing` or `unreadable`) |
| `runs.list` | `{limit?}`, 1 to 200, default 50 | `logbook`, `runs`: newest first, each with id, kind, short title, status, failure, lanes, start and end times, and step counts |
| `runs.get` | `{runId}` | `run`, `steps` (each with its gate checks), `events` (type, name, step, time and duration only), `truncated` |
| `bye` | `{}` | none; the helper then exits |

Refusal reasons: `malformed-envelope`, `unsupported-version`,
`unknown-operation`, `unknown-field`, `invalid-payload`, `payload-too-large`,
`run-not-found`, `logbook-missing`, `logbook-unreadable`.

What the helper promises, each proved by its own tests:

- It opens the logbook with SQLite's read-only flag, fresh for each request,
  and never creates it. The file is byte-for-byte unchanged after reads.
- It never reads event payloads, which hold every prompt and reply. Text it
  does return is clipped (titles at 200 characters, notes at 300).
- Every reply is bounded, however long the job (Codex P1 on #334, round 2).
  `runs.list` returns at most 200 runs. `runs.get` returns at most 200
  steps, 10 checks per step, 20 items per check and 500 events, and no reply
  line passes 1 MiB: past that, events and then steps are cut from the end.
  A cut reply says `truncated: true`, and the Runs screen shows "Some steps
  of this job aren't shown." The app reads at most 1 MiB plus 64 KiB per
  reply line and treats anything longer as a bad reply. The shared test
  cases include one job past every limit.
- It exits after `bye`, and when its standard input closes.
- No logbook yet is an empty list, not an error.

One field to note: a run's short title is the job description the owner
typed. It is shown. Prompts and replies are not.

## The Safety Model

- The helper only reads, and these four requests give it nothing else to do.
- The app starts it under the same macOS network block the Claude sign-in
  check uses (`sandbox-exec` with network denied), so it has no network.
- The app starts it only from a Node path and a helper path the owner sets in
  True Convo Test's settings. It never searches the disk for an engine.
- It runs in its own process group, and the app proves the group is empty
  after Stop, quit and crash, the same proof the Claude adapter uses.
- The engine's real logbook (`~/.tca/trace.db`) already holds the owner's
  real jobs, so True Convo Test never reads it. Test uses a separate logbook
  holding invented jobs only, at a path the owner sets in Test's settings
  (for example `~/.tca/test/trace.db`). The app always starts the helper with
  `--db <that path>`, never without it, so the helper's own default is never
  used. The app refuses to start the helper when the setting is empty or
  names the real logbook (compared after resolving the full path), and says
  so in the status line. The command-line jobs for the trial write to the
  same test logbook (`TCA_TRACE_DB=<that path>`).
- That test logbook is a plain file, which is acceptable for invented data
  only, this repo's rule for anything outside the protected store. The Runs
  screen says so in one line.
- If `contractVersion` doesn't match, the app shows that and asks nothing
  else.
- New code goes in its own module (`EngineHelper…`), not under the
  owner-protected `Participant*` paths. The wiring in `main.swift` is
  protected and waits for the owner's approval on GitHub.

## When It Goes Wrong

1. **No connection.** Node or the helper isn't at the path set: the status
   line reads "Engine: not found" with the path it tried. The rest of the app
   works as before. The logbook setting is empty or names the real logbook:
   "Engine: not started, set a test logbook", and the helper isn't run.
2. **Interrupted.** The helper crashes or is killed: "Engine: stopped". The
   Runs screen keeps what it had, marked as old, with a Retry button. One
   retry, then it waits for the owner. No restart loop. If the app quits or
   crashes, the next launch starts the helper fresh; nothing needs recovering
   because nothing was written.
3. **Empty or first run.** No logbook or no runs: "No jobs have run yet",
   with one sentence on what a job is.
4. **Denied or stuck.** No answer within five seconds: treated as stopped,
   and the app ends the process group. A version mismatch says which versions
   it saw and does nothing else.
5. **The error message.** Plain words: what happened and what the owner can
   do. Never a raw error from Node or SQLite.

## Pull Requests, In Order

1. This plan, into `docs/plans/`. Merges on the owner's quoted yes.
2. The contract: request and reply shapes written into a contract file, with
   shared invented test cases (`engine-helper-v1.json`) that the Swift side
   and the engine's helper both pass. The engine's copy pins the file's hash
   so the two can't drift apart.
3. The Mac module that starts, watches and stops the helper. Nothing shown
   yet. Includes the kill proof: the app is killed at set points and no
   helper is left.
4. The status line.
5. The Runs screen, on invented sample data.
6. Switch it on in True Convo Test. STATUS.md lists this work from pull
   request 1 on, and each later pull request updates its entry.

## Proofs

- Unit tests on both sides for each request and each refusal reason.
- The shared test cases from pull request 2.
- The kill proof from pull request 3.
- The owner trial below.

## Owner Trial Outline

In True Convo Test, with an invented logbook:

1. The status line reads "Engine: running" with a version.
2. Quit from the menu, with Command-Q, and by force quit; each time Activity
   Monitor shows no helper left.
3. A job run from the command line into the test logbook shows up on Runs
   within a few seconds, with its steps and pass or fail.
4. Set the logbook setting to the real logbook, or leave it empty: the helper
   isn't started and the status line says why. No real job ever shows.
5. Set a wrong helper path: "Engine: not found" with the path.
6. Kill the helper: "Engine: stopped", old list kept, Retry works once.
7. Point at an empty folder: "No jobs have run yet".
8. Hang the helper (a test switch that stops it answering): after five
   seconds it reads as stopped and no process is left.
9. No message on any of these shows a raw error.
10. The real True Convo app is unchanged.

— Claude, CONVO-CORE project, thread "Join slices 1 and 2"
## Revision, November 29: The Helper Runs Under The Existing Supervisor

Reading the Mac app for pull request 3 showed that its supervisor (the
small program that starts Claude Code in its own process group and proves
the group is empty after Stop, quit and crash) only accepts Claude Code's
pinned command line, and that its spawner writes one message to standard
input and then closes it. The helper needs standard input kept open for
many requests. The owner chose, on November 29 in thread "Join slices 1
and 2" ("1", to "Teach the existing watchdog a second, fixed command"),
to extend the existing supervisor rather than write a second one.

This replaces "New code goes in its own module (`EngineHelper…`), not under
the owner-protected `Participant*` paths" in "The Safety Model":

- The supervisor accepts exactly one more command line: the system's
  `sandbox-exec` with the network-block profile, running
  `<node path> <helper path> --db <test logbook path>`, every path absolute,
  optionally followed by `--test-stop-answering`. Anything else still spawns
  nothing. The network-block profile is the same text the Claude sign-in
  check uses, and a test keeps the two equal.
- The spawner gains a launch whose standard input stays open, for the
  helper only. Claude Code's launches are unchanged: one message, then
  standard input closes.
- Both changes are under the owner-protected `Participant*` paths, so
  pull request 3 waits for the owner's approval on GitHub. Each change is
  kept small and separate from the rest of pull request 3.
- The request-and-reply client, the five-second timeouts and the
  contract's types go in a new module, `EngineHelperClient`, outside the
  protected paths.
- The kill proof reuses the participant path's existing test seams (the
  pausing supervisor and the test host) instead of new ones.

## Revision, November 29: The Wait Is Lifted

"Where This Sits" says pull requests 2 to 6 start only once step 3's owner
trial and the Claude Code adapter's live check have passed. The owner lifted
that wait the same evening (thread "Join slices 1 and 2", November 29,
8:49 PM New York time: "I don't want to wait. What next"). Pull requests 2 to
6 start now. PLAN.md and STATUS.md say the same.

What the wait guarded against still gets its own guard: pull request 3
changes the supervisor the Claude Code adapter runs under while that
adapter's live check has not passed. So:

- Pull request 3 keeps the supervisor and spawner change in its own commit,
  apart from the client, and that change leaves Claude Code's launch
  byte-for-byte as it was (its pinned command line, its one-message standard
  input, its environment rule). The existing participant tests all pass
  unchanged, and that is stated in the pull request with the count.
- The paths are owner-protected, so pull request 3 merges only on the
  owner's approval on GitHub.
- If the adapter's live check is run while pull request 3 is open or newly
  merged and it fails, the supervisor change is the first thing ruled out:
  the check is re-run on the commit before it.

## Revision, December 2: The Status Line And The Runs Screen Are Native

"In And Out" says "a status line and a read-only Runs screen in the Desk".
Building pull request 4 settled where in the Desk: both are native parts of
the Desk window, like the paid-usage and Anthropic-approval rows, not views
inside the Desk's web page.

- The status line is its own row in the Desk window. It shows whatever the
  Desk's lock state is, because it holds no private text.
- The Runs screen (pull request 5) opens from that row as a native window.
- Why: nothing new crosses the Desk host's wire, so the page's operation
  list and its shared vectors don't change, the page can't ask the helper
  anything, and the helper's replies never reach web content.
- The window shows these only when it is given the helper's controls, which
  the app does only in True Convo Test, at pull request 6. Until then, and
  always in the real app, the window is unchanged.
