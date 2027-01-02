import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import {
  buildAtlasScene,
  CROSS_SPACE_EDGE_WARNING,
  type AtlasIndexGraphInput,
  type AtlasLinkRepairPlanInput,
} from '../../src/domain/atlas-scene';
import { createDemoState } from '../../src/domain/demo';

type ExtractAtlasGraph = (notes: readonly { path: string; text: string }[]) => AtlasIndexGraphInput;
type PlanRepairs = (
  notes: readonly { path: string; text: string }[],
  snapshot: { notes: readonly { path: string; sha256: string }[] } | null,
) => AtlasLinkRepairPlanInput;

const { extractAtlasGraph } = (await import(
  new URL('../../../../packages/atlas-index/src/index.mjs', import.meta.url).href
)) as { extractAtlasGraph: ExtractAtlasGraph };
const { planRepairs } = (await import(
  new URL('../../../../packages/atlas-links/src/index.mjs', import.meta.url).href
)) as { planRepairs: PlanRepairs };

const now = '2026-10-05T00:00:00.000Z';
const sha256 = (text: string) => createHash('sha256').update(text, 'utf8').digest('hex');

function sampleDeskState() {
  let seq = 0;
  const state = createDemoState({ now: () => now, id: () => `invented-${seq++}` });
  state.goals = [
    { id: 'garden', title: 'Invented Garden', purpose: 'Grow herbs on the balcony.', nextStep: '', createdAt: now, updatedAt: now },
    { id: 'herbs', parentId: 'garden', title: 'Invented Herbs', nextStep: '', createdAt: now, updatedAt: now },
  ];
  state.sessions = [
    { id: 'plan', goalId: 'garden', title: 'Spring planting', intent: 'Pick containers', createdAt: now, updatedAt: now },
    { id: 'soil-side', goalId: 'garden', title: 'Side chat: soil mix', sideOf: { sessionId: 'plan', messageId: 'm-1' }, createdAt: now, updatedAt: now },
  ];
  state.workItems = [
    { id: 'pots', goalId: 'herbs', title: 'Buy terracotta pots', status: 'active', createdAt: now },
  ];
  return state;
}

test('buildAtlasScene handles empty input cleanly without errors', () => {
  const scene = buildAtlasScene();
  assert.equal(scene.schemaVersion, 1);
  assert.deepEqual(scene.nodes, []);
  assert.deepEqual(scene.edges, []);
  assert.deepEqual(scene.warnings, []);
  assert.deepEqual(scene.healthSummary, {
    notes: 0, folders: 0, brokenLinks: 0, orphans: 0, duplicates: 0, tooLong: 0, conflicts: 0,
  });
});

test('buildAtlasScene projects packages/atlas-index graph and packages/atlas-links repair hints deterministically', () => {
  const movedSeedText = '# Seeds\n\nPlant basil after frost.\n';
  const beforeSnapshot = {
    notes: [
      { path: 'old/seeds.md', sha256: sha256(movedSeedText) },
    ],
  };

  const notes = [
    {
      path: 'garden/plan.md',
      text: [
        '---',
        'description: Balcony plan',
        '---',
        '# Plan',
        '',
        'See [Watering](watering.md), [Moved seeds](../old/seeds.md), [[seeds|Basil seeds]], and [[missing-guide|Missing]].',
      ].join('\n'),
    },
    { path: 'garden/watering.md', text: '# Watering\n\nWater each morning.\n' },
    { path: 'garden/seeds.md', text: movedSeedText },
    { path: 'notes/orphan.md', text: '# Orphan\n\nUnlinked note.\n' },
    { path: 'dup/a.md', text: '# Shared\n\nExact same body.\n' },
    { path: 'dup/b.md', text: '# Shared\n\nExact same body.\n' },
    { path: 'INDEX.md', text: '# Hand-written index\n\nNot generated.\n' },
    { path: 'MAP.md', text: '<!-- atlas-index:start -->\n- [Plan](garden/plan.md)\n' },
  ];

  const wiki = extractAtlasGraph(notes) as AtlasIndexGraphInput;
  const repairs = planRepairs(notes, beforeSnapshot);
  const sceneA = buildAtlasScene({ wiki, repairs });
  const sceneB = buildAtlasScene({
    wiki: extractAtlasGraph([...notes].reverse()) as AtlasIndexGraphInput,
    repairs: planRepairs([...notes].reverse(), beforeSnapshot),
  });

  // Shuffled inputs produce byte-identical neutral scenes and coordinates.
  assert.equal(JSON.stringify(sceneA), JSON.stringify(sceneB));
  assert.equal(sceneA.schemaVersion, 1);

  // Generated MAP.md is hidden by default, while conflicting hand-written INDEX.md remains visible.
  assert.equal(sceneA.nodes.some((n) => n.id === 'wiki-note:MAP.md'), false);
  const conflictIndex = sceneA.nodes.find((n) => n.id === 'wiki-note:INDEX.md');
  assert.ok(conflictIndex);
  assert.ok(conflictIndex.healthFlags.includes('conflict'));

  // includeGeneratedNavigation reveals MAP.md.
  const withNav = buildAtlasScene({ wiki, includeGeneratedNavigation: true });
  assert.equal(withNav.nodes.some((n) => n.id === 'wiki-note:MAP.md'), true);

  // Health flags attach to orphan and to BOTH duplicate notes.
  assert.ok(sceneA.nodes.find((n) => n.id === 'wiki-note:notes/orphan.md')?.healthFlags.includes('orphan'));
  assert.ok(sceneA.nodes.find((n) => n.id === 'wiki-note:dup/a.md')?.healthFlags.includes('duplicate'));
  assert.ok(sceneA.nodes.find((n) => n.id === 'wiki-note:dup/b.md')?.healthFlags.includes('duplicate'));

  // Resolved link exists between garden/plan.md -> garden/watering.md.
  const resolved = sceneA.edges.find((e) => e.source === 'wiki-note:garden/plan.md' && e.target === 'wiki-note:garden/watering.md');
  assert.ok(resolved);
  assert.equal(resolved.kind, 'markdown-link');
  assert.equal(resolved.status, 'confirmed');

  // Broken markdown link creates a missing-target ghost node and carries the canonical wiki-relative repair candidate path.
  const movedEdge = sceneA.edges.find((e) => e.kind === 'broken-link' && e.detail === '../old/seeds.md');
  assert.ok(movedEdge);
  assert.equal(movedEdge.status, 'broken');
  assert.ok(movedEdge.target.startsWith('missing-target:'));
  assert.deepEqual(movedEdge.repairHint, {
    repairable: true,
    candidatePaths: ['garden/seeds.md'],
  });
  const ghost = sceneA.nodes.find((n) => n.id === movedEdge.target);
  assert.ok(ghost);
  assert.equal(ghost.kind, 'missing-target');
  assert.equal(ghost.label, 'old/seeds.md');
  assert.deepEqual(ghost.healthFlags, ['missing-target']);

  // Broken wiki link [[missing-guide|Missing]] resolves its needsYou hint via normalized [[missing-guide]] detail.
  const missingWikiEdge = sceneA.edges.find((e) => e.kind === 'broken-link' && e.detail === '[[missing-guide]]');
  assert.ok(missingWikiEdge);
  assert.equal(missingWikiEdge.repairHint?.repairable, false);
  assert.deepEqual(missingWikiEdge.repairHint?.candidatePaths, []);
  assert.ok(missingWikiEdge.repairHint?.reason);

  // Every node has finite, unique starting coordinates and accurate in/out degree counts.
  const coordKeys = new Set<string>();
  for (const node of sceneA.nodes) {
    assert.ok(Number.isFinite(node.initialPosition.x));
    assert.ok(Number.isFinite(node.initialPosition.y));
    coordKeys.add(`${node.initialPosition.x},${node.initialPosition.y}`);
    const expectedOut = sceneA.edges.filter((e) => e.source === node.id).length;
    const expectedIn = sceneA.edges.filter((e) => e.target === node.id).length;
    assert.deepEqual(node.degree, { in: expectedIn, out: expectedOut });
  }
  assert.equal(coordKeys.size, sceneA.nodes.length);
});

test('buildAtlasScene projects Desk records, status edges, and cross-space proposed-edge warnings', () => {
  const deskState = sampleDeskState();
  const wiki = extractAtlasGraph([
    { path: 'herb-guide.md', text: '# Herb Guide\n\nBasil needs sun.\n' },
  ]) as AtlasIndexGraphInput;

  const scene = buildAtlasScene({
    wiki,
    deskState,
    spaceByNodeId: {
      'wiki-note:herb-guide.md': 'personal',
      'domain:garden': 'family',
    },
    statusEdges: [
      { source: 'session:plan', target: 'work:pots', turnState: 'needs-you', detail: 'Waiting for confirmation' },
      { source: 'work:pots', target: 'domain:herbs', turnState: 'not-a-valid-turn' },
    ],
    proposedEdges: [
      { source: 'wiki-note:herb-guide.md', target: 'domain:garden', detail: 'Related balcony notes' },
    ],
  });

  assert.ok(scene.nodes.some((n) => n.id === 'domain:garden' && n.spaceId === 'family'));
  assert.ok(scene.nodes.some((n) => n.id === 'wiki-note:herb-guide.md' && n.spaceId === 'personal'));
  assert.ok(scene.edges.some((e) => e.source === 'domain:garden' && e.target === 'domain:herbs' && e.kind === 'belongs-to'));
  assert.ok(scene.edges.some((e) => e.source === 'session:plan' && e.target === 'session:soil-side' && e.kind === 'side-chat-of'));
  assert.ok(scene.edges.some((e) => e.source === 'domain:herbs' && e.target === 'work:pots' && e.kind === 'belongs-to'));

  const validStatus = scene.edges.find((e) => e.source === 'session:plan' && e.target === 'work:pots');
  assert.equal(validStatus?.kind, 'status-edge');
  assert.equal(validStatus?.turnState, 'needs-you');

  const unknownStatus = scene.edges.find((e) => e.source === 'work:pots' && e.target === 'domain:herbs');
  assert.equal(unknownStatus?.turnState, 'unknown');

  const proposed = scene.edges.find((e) => e.kind === 'proposed-edge');
  assert.ok(proposed);
  assert.equal(proposed.status, 'proposed');
  assert.ok(scene.warnings.includes(CROSS_SPACE_EDGE_WARNING));
});

test('buildAtlasScene rejects reserved IDs, control characters, and dangling links fail-closed', () => {
  const hostileWiki: AtlasIndexGraphInput = {
    nodes: [
      { path: '__proto__', folder: '', about: 'bad', isIndex: false, isMap: false, lines: 1 },
      { path: 'bad\u0000path.md', folder: '', about: 'bad', isIndex: false, isMap: false, lines: 1 },
      { path: 'good.md', folder: '', about: 'Good note', isIndex: false, isMap: false, lines: 2 },
    ],
    edges: [],
    health: [],
    counts: { notes: 1, folders: 1, 'broken-link': 0, orphan: 0, duplicate: 0, 'too-long': 0, conflict: 0 },
  };

  const scene = buildAtlasScene({
    wiki: hostileWiki,
    statusEdges: [{ source: 'wiki-note:good.md', target: 'wiki-note:missing.md', turnState: 'checked' }],
    proposedEdges: [{ source: 'wiki-note:good.md', target: 'domain:missing' }],
  });

  assert.deepEqual(scene.nodes.map((n) => n.id), ['wiki-note:good.md']);
  assert.deepEqual(scene.edges, []);
  assert.equal(scene.warnings.length, 4);
});

test('missing-target ghost identities distinguish source-relative markdown links from shared paths and global wiki links', () => {
  const movedText = '# Target\n\nMoved across folders.\n';
  const beforeSnapshot = {
    notes: [{ path: 'old/target.md', sha256: sha256(movedText) }],
  };
  const notes = [
    {
      path: 'a/source.md',
      text: [
        '# A',
        '[Local missing](missing.md)',
        '[Shared missing](../shared/missing.md)',
        '[[global-missing]]',
        '[Moved](../old/target.md#heading)',
      ].join('\n'),
    },
    {
      path: 'b/source.md',
      text: [
        '# B',
        '[Local missing](missing.md)',
        '[Shared missing](../shared/missing.md)',
        '[[global-missing]]',
      ].join('\n'),
    },
    {
      path: 'b/target.md',
      text: movedText,
    },
  ];

  const wiki = extractAtlasGraph(notes);
  const repairs = planRepairs(notes, beforeSnapshot);
  const scene = buildAtlasScene({ wiki, repairs });

  // a/source.md -> missing.md and b/source.md -> missing.md resolve to two distinct ghost nodes.
  const aLocal = scene.edges.find((e) => e.source === 'wiki-note:a/source.md' && e.detail === 'missing.md');
  const bLocal = scene.edges.find((e) => e.source === 'wiki-note:b/source.md' && e.detail === 'missing.md');
  assert.ok(aLocal && bLocal);
  assert.notEqual(aLocal.target, bLocal.target);
  const aGhost = scene.nodes.find((n) => n.id === aLocal.target);
  const bGhost = scene.nodes.find((n) => n.id === bLocal.target);
  assert.equal(aGhost?.label, 'a/missing.md');
  assert.equal(bGhost?.label, 'b/missing.md');
  assert.equal(aGhost?.degree.in, 1);
  assert.equal(bGhost?.degree.in, 1);

  // Both notes linking to ../shared/missing.md legitimately converge on one shared/missing.md ghost node.
  const aShared = scene.edges.find((e) => e.source === 'wiki-note:a/source.md' && e.detail === '../shared/missing.md');
  const bShared = scene.edges.find((e) => e.source === 'wiki-note:b/source.md' && e.detail === '../shared/missing.md');
  assert.ok(aShared && bShared);
  assert.equal(aShared.target, bShared.target);
  const sharedGhost = scene.nodes.find((n) => n.id === aShared.target);
  assert.equal(sharedGhost?.label, 'shared/missing.md');
  assert.equal(sharedGhost?.degree.in, 2);

  // Both notes linking to [[global-missing]] share one global wiki ghost node.
  const aWiki = scene.edges.find((e) => e.source === 'wiki-note:a/source.md' && e.detail === '[[global-missing]]');
  const bWiki = scene.edges.find((e) => e.source === 'wiki-note:b/source.md' && e.detail === '[[global-missing]]');
  assert.ok(aWiki && bWiki);
  assert.equal(aWiki.target, bWiki.target);
  assert.equal(scene.nodes.find((n) => n.id === aWiki.target)?.degree.in, 2);

  // Repair candidate path uses canonical wiki-relative note path ('b/target.md'), not '../b/target.md#heading'.
  const movedEdge = scene.edges.find((e) => e.source === 'wiki-note:a/source.md' && e.detail === '../old/target.md#heading');
  assert.ok(movedEdge);
  assert.deepEqual(movedEdge.repairHint, {
    repairable: true,
    candidatePaths: ['b/target.md'],
  });

  // Even when planRepairs output is JSON-round-tripped (stripping non-enumerable `dest`), candidatePaths still resolves to 'b/target.md'.
  const jsonRepairs = JSON.parse(JSON.stringify(repairs)) as AtlasLinkRepairPlanInput;
  const sceneFromJson = buildAtlasScene({ wiki, repairs: jsonRepairs });
  const movedEdgeFromJson = sceneFromJson.edges.find(
    (e) => e.source === 'wiki-note:a/source.md' && e.detail === '../old/target.md#heading',
  );
  assert.deepEqual(movedEdgeFromJson?.repairHint, {
    repairable: true,
    candidatePaths: ['b/target.md'],
  });
});

test('duplicate flags stay attached to note filenames containing commas and spaces', () => {
  const wiki = extractAtlasGraph([
    { path: 'Tea, Coffee.md', text: '# Beverages\n\nSteep for four minutes.\n' },
    { path: 'drinks.md', text: '# Beverages\n\nSteep for four minutes.\n' },
  ]);
  const scene = buildAtlasScene({ wiki });
  assert.ok(scene.nodes.find((n) => n.id === 'wiki-note:Tea, Coffee.md')?.healthFlags.includes('duplicate'));
  assert.ok(scene.nodes.find((n) => n.id === 'wiki-note:drinks.md')?.healthFlags.includes('duplicate'));
});

test('atlas-scene.ts stays renderer-agnostic with zero third-party graph imports', () => {
  const source = readFileSync(new URL('../../src/domain/atlas-scene.ts', import.meta.url), 'utf8');
  assert.doesNotMatch(source, /@xyflow|reactflow|sigma|graphology/i);
});
