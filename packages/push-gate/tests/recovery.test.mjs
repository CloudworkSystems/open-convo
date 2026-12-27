// Failures during startup must leave a retryable queue and a readable status.
import assert from 'node:assert/strict';
import fs, { existsSync, mkdirSync, readFileSync, readdirSync, rmSync, utimesSync, writeFileSync } from 'node:fs';
import { syncBuiltinESMExports } from 'node:module';
import { join } from 'node:path';
import { test } from 'node:test';
import { main } from '../src/cli.mjs';
import { createStore } from '../src/store.mjs';
import { makeWorld, MINUTE } from './helpers/world.mjs';

async function command(w, ...args) {
  const lines = [];
  const code = await main(args, {
    env: { PUSH_GATE_HOME: w.home, PUSH_GATE_SHARED: w.shared },
    loadSeam: async () => w.seam,
    now: w.now,
    apiBase: w.fake.apiBase,
    gitUrl: w.fake.gitUrl,
    out: (line) => lines.push(line),
    err: (line) => lines.push(line),
  });
  const text = lines.join('\n');
  assert.ok(!text.includes(w.dir), 'diagnostics must omit folder paths');
  assert.doesNotMatch(text, /\n\s+at |not-for-output|\.mjs:\d+/);
  return { code, text };
}

test('a fresh partial lock is respected, then a later run recovers without a manual restart', async (t) => {
  const w = await makeWorld(t);
  const dir = join(w.home, 'work');
  mkdirSync(dir, { recursive: true });
  const lock = join(dir, 'lock');
  w.commentRequest('retry', { issue: 52 });
  writeFileSync(lock, '');
  utimesSync(lock, new Date(w.now()), new Date(w.now()));
  await w.tick();
  assert.equal(w.fake.requests.length, 0);
  assert.ok(existsSync(lock));
  w.clock.ms += MINUTE;
  await w.tick();
  assert.equal(w.fake.comments.length, 1);
  assert.equal(w.result('retry').state, 'done');
  assert.ok(!existsSync(lock));
});

test('a disk error while writing a lock leaves no partial lock behind', async (t) => {
  const w = await makeWorld(t);
  const dir = join(w.home, 'work');
  const write = fs.writeFileSync;
  w.commentRequest('full', { issue: 52 });
  const mock = t.mock.method(fs, 'writeFileSync', (file, ...args) => {
    if (typeof file === 'string' && file.startsWith(join(dir, 'lock'))) {
      write(file, '', args[1]);
      throw Object.assign(new Error('simulated disk full'), { code: 'ENOSPC' });
    }
    return write(file, ...args);
  });
  syncBuiltinESMExports();
  try {
    const stopped = await command(w, 'run-once');
    assert.equal(stopped.code, 1);
    assert.match(stopped.text, /disk|space/i);
    assert.deepEqual(readdirSync(dir).filter((name) => name.startsWith('lock')), []);
    assert.equal(w.seam.calls, 0);
  } finally {
    mock.mock.restore();
    syncBuiltinESMExports();
  }
  await w.tick();
  assert.equal(w.fake.comments.length, 1);
  assert.equal(w.result('full').state, 'done');
});

for (const [file, expected] of [['state.json', /saved pauses|state file/], ['write-log.jsonl', /write log/]]) {
  test(`a damaged ${file} holds waiting and started requests and keeps status readable`, async (t) => {
    const w = await makeWorld(t);
    const store = createStore(w);
    const record = join(w.home, 'work', file);
    const damaged = '{"not-for-output":';
    w.commentRequest('already-done', { issue: 52 });
    await w.tick();
    w.clock.ms += MINUTE;
    w.commentRequest('started', { issue: 52 });
    const [entry] = store.listWaiting();
    const { raw, origin } = store.readWaiting(entry);
    store.take(entry, raw, w.now(), origin);
    w.commentRequest('fresh', { issue: 52 });
    const good = existsSync(record) ? readFileSync(record) : null;
    writeFileSync(record, damaged);
    const before = await command(w, 'status');
    assert.equal(before.code, 1);
    assert.match(before.text, expected);
    assert.match(before.text, /already-done: Done/);
    assert.match(before.text, /fresh: Waiting/);
    assert.match(before.text, /started: Waiting/);
    assert.doesNotMatch(before.text, /hasn't looked/);
    const calls = w.fake.requests.length;
    const blocked = await command(w, 'run-once', '--restart');
    assert.equal(blocked.code, 1);
    assert.match(blocked.text, expected);
    assert.equal(w.fake.requests.length, calls);
    assert.equal(readFileSync(record, 'utf8'), damaged);
    for (const id of ['fresh', 'started']) {
      assert.equal(w.result(id).state, 'waiting');
      assert.match(w.result(id).sentence, expected);
    }
    const status = await command(w, 'status');
    assert.equal(status.code, 1);
    assert.match(status.text, expected);
    assert.match(status.text, /already-done: Done/);
    assert.doesNotMatch(status.text, /hasn't looked/);
    if (good) writeFileSync(record, good);
    else rmSync(record);
    await w.run();
    assert.equal(w.fake.comments.length, 3);
    assert.equal(w.result('started').state, 'done');
    assert.equal(w.result('fresh').state, 'done');
    assert.equal((await command(w, 'status')).code, 0);
  });
}

test('a malformed pause cannot be cleared by restarting, even when the file is valid JSON', async (t) => {
  const w = await makeWorld(t);
  w.commentRequest('hold', { issue: 52 });
  const store = createStore(w);
  store.saveState({ ...store.loadState(), pausedUntil: 'not-for-output' });
  const run = await command(w, 'run-once', '--restart');
  assert.equal(run.code, 1);
  assert.match(w.result('hold').sentence, /saved pauses/);
  assert.equal(w.seam.calls, 0);
  assert.equal(w.fake.requests.length, 0);
});
