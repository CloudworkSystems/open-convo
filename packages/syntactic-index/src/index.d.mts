export type SiCategoryId =
  | 'acronyms'
  | 'proper-nouns'
  | 'agents'
  | 'components'
  | 'file-paths'
  | 'conventions';

export type SiStatus = 'active' | 'tentative';

export type SiSource =
  | 'first_use_flag'
  | 'explicit_index'
  | 'slash_si'
  | 'clarity_preferred_term'
  | 'manual';

export interface SiCategory {
  readonly id: SiCategoryId;
  readonly heading: string;
}

export interface SiEntry {
  term: string;
  normalizedTerm: string;
  category: SiCategoryId;
  definition: string;
  status: SiStatus;
  source: SiSource;
  updatedAt: string | null;
  updatedBy: string;
}

export interface SiLogRecord {
  opId: string;
  kind: 'capture' | 'tune' | 'remove' | 'undo';
  at: string;
  actor: 'person' | 'agent';
  actorId: string;
  targetOpId?: string;
  affectedTerms: string[];
  before: SiEntry | null;
  after: SiEntry | null;
  beforeIndex?: number;
  beforeTermsBefore?: string[];
  beforeTermsAfter?: string[];
  undoneBy: string | null;
}

export interface SyntacticIndexState {
  schemaVersion: 1;
  revision: number;
  lastUpdated: string | null;
  entries: SiEntry[];
  log: SiLogRecord[];
}

export interface SiLookupResult {
  status: 'found' | 'not_found';
  exact: SiEntry | null;
  matches: SiEntry[];
}

export interface SiDetectedCandidate {
  kind: 'explicit_index' | 'first_use_flag';
  term: string;
  definition: string;
  rawSpan: string;
}

export interface SiOperationReceipt {
  opId: string;
  kind: 'capture' | 'tune' | 'remove' | 'undo';
  revision: number;
  term?: string;
  status?: SiStatus;
  targetOpId?: string;
}

export interface SiOperationResult {
  state: SyntacticIndexState;
  markdown: string;
  receipt: SiOperationReceipt;
}

export type SiOperation =
  | {
      kind: 'capture';
      opId: string;
      now: string;
      actor: 'person' | 'agent';
      actorId: string;
      term: string;
      definition: string;
      category: SiCategoryId;
      status: SiStatus;
      source: SiSource;
      evidenceText?: string;
    }
  | {
      kind: 'tune';
      opId: string;
      now: string;
      actor: 'person' | 'agent';
      actorId: string;
      expectedRevision: number;
      term: string;
      newTerm?: string;
      definition?: string;
      category?: SiCategoryId;
      status?: SiStatus;
    }
  | {
      kind: 'remove';
      opId: string;
      now: string;
      actor: 'person' | 'agent';
      actorId: string;
      expectedRevision: number;
      term: string;
    }
  | {
      kind: 'undo';
      opId: string;
      now: string;
      actor: 'person' | 'agent';
      actorId: string;
      expectedRevision: number;
      targetOpId: string;
    };

export const SCHEMA_VERSION: 1;
export const MAX_TERM_CHARS: number;
export const MAX_DEFINITION_CHARS: number;
export const MAX_ENTRIES: number;
export const MAX_FILE_BYTES: number;
export const DEFAULT_LOOKUP_LIMIT: number;
export const MAX_LOOKUP_LIMIT: number;
export const DEFAULT_DIGEST_MAX_CHARS: number;
export const MIN_DIGEST_MAX_CHARS: number;
export const MAX_DIGEST_MAX_CHARS: number;
export const TENTATIVE_PREFIX: string;
export const DIGEST_HEADER: string;
export const SECRET_REFUSAL: string;
export const CATEGORIES: readonly SiCategory[];

export class SyntacticIndexError extends Error {
  readonly code: string;
  constructor(message: string, code?: string);
}

export function normalizeTerm(term: string): string;
export function hasControlCharacters(text: string): boolean;
export function containsSecret(text: string): boolean;
export function emptyState(options?: { lastUpdated?: string | null }): SyntacticIndexState;
export function parseSyntacticIndex(markdown: string): { state: SyntacticIndexState };
export function renderSyntacticIndex(
  state: SyntacticIndexState,
  options?: { sort?: 'alpha' | 'preserve' },
): string;
export function lookupTerm(
  state: SyntacticIndexState,
  query: string,
  options?: { limit?: number; includeTentative?: boolean },
): SiLookupResult;
export function detectFirstUseFlags(text: string): SiDetectedCandidate[];
export function applyOperation(
  state: SyntacticIndexState,
  operation: SiOperation,
): SiOperationResult;
export function buildStartupDigest(
  state: SyntacticIndexState,
  options?: { maxChars?: number; includeTentative?: boolean },
): string;
export interface ClarityPreferenceRecord {
  schema_version: 'open-convo.communication-preference.v1';
  status: 'active';
  preference: {
    active: true;
    category: 'terminology';
    preferred_wording: string;
    trigger: string;
  };
  approval: {
    direct_user_action: true;
  };
}

export function fromClarityPreferredTerm(
  preferenceRecord: ClarityPreferenceRecord,
  options?: { category?: SiCategoryId; definition?: string },
): {
  kind: 'capture';
  term: string;
  definition: string;
  category: SiCategoryId;
  status: 'active';
  source: 'clarity_preferred_term';
};
