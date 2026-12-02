import assert from 'node:assert/strict';
import test from 'node:test';
import { SampleFirstRunEngine } from '../../src/adapters/sample-first-run-engine';
import { FirstRunRefused, FirstRunTimeout, nextFlow, plainFailure, setupSummary, startFlow, toolLine, type ToolStatus } from '../../src/domain/first-run';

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

test('the screens go in order, and the sharing question only comes after a kept fact', () => {
  let flow = nextFlow(startFlow(), { type: 'setup-done' });
  assert.equal(flow.step, 'questions');
  assert.equal(nextFlow(flow, { type: 'questions-done' }).step, 'room');
  flow = nextFlow(flow, { type: 'kept', memoryId: 'm1', text: 'Invented fact' });
  flow = nextFlow(flow, { type: 'kept', memoryId: 'm1', text: 'Invented fact' });
  assert.equal(flow.kept.length, 1);
  flow = nextFlow(flow, { type: 'questions-done' });
  assert.equal(flow.step, 'share');
  flow = nextFlow(flow, { type: 'shared', allow: false });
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
