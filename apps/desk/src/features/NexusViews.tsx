import { Component, lazy, Suspense, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import type { KeyboardEvent, PointerEvent as ReactPointerEvent, ReactNode } from 'react';
import type { DeskState } from '../domain/types';
import { useDeskRuntime, type TemporaryCanvas } from '../app/runtime';
import { emptyCanvasLayout, shapeBounds, zoomCanvasView, type CanvasLayoutRecord, type CanvasNodeLayout, type CanvasNodeShape, type CanvasView } from '../domain/canvas-layout';
import { buildNeutralCanvasScene, type CanvasNodeKind, type CanvasScene, type CanvasSceneNode } from '../domain/canvas-scene';

const LazyReactFlowCanvas = lazy(() => import('./ReactFlowCanvas'));
const LazySigmaAtlas = lazy(() => import('./SigmaAtlas'));

interface ViewProps {
  state: DeskState;
  onDomain: (id: string) => void;
  onSession: (id: string) => void;
  onDomainRenameRequest?: (id: string, origin: HTMLElement) => void;
  onSessionRenameRequest?: (id: string, origin: HTMLElement) => void;
}

type DeskCanvasNodeKind = 'domain' | 'session' | 'work' | 'note' | 'next-step';
interface CanvasNode extends CanvasNodeLayout {
  id: string;
  recordId: string;
  kind: DeskCanvasNodeKind;
  title: string;
  status?: string;
}
interface CanvasLink { source: string; target: string; kind: 'inside' | 'belongs-to' | 'side-chat-of' }

/** A view of saved records, projected from the neutral CanvasScene without inferring relationships. */
export function buildCanvasScene(state: DeskState, layout = emptyCanvasLayout()): { nodes: CanvasNode[]; links: CanvasLink[]; width: number; height: number } {
  const scene = buildNeutralCanvasScene(state, layout);
  const nodes: CanvasNode[] = scene.nodes
    .filter((node): node is CanvasSceneNode & { kind: DeskCanvasNodeKind } =>
      node.kind === 'domain' || node.kind === 'session' || node.kind === 'work' || node.kind === 'note' || node.kind === 'next-step')
    .map((node) => ({
      ...node.geometry,
      id: node.id,
      recordId: node.recordId,
      kind: node.kind,
      title: node.title,
      ...(node.status !== undefined ? { status: node.status } : {}),
    }));
  const links: CanvasLink[] = scene.edges
    .filter((edge): edge is typeof edge & { kind: CanvasLink['kind'] } =>
      edge.kind === 'inside' || edge.kind === 'belongs-to' || edge.kind === 'side-chat-of')
    .map(({ source, target, kind }) => ({ source, target, kind }));
  return { nodes, links, width: scene.bounds.width, height: scene.bounds.height };
}

const nodeLabels: Record<CanvasNodeKind, string> = {
  domain: 'Folder',
  session: 'Session',
  work: 'Work',
  note: 'Note / idea',
  'next-step': 'Next step',
  room: 'Room',
  plan: 'Plan',
  task: 'Task',
  repo: 'Repository',
};
const shapes: CanvasNodeShape[] = ['rectangle', 'square', 'circle', 'triangle'];
const nodeLayout = (node: CanvasSceneNode): CanvasNodeLayout => ({ ...node.geometry });
const bounded = (value: number) => Math.max(0, Math.min(20_000, value));
interface CanvasMenu { id: string; x: number; y: number; origin: HTMLElement }
interface CanvasGesture {
  pointerId: number;
  capture: HTMLElement;
  clientX: number;
  clientY: number;
  kind: 'pan' | 'resize';
  id?: string;
  initial?: CanvasNodeLayout;
  view: CanvasView;
  moved: boolean;
  previousTemporary?: TemporaryCanvas;
}

interface ActiveDragSession {
  id: string;
  initial: CanvasNodeLayout;
  moved: boolean;
  previousTemporary?: TemporaryCanvas;
}

class CanvasErrorBoundary extends Component<{ children: ReactNode }, { failed: boolean }> {
  override state = { failed: false };
  static getDerivedStateFromError() { return { failed: true }; }
  override render() {
    if (this.state.failed) {
      return <p className="canvas-empty muted" role="alert">Canvas view could not be loaded. Reload to try again.</p>;
    }
    return this.props.children;
  }
}

function CanvasStaticPreview({
  scene,
  selectedNodeId,
  onSelectNode,
  onOpenNode,
  onOpenMenu,
  onNodeKey,
}: {
  scene: CanvasScene;
  selectedNodeId: string | null;
  onSelectNode: (id: string) => void;
  onOpenNode: (node: CanvasSceneNode) => void;
  onOpenMenu: (node: CanvasSceneNode, origin: HTMLElement, clientX?: number, clientY?: number) => void;
  onNodeKey: (event: KeyboardEvent<HTMLElement>, node: CanvasSceneNode) => void;
}) {
  return (
    <div className="canvas-static-preview" role="group" aria-label="Recorded workspace relationships">
      {scene.nodes.map((node) => {
        const current = selectedNodeId === node.id;
        return (
          <div
            key={node.id}
            className={`canvas-item${current ? ' current' : ''}`}
            data-node-id={node.id}
            data-record-id={node.recordId}
            data-node-kind={node.kind}
            data-shape={node.geometry.shape}
            data-position-locked={node.geometry.positionLocked}
            data-shape-locked={node.geometry.shapeLocked}
          >
            {node.kind === 'domain' || node.kind === 'session' ? (
              <button
                type="button"
                className={`canvas-node ${node.kind}-node${current ? ' current' : ''}`}
                aria-label={`Open ${node.kind === 'domain' ? 'folder' : 'session'} ${node.title}`}
                aria-current={current ? 'true' : undefined}
                onClick={(event) => {
                  if (event.detail === 0) onOpenNode(node);
                  else onSelectNode(node.id);
                }}
                onDoubleClick={() => onOpenNode(node)}
                onContextMenu={(event) => {
                  event.preventDefault();
                  event.stopPropagation();
                  onOpenMenu(node, event.currentTarget, event.clientX, event.clientY);
                }}
                onKeyDown={(event) => onNodeKey(event, node)}
              >
                <span className="canvas-node-kind">{nodeLabels[node.kind]}</span>
                <span className="canvas-node-title">{node.title}</span>
              </button>
            ) : (
              <article
                className={`canvas-node ${node.kind}-node${current ? ' current' : ''}`}
                tabIndex={0}
                aria-label={`${nodeLabels[node.kind]}: ${node.title}`}
                onContextMenu={(event) => {
                  event.preventDefault();
                  event.stopPropagation();
                  onOpenMenu(node, event.currentTarget, event.clientX, event.clientY);
                }}
                onKeyDown={(event) => onNodeKey(event, node)}
              >
                <span className="canvas-node-kind">{nodeLabels[node.kind]}</span>
                <span className="canvas-node-title">{node.title}</span>
              </article>
            )}
          </div>
        );
      })}
    </div>
  );
}

/** Reads workspace identities and keeps geometry in the selected runtime. */
export function Canvas({ state, onDomain, onSession, onDomainRenameRequest, onSessionRenameRequest }: ViewProps) {
  const runtime = useDeskRuntime();
  const repository = runtime.canvas;
  const visit = runtime.canvasVisit;
  const [layout, setLayout] = useState(() => visit.temporary?.layout ?? emptyCanvasLayout());
  const layoutRef = useRef(layout);
  const revision = useRef(visit.temporary?.revision ?? 0);
  const [ready, setReady] = useState(!!visit.temporary);
  const readyRef = useRef(ready);
  const [warning, setWarning] = useState<string | null>(visit.temporary?.warning ?? null);
  const warningRef = useRef<string | null>(visit.temporary?.warning ?? null);
  const [pending, setPending] = useState(visit.temporary?.pending ?? 0);
  const pendingRef = useRef(visit.temporary?.pending ?? 0);
  const [editing, setEditing] = useState(false);
  const epoch = useRef(0);
  const tail = useRef(Promise.resolve());
  const mounted = useRef(true);
  const [view, setView] = useState<CanvasView>({ x: 0, y: 0, scale: 1 });
  const viewRef = useRef(view);
  const [spaceHeld, setSpaceHeld] = useState(false);
  const spaceRef = useRef(false);
  const [expanded, setExpanded] = useState(false);
  // Map selection is local to this view; opening a record still uses the
  // shared navigation callbacks and does not create another workspace identity.
  const [selectedNodeId, setSelectedNodeId] = useState<string | null>(() => state.selection.sessionId
    ? `session:${state.selection.sessionId}` : state.selection.goalId ? `domain:${state.selection.goalId}` : null);
  const [menu, setMenu] = useState<CanvasMenu | null>(null);
  const section = useRef<HTMLElement>(null);
  const viewport = useRef<HTMLDivElement>(null);
  const fullscreenButton = useRef<HTMLButtonElement>(null);
  const menuRef = useRef<HTMLDivElement>(null);
  const gesture = useRef<CanvasGesture | null>(null);
  const dragSession = useRef<ActiveDragSession | null>(null);
  const dragCancelled = useRef(false);
  const suppressClick = useRef(false);
  const scene = useMemo(() => buildNeutralCanvasScene(state, layout), [state, layout]);
  const folderIcons = useMemo(
    () => new Map(state.goals.map((folder) => [folder.id, folder.icon])),
    [state.goals],
  );
  const points = useMemo(() => new Map(scene.nodes.map((node) => [node.id, node])), [scene.nodes]);
  const menuNode = menu && points.get(menu.id);

  useEffect(() => {
    setSelectedNodeId(state.selection.sessionId ? `session:${state.selection.sessionId}`
      : state.selection.goalId ? `domain:${state.selection.goalId}` : null);
  }, [state.selection.goalId, state.selection.sessionId]);

  useEffect(() => {
    mounted.current = true;
    let stopped = false;
    const refresh = async () => {
      if (visit.temporary) {
        layoutRef.current = visit.temporary.layout;
        revision.current = visit.temporary.revision;
        pendingRef.current = visit.temporary.pending;
        warningRef.current = visit.temporary.warning;
        setLayout(visit.temporary.layout); setPending(visit.temporary.pending); setWarning(visit.temporary.warning); readyRef.current = true; setReady(true);
        return;
      }
      if (warningRef.current || pendingRef.current || gesture.current || dragSession.current) return;
      const before = epoch.current;
      const loaded = await repository.loadLatest();
      if (stopped || !runtime.isActive() || before !== epoch.current || pendingRef.current || gesture.current || dragSession.current) return;
      layoutRef.current = loaded.layout;
      revision.current = loaded.layout.revision;
      setLayout(loaded.layout);
      warningRef.current = loaded.warning;
      setWarning(loaded.warning);
      readyRef.current = true; setReady(true);
    };
    void refresh();
    const temporaryChanged = () => {
      if (!visit.temporary) { readyRef.current = false; setReady(false); }
      pendingRef.current = visit.temporary?.pending ?? 0;
      setPending(pendingRef.current);
      void refresh();
    };
    visit.listeners.add(temporaryChanged);
    const unsubscribe = repository.subscribe(() => { void refresh(); });
    const visible = () => { if (document.visibilityState === 'visible') void refresh(); };
    window.addEventListener('focus', refresh);
    document.addEventListener('visibilitychange', visible);
    return () => {
      stopped = true;
      mounted.current = false;
      unsubscribe();
      visit.listeners.delete(temporaryChanged);
      if (dragSession.current) cancelDragSession();
      if (gesture.current) cancelGesture();
      window.removeEventListener('focus', refresh);
      document.removeEventListener('visibilitychange', visible);
    };
  }, [repository]);

  useEffect(() => {
    if (!menu) return;
    menuRef.current?.querySelector<HTMLElement>('[role^="menuitem"]')?.focus();
    const outside = (event: globalThis.PointerEvent) => {
      if (!menuRef.current?.contains(event.target as Node)) setMenu(null);
    };
    document.addEventListener('pointerdown', outside);
    return () => document.removeEventListener('pointerdown', outside);
  }, [menu]);

  useEffect(() => {
    const release = () => { spaceRef.current = false; setSpaceHeld(false); };
    const keyReleased = (event: globalThis.KeyboardEvent) => { if (event.key === ' ') release(); };
    window.addEventListener('blur', release);
    window.addEventListener('keyup', keyReleased);
    const changed = () => {
      if (!document.fullscreenElement) {
        setExpanded(false);
        // Native browser Escape may leave fullscreen before Rename receives
        // the key; that browser exit keeps the editor open. Preserve its focus
        // and let the shared dialog handle Cancel, Save and later Escape.
        if (!document.querySelector('[role="dialog"][aria-modal="true"]')) fullscreenButton.current?.focus();
      }
    };
    document.addEventListener('fullscreenchange', changed);
    return () => {
      window.removeEventListener('blur', release);
      window.removeEventListener('keyup', keyReleased);
      document.removeEventListener('fullscreenchange', changed);
      if (document.fullscreenElement === section.current) void document.exitFullscreen().catch(() => undefined);
    };
  }, []);

  const showLayout = (next: CanvasLayoutRecord) => { layoutRef.current = next; setLayout(next); };
  const changeNode = (id: string, change: Partial<CanvasNodeLayout>, save = true, retainDraft = false) => {
    const node = buildNeutralCanvasScene(state, layoutRef.current).nodes.find((item) => item.id === id);
    if (!node || !readyRef.current || pendingRef.current) return;
    const next = { ...layoutRef.current, nodes: { ...layoutRef.current.nodes, [id]: { ...nodeLayout(node), ...change } } };
    showLayout(next);
    if (save) persist(next);
    else if (retainDraft || gesture.current?.moved) { visit.retain({ layout: next, warning: warningRef.current, revision: revision.current, pending: 0 }); setEditing(true); }
  };
  const persist = (next: CanvasLayoutRecord) => {
    epoch.current += 1;
    if (warningRef.current) { visit.retain({ layout: next, warning: warningRef.current, revision: revision.current, pending: 0 }); return; }
    pendingRef.current += 1;
    setPending(pendingRef.current);
    visit.retain({ layout: next, warning: null, revision: revision.current, pending: pendingRef.current });
    tail.current = tail.current.then(async () => {
      const result = await repository.save(next, revision.current);
      if (!runtime.isActive()) return;
      if (result.kind === 'saved') revision.current = result.layout.revision;
      else warningRef.current = result.warning;
      pendingRef.current -= 1;
      visit.retain(result.kind === 'saved' ? undefined : { layout: next, warning: result.warning, revision: revision.current, pending: 0 });
      if (mounted.current) {
        setPending(pendingRef.current);
        if (result.kind === 'failed') setWarning(result.warning);
      }
    });
  };
  const updateView = useCallback((next: CanvasView) => { viewRef.current = next; setView(next); }, []);
  const zoom = (scale: number, point?: { x: number; y: number }) => {
    const bounds = viewport.current?.getBoundingClientRect();
    const center = point ?? { x: (bounds?.width ?? 800) / 2, y: (bounds?.height ?? 500) / 2 };
    updateView(zoomCanvasView(viewRef.current, center, scale));
  };
  useEffect(() => {
    const element = viewport.current;
    if (!element) return;
    const wheel = (event: WheelEvent) => {
      if (!event.metaKey && !event.ctrlKey) return;
      event.preventDefault();
      const bounds = element.getBoundingClientRect();
      const delta = event.deltaY * (event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? bounds.height : 1);
      updateView(zoomCanvasView(viewRef.current, { x: event.clientX - bounds.left, y: event.clientY - bounds.top }, viewRef.current.scale * Math.exp(-delta * .002)));
    };
    element.addEventListener('wheel', wheel, { passive: false });
    return () => element.removeEventListener('wheel', wheel);
  }, []);

  const toggleFullscreen = async () => {
    if (expanded) {
      if (document.fullscreenElement === section.current) await document.exitFullscreen().catch(() => undefined);
      setExpanded(false);
      fullscreenButton.current?.focus();
      return;
    }
    setExpanded(true);
    // A denied/unsupported browser API still gives a reversible full-window view.
    try { await section.current?.requestFullscreen?.(); } catch { /* Full-window fallback remains active. */ }
    viewport.current?.focus();
  };
  const openMenu = (node: CanvasSceneNode, origin: HTMLElement, clientX?: number, clientY?: number) => {
    const bounds = origin.getBoundingClientRect();
    setMenu({ id: node.id, origin, x: Math.max(8, Math.min(clientX ?? bounds.left + 12, window.innerWidth - 240)), y: Math.max(8, Math.min(clientY ?? bounds.top + 12, window.innerHeight - 355)) });
  };
  const closeMenu = (restore = true) => { if (restore) menu?.origin.focus(); setMenu(null); };
  const openNode = (node: CanvasSceneNode) => {
    closeMenu(false);
    if (node.kind === 'domain') onDomain(node.recordId);
    else if (node.kind === 'session') onSession(node.recordId);
  };
  const renameNode = (node: CanvasSceneNode, origin: HTMLElement) => {
    closeMenu(false);
    if (node.kind === 'domain') onDomainRenameRequest?.(node.recordId, origin);
    else if (node.kind === 'session') onSessionRenameRequest?.(node.recordId, origin);
  };
  const begin = (event: ReactPointerEvent<HTMLElement>, kind: CanvasGesture['kind'], node?: CanvasSceneNode) => {
    if (event.button !== 0 || (kind !== 'pan' && (!readyRef.current || !!pendingRef.current))) return;
    if (spaceRef.current) kind = 'pan';
    if (kind === 'resize' && node?.geometry.shapeLocked) return;
    event.preventDefault();
    event.stopPropagation();
    event.currentTarget.focus();
    event.currentTarget.setPointerCapture(event.pointerId);
    gesture.current = { pointerId: event.pointerId, capture: event.currentTarget, clientX: event.clientX, clientY: event.clientY, kind, id: node?.id, initial: node && nodeLayout(node), view: viewRef.current, moved: false, previousTemporary: visit.temporary };
    suppressClick.current = false;
    setMenu(null);
  };
  const move = (event: ReactPointerEvent<HTMLElement>) => {
    const active = gesture.current;
    if (!active || active.pointerId !== event.pointerId) return;
    const dx = event.clientX - active.clientX;
    const dy = event.clientY - active.clientY;
    if (!active.moved && Math.hypot(dx, dy) < 4) return;
    active.moved = true;
    suppressClick.current = true;
    if (active.kind === 'pan') updateView({ ...active.view, x: active.view.x + dx, y: active.view.y + dy });
    else if (active.id && active.initial) {
      const start = active.initial;
      const rx = dx / active.view.scale;
      const ry = dy / active.view.scale;
      const side = Math.abs(rx) >= Math.abs(ry) ? rx : ry;
      const equal = start.shape === 'square' || start.shape === 'circle';
      changeNode(active.id, shapeBounds(start.shape, start.width + (equal ? side : rx), start.height + (equal ? side : ry)), false);
    }
  };
  const cancelDragSession = () => {
    const active = dragSession.current;
    if (!active) return;
    dragSession.current = null;
    dragCancelled.current = true;
    changeNode(active.id, active.initial, false);
    setEditing(false);
    visit.retain(active.previousTemporary);
  };
  const cancelGesture = () => {
    const active = gesture.current;
    if (!active) return;
    gesture.current = null;
    if (active.capture.hasPointerCapture(active.pointerId)) active.capture.releasePointerCapture(active.pointerId);
    if (active.kind === 'pan') updateView(active.view);
    else if (active.id && active.initial) changeNode(active.id, active.initial, false);
    suppressClick.current = active.moved;
    setEditing(false);
    visit.retain(active.previousTemporary);
  };
  const end = (event: ReactPointerEvent<HTMLElement>, cancelled = false) => {
    const active = gesture.current;
    if (!active || active.pointerId !== event.pointerId) return;
    if (cancelled) { cancelGesture(); return; }
    gesture.current = null;
    setEditing(false);
    if (event.currentTarget.hasPointerCapture(event.pointerId)) event.currentTarget.releasePointerCapture(event.pointerId);
    if (active.moved && active.kind !== 'pan') {
      persist(layoutRef.current);
    }
  };
  const handleNodeDragStart = (node: CanvasSceneNode) => {
    if (!readyRef.current || pendingRef.current || node.geometry.positionLocked) return;
    dragSession.current = { id: node.id, initial: nodeLayout(node), moved: false, previousTemporary: visit.temporary };
    setMenu(null);
  };
  const handleNodeDragMove = (id: string, x: number, y: number): boolean => {
    const active = dragSession.current;
    if (dragCancelled.current || !active || active.id !== id) return false;
    if (!active.moved) {
      const distancePx = Math.hypot(x - active.initial.x, y - active.initial.y) * viewRef.current.scale;
      if (distancePx < 4) return false;
      active.moved = true;
    }
    changeNode(id, { x, y }, false, true);
    return true;
  };
  const handleNodeDragStop = (id: string) => {
    const cancelled = dragCancelled.current;
    dragCancelled.current = false;
    const active = dragSession.current;
    dragSession.current = null;
    setEditing(false);
    if (!cancelled && active && active.id === id && active.moved && !active.initial.positionLocked) {
      persist(layoutRef.current);
    }
  };
  const nodeKey = (event: KeyboardEvent<HTMLElement>, node: CanvasSceneNode) => {
    if (event.key === 'ContextMenu' || (event.key === 'F10' && event.shiftKey)) {
      event.preventDefault(); event.stopPropagation(); openMenu(node, event.currentTarget); return;
    }
    if (event.altKey || event.ctrlKey || event.metaKey || spaceRef.current || node.geometry.positionLocked || !readyRef.current) return;
    const directions: Record<string, [number, number]> = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] };
    const direction = directions[event.key];
    if (!direction) return;
    event.preventDefault(); event.stopPropagation();
    const step = event.shiftKey ? 32 : 12;
    changeNode(node.id, { x: bounded(node.geometry.x + direction[0] * step), y: bounded(node.geometry.y + direction[1] * step) });
  };
  const viewportKey = (event: KeyboardEvent<HTMLElement>) => {
    if (expanded && !menu && event.key === 'Tab') {
      const controls = [...(section.current?.querySelectorAll<HTMLElement>('button:not(:disabled), [tabindex="0"]') ?? [])].filter((element) => element.getClientRects().length);
      const index = controls.indexOf(document.activeElement as HTMLElement);
      if (event.shiftKey && index <= 0) { event.preventDefault(); controls.at(-1)?.focus(); }
      else if (!event.shiftKey && index === controls.length - 1) { event.preventDefault(); controls[0]?.focus(); }
    }
    if (event.key === ' ' && !menu && (event.target === viewport.current || (event.target as HTMLElement).closest('.canvas-node, .canvas-resize'))) { event.preventDefault(); spaceRef.current = true; setSpaceHeld(true); }
    if ((event.metaKey || event.ctrlKey) && (event.key === '+' || event.key === '=' || event.key === '-')) {
      event.preventDefault(); zoom(viewRef.current.scale * (event.key === '-' ? 1 / 1.2 : 1.2));
    }
    if (event.key === 'Escape') {
      if (menu) closeMenu();
      else if (dragSession.current) cancelDragSession();
      else if (gesture.current) cancelGesture();
      else if (expanded) void toggleFullscreen();
    }
  };
  const menuKey = (event: KeyboardEvent<HTMLDivElement>) => {
    if (event.key === 'Escape' || event.key === 'Tab') { event.preventDefault(); closeMenu(); return; }
    const items = [...event.currentTarget.querySelectorAll<HTMLButtonElement>('[role^="menuitem"]:not(:disabled)')];
    const current = items.indexOf(document.activeElement as HTMLButtonElement);
    const next = event.key === 'ArrowDown' ? (current + 1) % items.length : event.key === 'ArrowUp' ? (current + items.length - 1) % items.length : event.key === 'Home' ? 0 : event.key === 'End' ? items.length - 1 : -1;
    if (next >= 0) { event.preventDefault(); items[next]?.focus(); }
  };

  return <section ref={section} className={`nexus-canvas${expanded ? ' canvas-expanded' : ''}`} aria-label="Canvas" data-preview-refresh-hold={pending || editing || visit.temporary ? 'canvas-layout' : undefined} onKeyDown={viewportKey} onKeyUp={(event) => { if (event.key === ' ') { spaceRef.current = false; setSpaceHeld(false); } }}>
    <div className="canvas-toolbar" role="toolbar" aria-label="Canvas view controls">
      <span className="canvas-toolbar-title">Cloudwork Canvas</span>
      <div className="canvas-zoom-controls">
        <button type="button" aria-label="Zoom out" title="Zoom out (⌘ / Ctrl −)" onClick={() => zoom(viewRef.current.scale / 1.2)} disabled={view.scale <= .25}>−</button>
        <output aria-live="polite" aria-label="Canvas zoom">{Math.round(view.scale * 100)}%</output>
        <button type="button" aria-label="Zoom in" title="Zoom in (⌘ / Ctrl +)" onClick={() => zoom(viewRef.current.scale * 1.2)} disabled={view.scale >= 3}>+</button>
        <button type="button" className="canvas-fit" onClick={() => {
          const bounds = viewport.current?.getBoundingClientRect();
          const scale = Math.max(.25, Math.min(1, ((bounds?.width ?? 800) - 40) / scene.bounds.width, ((bounds?.height ?? 500) - 40) / scene.bounds.height));
          updateView({ x: 20, y: 20, scale });
        }}>Fit</button>
      </div>
      <button ref={fullscreenButton} type="button" className="canvas-fullscreen" aria-label={expanded ? 'Exit fullscreen Canvas' : 'Fullscreen Canvas'} title={expanded ? 'Exit fullscreen (Esc)' : 'Fullscreen Canvas'} onClick={() => { void toggleFullscreen(); }}>
        <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7" aria-hidden="true"><path d={expanded ? 'M4 9h5V4M15 4v5h5M20 15h-5v5M9 20v-5H4' : 'M9 4H4v5M15 4h5v5M20 15v5h-5M9 20H4v-5'} /></svg>
      </button>
    </div>
    <div ref={viewport} className={`canvas-map${spaceHeld ? ' canvas-hand' : ''}`} tabIndex={0} aria-label="Canvas viewport" aria-describedby="canvas-shortcuts"
      onPointerDownCapture={(event) => { if (spaceRef.current && event.button === 0) begin(event, 'pan'); }}
      onPointerMove={move} onPointerUp={(event) => end(event)} onPointerCancel={(event) => end(event, true)} onLostPointerCapture={() => { if (gesture.current) cancelGesture(); }}>
      <CanvasErrorBoundary>
        <Suspense fallback={
          <CanvasStaticPreview
            scene={scene}
            selectedNodeId={selectedNodeId}
            onSelectNode={setSelectedNodeId}
            onOpenNode={openNode}
            onOpenMenu={openMenu}
            onNodeKey={nodeKey}
          />
        }>
          <LazyReactFlowCanvas
            scene={scene}
            folderIcons={folderIcons}
            view={view}
            onViewChange={updateView}
            spaceHeld={spaceHeld}
            ready={ready}
            pending={pending}
            selectedNodeId={selectedNodeId}
            onSelectNode={setSelectedNodeId}
            onOpenNode={openNode}
            onRenameNode={renameNode}
            canRenameDomain={Boolean(onDomainRenameRequest)}
            canRenameSession={Boolean(onSessionRenameRequest)}
            onOpenMenu={openMenu}
            onNodeKey={nodeKey}
            onChangeNode={(id, change, save) => changeNode(id, change, save)}
            onDragStart={handleNodeDragStart}
            onDragMove={handleNodeDragMove}
            onDragStop={handleNodeDragStop}
            onBeginResize={(event, node) => begin(event, 'resize', node)}
            onMoveResize={move}
            onEndResize={end}
            onCloseMenu={() => setMenu(null)}
            suppressClickRef={suppressClick}
            dragCancelledRef={dragCancelled}
          />
        </Suspense>
      </CanvasErrorBoundary>
      {!scene.nodes.length && <p className="canvas-empty muted">Create a folder or session in Navigator to begin a map.</p>}
    </div>
    <div className="canvas-footer"><span id="canvas-shortcuts">Click to select · Double-click or Enter to open · ⌘ / Ctrl + scroll to zoom · Hold Space and drag to pan · Right-click an item for options</span>{warning && visit.temporary && <button type="button" className="canvas-reload" onClick={() => window.location.reload()}>Reload saved layout</button>}<span className="canvas-save-status" role="status">{warning ?? (editing ? 'Editing Canvas layout…' : pending ? 'Saving Canvas layout…' : ready ? layout.revision > 0 ? runtime.mode === 'native-proof' ? 'Canvas layout kept for this visit' : 'Canvas layout saved in this browser' : 'Canvas layout ready' : 'Loading Canvas layout…')}</span></div>
    {menu && menuNode && <div ref={menuRef} className="canvas-context-menu" role="menu" aria-label={`Canvas options for ${menuNode.title}`} style={{ left: menu.x, top: menu.y }} onKeyDown={menuKey}>
      {(menuNode.kind === 'domain' || menuNode.kind === 'session') && <button type="button" role="menuitem" onClick={() => openNode(menuNode)}>Open</button>}
      {(menuNode.kind === 'domain' && onDomainRenameRequest || menuNode.kind === 'session' && onSessionRenameRequest) && <button type="button" role="menuitem" onClick={() => {
        const origin = menu.origin; const id = menuNode.recordId; const kind = menuNode.kind;
        closeMenu(false);
        if (kind === 'domain') onDomainRenameRequest?.(id, origin); else onSessionRenameRequest?.(id, origin);
      }}>Rename…</button>}
      <button type="button" role="menuitemcheckbox" aria-checked={menuNode.geometry.positionLocked} disabled={!ready || !!pending} onClick={() => { changeNode(menuNode.id, { positionLocked: !menuNode.geometry.positionLocked }); closeMenu(); }}>{menuNode.geometry.positionLocked ? 'Unlock position' : 'Lock position'}</button>
      <button type="button" role="menuitemcheckbox" aria-checked={menuNode.geometry.shapeLocked} disabled={!ready || !!pending} onClick={() => { changeNode(menuNode.id, { shapeLocked: !menuNode.geometry.shapeLocked }); closeMenu(); }}>{menuNode.geometry.shapeLocked ? 'Unlock shape' : 'Lock shape'}</button>
      <div className="canvas-menu-label">Shape</div>
      {shapes.map((shape) => <button key={shape} type="button" role="menuitemradio" aria-checked={menuNode.geometry.shape === shape} disabled={!ready || !!pending || menuNode.geometry.shapeLocked} onClick={() => {
        changeNode(menuNode.id, { shape, ...shapeBounds(shape, menuNode.geometry.width, menuNode.geometry.height) }); closeMenu();
      }}>{shape[0].toUpperCase() + shape.slice(1)}</button>)}
    </div>}
  </section>;
}

class AtlasErrorBoundary extends Component<{ children: ReactNode }, { failed: boolean }> {
  override state = { failed: false };
  static getDerivedStateFromError() { return { failed: true }; }
  override render() {
    if (this.state.failed) {
      return (
        <section className="nexus-atlas" aria-label="Atlas">
          <div className="nexus-view-intro">
            <span className="eyebrow">CLOUDWORK ATLAS · SAMPLE WIKI</span>
            <h2>Interactive knowledge graph (2D-first, 3D-ready)</h2>
            <p role="alert">Atlas view could not be loaded. Reload to try again.</p>
          </div>
        </section>
      );
    }
    return this.props.children;
  }
}

export function Atlas({ state, onDomain, onSession }: ViewProps) {
  return (
    <AtlasErrorBoundary>
      <Suspense
        fallback={
          <section className="nexus-atlas" aria-label="Atlas" data-atlas-mode="loading">
            <div className="nexus-view-intro">
              <span className="eyebrow">CLOUDWORK ATLAS · SAMPLE WIKI</span>
              <h2>Interactive knowledge graph (2D-first, 3D-ready)</h2>
              <p>Loading local sample wiki and workspace knowledge graph…</p>
            </div>
          </section>
        }
      >
        <LazySigmaAtlas state={state} onDomain={onDomain} onSession={onSession} />
      </Suspense>
    </AtlasErrorBoundary>
  );
}
