import {
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type ClipboardEvent,
  type Dispatch,
  type SetStateAction,
} from 'react';
import {
  CATEGORIES,
  filterSyntacticIndexEntries,
  hasSecretLikeText,
  hasTermControlChars,
  hasTermSecretLikeText,
  latestUndoableOpForTerm,
  latestUndoableRemove,
  MAX_DEFINITION_CHARS,
  MAX_TERM_CHARS,
  normalizeTerm,
  renderDeskSyntacticIndexMarkdown,
  SI_CATEGORY_LABELS,
  SI_CONTINUITY_SCOPE,
  SI_INVALID_LENGTH_MESSAGE,
  SI_SAVE_BLOCKED_MESSAGE,
  SI_SECRET_REFUSAL_MESSAGE,
  SI_SOURCE_LABELS,
  type SiCategoryId,
  type SiEntry,
  type SyntacticIndexState,
} from '../domain/syntactic-index';
import type { DeskState, SyntacticIndexCommand, SyntacticIndexDraft } from '../domain/types';
import { Icon } from '../ui/Icon';
import './syntactic-index.css';

export type SyntacticIndexCommandResult =
  | { ok: true }
  | { ok: false; error: string; queued?: boolean };

export interface SyntacticIndexTuneState {
  normalizedTerm: string;
  originalTerm: string;
  /** Glossary revision when Tune opened, preventing silent overwrite of intervening Undo/edits (F11). */
  openedRevision: number;
  newTerm: string;
  category: SiCategoryId;
  definition: string;
  /** True while a submitted Tune save awaits storage confirmation or Retry/Reconcile (F4). */
  pendingSubmit: boolean;
  /** True when `error` came from a queued storage failure that Retry/Reconcile can clear (F4). */
  errorFromStorage: boolean;
  error: string;
}

export interface SyntacticIndexFormState {
  draft: SyntacticIndexDraft;
  /** True when the form holds safe local text refused by 1 MiB workspace size limit (F6). */
  unsavedLocal: boolean;
  /** True while a submitted capture awaits storage confirmation or Retry/Reconcile (F3). */
  pendingSubmit: boolean;
  /** True when `error` came from a queued storage failure that Retry/Reconcile can clear (F3). */
  errorFromStorage: boolean;
  error: string;
  notice: string;
  /** Active inline Tune editor lifted into Continuity state so refresh hold and Retry survive tab switches (F3, F4). */
  tune: SyntacticIndexTuneState | null;
}

export interface SyntacticIndexPageProps {
  state: DeskState;
  /** Storage-confirmed Syntactic Index state (never shows unconfirmed writes as saved). */
  confirmedSyntacticIndex?: SyntacticIndexState;
  /** True while any glossary mutation is awaiting storage confirmation across tab switches (F12). */
  mutationPending?: boolean;
  formState: SyntacticIndexFormState;
  onFormStateChange: Dispatch<SetStateAction<SyntacticIndexFormState>>;
  readOnly?: boolean;
  saveBlockedReason?: string;
  onDraftCommand: (command: Extract<SyntacticIndexCommand, { type: 'set-si-draft' }>) => SyntacticIndexCommandResult;
  onMutateCommand: (
    command: Exclude<SyntacticIndexCommand, { type: 'set-si-draft' }>,
  ) => Promise<SyntacticIndexCommandResult>;
  storageMode?: 'browser' | 'native-proof';
}

const DEFAULT_DRAFT: SyntacticIndexDraft = {
  term: '',
  category: 'acronyms',
  definition: '',
};

export function SyntacticIndexPage({
  state,
  confirmedSyntacticIndex,
  mutationPending = false,
  formState,
  onFormStateChange,
  readOnly = false,
  saveBlockedReason,
  onDraftCommand,
  onMutateCommand,
  storageMode = 'browser',
}: SyntacticIndexPageProps) {
  const pageRef = useRef<HTMLDivElement>(null);
  const [query, setQuery] = useState('');
  const [categoryFilter, setCategoryFilter] = useState<SiCategoryId | 'all'>('all');
  const [busy, setBusy] = useState(false);
  const [copyState, setCopyState] = useState<'idle' | 'copied' | 'failed'>('idle');
  const copyTimer = useRef<ReturnType<typeof setTimeout>>(undefined);
  const tuning = formState.tune ?? null;
  const setTuning = (
    updater:
      | SyntacticIndexTuneState
      | null
      | ((prev: SyntacticIndexTuneState | null) => SyntacticIndexTuneState | null),
  ) => {
    onFormStateChange((prev) => ({
      ...prev,
      tune: typeof updater === 'function' ? updater(prev.tune ?? null) : updater,
    }));
  };

  const blockedReason = saveBlockedReason ?? (readOnly ? SI_SAVE_BLOCKED_MESSAGE : undefined);
  const blocked = blockedReason !== undefined;
  const mutating = busy || mutationPending;
  const si = confirmedSyntacticIndex;
  const persistedDraft = state.syntacticIndexDrafts?.[SI_CONTINUITY_SCOPE];
  const formDraft = formState.draft;
  const formError = formState.error;
  const notice = formState.notice;

  useEffect(() => () => clearTimeout(copyTimer.current), []);

  // Move keyboard focus directly into the Tune editor when opened so immediate Escape works (F7).
  const tuningTermKey = tuning?.normalizedTerm ?? null;
  useLayoutEffect(() => {
    if (!tuningTermKey) return;
    const input = pageRef.current?.querySelector<HTMLInputElement>(
      `#si-tune-term-${CSS.escape(tuningTermKey)}`,
    );
    input?.focus();
  }, [tuningTermKey]);

  const hasDraft = Boolean(
    persistedDraft || formDraft.term || formDraft.definition || formDraft.category !== 'acronyms',
  );

  const entries = si?.entries ?? [];
  const filteredEntries = useMemo(
    () => filterSyntacticIndexEntries(si, query, categoryFilter),
    [si, query, categoryFilter],
  );
  const grouped = useMemo(() => {
    const byCategory = new Map<SiCategoryId, SiEntry[]>();
    for (const category of CATEGORIES) byCategory.set(category.id, []);
    for (const entry of filteredEntries) {
      byCategory.get(entry.category)?.push(entry);
    }
    return CATEGORIES.map((category) => ({
      category,
      items: byCategory.get(category.id) ?? [],
    })).filter((group) => group.items.length > 0);
  }, [filteredEntries]);

  const undoableRemove = useMemo(() => latestUndoableRemove(si), [si]);
  const renderedMarkdown = useMemo(() => renderDeskSyntacticIndexMarkdown(si), [si]);

  const setError = (error: string, fromStorage = false) =>
    onFormStateChange((prev) => ({ ...prev, error, errorFromStorage: fromStorage, notice: '' }));

  const setNotice = (nextNotice: string) =>
    onFormStateChange((prev) => ({ ...prev, error: '', errorFromStorage: false, notice: nextNotice }));

  const checkPasteForSecret = (
    event: ClipboardEvent<HTMLInputElement | HTMLTextAreaElement>,
    onSecret: () => void,
    isTerm = false,
  ): boolean => {
    const pasted = event.clipboardData?.getData('text') ?? '';
    const flagged = isTerm ? hasTermSecretLikeText(pasted) : hasSecretLikeText(pasted);
    if (flagged) {
      event.preventDefault();
      onSecret();
      return true;
    }
    return false;
  };

  const updateDraftField = (patch: Partial<SyntacticIndexDraft>) => {
    if (blocked || mutating) return;
    const candidate: SyntacticIndexDraft = { ...formDraft, ...patch };
    // Plan Rule 3 (F1): reject secrets (including case-folded normalized terms) before entering form state or recovery downloads.
    if (hasTermSecretLikeText(candidate.term) || hasSecretLikeText(candidate.definition)) {
      setError(SI_SECRET_REFUSAL_MESSAGE);
      return;
    }
    if (
      candidate.term.length > MAX_TERM_CHARS ||
      hasTermControlChars(candidate.term) ||
      candidate.definition.length > MAX_DEFINITION_CHARS
    ) {
      setError(SI_INVALID_LENGTH_MESSAGE);
      return;
    }
    const res = onDraftCommand({ type: 'set-si-draft', scope: SI_CONTINUITY_SCOPE, draft: candidate });
    if (!res.ok) {
      // F6: keep safe text editable in the form even when 1 MiB limit refuses persisting it,
      // and mark `unsavedLocal: true` so removing another term never erases it.
      onFormStateChange((prev) => ({
        ...prev,
        draft: candidate,
        unsavedLocal: true,
        pendingSubmit: false,
        errorFromStorage: false,
        error: res.error,
        notice: '',
      }));
      return;
    }
    onFormStateChange((prev) => ({
      ...prev,
      draft: candidate,
      unsavedLocal: false,
      pendingSubmit: false,
      errorFromStorage: false,
      error: '',
    }));
  };

  const runMutation = async (
    command: Exclude<SyntacticIndexCommand, { type: 'set-si-draft' }>,
    confirmedMessage: string,
    onError: (message: string, queued?: boolean) => void = (message, queued) =>
      setError(message, Boolean(queued)),
  ): Promise<boolean> => {
    if (blocked || mutating) return false;
    setBusy(true);
    onFormStateChange((prev) => ({ ...prev, notice: '' }));
    try {
      const result = await onMutateCommand(command);
      if (!result.ok) {
        onError(result.error, result.queued);
        return false;
      }
      setNotice(confirmedMessage);
      return true;
    } finally {
      setBusy(false);
    }
  };

  const handleAddSubmit = async (event: React.FormEvent) => {
    event.preventDefault();
    if (blocked || mutating) return;
    const term = formDraft.term.trim();
    const definition = formDraft.definition.trim();
    if (!term || !definition) return;
    if (hasTermSecretLikeText(term) || hasSecretLikeText(definition)) {
      setError(SI_SECRET_REFUSAL_MESSAGE);
      return;
    }
    onFormStateChange((prev) => ({ ...prev, error: '', errorFromStorage: false, notice: '' }));
    const ok = await runMutation(
      {
        type: 'si-capture',
        scope: SI_CONTINUITY_SCOPE,
        term,
        category: formDraft.category,
        definition,
        source: 'manual',
      },
      `Saved "${term}" to Syntactic Index.`,
      (error, queued) =>
        // Only mark `pendingSubmit: true` when storage actually queued the capture (so Retry
        // clears it on confirmation), never on a pre-save validation or 1 MiB size refusal (F6).
        onFormStateChange((prev) => ({
          ...prev,
          pendingSubmit: Boolean(queued),
          errorFromStorage: Boolean(queued),
          error,
          notice: '',
        })),
    );
    if (ok) {
      onFormStateChange((prev) => ({
        ...prev,
        draft: DEFAULT_DRAFT,
        unsavedLocal: false,
        pendingSubmit: false,
        errorFromStorage: false,
        error: '',
        notice: `Saved "${term}" to Syntactic Index.`,
      }));
    }
  };

  const closeTuneAndRestoreFocus = (normalizedTerm: string) => {
    setTuning(null);
    requestAnimationFrame(() => {
      const button = pageRef.current?.querySelector<HTMLButtonElement>(
        `[data-si-tune-trigger="${CSS.escape(normalizedTerm)}"]`,
      );
      button?.focus();
    });
  };

  const handleTuneSubmit = async (event: React.FormEvent) => {
    event.preventDefault();
    if (!tuning || !si || blocked || mutating) return;
    const nextTerm = tuning.newTerm.trim();
    const nextDefinition = tuning.definition.trim();
    if (!nextTerm || !nextDefinition) {
      setTuning((prev) => (prev ? { ...prev, error: SI_INVALID_LENGTH_MESSAGE } : null));
      return;
    }
    if (hasTermSecretLikeText(nextTerm) || hasSecretLikeText(nextDefinition)) {
      setTuning((prev) =>
        prev
          ? { ...prev, pendingSubmit: false, errorFromStorage: false, error: SI_SECRET_REFUSAL_MESSAGE }
          : null,
      );
      return;
    }
    if (
      nextTerm.length > MAX_TERM_CHARS ||
      hasTermControlChars(nextTerm) ||
      nextDefinition.length > MAX_DEFINITION_CHARS
    ) {
      setTuning((prev) =>
        prev
          ? { ...prev, pendingSubmit: false, errorFromStorage: false, error: SI_INVALID_LENGTH_MESSAGE }
          : null,
      );
      return;
    }
    const targetTerm = tuning.originalTerm;
    const ok = await runMutation(
      {
        type: 'si-tune',
        term: targetTerm,
        // F11: send the revision captured when Tune opened so an intervening Undo or edit is never overwritten.
        expectedRevision: tuning.openedRevision,
        newTerm: nextTerm,
        category: tuning.category,
        definition: nextDefinition,
      },
      `Updated "${nextTerm}" in Syntactic Index.`,
      (message, queued) =>
        setTuning((prev) =>
          prev
            ? {
                ...prev,
                pendingSubmit: Boolean(queued),
                errorFromStorage: Boolean(queued),
                error: message,
              }
            : null,
        ),
    );
    if (ok) {
      closeTuneAndRestoreFocus(normalizeTerm(nextTerm));
    }
  };

  const handleCopyMarkdown = async () => {
    clearTimeout(copyTimer.current);
    try {
      if (!navigator.clipboard) throw new Error('No clipboard');
      await navigator.clipboard.writeText(renderedMarkdown);
      setCopyState('copied');
    } catch {
      setCopyState('failed');
    }
    copyTimer.current = setTimeout(() => setCopyState('idle'), 2500);
  };

  const hasActiveFilter = Boolean(query.trim()) || categoryFilter !== 'all';

  return (
    <div className="module-page si-page" ref={pageRef} data-si-page>
      <div className="si-page-heading">
        <h2>Syntactic Index</h2>
        <span>{entries.length === 1 ? '1 term' : `${entries.length} terms`}</span>
      </div>

      <p className="module-notice si-preview-notice" data-si-storage-banner>
        <Icon name="shield" size={17} />
        <span>
          {storageMode === 'native-proof'
            ? 'Invented native workspace · private use unavailable. Glossary entries stay in this workspace, never open your personal glossary file, and are not sent to any AI model.'
            : 'Invented-data preview · unencrypted browser storage. Glossary entries stay in this workspace and are not sent to any AI model.'}
        </span>
      </p>

      {blockedReason && (
        <p className="si-error" role="status" data-si-blocked-reason>
          {blockedReason}
        </p>
      )}

      <div className="si-status-region" aria-live="polite" aria-atomic="true">
        {formError && (
          <p className="si-error" role="alert" data-si-error>
            {formError}
          </p>
        )}
        {notice && (
          <p className="si-notice" role="status" data-si-notice>
            {notice}
          </p>
        )}
      </div>

      <form
        className="si-add-form"
        aria-label="Add term to Syntactic Index"
        data-preview-refresh-hold={
          formDraft.term || formDraft.definition ? 'si-add-form' : undefined
        }
        onSubmit={(event) => {
          void handleAddSubmit(event);
        }}
      >
        <div className="si-form-row">
          <div>
            <label htmlFor="si-term">Term</label>
            <input
              id="si-term"
              type="text"
              value={formDraft.term}
              maxLength={MAX_TERM_CHARS}
              disabled={blocked || mutating}
              placeholder="e.g. Q2Q or Green Room"
              onPaste={(event) => {
                checkPasteForSecret(event, () => setError(SI_SECRET_REFUSAL_MESSAGE), true);
              }}
              onChange={(event) => updateDraftField({ term: event.target.value })}
            />
          </div>
          <div>
            <label htmlFor="si-category">Category</label>
            <select
              id="si-category"
              value={formDraft.category}
              disabled={blocked || mutating}
              onChange={(event) =>
                updateDraftField({ category: event.target.value as SiCategoryId })
              }
            >
              {CATEGORIES.map((category) => (
                <option key={category.id} value={category.id}>
                  {SI_CATEGORY_LABELS[category.id]}
                </option>
              ))}
            </select>
          </div>
        </div>
        <div>
          <label htmlFor="si-definition">Definition</label>
          <textarea
            id="si-definition"
            value={formDraft.definition}
            maxLength={MAX_DEFINITION_CHARS}
            disabled={blocked || mutating}
            placeholder="Plain-English meaning (1 to 1,000 characters)…"
            onPaste={(event) => {
              checkPasteForSecret(event, () => setError(SI_SECRET_REFUSAL_MESSAGE));
            }}
            onChange={(event) => updateDraftField({ definition: event.target.value })}
          />
        </div>
        <div className="si-actions">
          <button
            type="submit"
            className="secondary-button"
            disabled={
              blocked || mutating || !formDraft.term.trim() || !formDraft.definition.trim()
            }
          >
            Save term
          </button>
          {hasDraft && (
            <button
              type="button"
              className="text-button"
              disabled={blocked || mutating}
              onClick={() => {
                const res = onDraftCommand({
                  type: 'set-si-draft',
                  scope: SI_CONTINUITY_SCOPE,
                  draft: null,
                });
                if (!res.ok) {
                  setError(res.error);
                  return;
                }
                onFormStateChange((prev) => ({
                  ...prev,
                  draft: DEFAULT_DRAFT,
                  unsavedLocal: false,
                  pendingSubmit: false,
                  errorFromStorage: false,
                  error: '',
                  notice: '',
                }));
              }}
            >
              Discard draft
            </button>
          )}
          <span className="muted small">
            Invented sample terms only. Saving adds no outside permission.
          </span>
        </div>
      </form>

      {undoableRemove && si && (
        <div className="si-undo-banner" data-si-undo-remove-banner>
          <span>
            Removed “{undoableRemove.before?.term ?? undoableRemove.affectedTerms[0]}”.
          </span>
          <button
            type="button"
            className="secondary-button"
            disabled={blocked || mutating}
            onClick={() => {
              const restored = undoableRemove.before?.term ?? undoableRemove.affectedTerms[0];
              void runMutation(
                { type: 'si-undo', opId: undoableRemove.opId, expectedRevision: si.revision },
                `Restored "${restored}" to Syntactic Index.`,
              );
            }}
          >
            Undo removal
          </button>
        </div>
      )}

      <div className="si-filters">
        <div>
          <label htmlFor="si-search">Search terms or definitions</label>
          <input
            id="si-search"
            type="search"
            value={query}
            placeholder="Search glossary…"
            onChange={(event) => setQuery(event.target.value)}
          />
        </div>
        <div>
          <label htmlFor="si-filter-category">Filter by category</label>
          <select
            id="si-filter-category"
            value={categoryFilter}
            onChange={(event) => setCategoryFilter(event.target.value as SiCategoryId | 'all')}
          >
            <option value="all">All categories</option>
            {CATEGORIES.map((category) => (
              <option key={category.id} value={category.id}>
                {SI_CATEGORY_LABELS[category.id]}
              </option>
            ))}
          </select>
        </div>
      </div>

      {hasActiveFilter && grouped.length === 0 ? (
        <section className="si-empty-state" aria-label="No matching terms" data-si-no-matches>
          <p>
            {query.trim()
              ? `No terms match "${query.trim()}".`
              : `No terms saved in ${SI_CATEGORY_LABELS[categoryFilter as SiCategoryId]}.`}
          </p>
          <div className="si-actions">
            <button
              type="button"
              className="secondary-button"
              onClick={() => {
                setQuery('');
                setCategoryFilter('all');
              }}
            >
              Clear search
            </button>
          </div>
        </section>
      ) : entries.length === 0 ? (
        <section className="si-empty-state" aria-label="Empty Syntactic Index" data-si-empty>
          <p>
            No terms saved yet. Add a sample shorthand, acronym, or project name above, load the
            invented sample glossary, or capture one from a side chat.
          </p>
          <div className="si-actions">
            <button
              type="button"
              className="secondary-button"
              disabled={blocked || mutating}
              onClick={() => {
                void runMutation(
                  { type: 'si-load-sample' },
                  'Loaded invented sample glossary into Syntactic Index.',
                );
              }}
            >
              Load sample glossary
            </button>
          </div>
        </section>
      ) : (
        <div className="si-sections" data-si-list>
          {grouped.map(({ category, items }) => (
            <section
              key={category.id}
              className="si-section"
              aria-label={SI_CATEGORY_LABELS[category.id]}
              data-si-section={category.id}
            >
              <h3>{SI_CATEGORY_LABELS[category.id]}</h3>
              {items.map((entry) => {
                const isTuning = tuning?.normalizedTerm === entry.normalizedTerm;
                const undoOp = latestUndoableOpForTerm(si, entry.normalizedTerm);
                return (
                  <article
                    key={entry.normalizedTerm}
                    className="si-card"
                    data-si-term={entry.normalizedTerm}
                    data-si-status={entry.status}
                  >
                    <div className="si-card-header">
                      <div className="si-card-title">
                        <strong>{entry.term}</strong>
                        {entry.status === 'tentative' && (
                          <span className="si-badge-tentative" data-si-tentative-badge>
                            Tentative
                          </span>
                        )}
                      </div>
                      <span className="si-card-meta">{SI_SOURCE_LABELS[entry.source]}</span>
                    </div>

                    <p className="si-definition">{entry.definition}</p>

                    {isTuning && tuning && (
                      <form
                        className="si-tune-form"
                        aria-label={`Tune ${entry.term}`}
                        data-si-tune-form
                        data-preview-refresh-hold="si-tune-form"
                        onKeyDown={(event) => {
                          if (event.key === 'Escape') {
                            event.preventDefault();
                            event.stopPropagation();
                            closeTuneAndRestoreFocus(entry.normalizedTerm);
                          }
                        }}
                        onSubmit={(event) => {
                          void handleTuneSubmit(event);
                        }}
                      >
                        {tuning.error && (
                          <p className="si-error" role="alert" data-si-tune-error>
                            {tuning.error}
                          </p>
                        )}
                        <div className="si-form-row">
                          <div>
                            <label htmlFor={`si-tune-term-${entry.normalizedTerm}`}>Term</label>
                            <input
                              id={`si-tune-term-${entry.normalizedTerm}`}
                              type="text"
                              value={tuning.newTerm}
                              maxLength={MAX_TERM_CHARS}
                              disabled={blocked || mutating}
                              onPaste={(event) => {
                                checkPasteForSecret(
                                  event,
                                  () => {
                                    setTuning((prev) =>
                                      prev
                                        ? {
                                            ...prev,
                                            pendingSubmit: false,
                                            errorFromStorage: false,
                                            error: SI_SECRET_REFUSAL_MESSAGE,
                                          }
                                        : null,
                                    );
                                  },
                                  true,
                                );
                              }}
                              onChange={(event) => {
                                const val = event.target.value;
                                if (hasTermSecretLikeText(val)) {
                                  setTuning((prev) =>
                                    prev
                                      ? {
                                          ...prev,
                                          pendingSubmit: false,
                                          errorFromStorage: false,
                                          error: SI_SECRET_REFUSAL_MESSAGE,
                                        }
                                      : null,
                                  );
                                  return;
                                }
                                setTuning((prev) =>
                                  prev
                                    ? {
                                        ...prev,
                                        newTerm: val,
                                        pendingSubmit: false,
                                        errorFromStorage: false,
                                        error: '',
                                      }
                                    : null,
                                );
                              }}
                            />
                          </div>
                          <div>
                            <label htmlFor={`si-tune-category-${entry.normalizedTerm}`}>
                              Category
                            </label>
                            <select
                              id={`si-tune-category-${entry.normalizedTerm}`}
                              value={tuning.category}
                              disabled={blocked || mutating}
                              onChange={(event) =>
                                setTuning((prev) =>
                                  prev
                                    ? {
                                        ...prev,
                                        category: event.target.value as SiCategoryId,
                                        error: '',
                                      }
                                    : null,
                                )
                              }
                            >
                              {CATEGORIES.map((option) => (
                                <option key={option.id} value={option.id}>
                                  {SI_CATEGORY_LABELS[option.id]}
                                </option>
                              ))}
                            </select>
                          </div>
                        </div>
                        <div>
                          <label htmlFor={`si-tune-def-${entry.normalizedTerm}`}>Definition</label>
                          <textarea
                            id={`si-tune-def-${entry.normalizedTerm}`}
                            value={tuning.definition}
                            maxLength={MAX_DEFINITION_CHARS}
                            disabled={blocked || mutating}
                            onPaste={(event) => {
                              checkPasteForSecret(event, () => {
                                setTuning((prev) =>
                                  prev ? { ...prev, error: SI_SECRET_REFUSAL_MESSAGE } : null,
                                );
                              });
                            }}
                            onChange={(event) => {
                              const val = event.target.value;
                              if (hasSecretLikeText(val)) {
                                setTuning((prev) =>
                                  prev ? { ...prev, error: SI_SECRET_REFUSAL_MESSAGE } : null,
                                );
                                return;
                              }
                              setTuning((prev) =>
                                prev ? { ...prev, definition: val, error: '' } : null,
                              );
                            }}
                          />
                        </div>
                        <div className="si-actions">
                          <button
                            type="submit"
                            className="secondary-button"
                            disabled={
                              blocked ||
                              mutating ||
                              !tuning.newTerm.trim() ||
                              !tuning.definition.trim()
                            }
                          >
                            Save changes
                          </button>
                          <button
                            type="button"
                            className="text-button"
                            onClick={() => closeTuneAndRestoreFocus(entry.normalizedTerm)}
                          >
                            Cancel
                          </button>
                        </div>
                      </form>
                    )}

                    <div className="si-actions">
                      {entry.status === 'tentative' && si && (
                        <button
                          type="button"
                          className="secondary-button"
                          disabled={blocked || mutating}
                          onClick={() => {
                            void runMutation(
                              {
                                type: 'si-confirm',
                                term: entry.term,
                                expectedRevision: si.revision,
                              },
                              `Confirmed "${entry.term}" in Syntactic Index.`,
                            );
                          }}
                        >
                          Confirm
                        </button>
                      )}
                      {!isTuning && si && (
                        <button
                          type="button"
                          className="text-button"
                          disabled={blocked || mutating}
                          data-si-tune-trigger={entry.normalizedTerm}
                          onClick={() => {
                            onFormStateChange((prev) => ({
                              ...prev,
                              error: '',
                              errorFromStorage: false,
                              notice: '',
                              tune: {
                                normalizedTerm: entry.normalizedTerm,
                                originalTerm: entry.term,
                                openedRevision: si.revision,
                                newTerm: entry.term,
                                category: entry.category,
                                definition: entry.definition,
                                pendingSubmit: false,
                                errorFromStorage: false,
                                error: '',
                              },
                            }));
                          }}
                        >
                          Tune
                        </button>
                      )}
                      {si && (
                        <button
                          type="button"
                          className="text-button"
                          disabled={blocked || mutating}
                          onClick={() => {
                            if (tuning?.normalizedTerm === entry.normalizedTerm) setTuning(null);
                            void runMutation(
                              {
                                type: 'si-remove',
                                term: entry.term,
                                expectedRevision: si.revision,
                              },
                              `Removed "${entry.term}" from Syntactic Index.`,
                            );
                          }}
                        >
                          Remove
                        </button>
                      )}
                      {undoOp && si && (
                        <button
                          type="button"
                          className="text-button"
                          disabled={blocked || mutating}
                          onClick={() => {
                            void runMutation(
                              {
                                type: 'si-undo',
                                opId: undoOp.opId,
                                expectedRevision: si.revision,
                              },
                              `Undid last change to "${entry.term}".`,
                            );
                          }}
                        >
                          Undo
                        </button>
                      )}
                    </div>
                  </article>
                );
              })}
            </section>
          ))}
        </div>
      )}

      <details className="si-markdown-preview" data-si-markdown-preview>
        <summary>Preview Markdown</summary>
        <div className="si-markdown-toolbar">
          <button
            type="button"
            className="secondary-button"
            onClick={() => {
              void handleCopyMarkdown();
            }}
          >
            Copy Markdown
          </button>
          <span aria-live="polite" data-si-copy-status>
            {copyState === 'copied'
              ? 'Copied Markdown'
              : copyState === 'failed'
                ? 'Couldn’t copy. Select the text and copy it instead.'
                : ''}
          </span>
        </div>
        <pre className="si-markdown-code">{renderedMarkdown}</pre>
      </details>
    </div>
  );
}
