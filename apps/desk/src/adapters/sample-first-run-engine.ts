// A pretend engine for the first-run screens, with invented data only.
// It saves nothing outside this page and asks no AI: its "suggested facts"
// are the person's own words, labelled. The real answers come from the
// CONVO-CORE engine once the connection is built
// (docs/plans/first-run-screens.md, part 3).
import type { AnswerResult, FactDecision, FirstQuestion, FirstRunPort, LaterQuestion, RoomResult, SetupReport, ToolStatus } from '../domain/first-run';
import { FirstRunRefused } from '../domain/first-run';

const QUESTIONS: Omit<FirstQuestion, 'number' | 'total'>[] = [
  { id: 'sample-name', ask: 'Sample question 1: what should agents call you?' },
  { id: 'sample-work', ask: 'Sample question 2: what do you work on?' },
  { id: 'sample-help', ask: 'Sample question 3: what would you like help with first?' },
  { id: 'sample-hands-on', ask: 'Sample question 4: should agents ask first, or just go ahead?' },
];

const LATER: LaterQuestion[] = [
  { id: 'sample-later-apps', ask: 'Sample later question: which apps do you enjoy using?' },
  { id: 'sample-later-tech', ask: 'Sample later question: how comfortable are you with technical things?' },
];

const HOUR = 3_600_000;

export interface SampleEngineOptions {
  /** Start with Claude's sign-in expired, so the fix shows. Check again clears it. */
  expiredClaude?: boolean;
  /** No tools at all: the "nothing found" screen. */
  noTools?: boolean;
  now?: () => number;
  /** Wait this long before each answer, to show the waiting states. */
  delayMs?: number;
  gapHours?: number;
}

export class SampleFirstRunEngine implements FirstRunPort {
  readonly sample = true;
  private expired: boolean;
  private answered = new Set<string>();
  private skipped = new Set<string>();
  private nudged = false;
  private stopped = false;
  private facts = new Map<string, { text: string; quote: string }>();
  private memories = new Map<string, string>();
  private cloud = new Set<string>();
  private laterOn = true;
  private laterDone = new Set<string>();
  private lastLaterAt: number | null = null;
  private count = 0;
  private now: () => number;

  constructor(private options: SampleEngineOptions = {}) {
    this.expired = options.expiredClaude ?? false;
    this.now = options.now ?? (() => Date.now());
  }

  private async wait() {
    if (this.options.delayMs) await new Promise((done) => setTimeout(done, this.options.delayMs));
  }

  private id(prefix: string) { this.count += 1; return `${prefix}-${this.count}`; }

  private checking: Promise<SetupReport> | null = null;

  /** One check at a time: a second request while one runs gets the same answer. */
  setupCheck(options?: { again: boolean }): Promise<SetupReport> {
    // Check again stands for "after you ran the sign-in command".
    if (options?.again) this.expired = false;
    this.checking ??= this.check().finally(() => { this.checking = null; });
    return this.checking;
  }

  private async check(): Promise<SetupReport> {
    await this.wait();
    if (this.options.noTools) {
      return {
        tools: ['Claude (Claude Code)', 'Gemini (Gemini CLI)', 'ChatGPT (Codex)', 'Grok (Grok Build)'].map((name, index) => ({
          id: ['claude', 'gemini', 'codex', 'grok'][index], name, installed: false, version: null, signIn: 'none', ready: false, fix: null,
        })),
        mac: { summary: 'Sample Mac: this Mac can run a small local model.', checks: [] },
        macProblem: null,
        localOffer: null,
        prime: null,
      };
    }
    const claude: ToolStatus = this.expired
      ? { id: 'claude', name: 'Claude (Claude Code)', installed: true, version: 'sample 1.0', signIn: 'expired', ready: false,
        fix: { text: 'Open Terminal, run this, sign in, then press Check again.', command: 'claude auth login' } }
      : { id: 'claude', name: 'Claude (Claude Code)', installed: true, version: 'sample 1.0', signIn: 'subscription', ready: true, fix: null };
    return {
      tools: [
        claude,
        { id: 'gemini', name: 'Gemini (Gemini CLI)', installed: true, version: 'sample 0.9', signIn: 'api-key', ready: true, fix: null },
        { id: 'codex', name: 'ChatGPT (Codex)', installed: false, version: null, signIn: 'none', ready: false, fix: null },
        { id: 'grok', name: 'Grok (Grok Build)', installed: true, version: 'sample 0.3', signIn: 'none', ready: false, fix: null },
      ],
      mac: {
        summary: 'Sample Mac: ready. Your signed-in AI tools will do the work.',
        checks: [
          { id: 'macos', state: 'pass', message: 'macOS 15.0 (sample)', fix: null },
          { id: 'memory', state: 'pass', message: '16 GB of memory (sample)', fix: null },
          { id: 'disk', state: 'pass', message: '100 GB free (sample)', fix: null },
          { id: 'ollama', state: 'info', message: 'No AI on this Mac yet (sample)', fix: null },
        ],
      },
      macProblem: null,
      prime: this.expired ? 'gemini' : 'claude',
      localOffer: 'Optional: a free backup AI that runs on this Mac (a 5.2 GB download). Nothing is downloaded now.',
    };
  }

  async interviewNext(_options?: { launch: boolean }) {
    await this.wait();
    const open = QUESTIONS.filter((q) => !this.answered.has(q.id) && !this.skipped.has(q.id));
    const next = open[0];
    return {
      intro: 'Four quick questions, about 3 minutes. Skip any of them, or stop at any time.',
      question: next ? { ...next, number: QUESTIONS.indexOf(next) + 1, total: QUESTIONS.length } : null,
      // The pretend engine never opens the questions by itself.
      openNow: false,
    };
  }

  private suggest(answer: string): AnswerResult {
    const factId = this.id('sample-fact');
    const text = `In your words: ${answer}`;
    this.facts.set(factId, { text, quote: answer });
    return { facts: [{ factId, text, quote: answer }], note: 'Sample run: no AI was asked, so your own words are suggested as the fact.' };
  }

  async interviewAnswer(questionId: string, answer: string) {
    await this.wait();
    if (!QUESTIONS.some((q) => q.id === questionId)) throw new FirstRunRefused('unknown question');
    this.answered.add(questionId);
    return this.suggest(answer.trim());
  }

  async interviewSkip(questionId: string) { await this.wait(); this.skipped.add(questionId); }

  async interviewStop() {
    await this.wait();
    this.stopped = true;
    const nudge = this.nudged ? null : 'No problem. Agents give better help when they know a bit about you. You can finish this later from Setup.';
    this.nudged = true;
    return { nudge };
  }

  async factDecide(factId: string, decision: FactDecision, text?: string) {
    await this.wait();
    const fact = this.facts.get(factId);
    if (!fact) throw new FirstRunRefused('unknown fact');
    this.facts.delete(factId);
    if (decision === 'drop') return { memoryId: null };
    const memoryId = this.id('sample-memory');
    this.memories.set(memoryId, decision === 'edit' && text?.trim() ? text.trim() : fact.text);
    return { memoryId };
  }

  async factsShare(memoryIds: string[], allow: boolean) {
    await this.wait();
    const known = memoryIds.filter((id) => this.memories.has(id));
    if (allow) known.forEach((id) => this.cloud.add(id));
    return { allowed: allow ? known : [] };
  }

  async roomAsk(question: string): Promise<RoomResult> {
    await this.wait();
    if (!question.trim()) throw new FirstRunRefused('empty question');
    const shared = [...this.cloud].length;
    const about = shared ? `Using the ${shared} fact${shared === 1 ? '' : 's'} you shared, ` : "You haven't shared anything about yourself yet, so ";
    const replies = [
      { from: 'Sample practical one', body: `${about}here is a sample first step for “${question.trim()}”: write down the one result you want this week.` },
      { from: 'Sample friendly challenger', body: 'A sample question back: what would make this feel finished to you?' },
    ];
    return {
      roomId: this.id('sample-room'),
      seats: [
        { name: 'Sample practical one', character: 'Gives concrete first steps' },
        { name: 'Sample friendly challenger', character: 'Asks the question that matters most' },
      ],
      replies: this.expired ? replies.slice(1) : replies,
      silent: this.expired ? [{ seat: 'Sample practical one', reason: "Claude's sign-in has expired.", fix: { text: 'Open Terminal, run this, sign in, then ask again.', command: 'claude auth login' } }] : [],
      factsShared: shared,
    };
  }

  async laterNext() {
    await this.wait();
    if (!this.laterOn) return { question: null, on: false };
    // Later questions start once the first four are done or stopped.
    const firstDone = this.stopped || QUESTIONS.every((q) => this.answered.has(q.id) || this.skipped.has(q.id));
    if (!firstDone) return { question: null, on: true };
    const gap = (this.options.gapHours ?? 20) * HOUR;
    if (this.lastLaterAt !== null && this.now() - this.lastLaterAt < gap) return { question: null, on: true };
    return { question: LATER.find((q) => !this.laterDone.has(q.id)) ?? null, on: true };
  }

  private markLater(questionId: string) {
    if (!LATER.some((q) => q.id === questionId)) throw new FirstRunRefused('unknown question');
    this.laterDone.add(questionId);
    this.lastLaterAt = this.now();
  }

  async laterAnswer(questionId: string, answer: string) { await this.wait(); this.markLater(questionId); return this.suggest(answer.trim()); }
  async laterSkip(questionId: string) { await this.wait(); this.markLater(questionId); }
  async laterSet(on: boolean) { await this.wait(); this.laterOn = on; return { on }; }
}
