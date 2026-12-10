import { memo, useCallback, useMemo } from 'react';
import type { KeyboardEvent, MouseEvent, PointerEvent as ReactPointerEvent } from 'react';
import {
  Handle,
  Position,
  ReactFlow,
  ReactFlowProvider,
  type Edge,
  type EdgeProps,
  type Node,
  type NodeProps,
  type OnNodeDrag,
  type OnNodesChange,
  type Viewport,
} from '@xyflow/react';
import '@xyflow/react/dist/base.css';
import './react-flow-canvas.css';
import { FolderIcon } from '../ui/FolderIcon';
import type { FolderIconName } from '../domain/folder-icons';
import {
  canvasConnectorPath,
  nodeAnchor,
  roundedNodePath,
  shapeBounds,
  type CanvasNodeLayout,
  type CanvasView,
} from '../domain/canvas-layout';
import type {
  CanvasNodeKind,
  CanvasScene,
  CanvasSceneEdge,
  CanvasSceneNode,
  SceneActionDescriptor,
} from '../domain/canvas-scene';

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

const ARIA_LABEL_CONFIG = {
  'node.a11yDescription.default': 'Press Enter to open a selected Canvas item, or use arrow keys to move.',
  'node.a11yDescription.keyboardDisabled': 'Press Enter to open a selected Canvas item.',
  'node.a11yDescription.ariaLiveMessage': ({ direction, x, y }: { direction: string; x: number; y: number }) =>
    `Moved Canvas item ${direction} to ${Math.round(x)}, ${Math.round(y)}.`,
  'edge.a11yDescription.default': 'Recorded Canvas relationship',
  'controls.ariaLabel': 'Canvas controls',
  'minimap.ariaLabel': 'Canvas overview',
  'panel.ariaLabel': 'Canvas panel',
};

const NODE_EXTENT: [[number, number], [number, number]] = [[0, 0], [20_000, 20_000]];
const PRO_OPTIONS = { hideAttribution: true };
const bounded = (value: number) => Math.max(0, Math.min(20_000, value));

export interface ReactFlowCanvasProps {
  scene: CanvasScene;
  folderIcons: ReadonlyMap<string, FolderIconName | undefined>;
  view: CanvasView;
  onViewChange: (next: CanvasView) => void;
  spaceHeld: boolean;
  ready: boolean;
  pending: number;
  selectedNodeId: string | null;
  onSelectNode: (id: string) => void;
  onOpenNode: (node: CanvasSceneNode) => void;
  onRenameNode?: (node: CanvasSceneNode, origin: HTMLElement) => void;
  canRenameDomain: boolean;
  canRenameSession: boolean;
  onOpenMenu: (node: CanvasSceneNode, origin: HTMLElement, clientX?: number, clientY?: number) => void;
  onNodeKey: (event: KeyboardEvent<HTMLElement>, node: CanvasSceneNode) => void;
  onChangeNode: (id: string, change: Partial<CanvasNodeLayout>, save?: boolean) => void;
  onDragStart: (node: CanvasSceneNode) => void;
  onDragMove: (id: string, x: number, y: number) => boolean;
  onDragStop: (id: string) => void;
  onBeginResize: (event: ReactPointerEvent<HTMLElement>, node: CanvasSceneNode) => void;
  onMoveResize: (event: ReactPointerEvent<HTMLElement>) => void;
  onEndResize: (event: ReactPointerEvent<HTMLElement>, cancelled?: boolean) => void;
  onCloseMenu: () => void;
  suppressClickRef: { current: boolean };
  dragCancelledRef: { current: boolean };
}

interface EmberNodeData extends Record<string, unknown> {
  sceneNode: CanvasSceneNode;
  folderIcon?: FolderIconName;
  current: boolean;
  ready: boolean;
  pending: number;
  onSelectNode: (id: string) => void;
  onOpenNode: (node: CanvasSceneNode) => void;
  onRenameNode?: (node: CanvasSceneNode, origin: HTMLElement) => void;
  canRename: boolean;
  onOpenMenu: (node: CanvasSceneNode, origin: HTMLElement, clientX?: number, clientY?: number) => void;
  onNodeKey: (event: KeyboardEvent<HTMLElement>, node: CanvasSceneNode) => void;
  onChangeNode: (id: string, change: Partial<CanvasNodeLayout>, save?: boolean) => void;
  onBeginResize: (event: ReactPointerEvent<HTMLElement>, node: CanvasSceneNode) => void;
  onMoveResize: (event: ReactPointerEvent<HTMLElement>) => void;
  onEndResize: (event: ReactPointerEvent<HTMLElement>, cancelled?: boolean) => void;
  onCloseMenu: () => void;
  suppressClickRef: { current: boolean };
}

interface EmberEdgeData extends Record<string, unknown> {
  edge: CanvasSceneEdge;
  sourceGeometry: CanvasNodeLayout;
  targetGeometry: CanvasNodeLayout;
}

type EmberFlowNode = Node<EmberNodeData, 'emberCanvas'>;
type EmberFlowEdge = Edge<EmberEdgeData, 'emberCanvas'>;

const EmberCanvasNode = memo(function EmberCanvasNode({ data }: NodeProps<EmberFlowNode>) {
  const {
    sceneNode: node,
    folderIcon,
    current,
    ready,
    pending,
    onSelectNode,
    onOpenNode,
    onRenameNode,
    canRename,
    onOpenMenu,
    onNodeKey,
    onChangeNode,
    onBeginResize,
    onMoveResize,
    onEndResize,
    onCloseMenu,
    suppressClickRef,
  } = data;

  const geo = node.geometry;
  const rounded = geo.shape === 'square' || geo.shape === 'triangle';
  const clipId = `canvas-clip-${node.id.replace(':', '-')}`;
  const resizeAnchor = nodeAnchor(geo, { x: geo.x + geo.width, y: geo.y + geo.height });
  const localResizeX = resizeAnchor.x - geo.x - 10;
  const localResizeY = resizeAnchor.y - geo.y - 10;

  const handleActionClick = (action: SceneActionDescriptor, origin: HTMLElement) => {
    if (!action.available) return;
    if (action.id === 'open-in-composer') onOpenNode(node);
    else if (action.id === 'rename' && canRename) onRenameNode?.(node, origin);
  };

  const content = (
    <>
      <span className="canvas-node-kind">
        {node.kind === 'domain' && <FolderIcon name={folderIcon} size={13} />}
        {nodeLabels[node.kind]}
        {node.status && <span className="canvas-node-status">{node.status}</span>}
        {(geo.positionLocked || geo.shapeLocked) && (
          <span
            className="canvas-lock-indicator"
            aria-label={`${geo.positionLocked ? 'Position locked' : ''}${geo.positionLocked && geo.shapeLocked ? ', ' : ''}${geo.shapeLocked ? 'Shape locked' : ''}`}
            role="img"
          >
            <svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7" aria-hidden="true">
              <rect x="5" y="10" width="14" height="11" rx="2" />
              <path d="M8 10V7a4 4 0 0 1 8 0v3" />
            </svg>
          </span>
        )}
      </span>
      <span className="canvas-node-title">{node.title}</span>
    </>
  );

  const shared = {
    className: `canvas-node ${node.kind}-node canvas-shape-${geo.shape}${current ? ' current' : ''}`,
    style: {
      clipPath: rounded ? `url(#${clipId})` : undefined,
      padding: geo.shape === 'triangle' ? `${geo.height * 0.4}px ${geo.width * 0.29}px ${geo.height * 0.08}px` : undefined,
    },
    title: `${node.title}\n${node.kind === 'domain' || node.kind === 'session' ? 'Click to select; double-click or Enter to open. ' : ''}Right-click for options; arrow keys move`,
    onContextMenu: (event: MouseEvent<HTMLElement>) => {
      event.preventDefault();
      event.stopPropagation();
      onOpenMenu(node, event.currentTarget, event.clientX, event.clientY);
    },
    onKeyDown: (event: KeyboardEvent<HTMLElement>) => onNodeKey(event, node),
    onPointerDown: (event: ReactPointerEvent<HTMLElement>) => {
      if (event.button === 0) {
        event.currentTarget.focus();
        suppressClickRef.current = false;
        onCloseMenu();
      }
    },
  };

  return (
    <div
      className={`canvas-item${current ? ' current' : ''}`}
      data-node-id={node.id}
      data-record-id={node.recordId}
      data-node-kind={node.kind}
      data-shape={geo.shape}
      data-position-locked={geo.positionLocked}
      data-shape-locked={geo.shapeLocked}
      data-x={geo.x}
      data-y={geo.y}
      data-width={geo.width}
      data-height={geo.height}
    >
      <Handle type="target" position={Position.Left} isConnectable={false} className="canvas-hidden-handle" />
      <Handle type="source" position={Position.Right} isConnectable={false} className="canvas-hidden-handle" />
      <svg
        className="canvas-node-shape-svg"
        viewBox={`0 0 ${geo.width} ${geo.height}`}
        width={geo.width}
        height={geo.height}
        aria-hidden="true"
      >
        {rounded && (
          <defs>
            <clipPath id={clipId} clipPathUnits="objectBoundingBox">
              <path d={roundedNodePath({ ...geo, x: 0, y: 0, width: 1, height: 1 })} />
            </clipPath>
          </defs>
        )}
        {geo.shape === 'circle' ? (
          <circle
            className={`canvas-node-outline ${node.kind}-outline`}
            cx={geo.width / 2}
            cy={geo.height / 2}
            r={geo.width / 2}
          />
        ) : rounded ? (
          <path
            className={`canvas-node-outline ${node.kind}-outline`}
            d={roundedNodePath({ ...geo, x: 0, y: 0 })}
          />
        ) : (
          <rect
            className={`canvas-node-outline ${node.kind}-outline`}
            x={0}
            y={0}
            width={geo.width}
            height={geo.height}
            rx={11}
            ry={11}
          />
        )}
      </svg>

      {node.kind === 'domain' || node.kind === 'session' ? (
        <button
          {...shared}
          type="button"
          tabIndex={0}
          aria-label={`Open ${node.kind === 'domain' ? 'folder' : 'session'} ${node.title}`}
          aria-current={current ? 'true' : undefined}
          aria-describedby="canvas-shortcuts"
          onClick={(event) => {
            // A drag's click may be followed by dblclick in the same sequence.
            // Keep its suppression until the next press.
            if (suppressClickRef.current && event.detail > 0) return;
            if (event.detail === 0) onOpenNode(node);
            else {
              event.currentTarget.focus();
              onSelectNode(node.id);
            }
          }}
          onDoubleClick={() => {
            if (!suppressClickRef.current) onOpenNode(node);
          }}
        >
          {content}
        </button>
      ) : (
        <article {...shared} tabIndex={0} aria-label={`${nodeLabels[node.kind]}: ${node.title}`}>
          {content}
        </article>
      )}

      {current && node.actions.length > 0 && (
        <div
          className="canvas-node-actions nodrag nopan"
          role="group"
          aria-label={`Quick actions for ${node.title}`}
        >
          {node.actions
            .filter((action) => action.id !== 'rename' || canRename)
            .map((action) => (
            <button
              key={action.id}
              type="button"
              className="canvas-action-btn nodrag nopan"
              disabled={!action.available}
              title={action.disabledReason ?? action.label}
              data-action-id={action.id}
              data-approval-required={action.approvalRequired ? 'true' : 'false'}
              onClick={(event) => {
                event.stopPropagation();
                handleActionClick(action, event.currentTarget);
              }}
            >
              {action.label}
            </button>
          ))}
        </div>
      )}

      {!geo.shapeLocked && (
        <button
          type="button"
          className="canvas-resize nodrag nopan"
          style={{ left: localResizeX, top: localResizeY }}
          aria-label={`Resize ${nodeLabels[node.kind].toLowerCase()} ${node.title}`}
          title="Drag to resize; arrow keys resize"
          disabled={!ready || !!pending}
          onPointerDown={(event) => onBeginResize(event, node)}
          onPointerMove={onMoveResize}
          onPointerUp={(event) => onEndResize(event)}
          onPointerCancel={(event) => onEndResize(event, true)}
          onKeyDown={(event) => {
            const amount = event.shiftKey ? 32 : 12;
            const dw = event.key === 'ArrowRight' ? amount : event.key === 'ArrowLeft' ? -amount : 0;
            const dh = event.key === 'ArrowDown' ? amount : event.key === 'ArrowUp' ? -amount : 0;
            if (!dw && !dh) return;
            event.preventDefault();
            event.stopPropagation();
            const equal = geo.shape === 'square' || geo.shape === 'circle';
            onChangeNode(
              node.id,
              shapeBounds(geo.shape, geo.width + (equal ? dw || dh : dw), geo.height + (equal ? dw || dh : dh)),
            );
          }}
        >
          <svg viewBox="0 0 16 16" width="16" height="16" aria-hidden="true">
            <path d="M4 12 12 4M8 12l4-4" fill="none" stroke="currentColor" strokeWidth="1.5" />
          </svg>
        </button>
      )}
    </div>
  );
});

const EmberCanvasEdge = memo(function EmberCanvasEdge({ id, data }: EdgeProps<EmberFlowEdge>) {
  if (!data) return null;
  const path = canvasConnectorPath(data.sourceGeometry, data.targetGeometry);
  return (
    <g className="canvas-links">
      <path
        id={id}
        className="react-flow__edge-path"
        data-source={data.edge.source}
        data-target={data.edge.target}
        data-link-kind={data.edge.kind}
        d={path}
      />
    </g>
  );
});

const NODE_TYPES = { emberCanvas: EmberCanvasNode };
const EDGE_TYPES = { emberCanvas: EmberCanvasEdge };

function ReactFlowCanvasInner(props: ReactFlowCanvasProps) {
  const {
    scene,
    folderIcons,
    view,
    onViewChange,
    spaceHeld,
    ready,
    pending,
    selectedNodeId,
    onSelectNode,
    onOpenNode,
    onRenameNode,
    canRenameDomain,
    canRenameSession,
    onOpenMenu,
    onNodeKey,
    onChangeNode,
    onDragStart,
    onDragMove,
    onDragStop,
    onBeginResize,
    onMoveResize,
    onEndResize,
    onCloseMenu,
    suppressClickRef,
    dragCancelledRef,
  } = props;

  const sceneNodeById = useMemo(
    () => new Map(scene.nodes.map((node) => [node.id, node])),
    [scene.nodes],
  );

  const flowNodes: EmberFlowNode[] = useMemo(
    () =>
      scene.nodes.map((node) => ({
        id: node.id,
        type: 'emberCanvas' as const,
        position: { x: node.geometry.x, y: node.geometry.y },
        width: node.geometry.width,
        height: node.geometry.height,
        style: { width: node.geometry.width, height: node.geometry.height },
        zIndex: selectedNodeId === node.id ? 10 : 0,
        draggable: ready && !pending && !spaceHeld && !node.geometry.positionLocked,
        selectable: true,
        connectable: false,
        deletable: false,
        data: {
          sceneNode: node,
          folderIcon: node.kind === 'domain' ? folderIcons.get(node.recordId) : undefined,
          current: selectedNodeId === node.id,
          ready,
          pending,
          onSelectNode,
          onOpenNode,
          onRenameNode,
          canRename: (node.kind === 'domain' && canRenameDomain) || (node.kind === 'session' && canRenameSession),
          onOpenMenu,
          onNodeKey,
          onChangeNode,
          onBeginResize,
          onMoveResize,
          onEndResize,
          onCloseMenu,
          suppressClickRef,
        },
      })),
    [
      scene.nodes,
      folderIcons,
      selectedNodeId,
      ready,
      pending,
      spaceHeld,
      onSelectNode,
      onOpenNode,
      onRenameNode,
      canRenameDomain,
      canRenameSession,
      onOpenMenu,
      onNodeKey,
      onChangeNode,
      onBeginResize,
      onMoveResize,
      onEndResize,
      onCloseMenu,
      suppressClickRef,
    ],
  );

  const flowEdges: EmberFlowEdge[] = useMemo(() => {
    const out: EmberFlowEdge[] = [];
    for (const edge of scene.edges) {
      const sourceNode = sceneNodeById.get(edge.source);
      const targetNode = sceneNodeById.get(edge.target);
      if (!sourceNode || !targetNode) continue;
      out.push({
        id: edge.id,
        source: edge.source,
        target: edge.target,
        type: 'emberCanvas' as const,
        selectable: false,
        deletable: false,
        data: {
          edge,
          sourceGeometry: sourceNode.geometry,
          targetGeometry: targetNode.geometry,
        },
      });
    }
    return out;
  }, [scene.edges, sceneNodeById]);

  const controlledViewport: Viewport = useMemo(
    () => ({ x: view.x, y: view.y, zoom: view.scale }),
    [view.x, view.y, view.scale],
  );

  const handleViewportChange = useCallback(
    (next: Viewport) => {
      onViewChange({ x: next.x, y: next.y, scale: next.zoom });
    },
    [onViewChange],
  );

  const handleNodesChange: OnNodesChange<EmberFlowNode> = useCallback(
    (changes) => {
      if (dragCancelledRef.current) return;
      for (const change of changes.getByType('position')) {
        if (change.dragging && change.position) {
          const moved = onDragMove(change.id, bounded(change.position.x), bounded(change.position.y));
          if (moved) suppressClickRef.current = true;
        }
      }
    },
    [dragCancelledRef, suppressClickRef, onDragMove],
  );

  const handleNodeDragStart: OnNodeDrag<EmberFlowNode> = useCallback(
    (_event, flowNode) => {
      const sceneNode = sceneNodeById.get(flowNode.id);
      if (!sceneNode) return;
      dragCancelledRef.current = false;
      onDragStart(sceneNode);
    },
    [sceneNodeById, dragCancelledRef, onDragStart],
  );

  const handleNodeDragStop: OnNodeDrag<EmberFlowNode> = useCallback(
    (_event, flowNode) => {
      onDragStop(flowNode.id);
    },
    [onDragStop],
  );

  return (
    <ReactFlow<EmberFlowNode, EmberFlowEdge>
      nodes={flowNodes}
      edges={flowEdges}
      nodeTypes={NODE_TYPES}
      edgeTypes={EDGE_TYPES}
      viewport={controlledViewport}
      onViewportChange={handleViewportChange}
      onNodesChange={handleNodesChange}
      onNodeDragStart={handleNodeDragStart}
      onNodeDragStop={handleNodeDragStop}
      minZoom={0.25}
      maxZoom={3}
      nodeExtent={NODE_EXTENT}
      nodeDragThreshold={0}
      panOnDrag={!spaceHeld}
      zoomOnScroll={false}
      zoomOnDoubleClick={false}
      zoomOnPinch={false}
      zoomActivationKeyCode={null}
      nodesConnectable={false}
      nodesFocusable={false}
      elementsSelectable={true}
      selectNodesOnDrag={false}
      edgesFocusable={false}
      deleteKeyCode={null}
      disableKeyboardA11y={true}
      proOptions={PRO_OPTIONS}
      ariaLabelConfig={ARIA_LABEL_CONFIG}
    />
  );
}

export default function ReactFlowCanvas(props: ReactFlowCanvasProps) {
  return (
    <div className="canvas-flow-host" role="group" aria-label="Recorded workspace relationships">
      <ReactFlowProvider>
        <ReactFlowCanvasInner {...props} />
      </ReactFlowProvider>
    </div>
  );
}
