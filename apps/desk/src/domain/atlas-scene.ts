import type { DeskState } from './types';
import { withSideChatsNested } from './side-chat';
import { normalizeStatusEdgeTurn, type StatusEdgeTurn } from './canvas-scene';

export type AtlasNodeKind =
  | 'wiki-note'
  | 'wiki-folder'
  | 'missing-target'
  | 'domain'
  | 'session'
  | 'room'
  | 'plan'
  | 'task'
  | 'work'
  | 'synthesis-thread'
  | 'artifact'
  | 'repo';

export type AtlasHealthFlag =
  | 'orphan'
  | 'duplicate'
  | 'too-long'
  | 'conflict'
  | 'missing-target';

export type AtlasEdgeKind =
  | 'wiki-link'
  | 'markdown-link'
  | 'broken-link'
  | 'belongs-to'
  | 'side-chat-of'
  | 'status-edge'
  | 'proposed-edge'
  | 'confirmed-edge'
  | 'synthesizes';

export interface AtlasRepairHint {
  repairable: boolean;
  candidatePaths: readonly string[];
  reason?: string;
}

export interface AtlasSceneNode {
  id: string;
  recordId: string;
  kind: AtlasNodeKind;
  label: string;
  about?: string;
  path?: string;
  spaceId?: string;
  healthFlags: readonly AtlasHealthFlag[];
  degree: { in: number; out: number };
  /** Deterministic starting point; WebGL renderers require finite x/y for every node. */
  initialPosition: { x: number; y: number };
}

export interface AtlasSceneEdge {
  id: string;
  source: string;
  target: string;
  kind: AtlasEdgeKind;
  status: 'confirmed' | 'proposed' | 'broken';
  turnState?: StatusEdgeTurn;
  detail?: string;
  repairHint?: AtlasRepairHint;
}

export interface AtlasHealthSummary {
  notes: number;
  folders: number;
  brokenLinks: number;
  orphans: number;
  duplicates: number;
  tooLong: number;
  conflicts: number;
}

export interface AtlasScene {
  schemaVersion: 1;
  nodes: readonly AtlasSceneNode[];
  edges: readonly AtlasSceneEdge[];
  healthSummary: AtlasHealthSummary;
  warnings: readonly string[];
}

/** Matches packages/atlas-index extractAtlasGraph(notes, options) output. */
export interface AtlasIndexGraphNodeInput {
  path: string;
  folder: string;
  about: string;
  isIndex: boolean;
  isMap: boolean;
  lines: number;
}

export interface AtlasIndexGraphEdgeInput {
  source: string;
  target: string | null;
  kind: 'markdown-link' | 'wiki-link';
  resolved: boolean;
  detail: string;
}

export interface AtlasIndexHealthInput {
  kind: 'broken-link' | 'orphan' | 'duplicate' | 'too-long' | 'conflict';
  path: string;
  detail: string;
}

export interface AtlasIndexGraphInput {
  nodes: readonly AtlasIndexGraphNodeInput[];
  edges: readonly AtlasIndexGraphEdgeInput[];
  health: readonly AtlasIndexHealthInput[];
  counts: {
    notes: number;
    folders: number;
    'broken-link': number;
    orphan: number;
    duplicate: number;
    'too-long': number;
    conflict: number;
  };
}

/** Matches packages/atlas-links planRepairs(notes, snapshot) output. */
export interface AtlasLinkRepairPlanInput {
  repairs?: readonly {
    path: string;
    line: number;
    from: string;
    to: string;
    /** Canonical wiki-relative destination note path (present as `dest` on planRepairs() results). */
    dest?: string;
    detail?: string;
  }[];
  needsYou?: readonly {
    path: string;
    line: number;
    link: string;
    candidates: readonly string[];
    reason: string;
    detail?: string;
  }[];
}

export interface AtlasStatusEdgeInput {
  source: string;
  target: string;
  turnState: string;
  detail?: string;
}

export interface AtlasProposedEdgeInput {
  source: string;
  target: string;
  detail?: string;
}

export interface AtlasSceneInput {
  wiki?: AtlasIndexGraphInput | null;
  repairs?: AtlasLinkRepairPlanInput | null;
  deskState?: DeskState | null;
  spaceByNodeId?: Readonly<Record<string, string>>;
  statusEdges?: readonly AtlasStatusEdgeInput[];
  proposedEdges?: readonly AtlasProposedEdgeInput[];
  /** Generated MAP.md and INDEX.md files stay hidden by default so content links stand out. */
  includeGeneratedNavigation?: boolean;
}

export const CROSS_SPACE_EDGE_WARNING =
  'These two items live in different spaces. Connecting them here will not share memories across spaces.';

const RESERVED_IDS = new Set(['__proto__', 'prototype', 'constructor']);
const CONTROL = /[\u0000-\u001F\u007F-\u009F\u2028\u2029]/;
const GOLDEN_ANGLE = Math.PI * (3 - Math.sqrt(5));
const HEALTH_ORDER: readonly AtlasHealthFlag[] = [
  'missing-target', 'orphan', 'duplicate', 'too-long', 'conflict',
];

const compareText = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0);

function validRecordId(value: string): boolean {
  return typeof value === 'string' && value.length > 0 && value.length <= 4096
    && !CONTROL.test(value) && !RESERVED_IDS.has(value);
}

/** Deterministic 64-bit hex digest for stable synthetic missing-target IDs. */
function stableHash(text: string): string {
  let h1 = 0x811c9dc5;
  let h2 = 0x9e3779b9;
  for (let i = 0; i < text.length; i += 1) {
    const code = text.charCodeAt(i);
    h1 ^= code;
    h1 = Math.imul(h1, 0x01000193);
    h2 = Math.imul(h2 ^ code, 0x85ebca6b);
    h2 ^= h2 >>> 13;
  }
  return `${(h1 >>> 0).toString(16).padStart(8, '0')}${(h2 >>> 0).toString(16).padStart(8, '0')}`;
}

function ownSpace(map: Readonly<Record<string, string>> | undefined, id: string): string | undefined {
  if (!map || !Object.hasOwn(map, id)) return undefined;
  const value = map[id];
  return typeof value === 'string' && value.trim() && !CONTROL.test(value) ? value.trim() : undefined;
}

function parseDuplicatePaths(entry: AtlasIndexHealthInput, knownPaths: readonly string[]): string[] {
  const prefix = entry.detail.startsWith('Same text: ')
    ? 'Same text: '
    : entry.detail.startsWith('Same about line: ')
      ? 'Same about line: '
      : '';
  if (!prefix) return [entry.path];
  const remainder = entry.detail.slice(prefix.length);
  if (knownPaths.length > 0) {
    // Match known paths greedily so filenames containing ", " (for example "Tea, Coffee.md") stay intact.
    const candidates = [...knownPaths].sort((a, b) => b.length - a.length || compareText(a, b));
    const matched: string[] = [];
    let pos = 0;
    let ok = true;
    while (pos < remainder.length) {
      const hit = candidates.find(
        (candidate) =>
          remainder.startsWith(candidate, pos)
          && (pos + candidate.length === remainder.length || remainder.startsWith(', ', pos + candidate.length)),
      );
      if (!hit) {
        ok = false;
        break;
      }
      matched.push(hit);
      pos += hit.length;
      if (remainder.startsWith(', ', pos)) pos += 2;
    }
    if (ok && matched.length > 0) return matched;
  }
  return remainder.split(', ').filter(Boolean);
}

function noteLabel(notePath: string): string {
  const slash = notePath.lastIndexOf('/');
  const base = slash < 0 ? notePath : notePath.slice(slash + 1);
  return base.endsWith('.md') ? base.slice(0, -3) : base;
}

/** Deterministic phyllotaxis spiral coordinates with finite non-overlapping spacing. */
function seedPosition(index: number): { x: number; y: number } {
  const radius = 14 * Math.sqrt(index + 1);
  const angle = index * GOLDEN_ANGLE;
  return {
    x: Math.round(Math.cos(angle) * radius * 1000) / 1000,
    y: Math.round(Math.sin(angle) * radius * 1000) / 1000,
  };
}

function extractNeedsYouDetail(link: string): string | null {
  const trimmed = link.trim();
  const wikiMatch = /^\[\[([^\[\]|#]+?)(?:#[^\[\]|]*)?(?:\|[^\[\]]*)?\]\]$/.exec(trimmed);
  if (wikiMatch) return `[[${wikiMatch[1].trim()}]]`;
  if (trimmed.startsWith('[') && trimmed.endsWith(')')) {
    const split = trimmed.lastIndexOf('](');
    if (split > 0) {
      let inner = trimmed.slice(split + 2, -1).trim();
      if (inner.startsWith('<') && inner.endsWith('>')) {
        inner = inner.slice(1, -1).trim();
      } else {
        const space = inner.search(/[ \t]/);
        if (space >= 0) inner = inner.slice(0, space);
      }
      if (inner) return inner;
    }
  }
  return null;
}

function parentDir(notePath: string): string {
  const slash = notePath.lastIndexOf('/');
  return slash < 0 ? '' : notePath.slice(0, slash);
}

/** Resolve a source-relative markdown link destination into a canonical wiki-relative path. */
function resolveMarkdownTargetPath(sourcePath: string, rawDest: string): string | null {
  let dest = rawDest.trim();
  if (dest.startsWith('<') && dest.endsWith('>')) dest = dest.slice(1, -1).trim();
  const cut = dest.search(/[?#]/);
  if (cut >= 0) dest = dest.slice(0, cut);
  if (!dest || dest.startsWith('/') || dest.includes('\\') || /^[A-Za-z][A-Za-z0-9+.-]*:/.test(dest)) return null;
  const parts = parentDir(sourcePath) ? parentDir(sourcePath).split('/') : [];
  for (const segment of dest.split('/')) {
    if (!segment || segment === '.') continue;
    if (segment === '..') {
      if (parts.length === 0) return null;
      parts.pop();
      continue;
    }
    let decoded: string;
    try {
      decoded = decodeURIComponent(segment);
    } catch {
      return null;
    }
    if (!decoded || decoded === '.' || decoded === '..' || CONTROL.test(decoded)
      || decoded.includes('/') || decoded.includes('\\')) return null;
    parts.push(decoded);
  }
  return parts.length > 0 ? parts.join('/') : null;
}

/** Canonical identity and label for an unresolved target, separating source-relative markdown links from global wiki links. */
function unresolvedTargetIdentity(edge: AtlasIndexGraphEdgeInput): { canonicalKey: string; label: string } {
  const cleanDetail = edge.detail.trim() || 'missing-target';
  if (edge.kind === 'wiki-link') {
    return {
      canonicalKey: `wiki:${cleanDetail.normalize('NFC')}`,
      label: cleanDetail,
    };
  }
  const resolved = resolveMarkdownTargetPath(edge.source, cleanDetail);
  if (resolved) {
    return {
      canonicalKey: `md:${resolved.normalize('NFC')}`,
      label: resolved,
    };
  }
  return {
    canonicalKey: `md-raw:${parentDir(edge.source).normalize('NFC')}\0${cleanDetail.normalize('NFC')}`,
    label: cleanDetail,
  };
}

function resolveRepairCandidatePath(
  item: NonNullable<AtlasLinkRepairPlanInput['repairs']>[number],
  knownPaths: readonly string[],
): string {
  if (typeof item.dest === 'string' && item.dest.trim()) {
    return item.dest.trim();
  }
  const to = item.to.trim();
  const stripped = to.replace(/[?#].*$/, '');
  if (stripped.toLowerCase().endsWith('.md')) {
    return resolveMarkdownTargetPath(item.path, to) ?? stripped;
  }
  const withExt = `${to}.md`;
  const nfcWithExt = withExt.normalize('NFC');
  const exact = knownPaths.find((candidate) => candidate.normalize('NFC') === nfcWithExt);
  if (exact) return exact;
  const basenameMatches = knownPaths.filter((candidate) => {
    const slash = candidate.lastIndexOf('/');
    const base = slash < 0 ? candidate : candidate.slice(slash + 1);
    return base.normalize('NFC').toLowerCase() === nfcWithExt.toLowerCase();
  });
  if (basenameMatches.length === 1) return basenameMatches[0];
  return withExt;
}

function buildRepairLookup(
  repairs: AtlasLinkRepairPlanInput | null | undefined,
  knownPaths: readonly string[],
): Map<string, AtlasRepairHint> {
  const map = new Map<string, AtlasRepairHint>();
  if (!repairs) return map;
  const setIfMissing = (notePath: string, detail: string | undefined | null, hint: AtlasRepairHint) => {
    if (!detail) return;
    const key = `${notePath}\0${detail}`;
    if (!map.has(key)) map.set(key, hint);
  };
  for (const item of repairs.repairs ?? []) {
    const resolvedDest = resolveRepairCandidatePath(item, knownPaths);
    const hint: AtlasRepairHint = { repairable: true, candidatePaths: Object.freeze([resolvedDest]) };
    const from = item.from.trim();
    setIfMissing(item.path, item.detail, hint);
    setIfMissing(item.path, from, hint);
    if (from.startsWith('<') && from.endsWith('>')) {
      setIfMissing(item.path, from.slice(1, -1).trim(), hint);
    }
    if (!from.startsWith('[[')) {
      setIfMissing(item.path, `[[${from}]]`, hint);
    }
  }
  for (const item of repairs.needsYou ?? []) {
    const hint: AtlasRepairHint = {
      repairable: false,
      candidatePaths: Object.freeze([...item.candidates].sort(compareText)),
      reason: item.reason,
    };
    setIfMissing(item.path, item.detail, hint);
    setIfMissing(item.path, item.link, hint);
    setIfMissing(item.path, extractNeedsYouDetail(item.link), hint);
  }
  return map;
}

/**
 * Pure neutral Atlas scene builder over packages/atlas-index, packages/atlas-links,
 * and Desk records. Always deterministic, never mutates inputs, and always emits
 * finite starting coordinates for every node (including synthetic missing-target ghosts).
 */
export function buildAtlasScene(input: AtlasSceneInput = {}): AtlasScene {
  const warnings: string[] = [];
  const rawNodes = new Map<string, {
    id: string;
    recordId: string;
    kind: AtlasNodeKind;
    label: string;
    about?: string;
    path?: string;
    spaceId?: string;
    flags: Set<AtlasHealthFlag>;
  }>();
  const edgeMap = new Map<string, AtlasSceneEdge>();

  const ensureNode = (node: {
    id: string;
    recordId: string;
    kind: AtlasNodeKind;
    label: string;
    about?: string;
    path?: string;
    flags?: AtlasHealthFlag[];
  }): boolean => {
    if (!validRecordId(node.recordId) || !validRecordId(node.id)) {
      warnings.push('Skipped an Atlas item with an unsupported identifier.');
      return false;
    }
    const existing = rawNodes.get(node.id);
    if (existing) {
      for (const flag of node.flags ?? []) existing.flags.add(flag);
      return true;
    }
    rawNodes.set(node.id, {
      id: node.id,
      recordId: node.recordId,
      kind: node.kind,
      label: node.label,
      ...(node.about !== undefined ? { about: node.about } : {}),
      ...(node.path !== undefined ? { path: node.path } : {}),
      ...(ownSpace(input.spaceByNodeId, node.id) ? { spaceId: ownSpace(input.spaceByNodeId, node.id) } : {}),
      flags: new Set(node.flags ?? []),
    });
    return true;
  };

  const addEdge = (edge: Omit<AtlasSceneEdge, 'id'>) => {
    if (!rawNodes.has(edge.source) || !rawNodes.has(edge.target)) {
      warnings.push('Skipped an Atlas link whose start or end item is not present.');
      return;
    }
    const suffix = edge.detail ? `:${stableHash(edge.detail)}` : '';
    const id = `${edge.source}->${edge.target}:${edge.kind}${suffix}`;
    if (edgeMap.has(id)) return;
    edgeMap.set(id, { id, ...edge });
  };

  const wiki = input.wiki;
  const knownWikiPaths = wiki ? wiki.nodes.map((note) => note.path) : [];
  const repairLookup = buildRepairLookup(input.repairs, knownWikiPaths);
  const includeNav = input.includeGeneratedNavigation === true;

  if (wiki) {
    const flagsByPath = new Map<string, Set<AtlasHealthFlag>>();
    const addFlag = (notePath: string, flag: AtlasHealthFlag) => {
      let set = flagsByPath.get(notePath);
      if (!set) {
        set = new Set();
        flagsByPath.set(notePath, set);
      }
      set.add(flag);
    };
    for (const entry of wiki.health) {
      if (entry.kind === 'orphan') addFlag(entry.path, 'orphan');
      else if (entry.kind === 'too-long') addFlag(entry.path, 'too-long');
      else if (entry.kind === 'conflict') addFlag(entry.path, 'conflict');
      else if (entry.kind === 'duplicate') {
        for (const p of parseDuplicatePaths(entry, knownWikiPaths)) addFlag(p, 'duplicate');
      }
    }

    const sortedWikiNodes = [...wiki.nodes].sort((a, b) => compareText(a.path, b.path));
    const includedPaths = new Set<string>();
    for (const note of sortedWikiNodes) {
      const isConflict = flagsByPath.get(note.path)?.has('conflict') === true;
      const isGeneratedNav = note.isMap || (note.isIndex && !isConflict);
      if (isGeneratedNav && !includeNav) continue;
      if (!validRecordId(note.path)) {
        warnings.push('Skipped a wiki note with an unsupported path.');
        continue;
      }
      const id = `wiki-note:${note.path.normalize('NFC')}`;
      if (ensureNode({
        id,
        recordId: note.path,
        kind: 'wiki-note',
        label: noteLabel(note.path),
        about: note.about,
        path: note.path,
        flags: [...(flagsByPath.get(note.path) ?? [])],
      })) {
        includedPaths.add(note.path);
      }
    }

    const sortedWikiEdges = [...wiki.edges].sort(
      (a, b) => compareText(a.source, b.source)
        || compareText(a.target ?? '', b.target ?? '')
        || compareText(a.kind, b.kind)
        || compareText(a.detail, b.detail),
    );
    for (const edge of sortedWikiEdges) {
      if (!includedPaths.has(edge.source)) continue;
      const sourceId = `wiki-note:${edge.source.normalize('NFC')}`;
      if (edge.resolved && edge.target) {
        if (!includedPaths.has(edge.target)) continue;
        addEdge({
          source: sourceId,
          target: `wiki-note:${edge.target.normalize('NFC')}`,
          kind: edge.kind,
          status: 'confirmed',
          detail: edge.detail,
        });
      } else {
        const { canonicalKey, label } = unresolvedTargetIdentity(edge);
        const ghostKey = stableHash(canonicalKey);
        const ghostId = `missing-target:${ghostKey}`;
        ensureNode({
          id: ghostId,
          recordId: ghostKey,
          kind: 'missing-target',
          label,
          flags: ['missing-target'],
        });
        const repairHint = repairLookup.get(`${edge.source}\0${edge.detail}`);
        addEdge({
          source: sourceId,
          target: ghostId,
          kind: 'broken-link',
          status: 'broken',
          detail: edge.detail,
          ...(repairHint ? { repairHint } : {}),
        });
      }
    }
  }

  const desk = input.deskState;
  if (desk) {
    for (const goal of [...desk.goals].sort((a, b) => compareText(a.id, b.id))) {
      ensureNode({
        id: `domain:${goal.id}`,
        recordId: goal.id,
        kind: 'domain',
        label: goal.title,
        ...(goal.purpose ? { about: goal.purpose } : {}),
      });
    }
    for (const goal of [...desk.goals].sort((a, b) => compareText(a.id, b.id))) {
      if (goal.parentId && rawNodes.has(`domain:${goal.parentId}`)) {
        addEdge({
          source: `domain:${goal.parentId}`,
          target: `domain:${goal.id}`,
          kind: 'belongs-to',
          status: 'confirmed',
        });
      }
    }
    const nested = withSideChatsNested(desk.sessions);
    for (const { session } of nested) {
      ensureNode({
        id: `session:${session.id}`,
        recordId: session.id,
        kind: 'session',
        label: session.title,
        ...(session.intent ? { about: session.intent } : {}),
      });
    }
    for (const { session, depth } of nested) {
      const sessionId = `session:${session.id}`;
      const parentSessionId = depth > 0 && session.sideOf ? `session:${session.sideOf.sessionId}` : null;
      if (parentSessionId && rawNodes.has(parentSessionId)) {
        addEdge({ source: parentSessionId, target: sessionId, kind: 'side-chat-of', status: 'confirmed' });
      } else if (session.goalId && rawNodes.has(`domain:${session.goalId}`)) {
        addEdge({ source: `domain:${session.goalId}`, target: sessionId, kind: 'belongs-to', status: 'confirmed' });
      }
    }
    for (const item of [...desk.workItems].sort((a, b) => compareText(a.id, b.id))) {
      const id = `work:${item.id}`;
      ensureNode({ id, recordId: item.id, kind: 'work', label: item.title, about: item.status });
      if (rawNodes.has(`domain:${item.goalId}`)) {
        addEdge({ source: `domain:${item.goalId}`, target: id, kind: 'belongs-to', status: 'confirmed' });
      }
    }
  }

  for (const statusEdge of input.statusEdges ?? []) {
    addEdge({
      source: statusEdge.source,
      target: statusEdge.target,
      kind: 'status-edge',
      status: 'confirmed',
      turnState: normalizeStatusEdgeTurn(statusEdge.turnState),
      ...(statusEdge.detail !== undefined ? { detail: statusEdge.detail } : {}),
    });
  }

  let warnedCrossSpace = false;
  for (const proposed of input.proposedEdges ?? []) {
    const sourceNode = rawNodes.get(proposed.source);
    const targetNode = rawNodes.get(proposed.target);
    if (!sourceNode || !targetNode) {
      warnings.push('Skipped a proposed Atlas link whose start or end item is not present.');
      continue;
    }
    if (sourceNode.spaceId && targetNode.spaceId && sourceNode.spaceId !== targetNode.spaceId && !warnedCrossSpace) {
      warnings.push(CROSS_SPACE_EDGE_WARNING);
      warnedCrossSpace = true;
    }
    addEdge({
      source: proposed.source,
      target: proposed.target,
      kind: 'proposed-edge',
      status: 'proposed',
      ...(proposed.detail !== undefined ? { detail: proposed.detail } : {}),
    });
  }

  const edges = [...edgeMap.values()].sort((a, b) => compareText(a.id, b.id));
  const degreeIn = new Map<string, number>();
  const degreeOut = new Map<string, number>();
  for (const edge of edges) {
    degreeOut.set(edge.source, (degreeOut.get(edge.source) ?? 0) + 1);
    degreeIn.set(edge.target, (degreeIn.get(edge.target) ?? 0) + 1);
  }

  const sortedNodes = [...rawNodes.values()].sort((a, b) => compareText(a.id, b.id));
  const nodes: AtlasSceneNode[] = sortedNodes.map((node, index) => ({
    id: node.id,
    recordId: node.recordId,
    kind: node.kind,
    label: node.label,
    ...(node.about !== undefined ? { about: node.about } : {}),
    ...(node.path !== undefined ? { path: node.path } : {}),
    ...(node.spaceId !== undefined ? { spaceId: node.spaceId } : {}),
    healthFlags: HEALTH_ORDER.filter((flag) => node.flags.has(flag)),
    degree: {
      in: degreeIn.get(node.id) ?? 0,
      out: degreeOut.get(node.id) ?? 0,
    },
    initialPosition: seedPosition(index),
  }));

  const healthSummary: AtlasHealthSummary = wiki
    ? {
        notes: wiki.counts.notes,
        folders: wiki.counts.folders,
        brokenLinks: wiki.counts['broken-link'],
        orphans: wiki.counts.orphan,
        duplicates: wiki.counts.duplicate,
        tooLong: wiki.counts['too-long'],
        conflicts: wiki.counts.conflict,
      }
    : {
        notes: 0,
        folders: 0,
        brokenLinks: 0,
        orphans: 0,
        duplicates: 0,
        tooLong: 0,
        conflicts: 0,
      };

  return { schemaVersion: 1, nodes, edges, healthSummary, warnings };
}
