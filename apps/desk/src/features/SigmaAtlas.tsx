import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import Graph from 'graphology';
import forceAtlas2 from 'graphology-layout-forceatlas2';
import type Sigma from 'sigma';
import type { DeskState } from '../domain/types';
import {
  buildAtlasScene,
  type AtlasHealthFlag,
  type AtlasNodeKind,
  type AtlasSceneEdge,
  type AtlasSceneNode,
} from '../domain/atlas-scene';
import { SAMPLE_ATLAS_REPAIRS, SAMPLE_ATLAS_WIKI } from '../content/atlas-sample';
import './sigma-atlas.css';

export const ATLAS_FALLBACK_NOTICE =
  'Interactive graph view is unavailable on this screen. Showing the list and link health view instead.';

export interface SigmaAtlasProps {
  state: DeskState;
  onDomain: (id: string) => void;
  onSession: (id: string) => void;
}

type AtlasFilter = 'all' | 'broken' | 'orphan' | 'duplicate' | 'too-long' | 'conflict' | 'desk';

interface GraphNodeAttrs {
  x: number;
  y: number;
  size: number;
  color: string;
  label: string;
  shape: 'circle' | 'square' | 'diamond' | 'triangle';
}

interface GraphEdgeAttrs {
  color: string;
  plainColor: string;
  size: number;
  dashSize: number;
  gapSize: number;
}

interface AtlasThemeColors {
  theme: 'dark' | 'light';
  labelColor: string;
  backdropColor: string;
  backdropBorderColor: string;
  backdropShadowColor: string;
  accentColor: string;
  dimmedColor: string;
}

interface AtlasContextMenuState {
  nodeId: string;
  x: number;
  y: number;
}

const DARK_THEME_FALLBACK: AtlasThemeColors = {
  theme: 'dark',
  labelColor: '#f7f2ee',
  backdropColor: '#2b2320',
  backdropBorderColor: 'rgba(247, 242, 238, 0.24)',
  backdropShadowColor: 'rgba(0, 0, 0, 0.55)',
  accentColor: '#e87954',
  dimmedColor: '#4e443e',
};

const LIGHT_THEME_FALLBACK: AtlasThemeColors = {
  theme: 'light',
  labelColor: '#17110E',
  backdropColor: '#EEE4DA',
  backdropBorderColor: 'rgba(23, 17, 14, 0.24)',
  backdropShadowColor: 'rgba(23, 17, 14, 0.18)',
  accentColor: '#c4493b',
  dimmedColor: '#cfc9be',
};

const KIND_LABELS: Record<AtlasNodeKind, string> = {
  'wiki-note': 'Wiki note',
  'wiki-folder': 'Wiki folder',
  'missing-target': 'Missing target',
  domain: 'Folder',
  session: 'Session',
  room: 'Room',
  plan: 'Plan',
  task: 'Task',
  work: 'Work',
  'synthesis-thread': 'Synthesis',
  artifact: 'Artifact',
  repo: 'Repository',
};

const FLAG_LABELS: Record<AtlasHealthFlag, string> = {
  'missing-target': 'Missing target',
  orphan: 'Orphan',
  duplicate: 'Duplicate',
  'too-long': 'Too long',
  conflict: 'Conflict',
};

function isSigmaParsableColor(value: string): boolean {
  return value.startsWith('#') || value.startsWith('rgb');
}

function readAtlasThemeColors(element: HTMLElement | null): AtlasThemeColors {
  const themedRoot = element?.closest?.('[data-theme]') ?? (typeof document !== 'undefined' ? document.documentElement : null);
  const rawTheme = themedRoot?.getAttribute?.('data-theme');
  const theme: 'dark' | 'light' = rawTheme === 'light' ? 'light' : 'dark';
  const fallback = theme === 'light' ? LIGHT_THEME_FALLBACK : DARK_THEME_FALLBACK;
  if (!element || typeof window === 'undefined' || typeof window.getComputedStyle !== 'function') {
    return fallback;
  }
  const style = window.getComputedStyle(element);
  const pick = (token: string, defaultColor: string) => {
    const value = style.getPropertyValue(token).trim();
    return isSigmaParsableColor(value) ? value : defaultColor;
  };
  return {
    theme,
    labelColor: pick('--tca-text-primary', fallback.labelColor),
    backdropColor: pick('--tca-surface-2', fallback.backdropColor),
    backdropBorderColor: pick('--tca-border-default', fallback.backdropBorderColor),
    backdropShadowColor: fallback.backdropShadowColor,
    accentColor: pick('--tca-accent-strong', fallback.accentColor),
    dimmedColor: fallback.dimmedColor,
  };
}

function detectWebGL2(): boolean {
  if (typeof window === 'undefined' || typeof document === 'undefined') return false;
  if (typeof WebGL2RenderingContext === 'undefined') return false;
  try {
    const canvas = document.createElement('canvas');
    const gl = canvas.getContext('webgl2');
    if (!gl) return false;
    const ext = gl.getExtension('WEBGL_lose_context');
    ext?.loseContext();
    return true;
  } catch {
    return false;
  }
}

function nodeColor(node: AtlasSceneNode): string {
  if (node.kind === 'missing-target' || node.healthFlags.includes('conflict')) return '#d95d50';
  if (node.healthFlags.includes('orphan') || node.healthFlags.includes('duplicate')) return '#d49b3b';
  if (node.healthFlags.includes('too-long')) return '#9c72c7';
  if (node.kind === 'domain') return '#d46a2e';
  if (node.kind === 'session') return '#2f948b';
  if (node.kind === 'work') return '#9c7b48';
  return '#5d89b8';
}

function nodeShape(node: AtlasSceneNode): 'circle' | 'square' | 'diamond' | 'triangle' {
  if (node.kind === 'missing-target') return 'diamond';
  if (node.kind === 'domain') return 'square';
  if (node.healthFlags.includes('too-long')) return 'triangle';
  return 'circle';
}

function nodeSize(node: AtlasSceneNode): number {
  const degree = node.degree.in + node.degree.out;
  if (node.kind === 'missing-target') return 9;
  if (node.kind === 'domain') return Math.min(18, 12 + degree);
  if (node.healthFlags.includes('too-long')) return Math.min(17, 11 + degree * 1.3);
  return Math.min(16, 8 + degree * 1.4);
}

function edgeStyle(edge: AtlasSceneEdge): GraphEdgeAttrs {
  if (edge.status === 'broken' || edge.kind === 'broken-link') {
    return { color: '#d95d50', plainColor: 'rgba(0, 0, 0, 0)', size: 2.2, dashSize: 8, gapSize: 5 };
  }
  if (edge.status === 'proposed' || edge.kind === 'proposed-edge') {
    return { color: '#9c72c7', plainColor: 'rgba(0, 0, 0, 0)', size: 1.8, dashSize: 6, gapSize: 4 };
  }
  if (edge.kind === 'status-edge') {
    return { color: '#d46a2e', plainColor: '#d46a2e', size: 2.2, dashSize: 0, gapSize: 0 };
  }
  if (edge.kind === 'side-chat-of') {
    return { color: '#2f948b', plainColor: 'rgba(0, 0, 0, 0)', size: 1.8, dashSize: 5, gapSize: 4 };
  }
  return { color: '#9aa3ad', plainColor: '#9aa3ad', size: 1.6, dashSize: 0, gapSize: 0 };
}

function buildGraphFromScene(nodes: readonly AtlasSceneNode[], edges: readonly AtlasSceneEdge[]): Graph<GraphNodeAttrs, GraphEdgeAttrs> {
  const graph = new Graph<GraphNodeAttrs, GraphEdgeAttrs>({
    type: 'directed',
    multi: true,
    allowSelfLoops: true,
  });

  for (const node of nodes) {
    graph.addNode(node.id, {
      x: node.initialPosition.x,
      y: node.initialPosition.y,
      size: nodeSize(node),
      color: nodeColor(node),
      label: node.label,
      shape: nodeShape(node),
    });
  }

  for (const edge of edges) {
    if (!graph.hasNode(edge.source) || !graph.hasNode(edge.target)) continue;
    if (!graph.hasEdge(edge.id)) {
      graph.addEdgeWithKey(edge.id, edge.source, edge.target, edgeStyle(edge));
    }
  }

  // Owner decision D3: deterministic seeded coordinates + bounded main-thread ForceAtlas2 (zero Web Workers).
  if (graph.order >= 2 && graph.size > 0) {
    const inferred = forceAtlas2.inferSettings(graph);
    forceAtlas2.assign(graph, {
      iterations: 80,
      settings: {
        ...inferred,
        scalingRatio: 18,
        gravity: 1.2,
        strongGravityMode: true,
        slowDown: 2,
      },
    });
    for (const node of nodes) {
      const x = graph.getNodeAttribute(node.id, 'x');
      const y = graph.getNodeAttribute(node.id, 'y');
      if (!Number.isFinite(x) || !Number.isFinite(y)) {
        graph.setNodeAttribute(node.id, 'x', node.initialPosition.x);
        graph.setNodeAttribute(node.id, 'y', node.initialPosition.y);
      }
    }
  }

  return graph;
}

function clampMenuPosition(clientX: number, clientY: number): { x: number; y: number } {
  const maxWidth = typeof window !== 'undefined' ? window.innerWidth : 1280;
  const maxHeight = typeof window !== 'undefined' ? window.innerHeight : 800;
  return {
    x: Math.max(8, Math.min(clientX, maxWidth - 232)),
    y: Math.max(8, Math.min(clientY, maxHeight - 160)),
  };
}

export default function SigmaAtlas({ state, onDomain, onSession }: SigmaAtlasProps) {
  const scene = useMemo(
    () =>
      buildAtlasScene({
        wiki: SAMPLE_ATLAS_WIKI,
        repairs: SAMPLE_ATLAS_REPAIRS,
        deskState: state,
      }),
    [state],
  );
  const [query, setQuery] = useState('');
  const [filter, setFilter] = useState<AtlasFilter>('all');
  const [viewMode, setViewMode] = useState<'graph' | 'list'>('graph');
  const [webglUnavailable, setWebglUnavailable] = useState(false);
  const [retryCount, setRetryCount] = useState(0);
  const [selectedId, setSelectedId] = useState<string | null>(null);
  const [graphReady, setGraphReady] = useState(false);
  const [mountCount, setMountCount] = useState(0);
  const [themeColors, setThemeColors] = useState<AtlasThemeColors>(DARK_THEME_FALLBACK);
  const [contextMenu, setContextMenu] = useState<AtlasContextMenuState | null>(null);

  const rootRef = useRef<HTMLElement>(null);
  const stageRef = useRef<HTMLDivElement>(null);
  const menuRef = useRef<HTMLDivElement>(null);
  const menuReturnFocusRef = useRef<HTMLElement | null>(null);
  const sigmaRef = useRef<Sigma<GraphNodeAttrs, GraphEdgeAttrs> | null>(null);
  const graphRef = useRef<Graph<GraphNodeAttrs, GraphEdgeAttrs> | null>(null);
  const hoveredRef = useRef<string | null>(null);
  const selectedRef = useRef<string | null>(null);
  const prevHighlightedRef = useRef<string | null>(null);
  const themeColorsRef = useRef<AtlasThemeColors>(themeColors);
  selectedRef.current = selectedId;
  themeColorsRef.current = themeColors;

  const onDomainRef = useRef(onDomain);
  onDomainRef.current = onDomain;
  const onSessionRef = useRef(onSession);
  onSessionRef.current = onSession;

  const nodeById = useMemo(() => new Map(scene.nodes.map((node) => [node.id, node])), [scene.nodes]);
  const nodeByIdRef = useRef(nodeById);
  nodeByIdRef.current = nodeById;

  const brokenNodeIds = useMemo(() => {
    const ids = new Set<string>();
    for (const edge of scene.edges) {
      if (edge.status === 'broken' || edge.kind === 'broken-link') {
        ids.add(edge.source);
        ids.add(edge.target);
      }
    }
    return ids;
  }, [scene.edges]);

  const { visibleNodes, visibleEdges, visibleNodeIds } = useMemo(() => {
    const normalizedQuery = query.trim().toLowerCase();
    const matched = scene.nodes.filter((node) => {
      if (filter === 'broken' && !brokenNodeIds.has(node.id) && node.kind !== 'missing-target') return false;
      if (filter === 'orphan' && !node.healthFlags.includes('orphan')) return false;
      if (filter === 'duplicate' && !node.healthFlags.includes('duplicate')) return false;
      if (filter === 'too-long' && !node.healthFlags.includes('too-long')) return false;
      if (filter === 'conflict' && !node.healthFlags.includes('conflict')) return false;
      if (filter === 'desk' && node.kind !== 'domain' && node.kind !== 'session' && node.kind !== 'work') return false;
      if (!normalizedQuery) return true;
      return (
        node.label.toLowerCase().includes(normalizedQuery)
        || (node.about?.toLowerCase().includes(normalizedQuery) ?? false)
        || (node.path?.toLowerCase().includes(normalizedQuery) ?? false)
        || KIND_LABELS[node.kind].toLowerCase().includes(normalizedQuery)
      );
    });
    const visibleIds = new Set(matched.map((node) => node.id));
    const edges = scene.edges.filter((edge) => visibleIds.has(edge.source) && visibleIds.has(edge.target));
    return { visibleNodes: matched, visibleEdges: edges, visibleNodeIds: visibleIds };
  }, [scene.nodes, scene.edges, query, filter, brokenNodeIds]);

  const visibleNodeIdsRef = useRef(visibleNodeIds);
  visibleNodeIdsRef.current = visibleNodeIds;

  const selectedNode = useMemo(() => {
    if (selectedId && visibleNodeIds.has(selectedId)) {
      return nodeById.get(selectedId) ?? null;
    }
    return null;
  }, [selectedId, visibleNodeIds, nodeById]);

  const contextMenuNode = useMemo(
    () => (contextMenu ? nodeById.get(contextMenu.nodeId) ?? null : null),
    [contextMenu, nodeById],
  );

  const selectedOutgoing = useMemo(
    () => (selectedNode ? visibleEdges.filter((edge) => edge.source === selectedNode.id) : []),
    [selectedNode, visibleEdges],
  );

  const selectedIncoming = useMemo(
    () => (selectedNode ? visibleEdges.filter((edge) => edge.target === selectedNode.id) : []),
    [selectedNode, visibleEdges],
  );

  const closeContextMenu = useCallback((restoreFocus = true) => {
    setContextMenu(null);
    if (!restoreFocus) return;
    const target = menuReturnFocusRef.current;
    menuReturnFocusRef.current = null;
    const focusTarget = target && target.isConnected ? target : stageRef.current;
    if (focusTarget) {
      queueMicrotask(() => focusTarget.focus({ preventScroll: true }));
    }
  }, []);

  const openRecord = useCallback((node: AtlasSceneNode) => {
    menuReturnFocusRef.current = null;
    setContextMenu(null);
    if (node.kind === 'domain') onDomainRef.current(node.recordId);
    else if (node.kind === 'session') onSessionRef.current(node.recordId);
  }, []);

  const openNodeContextMenu = useCallback((nodeId: string, clientX: number, clientY: number, returnFocus?: HTMLElement | null) => {
    const pos = clampMenuPosition(clientX, clientY);
    menuReturnFocusRef.current = returnFocus ?? (document.activeElement instanceof HTMLElement ? document.activeElement : stageRef.current);
    setSelectedId(nodeId);
    setContextMenu({ nodeId, x: pos.x, y: pos.y });
  }, []);

  const resetFilters = useCallback(() => {
    setQuery('');
    setFilter('all');
  }, []);

  const retryGraphView = useCallback(() => {
    setWebglUnavailable(false);
    setViewMode('graph');
    setRetryCount((count) => count + 1);
  }, []);

  const showFallback = webglUnavailable || viewMode === 'list';

  // Keep Sigma label and backdrop colors synchronized with Desk's active dark/light theme.
  useEffect(() => {
    const syncTheme = () => {
      const next = readAtlasThemeColors(rootRef.current);
      themeColorsRef.current = next;
      setThemeColors(next);
      sigmaRef.current?.refresh({ skipIndexation: true });
    };
    syncTheme();

    const themedRoot = rootRef.current?.closest?.('[data-theme]') ?? document.documentElement;
    const observer = typeof MutationObserver !== 'undefined'
      ? new MutationObserver(() => syncTheme())
      : null;
    observer?.observe(themedRoot, { attributes: true, attributeFilter: ['data-theme', 'class'] });
    if (themedRoot !== document.documentElement) {
      observer?.observe(document.documentElement, { attributes: true, attributeFilter: ['data-theme', 'class'] });
    }

    const media = typeof window !== 'undefined' && typeof window.matchMedia === 'function'
      ? window.matchMedia('(prefers-color-scheme: dark)')
      : null;
    media?.addEventListener?.('change', syncTheme);

    return () => {
      observer?.disconnect();
      media?.removeEventListener?.('change', syncTheme);
    };
  }, []);

  // Dismiss context menu on outside pointerdown, Escape, or window blur.
  useEffect(() => {
    if (!contextMenu) return;
    const firstItem = menuRef.current?.querySelector<HTMLButtonElement>('button[role="menuitem"]');
    firstItem?.focus();

    const onPointerDown = (event: PointerEvent) => {
      if (menuRef.current && event.target instanceof Node && !menuRef.current.contains(event.target)) {
        closeContextMenu(false);
      }
    };
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape') {
        event.preventDefault();
        closeContextMenu(true);
      }
    };
    const onBlur = () => closeContextMenu(false);

    window.addEventListener('pointerdown', onPointerDown);
    window.addEventListener('keydown', onKeyDown);
    window.addEventListener('blur', onBlur);
    return () => {
      window.removeEventListener('pointerdown', onPointerDown);
      window.removeEventListener('keydown', onKeyDown);
      window.removeEventListener('blur', onBlur);
    };
  }, [contextMenu, closeContextMenu]);

  // Mount Sigma once per scene/mode (filtering updates visibility via reducers without rebuilding the graph or resetting camera).
  useEffect(() => {
    if (showFallback) {
      sigmaRef.current?.kill();
      sigmaRef.current = null;
      graphRef.current = null;
      prevHighlightedRef.current = null;
      setGraphReady(false);
      return;
    }

    const container = stageRef.current;
    if (!container) return;

    if (!detectWebGL2()) {
      setWebglUnavailable(true);
      setGraphReady(false);
      return;
    }

    let cancelled = false;
    let instance: Sigma<GraphNodeAttrs, GraphEdgeAttrs> | null = null;
    let stageCanvas: HTMLCanvasElement | null = null;

    const handleContextLost = (event?: Event) => {
      event?.preventDefault?.();
      if (cancelled) return;
      if (instance) {
        try { instance.kill(); } catch { /* context already lost */ }
        instance = null;
      }
      sigmaRef.current = null;
      prevHighlightedRef.current = null;
      setGraphReady(false);
      setWebglUnavailable(true);
    };

    const mount = async () => {
      try {
        const [{ default: SigmaCtor, DEFAULT_STYLES }, rendering] = await Promise.all([
          import('sigma'),
          import('sigma/rendering'),
        ]);
        if (cancelled || !stageRef.current) return;

        const graph = buildGraphFromScene(scene.nodes, scene.edges);
        graphRef.current = graph;

        const initialTheme = readAtlasThemeColors(rootRef.current);
        themeColorsRef.current = initialTheme;
        setThemeColors(initialTheme);

        const primitives = {
          nodes: {
            shapes: [
              rendering.sdfCircle(),
              rendering.sdfSquare(),
              rendering.sdfDiamond(),
              rendering.sdfTriangle(),
            ],
            variables: {},
            layers: [rendering.layerFill()],
            label: {},
            backdrop: {},
            labelAttachments: {},
          },
          edges: {
            paths: [rendering.pathLine(), rendering.pathLoop()],
            extremities: [],
            variables: {
              plainColor: { type: 'color' as const, default: 'rgba(0, 0, 0, 0)' },
              dashSize: { type: 'number' as const, default: 0 },
              gapSize: { type: 'number' as const, default: 0 },
            },
            layers: [
              rendering.layerPlain({
                color: { attribute: 'plainColor', default: 'rgba(0, 0, 0, 0)' },
              }),
              rendering.layerDashed({
                dashSize: { attribute: 'dashSize', default: 0, mode: 'pixels' as const },
                gapSize: { attribute: 'gapSize', default: 0, mode: 'pixels' as const },
              }),
            ],
            defaultHead: 'none',
            defaultTail: 'none',
            label: {},
          },
          depthLayers: ['edges', 'topEdges', 'nodes', 'topNodes'] as const,
        };

        instance = new SigmaCtor(graph, stageRef.current, {
          primitives,
          styles: {
            nodes: {
              ...DEFAULT_STYLES.nodes,
              shape: { attribute: 'shape', defaultValue: 'circle' },
              labelColor: initialTheme.labelColor,
              backdropColor: initialTheme.backdropColor,
              backdropShadowColor: initialTheme.backdropShadowColor,
            },
            edges: {
              ...DEFAULT_STYLES.edges,
              labelColor: initialTheme.labelColor,
              plainColor: { attribute: 'plainColor', defaultValue: 'rgba(0, 0, 0, 0)' },
              dashSize: { attribute: 'dashSize', defaultValue: 0 },
              gapSize: { attribute: 'gapSize', defaultValue: 0 },
            },
          },
          settings: {
            itemSizesReference: 'screen',
            renderLabels: true,
            labelDensity: 0.9,
            labelRenderedSizeThreshold: 6,
            stagePadding: 48,
            minCameraRatio: 0.15,
            maxCameraRatio: 4,
            allowInvalidContainer: true,
            enableNodeDrag: false,
          },
          nodeReducer: (key, data) => {
            const visibleIds = visibleNodeIdsRef.current;
            if (!visibleIds.has(key)) {
              return {
                ...data,
                visibility: 'hidden',
                labelVisibility: 'hidden',
                backdropVisibility: 'hidden',
              };
            }

            const theme = themeColorsRef.current;
            const hovered = hoveredRef.current;
            const current = selectedRef.current;
            const base = {
              ...data,
              visibility: 'visible' as const,
              labelColor: theme.labelColor,
              backdropColor: theme.backdropColor,
              backdropShadowColor: theme.backdropShadowColor,
              backdropCornerRadius: 6,
              backdropArea: 'both' as const,
            };

            if (hovered && graph.hasNode(hovered) && visibleIds.has(hovered)) {
              const isRelated = key === hovered || graph.areNeighbors(hovered, key);
              if (!isRelated && key !== current) {
                return {
                  ...base,
                  color: theme.dimmedColor,
                  opacity: 0.25,
                  labelVisibility: 'hidden',
                  backdropVisibility: 'hidden',
                };
              }
              if (key === current) {
                return {
                  ...base,
                  size: data.size * 1.45,
                  labelVisibility: 'visible',
                  backdropVisibility: 'visible',
                  backdropBorderColor: theme.accentColor,
                  backdropBorderWidth: 2,
                  backdropPadding: 8,
                  zIndex: 3,
                };
              }
              return {
                ...base,
                size: key === hovered ? data.size * 1.2 : data.size,
                labelVisibility: 'visible',
                backdropVisibility: key === hovered ? 'visible' : 'hidden',
                backdropBorderColor: theme.backdropBorderColor,
                backdropBorderWidth: 1,
                backdropPadding: 6,
                zIndex: key === hovered ? 2 : 1,
              };
            }

            if (current === key) {
              return {
                ...base,
                size: data.size * 1.45,
                labelVisibility: 'visible',
                backdropVisibility: 'visible',
                backdropBorderColor: theme.accentColor,
                backdropBorderWidth: 2,
                backdropPadding: 8,
                zIndex: 3,
              };
            }

            return {
              ...base,
              backdropVisibility: 'hidden',
            };
          },
          edgeReducer: (key, data) => {
            const visibleIds = visibleNodeIdsRef.current;
            const source = graph.source(key);
            const target = graph.target(key);
            if (!visibleIds.has(source) || !visibleIds.has(target)) {
              return {
                ...data,
                visibility: 'hidden',
                labelVisibility: 'hidden',
              };
            }

            const hovered = hoveredRef.current;
            if (hovered && graph.hasNode(hovered) && visibleIds.has(hovered)) {
              if (source !== hovered && target !== hovered) {
                return {
                  ...data,
                  visibility: 'visible',
                  opacity: 0.12,
                };
              }
              return {
                ...data,
                visibility: 'visible',
                opacity: 1,
                size: data.size + 0.6,
              };
            }
            return {
              ...data,
              visibility: 'visible',
            };
          },
        });

        // Apply initial visibility and selection states in batch right after mount.
        const initialHidden: string[] = [];
        const initialVisible: string[] = [];
        graph.forEachNode((nodeKey) => {
          if (visibleNodeIdsRef.current.has(nodeKey)) initialVisible.push(nodeKey);
          else initialHidden.push(nodeKey);
        });
        if (initialVisible.length > 0) instance.setNodesState(initialVisible, { isHidden: false });
        if (initialHidden.length > 0) instance.setNodesState(initialHidden, { isHidden: true });
        if (selectedRef.current && graph.hasNode(selectedRef.current)) {
          instance.setNodeState(selectedRef.current, { isHighlighted: true });
        }
        prevHighlightedRef.current = selectedRef.current;

        instance.on('enterNode', ({ node }) => {
          if (!visibleNodeIdsRef.current.has(node)) return;
          hoveredRef.current = node;
          instance?.refresh({ skipIndexation: true });
        });
        instance.on('leaveNode', () => {
          hoveredRef.current = null;
          instance?.refresh({ skipIndexation: true });
        });
        instance.on('clickNode', ({ node }) => {
          if (!visibleNodeIdsRef.current.has(node)) return;
          setContextMenu(null);
          setSelectedId(node);
          stageRef.current?.focus({ preventScroll: true });
        });
        instance.on('doubleClickNode', ({ node, preventSigmaDefault }) => {
          if (!visibleNodeIdsRef.current.has(node)) return;
          preventSigmaDefault();
          const target = nodeByIdRef.current.get(node);
          if (target && (target.kind === 'domain' || target.kind === 'session')) {
            openRecord(target);
          }
        });
        instance.on('rightClickNode', ({ node, event, preventSigmaDefault }) => {
          if (!visibleNodeIdsRef.current.has(node)) return;
          preventSigmaDefault();
          event.original.preventDefault();
          const mouseEvent = event.original as MouseEvent;
          const rect = stageRef.current?.getBoundingClientRect();
          const clientX = typeof mouseEvent.clientX === 'number' ? mouseEvent.clientX : (rect?.left ?? 0) + event.x;
          const clientY = typeof mouseEvent.clientY === 'number' ? mouseEvent.clientY : (rect?.top ?? 0) + event.y;
          openNodeContextMenu(node, clientX, clientY, stageRef.current);
        });
        instance.on('clickStage', () => {
          setContextMenu(null);
          setSelectedId(null);
        });
        instance.on('rightClickStage', ({ event }) => {
          event.original.preventDefault();
          setContextMenu(null);
        });
        instance.on('webglContextLost', () => handleContextLost());

        stageCanvas = instance.getStageCanvas();
        stageCanvas.addEventListener('webglcontextlost', handleContextLost);

        sigmaRef.current = instance;
        setMountCount((count) => count + 1);
        setGraphReady(true);
      } catch {
        if (!cancelled) {
          setGraphReady(false);
          setWebglUnavailable(true);
        }
      }
    };

    void mount();

    return () => {
      cancelled = true;
      hoveredRef.current = null;
      prevHighlightedRef.current = null;
      if (stageCanvas) {
        stageCanvas.removeEventListener('webglcontextlost', handleContextLost);
      }
      if (instance) {
        try { instance.kill(); } catch { /* ignore teardown errors */ }
      }
      sigmaRef.current = null;
      graphRef.current = null;
      setGraphReady(false);
    };
  }, [showFallback, scene, retryCount, openRecord, openNodeContextMenu]);

  // Update node visibility in-place in batch when search or filter pills change (no rebuild or camera jump).
  useEffect(() => {
    const instance = sigmaRef.current;
    const graph = graphRef.current;
    if (!instance || !graph) return;
    if (hoveredRef.current && !visibleNodeIds.has(hoveredRef.current)) {
      hoveredRef.current = null;
    }
    const hiddenKeys: string[] = [];
    const visibleKeys: string[] = [];
    graph.forEachNode((nodeKey) => {
      if (visibleNodeIds.has(nodeKey)) visibleKeys.push(nodeKey);
      else hiddenKeys.push(nodeKey);
    });
    if (visibleKeys.length > 0) instance.setNodesState(visibleKeys, { isHidden: false });
    if (hiddenKeys.length > 0) instance.setNodesState(hiddenKeys, { isHidden: true });
    instance.refresh({ skipIndexation: true });
  }, [visibleNodeIds, graphReady]);

  // Synchronize Sigma v4 node highlight state with the selected node.
  useEffect(() => {
    const instance = sigmaRef.current;
    const graph = graphRef.current;
    if (!instance || !graph) return;
    const previous = prevHighlightedRef.current;
    if (previous && previous !== selectedId && graph.hasNode(previous)) {
      instance.setNodeState(previous, { isHighlighted: false });
    }
    if (selectedId && graph.hasNode(selectedId)) {
      instance.setNodeState(selectedId, { isHighlighted: true });
    }
    prevHighlightedRef.current = selectedId;
    instance.refresh({ skipIndexation: true });
  }, [selectedId, graphReady]);

  const zoomCamera = (direction: 'in' | 'out') => {
    const camera = sigmaRef.current?.getCamera();
    if (!camera) return;
    if (direction === 'in') void camera.zoomIn({ factor: 1.3, duration: 150 });
    else void camera.zoomOut({ factor: 1.3, duration: 150 });
  };

  const resetCamera = () => {
    void sigmaRef.current?.getCamera().reset({ duration: 180 });
  };

  const handleStageKeyDown = (event: React.KeyboardEvent<HTMLDivElement>) => {
    if (event.key === 'Enter' && selectedNode && (selectedNode.kind === 'domain' || selectedNode.kind === 'session')) {
      event.preventDefault();
      openRecord(selectedNode);
    } else if (event.key === 'Escape') {
      if (contextMenu) setContextMenu(null);
      else setSelectedId(null);
    }
  };

  const handleMenuKeyDown = (event: React.KeyboardEvent<HTMLDivElement>) => {
    const items = Array.from(menuRef.current?.querySelectorAll<HTMLButtonElement>('button[role="menuitem"]') ?? []);
    if (items.length === 0) return;
    const index = items.indexOf(document.activeElement as HTMLButtonElement);
    if (event.key === 'ArrowDown') {
      event.preventDefault();
      items[(index + 1) % items.length]?.focus();
    } else if (event.key === 'ArrowUp') {
      event.preventDefault();
      items[(index - 1 + items.length) % items.length]?.focus();
    } else if (event.key === 'Home') {
      event.preventDefault();
      items[0]?.focus();
    } else if (event.key === 'End') {
      event.preventDefault();
      items[items.length - 1]?.focus();
    } else if (event.key === 'Tab') {
      closeContextMenu(false);
    } else if (event.key === 'Escape') {
      event.preventDefault();
      closeContextMenu(true);
    }
  };

  const counts = {
    all: scene.nodes.length,
    broken: scene.healthSummary.brokenLinks,
    orphan: scene.healthSummary.orphans,
    duplicate: scene.healthSummary.duplicates,
    tooLong: scene.healthSummary.tooLong,
    conflict: scene.healthSummary.conflicts,
    desk: scene.nodes.filter((n) => n.kind === 'domain' || n.kind === 'session' || n.kind === 'work').length,
  };

  return (
    <section
      ref={rootRef}
      className="nexus-atlas"
      aria-label="Atlas"
      data-atlas-mode={showFallback ? 'fallback' : 'webgl'}
      data-atlas-ready={showFallback || visibleNodes.length === 0 || graphReady ? 'true' : 'false'}
      data-atlas-theme={themeColors.theme}
      data-atlas-label-color={themeColors.labelColor}
      data-atlas-backdrop-color={themeColors.backdropColor}
      data-atlas-selected-node={selectedNode?.id ?? ''}
      data-atlas-mounts={String(mountCount)}
    >
      <div className="atlas-header">
        <div className="atlas-heading-copy">
          <span className="eyebrow">CLOUDWORK ATLAS · SAMPLE WIKI</span>
          <h2>Interactive knowledge graph (2D-first, 3D-ready)</h2>
          <p>Sample wiki notes and recorded Desk folders/sessions rendered locally over the neutral AtlasScene contract.</p>
        </div>
        <div className="atlas-header-actions">
          <div className="atlas-mode-toggle" role="group" aria-label="Atlas display mode">
            <button
              type="button"
              aria-pressed={!showFallback}
              disabled={webglUnavailable}
              onClick={() => setViewMode('graph')}
            >
              Graph view
            </button>
            <button
              type="button"
              aria-pressed={showFallback}
              onClick={() => setViewMode('list')}
            >
              List &amp; health
            </button>
          </div>
          {!showFallback && visibleNodes.length > 0 && (
            <div className="atlas-camera-controls" role="toolbar" aria-label="Atlas camera controls">
              <button type="button" aria-label="Zoom out Atlas" onClick={() => zoomCamera('out')}>−</button>
              <button type="button" aria-label="Zoom in Atlas" onClick={() => zoomCamera('in')}>+</button>
              <button type="button" onClick={resetCamera}>Fit</button>
            </div>
          )}
        </div>
      </div>

      <div className="atlas-filter-bar" role="search" aria-label="Filter Atlas items">
        <input
          type="search"
          className="atlas-search-input"
          aria-label="Filter Atlas items"
          placeholder="Filter notes, folders, or sessions…"
          value={query}
          onChange={(event) => setQuery(event.target.value)}
        />
        <div className="atlas-filter-pills" role="group" aria-label="Atlas health filters">
          {(
            [
              ['all', `All (${counts.all})`],
              ['broken', `Broken links (${counts.broken})`],
              ['orphan', `Orphans (${counts.orphan})`],
              ['duplicate', `Duplicates (${counts.duplicate})`],
              ['too-long', `Long notes (${counts.tooLong})`],
              ['conflict', `Conflicts (${counts.conflict})`],
              ['desk', `Desk (${counts.desk})`],
            ] as const
          ).map(([id, label]) => (
            <button
              key={id}
              type="button"
              className="atlas-filter-pill"
              aria-pressed={filter === id}
              onClick={() => setFilter(id)}
            >
              {label}
            </button>
          ))}
        </div>
      </div>

      {webglUnavailable && (
        <div className="atlas-fallback-notice" role="status">
          <span>{ATLAS_FALLBACK_NOTICE}</span>
          <button type="button" className="atlas-reset-btn" onClick={retryGraphView}>
            Retry graph view
          </button>
        </div>
      )}

      <div className="atlas-workspace">
        <div className="atlas-stage-shell">
          {showFallback ? (
            visibleNodes.length === 0 ? (
              <div key="atlas-empty-list" className="atlas-empty-state" role="status">
                <p>No notes match your current filter.</p>
                <button type="button" className="atlas-reset-btn" onClick={resetFilters}>
                  Reset filters
                </button>
              </div>
            ) : (
              <div key="atlas-list" className="atlas-list-view" role="region" aria-label="Atlas list and link health view">
                <ul className="atlas-list-items">
                  {visibleNodes.map((node) => {
                    const isSelected = selectedNode?.id === node.id;
                    const canOpen = node.kind === 'domain' || node.kind === 'session';
                    return (
                      <li
                        key={node.id}
                        className={`atlas-list-row${isSelected ? ' selected' : ''}`}
                        data-atlas-node-id={node.id}
                        onContextMenu={(event) => {
                          event.preventDefault();
                          const selectButton = event.currentTarget.querySelector<HTMLButtonElement>('button.atlas-list-select');
                          openNodeContextMenu(node.id, event.clientX, event.clientY, selectButton);
                        }}
                      >
                        <button
                          type="button"
                          className="atlas-list-select"
                          aria-current={isSelected ? 'true' : undefined}
                          onClick={() => setSelectedId(node.id)}
                          onDoubleClick={() => {
                            if (canOpen) openRecord(node);
                          }}
                          onKeyDown={(event) => {
                            if (event.key === 'Enter' && canOpen) {
                              event.preventDefault();
                              openRecord(node);
                            }
                          }}
                        >
                          <span className="atlas-list-title">{node.label}</span>
                          <span className="atlas-list-meta">
                            <span>{KIND_LABELS[node.kind]}</span>
                            {node.path && <span>{node.path}</span>}
                            <span>{node.degree.in} in · {node.degree.out} out</span>
                            {node.healthFlags.map((flag) => (
                              <span key={flag} className={`atlas-badge flag-${flag}`}>
                                {FLAG_LABELS[flag]}
                              </span>
                            ))}
                          </span>
                        </button>
                        {canOpen && (
                          <button
                            type="button"
                            className="atlas-open-btn"
                            aria-label={`Open ${node.kind === 'domain' ? 'folder' : 'session'} ${node.label}`}
                            onClick={() => openRecord(node)}
                          >
                            Open
                          </button>
                        )}
                      </li>
                    );
                  })}
                </ul>
              </div>
            )
          ) : (
            <>
              <div
                key="atlas-sigma"
                ref={stageRef}
                tabIndex={0}
                className="atlas-sigma-container"
                role="img"
                aria-label={`Knowledge graph with ${visibleNodes.length} items and ${visibleEdges.length} links`}
                onKeyDown={handleStageKeyDown}
              />
              {visibleNodes.length === 0 && (
                <div key="atlas-empty-graph" className="atlas-empty-state" role="status">
                  <p>No notes match your current filter.</p>
                  <button type="button" className="atlas-reset-btn" onClick={resetFilters}>
                    Reset filters
                  </button>
                </div>
              )}
            </>
          )}
        </div>

        <aside className="atlas-inspector" aria-label="Atlas item details">
          {selectedNode ? (
            <>
              <span className="eyebrow">{KIND_LABELS[selectedNode.kind]}</span>
              <h3>{selectedNode.label}</h3>
              {selectedNode.path && <p className="atlas-inspector-path">{selectedNode.path}</p>}
              {selectedNode.about && <p className="atlas-inspector-about">{selectedNode.about}</p>}
              {selectedNode.healthFlags.length > 0 && (
                <div className="atlas-list-meta">
                  {selectedNode.healthFlags.map((flag) => (
                    <span key={flag} className={`atlas-badge flag-${flag}`}>
                      {FLAG_LABELS[flag]}
                    </span>
                  ))}
                </div>
              )}
              {(selectedNode.kind === 'domain' || selectedNode.kind === 'session') && (
                <button
                  type="button"
                  className="atlas-open-btn"
                  onClick={() => openRecord(selectedNode)}
                >
                  Open {selectedNode.kind === 'domain' ? 'folder' : 'session'} in Composer
                </button>
              )}
              <div className="atlas-inspector-section">
                <h4>Outgoing links ({selectedOutgoing.length})</h4>
                {selectedOutgoing.length === 0 ? (
                  <p className="atlas-repair-hint">No outgoing links in current view.</p>
                ) : (
                  <ul className="atlas-edge-list">
                    {selectedOutgoing.map((edge) => {
                      const target = nodeById.get(edge.target);
                      return (
                        <li key={edge.id} className="atlas-edge-item">
                          <span>
                            {edge.kind === 'broken-link' ? 'Broken → ' : '→ '}
                            {target?.label ?? edge.target}
                          </span>
                          {edge.repairHint && (
                            <span className="atlas-repair-hint">
                              {edge.repairHint.repairable
                                ? `Repairable → ${edge.repairHint.candidatePaths.join(', ')}`
                                : `Needs review: ${edge.repairHint.reason ?? 'No single candidate'}`}
                            </span>
                          )}
                        </li>
                      );
                    })}
                  </ul>
                )}
              </div>
              <div className="atlas-inspector-section">
                <h4>Incoming links ({selectedIncoming.length})</h4>
                {selectedIncoming.length === 0 ? (
                  <p className="atlas-repair-hint">No incoming links in current view.</p>
                ) : (
                  <ul className="atlas-edge-list">
                    {selectedIncoming.map((edge) => {
                      const source = nodeById.get(edge.source);
                      return (
                        <li key={edge.id} className="atlas-edge-item">
                          <span>← {source?.label ?? edge.source}</span>
                        </li>
                      );
                    })}
                  </ul>
                )}
              </div>
            </>
          ) : (
            <>
              <span className="eyebrow">ATLAS HEALTH</span>
              <h3>{scene.healthSummary.notes} sample wiki notes</h3>
              <p className="atlas-inspector-about">
                Select any node in the graph or list to inspect its links, health markers, and repair hints. Double-click, press Enter, or use the context menu on a Desk folder or session to open it without modifying saved records.
              </p>
              <div className="atlas-inspector-section">
                <h4>Link &amp; note health</h4>
                <ul className="atlas-edge-list">
                  <li className="atlas-edge-item">Broken links: {scene.healthSummary.brokenLinks}</li>
                  <li className="atlas-edge-item">Orphans: {scene.healthSummary.orphans}</li>
                  <li className="atlas-edge-item">Duplicate groups: {scene.healthSummary.duplicates}</li>
                  <li className="atlas-edge-item">Long notes: {scene.healthSummary.tooLong}</li>
                  <li className="atlas-edge-item">Index conflicts: {scene.healthSummary.conflicts}</li>
                </ul>
              </div>
            </>
          )}
        </aside>
      </div>

      {contextMenu && contextMenuNode && (
        <div
          ref={menuRef}
          className="atlas-context-menu"
          role="menu"
          aria-label={`Atlas actions for ${contextMenuNode.label}`}
          style={{ left: contextMenu.x, top: contextMenu.y }}
          onKeyDown={handleMenuKeyDown}
        >
          {(contextMenuNode.kind === 'domain' || contextMenuNode.kind === 'session') && (
            <button
              type="button"
              role="menuitem"
              onClick={() => openRecord(contextMenuNode)}
            >
              Open
            </button>
          )}
          <button
            type="button"
            role="menuitem"
            onClick={() => {
              setSelectedId(contextMenuNode.id);
              closeContextMenu(true);
            }}
          >
            Inspect details
          </button>
          {!showFallback && (
            <button
              type="button"
              role="menuitem"
              onClick={() => {
                resetCamera();
                closeContextMenu(true);
              }}
            >
              Fit graph
            </button>
          )}
        </div>
      )}

      <div className="atlas-footer">
        <span>Sample wiki · invented data only · 100% local, zero network requests</span>
        <span>
          Showing {visibleNodes.length} of {scene.nodes.length} items · {visibleEdges.length} links
        </span>
      </div>
    </section>
  );
}
