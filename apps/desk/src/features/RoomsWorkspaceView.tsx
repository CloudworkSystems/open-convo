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

export interface RoomsWorkspaceProps {
  readonly port: RoomsHostPort;
  readonly initialRooms?: readonly RoomSummary[];
  readonly initialRoomsTruncated?: boolean;
  readonly initialRoomsNextCursor?: string | null;
  readonly initialRoom?: RoomDetail | null;
  readonly initialError?: RoomsViewError | null;
  readonly autoLoad?: boolean;
}

export function RoomsWorkspace({
  port,
  initialRooms = [],
  initialRoomsTruncated = false,
  initialRoomsNextCursor = null,
  initialRoom = null,
  initialError = null,
  autoLoad = true,
}: RoomsWorkspaceProps) {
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
  const [busy, setBusy] = useState(false);
  const [stopping, setStopping] = useState(false);
  const [loadingMoreRooms, setLoadingMoreRooms] = useState(false);
  const textareaRef = useRef<HTMLTextAreaElement>(null);
  // F11: Monotonic load sequence & selectedRoomId ref so superseded reads never overwrite a newer room switch.
  const loadSeqRef = useRef(0);
  const selectedRoomIdRef = useRef<string | null>(selectedRoomId);
  selectedRoomIdRef.current = selectedRoomId;

  const draft = selectedRoomId ? (draftsByRoom[selectedRoomId] ?? '') : '';

  const setDraftForRoom = (roomId: string, value: string) => {
    setDraftsByRoom((prev) => ({ ...prev, [roomId]: value }));
  };

  const loadRoom = async (roomId: string, options?: { readonly preserveError?: boolean }) => {
    const seq = ++loadSeqRef.current;
    setSelectedRoomId(roomId);
    selectedRoomIdRef.current = roomId;
    setDismissedMentionKey(null);

    // F3: Follow `nextAfterSeq` so rooms with >50 events always load the latest messages in seq order.
    let combinedEvents: RoomEvent[] = [];
    let latestDetail: RoomDetail | null = null;
    let cursor: number | undefined = undefined;

    for (let page = 0; page < MAX_EVENT_PAGES; page += 1) {
      const result = await port.getRoom(roomId, cursor !== undefined ? { afterSeq: cursor } : undefined);
      if (seq !== loadSeqRef.current) return;
      if (!result.ok) {
        setError(result.error);
        if (room?.roomId !== roomId) {
          setRoom(null);
        }
        return;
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

    if (seq !== loadSeqRef.current || !latestDetail) return;
    setRoom({ ...latestDetail, events: combinedEvents });
    setSelectedRoomId(latestDetail.roomId);
    if (!options?.preserveError) {
      setError(null);
    }
  };

  const refreshRooms = async (preserveId?: string | null) => {
    const result = await port.listRooms();
    if (!result.ok) {
      setError(result.error);
      return;
    }
    setRooms(result.value.rooms);
    setRoomsTruncated(Boolean(result.value.truncated));
    setRoomsNextCursor(result.value.nextCursor ?? null);
    setError(null);
    const targetId = preserveId && result.value.rooms.some((r) => r.roomId === preserveId)
      ? preserveId
      : result.value.rooms[0]?.roomId ?? null;
    setSelectedRoomId(targetId);
    if (targetId) {
      await loadRoom(targetId);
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
    if (!autoLoad) return;
    void refreshRooms(selectedRoomIdRef.current);
  }, [autoLoad]);

  // F2: Refresh room list & selected room when Desk regains focus after native Room Manager edits.
  useEffect(() => {
    if (!autoLoad || typeof window === 'undefined') return;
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
  }, [autoLoad]);

  const tree = buildRoomTree(rooms);
  const agentMembers = room ? room.members.filter((m) => m.kind === 'lane') : [];
  const budget = room ? roomTurnBudgetSummary(room) : null;
  const timeline = room ? extractRoomTimeline(room.events) : [];
  const activeDelivery = Boolean(room && hasActiveDelivery(room));
  const writesDisabled = Boolean(error?.disablesWrites);
  const rawMentionMatch = room ? findMentionAutocomplete(draft, caretIndex, room.members) : null;
  const rawMentionKey = rawMentionMatch
    ? `${rawMentionMatch.tokenStart}:${rawMentionMatch.tokenEnd}:${rawMentionMatch.query}`
    : null;
  const mentionMatch = rawMentionMatch && rawMentionKey !== dismissedMentionKey ? rawMentionMatch : null;
  const clampedMentionIndex = mentionMatch
    ? Math.max(0, Math.min(mentionIndex, mentionMatch.candidates.length - 1))
    : 0;

  const insertMention = (seatName: string) => {
    if (!mentionMatch || !room) return;
    const completed = applyMentionCompletion(draft, mentionMatch, seatName);
    setDraftForRoom(room.roomId, completed.draft);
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
    if (!room || writesDisabled || busy) return;
    const targetRoomId = room.roomId;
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
    setBusy(true);
    setNotice(null);
    const result = await port.say(targetRoomId, body, room.roomRevision);
    setBusy(false);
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
    if (!room || stopping) return;
    const targetRoomId = room.roomId;
    setStopping(true);
    const result = await port.stop(targetRoomId);
    setStopping(false);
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
    if (!room || writesDisabled || busy) return;
    const targetRoomId = room.roomId;
    setBusy(true);
    const result = await port.retryDelivery(targetRoomId, deliveryRequestId, room.roomRevision);
    setBusy(false);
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

        {!room ? (
          <div className="rooms-empty" data-rooms-empty-detail="true">
            <p>{error ? error.message : 'No meeting rooms yet. Open Room Manager to create your first room.'}</p>
          </div>
        ) : (
          <>
            <header className="rooms-header">
              <div className="rooms-header-top">
                <div className="rooms-header-title-group">
                  <h3>{room.title}</h3>
                  {room.domains.length > 0 && (
                    <span className="rooms-domain-list" data-header-domains="true">
                      {room.domains.map((domain) => (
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
                      {room.lead === member.name && <span className="rooms-seat-pill-lead">Lead</span>}
                    </span>
                  ))
                )}
              </div>
            </header>

            <div className="rooms-stream" aria-label="Room messages">
              {room.origin && !room.intent && (
                <div className="rooms-subthread-card" data-rooms-unconfirmed-subthread="true">
                  <span>
                    This subthread was proposed by @{room.origin.by} and is paused until you confirm or correct it in Room Manager.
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

              {room.pendingSubthreads.map((sub) => (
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
                        <span>{haltedTurnMessage(item.reason, room.turnBudget)}</span>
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

              {room.unknownDeliveries.map((item) => {
                const approvalDenied = isApprovalDeniedDelivery(item);
                return (
                  <div
                    key={item.deliveryRequestId}
                    className="rooms-interrupted-card"
                    role="alert"
                    data-interrupted-delivery={item.deliveryRequestId}
                  >
                    <span>{interruptedDeliveryMessage(item)}</span>
                    {approvalDenied ? (
                      <button
                        type="button"
                        className="rooms-button primary"
                        data-review-approval={item.deliveryRequestId}
                        onClick={() => void handleOpenManager()}
                      >
                        Review Approval…
                      </button>
                    ) : (
                      <button
                        type="button"
                        className="rooms-button primary"
                        data-retry-delivery={item.deliveryRequestId}
                        disabled={writesDisabled || busy}
                        onClick={() => void handleRetryDelivery(item.deliveryRequestId)}
                      >
                        Retry
                      </button>
                    )}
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
                disabled={writesDisabled || busy}
                onChange={(event) => {
                  if (room) {
                    setDraftForRoom(room.roomId, event.target.value);
                  }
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
                  {(activeDelivery || busy) && (
                    <button
                      type="button"
                      className="rooms-button danger"
                      data-rooms-stop="true"
                      disabled={stopping}
                      onClick={() => void handleStop()}
                    >
                      {stopping ? 'Stopping…' : 'Stop'}
                    </button>
                  )}
                  <button
                    type="submit"
                    className="rooms-button primary"
                    data-rooms-send="true"
                    disabled={writesDisabled || busy || draft.trim().length === 0}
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
