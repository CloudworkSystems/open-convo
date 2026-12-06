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

/** What the sample engine does with anything typed, said in place of the real tool and billing lines. */
export const SAMPLE_DESTINATION = 'Sample run: what you type stays on this page. Nothing is saved and no AI is asked.';

/** Where an answer goes, said before it is sent. Billing stays as the person set it up. */
export function answerDestination(report: SetupReport | null): string {
  const tool = report?.prime ? report.tools.find((item) => item.id === report.prime) : undefined;
  if (!tool) return "No AI tool is ready, so your own words are suggested as the fact. Your answer stays on this Mac, where it is saved as you wrote it.";
  const key = usesKey(tool) ? ' An API key is set for it, so that account may be charged.' : '';
  return `Your answer goes to ${tool.name} (${toolLine(tool).toLowerCase()}), so it can suggest what to remember. Your answer is saved on this Mac as you wrote it. You decide which suggested facts are kept.${key}`;
}

/** The tools that can sit in a room (the contract's "The first room"). ChatGPT (Codex) can't. */
export const ROOM_TOOL_IDS: readonly string[] = ['claude', 'gemini', 'grok'];

/** The ready tools that can sit in the first room. */
export const roomTools = (report: SetupReport): ToolStatus[] => report.tools.filter((tool) => tool.ready && ROOM_TOOL_IDS.includes(tool.id));

const usesKey = (tool: ToolStatus) => tool.signIn === 'api-key' || tool.signIn === 'both';
const listed = (names: string[]) => names.length <= 1 ? names.join('') : `${names.slice(0, -1).join(', ')} and ${names[names.length - 1]}`;

/** What the setup check means for the first room. `ready` counts only tools that can sit in it. */
export function setupSummary(report: SetupReport): { ready: number; message: string } {
  const ready = report.tools.filter((tool) => tool.ready);
  if (!ready.length) {
    return { ready: 0, message: 'No AI tool is ready yet. The easiest start is free Gemini: it only needs a Google account. Claude, ChatGPT and Grok work too.' };
  }
  const room = roomTools(report);
  if (!room.length) {
    return { ready: 0, message: `${listed(ready.map((tool) => tool.name))} can help with the questions, but can't join a room. For your first room, set up Gemini (free, it only needs a Google account), Claude or Grok.` };
  }
  if (room.length === 1) return { ready: 1, message: `${room[0].name} is ready. It will play both agents in your first room.` };
  return { ready: room.length, message: `${room.length} AI tools can join your first room. Two different AIs will talk in it.` };
}

/**
 * Where a room question goes and who may be charged, said before it is sent.
 * The engine gives the seats every fact the person has allowed AI tools to
 * see, on this visit to Setup or before, so the line never gives a count.
 */
export function roomDestination(report: SetupReport | null): string {
  const facts = ', with any facts you have allowed AI tools to see,';
  if (!report) return `Your question${facts} will go to the AI tools you use. A tool set up with an API key may charge that account.`;
  const room = roomTools(report);
  if (!room.length) return 'No AI tool that can join a room is ready (Claude, Gemini or Grok), so the room can\'t answer yet. Nothing is sent.';
  const where = room.length === 1 ? `${room[0].name}, which plays both agents`
    : room.length === 2 ? listed(room.map((tool) => tool.name)) : `two of these: ${listed(room.map((tool) => tool.name))}`;
  const keyed = room.filter(usesKey);
  const charge = keyed.length ? ` An API key is set for ${listed(keyed.map((tool) => tool.name))}, so ${keyed.length === 1 ? 'that account' : 'those accounts'} may be charged.` : '';
  return `Your question${facts} will go to ${where}.${charge}`;
}

/** Where a later answer goes. The card has no setup report, so it says both cases. */
export const LATER_DESTINATION = "If an AI tool is ready, your answer goes to it so it can suggest what to remember, and a tool set up with an API key may charge that account. With no tool ready, your answer stays on this Mac. Either way it is saved on this Mac as you wrote it, and you decide which suggested facts are kept.";

/** What the later-question card shows. */
export interface LaterCard { question: LaterQuestion | null; answer: string; suggested: AnswerResult | null }

/**
 * A background check's answer, folded into the card. Facts under review stay
 * until they are decided, and a draft stays while its question is still the
 * one that is due.
 */
export function laterRefresh(card: LaterCard, due: LaterQuestion | null): LaterCard {
  if (card.suggested) return card;
  if (due && card.question?.id === due.id) return card;
  return { question: due, answer: '', suggested: null };
}

/** Which first-run screen is showing. */
export type FirstRunStep = 'setup' | 'questions' | 'share' | 'room' | 'done';

export interface FirstRunFlow {
  step: FirstRunStep;
  /** Facts kept in this run, for the one sharing question. */
  kept: { memoryId: string; text: string }[];
  shared: boolean | null;
  /** How many kept facts the engine confirmed the AI tools may see. */
  sharedCount: number;
}

export type FirstRunEvent =
  | { type: 'setup-done' }
  | { type: 'kept'; memoryId: string; text: string }
  | { type: 'questions-done' }
  | { type: 'shared'; allow: boolean; count: number }
  | { type: 'room-done' };

/** `kept`: facts kept earlier and not yet asked about, when Setup is opened again. */
export const startFlow = (kept: FirstRunFlow['kept'] = []): FirstRunFlow => ({ step: 'setup', kept: [...kept], shared: null, sharedCount: 0 });

/** The order of the screens. The sharing question only comes when something was kept. */
export function nextFlow(flow: FirstRunFlow, event: FirstRunEvent): FirstRunFlow {
  switch (event.type) {
    case 'setup-done': return flow.step === 'setup' ? { ...flow, step: 'questions' } : flow;
    case 'kept': return flow.kept.some((fact) => fact.memoryId === event.memoryId) ? flow : { ...flow, kept: [...flow.kept, { memoryId: event.memoryId, text: event.text }] };
    case 'questions-done': return flow.step === 'questions' ? { ...flow, step: flow.kept.length ? 'share' : 'room' } : flow;
    // `count` is what the engine confirmed AI tools may see, whichever button was pressed:
    // No doesn't take back a Yes the engine already saved.
    case 'shared': return flow.step === 'share' ? { ...flow, step: 'room', kept: [], shared: event.allow, sharedCount: event.count } : flow;
    case 'room-done': return flow.step === 'room' ? { ...flow, step: 'done' } : flow;
  }
}

/** Plain words for a request that failed. Never the raw error. */
export function plainFailure(error: unknown): string {
  if (error instanceof FirstRunTimeout) return 'That took too long. Try again.';
  // Two refusals that trying again won't fix by itself.
  if (error instanceof FirstRunRefused && error.message === 'memory-locked') {
    return "The memory on this Mac couldn't be opened, so nothing was saved. Allow the Keychain request when your Mac asks, then try again.";
  }
  if (error instanceof FirstRunRefused && error.message === 'no-room-tools') {
    return 'No AI tool that can join a room is ready. Set up Gemini, Claude or Grok, press Check again on the setup check, then ask again.';
  }
  if (error instanceof FirstRunRefused) return "The engine couldn't do that. Try again, or come back to it later.";
  return "The engine isn't answering right now. Try again in a moment.";
}

export class FirstRunTimeout extends Error {}
export class FirstRunRefused extends Error {}
