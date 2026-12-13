import type { StorageLike } from '../adapters/browser-repository';
import { NativeHostClient, type NativeHostTransport } from '../adapters/native-host-client';
import { NativeProofCodec, NATIVE_PROOF_LIMITS, NATIVE_PROOF_OPERATIONS, NATIVE_ROOMS_OPERATIONS, type NativeProofRequest, type NativeProofResult } from '../adapters/native-host-codec';
import { NativeProofRepository } from '../adapters/native-proof-repository';
import { createWKHostTransport } from '../adapters/wk-host-transport';
import { NativeParticipantConnection } from '../adapters/native-participant-port';
import { NATIVE_PARTICIPANT_OPERATIONS } from '../adapters/native-participant-codec';
import { NativeDictationLane } from '../adapters/native-dictation';
import { createValidatedRoomsPort, type RawRoomDispatchReply, type RoomsHostPort } from '../adapters/native-rooms-port';
import { createNativeProofRuntime, type DeskRuntime, type RuntimeLifecycle } from './runtime';

const standardHostOperations = [
  ...NATIVE_PROOF_OPERATIONS, 'workspace.reconcile', 'dictation.receipt',
];
const participantHostOperations = [
  ...standardHostOperations, ...NATIVE_PARTICIPANT_OPERATIONS,
];
const standardRoomsHostOperations = [
  ...standardHostOperations, ...NATIVE_ROOMS_OPERATIONS,
];
const participantRoomsHostOperations = [
  ...participantHostOperations, ...NATIVE_ROOMS_OPERATIONS,
];

export interface NativeProofEnvironment {
  readonly bootstrap: unknown;
  readonly postMessage: (envelope: Record<string, unknown>) => Promise<unknown>;
  readonly events: Pick<EventTarget, 'addEventListener' | 'removeEventListener'>;
}

export type NativeInitialization =
  | { readonly kind: 'ready'; readonly runtime: DeskRuntime }
  | { readonly kind: 'unavailable'; readonly message: string };

/** getRandomValues also works where a custom scheme lacks randomUUID(). */
export function nativeProofId(): string {
  const values = new Uint8Array(16);
  globalThis.crypto.getRandomValues(values);
  values[6] = (values[6]! & 0x0f) | 0x40;
  values[8] = (values[8]! & 0x3f) | 0x80;
  const hex = Array.from(values, (value) => value.toString(16).padStart(2, '0')).join('');
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
}

/**
 * Explicit entry for an invented-data native build. Never called by the browser
 * entry because a global, URL parameter or lookalike object happens to exist.
 * Native WKWebView/frame/origin checks provide authority; this bootstrap only
 * correlates messages. There is no browser fallback or private-readiness claim.
 */
export async function initializeNativeProof(
  environment: NativeProofEnvironment,
  options: { requestId?: () => string; timeoutMs?: number; maxRetainedRequests?: number;
    /** The host is reopening a screen it already showed (see createNativeProofRuntime). */
    keepSavedScreen?: boolean;
    /** Carries the window's screen (never its text) across a reload. */
    viewCarry?: StorageLike } = {},
): Promise<NativeInitialization> {
  const unavailable = (): NativeInitialization => ({ kind: 'unavailable',
    message: 'The native proof could not open. Reopen it from the Mac app. Existing work was not replaced.' });
  let active = true;
  const listeners = new Set<() => void>();
  let transport: ReturnType<typeof createWKHostTransport> | undefined;
  let codec: NativeProofCodec | undefined;
  let client: NativeHostClient<NativeProofRequest, NativeProofResult> | undefined;
  let repository: NativeProofRepository | undefined;
  let participantTransport: ReturnType<typeof createWKHostTransport> | undefined;
  let participantCodec: NativeProofCodec | undefined;
  let participantClient: NativeHostClient<NativeProofRequest, NativeProofResult> | undefined;
  let participants: NativeParticipantConnection | undefined;
  let dictationTransport: ReturnType<typeof createWKHostTransport> | undefined;
  let dictationCodec: NativeProofCodec | undefined;
  let dictationClient: NativeHostClient<NativeProofRequest, NativeProofResult> | undefined;
  let dictation: NativeDictationLane | undefined;
  const lifecycle: RuntimeLifecycle = {
    isActive: () => active,
    subscribeInvalidation(listener) {
      if (!active) { listener(); return () => {}; }
      listeners.add(listener);
      return () => { listeners.delete(listener); };
    },
    revoke() {
      if (!active) return;
      active = false;
      dictation?.revoke();
      dictationClient?.revoke();
      dictationCodec?.revoke();
      dictationTransport?.dispose();
      participants?.dispose();
      participantClient?.revoke();
      participantCodec?.revoke();
      participantTransport?.dispose();
      repository?.revoke();
      client?.revoke();
      codec?.revoke();
      transport?.dispose();
      for (const listener of listeners) {
        try { listener(); } catch { /* One consumer cannot prevent revocation. */ }
      }
      listeners.clear();
    },
  };
  try {
    const requestId = options.requestId ?? nativeProofId;
    const maxRetainedRequests = options.maxRetainedRequests ?? 256;
    transport = createWKHostTransport(environment.bootstrap, environment.postMessage, environment.events);
    const selected = transport;
    const observed: NativeHostTransport = {
      send: (wire) => selected.send(wire),
      listen: (reply, revoked) => selected.listen(reply, () => {
        lifecycle.revoke();
        revoked();
      }),
    };
    codec = new NativeProofCodec(selected.context, maxRetainedRequests);
    client = new NativeHostClient(observed, codec, {
      ...selected.context, maxRetainedRequests,
      timeoutMs: options.timeoutMs ?? 10_000,
      maxWireBytes: NATIVE_PROOF_LIMITS.envelopeBytes,
    });
    const reply = await client.request({ requestId: requestId(), operation: 'host.capabilities', payload: {} });
    if (!active || reply.kind !== 'completed' || reply.result.operation !== 'host.capabilities'
      || reply.result.outcome !== 'ok' || reply.result.capabilities.store !== 'ready'
      || reply.result.capabilities.lock !== 'unlocked') {
      lifecycle.revoke();
      return unavailable();
    }
    const capabilities = reply.result.capabilities;
    const supportsParticipants = NATIVE_PARTICIPANT_OPERATIONS.every((name) => capabilities.operations.includes(name));
    const hasAnyRoomsOp = NATIVE_ROOMS_OPERATIONS.some((name) => capabilities.operations.includes(name));
    const exactMatch = (expected: readonly string[]) => capabilities.operations.length === expected.length
      && expected.every((name, index) => capabilities.operations[index] === name);
    if (hasAnyRoomsOp) {
      const expected = supportsParticipants ? participantRoomsHostOperations : standardRoomsHostOperations;
      if (!exactMatch(expected)) {
        lifecycle.revoke();
        return unavailable();
      }
    } else if (supportsParticipants && !exactMatch(participantHostOperations)) {
      lifecycle.revoke();
      return unavailable();
    }
    if (supportsParticipants) {
      participantTransport = createWKHostTransport(environment.bootstrap, environment.postMessage, environment.events);
      const participantSelected = participantTransport;
      const participantObserved: NativeHostTransport = {
        send: (wire) => participantSelected.send(wire),
        listen: (receive, revoked) => participantSelected.listen(receive, () => { lifecycle.revoke(); revoked(); }),
      };
      participantCodec = new NativeProofCodec(participantSelected.context, maxRetainedRequests);
      participantClient = new NativeHostClient(participantObserved, participantCodec, {
        ...participantSelected.context, maxRetainedRequests,
        timeoutMs: options.timeoutMs ?? 15_000, maxWireBytes: NATIVE_PROOF_LIMITS.envelopeBytes,
        ...(options.timeoutMs === undefined ? {} : {
          operationTimeoutMs: Object.fromEntries(NATIVE_PARTICIPANT_OPERATIONS.map((name) => [name, options.timeoutMs!])),
        }),
      });
      participants = new NativeParticipantConnection({ client: participantClient, context: participantSelected.context,
        workspaceHandle: capabilities.workspaceHandle, events: environment.events, requestId,
        onRevoked: () => lifecycle.revoke(),
      });
    }
    if (capabilities.operations.includes('dictation.bindDraft') && capabilities.operations.includes('dictation.unbindDraft')) {
      // Its own client, so binding never waits behind (or blocks) a workspace save.
      dictationTransport = createWKHostTransport(environment.bootstrap, environment.postMessage, environment.events);
      const dictationSelected = dictationTransport;
      const dictationObserved: NativeHostTransport = {
        send: (wire) => dictationSelected.send(wire),
        listen: (receive, revoked) => dictationSelected.listen(receive, () => { lifecycle.revoke(); revoked(); }),
      };
      dictationCodec = new NativeProofCodec(dictationSelected.context, maxRetainedRequests);
      dictationClient = new NativeHostClient(dictationObserved, dictationCodec, {
        ...dictationSelected.context, maxRetainedRequests,
        timeoutMs: options.timeoutMs ?? 10_000, maxWireBytes: NATIVE_PROOF_LIMITS.envelopeBytes,
      });
      dictation = new NativeDictationLane({ client: dictationClient, context: dictationSelected.context,
        workspaceHandle: capabilities.workspaceHandle, events: environment.events, requestId,
        onRevoked: () => lifecycle.revoke() });
    }
    let rooms: RoomsHostPort | undefined;
    if (hasAnyRoomsOp) {
      const ctx = selected.context;
      const roomsTimeoutMs = options.timeoutMs ?? 15_000;
      const dispatchRoom = async (
        operation: Parameters<Parameters<typeof createValidatedRoomsPort>[0]>[0],
        payload: Record<string, unknown>,
      ): Promise<RawRoomDispatchReply> => {
        if (!active) return { ok: false, reason: 'disconnected' };
        const reqId = requestId();
        const envelope: Record<string, unknown> = {
          v: 1,
          requestId: reqId,
          connectionId: ctx.connectionId,
          generation: ctx.documentGeneration,
          operation,
          payload,
        };
        let timer: ReturnType<typeof setTimeout> | undefined;
        let unsubscribeRevoke: (() => void) | undefined;
        let raw: unknown;
        try {
          raw = await Promise.race([
            environment.postMessage(envelope),
            new Promise<never>((_, reject) => {
              timer = setTimeout(() => reject(new Error('timeout')), roomsTimeoutMs);
              unsubscribeRevoke = lifecycle.subscribeInvalidation(() => reject(new Error('revoked')));
            }),
          ]);
        } catch (err: unknown) {
          if (err instanceof Error && err.message === 'timeout') {
            return { ok: false, reason: 'timeout' };
          }
          return { ok: false, reason: 'disconnected' };
        } finally {
          if (timer !== undefined) clearTimeout(timer);
          unsubscribeRevoke?.();
        }
        if (!active || !raw || typeof raw !== 'object') {
          return { ok: false, reason: 'disconnected' };
        }
        const rec = raw as Record<string, unknown>;
        if (rec.v !== 1 || rec.requestId !== reqId || rec.connectionId !== ctx.connectionId
          || rec.generation !== ctx.documentGeneration || rec.operation !== operation) {
          return { ok: false, reason: 'disconnected' };
        }
        if (rec.outcome === 'ok') {
          const value: Record<string, unknown> = {};
          for (const [k, v] of Object.entries(rec)) {
            if (k !== 'v' && k !== 'requestId' && k !== 'connectionId' && k !== 'generation' && k !== 'operation' && k !== 'outcome') {
              value[k] = v;
            }
          }
          return { ok: true, value };
        }
        if (rec.outcome !== 'refused') {
          return { ok: false, reason: 'disconnected' };
        }
        const rawReason = typeof rec.reason === 'string' ? rec.reason : 'refused';
        const normalizedReason =
          rawReason === 'engine-not-running' || rawReason === 'locked'
            || rawReason === 'unknown-connection' || rawReason === 'stale-generation'
            ? 'disconnected'
            : rawReason === 'engine-stopped'
              ? 'stopped'
              : rawReason === 'rooms-not-set'
                ? 'not-set'
                : rawReason;
        return {
          ok: false,
          reason: normalizedReason,
          detail: typeof rec.detail === 'string' ? rec.detail : undefined,
          seenVersion: typeof rec.seenVersion === 'number' ? rec.seenVersion : undefined,
        };
      };
      rooms = createValidatedRoomsPort(dispatchRoom, {
        retryConnection: async () => {
          // Explicit owner Retry on the Rooms banner asks the native Test host lane
          // (still strictly via the allowed `rooms.list` op) to run `retryConnection()`
          // so a stopped or v1–v3 helper reconnects/upgrades to Contract v4.
          await dispatchRoom('rooms.list', { retryConnection: true });
        },
      });
    }
    repository = new NativeProofRepository(client, capabilities.workspaceHandle, requestId, () => lifecycle.revoke(),
      { participants: supportsParticipants });
    // The Claude Code adapter's PR 4b: an off-Mac Claude entry joins the
    // picker (the October 16 decision's "works": every fake-CLI safety proof
    // passed). Only a host with a participant lane sends one, and only True
    // Convo Test has a lane; the real app's Desk has no participants at all.
    const runtime = createNativeProofRuntime(repository, lifecycle, { createId: requestId, nativeParticipants: participants,
      dictation, rooms, offerClaude: true, keepSavedScreen: options.keepSavedScreen, viewCarry: options.viewCarry });
    if (!active || !runtime.isActive()) { runtime.revoke(); return unavailable(); }
    // Availability must not delay opening saved work. Later checks are tied to
    // focus/visibility, Send, picker actions and explicit Start, never an idle page timer.
    void participants?.refreshAvailability();
    if (!active) return unavailable();
    return { kind: 'ready', runtime };
  } catch {
    lifecycle.revoke();
    return unavailable();
  }
}
