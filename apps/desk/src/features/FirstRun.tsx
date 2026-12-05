// The first-run screens (docs/plans/first-run-screens.md): setup check, the
// four first questions, the one sharing question, the first room, and the
// later-question card. They only show what the engine sends through
// FirstRunPort; the engine decides every rule.
import { createContext, useCallback, useContext, useEffect, useReducer, useRef, useState, type ReactNode } from 'react';
import { SampleFirstRunEngine } from '../adapters/sample-first-run-engine';
import { DeskRuntimeContext } from '../app/runtime';
import {
  LATER_DESTINATION, SAMPLE_DESTINATION, FirstRunRefused, answerDestination, laterRefresh, nextFlow, plainFailure, roomDestination, setupSummary, startFlow, toolLine,
  type AnswerResult, type FirstQuestion, type FirstRunFlow, type FirstRunPort, type LaterCard, type RoomResult, type SetupReport, type SuggestedFact, type ToolFix,
} from '../domain/first-run';
import { Icon } from '../ui/Icon';
import './first-run.css';

// The real engine when the Mac app offers one (True Convo Test, through
// `firstRun.ask`). Otherwise one pretend engine per page, marked as a sample.
const FirstRunContext = createContext<FirstRunPort | null>(null);
let pageEngine: FirstRunPort | null = null;
const defaultEngine = () => (pageEngine ??= new SampleFirstRunEngine({ expiredClaude: true, delayMs: 250 }));

export function FirstRunProvider({ port, children }: { port: FirstRunPort; children: ReactNode }) {
  return <FirstRunContext.Provider value={port}>{children}</FirstRunContext.Provider>;
}
export function useFirstRun(): FirstRunPort {
  const given = useContext(FirstRunContext);
  const runtime = useContext(DeskRuntimeContext);
  return given ?? runtime?.firstRun ?? defaultEngine();
}

let launchAsked = false;
/** The owner's D3: on the app's first launch, the questions open by themselves, once. The engine decides when. */
export function FirstRunOpener({ onOpen }: { onOpen: () => void }) {
  const port = useFirstRun();
  useEffect(() => {
    if (port.sample || launchAsked) return;
    launchAsked = true;
    port.interviewNext({ launch: true }).then((value) => { if (value.openNow) onOpen(); }, () => { /* the Setup page still offers it */ });
  }, [port, onOpen]);
  return null;
}

// Facts kept in the questions and not yet asked about in the sharing
// question, per engine. They outlive the Setup screens, so leaving Setup and
// coming back still asks the one sharing question about them. A relaunch
// starts empty (the page keeps nothing between launches): those facts stay
// on this Mac until the person shares each one from memory.
const keptWaiting = new WeakMap<FirstRunPort, FirstRunFlow['kept']>();

// The settings switch and the card share one "on" value on this page.
const laterListeners = new Set<() => void>();
const laterChanged = () => laterListeners.forEach((listener) => listener());

/** Run one request with a waiting state and plain-words failure. */
function useRequest() {
  const [busy, setBusy] = useState(false);
  const [problem, setProblem] = useState<string | null>(null);
  const mounted = useRef(true);
  useEffect(() => { mounted.current = true; return () => { mounted.current = false; }; }, []);
  const run = useCallback(async <T,>(request: () => Promise<T>): Promise<T | undefined> => {
    setBusy(true); setProblem(null);
    try { return await request(); } catch (error) { if (mounted.current) setProblem(plainFailure(error)); return undefined; } finally { if (mounted.current) setBusy(false); }
  }, []);
  /** For a request with no reply fields: true only when the engine accepted it. */
  const attempt = useCallback(async (request: () => Promise<unknown>): Promise<boolean> => {
    let accepted = false;
    await run(async () => { await request(); accepted = true; });
    return accepted;
  }, [run]);
  return { busy, problem, run, attempt, clear: () => setProblem(null) };
}

/** While `unsent` is true, closing or reloading the Desk asks first, as it does for other unsaved work. Nothing is saved or sent. */
function useUnsentWarning(unsent: boolean) {
  useEffect(() => {
    if (!unsent) return;
    const leaving = (event: BeforeUnloadEvent) => { event.preventDefault(); event.returnValue = ''; };
    window.addEventListener('beforeunload', leaving);
    return () => window.removeEventListener('beforeunload', leaving);
  }, [unsent]);
}

/**
 * One Keep, Edit or Drop. `gone`: the engine says this fact was already
 * decided (a choice whose reply was lost), so the review moves on without
 * claiming which choice was saved.
 */
async function decideFact(port: FirstRunPort, fact: SuggestedFact, decision: 'keep' | 'edit' | 'drop', text?: string): Promise<{ memoryId: string | null } | 'gone'> {
  try { return await port.factDecide(fact.factId, decision, text); } catch (error) {
    if (error instanceof FirstRunRefused && error.message === 'unknown-fact') return 'gone';
    throw error;
  }
}

function Problem({ text, onRetry }: { text: string | null; onRetry?: () => void }) {
  if (!text) return null;
  return <div className="first-run-problem" role="alert"><p>{text}</p>{onRetry && <button type="button" className="text-button" onClick={onRetry}>Try again</button>}</div>;
}

function FixSteps({ fix }: { fix: ToolFix }) {
  return <div className="first-run-fix"><p>{fix.text}</p>{fix.command && <code>{fix.command}</code>}</div>;
}

function SampleNote() {
  const port = useFirstRun();
  return port.sample ? <p className="first-run-sample" role="note">Sample run: invented answers. Nothing is saved and no AI is asked.</p> : null;
}

// ------------------------------------------------------------ 1. setup check

function SetupCheck({ onDone }: { onDone: (report: SetupReport) => void }) {
  const port = useFirstRun();
  const { busy, problem, run } = useRequest();
  const [report, setReport] = useState<SetupReport | null>(null);
  const check = useCallback((again = false) => { void run(() => port.setupCheck({ again })).then((value) => { if (value) setReport(value); }); }, [port, run]);
  useEffect(() => check(), [check]);
  const summary = report ? setupSummary(report) : null;
  return <section className="first-run-step" aria-labelledby="first-run-setup-title">
    <h3 id="first-run-setup-title">Your AI tools and this Mac</h3>
    <p>This only looks. It doesn't sign you in or change how any tool is billed.</p>
    {busy && !report && <p role="status">Looking for AI tools…</p>}
    <Problem text={problem} onRetry={() => check(Boolean(report))} />
    {!report && problem && <>
      <ul className="first-run-tools" aria-label="AI tools"><li className="not-ready"><Icon name="close" size={14} /><div><strong>AI tools</strong><span>Not checked yet: the engine didn't answer.</span></div></li></ul>
      <h4>This Mac</h4>
      <p>Not checked yet.</p>
    </>}
    {report && <>
      <ul className="first-run-tools" aria-label="AI tools">
        {report.tools.map((tool) => <li key={tool.id} className={tool.ready ? 'ready' : tool.signIn === 'expired' ? 'expired' : 'not-ready'}>
          <Icon name={tool.ready ? 'check' : 'close'} size={14} />
          <div><strong>{tool.name}</strong><span>{toolLine(tool)}</span>{tool.fix && <FixSteps fix={tool.fix} />}</div>
        </li>)}
      </ul>
      {summary && <p className="first-run-summary">{summary.message}</p>}
      <h4>This Mac</h4>
      {report.mac ? <><p>{report.mac.summary}</p>
        {report.mac.checks.length > 0 && <ul className="first-run-mac" aria-label="Mac check">
          {report.mac.checks.map((item) => <li key={item.id} className={`state-${item.state}`}>{item.message}{item.fix && <span> {item.fix}</span>}</li>)}
        </ul>}</> : <p>{report.macProblem ?? "This Mac couldn't be checked."}</p>}
      {report.localOffer && <p className="first-run-offer">{report.localOffer}</p>}
      <div className="first-run-actions">
        <button type="button" className="text-button" disabled={busy} onClick={() => check(true)}>Check again</button>
        {/* After a check that failed, what is on screen may be out of date: a fresh check has to succeed first. */}
        <button type="button" className="primary-button" disabled={busy || problem !== null} onClick={() => onDone(report)}>Continue <Icon name="arrow" size={16} /></button>
      </div>
    </>}
  </section>;
}

// ---------------------------------------------- suggested facts (2 and 5)

function FactReview({ facts, note, decide, onDone }: {
  facts: SuggestedFact[]; note: string | null;
  decide: (fact: SuggestedFact, decision: 'keep' | 'edit' | 'drop', text?: string) => Promise<boolean | 'gone'>;
  onDone: () => void;
}) {
  const [index, setIndex] = useState(0);
  const [editing, setEditing] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [gone, setGone] = useState(false);
  useUnsentWarning(editing !== null);
  const fact = facts[index];
  useEffect(() => { if (!fact) onDone(); }, [fact, onDone]);
  if (!fact) return null;
  const choose = async (decision: 'keep' | 'edit' | 'drop', text?: string) => {
    setBusy(true);
    const ok = await decide(fact, decision, text);
    setBusy(false);
    if (ok === 'gone') setGone(true);
    if (ok) { setEditing(null); setIndex((value) => value + 1); }
  };
  return <div className="first-run-facts" aria-label="Suggested fact">
    {note && <p className="first-run-note">{note}</p>}
    {gone && <p className="first-run-note">The last fact was already decided earlier, so I've moved on. If it was kept, it stays on this Mac.</p>}
    <p className="first-run-count">Should I remember this? ({index + 1} of {facts.length})</p>
    {editing === null ? <blockquote>{fact.text}</blockquote>
      : <><label htmlFor="first-run-fact-edit">Your wording</label>
        <textarea id="first-run-fact-edit" value={editing} maxLength={4000} onChange={(event) => setEditing(event.target.value)} /></>}
    <p className="first-run-quote">From your words: “{fact.quote}”</p>
    <div className="first-run-actions">
      {editing === null ? <>
        <button type="button" className="primary-button" disabled={busy} onClick={() => void choose('keep')}>Keep</button>
        <button type="button" className="text-button" disabled={busy} onClick={() => setEditing(fact.text)}>Edit</button>
        <button type="button" className="text-button" disabled={busy} onClick={() => void choose('drop')}>Drop</button>
      </> : <>
        <button type="button" className="primary-button" disabled={busy || !editing.trim()} onClick={() => void choose('edit', editing)}>Save my wording</button>
        <button type="button" className="text-button" disabled={busy} onClick={() => setEditing(null)}>Cancel</button>
      </>}
    </div>
  </div>;
}

// ------------------------------------------------- 2. the four questions

function FirstQuestions({ report, onReport, onKept, onDone }: {
  report: SetupReport | null; onReport: (report: SetupReport) => void; onKept: (memoryId: string, text: string) => void; onDone: () => void;
}) {
  const port = useFirstRun();
  const { busy, problem, run, attempt } = useRequest();
  const [intro, setIntro] = useState('');
  const [question, setQuestion] = useState<FirstQuestion | null | undefined>(undefined);
  // The read of the next question failed: the screen offers that read again.
  const [nextFailed, setNextFailed] = useState(false);
  const [answer, setAnswer] = useState('');
  const [suggested, setSuggested] = useState<AnswerResult | null>(null);
  const [nudge, setNudge] = useState<string | null>(null);
  useUnsentWarning(answer.trim() !== '' && !suggested);
  // An answer the AI didn't help with (an expired sign-in, say) can make the
  // engine use another tool next. The setup check is read again before the
  // next question, so the line above the answer box names the tool that will
  // really get it, and how it is billed.
  const recheck = useRef(false);
  // A request to an AI failed (a timeout or crash ends the helper, and the
  // next request starts a new one, which may pick another tool). The setup
  // check is read again at once, in the same wait. If that fails too, the
  // screen can't name the tool, so Answer is off until a check succeeds.
  const [unsure, setUnsure] = useState(false);
  const checkTool = useCallback(() => {
    void run(() => port.setupCheck()).then((value) => { if (value) { onReport(value); setUnsure(false); } });
  }, [port, run, onReport]);
  const load = useCallback(() => {
    setNextFailed(false);
    void run(async () => {
      // A plain check: `again` would make the engine forget the sign-in that just failed.
      if (recheck.current) { onReport(await port.setupCheck()); recheck.current = false; }
      return port.interviewNext();
    }).then((value) => {
      if (!value) { setNextFailed(true); return; }
      setIntro(value.intro); setQuestion(value.question); setAnswer(''); setSuggested(null);
    });
  }, [port, run, onReport]);
  useEffect(load, [load]);
  useEffect(() => { if (question === null) onDone(); }, [question, onDone]);
  const decide = useCallback(async (fact: SuggestedFact, decision: 'keep' | 'edit' | 'drop', text?: string) => {
    const value = await run(() => decideFact(port, fact, decision, text));
    if (!value) return false;
    if (value === 'gone') return 'gone';
    if (value.memoryId) onKept(value.memoryId, decision === 'edit' && text ? text.trim() : fact.text);
    return true;
  }, [port, run, onKept]);
  if (nudge) {
    return <section className="first-run-step"><p>{nudge}</p>
      <div className="first-run-actions"><button type="button" className="primary-button" onClick={onDone}>Continue <Icon name="arrow" size={16} /></button></div>
    </section>;
  }
  const stop = async () => {
    const value = await run(() => port.interviewStop());
    if (!value) return;
    if (value.nudge) setNudge(value.nudge); else onDone();
  };
  return <section className="first-run-step" aria-labelledby="first-run-question-title">
    <h3 id="first-run-question-title">A few questions</h3>
    {intro && <p>{intro}</p>}
    <p className="first-run-privacy">{port.sample ? SAMPLE_DESTINATION : unsure ? 'Checking again which AI tool would get your answer. Answer is off until that is known.' : answerDestination(report)}</p>
    <Problem text={problem} onRetry={nextFailed ? load : unsure ? checkTool : undefined} />
    {question && !suggested && <form onSubmit={(event) => {
      event.preventDefault();
      if (!answer.trim() || busy) return;
      if (unsure) return;
      void run(() => port.interviewAnswer(question.id, answer)).then((value) => {
        // The failure shows at once; the tools are read again after it, and Answer is off until that read works.
        if (!value) { setUnsure(true); void port.setupCheck().then((fresh) => { onReport(fresh); setUnsure(false); }, () => { /* Try again offers it */ }); return; }
        // Only when a tool was named: with none ready the answer never left this Mac.
        if (value.note !== null && report?.prime) recheck.current = true;
        setSuggested(value);
      });
    }}>
      <p className="first-run-count">Question {question.number} of {question.total}</p>
      <label htmlFor="first-run-answer">{question.ask}</label>
      <textarea id="first-run-answer" value={answer} maxLength={4000} disabled={busy} onChange={(event) => setAnswer(event.target.value)} />
      {busy && <p role="status">Thinking…</p>}
      <div className="first-run-actions">
        <button type="submit" className="primary-button" disabled={busy || !answer.trim() || unsure}>Answer</button>
        <button type="button" className="text-button" disabled={busy} onClick={() => void attempt(() => port.interviewSkip(question.id)).then((skipped) => { if (skipped) { setQuestion(undefined); setAnswer(''); load(); } })}>Skip</button>
        <button type="button" className="text-button" disabled={busy} onClick={() => void stop()}>Stop</button>
      </div>
    </form>}
    {question && suggested && <FactReview facts={suggested.facts} note={suggested.note} decide={decide} onDone={load} />}
  </section>;
}

// ----------------------------------------------- 3. the sharing question

function ShareQuestion({ kept, onDone }: { kept: { memoryId: string; text: string }[]; onDone: (allow: boolean, count: number) => void }) {
  const port = useFirstRun();
  const { busy, problem, run } = useRequest();
  // What the room is told comes from the engine's confirmed list, never from the button pressed.
  const answer = (allow: boolean) => void run(() => port.factsShare(kept.map((fact) => fact.memoryId), allow)).then((value) => {
    if (value) onDone(allow, kept.filter((fact) => value.allowed.includes(fact.memoryId)).length);
  });
  return <section className="first-run-step" aria-labelledby="first-run-share-title">
    <h3 id="first-run-share-title">One last question</h3>
    <p>May the AI tools you use see the {kept.length === 1 ? 'fact' : `${kept.length} facts`} you just kept, so their answers fit your situation?</p>
    <ul className="first-run-kept">{kept.map((fact) => <li key={fact.memoryId}>{fact.text}</li>)}</ul>
    <p className="first-run-privacy">No shares nothing new. It doesn't take back a fact your AI tools can already see.</p>
    <Problem text={problem} />
    <div className="first-run-actions">
      <button type="button" className="primary-button" disabled={busy} onClick={() => answer(true)}>Yes</button>
      <button type="button" className="text-button" disabled={busy} onClick={() => answer(false)}>No</button>
    </div>
  </section>;
}

// ------------------------------------------------------- 4. the first room

function FirstRoom({ report, onReport, shared, sharedCount, onDone }: {
  report: SetupReport | null; onReport: (report: SetupReport) => void; shared: boolean | null; sharedCount: number; onDone: () => void;
}) {
  const port = useFirstRun();
  const { busy, problem, run } = useRequest();
  const [question, setQuestion] = useState('');
  const [result, setResult] = useState<{ asked: string; room: RoomResult } | null>(null);
  useUnsentWarning(question.trim() !== '' && question.trim() !== result?.asked);
  // The answers on screen always belong to the question shown above them:
  // a new question clears the last one's answers before it is sent.
  // As for an answer: after a failed request the tools are read again before another can be sent.
  const [unsure, setUnsure] = useState(false);
  const checkTool = () => void run(() => port.setupCheck()).then((value) => { if (value) { onReport(value); setUnsure(false); } });
  // The same read, without replacing the failure message already on screen.
  const recheckTools = () => void port.setupCheck().then((value) => { onReport(value); setUnsure(false); }, () => { /* Try again offers it */ });
  const ask = () => {
    if (!question.trim() || busy || unsure) return;
    const asked = question.trim();
    setResult(null);
    void run(() => port.roomAsk(question)).then((value) => {
      if (value) setResult({ asked, room: value });
      // After a failure, or a seat that didn't answer (an expired sign-in changes who sits next
      // time), the tools are read again and asking is off until that read works.
      if (!value || value.silent.length > 0) { setUnsure(true); recheckTools(); }
    });
  };
  return <section className="first-run-step" aria-labelledby="first-run-room-title">
    <h3 id="first-run-room-title">Your first room</h3>
    <p>Ask anything. Two AI agents will talk it over.{sharedCount > 0 ? ` They may use the ${sharedCount === 1 ? 'fact' : `${sharedCount} facts`} you shared.` : ''}</p>
    {shared === true && sharedCount === 0 && <p className="first-run-note">The facts you kept couldn't be shared, so the room won't use them. They are still in your memory on this Mac.</p>}
    {shared === false && sharedCount > 0 && <p className="first-run-note">{sharedCount === 1 ? 'One of those facts was' : `${sharedCount} of those facts were`} already shared with your AI tools, and No doesn't take that back.</p>}
    <p className="first-run-privacy">{port.sample ? SAMPLE_DESTINATION : unsure ? 'Checking again which AI tools would get your question. Asking is off until that is known.' : roomDestination(report)}</p>
    <form onSubmit={(event) => { event.preventDefault(); ask(); }}>
      <label htmlFor="first-run-room-question">Your question</label>
      <textarea id="first-run-room-question" value={question} maxLength={2000} disabled={busy} placeholder="For example: how should I plan my week?"
        onChange={(event) => setQuestion(event.target.value)} />
      <div className="first-run-actions">
        <button type="submit" className="primary-button" disabled={busy || !question.trim() || unsure}>Ask the room</button>
        {!result && <button type="button" className="text-button" disabled={busy} onClick={onDone}>Not now</button>}
      </div>
    </form>
    {busy && <p role="status">The two AIs are thinking. This can take a minute.</p>}
    <Problem text={problem} onRetry={unsure ? checkTool : ask} />
    {unsure && !problem && !busy && <div className="first-run-actions"><button type="button" className="text-button" onClick={checkTool}>Check again</button></div>}
    {result && <div className="first-run-room" aria-label="Answers">
      <p className="first-run-quote">You asked: “{result.asked}”. The agents were given {result.room.factsShared === 0 ? 'no facts about you' : result.room.factsShared === 1 ? '1 fact you have shared' : `${result.room.factsShared} facts you have shared`}.</p>
      {result.room.replies.map((reply, index) => <article key={`${reply.from}-${index}`}><h4>{reply.from}</h4><p>{reply.body}</p></article>)}
      {result.room.silent.map((seat) => <article key={seat.seat} className="silent"><h4>{seat.seat} didn't answer</h4><p>{seat.reason}</p>{seat.fix && <FixSteps fix={seat.fix} />}</article>)}
      <div className="first-run-actions"><button type="button" className="primary-button" onClick={onDone}>Finish setup <Icon name="check" size={16} /></button></div>
    </div>}
  </section>;
}

// ---------------------------------------------------------- the whole flow

const STEP_NAMES = ['Setup check', 'Questions', 'Sharing', 'First room'] as const;

export function FirstRunFlowView({ onFinish }: { onFinish: () => void }) {
  const port = useFirstRun();
  const [flow, dispatch] = useReducer(nextFlow, undefined, () => startFlow(keptWaiting.get(port)));
  const [report, setReport] = useState<SetupReport | null>(null);
  const onKept = useCallback((memoryId: string, text: string) => {
    const waiting = keptWaiting.get(port) ?? [];
    if (!waiting.some((fact) => fact.memoryId === memoryId)) keptWaiting.set(port, [...waiting, { memoryId, text }]);
    dispatch({ type: 'kept', memoryId, text });
  }, [port]);
  const questionsDone = useCallback(() => {
    // A Keep that finished after Setup was reopened is in the per-engine list but not in this flow yet.
    (keptWaiting.get(port) ?? []).forEach((fact) => dispatch({ type: 'kept', ...fact }));
    dispatch({ type: 'questions-done' });
  }, [port]);
  const current = flow.step === 'setup' ? 0 : flow.step === 'questions' ? 1 : flow.step === 'share' ? 2 : 3;
  // A sample run lives in page memory: no automatic preview refresh while questions, sharing or the room are open.
  const midway = flow.step === 'questions' || flow.step === 'share' || flow.step === 'room';
  return <div className="first-run" data-first-run-step={flow.step} data-preview-refresh-hold={midway ? 'first-run' : undefined}>
    <SampleNote />
    {flow.step !== 'done' && <ol className="first-run-progress" aria-label="Setup steps">
      {STEP_NAMES.map((name, index) => <li key={name} aria-current={index === current ? 'step' : undefined} className={index < current ? 'done' : index === current ? 'current' : ''}>{name}</li>)}
    </ol>}
    {flow.step === 'setup' && <SetupCheck onDone={(value) => { setReport(value); dispatch({ type: 'setup-done' }); }} />}
    {flow.step === 'questions' && <FirstQuestions report={report} onReport={setReport} onKept={onKept} onDone={questionsDone} />}
    {flow.step === 'share' && <ShareQuestion kept={flow.kept} onDone={(allow, count) => { keptWaiting.delete(port); dispatch({ type: 'shared', allow, count }); }} />}
    {flow.step === 'room' && <FirstRoom report={report} onReport={setReport} shared={flow.shared} sharedCount={flow.sharedCount} onDone={() => dispatch({ type: 'room-done' })} />}
    {flow.step === 'done' && <section className="first-run-step"><h3>You're set up</h3>
      <p>Now and then an agent may ask one more question. You can turn that off in Help and application options.</p>
      <div className="first-run-actions"><button type="button" className="primary-button" onClick={onFinish}>Go to Nexus <Icon name="arrow" size={16} /></button></div>
    </section>}
  </div>;
}

// ------------------------------------------------- 5. later questions

/** How often the card asks the engine whether a question is due. */
const LATER_CHECK_MS = 60 * 60 * 1000;

export function LaterQuestionCard() {
  const port = useFirstRun();
  const { busy, problem, run, attempt } = useRequest();
  const [card, setCard] = useState<LaterCard>({ question: null, answer: '', suggested: null });
  const { question, answer, suggested } = card;
  const setAnswer = (value: string) => setCard((now) => ({ ...now, answer: value }));
  const setSuggested = (value: AnswerResult) => setCard((now) => ({ ...now, suggested: value }));
  const [notNow, setNotNow] = useState(false);
  const [thanks, setThanks] = useState<string | null>(null);
  // Where this question's answer would go: read from the setup check when a
  // question comes due, and shown before Answer can be pressed. If that read
  // fails, the line says both cases instead of naming a tool.
  const [destination, setDestination] = useState<string | null>(null);
  const [toolCheck, setToolCheck] = useState({ failed: false, tries: 0 });
  const dueId = question?.id ?? null;
  useEffect(() => {
    if (dueId === null) return;
    let current = true;
    // A question that has come due takes the place of an old "Thanks" or "Skipped" line.
    setThanks(null);
    setDestination(null);
    if (port.sample) { setDestination(SAMPLE_DESTINATION); return; }
    port.setupCheck().then((value) => { if (current) setDestination(answerDestination(value)); },
      () => { if (current) setToolCheck((now) => ({ ...now, failed: true })); });
    return () => { current = false; };
  }, [port, dueId, toolCheck.tries]);
  // A check never erases a draft of the question still due, or facts under review.
  const ask = useCallback(async () => {
    try {
      const value = await port.laterNext();
      setCard((now) => laterRefresh(now, value.question));
    } catch { /* a later question is never worth an error message */ }
  }, [port]);
  useEffect(() => {
    void ask();
    // "Not now" puts the card away until the next hourly check, not for good.
    const timer = setInterval(() => { setNotNow(false); void ask(); }, LATER_CHECK_MS);
    laterListeners.add(ask);
    return () => { clearInterval(timer); laterListeners.delete(ask); };
  }, [ask]);
  const decide = useCallback(async (fact: SuggestedFact, decision: 'keep' | 'edit' | 'drop', text?: string) => {
    const value = await run(() => decideFact(port, fact, decision, text));
    return value === 'gone' ? 'gone' : Boolean(value);
  }, [port, run]);
  useUnsentWarning(answer.trim() !== '' && !suggested);
  const finished = useCallback((words: string) => { setCard({ question: null, answer: '', suggested: null }); setThanks(words); }, []);
  if (thanks) return <aside className="later-question" role="status"><p>{thanks}</p><button type="button" className="text-button" onClick={() => setThanks(null)}>Close</button></aside>;
  if (!question || notNow) return null;
  return <aside className="later-question" aria-labelledby="later-question-title" data-preview-refresh-hold={answer.trim() || busy || suggested ? 'later-question' : undefined}>
    <h3 id="later-question-title">One quick question, if you have a moment</h3>
    <p className="first-run-privacy">{destination ?? (toolCheck.failed ? LATER_DESTINATION : 'Checking which AI tool would get your answer…')}</p>
    {/* Answer stays off until the card can name the tool: the retry is of the tool check, never of the answer. */}
    <Problem text={toolCheck.failed && !destination ? "The engine couldn't say which AI tool would get your answer, so Answer is off for now." : null}
      onRetry={() => setToolCheck((now) => ({ failed: false, tries: now.tries + 1 }))} />
    <Problem text={problem} />
    {!suggested ? <form onSubmit={(event) => {
      event.preventDefault();
      if (!answer.trim() || busy || destination === null) return;
      void run(() => port.laterAnswer(question.id, answer)).then((value) => {
        // After a failed request the tool is read again before another answer can be sent.
        if (value) setSuggested(value); else setToolCheck((now) => ({ failed: false, tries: now.tries + 1 }));
      });
    }}>
      <label htmlFor="later-question-answer">{question.ask}</label>
      <textarea id="later-question-answer" value={answer} maxLength={4000} disabled={busy} onChange={(event) => setAnswer(event.target.value)} />
      <div className="first-run-actions">
        <button type="submit" className="primary-button" disabled={busy || !answer.trim() || destination === null}>Answer</button>
        <button type="button" className="text-button" disabled={busy}
          onClick={() => void attempt(() => port.laterSkip(question.id)).then((skipped) => { if (skipped) finished("Skipped. I won't ask that one again."); })}>Skip</button>
        <button type="button" className="text-button" disabled={busy}
          onClick={() => void run(() => port.laterSet(false)).then((value) => { if (value) { laterChanged(); finished('Okay, no more questions. You can turn them back on in Help and application options.'); } })}>Stop asking</button>
        <button type="button" className="text-button" disabled={busy} onClick={() => setNotNow(true)}>Not now</button>
      </div>
    </form> : <FactReview facts={suggested.facts} note={suggested.note} decide={decide} onDone={() => finished("Thanks. That's all for now.")} />}
  </aside>;
}

/** The on/off switch for later questions, in Help and application options. */
export function LaterQuestionsSwitch() {
  const port = useFirstRun();
  const [on, setOn] = useState<boolean | null>(null);
  const [problem, setProblem] = useState<string | null>(null);
  const read = useCallback(() => { port.laterNext().then((value) => { setOn(value.on); setProblem(null); }, (error) => setProblem(plainFailure(error))); }, [port]);
  useEffect(() => { read(); laterListeners.add(read); return () => { laterListeners.delete(read); }; }, [read]);
  return <div className="later-questions-switch">
    <label>
      <input type="checkbox" checked={on ?? false} disabled={on === null}
        onChange={(event) => {
          const next = event.target.checked;
          const before = on;
          setOn(next); setProblem(null);
          port.laterSet(next).then((value) => { setOn(value.on); laterChanged(); }, (error) => { setOn(before); setProblem(plainFailure(error)); });
        }} />
      {' Ask me a question now and then (at most one every 20 hours)'}
    </label>
    <p className="field-hint">Agents learn a bit more about you over the first few days. Off means no more questions.</p>
    {problem && <p role="alert">{problem}{on === null && <> <button type="button" className="text-button" onClick={() => { setProblem(null); read(); }}>Try again</button></>}</p>}
  </div>;
}
