// The real first-run engine, reached through the Mac app (True Convo Test
// only): each screen request becomes one `firstRun.ask`, which the app hands
// to the engine's first-run helper (docs/engine-helper-contract-v2.md). Every
// reply is checked field by field. Anything off reads as "the engine isn't
// answering", never as data.
import type { NativeHostClient, NativeRequestOutcome } from './native-host-client';
import type { NativeProofRequest, NativeProofResult } from './native-host-codec';
import { FIRST_RUN_OPERATION, type FirstRunRequest } from './native-first-run-codec';
import {
  FirstRunRefused, FirstRunTimeout,
  type AnswerResult, type FactDecision, type FirstQuestion, type FirstRunPort, type LaterQuestion, type MacCheck,
  type RoomResult, type SetupReport, type SignIn, type ToolFix, type ToolStatus,
} from '../domain/first-run';

type Obj = Record<string, unknown>;
const object = (value: unknown): value is Obj => value !== null && typeof value === 'object' && !Array.isArray(value);
const exact = (value: Obj, keys: readonly string[]) => Object.keys(value).length === keys.length && keys.every((key) => Object.hasOwn(value, key));
const str = (value: unknown, max = 8_000): value is string => typeof value === 'string' && value.length <= max;
const strOrNull = (value: unknown, max = 8_000): value is string | null => value === null || str(value, max);
const count = (value: unknown): value is number => Number.isSafeInteger(value) && (value as number) >= 0;
const list = <T,>(value: unknown, item: (entry: unknown) => entry is T, max = 200): value is T[] =>
  Array.isArray(value) && value.length <= max && value.every(item);

const SIGN_INS: readonly SignIn[] = ['subscription', 'api-key', 'both', 'none', 'unknown', 'expired'];
const STATES = ['pass', 'info', 'warn', 'stop'];

const fix = (value: unknown): value is ToolFix | null => value === null
  || object(value) && exact(value, ['text', 'command']) && str(value.text, 1_000) && strOrNull(value.command, 200);
const tool = (value: unknown): value is ToolStatus => object(value)
  && exact(value, ['id', 'name', 'installed', 'version', 'signIn', 'ready', 'fix'])
  && str(value.id, 40) && str(value.name, 200) && typeof value.installed === 'boolean' && strOrNull(value.version, 200)
  && SIGN_INS.includes(value.signIn as SignIn) && typeof value.ready === 'boolean' && fix(value.fix);
const macCheck = (value: unknown): value is MacCheck => object(value) && exact(value, ['id', 'state', 'message', 'fix'])
  && str(value.id, 80) && STATES.includes(value.state as string) && str(value.message, 1_000) && strOrNull(value.fix, 1_000);
const question = (value: unknown): value is FirstQuestion => object(value) && exact(value, ['id', 'ask', 'number', 'total'])
  && str(value.id, 200) && str(value.ask, 4_000) && count(value.number) && count(value.total);
const later = (value: unknown): value is LaterQuestion => object(value) && exact(value, ['id', 'ask'])
  && str(value.id, 200) && str(value.ask, 4_000);
const fact = (value: unknown): value is Obj => object(value) && exact(value, ['factId', 'text', 'quote'])
  && str(value.factId, 200) && str(value.text, 4_000) && str(value.quote, 4_000);

function setup(value: Obj): SetupReport | undefined {
  if (!exact(value, ['tools', 'prime', 'mac', 'macProblem', 'localOffer']) || !list(value.tools, tool, 8)
    || !strOrNull(value.prime, 40) || !strOrNull(value.macProblem, 1_000) || !strOrNull(value.localOffer, 1_000)) return undefined;
  const mac = value.mac;
  if (mac !== null && !(object(mac) && exact(mac, ['summary', 'checks']) && str(mac.summary, 1_000) && list(mac.checks, macCheck, 40))) return undefined;
  // The tool the answers go to has to be one of the tools reported, or the screens couldn't name it.
  if (value.prime !== null && !(value.tools as unknown as { id: string }[]).some((item) => item.id === value.prime)) return undefined;
  return value as unknown as SetupReport;
}
function answer(value: Obj): AnswerResult | undefined {
  return exact(value, ['facts', 'note']) && list(value.facts, fact, 3) && value.facts.length >= 1 && strOrNull(value.note, 1_000)
    ? value as unknown as AnswerResult : undefined;
}
function room(value: Obj): RoomResult | undefined {
  const seat = (entry: unknown): entry is Obj => object(entry) && exact(entry, ['name', 'character']) && str(entry.name, 80) && str(entry.character, 1_000);
  const reply = (entry: unknown): entry is Obj => object(entry) && exact(entry, ['from', 'body']) && str(entry.from, 80) && str(entry.body, 4_000);
  const silent = (entry: unknown): entry is Obj => object(entry) && exact(entry, ['seat', 'reason', 'fix']) && str(entry.seat, 80) && str(entry.reason, 300) && fix(entry.fix);
  return exact(value, ['roomId', 'seats', 'replies', 'silent', 'factsShared']) && str(value.roomId, 200)
    && list(value.seats, seat, 2) && list(value.replies, reply, 20) && list(value.silent, silent, 2) && count(value.factsShared)
    ? value as unknown as RoomResult : undefined;
}
const empty = (value: Obj) => exact(value, []) ? true as const : undefined;

/** Timeouts on the page sit past the app's own (5 s, 30 s, 4 min), so the app's answer comes first. */
export const FIRST_RUN_PAGE_TIMEOUT_MS = 5 * 60_000;

export class NativeFirstRunEngine implements FirstRunPort {
  readonly sample = false;

  constructor(private readonly options: {
    client: Pick<NativeHostClient<NativeProofRequest, NativeProofResult>, 'request'>;
    requestId: () => string;
  }) {}

  // The app takes one request at a time and refuses an overlapping one
  // (`first-run-busy`), so the screens' requests wait their turn here.
  private queue: Promise<unknown> = Promise.resolve();

  private ask<T>(request: FirstRunRequest, body: Obj, read: (reply: Obj) => T | undefined): Promise<T> {
    const next = this.queue.then(() => this.send(request, body, read));
    this.queue = next.catch(() => undefined);
    return next;
  }

  private async send<T>(request: FirstRunRequest, body: Obj, read: (reply: Obj) => T | undefined): Promise<T> {
    let outcome: NativeRequestOutcome<NativeProofResult>;
    try {
      outcome = await this.options.client.request({ requestId: this.options.requestId(), operation: FIRST_RUN_OPERATION, payload: { request, body } });
    } catch { throw new Error('first-run request failed'); }
    if (outcome.kind === 'unknown' && outcome.reason === 'timeout') throw new FirstRunTimeout('timeout');
    if (outcome.kind !== 'completed' || outcome.result.operation !== FIRST_RUN_OPERATION) throw new Error('first-run unavailable');
    const result = outcome.result;
    if (result.outcome === 'refused') {
      if (result.reason === 'first-run-timeout') throw new FirstRunTimeout(result.reason);
      if (result.reason === 'first-run-off' || result.reason === 'first-run-stopped') throw new Error(result.reason);
      throw new FirstRunRefused(result.reason);
    }
    if (result.outcome !== 'ok' || !('reply' in result)) throw new Error('first-run unavailable');
    const value = read(result.reply as Obj);
    if (value === undefined) throw new Error('first-run reply did not match the contract');
    return value;
  }

  setupCheck(options?: { again: boolean }) {
    return this.ask('setup.check', options?.again ? { again: true } : {}, setup);
  }
  interviewNext(options?: { launch: boolean }) {
    return this.ask('interview.next', options?.launch ? { launch: true } : {}, (value) =>
      exact(value, ['intro', 'question', 'openNow']) && str(value.intro, 4_000) && (value.question === null || question(value.question))
        && typeof value.openNow === 'boolean' ? value as unknown as { intro: string; question: FirstQuestion | null; openNow: boolean } : undefined);
  }
  interviewAnswer(questionId: string, text: string) { return this.ask('interview.answer', { questionId, answer: text }, answer); }
  async interviewSkip(questionId: string) { await this.ask('interview.skip', { questionId }, empty); }
  interviewStop() {
    return this.ask('interview.stop', {}, (value) => exact(value, ['nudge']) && strOrNull(value.nudge, 1_000) ? { nudge: value.nudge } : undefined);
  }
  factDecide(factId: string, decision: FactDecision, text?: string) {
    const body: Obj = decision === 'edit' && text !== undefined ? { factId, decision, text } : { factId, decision };
    return this.ask('fact.decide', body, (value) => exact(value, ['memoryId']) && strOrNull(value.memoryId, 200) ? { memoryId: value.memoryId } : undefined);
  }
  factsShare(memoryIds: string[], allow: boolean) {
    return this.ask('facts.share', { memoryIds, allow }, (value) =>
      exact(value, ['allowed']) && list(value.allowed, (id): id is string => str(id, 200), 50) ? { allowed: value.allowed } : undefined);
  }
  roomAsk(text: string) { return this.ask('room.ask', { question: text }, room); }
  laterNext() {
    return this.ask('later.next', {}, (value) => exact(value, ['question', 'on']) && (value.question === null || later(value.question))
      && typeof value.on === 'boolean' ? value as unknown as { question: LaterQuestion | null; on: boolean } : undefined);
  }
  laterAnswer(questionId: string, text: string) { return this.ask('later.answer', { questionId, answer: text }, answer); }
  async laterSkip(questionId: string) { await this.ask('later.skip', { questionId }, empty); }
  laterSet(on: boolean) {
    return this.ask('later.set', { on }, (value) => exact(value, ['on']) && typeof value.on === 'boolean' ? { on: value.on } : undefined);
  }
}
