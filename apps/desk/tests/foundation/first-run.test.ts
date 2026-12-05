import assert from 'node:assert/strict';
import test from 'node:test';
import { SampleFirstRunEngine } from '../../src/adapters/sample-first-run-engine';
import {
  FirstRunRefused, FirstRunTimeout, LATER_DESTINATION, laterRefresh, nextFlow, plainFailure, roomDestination, setupSummary, startFlow, toolLine,
  type SetupReport, type ToolStatus,
} from '../../src/domain/first-run';

const tool = (over: Partial<ToolStatus>): ToolStatus => ({ id: 'claude', name: 'Claude (Claude Code)', installed: true, version: null, signIn: 'subscription', ready: true, fix: null, ...over });

test('tool lines report the sign-in the person has, never a choice', () => {
  assert.equal(toolLine(tool({ signIn: 'subscription', version: '1.0' })), 'Signed in with your account (1.0)');
  assert.equal(toolLine(tool({ signIn: 'api-key' })), 'Set up with an API key');
  assert.equal(toolLine(tool({ signIn: 'both' })), 'Signed in with your account, and an API key is also set');
  assert.equal(toolLine(tool({ signIn: 'expired', ready: false })), 'Sign-in has expired');
  assert.equal(toolLine(tool({ installed: false, signIn: 'none', ready: false })), 'Not installed');
});

test('the setup summary recommends free Gemini when nothing is ready', () => {
  assert.match(setupSummary({ tools: [tool({ ready: false, signIn: 'none' })], mac: null, macProblem: null, localOffer: null, prime: null }).message, /free Gemini/);
  assert.match(setupSummary({ tools: [tool({})], mac: null, macProblem: null, localOffer: null, prime: null }).message, /play both agents/);
  assert.equal(setupSummary({ tools: [tool({}), tool({ id: 'gemini', name: 'Gemini' })], mac: null, macProblem: null, localOffer: null, prime: null }).ready, 2);
});

const report = (tools: ToolStatus[]): SetupReport => ({ tools, mac: null, macProblem: null, localOffer: null, prime: tools.find((item) => item.ready)?.id ?? null });
const gemini = (over: Partial<ToolStatus> = {}) => tool({ id: 'gemini', name: 'Gemini (Gemini CLI)', ...over });
const codex = (over: Partial<ToolStatus> = {}) => tool({ id: 'codex', name: 'ChatGPT (Codex)', ...over });
const grok = (over: Partial<ToolStatus> = {}) => tool({ id: 'grok', name: 'Grok (Grok Build)', ...over });

test('only Claude, Gemini and Grok count for the first room: ChatGPT alone is not promised a room', () => {
  const alone = setupSummary(report([codex()]));
  assert.equal(alone.ready, 0);
  assert.match(alone.message, /ChatGPT \(Codex\) can help with the questions, but can't join a room/);
  assert.doesNotMatch(alone.message, /both agents/);
  const withOne = setupSummary(report([codex(), gemini()]));
  assert.deepEqual([withOne.ready, /Gemini \(Gemini CLI\) is ready\. It will play both agents/.test(withOne.message)], [1, true]);
  assert.equal(setupSummary(report([codex(), gemini(), tool({})])).ready, 2);
  assert.equal(setupSummary(report([tool({ ready: false, signIn: 'expired' }), gemini()])).ready, 1, 'a tool that is not ready is not counted');
});

test('the room says where the question goes and which account may be charged, before it is sent', () => {
  assert.equal(roomDestination(report([tool({}), gemini({ signIn: 'api-key' })])),
    'Your question, with any facts you have allowed AI tools to see, will go to Claude (Claude Code) and Gemini (Gemini CLI). An API key is set for Gemini (Gemini CLI), so that account may be charged.');
  assert.equal(roomDestination(report([tool({})])), 'Your question, with any facts you have allowed AI tools to see, will go to Claude (Claude Code), which plays both agents.');
  assert.match(roomDestination(report([tool({ signIn: 'both' }), gemini({ signIn: 'api-key' }), grok()])),
    /will go to two of these: Claude \(Claude Code\), Gemini \(Gemini CLI\) and Grok \(Grok Build\)\. An API key is set for Claude \(Claude Code\) and Gemini \(Gemini CLI\), so those accounts may be charged\./);
  // The interview's tool can be ChatGPT on a subscription while the room's tool uses a key.
  assert.match(roomDestination(report([codex(), grok({ signIn: 'api-key' })])), /go to Grok \(Grok Build\), which plays both agents\. An API key is set for Grok/);
  assert.match(roomDestination(report([codex({ signIn: 'api-key' })])), /Nothing is sent/);
  assert.match(roomDestination(null), /may charge that account/);
  assert.match(LATER_DESTINATION, /With no tool ready, your answer stays on this Mac/);
});

test('a refusal that trying again will not fix says what has to change', () => {
  assert.match(plainFailure(new FirstRunRefused('memory-locked')), /couldn't be opened, so nothing was saved\. Allow the Keychain request/);
  assert.match(plainFailure(new FirstRunRefused('no-room-tools')), /Set up Gemini, Claude or Grok/);
  assert.equal(plainFailure(new FirstRunRefused('unknown-fact')), "The engine couldn't do that. Try again, or come back to it later.");
});

test('the sample room matches the sample setup check: no tools, no room; Gemini alone plays both seats', async () => {
  await assert.rejects(new SampleFirstRunEngine({ noTools: true }).roomAsk('Invented question'), (error: Error) => error instanceof FirstRunRefused && error.message === 'no-room-tools');
  const expired = new SampleFirstRunEngine({ expiredClaude: true });
  assert.equal(setupSummary(await expired.setupCheck()).ready, 1);
  const room = await expired.roomAsk('Invented question');
  assert.deepEqual([room.replies.length, room.silent.length], [2, 0]);
});

test('a background check keeps a draft of the question still due, and facts under review', () => {
  const due = { id: 'later-1', ask: 'Invented later question?' };
  const typing = { question: due, answer: 'Invented half-typed answer', suggested: null };
  assert.equal(laterRefresh(typing, { ...due }), typing, 'the same question: the draft stays');
  assert.deepEqual(laterRefresh(typing, { id: 'later-2', ask: 'Another?' }), { question: { id: 'later-2', ask: 'Another?' }, answer: '', suggested: null });
  assert.deepEqual(laterRefresh(typing, null), { question: null, answer: '', suggested: null }, 'no longer due (switched off): the card goes');
  const reviewing = { question: due, answer: 'Invented answer', suggested: { facts: [{ factId: 'f1', text: 'Invented fact', quote: 'Invented answer' }], note: null } };
  assert.equal(laterRefresh(reviewing, null), reviewing, 'facts waiting for Keep, Edit or Drop are never dismissed by a check');
  assert.deepEqual(laterRefresh({ question: null, answer: '', suggested: null }, due), { question: due, answer: '', suggested: null });
});

test('facts kept before Setup was left are asked about when it is opened again, and the room is told only what was confirmed', () => {
  let flow = startFlow([{ memoryId: 'm1', text: 'Invented fact' }]);
  assert.equal(flow.step, 'setup');
  flow = nextFlow(nextFlow(flow, { type: 'setup-done' }), { type: 'questions-done' });
  assert.equal(flow.step, 'share', 'the sharing question still comes');
  const yes = nextFlow(flow, { type: 'shared', allow: true, count: 1 });
  assert.deepEqual([yes.step, yes.shared, yes.sharedCount, yes.kept.length], ['room', true, 1, 0]);
  assert.equal(nextFlow(flow, { type: 'shared', allow: true, count: 0 }).sharedCount, 0, 'yes, but the engine confirmed none');
  const no = nextFlow(flow, { type: 'shared', allow: false, count: 1 });
  assert.deepEqual([no.shared, no.sharedCount], [false, 1], 'No after a Yes the engine already saved: the room is still told what AI tools can see');
});

test('the screens go in order, and the sharing question only comes after a kept fact', () => {
  let flow = nextFlow(startFlow(), { type: 'setup-done' });
  assert.equal(flow.step, 'questions');
  assert.equal(nextFlow(flow, { type: 'questions-done' }).step, 'room');
  flow = nextFlow(flow, { type: 'kept', memoryId: 'm1', text: 'Invented fact' });
  flow = nextFlow(flow, { type: 'kept', memoryId: 'm1', text: 'Invented fact' });
  assert.equal(flow.kept.length, 1);
  flow = nextFlow(flow, { type: 'questions-done' });
  assert.equal(flow.step, 'share');
  flow = nextFlow(flow, { type: 'shared', allow: false, count: 0 });
  assert.deepEqual([flow.step, flow.shared], ['room', false]);
  assert.equal(nextFlow(flow, { type: 'room-done' }).step, 'done');
  // An event for another screen changes nothing.
  assert.equal(nextFlow(startFlow(), { type: 'room-done' }).step, 'setup');
});

test('failures read as plain words, never the raw error', () => {
  assert.equal(plainFailure(new FirstRunTimeout('raw')), 'That took too long. Try again.');
  assert.doesNotMatch(plainFailure(new FirstRunRefused('invalid-payload')), /invalid-payload/);
  assert.doesNotMatch(plainFailure(new Error('SQLITE_CANTOPEN /Users/x')), /SQLITE|Users/);
});

test('the sample engine shows an expired Claude sign-in with its fix, cleared by Check again', async () => {
  const engine = new SampleFirstRunEngine({ expiredClaude: true });
  const first = await engine.setupCheck();
  const claude = first.tools.find((item) => item.id === 'claude')!;
  assert.equal(claude.signIn, 'expired');
  assert.equal(claude.fix?.command, 'claude auth login');
  assert.equal((await engine.setupCheck()).tools.find((item) => item.id === 'claude')!.signIn, 'expired', 'a plain check still sees it');
  const again = await engine.setupCheck({ again: true });
  assert.equal(again.tools.find((item) => item.id === 'claude')!.signIn, 'subscription');
});

test('the sample engine runs the four questions with skip, keep, edit, drop and sharing', async () => {
  const engine = new SampleFirstRunEngine();
  const one = await engine.interviewNext();
  assert.equal(one.question?.number, 1);
  assert.equal(one.question?.total, 4);
  const answer = await engine.interviewAnswer(one.question!.id, 'Invented Sam');
  assert.equal(answer.facts.length, 1);
  const kept = await engine.factDecide(answer.facts[0].factId, 'edit', 'Your name is Invented Sam.');
  assert.ok(kept.memoryId);
  const two = await engine.interviewNext();
  assert.equal(two.question?.number, 2);
  await engine.interviewSkip(two.question!.id);
  const three = await engine.interviewNext();
  const dropped = await engine.factDecide((await engine.interviewAnswer(three.question!.id, 'Invented answer')).facts[0].factId, 'drop');
  assert.equal(dropped.memoryId, null);
  await assert.rejects(engine.factDecide('no-such-fact', 'keep'), FirstRunRefused);
  assert.equal((await engine.interviewStop()).nudge !== null, true);
  assert.equal((await engine.interviewStop()).nudge, null, 'the nudge is said at most once');
  assert.deepEqual((await engine.factsShare([kept.memoryId!], false)).allowed, []);
  assert.deepEqual((await engine.factsShare([kept.memoryId!], true)).allowed, [kept.memoryId]);
  const room = await engine.roomAsk('Invented question');
  assert.equal(room.replies.length, 2);
  assert.equal(room.factsShared, 1);
});

test('later questions come at most once every 20 hours, and Stop asking turns them off', async () => {
  let now = Date.parse('2026-11-30T09:00:00Z');
  const engine = new SampleFirstRunEngine({ now: () => now });
  assert.equal((await engine.laterNext()).question, null, 'none before the first four questions are done');
  await engine.interviewStop();
  const first = await engine.laterNext();
  assert.ok(first.question);
  await engine.laterSkip(first.question!.id);
  now += 19 * 3_600_000;
  assert.equal((await engine.laterNext()).question, null);
  now += 2 * 3_600_000;
  const second = await engine.laterNext();
  assert.ok(second.question);
  assert.notEqual(second.question!.id, first.question!.id, 'a skipped question is never asked again');
  assert.deepEqual(await engine.laterSet(false), { on: false });
  assert.deepEqual(await engine.laterNext(), { question: null, on: false });
  await engine.laterSet(true);
  assert.equal((await engine.laterNext()).on, true);
});
