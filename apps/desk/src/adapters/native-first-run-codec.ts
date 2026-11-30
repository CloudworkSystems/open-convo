// The page's side of `firstRun.ask` (docs/desk-native-participant-contract.md,
// "First run"). The Mac app passes each request to the engine's first-run
// helper (docs/engine-helper-contract-v2.md) and hands back the helper's
// reply. This file only checks the envelope. NativeFirstRunEngine checks
// each reply's own fields.

export const FIRST_RUN_OPERATION = 'firstRun.ask' as const;

export const FIRST_RUN_REQUESTS = Object.freeze([
  'setup.check', 'interview.next', 'interview.answer', 'interview.skip', 'interview.stop', 'fact.decide',
  'facts.share', 'room.ask', 'later.next', 'later.answer', 'later.skip', 'later.set',
] as const);
export type FirstRunRequest = typeof FIRST_RUN_REQUESTS[number];

/** Refusals only `firstRun.ask` can carry: the app's four, then the helper's own. */
export const FIRST_RUN_REASONS = Object.freeze([
  'first-run-off', 'first-run-stopped', 'first-run-timeout', 'first-run-busy',
  'invalid-payload', 'unknown-question', 'unknown-fact', 'no-room-tools', 'memory-locked',
] as const);

type Obj = Record<string, unknown>;
const object = (value: unknown): value is Obj => value !== null && typeof value === 'object'
  && !Array.isArray(value) && Object.getPrototypeOf(value) === Object.prototype;
const exact = (value: Obj, keys: readonly string[]) => Object.keys(value).length === keys.length
  && keys.every((key) => Object.hasOwn(value, key));

export const isFirstRunRequest = (value: unknown): value is FirstRunRequest => typeof value === 'string'
  && (FIRST_RUN_REQUESTS as readonly string[]).includes(value);

/** True for exactly `{request, body}` with a known request and an object body. */
export function validFirstRunPayload(value: unknown): boolean {
  return object(value) && exact(value, ['request', 'body']) && isFirstRunRequest(value.request) && object(value.body);
}

export interface FirstRunOk { readonly operation: typeof FIRST_RUN_OPERATION; readonly outcome: 'ok'; readonly reply: Readonly<Obj> }

const replyBase = ['v', 'requestId', 'connectionId', 'generation', 'operation', 'outcome'];

/** Called after envelope and identity correlation by NativeProofCodec. */
export function decodeFirstRunOk(reply: Obj): FirstRunOk | undefined {
  if (!exact(reply, [...replyBase, 'reply']) || !object(reply.reply)) return undefined;
  return { operation: FIRST_RUN_OPERATION, outcome: 'ok', reply: reply.reply };
}
