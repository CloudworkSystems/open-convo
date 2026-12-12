// Strict WebView rooms port for Desk multi-seat rooms (docs/plans/engine-join-rooms.md, D3 & PR 3).
//
// Enforces the exact WebView vs. Native AppKit authority boundary on the JavaScript side too:
// WebView JS may ONLY invoke the 6 non-authority operations below (`rooms.list`, `rooms.get`,
// `rooms.say`, `rooms.stop`, `rooms.delivery.retry`, and zero-arg `rooms.manageOpen`).
// Every authority mutation (`rooms.create`, `rooms.member.*`, `rooms.attach`, `rooms.readFirst.set`,
// `rooms.label.set`, `rooms.nest.set`, `rooms.lead.set`, `rooms.subthread.decide`,
// `rooms.importLegacy`) plus native coordinator ops (`rooms.delivery.record`, `rooms.resume`)
// is refused outright before reaching any transport.

import {
  buildRoomsViewError,
  type RoomDetail,
  type RoomListPage,
  type RoomRetryOutcome,
  type RoomSayOutcome,
  type RoomsViewError,
} from '../domain/rooms';

export const WEBVIEW_ALLOWED_ROOM_OPS = [
  'rooms.list',
  'rooms.get',
  'rooms.say',
  'rooms.stop',
  'rooms.delivery.retry',
  'rooms.manageOpen',
] as const;

export type WebViewAllowedRoomOp = (typeof WEBVIEW_ALLOWED_ROOM_OPS)[number];

const ALLOWED_SET = new Set<string>(WEBVIEW_ALLOWED_ROOM_OPS);

export function isWebViewAllowedRoomOp(operation: string): operation is WebViewAllowedRoomOp {
  return ALLOWED_SET.has(operation);
}

export type RoomsPortResult<T> =
  | { readonly ok: true; readonly value: T }
  | { readonly ok: false; readonly error: RoomsViewError };

export interface RoomsHostPort {
  listRooms(options?: { readonly cursor?: string; readonly limit?: number }): Promise<RoomsPortResult<RoomListPage>>;
  getRoom(roomId: string, options?: { readonly afterSeq?: number; readonly limit?: number }): Promise<RoomsPortResult<RoomDetail>>;
  say(roomId: string, body: string, expectedRevision: number): Promise<RoomsPortResult<RoomSayOutcome>>;
  stop(roomId: string): Promise<RoomsPortResult<{ readonly stopped: boolean }>>;
  retryDelivery(roomId: string, deliveryRequestId: string, expectedRevision: number): Promise<RoomsPortResult<RoomRetryOutcome>>;
  /** Zero-arg signal asking native AppKit to focus `DeskRoomManageWindowController`. */
  openManager(): Promise<RoomsPortResult<{ readonly opened: boolean }>>;
  retryConnection?(): Promise<void>;
}

export interface RawRoomDispatchReply {
  readonly ok: boolean;
  readonly value?: unknown;
  readonly reason?: string;
  readonly detail?: string;
  readonly seenVersion?: number;
}

export type RawRoomDispatcher = (
  operation: WebViewAllowedRoomOp,
  payload: Record<string, unknown>,
) => Promise<RawRoomDispatchReply>;

/**
 * Wraps a raw native host dispatcher with strict WebView allowlist enforcement,
 * zero-arg `rooms.manageOpen`, and plain-English error normalization.
 */
export function createValidatedRoomsPort(
  dispatch: RawRoomDispatcher,
  options?: { readonly retryConnection?: () => Promise<void> },
): RoomsHostPort {
  async function invoke<T>(
    operation: string,
    payload: Record<string, unknown>,
  ): Promise<RoomsPortResult<T>> {
    if (!isWebViewAllowedRoomOp(operation)) {
      return {
        ok: false,
        error: buildRoomsViewError('unknown-operation', {
          detail: 'This room action is only available in the native Room Manager window.',
        }),
      };
    }
    const cleanPayload = operation === 'rooms.manageOpen' ? {} : payload;
    try {
      const reply = await dispatch(operation, cleanPayload);
      if (reply.ok) {
        return { ok: true, value: reply.value as T };
      }
      return {
        ok: false,
        error: buildRoomsViewError(reply.reason ?? 'refused', {
          detail: reply.detail,
          seenVersion: reply.seenVersion,
        }),
      };
    } catch {
      return { ok: false, error: buildRoomsViewError('disconnected') };
    }
  }

  return {
    listRooms(opts) {
      const payload: Record<string, unknown> = {};
      if (opts?.cursor) payload.cursor = opts.cursor;
      if (typeof opts?.limit === 'number' && Number.isFinite(opts.limit)) {
        payload.limit = Math.max(1, Math.min(100, Math.floor(opts.limit)));
      }
      return invoke<RoomListPage>('rooms.list', payload);
    },
    getRoom(roomId, opts) {
      const payload: Record<string, unknown> = { roomId };
      if (typeof opts?.afterSeq === 'number' && Number.isFinite(opts.afterSeq)) {
        payload.afterSeq = Math.max(0, Math.floor(opts.afterSeq));
      }
      if (typeof opts?.limit === 'number' && Number.isFinite(opts.limit)) {
        payload.limit = Math.max(1, Math.min(100, Math.floor(opts.limit)));
      }
      return invoke<RoomDetail>('rooms.get', payload);
    },
    say(roomId, body, expectedRevision) {
      return invoke<RoomSayOutcome>('rooms.say', { roomId, body, expectedRevision });
    },
    stop(roomId) {
      return invoke<{ readonly stopped: boolean }>('rooms.stop', { roomId });
    },
    retryDelivery(roomId, deliveryRequestId, expectedRevision) {
      return invoke<RoomRetryOutcome>('rooms.delivery.retry', { roomId, deliveryRequestId, expectedRevision });
    },
    openManager() {
      // Strictly zero-arg per D3 / engine-join-rooms.md.
      return invoke<{ readonly opened: boolean }>('rooms.manageOpen', {});
    },
    retryConnection: options?.retryConnection,
  };
}
