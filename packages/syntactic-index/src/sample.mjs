// Sample-only CLI driver for @open-convo/syntactic-index
// (plan: docs/plans/syntactic-index-engine.md).
//
// Refuses any folder without a SAMPLE-ONLY marker (except `init` in an empty folder),
// refuses the repository root or any folder containing .git, serializes mutations via
// atomic link(2) lock files with race-free confirmed-dead PID reclaim, and commits
// write-ahead .si-log.jsonl before SYNTACTIC_INDEX.md.

import { randomUUID } from 'node:crypto';
import {
  chmodSync,
  closeSync,
  existsSync,
  linkSync,
  lstatSync,
  openSync,
  readdirSync,
  readFileSync,
  renameSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  applyOperation,
  buildStartupDigest,
  detectFirstUseFlags,
  emptyState,
  lookupTerm,
  parseSyntacticIndex,
  renderSyntacticIndex,
  SyntacticIndexError,
} from './index.mjs';

export const DEFAULT_SAMPLE_NOW = '2026-10-15T12:00:00Z';
export const MARKER_FILE = 'SAMPLE-ONLY';
export const INDEX_FILE = 'SYNTACTIC_INDEX.md';
export const LOG_FILE = '.si-log.jsonl';
export const LOCK_FILE = '.si.lock';
export const RECLAIM_LOCK_FILE = '.si.lock.reclaim';

const REPO_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');

const MAX_POSIX_PID = 2147483647;
const BOOLEAN_FLAGS = new Set(['json', 'active-only', 'include-tentative']);
const VERB_FLAGS = Object.freeze({
  init: new Set(['dir', 'now', 'json']),
  check: new Set(['dir', 'now', 'json']),
  lookup: new Set(['dir', 'now', 'json', 'query', 'limit', 'active-only']),
  detect: new Set(['dir', 'now', 'json', 'text']),
  digest: new Set(['dir', 'now', 'json', 'max-chars', 'include-tentative']),
  capture: new Set([
    'dir', 'now', 'json', 'actor', 'actor-id', 'op-id',
    'term', 'definition', 'category', 'status', 'source', 'evidence',
  ]),
  tune: new Set([
    'dir', 'now', 'json', 'actor', 'actor-id', 'op-id', 'expected-revision',
    'term', 'new-term', 'definition', 'category', 'status',
  ]),
  remove: new Set(['dir', 'now', 'json', 'actor', 'actor-id', 'op-id', 'expected-revision', 'term']),
  undo: new Set(['dir', 'now', 'json', 'actor', 'actor-id', 'op-id', 'expected-revision', 'target']),
});
const ALL_KNOWN_FLAGS = new Set(Object.values(VERB_FLAGS).flatMap((set) => [...set]));

function parseStrictNonNegInt(raw, flagName) {
  if (typeof raw !== 'string' || !/^\d+$/.test(raw)) {
    throw new SyntacticIndexError(`Flag --${flagName} must be a non-negative integer.`, 'invalid-input');
  }
  const n = Number(raw);
  if (!Number.isSafeInteger(n)) {
    throw new SyntacticIndexError(`Flag --${flagName} is out of range.`, 'invalid-input');
  }
  return n;
}

function probePid(pid) {
  if (!Number.isSafeInteger(pid) || pid <= 0 || pid > MAX_POSIX_PID) return 'invalid';
  try {
    process.kill(pid, 0);
    return 'alive';
  } catch (err) {
    if (err?.code === 'EPERM') return 'alive';
    if (err?.code === 'ESRCH') return 'dead';
    return 'invalid';
  }
}

function assertNotSymlink(filePath, label) {
  try {
    if (lstatSync(filePath).isSymbolicLink()) {
      throw new SyntacticIndexError(`Refused symbolic link at ${label}.`, 'symlink-refused');
    }
  } catch (err) {
    if (err instanceof SyntacticIndexError) throw err;
    if (err?.code !== 'ENOENT') throw err;
  }
}

function assertSafeDir(dir) {
  if (typeof dir !== 'string' || dir.trim() === '') {
    throw new SyntacticIndexError('Provide a sample folder with --dir <folder>.', 'invalid-dir');
  }
  const abs = resolve(dir);
  if (abs === REPO_ROOT) {
    throw new SyntacticIndexError(
      'Refused repository root. Choose a separate empty sample folder.',
      'unsafe-dir',
    );
  }
  if (!existsSync(abs)) {
    throw new SyntacticIndexError(
      'Sample folder does not exist. Create an empty folder and run init first.',
      'missing-dir',
    );
  }
  const st = lstatSync(abs);
  if (st.isSymbolicLink() || !st.isDirectory()) {
    throw new SyntacticIndexError('Target path must be a real directory.', 'unsafe-dir');
  }
  if (existsSync(join(abs, '.git'))) {
    throw new SyntacticIndexError(
      'Refused folder containing .git. Choose a separate sample folder.',
      'unsafe-dir',
    );
  }
  return abs;
}

function assertSampleMarker(absDir) {
  const markerPath = join(absDir, MARKER_FILE);
  assertNotSymlink(markerPath, MARKER_FILE);
  if (!existsSync(markerPath)) {
    throw new SyntacticIndexError(
      'This folder is not a sample Syntactic Index folder. Run init in an empty folder first.',
      'missing-marker',
    );
  }
}

function atomicWriteFile(filePath, content, fileLabel, options = {}) {
  assertNotSymlink(filePath, fileLabel);
  let mode = 0o600;
  try {
    mode = lstatSync(filePath).mode & 0o777;
  } catch (err) {
    if (err?.code !== 'ENOENT') throw err;
  }
  const dir = dirname(filePath);
  const tmpPath = join(dir, `.tmp-${fileLabel}-${process.pid}-${randomUUID()}`);
  const fd = openSync(tmpPath, 'wx', 0o600);
  let backupPath = null;
  let renamed = false;
  try {
    try {
      writeFileSync(fd, content, 'utf8');
    } finally {
      closeSync(fd);
    }
    if (mode !== 0o600) chmodSync(tmpPath, mode);
    if (options.expectedBefore !== undefined) {
      // Pin the current inode via a hard link before renaming so any concurrent edit
      // (atomic rename or in-place write) is detected and preserved.
      backupPath = join(dir, `.tmp-backup-${fileLabel}-${process.pid}-${randomUUID()}`);
      let backupStat = null;
      try {
        linkSync(filePath, backupPath);
        backupStat = lstatSync(backupPath);
      } catch (err) {
        backupPath = null;
        if (err?.code !== 'ENOENT') throw err;
      }
      assertNotSymlink(filePath, fileLabel);
      let current;
      let currentStat = null;
      try {
        current = readFileSync(filePath, 'utf8');
        currentStat = lstatSync(filePath);
      } catch {
        current = null;
      }
      if (
        current !== options.expectedBefore ||
        (backupStat &&
          (!currentStat || currentStat.dev !== backupStat.dev || currentStat.ino !== backupStat.ino))
      ) {
        throw new SyntacticIndexError(
          `${fileLabel} changed while saving. Your manual edit was kept; run check to inspect the log.`,
          'concurrent-edit',
        );
      }
    }
    renameSync(tmpPath, filePath);
    renamed = true;
    if (backupPath !== null && options.expectedBefore !== undefined) {
      let postBackup = null;
      try {
        postBackup = readFileSync(backupPath, 'utf8');
      } catch {
        postBackup = null;
      }
      if (postBackup !== options.expectedBefore) {
        // An in-place concurrent edit modified the pinned inode right as renameSync ran:
        // atomically restore the edited inode and refuse the save so the log rolls back.
        renameSync(backupPath, filePath);
        backupPath = null;
        throw new SyntacticIndexError(
          `${fileLabel} changed while saving. Your manual edit was kept; run check to inspect the log.`,
          'concurrent-edit',
        );
      }
    }
  } catch (err) {
    if (!renamed) {
      try {
        unlinkSync(tmpPath);
      } catch {
        /* best effort */
      }
    }
    throw err;
  } finally {
    if (backupPath !== null) {
      try {
        unlinkSync(backupPath);
      } catch {
        /* best effort */
      }
    }
  }
}

function publishLockViaLink(lockPath, payloadObj, label) {
  assertNotSymlink(lockPath, label);
  const dir = dirname(lockPath);
  const tmpPath = join(dir, `.tmp-${label}-${process.pid}-${randomUUID()}`);
  const fd = openSync(tmpPath, 'wx', 0o600);
  try {
    try {
      writeFileSync(fd, `${JSON.stringify(payloadObj)}\n`, 'utf8');
    } finally {
      closeSync(fd);
    }
    linkSync(tmpPath, lockPath);
    return true;
  } catch (err) {
    if (err?.code === 'EEXIST') return false;
    throw err;
  } finally {
    try {
      unlinkSync(tmpPath);
    } catch {
      /* best effort */
    }
  }
}

function inspectLockFile(lockPath, label) {
  assertNotSymlink(lockPath, label);
  let st;
  try {
    st = lstatSync(lockPath);
  } catch (err) {
    if (err?.code === 'ENOENT') return { exists: false };
    throw err;
  }
  let raw;
  try {
    raw = readFileSync(lockPath, 'utf8');
  } catch (err) {
    if (err?.code === 'ENOENT') return { exists: false };
    return { exists: true, malformed: true, dev: st.dev, ino: st.ino };
  }
  try {
    const parsed = JSON.parse(raw);
    if (!parsed || typeof parsed !== 'object') {
      return { exists: true, malformed: true, dev: st.dev, ino: st.ino, raw };
    }
    const pidState = probePid(parsed.pid);
    if (pidState === 'invalid') {
      return { exists: true, malformed: true, dev: st.dev, ino: st.ino, raw };
    }
    return {
      exists: true,
      malformed: false,
      pid: parsed.pid,
      token: typeof parsed.token === 'string' ? parsed.token : null,
      at: typeof parsed.at === 'string' ? parsed.at : null,
      pidState,
      alive: pidState === 'alive',
      dev: st.dev,
      ino: st.ino,
      raw,
    };
  } catch {
    return { exists: true, malformed: true, dev: st.dev, ino: st.ino, raw };
  }
}

function releaseOwnedLock(lockPath, token, label) {
  try {
    const cur = inspectLockFile(lockPath, label);
    if (cur.exists && !cur.malformed && cur.token === token) {
      unlinkSync(lockPath);
    }
  } catch {
    /* best effort */
  }
}

export function acquireSampleLock(absDir, now = DEFAULT_SAMPLE_NOW, options = {}) {
  const lockPath = join(absDir, LOCK_FILE);
  const reclaimPath = join(absDir, RECLAIM_LOCK_FILE);
  const token = options.token ?? randomUUID();
  const payload = { pid: options.pid ?? process.pid, token, at: now };

  // Never start a new save while a recovery lock (.si.lock.reclaim) exists.
  const existingReclaim = inspectLockFile(reclaimPath, RECLAIM_LOCK_FILE);
  if (existingReclaim.exists) {
    throw new SyntacticIndexError(
      'A Syntactic Index lock recovery file (.si.lock.reclaim) is present. Run check before saving.',
      'lock-busy',
    );
  }

  if (publishLockViaLink(lockPath, payload, LOCK_FILE)) {
    return () => releaseOwnedLock(lockPath, token, LOCK_FILE);
  }

  const snap = inspectLockFile(lockPath, LOCK_FILE);
  if (!snap.exists) {
    if (publishLockViaLink(lockPath, payload, LOCK_FILE)) {
      return () => releaseOwnedLock(lockPath, token, LOCK_FILE);
    }
    throw new SyntacticIndexError(
      'Another Syntactic Index save is running. Wait a moment and try again.',
      'lock-busy',
    );
  }
  if (snap.malformed) {
    throw new SyntacticIndexError(
      'The Syntactic Index lock file is unreadable or busy. Run check to inspect it before retrying.',
      'lock-busy',
    );
  }
  if (snap.pidState !== 'dead') {
    throw new SyntacticIndexError(
      'Another Syntactic Index save is running. Wait a moment and try again.',
      'lock-busy',
    );
  }

  // Confirmed dead PID (ESRCH): acquire short-lived atomic reclaim guard before touching .si.lock.
  if (typeof options.onAfterInspectStale === 'function') {
    options.onAfterInspectStale({ lockPath, snap });
  }
  const reclaimToken = randomUUID();
  const reclaimPayload = { pid: options.pid ?? process.pid, token: reclaimToken, at: now };
  if (!publishLockViaLink(reclaimPath, reclaimPayload, RECLAIM_LOCK_FILE)) {
    throw new SyntacticIndexError(
      'Another process is already recovering the Syntactic Index lock. Run check or retry shortly.',
      'lock-busy',
    );
  }

  try {
    const verify = inspectLockFile(lockPath, LOCK_FILE);
    const sameStale =
      verify.exists &&
      !verify.malformed &&
      verify.pidState === 'dead' &&
      verify.dev === snap.dev &&
      verify.ino === snap.ino &&
      verify.pid === snap.pid;
    if (!sameStale) {
      throw new SyntacticIndexError(
        'Another Syntactic Index save replaced the lock. Try again in a moment.',
        'lock-busy',
      );
    }
    try {
      unlinkSync(lockPath);
    } catch (err) {
      if (err?.code !== 'ENOENT') throw err;
    }
    if (!publishLockViaLink(lockPath, payload, LOCK_FILE)) {
      throw new SyntacticIndexError(
        'Another Syntactic Index save took the lock first. Try again in a moment.',
        'lock-busy',
      );
    }
    return () => releaseOwnedLock(lockPath, token, LOCK_FILE);
  } finally {
    releaseOwnedLock(reclaimPath, reclaimToken, RECLAIM_LOCK_FILE);
  }
}

function readLogRecords(logPath) {
  assertNotSymlink(logPath, LOG_FILE);
  if (!existsSync(logPath)) {
    throw new SyntacticIndexError(
      'The Syntactic Index log (.si-log.jsonl) is missing. Inspect this folder before editing.',
      'missing-log',
    );
  }
  const raw = readFileSync(logPath, 'utf8');
  const lines = raw.split('\n').filter((l) => l.trim() !== '');
  const records = [];
  for (let i = 0; i < lines.length; i++) {
    let parsed;
    try {
      parsed = JSON.parse(lines[i]);
    } catch {
      throw new SyntacticIndexError(
        `The Syntactic Index log is damaged on line ${i + 1}.`,
        'log-corrupt',
      );
    }
    if (!parsed || typeof parsed !== 'object' || typeof parsed.opId !== 'string') {
      throw new SyntacticIndexError(
        `The Syntactic Index log entry on line ${i + 1} is invalid.`,
        'log-corrupt',
      );
    }
    records.push(parsed);
  }
  return records;
}

function serializeLog(records) {
  return records.length === 0 ? '' : `${records.map((r) => JSON.stringify(r)).join('\n')}\n`;
}

function projectTrackedKeys(log, opById, startIdx, initialLive, initialParked = []) {
  const live = new Set(initialLive);
  const parked = new Map(initialParked);
  for (let i = startIdx; i < log.length; i++) {
    const rec = log[i];
    if (rec.kind === 'tune' && rec.before && rec.after) {
      const oldK = rec.before.normalizedTerm;
      const newK = rec.after.normalizedTerm;
      if (oldK !== newK && live.has(oldK)) {
        live.delete(oldK);
        live.add(newK);
      }
    } else if (rec.kind === 'remove' && rec.before) {
      const k = rec.before.normalizedTerm;
      if (live.has(k)) {
        live.delete(k);
        parked.set(rec.opId, k);
      }
    } else if (rec.kind === 'undo') {
      const uTarget = opById.get(rec.targetOpId);
      if (uTarget?.kind === 'tune' && uTarget.before && uTarget.after) {
        const oldK = uTarget.after.normalizedTerm;
        const newK = uTarget.before.normalizedTerm;
        if (oldK !== newK && live.has(oldK)) {
          live.delete(oldK);
          live.add(newK);
        }
      } else if (uTarget?.kind === 'remove' && parked.has(uTarget.opId)) {
        live.add(parked.get(uTarget.opId));
        parked.delete(uTarget.opId);
      }
    }
  }
  return { live, parked };
}

function computeRemoveUndoIndex(log, target, entries) {
  const opById = new Map(log.map((r) => [r.opId, r]));
  const targetIdx = log.indexOf(target);
  const liveCap = new Map();
  const parkedCap = new Map();
  for (let i = 0; i < log.length; i++) {
    const rec = log[i];
    if (rec.kind === 'capture' && rec.after) {
      liveCap.set(rec.after.normalizedTerm, i);
    } else if (rec.kind === 'tune' && rec.before && rec.after) {
      const oldK = rec.before.normalizedTerm;
      const newK = rec.after.normalizedTerm;
      if (oldK !== newK && liveCap.has(oldK)) {
        const c = liveCap.get(oldK);
        liveCap.delete(oldK);
        liveCap.set(newK, c);
      }
    } else if (rec.kind === 'remove' && rec.before) {
      const k = rec.before.normalizedTerm;
      if (liveCap.has(k)) {
        parkedCap.set(rec.opId, { key: k, capIdx: liveCap.get(k) });
        liveCap.delete(k);
      }
    } else if (rec.kind === 'undo') {
      const uTarget = opById.get(rec.targetOpId);
      if (uTarget?.kind === 'capture' && uTarget.after) {
        liveCap.delete(uTarget.after.normalizedTerm);
      } else if (uTarget?.kind === 'tune' && uTarget.before && uTarget.after) {
        const oldK = uTarget.after.normalizedTerm;
        const newK = uTarget.before.normalizedTerm;
        if (oldK !== newK && liveCap.has(oldK)) {
          const c = liveCap.get(oldK);
          liveCap.delete(oldK);
          liveCap.set(newK, c);
        }
      } else if (uTarget?.kind === 'remove' && parkedCap.has(uTarget.opId)) {
        const saved = parkedCap.get(uTarget.opId);
        parkedCap.delete(uTarget.opId);
        liveCap.set(saved.key, saved.capIdx);
      }
    }
  }
  const restoredCap = parkedCap.get(target.opId)?.capIdx;
  const beforeSet = new Set();
  const afterSet = new Set();
  if (restoredCap === undefined) {
    const beforeProj = projectTrackedKeys(log, opById, targetIdx + 1, target.beforeTermsBefore ?? []);
    const afterProj = projectTrackedKeys(log, opById, targetIdx + 1, target.beforeTermsAfter ?? []);
    for (const k of beforeProj.live) beforeSet.add(k);
    for (const k of afterProj.live) afterSet.add(k);
    for (let i = 0; i < log.length; i++) {
      const rec = log[i];
      if (rec.kind !== 'remove' || rec === target || !rec.before) continue;
      const otherProj = projectTrackedKeys(log, opById, i + 1, [], [[rec.opId, rec.before.normalizedTerm]]);
      if (otherProj.parked.has(target.opId)) {
        const recBefore = projectTrackedKeys(log, opById, i + 1, rec.beforeTermsBefore ?? []);
        const recAfter = projectTrackedKeys(log, opById, i + 1, rec.beforeTermsAfter ?? []);
        for (const k of recBefore.live) beforeSet.add(k);
        for (const k of recAfter.live) afterSet.add(k);
        continue;
      }
      if (otherProj.live.size !== 1) continue;
      const [otherCurr] = otherProj.live;
      if (liveCap.has(otherCurr)) continue;
      const recAfter = projectTrackedKeys(log, opById, i + 1, rec.beforeTermsAfter ?? []);
      if (recAfter.parked.has(target.opId)) beforeSet.add(otherCurr);
      const recBefore = projectTrackedKeys(log, opById, i + 1, rec.beforeTermsBefore ?? []);
      if (recBefore.parked.has(target.opId)) afterSet.add(otherCurr);
    }
  }
  let insertAt = entries.length;
  if (
    restoredCap !== undefined ||
    beforeSet.size > 0 ||
    afterSet.size > 0 ||
    Array.isArray(target.beforeTermsBefore)
  ) {
    let minIdx = 0;
    let maxIdx = entries.length;
    for (let i = 0; i < entries.length; i++) {
      const k = entries[i].normalizedTerm;
      const otherCap = liveCap.get(k);
      let isBefore = false;
      let isAfter = false;
      if (restoredCap !== undefined && otherCap !== undefined) {
        isBefore = otherCap < restoredCap;
        isAfter = otherCap > restoredCap;
      } else if (restoredCap === undefined && otherCap !== undefined) {
        isAfter = true;
      } else if (restoredCap !== undefined && otherCap === undefined) {
        isBefore = true;
      } else {
        isBefore = beforeSet.has(k);
        isAfter = afterSet.has(k);
      }
      if (isBefore) minIdx = i + 1;
      else if (isAfter && maxIdx === entries.length) maxIdx = i;
    }
    insertAt = Math.min(minIdx, maxIdx);
  } else if (Number.isSafeInteger(target.beforeIndex) && target.beforeIndex >= 0) {
    insertAt = Math.min(target.beforeIndex, entries.length);
  }
  return insertAt;
}

export function reconstructStateFromLog(baseLastUpdated, records) {
  const state = emptyState({ lastUpdated: baseLastUpdated });
  for (const rec of records) {
    if (rec.kind === 'capture') {
      state.entries.push(structuredClone(rec.after));
    } else if (rec.kind === 'tune') {
      const idx = state.entries.findIndex((e) => e.normalizedTerm === rec.before.normalizedTerm);
      if (idx === -1) {
        throw new SyntacticIndexError('Log replay failed on a tune record.', 'log-corrupt');
      }
      state.entries[idx] = structuredClone(rec.after);
    } else if (rec.kind === 'remove') {
      const idx = state.entries.findIndex((e) => e.normalizedTerm === rec.before.normalizedTerm);
      if (idx === -1) {
        throw new SyntacticIndexError('Log replay failed on a remove record.', 'log-corrupt');
      }
      state.entries.splice(idx, 1);
    } else if (rec.kind === 'undo') {
      const target = state.log.find((r) => r.opId === rec.targetOpId);
      if (!target) {
        throw new SyntacticIndexError('Log replay failed on an undo record.', 'log-corrupt');
      }
      if (target.kind === 'capture') {
        const idx = state.entries.findIndex((e) => e.normalizedTerm === target.after.normalizedTerm);
        if (idx !== -1) state.entries.splice(idx, 1);
      } else if (target.kind === 'tune') {
        const idx = state.entries.findIndex((e) => e.normalizedTerm === target.after.normalizedTerm);
        if (idx !== -1) state.entries[idx] = structuredClone(target.before);
      } else if (target.kind === 'remove') {
        const insertAt = computeRemoveUndoIndex(state.log, target, state.entries);
        state.entries.splice(insertAt, 0, structuredClone(target.before));
      }
      target.undoneBy = rec.opId;
    } else {
      throw new SyntacticIndexError('Unknown log record kind.', 'log-corrupt');
    }
    state.revision += 1;
    state.lastUpdated = rec.at.slice(0, 10);
    state.log.push({ ...structuredClone(rec), undoneBy: null });
  }
  return state;
}

function loadCheckedState(absDir) {
  const indexPath = join(absDir, INDEX_FILE);
  const logPath = join(absDir, LOG_FILE);
  assertNotSymlink(indexPath, INDEX_FILE);
  assertNotSymlink(logPath, LOG_FILE);
  if (!existsSync(indexPath)) {
    throw new SyntacticIndexError(
      'SYNTACTIC_INDEX.md is missing from this sample folder. Run init in an empty folder first.',
      'missing-index',
    );
  }
  const initialLogRaw = existsSync(logPath) ? readFileSync(logPath, 'utf8') : null;
  const records = readLogRecords(logPath);
  const md = readFileSync(indexPath, 'utf8');
  let parsedFile;
  try {
    parsedFile = parseSyntacticIndex(md).state;
  } catch (err) {
    if (err instanceof SyntacticIndexError && err.code === 'secret-refused') {
      throw err;
    }
    throw new SyntacticIndexError(
      'The Syntactic Index file does not match its log. Your log keeps the last saved state; inspect or restore from the log before editing.',
      'log-mismatch',
    );
  }

  const baseDate = records.length > 0 ? null : parsedFile.lastUpdated;
  const fromLog = reconstructStateFromLog(baseDate, records);
  const expectedMd = renderSyntacticIndex(fromLog);

  if (md !== expectedMd) {
    // Check if the glossary matches the state one operation prior (log written ahead of rename).
    if (records.length > 0) {
      const prevRecords = records.slice(0, -1);
      const prevBaseDate = prevRecords.length > 0 ? null : parsedFile.lastUpdated;
      const prevState = reconstructStateFromLog(prevBaseDate, prevRecords);
      if (md === renderSyntacticIndex(prevState)) {
        throw new SyntacticIndexError(
          'The last Syntactic Index change did not finish cleanly. The previous entry state is saved in the log; inspect or recover before editing.',
          'interrupted-write',
        );
      }
    }
    throw new SyntacticIndexError(
      'The Syntactic Index file does not match its log. Your log keeps the last saved state; inspect or restore from the log before editing.',
      'log-mismatch',
    );
  }

  return { state: fromLog, indexPath, logPath, initialMd: md, initialLogRaw: initialLogRaw ?? '' };
}

function parseCliArgs(argv) {
  const flags = {};
  const positional = [];
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg.startsWith('--')) {
      const key = arg.slice(2);
      if (key.includes('=')) {
        throw new SyntacticIndexError(
          'Pass options as separate --flag value arguments instead of --flag=value.',
          'invalid-input',
        );
      }
      if (!ALL_KNOWN_FLAGS.has(key)) {
        throw new SyntacticIndexError('Unknown CLI flag.', 'invalid-input');
      }
      if (BOOLEAN_FLAGS.has(key)) {
        flags[key] = true;
        continue;
      }
      const next = argv[i + 1];
      if (next === undefined || next.startsWith('--')) {
        throw new SyntacticIndexError(`Flag --${key} requires a value.`, 'invalid-input');
      }
      flags[key] = next;
      i++;
    } else {
      positional.push(arg);
    }
  }
  return { verb: positional[0] ?? null, rest: positional.slice(1), flags };
}

export function runSampleCommand(argv, hooks = {}) {
  const { verb, rest, flags } = parseCliArgs(argv);
  const now = typeof flags.now === 'string' ? flags.now : DEFAULT_SAMPLE_NOW;
  const jsonOut = flags.json === true;

  if (!verb) {
    throw new SyntacticIndexError(
      'Provide a verb: init, lookup, detect, capture, tune, remove, undo, digest, or check.',
      'invalid-input',
    );
  }
  if (rest.length > 0) {
    throw new SyntacticIndexError(
      'Unexpected positional argument. Pass options as --flag value and quote multi-word values.',
      'invalid-input',
    );
  }
  const allowedFlags = VERB_FLAGS[verb];
  if (!allowedFlags) {
    throw new SyntacticIndexError(
      'Unknown verb. Expected one of: init, lookup, detect, capture, tune, remove, undo, digest, check.',
      'invalid-input',
    );
  }
  for (const key of Object.keys(flags)) {
    if (!allowedFlags.has(key)) {
      throw new SyntacticIndexError(`Unknown flag --${key} for ${verb}.`, 'invalid-input');
    }
  }

  const absDir = assertSafeDir(flags.dir);

  if (verb === 'init') {
    const release = acquireSampleLock(absDir, now);
    const created = [];
    const INIT_TMP_RE =
      /^\.tmp-(?:SYNTACTIC_INDEX\.md|\.si-log\.jsonl|SAMPLE-ONLY|\.si\.lock(?:\.reclaim)?)-(\d+)-[0-9a-f-]+$/i;
    try {
      const existing = readdirSync(absDir).filter((name) => name !== LOCK_FILE);
      if (existing.length > 0) {
        // Allow retrying an interrupted init only when no SAMPLE-ONLY marker exists and
        // every leftover file is an unmodified initial init artifact (.si-log.jsonl empty,
        // SYNTACTIC_INDEX.md byte-identical to default empty template, or dead-PID init temp file).
        let resumable = true;
        const staleTmps = [];
        for (const name of existing) {
          if (name === LOG_FILE) {
            try {
              assertNotSymlink(join(absDir, LOG_FILE), LOG_FILE);
              if (readFileSync(join(absDir, LOG_FILE), 'utf8') !== '') resumable = false;
            } catch {
              resumable = false;
            }
          } else if (name === INDEX_FILE) {
            try {
              assertNotSymlink(join(absDir, INDEX_FILE), INDEX_FILE);
              const rawIdx = readFileSync(join(absDir, INDEX_FILE), 'utf8');
              const parsed = parseSyntacticIndex(rawIdx).state;
              const canonicalEmpty = renderSyntacticIndex(emptyState({ lastUpdated: parsed.lastUpdated }));
              if (parsed.entries.length !== 0 || rawIdx !== canonicalEmpty) resumable = false;
            } catch {
              resumable = false;
            }
          } else {
            const tmpMatch = name.match(INIT_TMP_RE);
            if (!tmpMatch) {
              resumable = false;
            } else {
              const tmpPid = Number(tmpMatch[1]);
              if (probePid(tmpPid) !== 'dead') {
                resumable = false;
              } else {
                staleTmps.push(join(absDir, name));
              }
            }
          }
          if (!resumable) break;
        }
        if (!resumable) {
          throw new SyntacticIndexError(
            'Run init in an empty folder so existing files are never overwritten.',
            'dir-not-empty',
          );
        }
        for (const t of staleTmps) {
          try {
            unlinkSync(t);
          } catch {
            /* best effort */
          }
        }
      }
      const initState = emptyState({ lastUpdated: now.slice(0, 10) });
      const md = renderSyntacticIndex(initState);
      const logPath = join(absDir, LOG_FILE);
      const indexPath = join(absDir, INDEX_FILE);
      const markerPath = join(absDir, MARKER_FILE);
      atomicWriteFile(logPath, '', LOG_FILE);
      created.push(logPath);
      atomicWriteFile(indexPath, md, INDEX_FILE);
      created.push(indexPath);
      if (typeof hooks.beforeMarkerWrite === 'function') {
        hooks.beforeMarkerWrite({ absDir });
      }
      atomicWriteFile(markerPath, 'Invented sample Syntactic Index folder.\n', MARKER_FILE);
      created.push(markerPath);
      const result = { ok: true, verb: 'init', revision: 0, entries: 0 };
      return jsonOut ? JSON.stringify(result, null, 2) : 'Initialized empty sample Syntactic Index.';
    } catch (err) {
      for (const p of created) {
        try {
          unlinkSync(p);
        } catch {
          /* best effort */
        }
      }
      throw err;
    } finally {
      release();
    }
  }

  assertSampleMarker(absDir);

  const loadConsistentSnapshot = () => {
    const checkLocks = () => {
      const lockInfo = inspectLockFile(join(absDir, LOCK_FILE), LOCK_FILE);
      if (lockInfo.exists && lockInfo.malformed) {
        throw new SyntacticIndexError(
          'The .si.lock file is malformed. Confirm no Syntactic Index process is running, remove .si.lock, and run check again.',
          'lock-malformed',
        );
      }
      if (lockInfo.exists && lockInfo.pidState === 'alive') {
        throw new SyntacticIndexError(
          'A Syntactic Index save is currently in progress. Wait a moment and try again.',
          'lock-busy',
        );
      }
      const reclaimInfo = inspectLockFile(join(absDir, RECLAIM_LOCK_FILE), RECLAIM_LOCK_FILE);
      if (reclaimInfo.exists && (reclaimInfo.malformed || reclaimInfo.pidState !== 'alive')) {
        throw new SyntacticIndexError(
          'A stale or malformed .si.lock.reclaim file was left behind. Confirm no writer is running, remove .si.lock.reclaim, and run check again.',
          'reclaim-lock-stale',
        );
      }
      if (reclaimInfo.exists && reclaimInfo.pidState === 'alive') {
        throw new SyntacticIndexError(
          'A Syntactic Index lock recovery is currently in progress. Wait a moment and try again.',
          'lock-busy',
        );
      }
    };

    // Read a consistent snapshot across log + index so a save running or finishing mid-read
    // is never misreported as an interrupted write. Always verify non-symlink BEFORE reading.
    for (let attempt = 0; attempt < 2; attempt++) {
      checkLocks();
      const logPath = join(absDir, LOG_FILE);
      const indexPath = join(absDir, INDEX_FILE);
      assertNotSymlink(logPath, LOG_FILE);
      assertNotSymlink(indexPath, INDEX_FILE);
      const logBefore = existsSync(logPath) ? readFileSync(logPath, 'utf8') : null;
      const mdBefore = existsSync(indexPath) ? readFileSync(indexPath, 'utf8') : null;
      if (typeof hooks.afterCheckRead === 'function') {
        hooks.afterCheckRead({ attempt, logPath, indexPath });
      }
      let resultState = null;
      let loadErr = null;
      try {
        resultState = loadCheckedState(absDir).state;
      } catch (err) {
        loadErr = err;
      }
      checkLocks();
      assertNotSymlink(logPath, LOG_FILE);
      assertNotSymlink(indexPath, INDEX_FILE);
      const logAfter = existsSync(logPath) ? readFileSync(logPath, 'utf8') : null;
      const mdAfter = existsSync(indexPath) ? readFileSync(indexPath, 'utf8') : null;
      if (logBefore !== logAfter || mdBefore !== mdAfter) {
        if (attempt === 0) continue;
        throw new SyntacticIndexError(
          'A Syntactic Index save is currently in progress. Wait a moment and try again.',
          'lock-busy',
        );
      }
      if (loadErr) throw loadErr;
      return resultState;
    }
    throw new SyntacticIndexError(
      'A Syntactic Index save is currently in progress. Wait a moment and try again.',
      'lock-busy',
    );
  };

  if (verb === 'check') {
    const resultState = loadConsistentSnapshot();
    const result = {
      ok: true,
      verb: 'check',
      revision: resultState.revision,
      entries: resultState.entries.length,
    };
    return jsonOut
      ? JSON.stringify(result, null, 2)
      : `Syntactic Index and log match (${resultState.entries.length} entries, revision ${resultState.revision}).`;
  }

  if (verb === 'lookup') {
    const state = loadConsistentSnapshot();
    if (state.entries.length === 0) {
      const msg = 'No terms in the Syntactic Index yet. Add one with capture or a first-use flag.';
      return jsonOut ? JSON.stringify({ status: 'empty', message: msg, matches: [] }, null, 2) : msg;
    }
    const res = lookupTerm(state, flags.query, {
      limit: flags.limit !== undefined ? parseStrictNonNegInt(flags.limit, 'limit') : undefined,
      includeTentative: flags['active-only'] ? false : true,
    });
    if (jsonOut) return JSON.stringify(res, null, 2);
    if (res.status === 'not_found') return 'No match found in the Syntactic Index.';
    return res.matches
      .map((m) => `${m.term} [${m.category}, ${m.status}]: ${m.definition}`)
      .join('\n');
  }

  if (verb === 'detect') {
    const candidates = detectFirstUseFlags(flags.text ?? '');
    if (jsonOut) return JSON.stringify({ candidates }, null, 2);
    if (candidates.length === 0) return 'No first-use flags detected.';
    return candidates.map((c) => `[${c.kind}] ${c.term}: ${c.definition}`).join('\n');
  }

  if (verb === 'digest') {
    const state = loadConsistentSnapshot();
    if (state.entries.length === 0) {
      const msg = 'No terms in the Syntactic Index yet. Add one with capture or a first-use flag.';
      return jsonOut ? JSON.stringify({ status: 'empty', message: msg }, null, 2) : msg;
    }
    const digest = buildStartupDigest(state, {
      maxChars:
        flags['max-chars'] !== undefined ? parseStrictNonNegInt(flags['max-chars'], 'max-chars') : undefined,
      includeTentative: flags['include-tentative'] === true,
    });
    return jsonOut ? JSON.stringify({ digest, length: digest.length }, null, 2) : digest.trimEnd();
  }

  // Mutating verbs: serialize via exclusive lock and commit write-ahead log before index file.
  if (verb === 'capture' || verb === 'tune' || verb === 'remove' || verb === 'undo') {
    const release = acquireSampleLock(absDir, now);
    try {
      const { state, indexPath, logPath, initialMd, initialLogRaw } = loadCheckedState(absDir);
      const actor = typeof flags.actor === 'string' ? flags.actor : 'person';
      const actorId =
        typeof flags['actor-id'] === 'string'
          ? flags['actor-id']
          : actor === 'person'
            ? 'person'
            : undefined;
      let opId;
      if (typeof flags['op-id'] === 'string') {
        opId = flags['op-id'];
      } else {
        const usedOpIds = new Set(state.log.map((r) => r.opId));
        let n = state.revision + 1;
        while (usedOpIds.has(`op-${n}`)) n++;
        opId = `op-${n}`;
      }
      const expectedRevision =
        flags['expected-revision'] !== undefined
          ? parseStrictNonNegInt(flags['expected-revision'], 'expected-revision')
          : state.revision;

      let op;
      if (verb === 'capture') {
        op = {
          opId,
          kind: 'capture',
          now,
          actor,
          actorId,
          term: flags.term,
          definition: flags.definition,
          category: flags.category ?? 'acronyms',
          status: flags.status ?? (actor === 'agent' ? 'tentative' : 'active'),
          source: flags.source ?? 'manual',
          evidenceText: typeof flags.evidence === 'string' ? flags.evidence : undefined,
        };
      } else if (verb === 'tune') {
        op = {
          opId,
          kind: 'tune',
          now,
          actor,
          actorId,
          expectedRevision,
          term: flags.term,
          newTerm: typeof flags['new-term'] === 'string' ? flags['new-term'] : undefined,
          definition: typeof flags.definition === 'string' ? flags.definition : undefined,
          category: typeof flags.category === 'string' ? flags.category : undefined,
          status: typeof flags.status === 'string' ? flags.status : undefined,
        };
      } else if (verb === 'remove') {
        op = {
          opId,
          kind: 'remove',
          now,
          actor,
          actorId,
          expectedRevision,
          term: flags.term,
        };
      } else {
        op = {
          opId,
          kind: 'undo',
          now,
          actor,
          actorId,
          expectedRevision,
          targetOpId: flags.target,
        };
      }

      const applied = applyOperation(state, op);
      // Re-check SYNTACTIC_INDEX.md before writing the log so a concurrent manual edit refuses cleanly.
      if (readFileSync(indexPath, 'utf8') !== initialMd) {
        throw new SyntacticIndexError(
          `${INDEX_FILE} changed while saving. Your manual edit was kept; run check to inspect the log.`,
          'concurrent-edit',
        );
      }
      // Write-ahead commit: durable log first, then glossary file.
      atomicWriteFile(logPath, serializeLog(applied.state.log), LOG_FILE);
      if (typeof hooks.afterLogWrite === 'function') {
        hooks.afterLogWrite({ logPath, indexPath });
      }
      try {
        atomicWriteFile(indexPath, applied.markdown, INDEX_FILE, {
          expectedBefore: initialMd,
        });
      } catch (err) {
        // SYNTACTIC_INDEX.md was NOT replaced (concurrent edit, EPERM, ENOSPC, symlink, etc.):
        // roll back the uncommitted .si-log.jsonl record. If rollback also fails (e.g. disk full),
        // surface an accurate interrupted-write error rather than claiming nothing changed.
        let rolledBack = false;
        try {
          atomicWriteFile(logPath, initialLogRaw, LOG_FILE);
          rolledBack = true;
        } catch {
          rolledBack = false;
        }
        if (!rolledBack) {
          throw new SyntacticIndexError(
            'Could not finish saving SYNTACTIC_INDEX.md and could not roll back .si-log.jsonl. Run check to inspect and recover.',
            'interrupted-write',
          );
        }
        throw err;
      }
      return jsonOut
        ? JSON.stringify(applied.receipt, null, 2)
        : `Saved ${verb} (${applied.receipt.opId}, revision ${applied.receipt.revision}).`;
    } finally {
      release();
    }
  }

  throw new SyntacticIndexError(
    'Unknown verb. Expected one of: init, lookup, detect, capture, tune, remove, undo, digest, check.',
    'invalid-input',
  );
}

const isMain = process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  try {
    const out = runSampleCommand(process.argv.slice(2));
    process.stdout.write(`${out}\n`);
  } catch (err) {
    const message =
      err instanceof SyntacticIndexError
        ? err.message
        : 'Syntactic Index command failed without changing saved files.';
    process.stderr.write(`${message}\n`);
    process.exit(1);
  }
}
