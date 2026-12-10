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

type AtlasFilter = 'all' | 'broken' | 'orphan' | 'duplicate' | 'conflict' | 'desk';

interface GraphNodeAttrs {
  x: number;
  y: number;
  size: number;
  color: string;
  label: string;
  shape: 'circle' | 'square' | 'diamond';
}

interface GraphEdgeAttrs {
  color: string;
  size: number;
  dashSize: number;
  gapSize: number;
}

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
  if (node.kind === 'missing-target' || node.healthFlags.includes('conflict')) return '#c4493b';
  if (node.healthFlags.includes('orphan') || node.healthFlags.includes('duplicate')) return '#c2852a';
  if (node.kind === 'domain') return '#d46a2e';
  if (node.kind === 'session') return '#2f7f78';
  if (node.kind === 'work') return '#8d6b38';
  return '#4f6d8c';
}

function nodeShape(node: AtlasSceneNode): 'circle' | 'square' | 'diamond' {
  if (node.kind === 'missing-target') return 'diamond';
  if (node.kind === 'domain') return 'square';
  return 'circle';
}

function nodeSize(node: AtlasSceneNode): number {
  const degree = node.degree.in + node.degree.out;
  if (node.kind === 'missing-target') return 9;
  if (node.kind === 'domain') return Math.min(18, 12 + degree);
  return Math.min(16, 8 + degree * 1.4);
}

function edgeStyle(edge: AtlasSceneEdge): GraphEdgeAttrs {
  if (edge.status === 'broken' || edge.kind === 'broken-link') {
    return { color: '#c4493b', size: 2, dashSize: 8, gapSize: 5 };
  }
  if (edge.status === 'proposed' || edge.kind === 'proposed-edge') {
    return { color: '#8a5ca8', size: 1.8, dashSize: 6, gapSize: 4 };
  }
  if (edge.kind === 'status-edge') {
    return { color: '#d46a2e', size: 2.2, dashSize: 10_000, gapSize: 0 };
  }
  if (edge.kind === 'side-chat-of') {
    return { color: '#2f7f78', size: 1.6, dashSize: 5, gapSize: 4 };
  }
  return { color: '#9aa3ad', size: 1.5, dashSize: 10_000, gapSize: 0 };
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

  const stageRef = useRef<HTMLDivElement>(null);
  const sigmaRef = useRef<Sigma<GraphNodeAttrs, GraphEdgeAttrs> | null>(null);
  const graphRef = useRef<Graph<GraphNodeAttrs, GraphEdgeAttrs> | null>(null);
  const hoveredRef = useRef<string | null>(null);
  const selectedRef = useRef<string | null>(null);
  selectedRef.current = selectedId;

  const onDomainRef = useRef(onDomain);
  onDomainRef.current = onDomain;
  const onSessionRef = useRef(onSession);
  onSessionRef.current = onSession;

  const nodeById = useMemo(() => new Map(scene.nodes.map((node) => [node.id, node])), [scene.nodes]);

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

  const { visibleNodes, visibleEdges } = useMemo(() => {
    const normalizedQuery = query.trim().toLowerCase();
    const matched = scene.nodes.filter((node) => {
      if (filter === 'broken' && !brokenNodeIds.has(node.id) && node.kind !== 'missing-target') return false;
      if (filter === 'orphan' && !node.healthFlags.includes('orphan')) return false;
      if (filter === 'duplicate' && !node.healthFlags.includes('duplicate')) return false;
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
    return { visibleNodes: matched, visibleEdges: edges };
  }, [scene.nodes, scene.edges, query, filter, brokenNodeIds]);

  const selectedNode = useMemo(() => {
    if (selectedId && visibleNodes.some((node) => node.id === selectedId)) {
      return nodeById.get(selectedId) ?? null;
    }
    return null;
  }, [selectedId, visibleNodes, nodeById]);

  const selectedOutgoing = useMemo(
    () => (selectedNode ? visibleEdges.filter((edge) => edge.source === selectedNode.id) : []),
    [selectedNode, visibleEdges],
  );

  const selectedIncoming = useMemo(
    () => (selectedNode ? visibleEdges.filter((edge) => edge.target === selectedNode.id) : []),
    [selectedNode, visibleEdges],
  );

  const openRecord = useCallback((node: AtlasSceneNode) => {
    if (node.kind === 'domain') onDomainRef.current(node.recordId);
    else if (node.kind === 'session') onSessionRef.current(node.recordId);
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

  useEffect(() => {
    if (showFallback || visibleNodes.length === 0) {
      sigmaRef.current?.kill();
      sigmaRef.current = null;
      graphRef.current = null;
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

        const graph = buildGraphFromScene(visibleNodes, visibleEdges);
        graphRef.current = graph;

        instance = new SigmaCtor<GraphNodeAttrs, GraphEdgeAttrs>(graph, stageRef.current, {
          primitives: {
            nodes: {
              shapes: [rendering.sdfCircle(), rendering.sdfSquare(), rendering.sdfDiamond()],
              variables: {},
              layers: [rendering.layerFill()],
              label: {},
              backdrop: {},
              labelAttachments: {},
            },
            edges: {
              paths: [rendering.pathLine(), rendering.pathLoop()],
              extremities: [],
              variables: {},
              layers: [
                rendering.layerDashed({
                  dashSize: { attribute: 'dashSize', default: 10_000, mode: 'pixels' },
                  gapSize: { attribute: 'gapSize', default: 0, mode: 'pixels' },
                }),
              ],
              defaultHead: 'none',
              defaultTail: 'none',
              label: {},
            },
            depthLayers: ['edges', 'topEdges', 'nodes', 'topNodes'],
          },
          styles: {
            nodes: {
              ...DEFAULT_STYLES.nodes,
              shape: { attribute: 'shape', defaultValue: 'circle' },
            },
            edges: {
              ...DEFAULT_STYLES.edges,
            },
          },
          settings: {
            renderLabels: true,
            labelDensity: 0.9,
            labelRenderedSizeThreshold: 6,
            stagePadding: 36,
            minCameraRatio: 0.15,
            maxCameraRatio: 4,
            allowInvalidContainer: true,
            enableNodeDrag: false,
          },
          nodeReducer: (key, data) => {
            const hovered = hoveredRef.current;
            const current = selectedRef.current;
            if (hovered && graph.hasNode(hovered)) {
              const isRelated = key === hovered || graph.areNeighbors(hovered, key);
              if (!isRelated) {
                return {
                  ...data,
                  color: '#cfc9be',
                  opacity: 0.25,
                  labelVisibility: 'hidden',
                };
              }
              return {
                ...data,
                highlighted: key === hovered,
                labelVisibility: 'visible',
                zIndex: key === hovered ? 2 : 1,
              };
            }
            if (current === key) {
              return {
                ...data,
                highlighted: true,
                labelVisibility: 'visible',
                zIndex: 2,
              };
            }
            return data;
          },
          edgeReducer: (key, data) => {
            const hovered = hoveredRef.current;
            if (hovered && graph.hasNode(hovered)) {
              const source = graph.source(key);
              const target = graph.target(key);
              if (source !== hovered && target !== hovered) {
                return {
                  ...data,
                  opacity: 0.12,
                };
              }
              return {
                ...data,
                opacity: 1,
                size: data.size + 0.6,
              };
            }
            return data;
          },
        });

        instance.on('enterNode', ({ node }) => {
          hoveredRef.current = node;
          instance?.refresh({ skipIndexation: true });
        });
        instance.on('leaveNode', () => {
          hoveredRef.current = null;
          instance?.refresh({ skipIndexation: true });
        });
        instance.on('clickNode', ({ node }) => {
          setSelectedId(node);
          instance?.refresh({ skipIndexation: true });
        });
        instance.on('doubleClickNode', ({ node, preventSigmaDefault }) => {
          preventSigmaDefault();
          const target = nodeById.get(node);
          if (target && (target.kind === 'domain' || target.kind === 'session')) {
            openRecord(target);
          }
        });
        instance.on('clickStage', () => {
          setSelectedId(null);
          instance?.refresh({ skipIndexation: true });
        });
        instance.on('webglContextLost', () => handleContextLost());

        stageCanvas = instance.getStageCanvas();
        stageCanvas.addEventListener('webglcontextlost', handleContextLost);

        sigmaRef.current = instance;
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
  }, [showFallback, visibleNodes, visibleEdges, retryCount, nodeById, openRecord]);

  useEffect(() => {
    sigmaRef.current?.refresh({ skipIndexation: true });
  }, [selectedId]);

  const zoomCamera = (direction: 'in' | 'out') => {
    const camera = sigmaRef.current?.getCamera();
    if (!camera) return;
    if (direction === 'in') void camera.zoomIn({ factor: 1.3, duration: 150 });
    else void camera.zoomOut({ factor: 1.3, duration: 150 });
  };

  const resetCamera = () => {
    void sigmaRef.current?.getCamera().reset({ duration: 180 });
  };

  const counts = {
    all: scene.nodes.length,
    broken: scene.healthSummary.brokenLinks,
    orphan: scene.healthSummary.orphans,
    duplicate: scene.healthSummary.duplicates,
    conflict: scene.healthSummary.conflicts,
    desk: scene.nodes.filter((n) => n.kind === 'domain' || n.kind === 'session' || n.kind === 'work').length,
  };

  return (
    <section
      className="nexus-atlas"
      aria-label="Atlas"
      data-atlas-mode={showFallback ? 'fallback' : 'webgl'}
      data-atlas-ready={showFallback || visibleNodes.length === 0 || graphReady ? 'true' : 'false'}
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
          {visibleNodes.length === 0 ? (
            <div key="atlas-empty" className="atlas-empty-state" role="status">
              <p>No notes match your current filter.</p>
              <button type="button" className="atlas-reset-btn" onClick={resetFilters}>
                Reset filters
              </button>
            </div>
          ) : showFallback ? (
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
                    >
                      <button
                        type="button"
                        className="atlas-list-select"
                        aria-current={isSelected ? 'true' : undefined}
                        onClick={() => setSelectedId(node.id)}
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
          ) : (
            <div
              key="atlas-sigma"
              ref={stageRef}
              className="atlas-sigma-container"
              role="img"
              aria-label={`Knowledge graph with ${visibleNodes.length} items and ${visibleEdges.length} links`}
            />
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
                  Open in {selectedNode.kind === 'domain' ? 'Navigator' : 'Composer'}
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
                Select any node in the graph or list to inspect its links, health markers, and repair hints. Double-click a Desk folder or session to open it without modifying saved records.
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

      <div className="atlas-footer">
        <span>Sample wiki · invented data only · 100% local, zero network requests</span>
        <span>
          Showing {visibleNodes.length} of {scene.nodes.length} items · {visibleEdges.length} links
        </span>
      </div>
    </section>
  );
}
