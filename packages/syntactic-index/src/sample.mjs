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

function isPidAlive(pid) {
  if (!Number.isSafeInteger(pid) || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch (err) {
    return err?.code === 'EPERM';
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

function atomicWriteFile(filePath, content, fileLabel) {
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
  try {
    writeFileSync(fd, content, 'utf8');
  } finally {
    closeSync(fd);
  }
  try {
    if (mode !== 0o600) chmodSync(tmpPath, mode);
    renameSync(tmpPath, filePath);
  } catch (err) {
    try {
      unlinkSync(tmpPath);
    } catch {
      /* best effort */
    }
    throw err;
  }
}

function publishLockViaLink(lockPath, payloadObj, label) {
  assertNotSymlink(lockPath, label);
  const dir = dirname(lockPath);
  const tmpPath = join(dir, `.tmp-${label}-${process.pid}-${randomUUID()}`);
  const fd = openSync(tmpPath, 'wx', 0o600);
  try {
    writeFileSync(fd, `${JSON.stringify(payloadObj)}\n`, 'utf8');
  } finally {
    closeSync(fd);
  }
  try {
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
    if (!parsed || typeof parsed !== 'object' || !Number.isSafeInteger(parsed.pid) || parsed.pid <= 0) {
      return { exists: true, malformed: true, dev: st.dev, ino: st.ino, raw };
    }
    return {
      exists: true,
      malformed: false,
      pid: parsed.pid,
      token: typeof parsed.token === 'string' ? parsed.token : null,
      at: typeof parsed.at === 'string' ? parsed.at : null,
      alive: isPidAlive(parsed.pid),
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
  if (snap.alive) {
    throw new SyntacticIndexError(
      'Another Syntactic Index save is running. Wait a moment and try again.',
      'lock-busy',
    );
  }

  // Confirmed dead PID: acquire short-lived atomic reclaim guard before touching .si.lock.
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
      !verify.alive &&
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
  if (!existsSync(logPath)) return [];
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

export function reconstructStateFromLog(baseLastUpdated, records) {
  const state = emptyState({ lastUpdated: baseLastUpdated });
  for (const rec of records) {
    if (rec.kind === 'capture') {
      state.entries.push(structuredClone(rec.after));
    } else if (rec.kind === 'tune') {
      const idx = state.entries.findIndex((e) => e.normalizedTerm === rec.before.normalizedTerm);
      if (idx === -1) {
        throw new SyntacticIndexError(`Log replay failed at "${rec.opId}".`, 'log-corrupt');
      }
      state.entries[idx] = structuredClone(rec.after);
    } else if (rec.kind === 'remove') {
      const idx = state.entries.findIndex((e) => e.normalizedTerm === rec.before.normalizedTerm);
      if (idx === -1) {
        throw new SyntacticIndexError(`Log replay failed at "${rec.opId}".`, 'log-corrupt');
      }
      state.entries.splice(idx, 1);
    } else if (rec.kind === 'undo') {
      const target = state.log.find((r) => r.opId === rec.targetOpId);
      if (!target) {
        throw new SyntacticIndexError(`Log replay failed at undo "${rec.opId}".`, 'log-corrupt');
      }
      if (target.kind === 'capture') {
        const idx = state.entries.findIndex((e) => e.normalizedTerm === target.after.normalizedTerm);
        if (idx !== -1) state.entries.splice(idx, 1);
      } else if (target.kind === 'tune') {
        const idx = state.entries.findIndex((e) => e.normalizedTerm === target.after.normalizedTerm);
        if (idx !== -1) state.entries[idx] = structuredClone(target.before);
      } else if (target.kind === 'remove') {
        state.entries.push(structuredClone(target.before));
      }
      target.undoneBy = rec.opId;
    } else {
      throw new SyntacticIndexError(`Unknown log kind "${String(rec.kind)}".`, 'log-corrupt');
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
  if (!existsSync(indexPath)) {
    throw new SyntacticIndexError(
      'SYNTACTIC_INDEX.md is missing from this sample folder. Run init in an empty folder first.',
      'missing-index',
    );
  }
  const md = readFileSync(indexPath, 'utf8');
  const records = readLogRecords(logPath);
  const parsedFile = parseSyntacticIndex(md).state;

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

  return { state: fromLog, indexPath, logPath };
}

function parseCliArgs(argv) {
  const flags = {};
  const positional = [];
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg.startsWith('--')) {
      const key = arg.slice(2);
      const next = argv[i + 1];
      if (next === undefined || next.startsWith('--')) {
        flags[key] = true;
      } else {
        flags[key] = next;
        i++;
      }
    } else {
      positional.push(arg);
    }
  }
  return { verb: positional[0] ?? null, rest: positional.slice(1), flags };
}

export function runSampleCommand(argv, hooks = {}) {
  const { verb, flags } = parseCliArgs(argv);
  const now = typeof flags.now === 'string' ? flags.now : DEFAULT_SAMPLE_NOW;
  const jsonOut = flags.json === true;

  if (!verb) {
    throw new SyntacticIndexError(
      'Provide a verb: init, lookup, detect, capture, tune, remove, undo, digest, or check.',
      'invalid-input',
    );
  }

  const absDir = assertSafeDir(flags.dir);

  if (verb === 'init') {
    const existing = readdirSync(absDir);
    if (existing.length > 0) {
      throw new SyntacticIndexError(
        'Run init in an empty folder so existing files are never overwritten.',
        'dir-not-empty',
      );
    }
    const initState = emptyState({ lastUpdated: now.slice(0, 10) });
    const md = renderSyntacticIndex(initState);
    atomicWriteFile(join(absDir, MARKER_FILE), 'Invented sample Syntactic Index folder.\n', MARKER_FILE);
    atomicWriteFile(join(absDir, LOG_FILE), '', LOG_FILE);
    atomicWriteFile(join(absDir, INDEX_FILE), md, INDEX_FILE);
    const result = { ok: true, verb: 'init', revision: 0, entries: 0 };
    return jsonOut ? JSON.stringify(result, null, 2) : 'Initialized empty sample Syntactic Index.';
  }

  assertSampleMarker(absDir);

  if (verb === 'check') {
    const lockInfo = inspectLockFile(join(absDir, LOCK_FILE), LOCK_FILE);
    if (lockInfo.exists && lockInfo.malformed) {
      throw new SyntacticIndexError(
        'The .si.lock file is malformed. Confirm no Syntactic Index process is running, remove .si.lock, and run check again.',
        'lock-malformed',
      );
    }
    const reclaimInfo = inspectLockFile(join(absDir, RECLAIM_LOCK_FILE), RECLAIM_LOCK_FILE);
    if (reclaimInfo.exists && (reclaimInfo.malformed || !reclaimInfo.alive)) {
      throw new SyntacticIndexError(
        'A stale or malformed .si.lock.reclaim file was left behind. Confirm no writer is running, remove .si.lock.reclaim, and run check again.',
        'reclaim-lock-stale',
      );
    }
    const { state } = loadCheckedState(absDir);
    const result = { ok: true, verb: 'check', revision: state.revision, entries: state.entries.length };
    return jsonOut
      ? JSON.stringify(result, null, 2)
      : `Syntactic Index and log match (${state.entries.length} entries, revision ${state.revision}).`;
  }

  if (verb === 'lookup') {
    const { state } = loadCheckedState(absDir);
    if (state.entries.length === 0) {
      const msg = 'No terms in the Syntactic Index yet. Add one with capture or a first-use flag.';
      return jsonOut ? JSON.stringify({ status: 'empty', message: msg, matches: [] }, null, 2) : msg;
    }
    const res = lookupTerm(state, flags.query, {
      limit: flags.limit !== undefined ? Number(flags.limit) : undefined,
      includeTentative: flags['active-only'] ? false : true,
    });
    if (jsonOut) return JSON.stringify(res, null, 2);
    if (res.status === 'not_found') return `No match found for "${flags.query}".`;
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
    const { state } = loadCheckedState(absDir);
    if (state.entries.length === 0) {
      const msg = 'No terms in the Syntactic Index yet. Add one with capture or a first-use flag.';
      return jsonOut ? JSON.stringify({ status: 'empty', message: msg }, null, 2) : msg;
    }
    const digest = buildStartupDigest(state, {
      maxChars: flags['max-chars'] !== undefined ? Number(flags['max-chars']) : undefined,
      includeTentative: flags['include-tentative'] === true,
    });
    return jsonOut ? JSON.stringify({ digest, length: digest.length }, null, 2) : digest.trimEnd();
  }

  // Mutating verbs: serialize via exclusive lock and commit write-ahead log before index file.
  if (verb === 'capture' || verb === 'tune' || verb === 'remove' || verb === 'undo') {
    const release = acquireSampleLock(absDir, now);
    try {
      const { state, indexPath, logPath } = loadCheckedState(absDir);
      const actor = typeof flags.actor === 'string' ? flags.actor : 'person';
      const actorId =
        typeof flags['actor-id'] === 'string'
          ? flags['actor-id']
          : actor === 'person'
            ? 'person'
            : undefined;
      const opId = typeof flags['op-id'] === 'string' ? flags['op-id'] : `op-${state.revision + 1}`;
      const expectedRevision =
        flags['expected-revision'] !== undefined ? Number(flags['expected-revision']) : state.revision;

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
      // Write-ahead commit: durable log first, then glossary file.
      atomicWriteFile(logPath, serializeLog(applied.state.log), LOG_FILE);
      if (typeof hooks.afterLogWrite === 'function') {
        hooks.afterLogWrite({ logPath, indexPath });
      }
      atomicWriteFile(indexPath, applied.markdown, INDEX_FILE);
      return jsonOut
        ? JSON.stringify(applied.receipt, null, 2)
        : `Saved ${verb} (${applied.receipt.opId}, revision ${applied.receipt.revision}).`;
    } finally {
      release();
    }
  }

  throw new SyntacticIndexError(`Unknown verb "${verb}".`, 'invalid-input');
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
