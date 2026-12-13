// Multi-seat Meeting Rooms workspace for Desk WebView (docs/plans/engine-join-rooms.md, PR 3).
//
// Strictly non-authority surface (D3): renders the nested room tree, seat roster pills,
// multi-author message stream, @name autocomplete, 3-turn budget badge & halt banner,
// active-turn Stop button, interrupted-reply explicit Retry card, and "Manage room..."
// button calling zero-arg `rooms.manageOpen` to focus native AppKit Room Manager.

import { useEffect, useRef, useState, type KeyboardEvent } from 'react';
import type { RoomsHostPort } from '../adapters/native-rooms-port';
import {
  applyMentionCompletion,
  buildRoomTree,
  canRetryUnknownDelivery,
  extractRoomTimeline,
  findMentionAutocomplete,
  haltedTurnMessage,
  hasActiveDelivery,
  interruptedDeliveryMessage,
  isApprovalDeniedDelivery,
  mergeRoomEvents,
  ROOMS_MAX_BODY_CHARS,
  roomTurnBudgetSummary,
  type RoomDetail,
  type RoomEvent,
  type RoomSummary,
  type RoomsViewError,
} from '../domain/rooms';

const MAX_EVENT_PAGES = 20;
const ACTIVE_DELIVERY_POLL_MS = 1500;

export interface RoomsWorkspaceProps {
  readonly port: RoomsHostPort;
  readonly initialRooms?: readonly RoomSummary[];
  readonly initialRoomsTruncated?: boolean;
  readonly initialRoomsNextCursor?: string | null;
  readonly initialRoom?: RoomDetail | null;
  readonly initialError?: RoomsViewError | null;
  readonly autoLoad?: boolean;
  /** When false (e.g. hidden while viewing another Desk tab), preserves drafts/state without polling or focus-refreshing. */
  readonly active?: boolean;
}

export function RoomsWorkspace({
  port,
  initialRooms = [],
  initialRoomsTruncated = false,
  initialRoomsNextCursor = null,
  initialRoom = null,
  initialError = null,
  autoLoad = true,
  active = true,
}: RoomsWorkspaceProps) {
  const loadActive = autoLoad && active;
  const [rooms, setRooms] = useState<readonly RoomSummary[]>(initialRooms);
  const [roomsTruncated, setRoomsTruncated] = useState(initialRoomsTruncated);
  const [roomsNextCursor, setRoomsNextCursor] = useState<string | null>(initialRoomsNextCursor);
  const [selectedRoomId, setSelectedRoomId] = useState<string | null>(initialRoom?.roomId ?? initialRooms[0]?.roomId ?? null);
  const [room, setRoom] = useState<RoomDetail | null>(initialRoom);
  const [error, setError] = useState<RoomsViewError | null>(initialError);
  const [notice, setNotice] = useState<string | null>(null);
  // F6: Store unsent composer drafts per roomId so switching rooms never sends room A's draft into room B.
  const [draftsByRoom, setDraftsByRoom] = useState<Record<string, string>>({});
  const [caretIndex, setCaretIndex] = useState(0);
  const [mentionIndex, setMentionIndex] = useState(0);
  const [dismissedMentionKey, setDismissedMentionKey] = useState<string | null>(null);
  // F4: Track busy / stopping state per roomId so switching rooms never shows Stop for another room.
  const [busyByRoom, setBusyByRoom] = useState<Record<string, boolean>>({});
  const [stoppingByRoom, setStoppingByRoom] = useState<Record<string, boolean>>({});
  const [loadingMoreRooms, setLoadingMoreRooms] = useState(false);
  const [loadingMoreEvents, setLoadingMoreEvents] = useState(false);
  const textareaRef = useRef<HTMLTextAreaElement>(null);
  // F11 & F7: Monotonic load sequences so superseded detail/list reads never clobber a newer selection.
  const loadSeqRef = useRef(0);
  const listSeqRef = useRef(0);
  const selectedRoomIdRef = useRef<string | null>(selectedRoomId);
  selectedRoomIdRef.current = selectedRoomId;

  // F1: Composer & actions bind strictly to the loaded room matching selectedRoomId.
  const roomReady = Boolean(room && selectedRoomId && room.roomId === selectedRoomId);
  const activeRoom = roomReady ? room : null;
  const draft = activeRoom ? (draftsByRoom[activeRoom.roomId] ?? '') : '';
  const currentRoomBusy = activeRoom ? Boolean(busyByRoom[activeRoom.roomId]) : false;
  const currentRoomStopping = activeRoom ? Boolean(stoppingByRoom[activeRoom.roomId]) : false;

  const setDraftForRoom = (roomId: string, value: string) => {
    setDraftsByRoom((prev) => ({ ...prev, [roomId]: value }));
  };

  const setRoomBusy = (roomId: string, value: boolean) => {
    setBusyByRoom((prev) => ({ ...prev, [roomId]: value }));
  };

  const setRoomStopping = (roomId: string, value: boolean) => {
    setStoppingByRoom((prev) => ({ ...prev, [roomId]: value }));
  };

  const loadRoom = async (
    roomId: string,
    options?: {
      readonly preserveError?: boolean;
      readonly startAfterSeq?: number;
      readonly baseEvents?: readonly RoomEvent[];
    },
  ): Promise<'ok' | 'superseded' | 'error'> => {
    const seq = ++loadSeqRef.current;
    const roomChanged = selectedRoomIdRef.current !== roomId;
    setSelectedRoomId(roomId);
    selectedRoomIdRef.current = roomId;
    if (roomChanged) {
      setDismissedMentionKey(null);
    }

    // F3 & F6: Follow `nextAfterSeq` up to MAX_EVENT_PAGES, retaining any remaining cursor for "Load newer messages".
    let combinedEvents: RoomEvent[] = options?.baseEvents ? [...options.baseEvents] : [];
    let latestDetail: RoomDetail | null = null;
    let cursor: number | undefined = options?.startAfterSeq;

    for (let page = 0; page < MAX_EVENT_PAGES; page += 1) {
      const result = await port.getRoom(roomId, cursor !== undefined ? { afterSeq: cursor } : undefined);
      if (seq !== loadSeqRef.current) return 'superseded';
      if (!result.ok) {
        setError(result.error);
        if (room?.roomId !== roomId) {
          setRoom(null);
        }
        return 'error';
      }
      latestDetail = result.value;
      combinedEvents = mergeRoomEvents(combinedEvents, result.value.events);
      if (!result.value.truncated || typeof result.value.nextAfterSeq !== 'number') {
        break;
      }
      if (cursor !== undefined && result.value.nextAfterSeq <= cursor) {
        break;
      }
      cursor = result.value.nextAfterSeq;
    }

    if (seq !== loadSeqRef.current || !latestDetail) return 'superseded';
    setRoom({ ...latestDetail, events: combinedEvents });
    setSelectedRoomId(latestDetail.roomId);
    if (!options?.preserveError) {
      setError(null);
    }
    return 'ok';
  };

  const handleLoadMoreEvents = async () => {
    if (!activeRoom || loadingMoreEvents || !activeRoom.truncated || typeof activeRoom.nextAfterSeq !== 'number') {
      return;
    }
    setLoadingMoreEvents(true);
    await loadRoom(activeRoom.roomId, {
      preserveError: true,
      startAfterSeq: activeRoom.nextAfterSeq,
      baseEvents: activeRoom.events,
    });
    setLoadingMoreEvents(false);
  };

  const refreshRooms = async (preferredId?: string | null) => {
    const listSeq = ++listSeqRef.current;
    const result = await port.listRooms();
    if (listSeq !== listSeqRef.current) return;
    if (!result.ok) {
      setError(result.error);
      return;
    }
    setRooms(result.value.rooms);
    setRoomsTruncated(Boolean(result.value.truncated));
    setRoomsNextCursor(result.value.nextCursor ?? null);
    setError(null);

    // F7: Preserve the currently selected room at response time even if it sits beyond page 1.
    const currentId = selectedRoomIdRef.current ?? preferredId ?? null;
    if (currentId) {
      const status = await loadRoom(currentId);
      if (status === 'ok' || status === 'superseded' || selectedRoomIdRef.current !== currentId) {
        return;
      }
    }
    const fallbackId = result.value.rooms[0]?.roomId ?? null;
    setSelectedRoomId(fallbackId);
    if (fallbackId) {
      await loadRoom(fallbackId);
    } else {
      setRoom(null);
    }
  };

  // F9: Append subsequent room-list pages via `nextCursor` so rooms beyond 50 remain reachable.
  const handleLoadMoreRooms = async () => {
    if (loadingMoreRooms || !roomsTruncated || !roomsNextCursor) return;
    setLoadingMoreRooms(true);
    const result = await port.listRooms({ cursor: roomsNextCursor });
    setLoadingMoreRooms(false);
    if (!result.ok) {
      setError(result.error);
      return;
    }
    setRooms((prev) => {
      const seen = new Set(prev.map((r) => r.roomId));
      const appended = result.value.rooms.filter((r) => !seen.has(r.roomId));
      return [...prev, ...appended];
    });
    setRoomsTruncated(Boolean(result.value.truncated));
    setRoomsNextCursor(result.value.nextCursor ?? null);
  };

  useEffect(() => {
    if (!loadActive) return;
    void refreshRooms(selectedRoomIdRef.current);
  }, [loadActive]);

  // F2: Refresh room list & selected room when Desk regains focus after native Room Manager edits.
  useEffect(() => {
    if (!loadActive || typeof window === 'undefined') return;
    const onFocus = () => { void refreshRooms(selectedRoomIdRef.current); };
    const onVisibility = () => {
      if (typeof document !== 'undefined' && !document.hidden) {
        void refreshRooms(selectedRoomIdRef.current);
      }
    };
    window.addEventListener('focus', onFocus);
    if (typeof document !== 'undefined') {
      document.addEventListener('visibilitychange', onVisibility);
    }
    return () => {
      window.removeEventListener('focus', onFocus);
      if (typeof document !== 'undefined') {
        document.removeEventListener('visibilitychange', onVisibility);
      }
    };
  }, [loadActive]);

  const tree = buildRoomTree(rooms);
  const agentMembers = activeRoom ? activeRoom.members.filter((m) => m.kind === 'lane') : [];
  const budget = activeRoom ? roomTurnBudgetSummary(activeRoom) : null;
  const timeline = activeRoom ? extractRoomTimeline(activeRoom.events) : [];
  const activeDelivery = Boolean(activeRoom && hasActiveDelivery(activeRoom));
  const writesDisabled = Boolean(error?.disablesWrites);

  // F5 + Codex PR #381 P1: Poll the selected room sequentially while a delivery is running so slow
  // room reads (>1.5s) are never cancelled by an overlapping interval tick and timeouts land cleanly
  // with the manual Retry control.
  useEffect(() => {
    if (!loadActive || !activeRoom || !activeDelivery || error?.offersRetry) return;
    const targetId = activeRoom.roomId;
    let cancelled = false;
    let timer: ReturnType<typeof setTimeout> | null = null;

    const scheduleNext = () => {
      if (cancelled) return;
      timer = setTimeout(() => {
        timer = null;
        if (cancelled || selectedRoomIdRef.current !== targetId) return;
        void loadRoom(targetId, { preserveError: true }).then((status) => {
          if (!cancelled && status !== 'error' && selectedRoomIdRef.current === targetId) {
            scheduleNext();
          }
        });
      }, ACTIVE_DELIVERY_POLL_MS);
    };

    scheduleNext();
    return () => {
      cancelled = true;
      if (timer !== null) clearTimeout(timer);
    };
  }, [loadActive, activeRoom?.roomId, activeDelivery, error?.offersRetry]);

  const rawMentionMatch = activeRoom ? findMentionAutocomplete(draft, caretIndex, activeRoom.members) : null;
  const rawMentionKey = rawMentionMatch
    ? `${rawMentionMatch.tokenStart}:${rawMentionMatch.tokenEnd}:${rawMentionMatch.query}`
    : null;
  const mentionMatch = rawMentionMatch && rawMentionKey !== dismissedMentionKey ? rawMentionMatch : null;
  const clampedMentionIndex = mentionMatch
    ? Math.max(0, Math.min(mentionIndex, mentionMatch.candidates.length - 1))
    : 0;

  const insertMention = (seatName: string) => {
    if (!mentionMatch || !activeRoom) return;
    const completed = applyMentionCompletion(draft, mentionMatch, seatName);
    setDraftForRoom(activeRoom.roomId, completed.draft);
    setCaretIndex(completed.caretIndex);
    setMentionIndex(0);
    setDismissedMentionKey(null);
    requestAnimationFrame(() => {
      const el = textareaRef.current;
      if (el) {
        el.focus();
        el.setSelectionRange(completed.caretIndex, completed.caretIndex);
      }
    });
  };

  const handleOpenManager = async () => {
    const result = await port.openManager();
    if (!result.ok) {
      setError(result.error);
    }
  };

  const handleRetryConnection = async () => {
    if (port.retryConnection) {
      await port.retryConnection();
    }
    await refreshRooms(selectedRoomIdRef.current);
  };

  const handleSend = async () => {
    if (!activeRoom || writesDisabled || currentRoomBusy) return;
    const targetRoomId = activeRoom.roomId;
    const body = (draftsByRoom[targetRoomId] ?? '').trim();
    if (!body) return;
    if (body.length > ROOMS_MAX_BODY_CHARS) {
      setError({
        code: 'reply-too-long',
        message: 'Message exceeds the 20,000-character room limit. Shorten it before sending.',
        disablesWrites: false,
        offersRetry: false,
      });
      return;
    }
    setRoomBusy(targetRoomId, true);
    setNotice(null);
    const result = await port.say(targetRoomId, body, activeRoom.roomRevision);
    setRoomBusy(targetRoomId, false);
    if (!result.ok) {
      setError(result.error);
      if (result.error.refreshSuggested && selectedRoomIdRef.current === targetRoomId) {
        await loadRoom(targetRoomId, { preserveError: true });
      }
      return;
    }
    setDraftForRoom(targetRoomId, '');
    if (selectedRoomIdRef.current === targetRoomId) {
      setCaretIndex(0);
      setError(null);
      if (result.value.unavailable.length > 0) {
        setNotice(`Not in this room: ${result.value.unavailable.map((n) => `@${n}`).join(', ')}. No seats were created.`);
      }
      await loadRoom(targetRoomId);
    }
  };

  const handleStop = async () => {
    if (!activeRoom || currentRoomStopping) return;
    const targetRoomId = activeRoom.roomId;
    setRoomStopping(targetRoomId, true);
    const result = await port.stop(targetRoomId);
    setRoomStopping(targetRoomId, false);
    if (!result.ok) {
      setError(result.error);
      return;
    }
    // F10: Only report stopped when the native coordinator actually stopped a running turn.
    setNotice(
      result.value.stopped
        ? 'Stopped the active room reply.'
        : 'No active reply was running — refreshed the latest room state.',
    );
    if (selectedRoomIdRef.current === targetRoomId) {
      await loadRoom(targetRoomId);
    }
  };

  const handleRetryDelivery = async (deliveryRequestId: string) => {
    if (!activeRoom || writesDisabled || currentRoomBusy) return;
    const targetRoomId = activeRoom.roomId;
    setRoomBusy(targetRoomId, true);
    const result = await port.retryDelivery(targetRoomId, deliveryRequestId, activeRoom.roomRevision);
    setRoomBusy(targetRoomId, false);
    if (!result.ok) {
      setError(result.error);
      if (result.error.refreshSuggested && selectedRoomIdRef.current === targetRoomId) {
        await loadRoom(targetRoomId, { preserveError: true });
      }
      return;
    }
    if (selectedRoomIdRef.current === targetRoomId) {
      setError(null);
      await loadRoom(targetRoomId);
    }
  };

  const handleComposerKeyDown = (event: KeyboardEvent<HTMLTextAreaElement>) => {
    // F12: Check Cmd+Enter / Ctrl+Enter send shortcut BEFORE mention completion so messages
    // ending with `@seat` still send immediately when the owner presses Cmd+Enter.
    if (event.key === 'Enter' && (event.metaKey || event.ctrlKey)) {
      event.preventDefault();
      void handleSend();
      return;
    }
    if (mentionMatch) {
      if (event.key === 'ArrowDown') {
        event.preventDefault();
        setMentionIndex((idx) => (idx + 1) % mentionMatch.candidates.length);
        return;
      }
      if (event.key === 'ArrowUp') {
        event.preventDefault();
        setMentionIndex((idx) => (idx - 1 + mentionMatch.candidates.length) % mentionMatch.candidates.length);
        return;
      }
      if ((event.key === 'Enter' && !event.metaKey && !event.ctrlKey && !event.altKey) || event.key === 'Tab') {
        event.preventDefault();
        insertMention(mentionMatch.candidates[clampedMentionIndex].name);
        return;
      }
      if (event.key === 'Escape') {
        event.preventDefault();
        setDismissedMentionKey(rawMentionKey);
        return;
      }
    }
  };

  return (
    <section className="rooms-workspace" aria-label="Meeting Rooms">
      <aside className="rooms-sidebar" aria-label="Room list">
        <div className="rooms-sidebar-header">
          <h2>Meeting Rooms</h2>
          <div className="rooms-header-actions">
            <button
              type="button"
              className="rooms-button"
              data-rooms-refresh="sidebar"
              onClick={() => void refreshRooms(selectedRoomIdRef.current)}
            >
              Refresh
            </button>
            <button
              type="button"
              className="rooms-button"
              data-rooms-manage-open="sidebar"
              onClick={() => void handleOpenManager()}
            >
              Manage rooms…
            </button>
          </div>
        </div>

        {tree.length === 0 ? (
          <div className="rooms-empty" data-rooms-empty-list="true">
            <p>No meeting rooms yet.</p>
            <button
              type="button"
              className="rooms-button primary"
              data-rooms-manage-open="empty"
              onClick={() => void handleOpenManager()}
            >
              Open Room Manager
            </button>
          </div>
        ) : (
          <ul className="rooms-tree">
            {tree.map(({ room: summary, depth }) => {
              const selected = summary.roomId === selectedRoomId;
              return (
                <li key={summary.roomId} style={{ paddingLeft: `${depth * 14}px` }}>
                  <button
                    type="button"
                    className={`rooms-tree-button${selected ? ' selected' : ''}`}
                    aria-current={selected ? 'true' : undefined}
                    data-room-id={summary.roomId}
                    onClick={() => void loadRoom(summary.roomId)}
                  >
                    <span className="rooms-tree-label">
                      <span>
                        {summary.title}
                        {summary.pendingSubthread && (
                          <span className="rooms-pending-dot" title="Pending subthread waiting for Room Manager review" />
                        )}
                      </span>
                      {summary.domains.length > 0 && (
                        <span className="rooms-domain-list" data-room-domains={summary.roomId}>
                          {summary.domains.map((domain) => (
                            <span key={domain} className="rooms-domain-badge">{domain}</span>
                          ))}
                        </span>
                      )}
                    </span>
                    <span className="rooms-tree-meta">{summary.memberCount}</span>
                  </button>
                </li>
              );
            })}
          </ul>
        )}

        {roomsTruncated && roomsNextCursor && (
          <button
            type="button"
            className="rooms-button"
            data-rooms-load-more="true"
            disabled={loadingMoreRooms}
            onClick={() => void handleLoadMoreRooms()}
          >
            {loadingMoreRooms ? 'Loading…' : 'Load more rooms'}
          </button>
        )}
      </aside>

      <div className="rooms-main">
        {error && (
          <div
            className="rooms-banner"
            role="alert"
            data-rooms-error={error.code}
            data-severity={error.disablesWrites ? 'error' : 'warning'}
          >
            <span>{error.message}</span>
            {error.offersRetry && (
              <button
                type="button"
                className="rooms-button"
                data-rooms-retry-connection="true"
                onClick={() => void handleRetryConnection()}
              >
                Retry
              </button>
            )}
          </div>
        )}

        {notice && (
          <div className="rooms-banner" role="status" data-rooms-notice="true" data-severity="warning">
            <span>{notice}</span>
          </div>
        )}

        {!activeRoom ? (
          <div className="rooms-empty" data-rooms-empty-detail="true">
            <p>
              {selectedRoomId && !error
                ? 'Loading meeting room…'
                : error
                  ? error.message
                  : 'No meeting rooms yet. Open Room Manager to create your first room.'}
            </p>
          </div>
        ) : (
          <>
            <header className="rooms-header">
              <div className="rooms-header-top">
                <div className="rooms-header-title-group">
                  <h3>{activeRoom.title}</h3>
                  {activeRoom.domains.length > 0 && (
                    <span className="rooms-domain-list" data-header-domains="true">
                      {activeRoom.domains.map((domain) => (
                        <span key={domain} className="rooms-domain-badge">{domain}</span>
                      ))}
                    </span>
                  )}
                </div>
                <div className="rooms-header-actions">
                  {budget && (
                    <span
                      className="rooms-budget-badge"
                      data-rooms-budget="true"
                      data-halted={budget.halted ? 'true' : 'false'}
                    >
                      {budget.label}
                    </span>
                  )}
                  <button
                    type="button"
                    className="rooms-button"
                    data-rooms-manage-open="header"
                    onClick={() => void handleOpenManager()}
                  >
                    Manage room…
                  </button>
                </div>
              </div>

              <div className="rooms-roster" aria-label="Room seats">
                {agentMembers.length === 0 ? (
                  <span className="rooms-composer-hint">
                    No agent seats yet — open Room Manager to invite read-only seats.
                  </span>
                ) : (
                  agentMembers.map((member) => (
                    <span key={member.name} className="rooms-seat-pill" data-seat-name={member.name}>
                      <strong>@{member.name}</strong>
                      {member.speaksFor && <span>({member.speaksFor})</span>}
                      {member.lane && <span className="rooms-seat-pill-lane">{member.lane}</span>}
                      {activeRoom.lead === member.name && <span className="rooms-seat-pill-lead">Lead</span>}
                    </span>
                  ))
                )}
              </div>
            </header>

            <div className="rooms-stream" aria-label="Room messages">
              {activeRoom.origin && !activeRoom.intent && (
                <div className="rooms-subthread-card" data-rooms-unconfirmed-subthread="true">
                  <span>
                    This subthread was proposed by @{activeRoom.origin.by} and is paused until you confirm or correct it in Room Manager.
                  </span>
                  <button
                    type="button"
                    className="rooms-button primary"
                    onClick={() => void handleOpenManager()}
                  >
                    Review in Room Manager
                  </button>
                </div>
              )}

              {activeRoom.pendingSubthreads.map((sub) => (
                <div key={sub.roomId} className="rooms-subthread-card" data-pending-subthread={sub.roomId}>
                  <span>
                    Pending subthread “{sub.title}” proposed by @{sub.by}. Review it in Room Manager before it starts.
                  </span>
                  <button
                    type="button"
                    className="rooms-button"
                    onClick={() => void handleOpenManager()}
                  >
                    Review in Room Manager
                  </button>
                </div>
              ))}

              {timeline.length === 0 ? (
                <p className="rooms-composer-hint" data-rooms-empty-messages="true">
                  No messages yet. Mention a seat with @name to start a read-only consultation.
                </p>
              ) : (
                timeline.map((item) => {
                  if (item.kind === 'message') {
                    return (
                      <article
                        key={item.id}
                        className="rooms-message"
                        data-author-kind={item.from.kind}
                        data-message-seq={item.seq}
                      >
                        <div className="rooms-message-meta">
                          <span className="rooms-message-author">
                            {item.from.kind === 'owner' ? 'You' : `@${item.from.name}`}
                          </span>
                          {item.from.lane && <span>{item.from.lane}</span>}
                          {item.to.length > 0 && <span>→ {item.to.map((name) => `@${name}`).join(', ')}</span>}
                        </div>
                        <p className="rooms-message-body">{item.body}</p>
                        {item.unavailable.length > 0 && (
                          <div className="rooms-unavailable-note" data-unavailable-mentions="true">
                            Not in this room: {item.unavailable.map((n) => `@${n}`).join(', ')} (no seat was created).
                          </div>
                        )}
                      </article>
                    );
                  }
                  if (item.kind === 'halted') {
                    return (
                      <div key={item.id} className="rooms-halt-card" role="status" data-rooms-halted="true">
                        <span>{haltedTurnMessage(item.reason, activeRoom.turnBudget)}</span>
                      </div>
                    );
                  }
                  if (item.kind === 'subthread-opened') {
                    return (
                      <div key={item.id} className="rooms-subthread-card">
                        <span>@{item.by} proposed subthread “{item.title}” ({item.childId}).</span>
                      </div>
                    );
                  }
                  return (
                    <div key={item.id} className="rooms-subthread-card">
                      <span>
                        Subthread {item.verdict === 'confirmed' ? 'confirmed' : 'corrected'}
                        {item.note ? `: ${item.note}` : '.'}
                      </span>
                    </div>
                  );
                })
              )}

              {activeRoom.truncated && typeof activeRoom.nextAfterSeq === 'number' && (
                <button
                  type="button"
                  className="rooms-button"
                  data-rooms-load-more-events="true"
                  disabled={loadingMoreEvents}
                  onClick={() => void handleLoadMoreEvents()}
                >
                  {loadingMoreEvents ? 'Loading newer messages…' : 'Load newer messages'}
                </button>
              )}

              {activeRoom.unknownDeliveries.map((item) => {
                const approvalDenied = isApprovalDeniedDelivery(item);
                const retryEligible = canRetryUnknownDelivery(item, activeRoom.members);
                return (
                  <div
                    key={item.deliveryRequestId}
                    className="rooms-interrupted-card"
                    role="alert"
                    data-interrupted-delivery={item.deliveryRequestId}
                  >
                    <span>{interruptedDeliveryMessage(item)}</span>
                    <div className="rooms-header-actions">
                      {approvalDenied && (
                        <button
                          type="button"
                          className="rooms-button primary"
                          data-review-approval={item.deliveryRequestId}
                          onClick={() => void handleOpenManager()}
                        >
                          Review Approval…
                        </button>
                      )}
                      {retryEligible && (
                        <button
                          type="button"
                          className={approvalDenied ? 'rooms-button' : 'rooms-button primary'}
                          data-retry-delivery={item.deliveryRequestId}
                          disabled={writesDisabled || currentRoomBusy}
                          onClick={() => void handleRetryDelivery(item.deliveryRequestId)}
                        >
                          Retry
                        </button>
                      )}
                    </div>
                  </div>
                );
              })}
            </div>

            <form
              className="rooms-composer"
              onSubmit={(event) => {
                event.preventDefault();
                void handleSend();
              }}
            >
              {mentionMatch && (
                <ul className="rooms-mention-popup" role="listbox" aria-label="Mention a seat">
                  {mentionMatch.candidates.map((seat, idx) => (
                    <li key={seat.name}>
                      <button
                        type="button"
                        role="option"
                        className="rooms-mention-option"
                        aria-selected={idx === clampedMentionIndex}
                        onMouseDown={(event) => {
                          event.preventDefault();
                          insertMention(seat.name);
                        }}
                      >
                        <strong>@{seat.name}</strong>
                        {seat.speaksFor ? ` · ${seat.speaksFor}` : ''}
                        {seat.lane ? ` (${seat.lane})` : ''}
                      </button>
                    </li>
                  ))}
                </ul>
              )}

              <textarea
                ref={textareaRef}
                aria-label="Message the meeting room"
                placeholder={agentMembers.length > 0 ? 'Write to the room (use @name to address a seat)…' : 'Add a seat in Room Manager to address participants…'}
                value={draft}
                disabled={writesDisabled || currentRoomBusy}
                onChange={(event) => {
                  setDraftForRoom(activeRoom.roomId, event.target.value);
                  setCaretIndex(event.target.selectionStart ?? event.target.value.length);
                  setMentionIndex(0);
                  setDismissedMentionKey(null);
                }}
                onKeyUp={(event) => setCaretIndex(event.currentTarget.selectionStart ?? draft.length)}
                onClick={(event) => setCaretIndex(event.currentTarget.selectionStart ?? draft.length)}
                onKeyDown={handleComposerKeyDown}
              />

              <div className="rooms-composer-footer">
                <span className="rooms-composer-hint">
                  Read-only room · Cmd+Enter to send
                </span>
                <div className="rooms-header-actions">
                  {(activeDelivery || currentRoomBusy) && (
                    <button
                      type="button"
                      className="rooms-button danger"
                      data-rooms-stop="true"
                      disabled={currentRoomStopping}
                      onClick={() => void handleStop()}
                    >
                      {currentRoomStopping ? 'Stopping…' : 'Stop'}
                    </button>
                  )}
                  <button
                    type="submit"
                    className="rooms-button primary"
                    data-rooms-send="true"
                    disabled={writesDisabled || currentRoomBusy || draft.trim().length === 0}
                  >
                    Send
                  </button>
                </div>
              </div>
            </form>
          </>
        )}
      </div>
    </section>
  );
}
