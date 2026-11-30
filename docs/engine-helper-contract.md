# Engine Helper Contract, Version 1

The wire between True Convo Test and the engine helper, the small read-only
program from the owner's CONVO-CORE engine. Plan:
[docs/plans/engine-join-runs.md](plans/engine-join-runs.md). The shared
invented test cases are [engine-helper-v1.json](engine-helper-v1.json);
both sides must pass every one.

Nothing here connects the app to the helper. Pull request 3 of the plan
does that.

## The Process

- The app starts the helper as `node <helper path> --db <test logbook path>`,
  always with `--db`, in its own process group, under the macOS network
  block. The helper reads standard input and writes standard output, one
  JSON object per line, UTF-8, ending in a newline. It writes nothing else
  to standard output, and standard error stays empty in normal running.
- One request at a time: the app sends a request and waits for its reply
  before sending the next. The helper answers in order.
- The helper ends after replying to `bye`, and ends by itself when its
  standard input closes. It ignores any line that follows `bye`.
- No reply within five seconds counts as stuck: the app ends the process
  group (plan, "When It Goes Wrong").
- `--test-stop-answering` makes the helper read and never answer. It exists
  only so the app's stuck handling can be proved. The app never passes it
  outside that proof.

## The Envelope

Requests have exactly `{v, requestId, operation, payload}`:

- `v` is `1`.
- `requestId` is a non-empty string of at most 128 characters. The app uses a
  lowercase UUIDv4.
- `operation` is one of the four below.
- `payload` is an object.

A request line over 64 KiB (UTF-8 bytes) is refused without being read.

Replies have `v:1`, echo `requestId` and `operation`, and add `outcome`:

- `ok`, with the operation's fields below.
- `refused`, with exactly one more field, `reason`. A refused request changed
  nothing (no request can change anything).

When the line isn't JSON or has no usable `requestId`, the reply's
`requestId` is `null`; `operation` is `null` when it couldn't be read.

Refusal reasons:

```
malformed-envelope unsupported-version unknown-operation unknown-field
invalid-payload payload-too-large run-not-found logbook-missing
logbook-unreadable
```

Unknown fields in the envelope or the payload are refused
(`unknown-field`), never ignored. The app treats any reason it doesn't know
as a plain "the engine refused that" and doesn't retry.

## The Four Operations

| Operation | Payload | Fields added to an `ok` reply |
| --- | --- | --- |
| `hello` | `{}` | `name`, `helperVersion`, `contractVersion:1`, `operations` (the four names), `logbook`: `ready`, `missing` or `unreadable` |
| `runs.list` | `{limit?}`: a safe integer from 1 to 200, default 50 | `logbook` (`ready` or `missing`), `runs`: newest first, `truncated` |
| `runs.get` | `{runId}`: a string of 1 to 200 characters | `run`, `steps`, `events`, `truncated` |
| `bye` | `{}` | none; the helper then exits |

`runs.list` with no logbook file is `ok` with `logbook:"missing"` and an
empty list: the first-run case, not an error. `runs.get` with no logbook is
refused with `logbook-missing`. An unreadable logbook is `logbook-unreadable`
for both.

A run summary (each item of `runs`, and `run` in `runs.get`):

| Field | Type |
| --- | --- |
| `runId` | string, at most 200 characters |
| `kind`, `task`, `status`, `failure` | string or null. `kind` at most 80 characters, `status` at most 40, `task` (the job's short title) at most 200, `failure` at most 300 |
| `lanes` | object of string to string: which worker did which part. At most 8 entries; names and values at most 80 characters |
| `startedAt`, `endedAt` | ISO 8601 string or null |
| `steps` | `{total, passed, failed}` counts |

A step (each item of `steps` in `runs.get`, in order): `name`, `kind`,
`owner`, `status`, `error` (string or null, `error` at most 300 characters),
`attempt` (number), `startedAt`, `endedAt`, and `checks`. Each check group
is `{gate, attempt, passed, items, at}`, and each item is `{item, ok, note}`
(`note` at most 300 characters, at most 20 items).

An event (each item of `events`, at most 500): `{type, name, step, at,
durationMs}`. Events never carry their stored payloads: those hold every
prompt, reply and command output in plain text.

## Limits

Every reply is bounded, however long the job:

- `runs.list`: at most 200 runs, each summary bounded field by field as
  above, so 200 of the widest summaries stay well under 1 MiB. A run whose id
  is longer than 200 characters is left out (`runs.get` could not open it).
  As a last guard, a list whose reply line would still pass 1 MiB loses its
  oldest runs until it fits. `truncated` is `true` whenever any run in the
  logbook is not in the list (older runs beyond `limit`, an unopenable id,
  or the byte guard), else `false`; the Runs screen then says "Some jobs
  aren't shown."
- `runs.get`: at most 200 steps, 10 checks per step, 20 items per check and
  500 events. After that, no reply line passes 1 MiB (1,048,576 UTF-8 bytes,
  newline excluded): events, then steps, are cut from the end until it fits.
- `truncated` is `true` when anything in a `runs.get` reply was left out by
  these limits, else `false`. The Runs screen then says "Some steps of this
  job aren't shown."
- The app reads at most 1 MiB plus 64 KiB per reply line; a longer line is a
  bad reply and ends the helper.

## What Never Crosses The Wire

- Prompts, replies and command output. The shared cases plant such text in
  the sample logbook (marked `MUST-NOT-APPEAR`) and check no reply holds it.
- Paths: a run's work folder isn't sent.
- Anything from the engine's real logbook. Test always passes `--db` with a
  separate invented logbook (plan, "The Safety Model").

## The Shared Cases

[engine-helper-v1.json](engine-helper-v1.json) holds 20 invented cases: the
four operations against a sample logbook and with no logbook, and one case
per refusal the app is likely to meet, and one job past every limit. Each case says which logbook it runs
against: `sample` is built from the file's own `sampleLogbookSql` with fixed
times, `wide` from that plus `wideLogbookSql` (a run with long lanes and a
run whose id is too long), `missing` is a path with no file. Each request is sent as one line
(`requestLine` when the case is deliberately not JSON); replies are compared
after JSON parsing.

- The engine replays every case through its helper, byte for byte, and pins
  the file's SHA-256, so a change on one side fails the other's tests until
  both change together. The 20-case file's SHA-256 is
  `955abe5153593eabb3c2587493335ed1c2d2c69b957afef1e52b3d84f9b72853`, and the
  engine's copy pins that value (CONVO-CORE commit `92953e8`,
  `tca/bridge/scripts/helper-vectors.mts`). This pull request's description
  quotes an earlier hash; this line is the current one.
- The Swift side (pull request 3) parses every reply into its own types,
  refuses the ones its types don't allow, and uses the cases as the replies
  of its fake helper.

Changing the wire means a new contract version, a new cases file, and both
sides updated in step.
