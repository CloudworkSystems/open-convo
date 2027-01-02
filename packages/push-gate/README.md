# Push Gate

The one paced door from the Studio to GitHub. Agents hand finished work to
the gate as a request. The gate checks it, paces it, writes to GitHub as
Cloudwork Agents with a token made for that one request, and writes back a
plain result. The [original plan](../../docs/plans/push-gate.md) describes
the gate. The [pace limits](#pace-limits) below include the additional
one-minute gap and the owner's confirmation for overnight requests.

Node 22, no dependencies. Both this folder and `scripts/push-gate/` are in
`.github/CODEOWNERS`: the limits live here, so every change needs the
owner's approval.

The [background job](../../scripts/push-gate/SETUP.md) requires separate
installation. When installed, it checks the queue every minute and updates
its own copy from the protected `main` branch daily. Testing a development
branch leaves the installed gate unchanged.

## Commands

Run from a fresh worktree of `main`:

```
node packages/push-gate/bin/push-gate.mjs token --permissions contents:read -- <read-command>
node packages/push-gate/bin/push-gate.mjs run-once
node packages/push-gate/bin/push-gate.mjs status
node packages/push-gate/bin/push-gate.mjs allow <request>
```

- `token` runs one command with a one-hour Cloudwork Agents
  token and revokes the token when the command ends. `gh` finds it in its
  environment and `git` gets it through a sign-in helper that exists only
  for that command. It prints the hand-over line: "Cloudwork Agents token:
  App ID 5665711, installation 179798275, CloudworkSystems/open-convo,
  expires <time>". For approved reads, specify the needed read permissions
  explicitly. The defaults include write access. Route every approved
  change through the queue so the gate can enforce its limits.
- `run-once` handles every waiting request once. `run-once --restart` is the
  owner's restart after a stop (see "Pace limits"). `run-once --quiet`
  prints nothing when nothing is waiting (the background job uses it).
- `status` lists each request's result. It needs no key and changes nothing.
- During quiet hours, the owner can run `allow <request>` in an interactive
  terminal. Check the request, repository, submitting agent, destination
  and expiry. Type `ALLOW` followed by a space and the exact request name
  to confirm. Press Return alone to cancel. A pipe or a file cannot answer
  the prompt. This command saves a decision locally. It sends nothing.

Folders: `PUSH_GATE_HOME` (default `~/.push-gate`) holds the gate's own
files and its git checkout. `PUSH_GATE_SHARED` (default `<home>/shared`)
holds `requests/`, where agents drop requests, and `results/`, which only
the gate writes.

### Preparing OpenConvo Desktop locally

The [desktop preparation plan](../../docs/plans/desktop-preparation.md)
describes the inputs, limits and approval steps for these local commands.

The desktop and the public repository have different Git histories. Keep a
clean local copy of each. Start a separate review branch from the checked
public `main` revision. Keep publishing disabled on the desktop's T3 remote.
Run these commands at the public copy's root using the reviewed Push Gate
binary. Use full commit IDs for both revisions.

    node "$GATE" prepare-desktop "$DESKTOP_COPY" "$DESKTOP_COMMIT" "$PUBLIC_MAIN"
    git diff --cached --stat
    git diff --cached --check

Review the staged files, including attribution and privacy, then commit them
locally as one desktop-only commit. Extra commits could expose files later
removed from the branch, so verification refuses them. Run the following check
on that exact public commit.

    node "$GATE" verify-desktop "$DESKTOP_COPY" "$DESKTOP_COMMIT" "$PUBLIC_MAIN"

Preparation stages only `desktop/`. It reads committed free overlay files,
the registered upstream changes and original notices. It excludes local
reports, settings, other editions and desktop Git history. It rejects
unregistered changes and several recognizable kinds of private material.
Reviewers must still inspect the content. Later updates must descend from
the previous desktop revision and reproduce its previous snapshot first.
This version supports updates on the same T3 release and file list only.
Before changing the release, approved files or snapshot format, review a
Gate update that can still check the earlier snapshot.

Git rejects whitespace errors, including trailing spaces in Markdown or
lines in the saved patch. Review the original edits and run the checks again.
If a correction is needed after a push, start a fresh branch at the checked
main and prepare one replacement commit for a new review and pull request.
Keep the earlier branch intact. Never force-push it.

Verification reconstructs the complete source in a temporary Git index
and compares the resulting file contents, names and executable flags with
the specified desktop commit. It needs the original local desktop repository
with its pinned T3 tag and the tested desktop commit. A reader with just
the upstream source can follow the instructions in `desktop/README.md`.
The check makes no claim about GitHub's current revision. Confirm that
separately using an authorized read.

Neither command signs in, runs code from the candidate, creates a queue
request, contacts GitHub or installs anything. To abandon a preparation,
discard the isolated review copy. After publication a reviewed revert can
remove the desktop addition without touching earlier apps. Any future push
still needs owner authorization and independent review of the exact public
commit. Use the normal request process below. Changes to Push Gate itself
need separate owner review.

## Requests

A request is a JSON file in `requests/`. Its file name, without `.json`, is
the request's name (letters, numbers, `.`, `_` and `-`). Write it under
another name and rename it into place, so the gate never reads half a file.

Push a commit, and optionally open a pull request:

```json
{
  "kind": "push",
  "agent": "claude",
  "thread": "invented task name",
  "branch": "claude/invented-branch",
  "commit": "<the full 40-character commit id>",
  "bundle": "invented-branch.bundle",
  "review": { "reviewer": "codex", "commit": "<the same commit id>", "result": "clean" },
  "pullRequest": { "title": "Invented title", "body": "What changed.\n\nClaude, invented task name" }
}
```

Make the bundle with `git bundle create <file> origin/main..<branch>` and
put it beside the request. A bundle carries commits only, never settings or
hooks.

Comment on an open pull request, or on issue #52:

```json
{ "kind": "comment", "agent": "claude", "thread": "invented task name", "target": { "pull": 123 }, "body": "Text.\n\nClaude, invented task name" }
```

Use `"target": { "issue": 52 }` for issue #52. Reply on a review thread of
an open pull request:

```json
{ "kind": "reply", "agent": "claude", "thread": "invented task name", "pull": 123, "inReplyTo": 456, "body": "Text.\n\nClaude, invented task name" }
```

`agent` is `antigravity`, `claude`, `codex` or `grokbot`. Merging, auto-merge, approving,
closing, editing issue bodies and other labels are not handled here; they
come with the routine moves, each with its own yes.

## Checks

A request that fails a check is refused with one sentence naming the request
and what to change, and is never retried as it is.

- **Branch:** never `main`; no spaces, no `..`, no leading `-`.
- **Push:** the bundle holds exactly the named commit; the commit builds on
  the current `main`; the branch only moves forward (no force push, ever);
  the bundle is under 50 MB; nothing under `.github/workflows/` changes.
- **Text** (titles, descriptions, comments, replies): the last line names
  the agent and its thread or task; no `owner-accepts-findings`; no `@`
  mention of anyone but `@codex` and `@cursor`; nothing that looks like a
  token, API key, private key, credentialed URL, authorization header, or
  encoded secret (base64, hex, or URL-encoded); under 60,000 characters.
- **Local review** (push requests): a record by a different agent than the
  builder, for the same commit, with the result `clean` or `findings
  answered`. The gate writes it into the pull request's description, above
  the sign-off line. It shows the process was followed. It doesn't prove who
  reviewed, since every agent runs as the same macOS user.
- **Pull requests** open as normal (not draft), with the label
  `agent: <builder>`, auto-merge off.

## Pace limits

- The queue starts GitHub changes at least one minute apart across all
  agents. A push, opening a pull request and adding a label each take a
  separate turn. Comments, replies, edits, retries and the gate's own
  notice also count. Failed attempts use their turn. The gate saves its
  place, revokes the temporary token and waits for a later run. When the
  next scheduled check comes less than a minute after the last attempt,
  the following check can put the sends about two minutes apart.
- Push attempts on one branch stay at least 10 minutes apart, including
  retries. A newer push request for a branch replaces an older one still
  waiting.
- From 11 PM until 6 AM New York time, each send needs an exception for
  that exact request. The gate checks again before each step. The exception
  ends at 6 AM, including when the clocks change. Replacing the request,
  reusing its name or waiting until another night requires a new decision.
  Old empty files in `work/allowed/` no longer grant exceptions.
- The limit is 60 changes in a rolling hour across all agents. An overnight
  exception leaves every pacing check and stop in place.
- A rate-limit answer from GitHub (429, or "secondary rate limit") stops
  every write for the wait GitHub names or an hour, whichever is longer.
  One note goes on issue #52 once writes resume. A 403 during a push that
  git passes on with no reason can't be told from a rate limit, so it is
  treated as one.
- A sign-in failure (401) stops every write until the owner restarts the
  gate with `run-once --restart`.
- Any other refusal from GitHub (403, 404, 422) refuses that one request
  with GitHub's reason. Three in an hour stop every write until restart.
- The write log (`<home>/work/write-log.jsonl`) has one line per write:
  time, kind, branch or pull request, result. It is kept 30 days and never
  holds a token or the text of a comment.

### Checking an overnight exception

The gate saves one private receipt per decision under
`<home>/work/quiet-approvals/`. Every overnight attempt in
`<home>/work/write-log.jsonl` includes the matching `quietApproval` record,
even after the request leaves the queue. The receipt lists the request
name, submitting agent, action, local account number, method, confirmation
time and expiry. Its key identifies the approved content without storing
the message. The account number cannot distinguish people or programs
that share a login. The receipt stays out of shared results.

Missing, unreadable or changed receipts leave the request waiting. If the
gate cannot check its saved pauses or write times, it holds pending
requests. `status` still lists the requests and explains which record to
check. Repair the record before retrying. A restart cannot skip the check.
The next active run removes receipts older than 30 days. The next write
removes old log entries.

## Results

Each request gets `results/<name>.json` with a `state` and one `sentence`:

- `waiting` gives the reason and `until` when a time is known. A request
  waiting for the next one-minute slot also has `"reason": "spacing"`.
- `done`: the commit, and the pull request's number and link.
- `refused`: what is wrong and what to change.
- `failed`: the gate stopped on an unexpected error while handling it. The
  request stays with the gate and is tried again on the next run, after a
  look at GitHub. `status` lists it with the waiting requests.

## When it goes wrong

1. **No connection:** requests wait with "Waiting: GitHub can't be reached",
   and the gate tries again each run. A connection that drops partway
   through a read or a push (a reset, a hang-up, a 408) counts as this, not
   as a refusal. If git fails on the gate's own Mac instead (a full disk),
   requests wait with a sentence that says so, and no refusal is counted.
   The gate publishes its startup lock only after the file is complete.
   A partial lock from an older version gets one minute to finish before a
   later run can replace it.
2. **Interrupted:** each request moves from waiting to working to done or
   refused, saved to disk before each step. A request left in working is
   checked against GitHub first (is the branch already at that commit, does
   the pull request or comment already exist), so nothing is pushed or
   posted twice. A comment counts as this request's own only if it wasn't
   there before the request's post started, so two requests with the same
   text are both posted.
3. **Nothing waiting:** a run does nothing and writes nothing, and `status`
   says "Nothing waiting." The background job runs `run-once --quiet`, which
   prints nothing on such a run, so its log file isn't written to either.
   Only regular files in the requests folder are read: a named pipe or a
   folder there is passed over.
4. **Key can't be opened:** every request waits with "Waiting: the push gate
   can't open its key. The owner needs to check 1Password."
5. **Every refusal** is one sentence naming the request and what to change.

## How it is built

- `src/app-token.mjs`: the token helper. A signed request as the app, a
  check that the installation reaches this one repo and nothing else, a
  token limited to this repo and the request's permissions, the hand-over
  line, and the revoke.
- `src/checks.mjs`, `src/pace.mjs`: the checks and limits, as plain
  functions.
- `src/git.mjs`: the gate's own bare checkout, with hooks off and no git
  settings read from the user or the system.
- `src/store.mjs`: the request, result, state and log files.
- `src/quiet-approval.mjs` handles the terminal confirmation and checks
  the saved receipt against the request before each overnight send.
- `src/gate.mjs`, `src/cli.mjs`: the run and the command line.
- The Mac-only part, reading the app's key through the 1Password service
  account, is `scripts/push-gate/mac-seam.mjs`. The package asks it for the
  key through one function, `readAppKey()`, and tests pass a fake.

## Tests

```
npm test
```

Invented data only: a fake GitHub on `127.0.0.1` (API and git over HTTP), a
throwaway key made in the test, and temporary git repos. The plan's 14
tests are named "plan test N" in `tests/`.
