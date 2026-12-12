import assert from 'node:assert/strict';
import test from 'node:test';
import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import {
  createValidatedRoomsPort,
  isWebViewAllowedRoomOp,
  WEBVIEW_ALLOWED_ROOM_OPS,
  type RawRoomDispatcher,
} from '../../src/adapters/native-rooms-port';
import {
  applyMentionCompletion,
  buildRoomsViewError,
  buildRoomTree,
  canRetryUnknownDelivery,
  extractRoomTimeline,
  findMentionAutocomplete,
  haltedTurnMessage,
  hasActiveDelivery,
  interruptedDeliveryMessage,
  isApprovalDeniedDelivery,
  mergeRoomEvents,
  roomTurnBudgetSummary,
  type RoomDetail,
  type RoomMember,
  type RoomSummary,
} from '../../src/domain/rooms';
import { RoomsWorkspace } from '../../src/features/RoomsWorkspaceView';

const SAMPLE_MEMBERS: RoomMember[] = [
  { name: 'owner', kind: 'owner' },
  { name: 'oc', kind: 'lane', lane: 'claude', speaksFor: 'Open Convo', folder: '/tmp/invented/proj-a' },
  { name: 'tc', kind: 'lane', lane: 'codex', speaksFor: 'TrueConvo', folder: '/tmp/invented/proj-b' },
  { name: 'cc', kind: 'lane', lane: 'ollama', model: 'llama3.2', speaksFor: 'Convo Core', folder: '/tmp/invented/proj-c' },
];

const SAMPLE_ROOM: RoomDetail = {
  roomId: 'fit',
  roomRevision: 8,
  title: 'Three-Project Trial Room',
  agentsMayAddress: true,
  turnBudget: 3,
  turnsUsed: 2,
  lead: 'oc',
  folder: '/tmp/invented/proj-shared',
  domains: ['product', 'architecture'],
  parent: null,
  readFirst: ['/tmp/invented/proj-shared/BRIEF.md'],
  origin: null,
  intent: null,
  members: SAMPLE_MEMBERS,
  halted: null,
  pendingDeliveries: [
    { messageSeq: 10, seat: 'tc', deliveryRequestId: 'room-fit-10-tc', status: 'sent' },
  ],
  unknownDeliveries: [
    {
      messageSeq: 10,
      seat: 'cc',
      deliveryRequestId: 'room-fit-10-cc',
      error: 'interrupted-before-completion',
    },
  ],
  pendingSubthreads: [
    { roomId: 'fit--signing', title: 'App signing', by: 'oc' },
  ],
  events: [
    {
      seq: 10,
      id: 'ev-10',
      at: '2026-12-10T00:00:00.000Z',
      type: 'message',
      from: { name: 'owner', kind: 'owner' },
      to: ['oc', 'tc'],
      body: '@oc @tc check the contract boundaries @nobody',
      unavailable: ['nobody'],
    },
    {
      seq: 11,
      id: 'ev-11',
      at: '2026-12-10T00:00:02.000Z',
      type: 'message',
      from: { name: 'oc', kind: 'lane', lane: 'claude' },
      to: ['owner'],
      body: 'Open Convo contract v4 looks aligned.',
    },
    {
      seq: 12,
      id: 'ev-12',
      at: '2026-12-10T00:00:03.000Z',
      type: 'halted',
      reason: 'turn-budget',
      pending: ['cc'],
    },
  ],
  truncated: false,
  nextAfterSeq: null,
};

test('buildRoomTree nests children under parents deterministically and guards cycles', () => {
  const rooms: RoomSummary[] = [
    { roomId: 'ops', roomRevision: 2, title: 'Ops', memberCount: 2, domains: [], parent: 'fit', hasFolder: false, pendingSubthread: false },
    { roomId: 'fit', roomRevision: 8, title: 'Fit', lead: 'oc', memberCount: 4, domains: ['product'], parent: null, hasFolder: true, pendingSubthread: true },
    { roomId: 'cycle-a', roomRevision: 1, title: 'Cycle A', memberCount: 1, domains: [], parent: 'cycle-b', hasFolder: false, pendingSubthread: false },
    { roomId: 'cycle-b', roomRevision: 1, title: 'Cycle B', memberCount: 1, domains: [], parent: 'cycle-a', hasFolder: false, pendingSubthread: false },
  ];

  const tree = buildRoomTree(rooms);
  assert.equal(tree.length, 4);
  assert.equal(tree[0].room.roomId, 'fit');
  assert.equal(tree[0].depth, 0);
  assert.equal(tree[1].room.roomId, 'ops');
  assert.equal(tree[1].depth, 1);
  // Disconnected cycle nodes remain visible at depth 0 instead of looping or disappearing.
  assert.deepEqual(tree.slice(2).map((n) => n.room.roomId).sort(), ['cycle-a', 'cycle-b']);
});

test('findMentionAutocomplete matches @name and spoken @ name for agent seats only and applies replacement', () => {
  const m1 = findMentionAutocomplete('Hey @o', 6, SAMPLE_MEMBERS);
  assert.ok(m1);
  assert.deepEqual(m1.candidates.map((c) => c.name), ['oc']);
  const completed = applyMentionCompletion('Hey @o', m1, 'oc');
  assert.equal(completed.draft, 'Hey @oc ');
  assert.equal(completed.caretIndex, 8);

  // Spoken space after @ (`@ t`) matches @tc (TrueConvo) and never offers `owner`.
  const m2 = findMentionAutocomplete('@ t', 3, SAMPLE_MEMBERS);
  assert.ok(m2);
  assert.deepEqual(m2.candidates.map((c) => c.name), ['tc']);

  const mOwner = findMentionAutocomplete('@own', 4, SAMPLE_MEMBERS);
  assert.equal(mOwner, null);

  // Newline after `@` must not match as a spoken-space mention across lines.
  assert.equal(findMentionAutocomplete('@\noc', 4, SAMPLE_MEMBERS), null);
});

test('roomTurnBudgetSummary, extractRoomTimeline, and interruptedDeliveryMessage format state accurately', () => {
  const active = roomTurnBudgetSummary({ turnsUsed: 2, turnBudget: 3, halted: null });
  assert.equal(active.remaining, 1);
  assert.equal(active.halted, false);
  assert.equal(active.label, '2 of 3 turns used');

  const halted = roomTurnBudgetSummary({ turnsUsed: 3, turnBudget: 3, halted: ['oc'] });
  assert.equal(halted.halted, true);
  assert.match(halted.label, /Paused at 3-turn limit/);

  // F10: Owner-stopped pause is distinguished from an exhausted 3-turn budget (including "stopped by owner").
  const ownerStopped = roomTurnBudgetSummary({
    turnsUsed: 1,
    turnBudget: 3,
    halted: ['tc'],
    events: [{ seq: 5, id: 'e5', at: 't5', type: 'halted', reason: 'stopped by owner', pending: ['tc'] }],
  });
  assert.match(ownerStopped.label, /Paused by owner \(1 of 3 turns\)/);
  assert.match(haltedTurnMessage('stopped by owner', 3), /clicked Stop/);

  // F12: Removed seats cannot be retried even though their interruption notice stays visible.
  assert.equal(
    canRetryUnknownDelivery({ messageSeq: 10, seat: 'gone', deliveryRequestId: 'r-gone', error: 'seat-removed' }, SAMPLE_MEMBERS),
    false,
  );
  assert.equal(
    canRetryUnknownDelivery({ messageSeq: 10, seat: 'cc', deliveryRequestId: 'r-cc', error: 'interrupted-before-completion' }, SAMPLE_MEMBERS),
    true,
  );

  const timeline = extractRoomTimeline(SAMPLE_ROOM.events);
  assert.equal(timeline.length, 3);
  assert.equal(timeline[0].kind, 'message');
  assert.deepEqual(timeline[0].unavailable, ['nobody']);
  assert.equal(timeline[2].kind, 'halted');

  const interrupted = interruptedDeliveryMessage(SAMPLE_ROOM.unknownDeliveries[0]);
  assert.match(interrupted, /interrupted — unsure if it finished/);
  assert.match(interrupted, /not be double-counted/);

  const tooLong = interruptedDeliveryMessage({
    messageSeq: 10,
    seat: 'oc',
    deliveryRequestId: 'room-fit-10-oc',
    error: 'reply-too-long',
  });
  assert.match(tooLong, /20,000-character limit/);

  const approvalPaused = interruptedDeliveryMessage({
    messageSeq: 10,
    seat: 'oc',
    deliveryRequestId: 'room-fit-10-oc',
    error: 'host-approval-denied',
  });
  assert.match(approvalPaused, /approval/);
  assert.equal(isApprovalDeniedDelivery({ messageSeq: 10, seat: 'oc', deliveryRequestId: 'r1', error: 'host-approval-denied' }), true);
  assert.equal(isApprovalDeniedDelivery({ messageSeq: 10, seat: 'oc', deliveryRequestId: 'r1', error: 'interrupted-before-completion' }), false);

  // F10: `status: "none"` halted entry is NOT an active delivery.
  assert.equal(hasActiveDelivery({ pendingDeliveries: [{ messageSeq: 10, seat: 'oc', deliveryRequestId: 'r1', status: 'none' }] }), false);
  assert.equal(hasActiveDelivery({ pendingDeliveries: [{ messageSeq: 10, seat: 'oc', deliveryRequestId: 'r1', status: 'sent' }] }), true);

  // F3: mergeRoomEvents keeps ascending seq order without duplicates across pages.
  const merged = mergeRoomEvents(
    [{ seq: 2, id: 'e2', at: 't2', type: 'message' }, { seq: 1, id: 'e1', at: 't1', type: 'created' }],
    [{ seq: 3, id: 'e3', at: 't3', type: 'message' }, { seq: 2, id: 'e2', at: 't2', type: 'message' }],
  );
  assert.deepEqual(merged.map((e) => e.seq), [1, 2, 3]);
});

test('WebView rooms port admits ONLY the 6 allowed operations and keeps zero authority surface', async () => {
  assert.deepEqual([...WEBVIEW_ALLOWED_ROOM_OPS], [
    'rooms.list',
    'rooms.get',
    'rooms.say',
    'rooms.stop',
    'rooms.delivery.retry',
    'rooms.manageOpen',
  ]);

  const forbiddenNativeOnlyOps = [
    'rooms.delivery.record',
    'rooms.resume',
    'rooms.create',
    'rooms.member.add',
    'rooms.member.remove',
    'rooms.attach',
    'rooms.readFirst.set',
    'rooms.label.set',
    'rooms.nest.set',
    'rooms.lead.set',
    'rooms.subthread.decide',
    'rooms.importLegacy',
  ];
  for (const op of forbiddenNativeOnlyOps) {
    assert.equal(isWebViewAllowedRoomOp(op), false, `${op} must never be callable from WebView`);
  }

  const calls: Array<{ op: string; payload: Record<string, unknown> }> = [];
  const dispatcher: RawRoomDispatcher = async (op, payload) => {
    calls.push({ op, payload });
    if (op === 'rooms.say' && String(payload.body).toLowerCase().includes('build this')) {
      return { ok: false, reason: 'build-deferred-slice-6' };
    }
    return { ok: true, value: { opened: true, stopped: true, roomRevision: 9, deliveryRequestId: 'room-fit-10-cc' } };
  };

  const port = createValidatedRoomsPort(dispatcher);
  const opened = await port.openManager();
  assert.equal(opened.ok, true);
  assert.deepEqual(calls[0], { op: 'rooms.manageOpen', payload: {} });

  const buildRefused = await port.say('fit', 'build this', 8);
  assert.equal(buildRefused.ok, false);
  if (!buildRefused.ok) {
    assert.equal(buildRefused.error.code, 'build-deferred-slice-6');
    assert.match(buildRefused.error.message, /Join Slice 6/);
    assert.match(buildRefused.error.message, /not changed/);
  }

  const retried = await port.retryDelivery('fit', 'room-fit-10-cc', 8);
  assert.equal(retried.ok, true);
  assert.deepEqual(calls[2], {
    op: 'rooms.delivery.retry',
    payload: { roomId: 'fit', deliveryRequestId: 'room-fit-10-cc', expectedRevision: 8 },
  });

  const stopped = await port.stop('fit');
  assert.equal(stopped.ok, true);
  assert.deepEqual(calls[3], { op: 'rooms.stop', payload: { roomId: 'fit' } });

  // Non-finite numbers (NaN / Infinity) are stripped instead of serialized into limit/afterSeq.
  await port.listRooms({ limit: Number.NaN });
  assert.deepEqual(calls[4], { op: 'rooms.list', payload: {} });
  await port.getRoom('fit', { afterSeq: Number.POSITIVE_INFINITY, limit: Number.NaN });
  assert.deepEqual(calls[5], { op: 'rooms.get', payload: { roomId: 'fit' } });
});

test('buildRoomsViewError covers every When It Goes Wrong failure mode in plain English', () => {
  const checks: Array<[string, RegExp, boolean, boolean]> = [
    ['not-set', /Rooms are not set up yet/, true, true],
    ['half-configured', /logbook, memory, and safety-fence/, true, true],
    ['disconnected', /Engine is not connected/, true, true],
    ['stopped', /Engine stopped/, true, true],
    ['timeout', /took too long/, false, true],
    ['version-mismatch', /contract version 4, got version 3/, true, true],
    ['rooms-missing', /No meeting rooms yet/, false, false],
    ['rooms-locked', /room safe is locked/, true, true],
    ['rooms-unreadable', /Room store is unreadable/, true, true],
    ['rooms-busy', /busy in another window/, false, true],
    ['revision-conflict', /Room updated elsewhere/, false, false],
    ['build-deferred-slice-6', /Join Slice 6/, false, false],
    ['reply-too-long', /20,000-character limit/, false, false],
    ['unknown-operation', /True Convo Test/, true, false],
  ];

  for (const [code, pattern, disablesWrites, offersRetry] of checks) {
    const err = buildRoomsViewError(code, { seenVersion: 3 });
    assert.match(err.message, pattern, `wrong wording for ${code}`);
    assert.equal(err.disablesWrites, disablesWrites, `wrong disablesWrites for ${code}`);
    assert.equal(err.offersRetry, offersRetry, `wrong offersRetry for ${code}`);
    assert.doesNotMatch(err.message, /SBPL|sandbox-exec|Keychain|stack trace|ENOENT/i);
  }
});

test('RoomsWorkspace renders empty state, active three-project room, Stop, Retry, and locked/unreadable states', () => {
  const noopPort = createValidatedRoomsPort(async () => ({ ok: true, value: { rooms: [], truncated: false } }));

  const emptyHtml = renderToStaticMarkup(
    createElement(RoomsWorkspace, { port: noopPort, autoLoad: false }),
  );
  assert.match(emptyHtml, /No meeting rooms yet/);
  assert.match(emptyHtml, /Open Room Manager/);

  const activeHtml = renderToStaticMarkup(
    createElement(RoomsWorkspace, {
      port: noopPort,
      autoLoad: false,
      initialRooms: [
        { roomId: 'fit', roomRevision: 8, title: 'Three-Project Trial Room', lead: 'oc', memberCount: 4, domains: ['product'], parent: null, hasFolder: true, pendingSubthread: true },
      ],
      initialRoomsTruncated: true,
      initialRoomsNextCursor: 'fit',
      initialRoom: {
        ...SAMPLE_ROOM,
        truncated: true,
        nextAfterSeq: 12,
        unknownDeliveries: [
          ...SAMPLE_ROOM.unknownDeliveries,
          { messageSeq: 10, seat: 'oc', deliveryRequestId: 'room-fit-10-oc', error: 'host-approval-denied' },
          { messageSeq: 10, seat: 'removed_seat', deliveryRequestId: 'room-fit-10-removed', error: 'seat-removed' },
        ],
      },
    }),
  );
  assert.match(activeHtml, /Three-Project Trial Room/);
  assert.match(activeHtml, /data-room-domains="fit"/);
  assert.match(activeHtml, /data-header-domains="true"/);
  assert.match(activeHtml, /rooms-domain-badge">product</);
  assert.match(activeHtml, /data-rooms-load-more="true"/);
  assert.match(activeHtml, /data-rooms-load-more-events="true"/);
  assert.match(activeHtml, /data-rooms-refresh="sidebar"/);
  // F3: Approval-denied card renders BOTH Review Approval and Retry buttons.
  assert.match(activeHtml, /data-review-approval="room-fit-10-oc"/);
  assert.match(activeHtml, /data-retry-delivery="room-fit-10-oc"/);
  assert.match(activeHtml, /Review Approval…/);
  // F12: Removed seat keeps its notice but hides Retry.
  assert.match(activeHtml, /data-interrupted-delivery="room-fit-10-removed"/);
  assert.doesNotMatch(activeHtml, /data-retry-delivery="room-fit-10-removed"/);
  assert.match(activeHtml, /@oc/);
  assert.match(activeHtml, /Open Convo/);
  assert.match(activeHtml, /2 of 3 turns used/);
  assert.match(activeHtml, /Not in this room: @nobody/);
  assert.match(activeHtml, /Room paused after 3 turns\./);
  assert.doesNotMatch(activeHtml, /\(turn-budget\)/);
  assert.match(activeHtml, /Reply from @cc was interrupted — unsure if it finished/);
  assert.match(activeHtml, /data-retry-delivery="room-fit-10-cc"/);
  assert.match(activeHtml, /data-rooms-stop="true"/);
  assert.match(activeHtml, /Manage room…/);
  assert.match(activeHtml, /Review in Room Manager/);

  const unreadableHtml = renderToStaticMarkup(
    createElement(RoomsWorkspace, {
      port: noopPort,
      autoLoad: false,
      initialError: buildRoomsViewError('rooms-unreadable'),
    }),
  );
  assert.match(unreadableHtml, /Room store is unreadable/);
  assert.match(unreadableHtml, /data-rooms-retry-connection="true"/);
});
