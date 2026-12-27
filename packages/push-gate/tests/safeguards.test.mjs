// Each tick is a real runOnce with a new store and a new session. All clocks,
// credentials, repositories, terminal responses and network calls are local fixtures.
import assert from 'node:assert/strict';
import { chmodSync, existsSync, mkdirSync, readdirSync, readFileSync, rmSync, statSync, utimesSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { test } from 'node:test';
import { main } from '../src/cli.mjs';
import { allow } from '../src/gate.mjs';
import { createStore } from '../src/store.mjs';
import { git, makeWorld, MINUTE, terminal } from './helpers/world.mjs';

const night = Date.parse('2026-11-01T03:30:00Z'); // 11:30 PM in New York, before the clocks change
const morning = Date.parse('2026-11-01T11:00:00Z');
const iso = (ms) => new Date(ms).toISOString();
const workFile = (world, ...names) => join(world.home, 'work', ...names);
const approve = (world, id, onQuestion) => allow({ ...world, ...terminal(`ALLOW ${id}`, onQuestion) }, id);

test('15 mixed requests share one minute between attempts, even across restarts and a clock rollback', async (t) => {
  const w = await makeWorld(t);
  const start = w.now();
  const pull = w.openPull();
  w.fake.reviewComments.push({ id: 42, pull, body: 'An invented review.' });
  for (let i = 0; i < 15; i += 1) {
    const agent = ['codex', 'claude', 'grokbot'][i % 3];
    const signature = ['Codex', 'Claude', 'GrokBot'][i % 3];
    const body = `Message ${i}.\n\n${signature}, ${w.thread}`;
    if (i % 2) w.request(`batch-${i}`, { kind: 'reply', agent, thread: w.thread, pull, inReplyTo: 42, body });
    else w.commentRequest(`batch-${i}`, { issue: 52 }, { agent, body });
  }
  await w.tick();
  assert.equal(w.fake.writes.length, 1);
  assert.equal(w.result('batch-1').until, iso(start + MINUTE));
  const calls = w.fake.requests.length;
  for (const elapsed of [-MINUTE, 0, MINUTE - 1]) {
    w.clock.ms = start + elapsed;
    await w.tick();
    assert.equal(w.fake.requests.length, calls, 'a pacing hold must not sign in or contact GitHub');
    assert.equal(w.seam.calls, 1);
  }
  for (let i = 1; i < 15; i += 1) {
    w.clock.ms = start + i * MINUTE;
    await w.tick();
    assert.equal(w.fake.writes.length, i + 1);
    assert.equal(w.result(`batch-${i}`).state, 'done');
    assert.deepEqual(w.fake.liveTokens(), []);
  }
  assert.deepEqual(w.log().map((entry) => entry.time), Array.from({ length: 15 }, (_, i) => iso(start + i * MINUTE)));
});

test('one push, one pull request and one label use separate slots and release all tokens', async (t) => {
  const w = await makeWorld(t);
  const branch = 'claude/new';
  w.pushRequest('change', branch, w.commit(branch));
  for (const kind of ['push', 'pull request', 'label']) {
    await w.tick();
    assert.equal(w.log().at(-1).kind, kind);
    assert.deepEqual(w.fake.liveTokens(), []);
    assert.equal(w.result('change').state, kind === 'label' ? 'done' : 'waiting');
    if (kind === 'push') w.advanceMain();
    w.clock.ms += MINUTE;
  }
  assert.equal(w.fake.pushes, 1);
  assert.equal(w.fake.pulls.length, 1);
  assert.equal(w.fake.pulls[0].labels.length, 1);
  assert.equal(w.log().length, 3);
});

test('a resumed request never recreates a deleted branch or labels a replacement pull request', async (t) => {
  const w = await makeWorld(t);
  const branch = 'claude/removed';
  w.pushRequest('deleted', branch, w.commit(branch));
  await w.tick();
  git(w.upstream, 'update-ref', '-d', `refs/heads/${branch}`);
  w.clock.ms += MINUTE;
  await w.tick();
  assert.equal(w.result('deleted').state, 'refused');
  assert.equal(w.onGitHub(branch), null);
  assert.equal(w.fake.pulls.length, 0);

  const next = 'claude/closed';
  w.pushRequest('replaced', next, w.commit(next));
  await w.tick();
  w.clock.ms += MINUTE;
  await w.tick();
  w.fake.pulls[0].state = 'closed';
  w.openPull(next);
  w.clock.ms += MINUTE;
  await w.tick();
  assert.equal(w.result('replaced').state, 'refused');
  assert.ok(w.fake.pulls.every((pull) => pull.labels.length === 0));
  assert.deepEqual(w.log().map((entry) => entry.kind), ['push', 'push', 'pull request']);
});

test('GitHub refusals consume a slot even when no change was accepted', async (t) => {
  const w = await makeWorld(t);
  w.commentRequest('bad', { issue: 52 });
  w.commentRequest('next', { issue: 52 });
  w.fake.failNext((method, path) => method === 'POST' && path.endsWith('/comments'), 422);
  await w.tick();
  assert.equal(w.result('bad').state, 'refused');
  assert.equal(w.result('next').reason, 'spacing');
  assert.equal(w.fake.comments.length, 0);
  w.clock.ms += MINUTE;
  await w.tick();
  assert.equal(w.fake.comments.length, 1);
  assert.equal(w.log().length, 2);
});

test('a damaged write log cannot silently reset the pace', async (t) => {
  const w = await makeWorld(t);
  mkdirSync(workFile(w), { recursive: true });
  w.commentRequest('held', { issue: 52 });
  for (const text of ['', '{', '{"time":"invalid"}\n']) {
    writeFileSync(workFile(w, 'write-log.jsonl'), text);
    await assert.rejects(w.tick(), /write log/);
    assert.equal(w.seam.calls, 0);
    assert.deepEqual(w.fake.requests, []);
    assert.equal(readFileSync(workFile(w, 'write-log.jsonl'), 'utf8'), text);
  }
});

test('a missing, cancelled or piped confirmation, a blank marker and fields in a request grant nothing', async (t) => {
  const w = await makeWorld(t, { startMs: night });
  w.commentRequest('hold', { issue: 52 }, { approved: true, quietApproval: { approvedAt: iso(night) } });
  mkdirSync(workFile(w, 'allowed'), { recursive: true });
  writeFileSync(workFile(w, 'allowed', 'hold'), '');
  const env = { PUSH_GATE_HOME: w.home, PUSH_GATE_SHARED: w.shared };
  for (const answer of [null, '', 'yes', 'ALLOW different', 'ALLOW hold']) {
    const streams = terminal(answer);
    if (answer === 'ALLOW hold') streams.input.isTTY = false;
    assert.equal(await main(['allow', 'hold'], { ...streams, now: w.now, env, err: () => {} }), 1);
  }
  assert.equal(await main(['allow', 'hold', '--yes'], { env, now: w.now, err: () => {} }), 2);
  await w.tick();
  assert.equal(w.result('hold').until, iso(morning));
  assert.equal(existsSync(workFile(w, 'quiet-approvals')), false);
  assert.deepEqual(w.fake.requests, []);
  w.clock.ms = morning;
  assert.equal((await approve(w, 'hold')).ok, false, 'no advance approvals for a future night');
  await w.tick();
  assert.equal(w.result('hold').state, 'done');
  assert.equal(w.log()[0].quietApproval, undefined);
});

test('the private approval stays after completion, with a matching record on each overnight write', async (t) => {
  const w = await makeWorld(t, { startMs: night });
  const branch = 'claude/overnight';
  const commit = w.commit(branch);
  w.pushRequest('overnight', branch, commit);
  w.commentRequest('unapproved', { issue: 52 });
  const answer = await approve(w, 'overnight', (question) => {
    for (const term of ['CloudworkSystems/open-convo', branch, commit, 'pull request', 'ALLOW overnight', '6:00 AM EST']) {
      assert.ok(question.includes(term), term);
    }
  });
  assert.equal(answer.ok, true);
  assert.equal((await approve(w, 'overnight')).ok, false, 'the original receipt is retained');
  const folder = workFile(w, 'quiet-approvals');
  const [name] = readdirSync(folder);
  const path = join(folder, name);
  const saved = JSON.parse(readFileSync(path, 'utf8'));
  assert.equal(saved.method, 'interactive-terminal');
  assert.equal(saved.uid, process.getuid());
  assert.equal(saved.id, 'overnight');
  assert.equal(saved.agent, 'claude');
  assert.equal(saved.approvedAt, iso(night));
  assert.equal(saved.expiresAt, iso(morning));
  assert.equal(statSync(path).mode & 0o077, 0);
  assert.equal(statSync(folder).mode & 0o077, 0);
  await w.tick();
  assert.equal(w.log().length, 1);
  await w.tick();
  assert.equal(w.log().length, 1, 'an approval never skips the one-minute gap');
  w.clock.ms += MINUTE;
  await w.tick();
  w.clock.ms += MINUTE;
  await w.tick();
  assert.equal(w.log().length, 3);
  assert.equal(w.result('overnight').state, 'done');
  assert.equal(w.result('unapproved').state, 'waiting');
  assert.deepEqual(createStore(w).listWorking(), []);
  assert.deepEqual(JSON.parse(readFileSync(path, 'utf8')), saved);
  for (const entry of w.log()) assert.deepEqual(entry.quietApproval, saved);
  assert.doesNotMatch(JSON.stringify(w.log()), /invented notes|test thread|fake-|BEGIN .*KEY/);
  assert.doesNotMatch(JSON.stringify(w.result('overnight')), /interactive-terminal|approvedAt|uid|quietApproval/);
});

test('replacing the file during or after confirmation never transfers an exception, even for identical text', async (t) => {
  const w = await makeWorld(t, { startMs: night });
  const replace = () => w.commentRequest('same-id', { issue: 52 });
  replace();
  const path = join(w.requests, 'same-id.json');
  const answer = await approve(w, 'same-id', () => {
    rmSync(path);
    replace();
  });
  assert.equal(answer.ok, false);
  assert.match(answer.line, /changed/);
  assert.equal((await approve(w, 'same-id')).ok, true);
  w.commentRequest('same-id', { issue: 52 }, { body: `Changed message.\n\n${w.signOff()}` });
  await w.tick();
  assert.equal(w.result('same-id').state, 'waiting');
  rmSync(path);
  replace();
  await w.tick();
  assert.deepEqual(w.fake.requests, []);
  assert.equal((await approve(w, 'same-id')).ok, true);
  await w.tick();
  assert.equal(w.result('same-id').state, 'done');
  w.clock.ms += MINUTE;
  replace();
  await w.tick();
  assert.equal(w.result('same-id').state, 'waiting');
  assert.equal(w.fake.comments.length, 1);
});

test('a corrupt receipt, the next night or a change of night during confirmation cannot release a request', async (t) => {
  const w = await makeWorld(t, { startMs: night });
  w.commentRequest('expires', { issue: 52 });
  assert.equal((await approve(w, 'expires')).ok, true);
  const folder = workFile(w, 'quiet-approvals');
  const path = join(folder, readdirSync(folder)[0]);
  const original = readFileSync(path, 'utf8');
  for (const contents of ['', '{', JSON.stringify({ ...JSON.parse(original), uid: process.getuid() + 1 }), JSON.stringify({ ...JSON.parse(original), expiresAt: iso(morning + MINUTE) })]) {
    writeFileSync(path, contents);
    await w.tick();
    assert.equal(w.result('expires').state, 'waiting');
  }
  writeFileSync(path, original);
  chmodSync(path, 0o644);
  await w.tick();
  assert.equal(w.result('expires').state, 'waiting');
  chmodSync(path, 0o600);
  w.clock.ms = Date.parse('2026-11-02T04:30:00Z');
  await w.tick();
  assert.equal(w.result('expires').state, 'waiting');
  assert.deepEqual(w.fake.requests, []);
  const answer = await approve(w, 'expires', () => { w.clock.ms = Date.parse('2026-11-02T11:00:00Z'); });
  assert.equal(answer.ok, false);
});

test('a request crossing into quiet hours during a read waits for confirmation before its first send', async (t) => {
  const w = await makeWorld(t, { startMs: night - 30 * MINUTE - 1 });
  w.commentRequest('late', { issue: 52 });
  await w.tick({
    fetchImpl: async (url, options) => {
      const response = await fetch(url, options);
      if (options.method === 'GET' && url.includes('/issues/52/comments')) w.clock.ms += 1;
      return response;
    },
  });
  assert.equal(w.result('late').until, iso(morning));
  assert.deepEqual(w.log(), []);
  assert.deepEqual(w.fake.liveTokens(), []);
  assert.equal((await approve(w, 'late')).ok, true);
  await w.tick();
  assert.equal(w.result('late').state, 'done');
  assert.equal(w.log()[0].quietApproval.id, 'late');
});

test('concurrent ticks cannot send together, and an old run cannot remove a newer lock', async (t) => {
  const w = await makeWorld(t);
  w.commentRequest('first', { issue: 52 });
  w.commentRequest('second', { issue: 52 });
  const runs = await Promise.all([w.tick(), w.tick()]);
  assert.ok(runs.some((run) => run.lines.some((line) => line.includes('Another push gate run'))));
  assert.equal(w.fake.comments.length, 1);
  assert.equal(w.log().length, 1);
  const a = createStore(w);
  const b = createStore(w);
  assert.equal(a.lock(w.now()), true);
  assert.equal(b.lock(w.now() - 31 * MINUTE), false);
  assert.equal(b.lock(w.now() + 31 * MINUTE), true);
  a.unlock();
  assert.equal(b.ownsLock(), true);
  b.unlock();
});

test('an overnight exception cannot bypass a pause or be used for the gate’s own notice', async (t) => {
  const w = await makeWorld(t, { startMs: night });
  const store = createStore(w);
  const state = store.loadState();
  state.pausedAt = w.now();
  state.pausedUntil = w.now() + 60 * MINUTE;
  state.noteOwed = true;
  store.saveState(state);
  w.commentRequest('allowed', { issue: 52 });
  assert.equal((await approve(w, 'allowed')).ok, true);
  await w.tick();
  assert.deepEqual(w.fake.requests, []);
  w.clock.ms = state.pausedUntil;
  await w.tick();
  assert.deepEqual(w.log().map((line) => line.kind), ['comment']);
  assert.equal(store.loadState().noteOwed, true);
  w.clock.ms = morning;
  w.commentRequest('daytime', { issue: 52 });
  await w.tick();
  assert.equal(w.log()[1].kind, 'note');
  assert.equal(w.log()[1].quietApproval, undefined);
  assert.equal(w.result('daytime').reason, 'spacing');
  w.clock.ms += MINUTE;
  await w.tick();
  assert.deepEqual(w.log().map((line) => line.kind), ['comment', 'note', 'comment']);
});

test('a partially sent request needs fresh approval on a second night', async (t) => {
  const w = await makeWorld(t, { startMs: night });
  const branch = 'claude/another-night';
  w.pushRequest('next-night', branch, w.commit(branch));
  assert.equal((await approve(w, 'next-night')).ok, true);
  await w.tick();
  assert.equal(w.fake.pushes, 1);
  w.clock.ms = Date.parse('2026-11-02T04:30:00Z');
  await w.tick();
  assert.equal(w.fake.pulls.length, 0);
  assert.equal(w.result('next-night').until, '2026-11-02T11:00:00.000Z');
  assert.equal((await approve(w, 'next-night')).ok, true);
  await w.tick();
  assert.equal(w.fake.pulls.length, 1);
  assert.notEqual(w.log()[0].quietApproval.key, w.log()[1].quietApproval.key);
  w.clock.ms = Date.parse('2026-11-02T11:00:00Z');
  await w.tick();
  assert.equal(w.log().at(-1).kind, 'label');
  assert.equal(w.log().at(-1).quietApproval, undefined);
  assert.equal(w.result('next-night').state, 'done');
});

test('a request cannot go if the private approval record could not be written', async (t) => {
  const w = await makeWorld(t, { startMs: night });
  w.commentRequest('no-file', { issue: 52 });
  mkdirSync(workFile(w), { recursive: true });
  writeFileSync(workFile(w, 'quiet-approvals'), 'Blocked folder');
  const env = { PUSH_GATE_HOME: w.home, PUSH_GATE_SHARED: w.shared };
  const errors = [];
  const exit = await main(['allow', 'no-file'], { ...terminal('ALLOW no-file'), env, now: w.now, err: (line) => errors.push(line) });
  assert.equal(exit, 1);
  assert.match(errors[0], /Could not confirm and save/);
  await w.tick();
  assert.deepEqual(w.fake.requests, []);
  assert.deepEqual(w.log(), []);
  assert.equal(w.result('no-file').until, iso(morning));
  w.clock.ms = morning;
  await w.tick();
  assert.equal(w.result('no-file').state, 'done');
});

test('the next cleanup removes an approval older than 30 days', async (t) => {
  const w = await makeWorld(t, { startMs: night });
  w.commentRequest('aged', { issue: 52 });
  assert.equal((await approve(w, 'aged')).ok, true);
  const dir = workFile(w, 'quiet-approvals');
  const path = join(dir, readdirSync(dir)[0]);
  utimesSync(path, new Date(night), new Date(night));
  await w.tick();
  assert.equal(w.log().length, 1);
  w.clock.ms = morning + 31 * 24 * 60 * MINUTE;
  w.commentRequest('fresh', { issue: 52 });
  await w.tick();
  assert.equal(existsSync(path), false);
  assert.equal(w.log().length, 1);
  assert.equal(w.log()[0].quietApproval, undefined);
});

test('a failed push cannot retry on the same branch before ten minutes have passed', async (t) => {
  const w = await makeWorld(t);
  const start = w.now();
  const branch = 'claude/retry';
  const commit = w.commit(branch);
  w.pushRequest('retry', branch, commit, { pullRequest: undefined });
  const { runCommand } = await import('../src/git.mjs');
  await w.tick({
    run: (command, args, options) => args.includes('push')
      ? Promise.resolve({ code: 128, stdout: '', stderr: 'fatal: Failed to connect to the invented server' })
      : runCommand(command, args, options),
  });
  assert.equal(w.log()[0].result, 'no connection');
  for (const delay of [MINUTE, 10 * MINUTE - 1]) {
    w.clock.ms = start + delay;
    await w.tick();
    assert.equal(w.result('retry').until, iso(start + 10 * MINUTE));
    assert.equal(w.log().length, 1);
    assert.equal(w.onGitHub(branch), null);
  }
  w.clock.ms = start + 10 * MINUTE;
  await w.tick();
  assert.equal(w.onGitHub(branch), commit);
  assert.equal(w.log().length, 2);
});

test('an interrupted attempt still meets the hourly cap after the one-minute gap ends', async (t) => {
  const w = await makeWorld(t);
  const start = w.now();
  // Simulate an older gate with a burst of 59 sends already on disk.
  const store = createStore(w);
  for (let i = 0; i < 59; i += 1) store.logWrite({ kind: 'comment', target: '#52', result: 'done' }, start - MINUTE);
  w.commentRequest('sixtieth', { issue: 52 });
  await assert.rejects(w.tick({
    fetchImpl: (url, options) => {
      if (options.method === 'POST' && url.endsWith('/comments')) throw new Error('invented crash');
      return fetch(url, options);
    },
  }), /invented crash/);
  w.clock.ms += MINUTE;
  await w.tick();
  assert.match(w.result('sixtieth').sentence, /60 writes/);
  assert.equal(w.result('sixtieth').until, iso(start + 59 * MINUTE));
  assert.equal(w.fake.comments.length, 0);
  w.clock.ms = start + 59 * MINUTE;
  await w.tick();
  assert.equal(w.fake.comments.length, 1);
  assert.equal(w.result('sixtieth').state, 'done');
});
