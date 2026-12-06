import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { initializeNativeProof } from '../../src/app/native-bootstrap';
import { FIRST_RUN_REASONS } from '../../src/adapters/native-first-run-codec';
import { NativeProofCodec, type NativeProofRequest } from '../../src/adapters/native-host-codec';
import { FirstRunRefused, FirstRunTimeout, plainFailure, type FirstRunPort } from '../../src/domain/first-run';
import type { DeskState } from '../../src/domain/types';

// Invented data only. The host here is a fake standing in for the Mac app.
type Wire = Record<string, any>;
const vectors = JSON.parse(readFileSync(new URL('../fixtures/native-participant-v1.json', import.meta.url), 'utf8')) as {
  context: { connectionId: string; documentGeneration: number };
  cases: { name: string; request: Wire; reply: Wire }[];
};
const legacy = JSON.parse(readFileSync(new URL('../fixtures/native-host-v1.json', import.meta.url), 'utf8')) as typeof vectors;
const sample = (name: string) => structuredClone(vectors.cases.find((entry) => entry.name === name)!);
const bootstrap = { v: 1, connectionId: vectors.context.connectionId, generation: vectors.context.documentGeneration };
const nextIds = () => {
  let index = 0;
  return () => `b0000000-0000-4000-8000-${String(++index).padStart(12, '0')}`;
};
const participantHost = sample('host.capabilities on a participant host').reply.capabilities.operations as string[];
const plainHost = participantHost.slice(0, 7);

const invented = {
  setup: {
    tools: [
      { id: 'claude', name: 'Claude (Claude Code)', installed: true, version: 'invented 1.0', signIn: 'expired', ready: false,
        fix: { text: 'Open Terminal, run this, sign in, then press Check again.', command: 'claude auth login' } },
      { id: 'gemini', name: 'Gemini (Gemini CLI)', installed: true, version: null, signIn: 'api-key', ready: true, fix: null },
    ],
    prime: 'gemini',
    mac: { summary: 'Invented Mac summary.', checks: [{ id: 'macos', state: 'pass', message: 'Invented macOS line', fix: null }] },
    macProblem: null,
    localOffer: null,
  },
  answer: { facts: [{ factId: 'invented-fact-1', text: 'Your name is Invented Sam.', quote: 'Invented Sam' }], note: null },
};

function host(operations: string[], firstRun?: (request: Wire) => Wire) {
  const events = new EventTarget();
  const sent: Wire[] = [];
  const record = structuredClone(legacy.cases.find((entry) => entry.name === 'workspace.read')!.reply.record) as DeskState;
  const base = (request: Wire) => ({ v: 1, connectionId: request.connectionId, generation: request.generation,
    operation: request.operation, requestId: request.requestId });
  const response = (request: Wire): Wire => {
    if (request.operation === 'host.capabilities') {
      const capabilities = sample('host.capabilities on a participant host').reply.capabilities;
      capabilities.operations = [...operations];
      return { ...base(request), outcome: 'ok', capabilities };
    }
    if (request.operation === 'participant.availability') {
      return { ...base(request), outcome: 'ok', participants: sample('participant.availability confirmation: not yet confirmed this launch').reply.participants };
    }
    if (request.operation === 'workspace.read') return { ...base(request), outcome: 'ok', revision: record.revision, record: structuredClone(record) };
    if (request.operation === 'firstRun.ask' && firstRun) return { ...base(request), ...firstRun(request) };
    throw new Error(`Unexpected operation ${request.operation}`);
  };
  return { sent, environment: { bootstrap, events, postMessage: async (request: Wire) => { sent.push(structuredClone(request)); return response(request); } } };
}

async function engineFor(answer: (request: Wire) => Wire, operations = [...plainHost, 'firstRun.ask']) {
  const h = host(operations, answer);
  const initialized = await initializeNativeProof(h.environment, { requestId: nextIds(), timeoutMs: 200 });
  assert.equal(initialized.kind, 'ready');
  if (initialized.kind !== 'ready') throw new Error('not ready');
  return { h, runtime: initialized.runtime, port: initialized.runtime.firstRun as FirstRunPort };
}

for (const [label, operations, expected] of [
  ['the seven', plainHost, false],
  ['the seven and first run', [...plainHost, 'firstRun.ask'], true],
  ['the twelve', participantHost, false],
  ['the twelve and first run', [...participantHost, 'firstRun.ask'], true],
] as const) {
  test(`a host listing ${label} ${expected ? 'gets' : "doesn't get"} the real first-run engine`, async () => {
    const h = host([...operations], () => ({ outcome: 'refused', reason: 'first-run-off' }));
    const initialized = await initializeNativeProof(h.environment, { requestId: nextIds(), timeoutMs: 200 });
    assert.equal(initialized.kind, 'ready');
    if (initialized.kind !== 'ready') return;
    assert.equal(initialized.runtime.firstRun !== undefined, expected);
    if (expected) assert.equal(initialized.runtime.firstRun!.sample, false);
    initialized.runtime.revoke();
    assert.equal(initialized.runtime.firstRun, undefined, 'nothing is reachable after the window locks or closes');
  });
}

test('first run listed anywhere but last makes the window unavailable', async () => {
  const operations = [...plainHost];
  operations.splice(3, 0, 'firstRun.ask');
  const initialized = await initializeNativeProof(host(operations).environment, { requestId: nextIds(), timeoutMs: 200 });
  assert.equal(initialized.kind, 'unavailable');
});

test('each screen request is one firstRun.ask carrying exactly the request and its body', async () => {
  const { h, port } = await engineFor((request) => {
    switch (request.payload.request) {
      case 'setup.check': return { outcome: 'ok', reply: invented.setup };
      case 'interview.next': return { outcome: 'ok', reply: { intro: 'Invented intro.', question: { id: 'q-name', ask: 'Invented question?', number: 1, total: 4 }, openNow: true } };
      case 'interview.answer': return { outcome: 'ok', reply: invented.answer };
      case 'fact.decide': return { outcome: 'ok', reply: { memoryId: 'invented-memory-1' } };
      case 'interview.skip': return { outcome: 'ok', reply: {} };
      default: return { outcome: 'refused', reason: 'first-run-off' };
    }
  });
  const report = await port.setupCheck({ again: true });
  assert.equal(report.prime, 'gemini');
  assert.equal(report.tools[0].fix?.command, 'claude auth login');
  const next = await port.interviewNext({ launch: true });
  assert.equal(next.openNow, true);
  assert.equal((await port.interviewAnswer('q-name', 'Invented Sam')).facts[0].factId, 'invented-fact-1');
  assert.equal((await port.factDecide('invented-fact-1', 'edit', 'Invented wording')).memoryId, 'invented-memory-1');
  await port.interviewSkip('q-name');
  const asks = h.sent.filter((request) => request.operation === 'firstRun.ask').map((request) => request.payload);
  assert.deepEqual(asks, [
    { request: 'setup.check', body: { again: true } },
    { request: 'interview.next', body: { launch: true } },
    { request: 'interview.answer', body: { questionId: 'q-name', answer: 'Invented Sam' } },
    { request: 'fact.decide', body: { factId: 'invented-fact-1', decision: 'edit', text: 'Invented wording' } },
    { request: 'interview.skip', body: { questionId: 'q-name' } },
  ]);
});

test('a first-run refusal reason answers only firstRun.ask: on a save it is a reply off the contract, not a refusal', () => {
  const context = { connectionId: bootstrap.connectionId, documentGeneration: bootstrap.generation };
  const decoded = (operation: 'workspace.read' | 'firstRun.ask', reason: string) => {
    const codec = new NativeProofCodec(context, 4);
    const payload = operation === 'firstRun.ask' ? { request: 'later.next', body: {} } : { workspaceHandle: 'invented-handle' };
    const prepared = codec.prepare(context, { requestId: nextIds()(), operation, payload } as NativeProofRequest);
    codec.register(prepared);
    return codec.decode(JSON.stringify({ v: 1, connectionId: context.connectionId, generation: context.documentGeneration,
      operation, requestId: prepared.requestId, outcome: 'refused', reason }));
  };
  for (const reason of FIRST_RUN_REASONS) {
    assert.equal(decoded('workspace.read', reason), undefined, reason);
    assert.equal(decoded('firstRun.ask', reason)?.result.outcome, 'refused', reason);
  }
  assert.equal(decoded('workspace.read', 'store-locked')?.result.outcome, 'refused', 'the workspace keeps its own reasons');
});

test('a setup reply that names a tool it does not report is off the contract, so no screen says the answer stays on this Mac', async () => {
  const { port } = await engineFor(() => ({ outcome: 'ok', reply: { ...invented.setup, prime: 'grok' } }));
  await assert.rejects(port.setupCheck(), (error: Error) => !(error instanceof FirstRunRefused) && /contract/.test(error.message));
});

test('refusals become plain words, and a reply off the contract is never shown as data', async () => {
  const replies: Record<string, Wire> = {
    'setup.check': { outcome: 'ok', reply: { ...invented.setup, tokenPath: '/Users/invented/.secret' } },
    'room.ask': { outcome: 'refused', reason: 'first-run-timeout' },
    'fact.decide': { outcome: 'refused', reason: 'unknown-fact' },
    'later.next': { outcome: 'refused', reason: 'first-run-stopped' },
    'interview.answer': { outcome: 'ok', reply: { facts: [], note: null } },
  };
  const { port } = await engineFor((request) => replies[request.payload.request] ?? { outcome: 'refused', reason: 'first-run-off' });
  await assert.rejects(port.setupCheck(), (error: Error) => !(error instanceof FirstRunRefused) && /contract/.test(error.message));
  await assert.rejects(port.roomAsk('Invented question'), FirstRunTimeout);
  await assert.rejects(port.factDecide('gone', 'keep'), FirstRunRefused);
  await assert.rejects(port.laterNext(), (error: Error) => plainFailure(error) === "The engine isn't answering right now. Try again in a moment.");
  await assert.rejects(port.interviewAnswer('q', 'Invented'), /contract/, 'an answer always suggests at least one fact');
});

test('a reply with an unknown refusal reason or extra envelope field is dropped, not trusted', async () => {
  const { port } = await engineFor((request) => request.payload.request === 'later.set'
    ? { outcome: 'ok', reply: { on: false }, extra: true }
    : { outcome: 'refused', reason: 'invented-reason' });
  await assert.rejects(port.laterSet(false), (error: Error) => !(error instanceof FirstRunRefused));
  await assert.rejects(port.laterNext(), (error: Error) => !(error instanceof FirstRunRefused));
});

test('requests the screens make at the same moment go one at a time, as the app requires', async () => {
  let inFlight = 0;
  const h = host([...plainHost, 'firstRun.ask']);
  const post = h.environment.postMessage;
  h.environment.postMessage = async (request: Wire) => {
    if (request.operation !== 'firstRun.ask') return post(request);
    h.sent.push(structuredClone(request));
    const base = { v: 1, connectionId: request.connectionId, generation: request.generation, operation: request.operation, requestId: request.requestId };
    if (inFlight > 0) return { ...base, outcome: 'refused', reason: 'first-run-busy' };
    inFlight += 1;
    await new Promise((resolve) => setTimeout(resolve, 10));
    inFlight -= 1;
    return request.payload.request === 'later.next'
      ? { ...base, outcome: 'ok', reply: { question: null, on: true } }
      : { ...base, outcome: 'ok', reply: { intro: 'Invented intro.', question: null, openNow: true } };
  };
  const initialized = await initializeNativeProof(h.environment, { requestId: nextIds(), timeoutMs: 200 });
  assert.equal(initialized.kind, 'ready');
  if (initialized.kind !== 'ready') return;
  const port = initialized.runtime.firstRun as FirstRunPort;
  const [later, next] = await Promise.all([port.laterNext(), port.interviewNext({ launch: true })]);
  assert.equal(later.on, true);
  assert.equal(next.openNow, true);
});

// The engine's own shared cases (docs/engine-helper-v2.json): every ok reply to
// a screen request must pass the page's checks unchanged.
test("every ok reply in the engine's shared cases passes the page's checks", async () => {
  const shared = JSON.parse(readFileSync(new URL('../../../../docs/engine-helper-v2.json', import.meta.url), 'utf8')) as {
    contractVersion: number; cases: { name: string; requests: Wire[]; replies: Wire[] }[];
  };
  assert.equal(shared.contractVersion, 2);
  const calls: Record<string, (port: FirstRunPort, body: Wire) => Promise<unknown>> = {
    'setup.check': (port, body) => port.setupCheck(body.again ? { again: true } : undefined),
    'interview.next': (port, body) => port.interviewNext(body.launch ? { launch: true } : undefined),
    'interview.answer': (port, body) => port.interviewAnswer(body.questionId, body.answer),
    'interview.skip': (port, body) => port.interviewSkip(body.questionId),
    'interview.stop': (port) => port.interviewStop(),
    'fact.decide': (port, body) => port.factDecide(body.factId, body.decision, body.text),
    'facts.share': (port, body) => port.factsShare(body.memoryIds, body.allow),
    'room.ask': (port, body) => port.roomAsk(body.question),
    'later.next': (port) => port.laterNext(),
    'later.answer': (port, body) => port.laterAnswer(body.questionId, body.answer),
    'later.skip': (port, body) => port.laterSkip(body.questionId),
    'later.set': (port, body) => port.laterSet(body.on),
  };
  let checked = 0;
  for (const entry of shared.cases) {
    for (const [index, reply] of entry.replies.entries()) {
      const request = entry.requests[index]?.request;
      if (!request || reply.outcome !== 'ok' || !calls[reply.operation]) continue;
      const { v, requestId, operation, outcome, ...fields } = reply;
      const { port } = await engineFor(() => ({ outcome: 'ok', reply: fields }));
      await assert.doesNotReject(calls[reply.operation](port, request.payload), `${entry.name}: ${operation}`);
      checked += 1;
    }
  }
  assert.ok(checked >= 30, `checked ${checked} replies`);
});
