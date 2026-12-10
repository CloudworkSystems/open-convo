import type { DeskState } from './types';
import { withSideChatsNested } from './side-chat';
import { emptyCanvasLayout, parseCanvasLayout, type CanvasLayoutRecord, type CanvasNodeLayout } from './canvas-layout';

export type CanvasNodeKind =
  | 'domain'
  | 'session'
  | 'work'
  | 'note'
  | 'next-step'
  | 'room'
  | 'plan'
  | 'task'
  | 'repo';

export type CanvasEdgeKind =
  | 'inside'
  | 'belongs-to'
  | 'side-chat-of'
  | 'depends-on'
  | 'produces'
  | 'status-edge'
  | 'proposed-link';

/** Exact 6 states from docs/plans/status-feed.md; computed in code, never by a model. */
export type StatusEdgeTurn =
  | 'blocked'
  | 'returned'
  | 'needs-you'
  | 'under-way'
  | 'checked'
  | 'unknown';

export type SceneActionId =
  | 'open-in-composer'
  | 'select-in-navigator'
  | 'rename'
  | 'show-in-atlas'
  | 'open-room'
  | 'open-pr'
  | 'propose-agent-action';

export interface SceneActionDescriptor {
  id: SceneActionId;
  label: string;
  available: boolean;
  disabledReason?: string;
  /** True for any action that spawns work, changes files, or leaves the device. */
  approvalRequired: boolean;
}

export interface CanvasSceneNode {
  id: string;
  recordId: string;
  kind: CanvasNodeKind;
  title: string;
  subtitle?: string;
  spaceId?: string;
  status?: string;
  icon?: string;
  geometry: CanvasNodeLayout;
  actions: readonly SceneActionDescriptor[];
}

export interface CanvasSceneEdge {
  id: string;
  source: string;
  target: string;
  kind: CanvasEdgeKind;
  provenance: 'recorded' | 'computed' | 'proposed';
  turnState?: StatusEdgeTurn;
  label?: string;
}

export interface CanvasScene {
  schemaVersion: 1;
  nodes: readonly CanvasSceneNode[];
  edges: readonly CanvasSceneEdge[];
  bounds: { width: number; height: number };
  warnings: readonly string[];
}

export interface CanvasExtraNodeInput {
  recordId: string;
  kind: Extract<CanvasNodeKind, 'room' | 'plan' | 'task' | 'repo'>;
  title: string;
  subtitle?: string;
  spaceId?: string;
  status?: string;
}

export interface CanvasStatusEdgeInput {
  source: string;
  target: string;
  turnState: string;
  label?: string;
}

export interface CanvasExtraEdgeInput {
  source: string;
  target: string;
  kind: Exclude<CanvasEdgeKind, 'status-edge'>;
  provenance: 'recorded' | 'computed' | 'proposed';
  label?: string;
}

export interface CanvasSceneSupplementaryInputs {
  extraNodes?: readonly CanvasExtraNodeInput[];
  statusEdges?: readonly CanvasStatusEdgeInput[];
  extraEdges?: readonly CanvasExtraEdgeInput[];
}

const VALID_KINDS = new Set<CanvasNodeKind>([
  'domain', 'session', 'work', 'note', 'next-step', 'room', 'plan', 'task', 'repo',
]);
const VALID_EXTRA_KINDS = new Set<CanvasExtraNodeInput['kind']>(['room', 'plan', 'task', 'repo']);
const VALID_EXTRA_EDGE_KINDS = new Set<CanvasExtraEdgeInput['kind']>([
  'inside', 'belongs-to', 'side-chat-of', 'depends-on', 'produces', 'proposed-link',
]);
const VALID_PROVENANCES = new Set<CanvasExtraEdgeInput['provenance']>(['recorded', 'computed', 'proposed']);
const VALID_TURNS = new Set<StatusEdgeTurn>([
  'blocked', 'returned', 'needs-you', 'under-way', 'checked', 'unknown',
]);
const RESERVED_IDS = new Set(['__proto__', 'prototype', 'constructor']);
const CONTROL = /[\u0000-\u001F\u007F-\u009F\u2028\u2029]/;
const PLANNED_REASON = 'Planned · not connected';

/** Validate a stable namespaced `<kind>:<recordId>` identifier against prototype and control hazards. */
export function isValidCanvasSceneNodeId(id: string): boolean {
  if (typeof id !== 'string' || !id || id.length > 256 || CONTROL.test(id)) return false;
  const colon = id.indexOf(':');
  if (colon <= 0 || colon === id.length - 1) return false;
  const kind = id.slice(0, colon) as CanvasNodeKind;
  const recordId = id.slice(colon + 1);
  if (!VALID_KINDS.has(kind)) return false;
  if (!recordId || RESERVED_IDS.has(recordId) || /\s/.test(recordId)) return false;
  return true;
}

/** Normalize a computed status-edge turn state; unknown rules always surface as `'unknown'`, never hidden. */
export function normalizeStatusEdgeTurn(value: unknown): StatusEdgeTurn {
  return typeof value === 'string' && VALID_TURNS.has(value as StatusEdgeTurn)
    ? (value as StatusEdgeTurn)
    : 'unknown';
}

function ownNodeLayout(layout: CanvasLayoutRecord, id: string): CanvasNodeLayout | undefined {
  return Object.hasOwn(layout.nodes, id) ? layout.nodes[id] : undefined;
}

function actionsForKind(kind: CanvasNodeKind): readonly SceneActionDescriptor[] {
  if (kind === 'domain' || kind === 'session') {
    return Object.freeze([
      Object.freeze({
        id: 'open-in-composer' as const,
        label: 'Open',
        available: true,
        approvalRequired: false,
      }),
      Object.freeze({
        id: 'rename' as const,
        label: 'Rename…',
        available: true,
        approvalRequired: false,
      }),
      Object.freeze({
        id: 'show-in-atlas' as const,
        label: 'Show in Atlas',
        available: false,
        disabledReason: PLANNED_REASON,
        approvalRequired: false,
      }),
    ]);
  }
  if (kind === 'room') {
    return Object.freeze([
      Object.freeze({
        id: 'open-room' as const,
        label: 'Open room',
        available: false,
        disabledReason: PLANNED_REASON,
        approvalRequired: false,
      }),
      Object.freeze({
        id: 'propose-agent-action' as const,
        label: 'Propose agent action',
        available: false,
        disabledReason: PLANNED_REASON,
        approvalRequired: true,
      }),
    ]);
  }
  if (kind === 'plan' || kind === 'task') {
    return Object.freeze([
      Object.freeze({
        id: 'show-in-atlas' as const,
        label: 'Show in Atlas',
        available: false,
        disabledReason: PLANNED_REASON,
        approvalRequired: false,
      }),
      Object.freeze({
        id: 'propose-agent-action' as const,
        label: 'Propose agent action',
        available: false,
        disabledReason: PLANNED_REASON,
        approvalRequired: true,
      }),
    ]);
  }
  if (kind === 'repo') {
    return Object.freeze([
      Object.freeze({
        id: 'open-pr' as const,
        label: 'Open pull request',
        available: false,
        disabledReason: PLANNED_REASON,
        approvalRequired: false,
      }),
    ]);
  }
  return Object.freeze([
    Object.freeze({
      id: 'show-in-atlas' as const,
      label: 'Show in Atlas',
      available: false,
      disabledReason: PLANNED_REASON,
      approvalRequired: false,
    }),
  ]);
}

/** Sessions of one folder in list order, each side chat with the canvas node of its parent when listed too. */
function canvasSessions(sessions: DeskState['sessions']) {
  return withSideChatsNested(sessions).map(({ session, depth }) => ({
    session,
    parent: depth > 0 && session.sideOf ? `session:${session.sideOf.sessionId}` : undefined,
  }));
}

/**
 * Pure neutral Canvas scene builder. Reads Desk records and optional saved
 * layout without mutating either or inventing workspace identities.
 */
export function buildNeutralCanvasScene(
  state: DeskState,
  layout: CanvasLayoutRecord = emptyCanvasLayout(),
  supplementary?: CanvasSceneSupplementaryInputs,
): CanvasScene {
  const nodes: CanvasSceneNode[] = [];
  const edges: CanvasSceneEdge[] = [];
  const warnings: string[] = [];
  const parsedLayout = parseCanvasLayout(layout);
  const safeLayout = parsedLayout ?? emptyCanvasLayout();
  if (!parsedLayout) {
    warnings.push('Ignored an invalid Canvas layout record.');
  }
  const seenNodes = new Set<string>();
  const seenEdges = new Set<string>();
  const defaults = { height: 96, shape: 'rectangle' as const, positionLocked: false, shapeLocked: false };

  const addNode = (node: Omit<CanvasSceneNode, 'geometry'> & { defaultGeometry: CanvasNodeLayout }) => {
    if (!isValidCanvasSceneNodeId(node.id)) {
      warnings.push('Skipped a Canvas item with an unsupported identifier.');
      return;
    }
    if (seenNodes.has(node.id)) {
      warnings.push('Skipped a duplicate Canvas item.');
      return;
    }
    seenNodes.add(node.id);
    const saved = ownNodeLayout(safeLayout, node.id);
    const geometry: CanvasNodeLayout = saved ? { ...saved } : { ...node.defaultGeometry };
    nodes.push({
      id: node.id,
      recordId: node.recordId,
      kind: node.kind,
      title: node.title,
      ...(node.subtitle !== undefined ? { subtitle: node.subtitle } : {}),
      ...(node.spaceId !== undefined ? { spaceId: node.spaceId } : {}),
      ...(node.status !== undefined ? { status: node.status } : {}),
      ...(node.icon !== undefined ? { icon: node.icon } : {}),
      geometry,
      actions: node.actions,
    });
  };

  const addEdge = (edge: Omit<CanvasSceneEdge, 'id'>) => {
    if (!seenNodes.has(edge.source) || !seenNodes.has(edge.target)) {
      warnings.push('Skipped a Canvas link whose start or end item is not present.');
      return;
    }
    const id = `${edge.source}->${edge.target}:${edge.kind}`;
    if (seenEdges.has(id)) return;
    seenEdges.add(id);
    edges.push({ id, ...edge });
  };

  let nextY = 20;
  for (const domain of state.goals) {
    const domainId = `domain:${domain.id}`;
    addNode({
      id: domainId,
      recordId: domain.id,
      kind: 'domain',
      title: domain.title,
      ...(domain.icon ? { icon: domain.icon } : {}),
      defaultGeometry: { ...defaults, x: 90, y: nextY, width: 250 },
      actions: actionsForKind('domain'),
    });
    const records: Array<{
      id: string;
      recordId: string;
      kind: CanvasNodeKind;
      title: string;
      status?: string;
      parent?: string;
    }> = [
      ...(domain.nextStep
        ? [{ id: `next-step:${domain.id}`, recordId: domain.id, kind: 'next-step' as const, title: domain.nextStep }]
        : []),
      ...canvasSessions(state.sessions.filter((session) => session.goalId === domain.id)).map(({ session, parent }) => ({
        id: `session:${session.id}`,
        recordId: session.id,
        kind: 'session' as const,
        title: session.title,
        parent,
      })),
      ...state.workItems.filter((item) => item.goalId === domain.id).map((item) => ({
        id: `work:${item.id}`,
        recordId: item.id,
        kind: 'work' as const,
        title: item.title,
        status: item.status,
      })),
      ...state.notes.filter((note) => note.goalId === domain.id).map((note) => ({
        id: `note:${note.id}`,
        recordId: note.id,
        kind: 'note' as const,
        title: note.body,
      })),
    ];
    for (const { parent, ...record } of records) {
      addNode({
        ...record,
        defaultGeometry: { ...defaults, x: parent ? 500 : 440, y: nextY, width: parent ? 265 : 325 },
        actions: actionsForKind(record.kind),
      });
      // A side chat hangs from the conversation it is about, not the folder.
      addEdge(
        parent
          ? { source: parent, target: record.id, kind: 'side-chat-of', provenance: 'recorded' }
          : { source: domainId, target: record.id, kind: 'belongs-to', provenance: 'recorded' },
      );
      nextY += 116;
    }
    nextY += records.length ? 24 : 120;
  }

  for (const domain of state.goals) {
    if (domain.parentId && state.goals.some((parent) => parent.id === domain.parentId)) {
      addEdge({
        source: `domain:${domain.parentId}`,
        target: `domain:${domain.id}`,
        kind: 'inside',
        provenance: 'recorded',
      });
    }
  }

  for (const { session, parent } of canvasSessions(state.sessions.filter((item) => item.goalId === null))) {
    const id = `session:${session.id}`;
    addNode({
      id,
      recordId: session.id,
      kind: 'session',
      title: session.title,
      status: 'ungrouped',
      defaultGeometry: { ...defaults, x: parent ? 500 : 440, y: nextY, width: parent ? 265 : 325 },
      actions: actionsForKind('session'),
    });
    if (parent) {
      addEdge({ source: parent, target: id, kind: 'side-chat-of', provenance: 'recorded' });
    }
    nextY += 116;
  }

  for (const extra of supplementary?.extraNodes ?? []) {
    if (!VALID_EXTRA_KINDS.has(extra.kind)) {
      warnings.push('Skipped an unsupported Canvas item kind.');
      continue;
    }
    const id = `${extra.kind}:${extra.recordId}`;
    addNode({
      id,
      recordId: extra.recordId,
      kind: extra.kind,
      title: extra.title,
      ...(extra.subtitle !== undefined ? { subtitle: extra.subtitle } : {}),
      ...(extra.spaceId !== undefined ? { spaceId: extra.spaceId } : {}),
      ...(extra.status !== undefined ? { status: extra.status } : {}),
      defaultGeometry: { ...defaults, x: 820, y: nextY, width: 280 },
      actions: actionsForKind(extra.kind),
    });
    nextY += 116;
  }

  for (const extraEdge of supplementary?.extraEdges ?? []) {
    if (!VALID_EXTRA_EDGE_KINDS.has(extraEdge.kind) || !VALID_PROVENANCES.has(extraEdge.provenance)) {
      warnings.push('Skipped a Canvas link with an unsupported kind or provenance.');
      continue;
    }
    addEdge({
      source: extraEdge.source,
      target: extraEdge.target,
      kind: extraEdge.kind,
      provenance: extraEdge.provenance,
      ...(extraEdge.label !== undefined ? { label: extraEdge.label } : {}),
    });
  }

  for (const statusEdge of supplementary?.statusEdges ?? []) {
    addEdge({
      source: statusEdge.source,
      target: statusEdge.target,
      kind: 'status-edge',
      provenance: 'computed',
      turnState: normalizeStatusEdgeTurn(statusEdge.turnState),
      ...(statusEdge.label !== undefined ? { label: statusEdge.label } : {}),
    });
  }

  let width = 840;
  let height = 240;
  for (const node of nodes) {
    const right = node.geometry.x + node.geometry.width + 40;
    const bottom = node.geometry.y + node.geometry.height + 40;
    if (right > width) width = right;
    if (bottom > height) height = bottom;
  }
  return { schemaVersion: 1, nodes, edges, bounds: { width, height }, warnings };
}
