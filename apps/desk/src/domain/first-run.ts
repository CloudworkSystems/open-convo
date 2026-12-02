// First-run screens: what the Desk asks the engine, and what it gets back.
// These mirror contract version 2 (docs/engine-helper-contract-v2.md). The engine (CONVO-CORE) decides
// everything: which tools are ready, which question comes next, when a later
// question is due. The Desk only shows what it is sent.

export type SignIn = 'subscription' | 'api-key' | 'both' | 'none' | 'unknown' | 'expired';

export interface ToolFix { text: string; command: string | null }

export interface ToolStatus {
  id: string;
  name: string;
  installed: boolean;
  version: string | null;
  signIn: SignIn;
  ready: boolean;
  fix: ToolFix | null;
}

export interface MacCheck { id: string; state: 'pass' | 'info' | 'warn' | 'stop'; message: string; fix: string | null }

export interface SetupReport {
  tools: ToolStatus[];
  /** The tool the questions use, or null when none is ready. */
  prime: string | null;
  mac: { summary: string; checks: MacCheck[] } | null;
  /** Why the Mac facts could not be read, if they could not. */
  macProblem: string | null;
  localOffer: string | null;
}

export interface FirstQuestion { id: string; ask: string; number: number; total: number }
export interface SuggestedFact { factId: string; text: string; quote: string }
export interface AnswerResult { facts: SuggestedFact[]; note: string | null }
export type FactDecision = 'keep' | 'edit' | 'drop';

export interface RoomSeat { name: string; character: string }
export interface RoomResult {
  roomId: string;
  seats: RoomSeat[];
  replies: { from: string; body: string }[];
  silent: { seat: string; reason: string; fix: ToolFix | null }[];
  factsShared: number;
}

export interface LaterQuestion { id: string; ask: string }

/** The requests the screens send. One method per request in the plan. */
export interface FirstRunPort {
  /** Shown on every screen: whether answers really go anywhere. */
  readonly sample: boolean;
  /** `again`: the person pressed Check again, so look fresh (for example after signing in). */
  setupCheck(options?: { again: boolean }): Promise<SetupReport>;
  /** `launch`: sent once when the app opens. `openNow` is true at most once, ever (the owner's D3). */
  interviewNext(options?: { launch: boolean }): Promise<{ intro: string; question: FirstQuestion | null; openNow: boolean }>;
  interviewAnswer(questionId: string, answer: string): Promise<AnswerResult>;
  interviewSkip(questionId: string): Promise<void>;
  interviewStop(): Promise<{ nudge: string | null }>;
  factDecide(factId: string, decision: FactDecision, text?: string): Promise<{ memoryId: string | null }>;
  factsShare(memoryIds: string[], allow: boolean): Promise<{ allowed: string[] }>;
  roomAsk(question: string): Promise<RoomResult>;
  laterNext(): Promise<{ question: LaterQuestion | null; on: boolean }>;
  laterAnswer(questionId: string, answer: string): Promise<AnswerResult>;
  laterSkip(questionId: string): Promise<void>;
  laterSet(on: boolean): Promise<{ on: boolean }>;
}

const SIGN_IN_WORDS: Record<SignIn, string> = {
  subscription: 'Signed in with your account',
  'api-key': 'Set up with an API key',
  both: 'Signed in with your account, and an API key is also set',
  none: 'Not signed in',
  unknown: "Installed. Its sign-in couldn't be checked",
  expired: 'Sign-in has expired',
};

/** One plain line per tool. Only reports what the person set up. */
export function toolLine(tool: ToolStatus): string {
  if (!tool.installed) return 'Not installed';
  return `${SIGN_IN_WORDS[tool.signIn]}${tool.version ? ` (${tool.version})` : ''}`;
}

/** Where an answer goes, said before it is sent. Billing stays as the person set it up. */
export function answerDestination(report: SetupReport | null): string {
  const tool = report?.prime ? report.tools.find((item) => item.id === report.prime) : undefined;
  if (!tool) return "No AI tool is ready, so your own words are suggested as the fact. Your answer stays on this Mac.";
  const key = tool.signIn === 'api-key' || tool.signIn === 'both' ? ' An API key is set for it, so that account may be charged.' : '';
  return `Your answer goes to ${tool.name} (${toolLine(tool).toLowerCase()}), so it can suggest what to remember. You decide what's kept.${key}`;
}

/** What the setup check means for the first room. */
export function setupSummary(report: SetupReport): { ready: number; message: string } {
  const ready = report.tools.filter((tool) => tool.ready);
  if (!ready.length) {
    return { ready: 0, message: 'No AI tool is ready yet. The easiest start is free Gemini: it only needs a Google account. Claude, ChatGPT and Grok work too.' };
  }
  if (ready.length === 1) return { ready: 1, message: `${ready[0].name} is ready. It will play both agents in your first room.` };
  return { ready: ready.length, message: `${ready.length} AI tools are ready. Two different AIs will talk in your first room.` };
}

/** Which first-run screen is showing. */
export type FirstRunStep = 'setup' | 'questions' | 'share' | 'room' | 'done';

export interface FirstRunFlow {
  step: FirstRunStep;
  /** Facts kept in this run, for the one sharing question. */
  kept: { memoryId: string; text: string }[];
  shared: boolean | null;
}

export type FirstRunEvent =
  | { type: 'setup-done' }
  | { type: 'kept'; memoryId: string; text: string }
  | { type: 'questions-done' }
  | { type: 'shared'; allow: boolean }
  | { type: 'room-done' };

export const startFlow = (): FirstRunFlow => ({ step: 'setup', kept: [], shared: null });

/** The order of the screens. The sharing question only comes when something was kept. */
export function nextFlow(flow: FirstRunFlow, event: FirstRunEvent): FirstRunFlow {
  switch (event.type) {
    case 'setup-done': return flow.step === 'setup' ? { ...flow, step: 'questions' } : flow;
    case 'kept': return flow.kept.some((fact) => fact.memoryId === event.memoryId) ? flow : { ...flow, kept: [...flow.kept, { memoryId: event.memoryId, text: event.text }] };
    case 'questions-done': return flow.step === 'questions' ? { ...flow, step: flow.kept.length ? 'share' : 'room' } : flow;
    case 'shared': return flow.step === 'share' ? { ...flow, step: 'room', shared: event.allow } : flow;
    case 'room-done': return flow.step === 'room' ? { ...flow, step: 'done' } : flow;
  }
}

/** Plain words for a request that failed. Never the raw error. */
export function plainFailure(error: unknown): string {
  if (error instanceof FirstRunTimeout) return 'That took too long. Try again.';
  if (error instanceof FirstRunRefused) return "The engine couldn't do that. Try again, or come back to it later.";
  return "The engine isn't answering right now. Try again in a moment.";
}

export class FirstRunTimeout extends Error {}
export class FirstRunRefused extends Error {}
