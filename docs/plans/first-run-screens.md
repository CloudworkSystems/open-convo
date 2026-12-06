# First-Run Screens And The Engine's First-Run Requests

Status: Approved (Nov 30, 2026), on the owner's yes in the first-run screens thread: "Yes to D1, D2 and D3. The Nov 29 hold is lifted. Go ahead with the real connection." Parts 1 to 3 are in review as pull request #338. Revised December 5, 2026 (see the end).

**Builder:** Claude (Mac session, first-run screens task). **Reviewers:**
Codex, plus the usual independent review. **Finish line:** see below.

## In Plain Words

A new person opens the app and, in about five minutes, sees agents do
something useful for them. The engine in CONVO-CORE already does each step
from Terminal (branch `first-run` there, `npm run first-run -- …`). This plan
puts those steps on screens in the Desk, inside the Mac app's window, and
names the requests the app will send the engine to do them.

The screens are built first against a pretend engine with invented data, so
they can be looked at and tested before anything real is connected. The pretend
engine saves nothing and asks no AI.

## Where This Sits

- CONVO-CORE's `FIRST-RUN-DESIGN.md`, build step 7 ("Screens"). Voice comes
  last and is not in this plan.
- [engine-join-runs.md](engine-join-runs.md) and its contract,
  `docs/engine-helper-contract.md` (pull request 335). That contract is
  version 1. It only reads, runs with no network, and has four requests.
  First-run needs more: it signs nothing in, but it saves what the person
  keeps and asks real AIs. So this plan proposes version 2 below, and does
  not widen version 1.
- Owner decision, November 29, 2026 (thread "Join slices 1 and 2"): engine-join
  work opens against the app only after step 3's trial and the Claude Code
  adapter's live check pass. The connection in part 3 below waits for that
  too. Parts 1 and 2 touch only the Desk and use invented data.

## The Screens

1. **Setup check.** Which AI tools are installed, and how each is signed in
   (with an account, with an API key, both, or not at all), plus the Mac check
   (macOS, chip, memory, disk, the optional free AI on this Mac). An expired
   sign-in says so and shows the fix (for Claude: `claude auth login`), with a
   Check again button. It only reports. It never signs anyone in and never
   picks how a tool is billed.
2. **The four first questions,** one at a time, with Skip and Stop. After each
   answer, the suggested facts, each with Keep, Edit and Drop.
3. **The one sharing question:** may your AI tools see the facts you just
   kept? Yes or No. Asked only when something was kept.
4. **The first room:** a question box, then the two AIs' answers. A silent
   seat says why, and an expired sign-in shows its fix.
5. **Later questions:** a small card, at most one every 20 hours (the engine
   decides when one is due), with Skip and "Stop asking". An on/off switch
   sits in Help and application options.

## The Requests (Contract Version 2)

The exact wire is [docs/engine-helper-contract-v2.md](../engine-helper-contract-v2.md),
with its shared cases. The table below is the summary. The app never sends a
sign-in token or key, and no reply carries one.

| Request | Payload | Reply adds |
| --- | --- | --- |
| `setup.check` | `{again?}`: true when the person pressed Check again, so nothing cached is used | `prime` (the tool the questions use), `tools` (each: `id`, `name`, `installed`, `version`, `signIn` one of `subscription`, `api-key`, `both`, `none`, `unknown`, `expired`, `ready`, `fix` or null), `mac` (`summary`, `checks`) or null, `macProblem` or null, `localOffer` or null |
| `interview.next` | `{launch?}` | `intro`, `question` (`id`, `ask`, `number`, `total`) or null when finished, `openNow` (true at most once, ever: D3) |
| `interview.answer` | `{questionId, answer}` | `facts` (each: `factId`, `text`, `quote`), `note` (why the AI didn't help, or null) |
| `interview.skip` | `{questionId}` | none |
| `interview.stop` | `{}` | `nudge` or null (said at most once, ever) |
| `fact.decide` | `{factId, decision: keep, edit or drop, text?}` | `memoryId` or null |
| `facts.share` | `{memoryIds, allow}` | `allowed` (the ids now visible to AI tools) |
| `room.ask` | `{question}` | `roomId`, `seats` (`name`, `character`), `replies` (`from`, `body`), `silent` (`seat`, `reason`, `fix` or null), `factsShared` |
| `later.next` | `{}` | `question` or null, `on` |
| `later.answer` | `{questionId, answer}` | same as `interview.answer` |
| `later.skip` | `{questionId}` | none; never asked again |
| `later.set` | `{on}` | `on` |

"Stop" in the four questions ends today's questions. "Stop asking" in a later
question is `later.set {on:false}`.

## The Safety Model

- **Billing.** The helper runs each AI tool exactly as the person set it up.
  The app passes the person's own environment through unchanged. It never
  removes an API key variable and never picks subscription or key.
  `setup.check` reports only what the person is signed in with. The first
  room's seats keep the person's API key variables too (the engine's room
  seats remove them today, which would push a person onto their
  subscription). Before the first answer is sent, the question screen names
  the tool that gets it and how it is set up, and says the account may be
  charged when an API key is set for it.
- **Sign-in.** Sign-in happens in the tool's own screen or command. The app
  shows the command (`claude auth login`) and never runs it, reads a token or
  shows its own sign-in button.
- **What leaves the Mac.** An answer to a question goes to the AI tool the
  person already uses, so it can suggest facts. A kept fact goes to AI tools
  only after Yes to the sharing question. The screens say both in one line.
- **A second helper.** Version 2 needs the network and writes memory, so it
  can't run under version 1's network block. It runs as a separate helper
  process (D1, approved), so the read-only Runs helper keeps its block. The
  supervisor accepts exactly one more pinned command line for it.
- **Its own lane to the Desk.** The Desk reaches it through one host
  operation, `firstRun.ask`, on its own client, so a long room never waits
  behind a save. The app lists it last in `host.capabilities`, and only in
  True Convo Test with the helper set. Without it the screens run on the
  pretend engine, marked as a sample.
- **Test first.** Like the Runs screen, it runs in True Convo Test only, with
  a test first-run folder and a test memory folder the owner sets, never the
  real `~/.tca`. The test memory's key has its own Keychain entry. Both the
  app and the helper refuse the real folders.

## Engine Work This Needs (In CONVO-CORE, Not Here)

- A step-by-step form of the interview and later questions. Today they wait
  on typed lines (`InterviewIO`), so the helper needs one call per step.
- An `expired` sign-in state. Detection today sees "signed in" for an expired
  Claude sign-in. Only the first room notices, from the tool's own error.
- `later.next` returns no question until the first four are answered,
  skipped or stopped. Today `nextQuestion()` doesn't check that.
- `openNow` on `interview.next`, remembered in the test folder, so the
  questions open by themselves once (D3). The Mac window keeps nothing
  between launches, so the engine is the one that remembers.
- The version 2 shared test cases, which both sides pass, as in version 1.

None of the engine's logic is copied into this repo. The Desk shows what the
engine sends.

## When It Goes Wrong

1. **No connection.** The helper isn't found or the network is down: "The
   engine isn't running", and the Setup page keeps its cards. An AI that can't
   be reached gives a note ("The AI didn't answer"), and the person's own
   words are offered as the fact.
2. **Interrupted.** Quit or crash midway: answers and kept facts are already
   saved by the engine. The next launch asks `interview.next` and carries on at
   the first unanswered question. Facts not yet decided wait in the memory
   inbox.
3. **Empty or first run.** No tools found: the setup check recommends free
   Gemini first, then Claude, ChatGPT and Grok. Nothing kept: the sharing
   question is skipped, and the room is told it knows nothing about the person
   yet.
4. **Denied or stuck.** No reply within five seconds for a short request, or
   two minutes for a request that asks an AI: "That took too long", with Try
   again. One retry, no loop.
5. **The error message.** Plain words, what happened and what to do. Never a
   raw error from Node, SQLite or the AI tool, except a tool's own one-line
   reason for a silent seat.

## Parts, In Order

1. **This plan and the screens on a pretend engine** (this branch). Desk only:
   the five screens, the switch, the request types and an invented pretend
   engine. Tests run every screen against it.
2. **Version 2 contract file and shared cases,** once D1 and D2 are answered.
3. **The connection:** the Mac side starts the first-run helper, in True Convo
   Test only, after the November 29 hold lifts. `main.swift` wiring waits for
   the owner's approval on GitHub.

## Decisions (Answered November 30, 2026)

- **D1.** A second helper with network access, and the Runs helper stays
  read-only: yes.
- **D2.** The screens live in the Desk's Setup page: yes.
- **D3.** The first questions open by themselves on first launch, once: yes.

## Finish Line

In True Convo Test, after part 3: a fresh test folder, the owner opens the
app, sees his tools and their sign-ins, answers or skips the four questions,
keeps a fact, says Yes or No to sharing, asks the first room and gets two
answers. The next day a later question appears once, and the switch turns
them off. The real app is unchanged.

## Owner Trial Outline

One check for each "When it goes wrong" answer, plus: an expired Claude
sign-in shows `claude auth login`; an API key variable set in Terminal shows
"set up with an API key" and is still set after the run.

## Revision, December 5, 2026

Two owner decisions, given in the Claude session that repaired pull request #338,
on December 5, 2026, on decision cards. They change the text above only
where they say so.

- **The wait for an AI is four minutes, not two.** "When it goes wrong",
  answer 4, said two minutes. The app, both contracts and the owner's
  November 30 trial use four, because the first room asks two AIs in one
  request. The owner chose "Four minutes": a request that asks an AI
  (`interview.answer`, `later.answer`, `room.ask`) gives up after four
  minutes with "That took too long" and Try again. Short requests stay at
  five seconds and `setup.check` at 30.
- **No spending cap in the app for first-run requests.** A review asked for
  a cap on requests that can charge an account set up with an API key. The
  owner chose "Accept as built": each such request is sent only when the
  person presses a button, nothing repeats by itself, and the screen names
  the tool and says the account may be charged before sending (the question
  screen for answers, the room screen for the room, the card for later
  questions). The app sets no cap and never changes how a tool is billed.

One limit, written down so it isn't a surprise: a fact kept before Setup
was left is still asked about in the sharing question when Setup is opened
again while the Desk's page stays loaded. After the page is loaded again
(the app is quit and reopened, or the Desk is locked and unlocked) it
isn't, because the page keeps nothing across a reload and contract
version 2 has no request that lists kept facts not yet asked about. Such a
fact stays on this Mac, which is the safe side. Asking again after a
reload needs a new engine request and is not in this plan.

— Claude, first-run screens task (Mac session)
