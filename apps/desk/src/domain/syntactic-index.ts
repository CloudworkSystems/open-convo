import {
  applyOperation,
  CATEGORIES,
  containsSecret,
  emptyState,
  hasControlCharacters,
  lookupTerm,
  MAX_DEFINITION_CHARS,
  MAX_ENTRIES,
  MAX_TERM_CHARS,
  normalizeTerm,
  renderSyntacticIndex,
  SCHEMA_VERSION,
  SyntacticIndexError,
  type SiCategoryId,
  type SiEntry,
  type SiLogRecord,
  type SiSource,
  type SiStatus,
  type SyntacticIndexState,
} from '../../../../packages/syntactic-index/src/index.mjs';
import type { DeskCommand, DeskState, SyntacticIndexCommand, SyntacticIndexDraft } from './types';

export {
  CATEGORIES,
  MAX_DEFINITION_CHARS,
  MAX_ENTRIES,
  MAX_TERM_CHARS,
  normalizeTerm,
  renderSyntacticIndex,
};
export type { SiCategoryId, SiEntry, SiLogRecord, SiSource, SiStatus, SyntacticIndexState };

export const SI_CONTINUITY_SCOPE = 'continuity';
/** Matches NATIVE_PROOF_LIMITS.recordBytes (1 MiB whole-workspace serialized ceiling). */
export const SI_WORKSPACE_MAX_BYTES = 1_048_576;
export const SI_SECRET_REFUSAL_MESSAGE =
  'That text looks like a password, token, or private key, so it was not saved. Remove the secret and try again.';
export const SI_WORKSPACE_SIZE_REFUSAL_MESSAGE =
  'This workspace is at its size limit, so that glossary change was not saved. Remove older items or start a fresh workspace before trying again.';
export const SI_INVALID_LENGTH_MESSAGE =
  'Terms must be 1 to 120 characters on one line, and definitions must be 1 to 1,000 characters.';
export const SI_UNDO_BLOCKED_MESSAGE =
  "Can't undo that change because a newer edit replaced it.";
export const SI_SAVE_BLOCKED_MESSAGE =
  'Editing the Syntactic Index is off until saving works again.';

export const SI_CATEGORY_LABELS: Readonly<Record<SiCategoryId, string>> = Object.freeze({
  acronyms: 'Acronyms & Abbreviations',
  'proper-nouns': 'Proper Nouns & Codenames',
  agents: 'Agents & Personas',
  components: 'Ecosystem Components',
  'file-paths': 'File Paths',
  conventions: 'Conventions',
});

export const SI_SOURCE_LABELS: Readonly<Record<SiSource, string>> = Object.freeze({
  first_use_flag: 'First-use flag',
  explicit_index: 'Explicit index',
  slash_si: 'Side chat / /si',
  clarity_preferred_term: 'Clarity preference',
  manual: 'Added manually',
});

const CATEGORY_IDS = new Set<SiCategoryId>(CATEGORIES.map((category) => category.id));
const STATUS_VALUES = new Set<SiStatus>(['active', 'tentative']);
const SOURCE_VALUES = new Set<SiSource>([
  'first_use_flag',
  'explicit_index',
  'slash_si',
  'clarity_preferred_term',
  'manual',
]);
const LOG_KINDS = new Set<SiLogRecord['kind']>(['capture', 'tune', 'remove', 'undo']);
const DATE_ONLY_RE = /^\d{4}-\d{2}-\d{2}$/;
const MAX_LOG_RECORDS = 5000;
const UTF8_ENCODER = new TextEncoder();

export interface SampleGlossarySeed {
  readonly term: string;
  readonly category: SiCategoryId;
  readonly definition: string;
  readonly status: SiStatus;
  readonly source: SiSource;
}

/** Invented community-theater sample glossary (includes one tentative entry for owner trial). */
export const SAMPLE_GLOSSARY_SEEDS: readonly SampleGlossarySeed[] = Object.freeze([
  {
    term: 'Q2Q',
    category: 'acronyms',
    definition: 'Cue-to-Cue rehearsal running lighting and sound transitions without full dialogue.',
    status: 'active',
    source: 'manual',
  },
  {
    term: 'SR',
    category: 'acronyms',
    definition: 'Stage Right from the actor perspective facing the audience.',
    status: 'active',
    source: 'manual',
  },
  {
    term: 'Green Room',
    category: 'proper-nouns',
    definition: 'Backstage lounge where performers wait between entrances.',
    status: 'active',
    source: 'manual',
  },
  {
    term: 'Cue Sheet',
    category: 'conventions',
    definition: 'Ordered list of lighting, sound, and fly cues called during a performance.',
    status: 'active',
    source: 'manual',
  },
  {
    term: 'FOH',
    category: 'acronyms',
    definition: 'Front of House — audience seating, lobby, and main mixing booth.',
    status: 'tentative',
    source: 'slash_si',
  },
]);

export class DeskSyntacticIndexError extends Error {
  readonly code: string;
  constructor(message: string, code = 'si-refused') {
    super(message);
    this.name = 'DeskSyntacticIndexError';
    this.code = code;
  }
}

export function hasSecretLikeText(value: string): boolean {
  return typeof value === 'string' && value.length > 0 && containsSecret(value);
}

/** Check both the raw term and its case-folded normalized form so inputs like `SK-STAGECUES` never slip past validation (F1). */
export function hasTermSecretLikeText(value: string): boolean {
  if (typeof value !== 'string' || value.length === 0) return false;
  return containsSecret(value) || containsSecret(normalizeTerm(value));
}

export function hasTermControlChars(value: string): boolean {
  return hasControlCharacters(value);
}

export function utf8JsonBytes(value: unknown): number {
  return UTF8_ENCODER.encode(JSON.stringify(value)).byteLength;
}

export function fitsWorkspaceByteBudget(state: DeskState): boolean {
  return utf8JsonBytes(state) <= SI_WORKSPACE_MAX_BYTES;
}

export function isSiCategoryId(value: unknown): value is SiCategoryId {
  return typeof value === 'string' && CATEGORY_IDS.has(value as SiCategoryId);
}

export function isSyntacticIndexCommand(command: DeskCommand): command is SyntacticIndexCommand {
  return (
    command.type === 'set-si-draft' ||
    command.type === 'si-capture' ||
    command.type === 'si-load-sample' ||
    command.type === 'si-confirm' ||
    command.type === 'si-tune' ||
    command.type === 'si-remove' ||
    command.type === 'si-undo'
  );
}

const isRecord = (value: unknown): value is Record<string, unknown> =>
  value !== null && typeof value === 'object' && !Array.isArray(value);

const hasKeys = (value: Record<string, unknown>, required: readonly string[], optional: readonly string[] = []) =>
  required.every((key) => Object.hasOwn(value, key)) &&
  Object.keys(value).every((key) => required.includes(key) || optional.includes(key));

const isIsoTimestamp = (value: unknown): value is string => {
  if (typeof value !== 'string') return false;
  const parsed = Date.parse(value);
  return Number.isFinite(parsed) && new Date(parsed).toISOString() === value;
};

function validEntryObject(value: unknown, maxUpdatedAt: string): value is SiEntry {
  if (
    !isRecord(value) ||
    !hasKeys(value, [
      'term',
      'normalizedTerm',
      'category',
      'definition',
      'status',
      'source',
      'updatedAt',
      'updatedBy',
    ])
  ) {
    return false;
  }
  if (typeof value.term !== 'string' || typeof value.normalizedTerm !== 'string') return false;
  const trimmedTerm = value.term.trim();
  if (!trimmedTerm || trimmedTerm.length > MAX_TERM_CHARS || hasControlCharacters(value.term)) return false;
  if (containsSecret(value.term)) return false;
  let expectedNormalized: string;
  try {
    expectedNormalized = normalizeTerm(value.term);
  } catch {
    return false;
  }
  if (value.normalizedTerm !== expectedNormalized || containsSecret(expectedNormalized)) return false;
  if (!isSiCategoryId(value.category)) return false;
  if (typeof value.definition !== 'string') return false;
  const trimmedDef = value.definition.trim();
  if (!trimmedDef || trimmedDef.length > MAX_DEFINITION_CHARS || hasControlCharacters(value.definition)) {
    return false;
  }
  if (containsSecret(value.definition)) return false;
  if (typeof value.status !== 'string' || !STATUS_VALUES.has(value.status as SiStatus)) return false;
  if (typeof value.source !== 'string' || !SOURCE_VALUES.has(value.source as SiSource)) return false;
  if (value.updatedAt !== null && (!isIsoTimestamp(value.updatedAt) || value.updatedAt > maxUpdatedAt)) {
    return false;
  }
  if (
    typeof value.updatedBy !== 'string' ||
    !value.updatedBy.trim() ||
    value.updatedBy.length > 64 ||
    hasControlCharacters(value.updatedBy) ||
    containsSecret(value.updatedBy)
  ) {
    return false;
  }
  return true;
}

// Unicode NFC + toLowerCase() can expand certain characters up to 18x (e.g. U+FB2C expands 3x).
const MAX_NORMALIZED_TERM_CHARS = MAX_TERM_CHARS * 18;

function sameSiEntry(left: SiEntry | null, right: SiEntry | null): boolean {
  if (left === null || right === null) return left === right;
  return (
    left.term === right.term &&
    left.normalizedTerm === right.normalizedTerm &&
    left.category === right.category &&
    left.definition === right.definition &&
    left.status === right.status &&
    left.source === right.source &&
    left.updatedAt === right.updatedAt &&
    left.updatedBy === right.updatedBy
  );
}

function validLogRecord(value: unknown, maxUpdatedAt: string): value is SiLogRecord {
  if (
    !isRecord(value) ||
    !hasKeys(
      value,
      ['opId', 'kind', 'at', 'actor', 'actorId', 'affectedTerms', 'before', 'after', 'undoneBy'],
      ['targetOpId', 'beforeIndex', 'beforeTermsBefore', 'beforeTermsAfter'],
    )
  ) {
    return false;
  }
  if (
    typeof value.opId !== 'string' ||
    !value.opId.trim() ||
    value.opId.length > 120 ||
    hasControlCharacters(value.opId) ||
    containsSecret(value.opId)
  ) {
    return false;
  }
  if (typeof value.kind !== 'string' || !LOG_KINDS.has(value.kind as SiLogRecord['kind'])) return false;
  if (!isIsoTimestamp(value.at) || value.at > maxUpdatedAt) return false;
  if (value.actor !== 'person' && value.actor !== 'agent') return false;
  if (
    typeof value.actorId !== 'string' ||
    !value.actorId.trim() ||
    value.actorId.length > 64 ||
    hasControlCharacters(value.actorId) ||
    containsSecret(value.actorId)
  ) {
    return false;
  }
  if (value.actor === 'person' && value.actorId !== 'person') return false;
  if (value.actor === 'agent' && value.actorId.toLowerCase() === 'person') return false;
  if (value.targetOpId !== undefined) {
    if (
      typeof value.targetOpId !== 'string' ||
      !value.targetOpId.trim() ||
      value.targetOpId.length > 120 ||
      hasControlCharacters(value.targetOpId) ||
      containsSecret(value.targetOpId)
    ) {
      return false;
    }
  }
  if (!Array.isArray(value.affectedTerms) || value.affectedTerms.length < 1 || value.affectedTerms.length > 2) {
    return false;
  }
  for (const term of value.affectedTerms) {
    if (
      typeof term !== 'string' ||
      !term.trim() ||
      term.length > MAX_NORMALIZED_TERM_CHARS ||
      containsSecret(term)
    ) {
      return false;
    }
  }
  if (value.before !== null && !validEntryObject(value.before, maxUpdatedAt)) return false;
  if (value.after !== null && !validEntryObject(value.after, maxUpdatedAt)) return false;
  // Require valid before/after/targetOpId invariants and exact snapshot term matching (F4).
  if (value.kind === 'capture' && (value.before !== null || value.after === null)) return false;
  if (value.kind === 'tune' && (value.before === null || value.after === null)) return false;
  if (value.kind === 'remove' && (value.before === null || value.after !== null)) return false;
  if (
    value.kind === 'undo' &&
    (typeof value.targetOpId !== 'string' || (value.before === null && value.after === null))
  ) {
    return false;
  }
  const snapshotTerms: string[] = [];
  if (value.before !== null) snapshotTerms.push(value.before.normalizedTerm);
  if (value.after !== null && !snapshotTerms.includes(value.after.normalizedTerm)) {
    snapshotTerms.push(value.after.normalizedTerm);
  }
  if (
    value.affectedTerms.length !== snapshotTerms.length ||
    !snapshotTerms.every((term) => (value.affectedTerms as string[]).includes(term))
  ) {
    return false;
  }
  if (
    value.beforeIndex !== undefined &&
    (!Number.isSafeInteger(value.beforeIndex) || (value.beforeIndex as number) < 0)
  ) {
    return false;
  }
  for (const listKey of ['beforeTermsBefore', 'beforeTermsAfter'] as const) {
    const list = value[listKey];
    if (list !== undefined) {
      if (!Array.isArray(list) || list.length > MAX_ENTRIES) return false;
      for (const item of list) {
        if (
          typeof item !== 'string' ||
          !item.trim() ||
          item.length > MAX_NORMALIZED_TERM_CHARS ||
          containsSecret(item)
        ) {
          return false;
        }
      }
    }
  }
  if (value.undoneBy !== null) {
    if (
      typeof value.undoneBy !== 'string' ||
      !value.undoneBy.trim() ||
      value.undoneBy.length > 120 ||
      hasControlCharacters(value.undoneBy) ||
      containsSecret(value.undoneBy)
    ) {
      return false;
    }
  }
  return true;
}

function validDraftObject(value: unknown): value is SyntacticIndexDraft {
  if (!isRecord(value) || !hasKeys(value, ['term', 'category', 'definition'])) return false;
  if (typeof value.term !== 'string' || value.term.length > MAX_TERM_CHARS || hasControlCharacters(value.term)) {
    return false;
  }
  if (!isSiCategoryId(value.category)) return false;
  if (typeof value.definition !== 'string' || value.definition.length > MAX_DEFINITION_CHARS) return false;
  if (hasTermSecretLikeText(value.term) || containsSecret(value.definition)) return false;
  return true;
}

/** Strict validation for optional syntacticIndex and syntacticIndexDrafts fields on load. */
export function validateSyntacticIndexFields(
  input: Record<string, unknown>,
  sessionIds: Set<string>,
  stateUpdatedAt: string,
): boolean {
  if (Object.hasOwn(input, 'syntacticIndex')) {
    const si = input.syntacticIndex;
    if (!isRecord(si) || !hasKeys(si, ['schemaVersion', 'revision', 'lastUpdated', 'entries', 'log'])) {
      return false;
    }
    if (si.schemaVersion !== SCHEMA_VERSION) return false;
    if (!Number.isSafeInteger(si.revision) || (si.revision as number) < 0) return false;
    if (
      si.lastUpdated !== null &&
      (typeof si.lastUpdated !== 'string' ||
        !DATE_ONLY_RE.test(si.lastUpdated) ||
        si.lastUpdated > stateUpdatedAt.slice(0, 10))
    ) {
      return false;
    }
    if (!Array.isArray(si.entries) || si.entries.length > MAX_ENTRIES) return false;
    const seen = new Set<string>();
    for (const entry of si.entries) {
      if (!validEntryObject(entry, stateUpdatedAt)) return false;
      if (seen.has(entry.normalizedTerm)) return false;
      seen.add(entry.normalizedTerm);
    }
    if (!Array.isArray(si.log) || si.log.length > MAX_LOG_RECORDS) return false;
    const seenOps = new Map<string, { index: number; record: SiLogRecord }>();
    for (let index = 0; index < si.log.length; index += 1) {
      const record = si.log[index];
      if (!validLogRecord(record, stateUpdatedAt)) return false;
      if (seenOps.has(record.opId)) return false;
      seenOps.set(record.opId, { index, record });
    }
    // Cross-record undo integrity (F4): every undo must reverse an earlier non-undo record,
    // and every undoneBy pointer must point to a later undo targeting that exact record.
    for (let index = 0; index < si.log.length; index += 1) {
      const record = si.log[index] as SiLogRecord;
      if (record.kind === 'undo') {
        const target = record.targetOpId ? seenOps.get(record.targetOpId) : undefined;
        if (!target || target.index >= index || target.record.kind === 'undo') return false;
        if (target.record.undoneBy !== record.opId) return false;
        if (
          !sameSiEntry(record.before, target.record.after) ||
          !sameSiEntry(record.after, target.record.before)
        ) {
          return false;
        }
      }
      if (record.undoneBy !== null) {
        const undoing = seenOps.get(record.undoneBy);
        if (
          !undoing ||
          undoing.index <= index ||
          undoing.record.kind !== 'undo' ||
          undoing.record.targetOpId !== record.opId
        ) {
          return false;
        }
      }
    }
    try {
      renderSyntacticIndex(si as unknown as SyntacticIndexState);
    } catch {
      return false;
    }
  }
  if (Object.hasOwn(input, 'syntacticIndexDrafts')) {
    const drafts = input.syntacticIndexDrafts;
    if (!isRecord(drafts)) return false;
    for (const [scope, draft] of Object.entries(drafts)) {
      if (scope !== SI_CONTINUITY_SCOPE && !sessionIds.has(scope)) return false;
      if (!validDraftObject(draft)) return false;
    }
  }
  return true;
}

function translateEngineError(error: unknown, term?: string): DeskSyntacticIndexError {
  if (error instanceof DeskSyntacticIndexError) return error;
  const code = error instanceof SyntacticIndexError ? error.code : 'si-refused';
  if (code === 'secret-refused') {
    return new DeskSyntacticIndexError(SI_SECRET_REFUSAL_MESSAGE, 'secret-refused');
  }
  if (code === 'duplicate-term') {
    const label = term?.trim() || 'That term';
    return new DeskSyntacticIndexError(
      `"${label}" is already in your Syntactic Index. Use Tune on that entry to update it.`,
      'duplicate-term',
    );
  }
  if (code === 'undo-blocked') {
    return new DeskSyntacticIndexError(SI_UNDO_BLOCKED_MESSAGE, 'undo-blocked');
  }
  if (code === 'invalid-input') {
    return new DeskSyntacticIndexError(SI_INVALID_LENGTH_MESSAGE, 'invalid-input');
  }
  if (code === 'limit-exceeded') {
    return new DeskSyntacticIndexError(SI_WORKSPACE_SIZE_REFUSAL_MESSAGE, 'limit-exceeded');
  }
  if (code === 'revision-conflict') {
    return new DeskSyntacticIndexError(
      'The Syntactic Index changed before this edit ran. Review the current entry and try again.',
      'revision-conflict',
    );
  }
  if (code === 'not-found') {
    return new DeskSyntacticIndexError('That term is no longer in your Syntactic Index.', 'not-found');
  }
  const message =
    error instanceof Error && error.message.trim()
      ? error.message
      : 'That Syntactic Index change could not be applied.';
  return new DeskSyntacticIndexError(message, code);
}

function ensureState(state: DeskState, now: string): SyntacticIndexState {
  return state.syntacticIndex ? structuredClone(state.syntacticIndex) : emptyState({ lastUpdated: now.slice(0, 10) });
}

function clearDraftScope(state: DeskState, scope?: string): void {
  if (!scope || !state.syntacticIndexDrafts || !Object.hasOwn(state.syntacticIndexDrafts, scope)) return;
  delete state.syntacticIndexDrafts[scope];
  if (Object.keys(state.syntacticIndexDrafts).length === 0) {
    delete state.syntacticIndexDrafts;
  }
}

/** Mutates an already-cloned DeskState in place; enforces secret and 1 MiB workspace size limits. */
export function mutateSyntacticIndex(
  state: DeskState,
  command: SyntacticIndexCommand,
  now: string,
  id: () => string,
): { changed: boolean; summary?: string } {
  if (command.type === 'set-si-draft') {
    const scope = command.scope;
    const validScope =
      scope === SI_CONTINUITY_SCOPE || state.sessions.some((session) => session.id === scope);
    if (!validScope) {
      throw new DeskSyntacticIndexError('That conversation no longer exists. Your draft was not saved.', 'invalid-scope');
    }
    if (command.draft === null) {
      if (!state.syntacticIndexDrafts || !Object.hasOwn(state.syntacticIndexDrafts, scope)) {
        return { changed: false };
      }
      clearDraftScope(state, scope);
      return { changed: true };
    }
    const draft: SyntacticIndexDraft = {
      term: command.draft.term,
      category: command.draft.category,
      definition: command.draft.definition,
    };
    if (hasTermSecretLikeText(draft.term) || hasSecretLikeText(draft.definition)) {
      throw new DeskSyntacticIndexError(SI_SECRET_REFUSAL_MESSAGE, 'secret-refused');
    }
    if (
      !isSiCategoryId(draft.category) ||
      draft.term.length > MAX_TERM_CHARS ||
      hasTermControlChars(draft.term) ||
      draft.definition.length > MAX_DEFINITION_CHARS
    ) {
      throw new DeskSyntacticIndexError(SI_INVALID_LENGTH_MESSAGE, 'invalid-input');
    }
    const previous = state.syntacticIndexDrafts?.[scope];
    if (
      previous &&
      previous.term === draft.term &&
      previous.category === draft.category &&
      previous.definition === draft.definition
    ) {
      return { changed: false };
    }
    if (!draft.term && !draft.definition && draft.category === 'acronyms') {
      if (!previous) return { changed: false };
      clearDraftScope(state, scope);
      return { changed: true };
    }
    (state.syntacticIndexDrafts ??= {})[scope] = draft;
    return { changed: true };
  }

  const current = ensureState(state, now);

  if (command.type === 'si-load-sample') {
    if (current.entries.length > 0) return { changed: false };
    let nextSi = current;
    try {
      for (const seed of SAMPLE_GLOSSARY_SEEDS) {
        // Plan Rule 5: every human-clicked Desk write records actor "person" and actorId "person".
        const applied = applyOperation(nextSi, {
          kind: 'capture',
          opId: id(),
          now,
          actor: 'person',
          actorId: 'person',
          term: seed.term,
          category: seed.category,
          definition: seed.definition,
          status: seed.status,
          source: seed.source,
        });
        nextSi = applied.state;
      }
    } catch (error) {
      throw translateEngineError(error);
    }
    state.syntacticIndex = nextSi;
    return { changed: true, summary: 'Loaded invented sample Syntactic Index glossary.' };
  }

  if (command.type === 'si-capture') {
    if (hasTermSecretLikeText(command.term) || hasSecretLikeText(command.definition)) {
      throw new DeskSyntacticIndexError(SI_SECRET_REFUSAL_MESSAGE, 'secret-refused');
    }
    try {
      const applied = applyOperation(current, {
        kind: 'capture',
        opId: id(),
        now,
        actor: 'person',
        actorId: 'person',
        term: command.term,
        category: command.category,
        definition: command.definition,
        status: 'active',
        source: command.source ?? 'manual',
      });
      state.syntacticIndex = applied.state;
      clearDraftScope(state, command.scope);
      return { changed: true, summary: `Saved Syntactic Index term "${applied.receipt.term ?? command.term.trim()}".` };
    } catch (error) {
      throw translateEngineError(error, command.term);
    }
  }

  if (command.type === 'si-confirm') {
    try {
      const applied = applyOperation(current, {
        kind: 'tune',
        opId: id(),
        now,
        actor: 'person',
        actorId: 'person',
        expectedRevision: command.expectedRevision,
        term: command.term,
        status: 'active',
      });
      state.syntacticIndex = applied.state;
      return { changed: true, summary: `Confirmed Syntactic Index term "${command.term}".` };
    } catch (error) {
      throw translateEngineError(error, command.term);
    }
  }

  if (command.type === 'si-tune') {
    if (
      (command.newTerm !== undefined && hasTermSecretLikeText(command.newTerm)) ||
      (command.definition !== undefined && hasSecretLikeText(command.definition))
    ) {
      throw new DeskSyntacticIndexError(SI_SECRET_REFUSAL_MESSAGE, 'secret-refused');
    }
    try {
      const applied = applyOperation(current, {
        kind: 'tune',
        opId: id(),
        now,
        actor: 'person',
        actorId: 'person',
        expectedRevision: command.expectedRevision,
        term: command.term,
        ...(command.newTerm !== undefined ? { newTerm: command.newTerm } : {}),
        ...(command.category !== undefined ? { category: command.category } : {}),
        ...(command.definition !== undefined ? { definition: command.definition } : {}),
        ...(command.status !== undefined ? { status: command.status } : {}),
      });
      state.syntacticIndex = applied.state;
      return { changed: true, summary: `Updated Syntactic Index term "${applied.receipt.term ?? command.term}".` };
    } catch (error) {
      throw translateEngineError(error, command.newTerm ?? command.term);
    }
  }

  if (command.type === 'si-remove') {
    try {
      const applied = applyOperation(current, {
        kind: 'remove',
        opId: id(),
        now,
        actor: 'person',
        actorId: 'person',
        expectedRevision: command.expectedRevision,
        term: command.term,
      });
      state.syntacticIndex = applied.state;
      return { changed: true, summary: `Removed Syntactic Index term "${command.term}".` };
    } catch (error) {
      throw translateEngineError(error, command.term);
    }
  }

  if (command.type === 'si-undo') {
    try {
      const applied = applyOperation(current, {
        kind: 'undo',
        opId: id(),
        now,
        actor: 'person',
        actorId: 'person',
        expectedRevision: command.expectedRevision,
        targetOpId: command.opId,
      });
      state.syntacticIndex = applied.state;
      return { changed: true, summary: 'Undid Syntactic Index change.' };
    } catch (error) {
      throw translateEngineError(error);
    }
  }

  return { changed: false };
}

/** Check whether a log record can currently be undone without being blocked by a newer edit. */
export function canUndoLogEntry(state: SyntacticIndexState | undefined, opId: string): boolean {
  if (!state) return false;
  const index = state.log.findIndex((record) => record.opId === opId);
  if (index === -1) return false;
  const target = state.log[index];
  if (target.kind === 'undo' || target.undoneBy) return false;
  const touched = new Set(target.affectedTerms);
  for (let i = index + 1; i < state.log.length; i += 1) {
    const later = state.log[i];
    if (later.kind === 'undo' || later.undoneBy) continue;
    if (later.affectedTerms.some((term) => touched.has(term))) return false;
  }
  return true;
}

export function latestUndoableOpForTerm(
  state: SyntacticIndexState | undefined,
  normalizedTerm: string,
): SiLogRecord | null {
  if (!state) return null;
  for (let i = state.log.length - 1; i >= 0; i -= 1) {
    const record = state.log[i];
    if (record.kind === 'undo' || record.undoneBy) continue;
    if (record.affectedTerms.includes(normalizedTerm)) {
      return canUndoLogEntry(state, record.opId) ? record : null;
    }
  }
  return null;
}

export function latestUndoableRemove(state: SyntacticIndexState | undefined): SiLogRecord | null {
  if (!state) return null;
  for (let i = state.log.length - 1; i >= 0; i -= 1) {
    const record = state.log[i];
    if (record.kind !== 'remove' || record.undoneBy) continue;
    if (canUndoLogEntry(state, record.opId)) return record;
  }
  return null;
}

/** Filter and rank entries using the shared engine's lookupTerm plus definition substring matching. */
export function filterSyntacticIndexEntries(
  state: SyntacticIndexState | undefined,
  query: string,
  category: SiCategoryId | 'all',
): SiEntry[] {
  const entries = state?.entries ?? [];
  const inCategory =
    category === 'all' ? entries : entries.filter((entry) => entry.category === category);
  const trimmed = query.trim();
  if (!trimmed || !state) return inCategory;

  const allowed = new Set(inCategory.map((entry) => entry.normalizedTerm));
  const lookedUp = lookupTerm(state, trimmed, { limit: 50, includeTentative: true });
  const ranked: SiEntry[] = [];
  const seen = new Set<string>();
  for (const match of lookedUp.matches) {
    if (allowed.has(match.normalizedTerm) && !seen.has(match.normalizedTerm)) {
      ranked.push(match);
      seen.add(match.normalizedTerm);
    }
  }
  const needle = normalizeTerm(trimmed);
  for (const entry of inCategory) {
    if (seen.has(entry.normalizedTerm)) continue;
    const defNormalized = normalizeTerm(entry.definition);
    if (defNormalized.includes(needle) || entry.normalizedTerm.includes(needle)) {
      ranked.push(entry);
      seen.add(entry.normalizedTerm);
    }
  }
  return ranked;
}

export function renderDeskSyntacticIndexMarkdown(state: SyntacticIndexState | undefined): string {
  const effective = state ?? emptyState({ lastUpdated: null });
  return renderSyntacticIndex(effective);
}
