import { useEffect, useMemo, useRef, useState } from 'react';
import {
  CATEGORIES,
  filterSyntacticIndexEntries,
  hasSecretLikeText,
  hasTermControlChars,
  latestUndoableOpForTerm,
  latestUndoableRemove,
  MAX_DEFINITION_CHARS,
  MAX_TERM_CHARS,
  renderDeskSyntacticIndexMarkdown,
  SI_CATEGORY_LABELS,
  SI_CONTINUITY_SCOPE,
  SI_INVALID_LENGTH_MESSAGE,
  SI_SAVE_BLOCKED_MESSAGE,
  SI_SECRET_REFUSAL_MESSAGE,
  SI_SOURCE_LABELS,
  type SiCategoryId,
  type SiEntry,
} from '../domain/syntactic-index';
import type { DeskState, SyntacticIndexCommand, SyntacticIndexDraft } from '../domain/types';
import { Icon } from '../ui/Icon';
import './syntactic-index.css';

export type SyntacticIndexCommandResult = { ok: true } | { ok: false; error: string };

export interface SyntacticIndexPageProps {
  state: DeskState;
  readOnly?: boolean;
  saveBlockedReason?: string;
  onDraftCommand: (command: Extract<SyntacticIndexCommand, { type: 'set-si-draft' }>) => SyntacticIndexCommandResult;
  onMutateCommand: (
    command: Exclude<SyntacticIndexCommand, { type: 'set-si-draft' }>,
  ) => Promise<SyntacticIndexCommandResult>;
  storageMode?: 'browser' | 'native-proof';
}

interface TuneState {
  normalizedTerm: string;
  originalTerm: string;
  newTerm: string;
  category: SiCategoryId;
  definition: string;
  error: string;
}

const DEFAULT_DRAFT: SyntacticIndexDraft = {
  term: '',
  category: 'acronyms',
  definition: '',
};

export function SyntacticIndexPage({
  state,
  readOnly = false,
  saveBlockedReason,
  onDraftCommand,
  onMutateCommand,
  storageMode = 'browser',
}: SyntacticIndexPageProps) {
  const pageRef = useRef<HTMLDivElement>(null);
  const [query, setQuery] = useState('');
  const [categoryFilter, setCategoryFilter] = useState<SiCategoryId | 'all'>('all');
  const [formError, setFormError] = useState('');
  const [notice, setNotice] = useState('');
  const [busy, setBusy] = useState(false);
  const [copyState, setCopyState] = useState<'idle' | 'copied' | 'failed'>('idle');
  const copyTimer = useRef<ReturnType<typeof setTimeout>>(undefined);
  const [tuning, setTuning] = useState<TuneState | null>(null);

  useEffect(() => () => clearTimeout(copyTimer.current), []);

  const blockedReason = saveBlockedReason ?? (readOnly ? SI_SAVE_BLOCKED_MESSAGE : undefined);
  const blocked = blockedReason !== undefined;
  const si = state.syntacticIndex;
  const persistedDraft = state.syntacticIndexDrafts?.[SI_CONTINUITY_SCOPE] ?? DEFAULT_DRAFT;
  const hasDraft = Boolean(state.syntacticIndexDrafts?.[SI_CONTINUITY_SCOPE]);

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

  const updateDraftField = (patch: Partial<SyntacticIndexDraft>) => {
    if (blocked) return;
    const candidate: SyntacticIndexDraft = { ...persistedDraft, ...patch };
    // Plan Rule 3: reject secrets before any draft text enters DeskState or recovery downloads.
    if (hasSecretLikeText(candidate.term) || hasSecretLikeText(candidate.definition)) {
      setFormError(SI_SECRET_REFUSAL_MESSAGE);
      setNotice('');
      return;
    }
    if (
      candidate.term.length > MAX_TERM_CHARS ||
      hasTermControlChars(candidate.term) ||
      candidate.definition.length > MAX_DEFINITION_CHARS
    ) {
      setFormError(SI_INVALID_LENGTH_MESSAGE);
      setNotice('');
      return;
    }
    const res = onDraftCommand({ type: 'set-si-draft', scope: SI_CONTINUITY_SCOPE, draft: candidate });
    if (!res.ok) {
      setFormError(res.error);
      setNotice('');
      return;
    }
    setFormError('');
  };

  const runMutation = async (
    command: Exclude<SyntacticIndexCommand, { type: 'set-si-draft' }>,
    confirmedMessage: string,
    onError: (message: string) => void = (message) => setFormError(message),
  ): Promise<boolean> => {
    if (blocked || busy) return false;
    setBusy(true);
    setNotice('');
    try {
      const result = await onMutateCommand(command);
      if (!result.ok) {
        onError(result.error);
        return false;
      }
      setFormError('');
      setNotice(confirmedMessage);
      return true;
    } finally {
      setBusy(false);
    }
  };

  const handleAddSubmit = async (event: React.FormEvent) => {
    event.preventDefault();
    if (blocked || busy) return;
    const term = persistedDraft.term.trim();
    const definition = persistedDraft.definition.trim();
    if (!term || !definition) return;
    if (hasSecretLikeText(term) || hasSecretLikeText(definition)) {
      setFormError(SI_SECRET_REFUSAL_MESSAGE);
      setNotice('');
      return;
    }
    await runMutation(
      {
        type: 'si-capture',
        scope: SI_CONTINUITY_SCOPE,
        term,
        category: persistedDraft.category,
        definition,
        source: 'manual',
      },
      `Saved "${term}" to Syntactic Index.`,
    );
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
    if (!tuning || !si || blocked || busy) return;
    const nextTerm = tuning.newTerm.trim();
    const nextDefinition = tuning.definition.trim();
    if (!nextTerm || !nextDefinition) {
      setTuning((prev) => (prev ? { ...prev, error: SI_INVALID_LENGTH_MESSAGE } : null));
      return;
    }
    if (hasSecretLikeText(nextTerm) || hasSecretLikeText(nextDefinition)) {
      setTuning((prev) => (prev ? { ...prev, error: SI_SECRET_REFUSAL_MESSAGE } : null));
      return;
    }
    if (
      nextTerm.length > MAX_TERM_CHARS ||
      hasTermControlChars(nextTerm) ||
      nextDefinition.length > MAX_DEFINITION_CHARS
    ) {
      setTuning((prev) => (prev ? { ...prev, error: SI_INVALID_LENGTH_MESSAGE } : null));
      return;
    }
    const targetTerm = tuning.originalTerm;
    const ok = await runMutation(
      {
        type: 'si-tune',
        term: targetTerm,
        expectedRevision: si.revision,
        newTerm: nextTerm,
        category: tuning.category,
        definition: nextDefinition,
      },
      `Updated "${nextTerm}" in Syntactic Index.`,
      (message) => setTuning((prev) => (prev ? { ...prev, error: message } : null)),
    );
    if (ok) {
      const nextNorm = nextTerm.replace(/\s+/g, ' ').normalize('NFC').toLowerCase();
      closeTuneAndRestoreFocus(nextNorm);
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

  return (
    <div className="module-page si-page" ref={pageRef} data-si-page>
      <div className="si-page-heading">
        <h2>Syntactic Index</h2>
        <span>
          {entries.length === 1 ? '1 term' : `${entries.length} terms`}
        </span>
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
        {formError ? (
          <p className="si-error" role="alert" data-si-error>
            {formError}
          </p>
        ) : notice ? (
          <p className="si-notice" role="status" data-si-notice>
            {notice}
          </p>
        ) : null}
      </div>

      <form
        className="si-add-form"
        aria-label="Add term to Syntactic Index"
        data-preview-refresh-hold={
          persistedDraft.term || persistedDraft.definition ? 'si-add-form' : undefined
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
              value={persistedDraft.term}
              maxLength={MAX_TERM_CHARS}
              disabled={blocked || busy}
              placeholder="e.g. Q2Q or Green Room"
              onChange={(event) => updateDraftField({ term: event.target.value })}
            />
          </div>
          <div>
            <label htmlFor="si-category">Category</label>
            <select
              id="si-category"
              value={persistedDraft.category}
              disabled={blocked || busy}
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
            value={persistedDraft.definition}
            maxLength={MAX_DEFINITION_CHARS}
            disabled={blocked || busy}
            placeholder="Plain-English meaning (1 to 1,000 characters)…"
            onChange={(event) => updateDraftField({ definition: event.target.value })}
          />
        </div>
        <div className="si-actions">
          <button
            type="submit"
            className="secondary-button"
            disabled={
              blocked || busy || !persistedDraft.term.trim() || !persistedDraft.definition.trim()
            }
          >
            Save term
          </button>
          {hasDraft && (
            <button
              type="button"
              className="text-button"
              disabled={blocked || busy}
              onClick={() => {
                setFormError('');
                onDraftCommand({ type: 'set-si-draft', scope: SI_CONTINUITY_SCOPE, draft: null });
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
            disabled={blocked || busy}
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

      {entries.length > 0 && (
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
              onChange={(event) =>
                setCategoryFilter(event.target.value as SiCategoryId | 'all')
              }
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
      )}

      {entries.length === 0 ? (
        <section className="si-empty-state" aria-label="Empty Syntactic Index" data-si-empty>
          <p>
            No terms saved yet. Add a sample shorthand, acronym, or project name above, load the
            invented sample glossary, or capture one from a side chat.
          </p>
          <div className="si-actions">
            <button
              type="button"
              className="secondary-button"
              disabled={blocked || busy}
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
      ) : grouped.length === 0 ? (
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
                              disabled={blocked || busy}
                              onChange={(event) => {
                                const val = event.target.value;
                                if (hasSecretLikeText(val)) {
                                  setTuning((prev) =>
                                    prev ? { ...prev, error: SI_SECRET_REFUSAL_MESSAGE } : null,
                                  );
                                  return;
                                }
                                setTuning((prev) =>
                                  prev ? { ...prev, newTerm: val, error: '' } : null,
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
                              disabled={blocked || busy}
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
                            disabled={blocked || busy}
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
                              blocked || busy || !tuning.newTerm.trim() || !tuning.definition.trim()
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
                          disabled={blocked || busy}
                          onClick={() => {
                            void runMutation(
                              { type: 'si-confirm', term: entry.term, expectedRevision: si.revision },
                              `Confirmed "${entry.term}" in Syntactic Index.`,
                            );
                          }}
                        >
                          Confirm
                        </button>
                      )}
                      {!isTuning && (
                        <button
                          type="button"
                          className="text-button"
                          disabled={blocked || busy}
                          data-si-tune-trigger={entry.normalizedTerm}
                          onClick={() => {
                            setFormError('');
                            setTuning({
                              normalizedTerm: entry.normalizedTerm,
                              originalTerm: entry.term,
                              newTerm: entry.term,
                              category: entry.category,
                              definition: entry.definition,
                              error: '',
                            });
                          }}
                        >
                          Tune
                        </button>
                      )}
                      {si && (
                        <button
                          type="button"
                          className="text-button"
                          disabled={blocked || busy}
                          onClick={() => {
                            if (tuning?.normalizedTerm === entry.normalizedTerm) setTuning(null);
                            void runMutation(
                              { type: 'si-remove', term: entry.term, expectedRevision: si.revision },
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
                          disabled={blocked || busy}
                          onClick={() => {
                            void runMutation(
                              { type: 'si-undo', opId: undoOp.opId, expectedRevision: si.revision },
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
