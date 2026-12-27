// The gate's files (docs/plans/push-gate.md, "Requests", "Results" and "When
// It Goes Wrong" 2). Two places:
//
//   shared/requests/   agents drop request files and bundles here (waiting)
//   shared/results/    one result file per request; only the gate writes
//   home/work/         the gate's own: working copies, state, the write log
//   home/checkout/     the gate's own git checkout
//
// Every change is written to a new file and renamed into place, so a crash
// leaves either the old file or the new one, never half of one.

import { randomUUID } from 'node:crypto';
import { closeSync, constants, existsSync, fstatSync, linkSync, lstatSync, mkdirSync, openSync, readFileSync, readdirSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { DAY, HOUR, LIMITS } from './constants.mjs';
import { REQUEST_ID } from './checks.mjs';

// Only fixed, safe messages from this class can reach shared result files.
export class GateRecordError extends Error {}

const EMPTY_STATE = { stopped: null, pausedUntil: 0, pausedAt: 0, noteOwed: false, lastPush: {}, refusals: [], unrevoked: [] };
const PARTIAL_LOCK_GRACE_MS = 60 * 1000;

function writeAtomic(path, text, mode = 0o644) {
  const tmp = `${path}.tmp-${randomUUID()}`;
  writeFileSync(tmp, text, { mode, flag: 'wx' });
  renameSync(tmp, path);
}

// Reads a file an agent wrote: a plain file (never a link), up to `maxBytes`.
// Opening never waits: a named pipe would otherwise hold the run until
// something wrote to it.
function readPlainFile(path, maxBytes) {
  const fd = openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
  try {
    const info = fstatSync(fd, { bigint: true });
    if (!info.isFile()) throw new Error('not a plain file');
    if (info.size > maxBytes) throw new Error('too large');
    // Identify the actual file we opened, not a path an agent can replace.
    const origin = [info.dev, info.ino, info.birthtimeNs, info.ctimeNs].join('-');
    return { bytes: readFileSync(fd), origin, info };
  } finally {
    closeSync(fd);
  }
}

export function createStore({ home, shared }) {
  const requestsDir = join(shared, 'requests');
  const resultsDir = join(shared, 'results');
  const workDir = join(home, 'work');
  const workingDir = join(workDir, 'working');
  const allowedDir = join(workDir, 'allowed');
  const approvalsDir = join(workDir, 'quiet-approvals');
  const statePath = join(workDir, 'state.json');
  const logPath = join(workDir, 'write-log.jsonl');
  const lockPath = join(workDir, 'lock');
  const lockId = randomUUID();
  const checkoutDir = join(home, 'checkout');

  const list = (dir) => (existsSync(dir) ? readdirSync(dir) : []);

  /** Request files in the waiting folder, oldest first. */
  function listWaiting() {
    const found = [];
    for (const name of list(requestsDir)) {
      if (!name.endsWith('.json')) continue;
      const id = name.slice(0, -'.json'.length);
      if (!REQUEST_ID.test(id)) continue;
      let info;
      try {
        info = lstatSync(join(requestsDir, name));
      } catch {
        continue;
      }
      // Only regular files are requests. A named pipe, a folder or a device
      // with a request's name is passed over. (A link is still refused as
      // unreadable, so the agent that left it hears about it.)
      if (!info.isFile() && !info.isSymbolicLink()) continue;
      found.push({ id, path: join(requestsDir, name), mtimeMs: info.mtimeMs });
    }
    return found.sort((a, b) => a.mtimeMs - b.mtimeMs || (a.id < b.id ? -1 : 1));
  }

  /** Reads a waiting request. `{ raw }`, or `{ unreadable: true }`. */
  function readWaiting(entry) {
    try {
      const { bytes, origin } = readPlainFile(entry.path, LIMITS.requestBytes);
      return { raw: JSON.parse(bytes.toString('utf8')), origin };
    } catch {
      return { unreadable: true };
    }
  }

  /** Requests the gate has taken on and not finished, oldest first. */
  function listWorking() {
    const found = [];
    for (const name of list(workingDir)) {
      if (!name.endsWith('.json')) continue;
      try {
        found.push(JSON.parse(readFileSync(join(workingDir, name), 'utf8')));
      } catch {
        // A half-written file can't exist (writes are renames); skip anything else.
      }
    }
    return found.sort((a, b) => a.takenAt - b.takenAt || (a.id < b.id ? -1 : 1));
  }

  const workingBundle = (id) => join(workingDir, `${id}.bundle`);

  /**
   * Moves a request from waiting to working: copies it (and its bundle) into
   * the gate's own folder, then removes it from the waiting folder. Returns
   * the working item, or throws a plain Error naming what is wrong with the bundle.
   */
  function take(entry, request, nowMs, origin) {
    mkdirSync(workingDir, { recursive: true, mode: 0o700 });
    if (request.kind === 'push') {
      let bytes;
      try {
        bytes = readPlainFile(join(requestsDir, request.bundle), LIMITS.bundleBytes - 1).bytes;
      } catch (error) {
        throw new Error(error.message === 'too large' ? 'bundle too large' : 'bundle missing');
      }
      writeAtomic(workingBundle(entry.id), bytes, 0o600);
    }
    const item = { id: entry.id, request, origin, step: 'taken', takenAt: nowMs };
    saveWorking(item);
    rmSync(entry.path, { force: true });
    if (request.kind === 'push') rmSync(join(requestsDir, request.bundle), { force: true });
    return item;
  }

  function saveWorking(item) {
    mkdirSync(workingDir, { recursive: true, mode: 0o700 });
    writeAtomic(join(workingDir, `${item.id}.json`), `${JSON.stringify(item, null, 2)}\n`, 0o600);
  }

  /**
   * Writes a request's final result into its working copy, before the result
   * file is written and the working copy removed. A run that dies in between
   * then finds the outcome there and only finishes the paperwork: the
   * request is never handled a second time.
   */
  function markFinished(id, result) {
    const path = join(workingDir, `${id}.json`);
    let item;
    try {
      item = JSON.parse(readFileSync(path, 'utf8'));
    } catch {
      return;
    }
    writeAtomic(path, `${JSON.stringify({ ...item, finished: result }, null, 2)}\n`, 0o600);
  }

  /** Drops a request from the waiting folder (refused before it was taken). */
  function dropWaiting(entry, bundleName) {
    rmSync(entry.path, { force: true });
    if (bundleName && /^[A-Za-z0-9._-]+\.bundle$/.test(bundleName)) rmSync(join(requestsDir, bundleName), { force: true });
  }

  function finishWorking(id) {
    rmSync(join(workingDir, `${id}.json`), { force: true });
    rmSync(workingBundle(id), { force: true });
    rmSync(join(allowedDir, id), { force: true });
  }

  /** Writes a request's result file, unless it already says the same. */
  function writeResult(id, result, nowMs) {
    mkdirSync(resultsDir, { recursive: true, mode: 0o755 });
    const path = join(resultsDir, `${id}.json`);
    const before = readResult(id);
    if (before) {
      const { updated: _ignored, ...rest } = before;
      if (JSON.stringify(rest) === JSON.stringify({ id, ...result })) return;
    }
    writeAtomic(path, `${JSON.stringify({ id, ...result, updated: new Date(nowMs).toISOString() }, null, 2)}\n`);
  }

  function readResult(id) {
    try {
      return JSON.parse(readFileSync(join(resultsDir, `${id}.json`), 'utf8'));
    } catch {
      return null;
    }
  }

  function listResults() {
    return list(resultsDir)
      .filter((name) => name.endsWith('.json'))
      .map((name) => readResult(name.slice(0, -'.json'.length)))
      .filter(Boolean)
      .sort((a, b) => (a.updated < b.updated ? -1 : a.updated > b.updated ? 1 : a.id < b.id ? -1 : 1));
  }

  /** Removes results and private approval records older than 30 days. */
  function pruneResults(nowMs) {
    for (const dir of [resultsDir, approvalsDir]) {
      let names;
      try {
        if (!lstatSync(dir).isDirectory()) continue;
        names = readdirSync(dir);
      } catch {
        // Cleanup is optional. An unreadable receipt still grants nothing.
        continue;
      }
      for (const name of names) {
        const path = join(dir, name);
        try {
          if (lstatSync(path).mtimeMs < nowMs - LIMITS.logDays * DAY) rmSync(path, { force: true });
        } catch {
          // Gone already.
        }
      }
    }
  }

  function loadState() {
    try {
      const saved = JSON.parse(readFileSync(statePath, 'utf8'));
      if (!saved || typeof saved !== 'object' || Array.isArray(saved)) throw new Error();
      const state = { ...structuredClone(EMPTY_STATE), ...saved };
      if (!Number.isFinite(state.pausedUntil) || !Number.isFinite(state.pausedAt) || typeof state.noteOwed !== 'boolean'
        || !state.lastPush || typeof state.lastPush !== 'object' || Array.isArray(state.lastPush)
        || !Object.values(state.lastPush).every(Number.isFinite)
        || !Array.isArray(state.refusals) || !state.refusals.every(Number.isFinite)
        || !Array.isArray(state.unrevoked) || !state.unrevoked.every((date) => typeof date === 'string' && Number.isFinite(Date.parse(date)))
        || (state.stopped !== null && typeof state.stopped?.reason !== 'string')) throw new Error();
      return state;
    } catch (error) {
      if (error.code === 'ENOENT') return structuredClone(EMPTY_STATE);
      throw new GateRecordError('The gate cannot check its saved pauses. Check the state file before sending again.');
    }
  }

  function saveState(state) {
    mkdirSync(workDir, { recursive: true, mode: 0o700 });
    writeAtomic(statePath, `${JSON.stringify(state, null, 2)}\n`, 0o600);
  }

  function readLog() {
    let text;
    try {
      text = readFileSync(logPath, 'utf8');
    } catch (error) {
      if (error.code === 'ENOENT') return [];
      throw new GateRecordError('The gate cannot read its write log. Check the file before sending again.');
    }
    if (!text.trim()) throw new GateRecordError('The gate cannot verify an empty write log. Check the file before sending again.');
    const lines = [];
    for (const line of text.split('\n')) {
      if (!line) continue;
      try {
        const entry = JSON.parse(line);
        if (typeof entry.time !== 'string' || new Date(entry.time).toISOString() !== entry.time) throw new Error();
        lines.push(entry);
      } catch {
        throw new GateRecordError('The gate cannot verify the times in its write log. Check the file before sending again.');
      }
    }
    return lines;
  }

  /**
   * Adds one line to the write log: time, kind, branch or pull request,
   * result. Never a token, never the text of a comment. Lines older than 30
   * days are dropped. Returns what names the line (time, kind, target), so
   * `settleWrite` can fill in its outcome later.
   */
  function logWrite({ kind, target, result, quietApproval }, nowMs) {
    mkdirSync(workDir, { recursive: true, mode: 0o700 });
    const kept = readLog().filter((line) => Date.parse(line.time) >= nowMs - LIMITS.logDays * DAY);
    const entry = { time: new Date(nowMs).toISOString(), kind, target };
    kept.push({ ...entry, result, quietApproval });
    writeAtomic(logPath, kept.map((line) => JSON.stringify(line)).join('\n') + '\n', 0o600);
    return entry;
  }

  /**
   * Fills in the outcome of a write that was logged before it was sent. The
   * line stays one line: only its result changes, and only while it is still
   * open (one of `from`).
   */
  function settleWrite(entry, result, from = ['started']) {
    const lines = readLog();
    for (let i = lines.length - 1; i >= 0; i -= 1) {
      const line = lines[i];
      if (line.time === entry.time && line.kind === entry.kind && line.target === entry.target && from.includes(line.result)) {
        line.result = result;
        writeAtomic(logPath, lines.map((l) => JSON.stringify(l)).join('\n') + '\n', 0o600);
        return;
      }
    }
  }

  /** Times of the writes made in the last hour. */
  function recentWriteTimes(nowMs) {
    return readLog()
      .map((line) => Date.parse(line.time))
      .filter((t) => t > nowMs - HOUR);
  }

  // The private receipt stays after completion. A blank legacy allowed/<id>
  // file never grants an exception. Names are generated locally, not by agents.
  function recordApproval(receipt) {
    mkdirSync(approvalsDir, { recursive: true, mode: 0o700 });
    if (!privateApprovalsDir()) throw new Error('The approval folder must be private.');
    writeAtomic(join(approvalsDir, `${receipt.key}.json`), JSON.stringify(receipt) + '\n', 0o600);
  }

  function privateApprovalsDir() {
    const info = lstatSync(approvalsDir);
    return info.isDirectory() && info.uid === process.getuid() && (info.mode & 0o077) === 0;
  }

  function readApproval(key) {
    try {
      if (!privateApprovalsDir()) return null;
      const { bytes, info } = readPlainFile(join(approvalsDir, `${key}.json`), 2048);
      const saved = JSON.parse(bytes);
      return (info.mode & 0o077n) === 0n && saved.uid === Number(info.uid) ? saved : null;
    } catch {
      return null;
    }
  }

  /** Publish a complete lock in one step, without replacing another run's
   * lock. A crash during the write can only leave an unused staging file. */
  function lock(nowMs) {
    mkdirSync(workDir, { recursive: true, mode: 0o700 });
    const staged = `${lockPath}.tmp-${lockId}`;
    try {
      writeFileSync(staged, JSON.stringify({ pid: process.pid, at: nowMs, lockId }), { flag: 'wx', mode: 0o600 });
      for (let attempt = 0; attempt < 2; attempt += 1) {
        try {
          linkSync(staged, lockPath);
          return true;
        } catch (error) {
          if (error.code !== 'EEXIST') throw error;
        }
        // A second contender may have already replaced a stale lock.
        if (attempt || !releaseStaleLock(nowMs)) return false;
      }
      return false;
    } finally {
      rmSync(staged, { force: true });
    }
  }

  function releaseStaleLock(nowMs) {
    try {
      const old = lstatSync(lockPath);
      if (!old.isFile()) return false;
      let held;
      try {
        held = JSON.parse(readPlainFile(lockPath, 4096).bytes);
      } catch (error) {
        if (error.code === 'ENOENT') return true;
      }
      if (!Number.isSafeInteger(held?.pid) || held.pid <= 0 || !Number.isFinite(held?.at)) {
        // Older versions created the lock before filling it. Give a live
        // writer one minute, then recover a partial lock on the next run.
        if (nowMs - old.mtimeMs < PARTIAL_LOCK_GRACE_MS) return false;
      } else if (nowMs - held.at < 30 * 60 * 1000) {
        // Process numbers can be reused after a crash. Even a live process
        // can hold a valid lock for at most 30 minutes.
        try {
          process.kill(held.pid, 0);
          return false;
        } catch (error) {
          if (error.code !== 'ESRCH') return false;
        }
      }
      const latest = lstatSync(lockPath);
      if (latest.dev !== old.dev || latest.ino !== old.ino || latest.ctimeMs !== old.ctimeMs) return false;
      rmSync(lockPath);
      return true;
    } catch (error) {
      if (error.code === 'ENOENT') return true;
      throw error;
    }
  }

  function ownsLock() {
    try {
      return JSON.parse(readFileSync(lockPath, 'utf8')).lockId === lockId;
    } catch {
      return false;
    }
  }

  function unlock() {
    if (ownsLock()) rmSync(lockPath, { force: true });
  }

  return {
    requestsDir,
    resultsDir,
    workDir,
    checkoutDir,
    listWaiting,
    readWaiting,
    listWorking,
    workingBundle,
    take,
    saveWorking,
    markFinished,
    dropWaiting,
    finishWorking,
    writeResult,
    readResult,
    listResults,
    pruneResults,
    loadState,
    saveState,
    readLog,
    logWrite,
    settleWrite,
    recentWriteTimes,
    recordApproval,
    readApproval,
    lock,
    ownsLock,
    unlock,
  };
}
