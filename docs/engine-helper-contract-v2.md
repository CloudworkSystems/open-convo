# Engine Helper Contract, Version 2 (First Run)

The wire between True Convo Test and the engine's first-run helper. Plan:
[docs/plans/first-run-screens.md](plans/first-run-screens.md). Version 1
([engine-helper-contract.md](engine-helper-contract.md)) stays as it is for
the read-only Runs helper. Version 2 is a separate helper program with its
own process (the owner's D1, November 30, 2026). The shared invented test
cases are [engine-helper-v2.json](engine-helper-v2.json). Both sides must
pass every one.

## The Process

- The app starts the helper as
  `<node> <helper path> --dir <test first-run folder> --vault <test memory folder>`,
  always with both flags, in its own process group, under the participant
  supervisor. It does **not** run under the network block. It needs the
  network to reach the person's AI tools.
- The app passes its own environment through unchanged. The helper runs
  each AI tool exactly as the person set it up. It never removes an API key
  variable, never picks a subscription or a key, and never runs a sign-in
  command.
- Both folders must be absolute paths. The helper refuses to start (exit
  code 2, nothing on standard output) when `--dir` resolves to the engine's
  real `~/.tca/first-run` or `--vault` to the real `~/.tca/memory-vault`.
  The app refuses the same settings before it starts anything.
- The test memory's key lives in the Keychain under the service
  `convo-core.first-run-test`, never the real memory's
  `convo-core.memory-key`.
- Rooms go in `<dir>/rooms`, and the AI tools' scratch folders in
  `<dir>/lanes`.
- Standard input and output carry one JSON object per line, UTF-8, ending
  in a newline. One request at a time, answered in order. The helper ends
  after replying to `bye`, and by itself when its standard input closes.

## The Envelope

The same as version 1, with `v:2`. A request is exactly
`{v, requestId, operation, payload}`. A request line over 64 KiB is refused
without being read. A reply echoes `v`, `requestId` and `operation`, and
adds `outcome`: `ok` with the fields below, or `refused` with exactly one
more field, `reason`. Unknown fields in the envelope or payload are refused.
A reply line never passes 1 MiB.

Refusal reasons:

```
malformed-envelope unsupported-version unknown-operation unknown-field
invalid-payload payload-too-large unknown-question unknown-fact
no-room-tools memory-locked
```

An unexpected fault inside the engine (a full disk, say) gets no reply: the
helper writes one line to standard error and exits with code 1, and the app
treats it as stopped. `memory-locked` means the test memory can't be opened (no Keychain key, or
the person said no to the Keychain). A refused request changed nothing.

## Waiting Times

The app waits 5 seconds for `hello`, `interview.next`, `interview.skip`,
`interview.stop`, `fact.decide`, `facts.share`, `later.next`, `later.skip`,
`later.set` and `bye`. It waits 30 seconds for `setup.check`, and 4 minutes
for `interview.answer`, `later.answer` and `room.ask`, the three that ask an
AI tool. A request past its time is stuck: the app ends the process group
and says "That took too long".

## The Operations

Text limits: a question, an answer and a fact's text are at most 4,000
characters each, and a room question at most 2,000. Ids are at most 200
characters.

| Operation | Payload | Fields added to an `ok` reply |
| --- | --- | --- |
| `hello` | `{}` | `name`, `helperVersion`, `contractVersion:2`, `operations` |
| `setup.check` | `{again?: boolean}` | `tools`, `prime`, `mac`, `macProblem`, `localOffer` |
| `interview.next` | `{launch?: boolean}` | `intro`, `question` (`{id, ask, number, total}`) or null when none is left, `openNow` |
| `interview.answer` | `{questionId, answer}` | `facts` (each `{factId, text, quote}`, 1 to 3), `note` (string or null) |
| `interview.skip` | `{questionId}` | none |
| `interview.stop` | `{}` | `nudge` (string or null) |
| `fact.decide` | `{factId, decision, text?}` | `memoryId` (string, or null after `drop`) |
| `facts.share` | `{memoryIds, allow}` | `allowed` (the ids now visible to AI tools) |
| `room.ask` | `{question}` | `roomId`, `seats`, `replies`, `silent`, `factsShared` |
| `later.next` | `{}` | `question` (`{id, ask}`) or null, `on` |
| `later.answer` | `{questionId, answer}` | as `interview.answer` |
| `later.skip` | `{questionId}` | none |
| `later.set` | `{on: boolean}` | `on` |
| `bye` | `{}` | none; the helper then exits |

### setup.check

- `tools`: always the four tools, in the order Claude, Gemini, ChatGPT
  (Codex), Grok. Each is `{id, name, installed, version, signIn, ready, fix}`.
  `signIn` is one of `subscription`, `api-key`, `both`, `none`, `unknown`,
  `expired`. `fix` is null or `{text, command}`, where `command` is null or
  a command the person runs themselves (for Claude, `claude auth login`).
  Paths, evidence lines and key values are never sent.
- `expired`: the last real request to that tool failed with a sign-in error
  (its own words, as the first room already reads them). The helper
  remembers that in `<dir>`. `again:true` forgets it and looks fresh. The
  next real request shows whether the sign-in works again.
- `prime`: the id of the tool the questions use, or null when none is
  ready. The screens name it, with its sign-in line, before the first answer
  is sent.
- `mac`: `{summary, checks}`, each check `{id, state, message, fix}` with
  `state` one of `pass`, `info`, `warn`, `stop`. Null when the Mac facts
  couldn't be read, and `macProblem` then says why in plain words.
- `localOffer`: one line about the optional free AI on this Mac, or null.
  Nothing is downloaded.

### The four questions

- `interview.next` gives the first question not yet answered or skipped.
  The Desk sends `launch:true` once when the app opens. `openNow` is true
  at most once, ever: on a `launch:true` request when nothing has been
  answered, skipped or stopped yet. The helper remembers it said so. The
  Desk then opens the questions by itself (the owner's D3). Otherwise
  `openNow` is false.
  Null once each is answered or skipped. After `interview.stop` it still
  gives the next one, so the person can carry on later from Setup.
- `interview.answer` saves the answer as the person's own words, asks the
  `prime` tool for 1 to 3 facts backed by those words, and returns them as
  suggestions. Nothing is a memory yet. With no tool ready, or when the tool
  fails, the fact is the person's own answer, labelled, and `note` says why
  in plain words. An empty answer is `invalid-payload`.
- `fact.decide`: `keep`, `edit` (with `text`, 1 to 4,000 characters) or
  `drop`. Only `keep` and `edit` make a memory. A fact not yet decided waits
  in the memory inbox. A fact already decided is `unknown-fact`.
- `interview.stop` ends today's questions. `nudge` is said at most once,
  ever.
- `facts.share`: `memoryIds` is 1 to 50 ids. `allow:false` changes nothing.
  `allow:true` lets AI tools see exactly those memories. Ids the helper
  doesn't know are left out of `allowed`.

### room.ask

Two seats from the tools that can sit in a room (Claude, Gemini, Grok). One
tool plays both when only one is ready. No such tool: `no-room-tools`. Each
seat is `{name, character}`, each reply `{from, body}` (body at most 4,000
characters). A silent seat is `{seat, reason, fix}`: `reason` is the tool's
own one-line reason (at most 300 characters), and `fix` as in `tools`.
`factsShared` is how many memories the seats were given.

### Later questions

- `later.next` gives null until the four questions are each answered or
  skipped, or stopped once. Then it gives at most one question every 20
  hours, never one that was answered or skipped, and none while `on` is
  false.
- `later.skip` means that question is never asked again. "Stop asking" is
  `later.set {on:false}`.

## What Never Crosses The Wire

Sign-in tokens, key values, file paths, the tools' evidence lines, and the
prompts the helper sends to AI tools. Answers and facts do cross, because
the person typed them on this screen.

## The Shared Cases

[engine-helper-v2.json](engine-helper-v2.json) holds 35 invented cases. Its
SHA-256 is `2c23f8e2e9139e8f389402216d824acfc9906b5ee59d5d75079c943b107c022f`,
and the engine pins that value (CONVO-CORE branch `first-run-helper`,
commit `bb671ab`, `tca/bridge/scripts/first-run-helper-vectors.mts`). Each
runs on a fresh test folder with a fake AI tool and a fake Mac, so no case
reaches the network or a real tool. The engine replays every case through
its helper and pins the file's SHA-256. The Swift side parses every reply
into its own types and uses the cases as its fake helper's replies.

Changing the wire means a new contract version, a new cases file, and both
sides updated in step.

— Claude, first-run screens task (Mac session)
