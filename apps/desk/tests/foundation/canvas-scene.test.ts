import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { emptyCanvasLayout, type CanvasLayoutRecord } from '../../src/domain/canvas-layout';
import {
  buildNeutralCanvasScene,
  isValidCanvasSceneNodeId,
  normalizeStatusEdgeTurn,
  type StatusEdgeTurn,
} from '../../src/domain/canvas-scene';
import { createDemoState } from '../../src/domain/demo';

const now = '2026-10-05T00:00:00.000Z';

function sampleState() {
  let seq = 0;
  const state = createDemoState({ now: () => now, id: () => `invented-${seq++}` });
  state.goals = [
    { id: 'alpha', title: 'Invented alpha', icon: 'lightbulb', nextStep: 'Draft the outline.', createdAt: now, updatedAt: now },
    { id: 'beta', parentId: 'alpha', title: 'Invented beta', nextStep: '', createdAt: now, updatedAt: now },
  ];
  state.sessions = [
    { id: 'alpha', goalId: 'alpha', title: 'Invented session', createdAt: now, updatedAt: now },
    { id: 'side-1', goalId: 'alpha', title: 'Side chat: alpha', sideOf: { sessionId: 'alpha', messageId: 'msg-1' }, createdAt: now, updatedAt: now },
    { id: 'loose', goalId: null, title: 'Invented unassigned', createdAt: now, updatedAt: now },
    { id: 'loose-side', goalId: null, title: 'Side chat: loose', sideOf: { sessionId: 'loose', messageId: 'msg-2' }, createdAt: now, updatedAt: now },
  ];
  state.workItems = [{ id: 'item-1', goalId: 'alpha', title: 'Invented checklist', status: 'returned', createdAt: now }];
  state.notes = [{ id: 'note-1', goalId: 'alpha', body: 'Invented note body', createdAt: now }];
  return state;
}

test('buildNeutralCanvasScene projects Desk records deterministically without mutating inputs', () => {
  const state = sampleState();
  const layout: CanvasLayoutRecord = {
    version: 1,
    revision: 3,
    nodes: {
      'domain:alpha': { x: 140, y: 60, width: 220, height: 220, shape: 'circle', positionLocked: true, shapeLocked: false },
    },
  };
  const beforeState = JSON.stringify(state);
  const beforeLayout = JSON.stringify(layout);

  const scene = buildNeutralCanvasScene(state, layout);

  assert.equal(scene.schemaVersion, 1);
  assert.equal(JSON.stringify(state), beforeState);
  assert.equal(JSON.stringify(layout), beforeLayout);
  assert.deepEqual(scene.warnings, []);
  assert.equal(scene.nodes.length, 9);

  const alphaDomain = scene.nodes.find((node) => node.id === 'domain:alpha');
  assert.ok(alphaDomain);
  assert.equal(alphaDomain.icon, 'lightbulb');
  assert.deepEqual(alphaDomain.geometry, {
    x: 140, y: 60, width: 220, height: 220, shape: 'circle', positionLocked: true, shapeLocked: false,
  });
  // Returned geometry is copied, never aliased to the input layout object.
  assert.notEqual(alphaDomain.geometry, layout.nodes['domain:alpha']);

  const edgeTriples = scene.edges.map((edge) => [edge.source, edge.target, edge.kind, edge.provenance]);
  assert.deepEqual(edgeTriples, [
    ['domain:alpha', 'next-step:alpha', 'belongs-to', 'recorded'],
    ['domain:alpha', 'session:alpha', 'belongs-to', 'recorded'],
    ['session:alpha', 'session:side-1', 'side-chat-of', 'recorded'],
    ['domain:alpha', 'work:item-1', 'belongs-to', 'recorded'],
    ['domain:alpha', 'note:note-1', 'belongs-to', 'recorded'],
    ['domain:alpha', 'domain:beta', 'inside', 'recorded'],
    ['session:loose', 'session:loose-side', 'side-chat-of', 'recorded'],
  ]);
  assert.ok(scene.bounds.width >= 840);
  assert.ok(scene.bounds.height >= 240);
});

test('buildNeutralCanvasScene fails closed on invalid layout records and falls back to defaults', () => {
  const state = sampleState();
  const invalidLayout = {
    version: 2,
    revision: 0,
    nodes: { 'domain:alpha': { x: 999, y: 999, width: 200, height: 200, shape: 'rectangle', positionLocked: false, shapeLocked: false } },
  } as unknown as CanvasLayoutRecord;

  const scene = buildNeutralCanvasScene(state, invalidLayout);
  assert.equal(scene.warnings.length, 1);
  assert.match(scene.warnings[0], /invalid Canvas layout/i);
  const alpha = scene.nodes.find((node) => node.id === 'domain:alpha');
  assert.equal(alpha?.geometry.x, 90);
  assert.equal(alpha?.geometry.y, 20);
});

test('supplementary nodes, status edges, and truthful actions follow the neutral contract', () => {
  const state = sampleState();
  const turns: StatusEdgeTurn[] = ['blocked', 'returned', 'needs-you', 'under-way', 'checked', 'unknown'];
  for (const turn of turns) assert.equal(normalizeStatusEdgeTurn(turn), turn);
  assert.equal(normalizeStatusEdgeTurn('made-up-status'), 'unknown');
  assert.equal(normalizeStatusEdgeTurn(null), 'unknown');

  const scene = buildNeutralCanvasScene(state, emptyCanvasLayout(), {
    extraNodes: [
      { recordId: 'room-1', kind: 'room', title: 'Invented room', spaceId: 'personal', status: 'open' },
      { recordId: 'plan-1', kind: 'plan', title: 'Invented plan', subtitle: 'Draft' },
      { recordId: 'task-1', kind: 'task', title: 'Invented task' },
      { recordId: 'repo-1', kind: 'repo', title: 'invented/repo' },
    ],
    extraEdges: [
      { source: 'plan:plan-1', target: 'task:task-1', kind: 'produces', provenance: 'recorded', label: 'spawns' },
      { source: 'task:task-1', target: 'repo:repo-1', kind: 'depends-on', provenance: 'recorded' },
    ],
    statusEdges: [
      { source: 'session:alpha', target: 'repo:repo-1', turnState: 'needs-you', label: 'PR #42' },
      { source: 'room:room-1', target: 'plan:plan-1', turnState: 'unexpected-value' },
    ],
  });

  assert.deepEqual(scene.warnings, []);
  const room = scene.nodes.find((node) => node.id === 'room:room-1');
  assert.ok(room);
  assert.equal(room.spaceId, 'personal');
  assert.equal(room.geometry.shape, 'rectangle');

  const proposeAction = room.actions.find((action) => action.id === 'propose-agent-action');
  assert.ok(proposeAction);
  assert.equal(proposeAction.available, false);
  assert.equal(proposeAction.disabledReason, 'Planned · not connected');
  assert.equal(proposeAction.approvalRequired, true);

  const domain = scene.nodes.find((node) => node.id === 'domain:alpha');
  assert.equal(domain?.actions.find((a) => a.id === 'open-in-composer')?.available, true);
  assert.equal(domain?.actions.find((a) => a.id === 'open-in-composer')?.approvalRequired, false);
  assert.equal(domain?.actions.find((a) => a.id === 'show-in-atlas')?.available, false);
  assert.equal(domain?.actions.find((a) => a.id === 'show-in-atlas')?.disabledReason, 'Planned · not connected');

  const prStatus = scene.edges.find((edge) => edge.source === 'session:alpha' && edge.target === 'repo:repo-1');
  assert.equal(prStatus?.kind, 'status-edge');
  assert.equal(prStatus?.provenance, 'computed');
  assert.equal(prStatus?.turnState, 'needs-you');
  assert.equal(prStatus?.label, 'PR #42');

  const unknownStatus = scene.edges.find((edge) => edge.source === 'room:room-1' && edge.target === 'plan:plan-1');
  assert.equal(unknownStatus?.turnState, 'unknown');
});

test('invalid identifiers, prototype keys, and dangling links are rejected fail-closed', () => {
  for (const bad of [
    '', 'domain:', ':alpha', 'unknown:alpha', 'domain:__proto__', 'domain:prototype',
    'domain:constructor', 'session:has space', 'session:bad\u0000id', 'session:bad\nid',
  ]) {
    assert.equal(isValidCanvasSceneNodeId(bad), false, `Expected ${JSON.stringify(bad)} to be rejected`);
  }
  assert.equal(isValidCanvasSceneNodeId('domain:alpha'), true);
  assert.equal(isValidCanvasSceneNodeId('repo:invented/repo'), true);

  const state = sampleState();
  state.goals.push({ id: '__proto__', title: 'Hostile', nextStep: '', createdAt: now, updatedAt: now });
  const scene = buildNeutralCanvasScene(state, emptyCanvasLayout(), {
    extraNodes: [
      { recordId: 'ok', kind: 'invalid' as unknown as 'room', title: 'Bad kind' },
    ],
    extraEdges: [
      { source: 'domain:alpha', target: 'domain:missing', kind: 'depends-on', provenance: 'recorded' },
      { source: 'domain:alpha', target: 'domain:beta', kind: 'bad' as unknown as 'depends-on', provenance: 'recorded' },
    ],
  });

  assert.equal(scene.nodes.some((node) => node.recordId === '__proto__'), false);
  assert.equal(scene.warnings.length, 4);
});

test('canvas-scene.ts stays renderer-agnostic with zero third-party graph imports', () => {
  const source = readFileSync(new URL('../../src/domain/canvas-scene.ts', import.meta.url), 'utf8');
  assert.doesNotMatch(source, /@xyflow|reactflow|sigma|graphology/i);
});
