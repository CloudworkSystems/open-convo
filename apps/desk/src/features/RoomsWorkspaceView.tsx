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
  interruptedDeliveryMessage,
  ROOMS_MAX_BODY_CHARS,
  roomTurnBudgetSummary,
  type RoomDetail,
  type RoomSummary,
  type RoomsViewError,
} from '../domain/rooms';

export interface RoomsWorkspaceProps {
  readonly port: RoomsHostPort;
  readonly initialRooms?: readonly RoomSummary[];
  readonly initialRoom?: RoomDetail | null;
  readonly initialError?: RoomsViewError | null;
  readonly autoLoad?: boolean;
}

export function RoomsWorkspace({
  port,
  initialRooms = [],
  initialRoom = null,
  initialError = null,
  autoLoad = true,
}: RoomsWorkspaceProps) {
  const [rooms, setRooms] = useState<readonly RoomSummary[]>(initialRooms);
  const [selectedRoomId, setSelectedRoomId] = useState<string | null>(initialRoom?.roomId ?? initialRooms[0]?.roomId ?? null);
  const [room, setRoom] = useState<RoomDetail | null>(initialRoom);
  const [error, setError] = useState<RoomsViewError | null>(initialError);
  const [notice, setNotice] = useState<string | null>(null);
  const [draft, setDraft] = useState('');
  const [caretIndex, setCaretIndex] = useState(0);
  const [mentionIndex, setMentionIndex] = useState(0);
  const [dismissedMentionKey, setDismissedMentionKey] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [stopping, setStopping] = useState(false);
  const textareaRef = useRef<HTMLTextAreaElement>(null);

  const loadRoom = async (roomId: string, options?: { readonly preserveError?: boolean }) => {
    const result = await port.getRoom(roomId);
    if (result.ok) {
      setRoom(result.value);
      setSelectedRoomId(result.value.roomId);
      if (!options?.preserveError) {
        setError(null);
      }
    } else {
      setError(result.error);
    }
  };

  const refreshRooms = async (preserveId?: string | null) => {
    const result = await port.listRooms();
    if (!result.ok) {
      setError(result.error);
      return;
    }
    setRooms(result.value.rooms);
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

  useEffect(() => {
    if (!autoLoad) return;
    void refreshRooms(selectedRoomId);
  }, [autoLoad]);

  const tree = buildRoomTree(rooms);
  const agentMembers = room ? room.members.filter((m) => m.kind === 'lane') : [];
  const budget = room ? roomTurnBudgetSummary(room) : null;
  const timeline = room ? extractRoomTimeline(room.events) : [];
  const activeDelivery = Boolean(room && room.pendingDeliveries.length > 0);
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
    if (!mentionMatch) return;
    const completed = applyMentionCompletion(draft, mentionMatch, seatName);
    setDraft(completed.draft);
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
    await refreshRooms(selectedRoomId);
  };

  const handleSend = async () => {
    if (!room || writesDisabled || busy) return;
    const body = draft.trim();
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
    const result = await port.say(room.roomId, body, room.roomRevision);
    setBusy(false);
    if (!result.ok) {
      setError(result.error);
      if (result.error.refreshSuggested) {
        await loadRoom(room.roomId, { preserveError: true });
      }
      return;
    }
    setDraft('');
    setCaretIndex(0);
    setError(null);
    if (result.value.unavailable.length > 0) {
      setNotice(`Not in this room: ${result.value.unavailable.map((n) => `@${n}`).join(', ')}. No seats were created.`);
    }
    await loadRoom(room.roomId);
  };

  const handleStop = async () => {
    if (!room || stopping) return;
    setStopping(true);
    const result = await port.stop(room.roomId);
    setStopping(false);
    if (!result.ok) {
      setError(result.error);
      return;
    }
    setNotice('Stopped the active room reply.');
    await loadRoom(room.roomId);
  };

  const handleRetryDelivery = async (deliveryRequestId: string) => {
    if (!room || writesDisabled || busy) return;
    setBusy(true);
    const result = await port.retryDelivery(room.roomId, deliveryRequestId, room.roomRevision);
    setBusy(false);
    if (!result.ok) {
      setError(result.error);
      if (result.error.refreshSuggested) {
        await loadRoom(room.roomId, { preserveError: true });
      }
      return;
    }
    setError(null);
    await loadRoom(room.roomId);
  };

  const handleComposerKeyDown = (event: KeyboardEvent<HTMLTextAreaElement>) => {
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
      if (event.key === 'Enter' || event.key === 'Tab') {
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
    if (event.key === 'Enter' && (event.metaKey || event.ctrlKey)) {
      event.preventDefault();
      void handleSend();
    }
  };

  return (
    <section className="rooms-workspace" aria-label="Meeting Rooms">
      <aside className="rooms-sidebar" aria-label="Room list">
        <div className="rooms-sidebar-header">
          <h2>Meeting Rooms</h2>
          <button
            type="button"
            className="rooms-button"
            data-rooms-manage-open="sidebar"
            onClick={() => void handleOpenManager()}
          >
            Manage rooms…
          </button>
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

              {room.unknownDeliveries.map((item) => (
                <div
                  key={item.deliveryRequestId}
                  className="rooms-interrupted-card"
                  role="alert"
                  data-interrupted-delivery={item.deliveryRequestId}
                >
                  <span>{interruptedDeliveryMessage(item)}</span>
                  <button
                    type="button"
                    className="rooms-button primary"
                    data-retry-delivery={item.deliveryRequestId}
                    disabled={writesDisabled || busy}
                    onClick={() => void handleRetryDelivery(item.deliveryRequestId)}
                  >
                    Retry
                  </button>
                </div>
              ))}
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
                  setDraft(event.target.value);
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
