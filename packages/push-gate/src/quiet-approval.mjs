// A quiet-hours exception covers one checked request, for the rest of one
// New York night. Nothing in the agent's request can supply an approval.
import { createHash } from 'node:crypto';
import { createInterface } from 'node:readline';
import { checkRequest, REQUEST_ID } from './checks.mjs';
import { FULL_NAME } from './constants.mjs';
import { secretLookalike } from './errors.mjs';
import { quietUntil, sayTime } from './pace.mjs';
import { createStore } from './store.mjs';

function receiptKey({ id, request, origin, takenAt }, until) {
  // An older in-progress request won't yet have the original file identity.
  const instance = origin ?? `working-${takenAt}`;
  return createHash('sha256').update(JSON.stringify([FULL_NAME, id, instance, request, until])).digest('hex');
}

function currentItem(store, id) {
  const working = store.listWorking().find((item) => item.id === id);
  if (working) return working.finished ? null : working;
  const entry = store.listWaiting().find((one) => one.id === id);
  if (!entry) return null;
  const { raw, origin } = store.readWaiting(entry);
  const { request } = checkRequest(raw);
  return request ? { id, origin, request } : null;
}

function describe(request) {
  if (request.kind === 'push') {
    const next = request.pullRequest ? 'open or update the pull request and label it' : 'record the review on any open pull request';
    return `push ${request.commit} to ${request.branch}, then ${next}`;
  }
  if (request.kind === 'reply') return `reply to comment ${request.inReplyTo} on pull request #${request.pull}`;
  return request.target.issue ? `comment on issue #${request.target.issue}` : `comment on pull request #${request.target.pull}`;
}

// Only record the local account number, never a name, command, free-form
// justification, comment body or token. This isn't a separate human identity.
function receipt(item, until, approvedAt, uid) {
  return {
    key: receiptKey(item, until),
    id: item.id,
    agent: item.request.agent,
    kind: item.request.kind,
    method: 'interactive-terminal',
    uid,
    approvedAt: new Date(approvedAt).toISOString(),
    expiresAt: new Date(until).toISOString(),
  };
}

/** Recheck on each send, even if the request has already started. */
export function quietApproval(store, item, ms, until) {
  if (!item || !until) return null;
  const saved = store.readApproval(receiptKey(item, until));
  if (!saved || !Number.isSafeInteger(saved.uid) || saved.uid < 0) return null;
  const approvedAt = Date.parse(saved.approvedAt);
  if (!Number.isFinite(approvedAt) || approvedAt > ms || quietUntil(approvedAt) !== until) return null;
  const expected = receipt(item, until, approvedAt, saved.uid);
  return Object.entries(expected).every(([name, value]) => saved[name] === value) ? expected : null;
}

async function confirmInTerminal(input, output, question, expected) {
  if (!input.isTTY || !output.isTTY) return false;
  const prompt = createInterface({ input, terminal: false });
  try {
    const first = prompt[Symbol.asyncIterator]().next();
    output.write(question);
    const answer = await first;
    return !answer.done && answer.value === expected;
  } finally {
    prompt.close();
  }
}

/** Never hold the run lock while the owner is reading the question. */
export async function allow({ home, shared, now = Date.now, input = process.stdin, output = process.stdout }, id) {
  const no = (line) => ({ ok: false, line });
  if (typeof id !== 'string' || !REQUEST_ID.test(id) || secretLookalike(id)) return no('Name the request to let through, as push-gate status shows it.');
  const store = createStore({ home, shared });
  const item = currentItem(store, id);
  if (!item || typeof item.request.agent !== 'string') return no(`No waiting request is named "${id}". Run push-gate status to see the names.`);
  const until = quietUntil(now());
  if (!until) return no('Quiet hours are over. A request cannot be approved for a future night.');
  const uid = process.getuid?.();
  if (!Number.isSafeInteger(uid)) return no('Cannot identify the local account. The request stays in the queue.');
  const action = describe(item.request);
  if (secretLookalike(action)) return no('The target looks like a secret. Check the request before trying again.');
  const expected = `ALLOW ${id}`;
  const question = `${FULL_NAME} — ${item.request.agent} asks to ${action}.\nLet only "${id}" through quiet hours until ${sayTime(until)}? Type "${expected}" to confirm, or press Return to cancel. `;
  if (!(await confirmInTerminal(input, output, question, expected))) return no('No approval saved. The owner must confirm the exact request in an interactive terminal.');
  if (!store.lock(now())) return no('The gate is running. No approval saved. Check status and try again.');
  try {
    const current = currentItem(store, id);
    const ms = now();
    if (!current || quietUntil(ms) !== until || receiptKey(current, until) !== receiptKey(item, until)) {
      return no('The request or the quiet hours changed. No approval saved. Check status before trying again.');
    }
    if (quietApproval(store, current, ms, until)) return no('This request already has an approval for tonight.');
    store.recordApproval(receipt(current, until, ms, uid));
    return { ok: true, line: `Request "${id}" may go during quiet hours until ${sayTime(until)}. It still passes every check and the other pace limits.` };
  } finally {
    store.unlock();
  }
}
