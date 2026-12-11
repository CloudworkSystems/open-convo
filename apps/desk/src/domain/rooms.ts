// Pure domain models, nested room tree builder, @name autocomplete matcher,
// turn-budget summary, timeline extractor, and plain-English "When It Goes Wrong"
// wording for multi-seat meeting rooms in Desk (docs/plans/engine-join-rooms.md, PR 3).
// Invented data only; zero network calls, zero native authority mutations.

export type RoomStoreStatus = 'ready' | 'missing' | 'locked' | 'unreadable' | 'busy';

export type RoomSeatKind = 'owner' | 'lane';

export interface RoomMember {
  readonly name: string;
  readonly kind: RoomSeatKind;
  readonly lane?: string;
  readonly model?: string;
  readonly folder?: string;
  readonly speaksFor?: string;
}

export interface RoomSummary {
  readonly roomId: string;
  readonly roomRevision: number;
  readonly title: string;
  readonly lead?: string | null;
  readonly memberCount: number;
  readonly domains: readonly string[];
  readonly parent?: string | null;
  readonly hasFolder: boolean;
  readonly pendingSubthread: boolean;
}

export interface RoomAuthor {
  readonly name: string;
  readonly kind: RoomSeatKind;
  readonly lane?: string;
}

export interface RoomPendingDelivery {
  readonly messageSeq: number;
  readonly seat: string;
  readonly deliveryRequestId: string;
  readonly status: 'none' | 'sent' | 'retry-pending';
}

export interface RoomUnknownDelivery {
  readonly messageSeq: number;
  readonly seat: string;
  readonly deliveryRequestId: string;
  readonly error?: string;
}

export interface RoomPendingSubthread {
  readonly roomId: string;
  readonly title: string;
  readonly by: string;
}

export interface RoomOrigin {
  readonly parent: string;
  readonly message: number;
  readonly by: string;
}

export interface RoomIntent {
  readonly verdict: 'confirmed' | 'corrected';
  readonly note?: string;
}

export interface RoomEvent {
  readonly seq: number;
  readonly id: string;
  readonly at: string;
  readonly type: string;
  readonly from?: RoomAuthor;
  readonly to?: readonly string[] | string;
  readonly body?: string;
  readonly replyTo?: number;
  readonly unavailable?: readonly string[];
  readonly lead?: string;
  readonly reason?: string;
  readonly pending?: readonly string[];
  readonly child?: string;
  readonly title?: string;
  readonly by?: string;
  readonly verdict?: 'confirmed' | 'corrected';
  readonly note?: string;
}

export interface RoomDetail {
  readonly roomId: string;
  readonly roomRevision: number;
  readonly title: string;
  readonly agentsMayAddress: boolean;
  readonly turnBudget: number;
  readonly turnsUsed: number;
  readonly lead?: string | null;
  readonly folder?: string | null;
  readonly domains: readonly string[];
  readonly parent?: string | null;
  readonly readFirst: readonly string[];
  readonly origin?: RoomOrigin | null;
  readonly intent?: RoomIntent | null;
  readonly members: readonly RoomMember[];
  readonly halted?: readonly string[] | null;
  readonly pendingDeliveries: readonly RoomPendingDelivery[];
  readonly unknownDeliveries: readonly RoomUnknownDelivery[];
  readonly pendingSubthreads: readonly RoomPendingSubthread[];
  readonly events: readonly RoomEvent[];
  readonly truncated: boolean;
  readonly nextAfterSeq?: number | null;
}

export interface RoomListPage {
  readonly status?: RoomStoreStatus;
  readonly rooms: readonly RoomSummary[];
  readonly truncated: boolean;
  readonly nextCursor?: string | null;
}

export interface RoomSayOutcome {
  readonly roomRevision: number;
  readonly unavailable: readonly string[];
  readonly unrouted: boolean;
  readonly halted?: readonly string[] | null;
}

export interface RoomRetryOutcome {
  readonly roomRevision: number;
  readonly deliveryRequestId: string;
}

export type RoomsViewErrorCode =
  | 'not-set'
  | 'half-configured'
  | 'disconnected'
  | 'stopped'
  | 'timeout'
  | 'version-mismatch'
  | 'rooms-missing'
  | 'rooms-locked'
  | 'rooms-unreadable'
  | 'rooms-busy'
  | 'revision-conflict'
  | 'build-deferred-slice-6'
  | 'reply-too-long'
  | 'rule-refused'
  | 'unknown-operation'
  | 'refused';

export interface RoomsViewError {
  readonly code: RoomsViewErrorCode;
  readonly message: string;
  readonly disablesWrites: boolean;
  readonly offersRetry: boolean;
  readonly refreshSuggested?: boolean;
}

export interface RoomTreeNode {
  readonly room: RoomSummary;
  readonly depth: number;
}

export interface MentionMatch {
  readonly tokenStart: number;
  readonly tokenEnd: number;
  readonly query: string;
  readonly candidates: readonly RoomMember[];
}

export interface RoomTurnBudgetSummary {
  readonly turnsUsed: number;
  readonly turnBudget: number;
  readonly remaining: number;
  readonly halted: boolean;
  readonly label: string;
}

export type RoomTimelineItem =
  | {
      readonly kind: 'message';
      readonly seq: number;
      readonly id: string;
      readonly at: string;
      readonly from: RoomAuthor;
      readonly to: readonly string[];
      readonly body: string;
      readonly unavailable: readonly string[];
    }
  | {
      readonly kind: 'halted';
      readonly seq: number;
      readonly id: string;
      readonly reason: string;
      readonly pending: readonly string[];
    }
  | {
      readonly kind: 'subthread-opened';
      readonly seq: number;
      readonly id: string;
      readonly childId: string;
      readonly title: string;
      readonly by: string;
    }
  | {
      readonly kind: 'subthread-intent';
      readonly seq: number;
      readonly id: string;
      readonly verdict: 'confirmed' | 'corrected';
      readonly note?: string;
    };

export const ROOMS_MAX_BODY_CHARS = 20_000;

/** Builds a cycle-safe, deterministically ordered parent -> child room tree (max depth 3). */
export function buildRoomTree(rooms: readonly RoomSummary[]): RoomTreeNode[] {
  const byId = new Map<string, RoomSummary>();
  for (const room of rooms) byId.set(room.roomId, room);

  const children = new Map<string | null, RoomSummary[]>();
  for (const room of rooms) {
    const parentId = room.parent && byId.has(room.parent) && room.parent !== room.roomId
      ? room.parent
      : null;
    const list = children.get(parentId) ?? [];
    list.push(room);
    children.set(parentId, list);
  }

  const visited = new Set<string>();
  const ordered: RoomTreeNode[] = [];

  const visit = (parentId: string | null, depth: number) => {
    const kids = (children.get(parentId) ?? []).slice().sort((a, b) => a.roomId.localeCompare(b.roomId));
    for (const kid of kids) {
      if (visited.has(kid.roomId)) continue;
      visited.add(kid.roomId);
      ordered.push({ room: kid, depth: Math.min(depth, 3) });
      visit(kid.roomId, depth + 1);
    }
  };

  visit(null, 0);
  // Any disconnected cycle members fall back to root depth rather than vanishing.
  for (const room of rooms) {
    if (!visited.has(room.roomId)) {
      visited.add(room.roomId);
      ordered.push({ room, depth: 0 });
    }
  }
  return ordered;
}

/** Finds an active `@name` (or spoken `@ name`) mention at `caretIndex` and matches non-owner seats. */
export function findMentionAutocomplete(
  draft: string,
  caretIndex: number,
  members: readonly RoomMember[],
): MentionMatch | null {
  const safeCaret = Math.max(0, Math.min(caretIndex, draft.length));
  const before = draft.slice(0, safeCaret);
  const match = /(?:^|[ \t(\n])(@[ \t]?[a-zA-Z0-9_-]*)$/.exec(before);
  if (!match) return null;

  const rawToken = match[1];
  const tokenStart = safeCaret - rawToken.length;
  const query = rawToken.slice(1).trim().toLowerCase();
  const candidates = members
    .filter((m) => m.kind === 'lane')
    .filter((m) => {
      if (query.length === 0) return true;
      if (m.name.toLowerCase().startsWith(query)) return true;
      if (!m.speaksFor) return false;
      return m.speaksFor
        .toLowerCase()
        .split(/[\s_-]+/)
        .some((word) => word.startsWith(query));
    })
    .sort((a, b) => {
      const aName = a.name.toLowerCase().startsWith(query) ? 0 : 1;
      const bName = b.name.toLowerCase().startsWith(query) ? 0 : 1;
      return aName !== bName ? aName - bName : a.name.localeCompare(b.name);
    });

  if (candidates.length === 0) return null;
  return { tokenStart, tokenEnd: safeCaret, query, candidates };
}

/** Replaces the active `@prefix` token in `draft` with `@<seatName> ` and returns the new caret offset. */
export function applyMentionCompletion(
  draft: string,
  match: MentionMatch,
  seatName: string,
): { readonly draft: string; readonly caretIndex: number } {
  const inserted = `@${seatName} `;
  const next = draft.slice(0, match.tokenStart) + inserted + draft.slice(match.tokenEnd);
  return { draft: next, caretIndex: match.tokenStart + inserted.length };
}

/** Summarizes the room's turn budget and pause reason for the header badge (F10). */
export function roomTurnBudgetSummary(
  room: Pick<RoomDetail, 'turnsUsed' | 'turnBudget' | 'halted'> & { readonly events?: readonly RoomEvent[] },
): RoomTurnBudgetSummary {
  const remaining = Math.max(0, room.turnBudget - room.turnsUsed);
  const halted = Array.isArray(room.halted) && room.halted.length > 0;
  let label = `${room.turnsUsed} of ${room.turnBudget} turns used`;
  if (halted) {
    const latestHalt = room.events
      ? [...room.events].reverse().find((ev) => ev.type === 'halted')
      : undefined;
    const reason = (latestHalt?.reason ?? '').toLowerCase();
    if (reason.includes('stopped')) {
      label = `Paused by owner (${room.turnsUsed} of ${room.turnBudget} turns) — send a message to continue`;
    } else if (room.turnsUsed >= room.turnBudget) {
      label = `Paused at ${room.turnBudget}-turn limit — send a message to continue`;
    } else {
      label = `Paused (${room.turnsUsed} of ${room.turnBudget} turns) — send a message to continue`;
    }
  }
  return { turnsUsed: room.turnsUsed, turnBudget: room.turnBudget, remaining, halted, label };
}

/** Extracts displayable multi-author messages, halt banners, and subthread notices from room events. */
export function extractRoomTimeline(events: readonly RoomEvent[]): RoomTimelineItem[] {
  const items: RoomTimelineItem[] = [];
  for (const ev of events) {
    if (ev.type === 'message' && ev.from && typeof ev.body === 'string') {
      const toList = Array.isArray(ev.to) ? ev.to : typeof ev.to === 'string' ? [ev.to] : [];
      items.push({
        kind: 'message',
        seq: ev.seq,
        id: ev.id,
        at: ev.at,
        from: ev.from,
        to: toList,
        body: ev.body,
        unavailable: Array.isArray(ev.unavailable) ? ev.unavailable : [],
      });
    } else if (ev.type === 'halted') {
      items.push({
        kind: 'halted',
        seq: ev.seq,
        id: ev.id,
        reason: ev.reason ?? 'turn-budget',
        pending: Array.isArray(ev.pending) ? ev.pending : [],
      });
    } else if (ev.type === 'opened' && ev.child && ev.title && ev.by) {
      items.push({
        kind: 'subthread-opened',
        seq: ev.seq,
        id: ev.id,
        childId: ev.child,
        title: ev.title,
        by: ev.by,
      });
    } else if (ev.type === 'intent' && ev.verdict) {
      items.push({
        kind: 'subthread-intent',
        seq: ev.seq,
        id: ev.id,
        verdict: ev.verdict,
        note: ev.note,
      });
    }
  }
  return items;
}

/** True when a room has an actively running or awaiting-approval delivery (excludes halted `status: "none"` entries). */
export function hasActiveDelivery(room: Pick<RoomDetail, 'pendingDeliveries'>): boolean {
  return room.pendingDeliveries.some((d) => d.status === 'sent' || d.status === 'retry-pending');
}

/** True when an interrupted delivery paused because provider host or metered-spend approval was denied. */
export function isApprovalDeniedDelivery(item: RoomUnknownDelivery): boolean {
  return item.error === 'host-approval-denied' || item.error === 'metered-spend-denied';
}

/** True when an interrupted delivery is still eligible for owner Retry (F12: excludes removed seats). */
export function canRetryUnknownDelivery(
  item: RoomUnknownDelivery,
  members: readonly RoomMember[],
): boolean {
  if (item.error === 'seat-removed') return false;
  return members.some((m) => m.kind === 'lane' && m.name === item.seat);
}

/** Merges multiple `rooms.get` event pages cleanly in ascending `seq` order without duplicates. */
export function mergeRoomEvents(existing: readonly RoomEvent[], incoming: readonly RoomEvent[]): RoomEvent[] {
  const bySeq = new Map<number, RoomEvent>();
  for (const ev of existing) bySeq.set(ev.seq, ev);
  for (const ev of incoming) bySeq.set(ev.seq, ev);
  return Array.from(bySeq.values()).sort((a, b) => a.seq - b.seq);
}

/** Plain-English wording for interrupted deliveries (`unknownDeliveries`) shown with explicit Retry. */
export function interruptedDeliveryMessage(item: RoomUnknownDelivery): string {
  if (item.error === 'reply-too-long') {
    return `@${item.seat}'s reply exceeded the 20,000-character limit and was not saved. You can ask @${item.seat} for a shorter answer or retry.`;
  }
  if (item.error === 'stopped-by-owner') {
    return `@${item.seat} was stopped before finishing. Click Retry if you want @${item.seat} to try again.`;
  }
  if (item.error === 'interrupted-by-owner') {
    return `@${item.seat}'s earlier reply was superseded when you sent a new message. Click Retry if you still want that reply.`;
  }
  if (item.error === 'seat-removed') {
    return `@${item.seat} was removed from this room before finishing.`;
  }
  if (item.error === 'host-approval-denied' || item.error === 'metered-spend-denied') {
    return `@${item.seat} is paused waiting for provider host or metered-usage approval in native Room Manager / Decision Inbox. Other seats' replies stay intact.`;
  }
  return `Reply from @${item.seat} was interrupted — unsure if it finished. Click Retry to ask @${item.seat} again (your turn budget will not be double-counted).`;
}

/** Plain-English wording for room halt banners (F10: handles both "stopped-by-owner" and "stopped by owner"). */
export function haltedTurnMessage(reason: string, turnBudget: number): string {
  const normalized = reason.toLowerCase();
  if (normalized.includes('stopped')) {
    return 'Room paused after you clicked Stop. Send a message or click Retry when you want seats to continue.';
  }
  if (normalized.includes('budget') || normalized.includes('limit')) {
    return `Room paused after ${turnBudget} turns. Send a message when you want seats to continue.`;
  }
  return 'Room paused. Send a message when you want seats to continue.';
}

/** Maps every Slice 5 "When It Goes Wrong" refusal/error code into plain-English UI state. */
export function buildRoomsViewError(
  code: string,
  options?: { readonly detail?: string; readonly seenVersion?: number },
): RoomsViewError {
  switch (code) {
    case 'not-set':
      return {
        code: 'not-set',
        message: 'Rooms are not set up yet. Configure a test rooms folder to try meeting rooms.',
        disablesWrites: true,
        offersRetry: true,
      };
    case 'half-configured':
      return {
        code: 'half-configured',
        message: options?.detail?.trim() || 'Rooms cannot start until the logbook, memory, and safety-fence test settings are configured.',
        disablesWrites: true,
        offersRetry: true,
      };
    case 'disconnected':
      return {
        code: 'disconnected',
        message: 'Engine is not connected. Click Retry to reconnect.',
        disablesWrites: true,
        offersRetry: true,
      };
    case 'stopped':
      return {
        code: 'stopped',
        message: 'Engine stopped. Click Retry to reconnect.',
        disablesWrites: true,
        offersRetry: true,
      };
    case 'timeout':
      return {
        code: 'timeout',
        message: 'Engine took too long to answer. Click Retry to try again.',
        disablesWrites: false,
        offersRetry: true,
      };
    case 'version-mismatch':
    case 'unsupported-version':
      return {
        code: 'version-mismatch',
        message: typeof options?.seenVersion === 'number'
          ? `Engine contract version mismatch: expected contract version 4, got version ${options.seenVersion}. Update the helper and click Retry.`
          : 'Engine contract version mismatch: expected contract version 4. Update the helper and click Retry.',
        disablesWrites: true,
        offersRetry: true,
      };
    case 'rooms-missing':
      return {
        code: 'rooms-missing',
        message: 'No meeting rooms yet. Open Room Manager to create your first room.',
        disablesWrites: false,
        offersRetry: false,
      };
    case 'rooms-locked':
      return {
        code: 'rooms-locked',
        message: 'Your room safe is locked. Unlock your Mac and click Retry — no room files were changed.',
        disablesWrites: true,
        offersRetry: true,
      };
    case 'rooms-unreadable':
      return {
        code: 'rooms-unreadable',
        message: 'Room store is unreadable. Nothing was overwritten or reset; click Retry after checking the rooms folder.',
        disablesWrites: true,
        offersRetry: true,
      };
    case 'rooms-busy':
      return {
        code: 'rooms-busy',
        message: 'Room store is busy in another window. Wait a moment and click Retry.',
        disablesWrites: false,
        offersRetry: true,
      };
    case 'revision-conflict':
      return {
        code: 'revision-conflict',
        message: 'Room updated elsewhere — the latest room state has been reloaded. Review it before sending again.',
        disablesWrites: false,
        offersRetry: false,
        refreshSuggested: true,
      };
    case 'build-deferred-slice-6':
      return {
        code: 'build-deferred-slice-6',
        message: 'Room-triggered builds arrive in Join Slice 6. Meeting rooms are read-only discussion right now, and your room log was not changed.',
        disablesWrites: false,
        offersRetry: false,
      };
    case 'reply-too-long':
      return {
        code: 'reply-too-long',
        message: 'That message or reply exceeded the 20,000-character limit and was not saved.',
        disablesWrites: false,
        offersRetry: false,
      };
    case 'unknown-operation':
      return {
        code: 'unknown-operation',
        message: 'Meeting rooms are only enabled in True Convo Test right now.',
        disablesWrites: true,
        offersRetry: false,
      };
    case 'rule-refused':
      return {
        code: 'rule-refused',
        message: options?.detail?.trim() || 'That room action is waiting on a native Room Manager decision or safety rule.',
        disablesWrites: false,
        offersRetry: false,
      };
    default:
      return {
        code: 'refused',
        message: options?.detail?.trim() || 'The engine refused that room request.',
        disablesWrites: false,
        offersRetry: false,
      };
  }
}
