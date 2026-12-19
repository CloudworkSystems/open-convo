# Cloudwork Canvas & Cloudwork Atlas: Neutral Scene Contract and Viewer Plan

Status: In progress (December 11, 2026): plan merged (#366, with owner choices D1–D4 recorded December 9, 2026); PR 1 merged (#372); PR 2 merged (#373); PR 3 (lazy-loaded `sigma` v4 + `graphology` Cloudwork Atlas viewer and accessible DOM fallback over `AtlasScene`) in review.

Written December 9, 2026, after read-only MIT license scouting of `https://github.com/xyflow/xyflow` (commit `510a0c407862637b4ee4e8c43ef17174e770fce0`) and `https://github.com/jacomyal/sigma.js` (commit `fe51921feb6ea2f601b18364e004295ec5b3af9a`) plus an isolated local verification spike in `apps/desk`.
**Builder:** a Desk building session (`cloudwork-agents[bot]` through `packages/push-gate`), starting code pull requests only after this plan merges on the owner's quoted yes, active `apps/desk` claims clear, and [PLAN.md](../../PLAN.md) build order permits (see "Pull Requests, In Order").
**Reviewers:** Codex on every pull request, plus an independent review (GrokBot using a non-Gemini model for Antigravity builds, or a fresh Claude review standing in after 60 minutes) with the privacy and security checklist ([AGENTS.md](../../AGENTS.md) "Independent reviews"), a coordinator check against this plan, and owner approval on GitHub for any new dependency or `.github/risk-allowlist.json` update.
**Finish line:** under "Finish Line" below.

## In Plain Words

Cloudwork Canvas and Cloudwork Atlas are two visual views inside the Desk (`apps/desk`):

- **Cloudwork Canvas** is an interactive flowchart-style map of folders, sessions, work items, notes, next steps, and (as their sources connect) rooms, plans, tasks, and repositories, with configurable nodes, `"whose turn"` status lines, and clickable actions.
- **Cloudwork Atlas** is a fast, Obsidian-style 2D knowledge graph over the local markdown wiki (`packages/atlas-index`, `packages/atlas-links`) and Desk records, showing real links, broken links, orphans, duplicates, status edges, and proposed synthesis connections.

Both views follow one strict rule: **a graph is always a viewer, never the source of truth.** Every node and edge is built in plain TypeScript into a **neutral scene** (`CanvasScene` and `AtlasScene`) from real records (`DeskState`, `packages/atlas-index`, `packages/atlas-links`, the work record, and the status feed). Rendering libraries (`@xyflow/react` for Canvas, `sigma` v4 + `graphology` for Atlas) only draw that scene and forward user gestures back to the Desk's own persistence and approval layers.

## Where This Sits

- **Foundations:** Follows [docs/foundations.md](../foundations.md) — especially principles 1 (approval gates), 2 (truthful status words), 4 (one authority per thing), 6 (local first, zero silent network), 7 (fail closed, save first), 9 (showing isn't permitting), 10 (act where the thought occurs), 15 (your layout is yours), 17 (durable sessions), and 18 (code holds the process).
- **Build order:** [PLAN.md](../../PLAN.md) stays the authority on build order ("a thin first version of the Canvas/Atlas/Navigator knowledge view"). This plan does not alter `PLAN.md`.
- **Aligns with existing Desk code and plans:**
  - [apps/desk/src/domain/canvas-layout.ts](../../apps/desk/src/domain/canvas-layout.ts) and [apps/desk/src/adapters/browser-canvas.ts](../../apps/desk/src/adapters/browser-canvas.ts): keeps separate, compare-and-swap (CAS) versioned, fail-closed Canvas geometry (`true-convo:desk:canvas-layout:v1`).
  - [docs/plans/work-record-views.md](work-record-views.md): one shared work record across Roadmap, Nexus Navigator, Canvas, and Atlas; Canvas stores only the owner's node positions (no agent-suggested positions and no rows in "Where We Differ").
  - [docs/design-notes/atlas-wiki-and-status-edges.md](../design-notes/atlas-wiki-and-status-edges.md) and [docs/plans/status-feed.md](status-feed.md): status edges on Canvas and Atlas mean `"whose turn"`, computed strictly in code from explicit linkage records, never guessed by a model or inferred from branch names.
  - [docs/plans/nexus-navigator-controls.md](nexus-navigator-controls.md) (owner choices D8 and D9): respects the boundary between **Nexus Navigator** (left sidebar) and **Nexus Composer** (center default home / Session View, keeping stored `nexusView: 'navigator'` legacy-safe). Opening a session or folder node from Canvas or Atlas routes cleanly to Nexus Composer / Navigator without rewriting workspace records.
- **Sample data first:** Until step 2's protected storage and live wiki/engine integrations pass their owner trials, Desk Canvas and Atlas run on invented sample data only, with zero network calls and zero CDNs.

## Core Architecture: Strictly Viewers Over a Neutral Scene

```text
Authoritative Sources (Read-Only Inputs)
  ├── DeskState (goals/folders, sessions, side chats, workItems, notes, runs)
  ├── packages/atlas-index + packages/atlas-links (markdown notes, resolved links, health, repairs)
  ├── Work Record & Rooms (when connected in later stages)
  └── Status Feed Snapshot (6 deterministic "whose turn" states, when connected)
                         │
                         ▼  (pure, deterministic, zero third-party deps)
Neutral Scene Builders (apps/desk/src/domain/)
  ├── canvas-scene.ts  ──▶  CanvasScene  (nodes, edges, bounds, action descriptors, warnings)
  └── atlas-scene.ts   ──▶  AtlasScene   (nodes, edges, healthSummary, repairHints, initialCoords)
                         │
          ┌──────────────┴──────────────┐
          ▼                             ▼
Canvas Viewer Adapter             Atlas Viewer Adapter
  (@xyflow/react + @xyflow/system)  (sigma v4 + graphology)
  + custom Ember nodes/edges        + accessible DOM/list fallback (when WebGL2 absent)
          │                             │
          ├── Geometry writes ONLY ──▶ BrowserCanvas (CAS IndexedDB / visit memory)
          └── User clicks / gestures ─▶ Typed SceneIntent ─▶ Desk commands / Composer / Approval gates
```

### Non-Negotiable Boundaries

1. **No renderer types in domain code:** `apps/desk/src/domain/canvas-scene.ts`, `atlas-scene.ts`, and `canvas-layout.ts` must never import `@xyflow/react`, `@xyflow/system`, `sigma`, or `graphology`.
2. **Layout never mutates records:** Dragging, resizing, reshaping, zooming, panning, or locking a node in Canvas writes *only* to `BrowserCanvas` (`CanvasLayoutRecord`), never to `DeskState` (`true-convo:desk:synthetic:v1`) or markdown wiki files.
3. **Showing is never permitting:** A clickable action button on a Canvas node (for example, *"Open"*, *"Show in Atlas"*, or a future agent action) emits a `SceneIntent` to the Desk's existing command, navigation, or approval pipeline. Planned actions whose backend is not yet connected render honestly as disabled with a plain reason (`Planned · not connected`), never as working controls.
4. **Space isolation holds everywhere:** When space bindings exist (`personal`, `business:<id>`, `family`, `unassigned`), nodes carry an explicit `spaceId` and stay visually fenced. Dragging a proposed edge across two different spaces displays an explicit cross-space warning and never silently widens memory scope or cloud sharing.
5. **One link parser for Atlas:** [packages/atlas-index](../../packages/atlas-index/src/index.mjs) already implements exact, tested markdown and `[[wiki]]` link resolution (including NFC normalization, `<...>` destinations, balanced brackets/parentheses, percent-encoding, and code/front-matter stripping). Desk must **not** duplicate that parser. Instead, PR 1 adds a pure, backwards-compatible `extractAtlasGraph(notes, options)` export to `packages/atlas-index` while leaving `buildAtlas(notes, options)` byte-for-byte unchanged.

## Neutral Scene Contract (v1)

### 1. Shared Identity & Safety Rules

- **Stable namespaced IDs:** Every scene node uses `<kind>:<recordId>` so distinct record types can share an underlying ID without colliding (matching existing [apps/desk/src/features/NexusViews.tsx](../../apps/desk/src/features/NexusViews.tsx) tests):
  - Canvas kinds: `domain`, `session`, `work`, `note`, `next-step` (live today), plus forward-compatible kinds `room`, `plan`, `task`, `repo` (rendered only when their source feed is present).
  - Atlas kinds: `wiki-note`, `wiki-folder`, `missing-target`, `domain`, `session`, `room`, `plan`, `task`, `work`, `synthesis-thread`, `artifact`, `repo`.
- **Fail-closed validation:** Scene IDs reject prototype-pollution keys (`__proto__`, `prototype`, `constructor`), control characters, empty IDs, and unknown record versions, matching `parseCanvasLayout` in [apps/desk/src/domain/canvas-layout.ts](../../apps/desk/src/domain/canvas-layout.ts).
- **Deterministic output:** Identical inputs always produce identical node/edge order and identical initial coordinates so unit tests and snapshots remain deterministic.

### 2. `CanvasScene` (`apps/desk/src/domain/canvas-scene.ts`)

```ts
export type CanvasNodeKind =
  | 'domain'
  | 'session'
  | 'work'
  | 'note'
  | 'next-step'
  | 'room'
  | 'plan'
  | 'task'
  | 'repo';

export type CanvasEdgeKind =
  | 'inside'
  | 'belongs-to'
  | 'side-chat-of'
  | 'depends-on'
  | 'produces'
  | 'status-edge'
  | 'proposed-link';

/** Exact 6 states from docs/plans/status-feed.md; computed in code, never by a model. */
export type StatusEdgeTurn =
  | 'blocked'     // Stuck: agent missed deadline
  | 'returned'    // Being fixed: builder owes next move
  | 'needs-you'   // Waiting on you: owner approval or decision
  | 'under-way'   // In review: reviewer / triage judge / coordinator
  | 'checked'     // Ready to merge: all gates green
  | 'unknown';    // No rule matched; never hidden

export interface SceneActionDescriptor {
  id:
    | 'open-in-composer'
    | 'select-in-navigator'
    | 'rename'
    | 'show-in-atlas'
    | 'open-room'
    | 'open-pr'
    | 'propose-agent-action';
  label: string;
  available: boolean;
  disabledReason?: string;
  /** True for any action that spawns work, changes files, or leaves the device. */
  approvalRequired: boolean;
}

export interface CanvasSceneNode {
  id: string;
  recordId: string;
  kind: CanvasNodeKind;
  title: string;
  subtitle?: string;
  spaceId?: string;
  status?: string;
  icon?: string;
  geometry: CanvasNodeLayout; // x, y, width, height, shape, positionLocked, shapeLocked
  actions: readonly SceneActionDescriptor[];
}

export interface CanvasSceneEdge {
  id: string;
  source: string;
  target: string;
  kind: CanvasEdgeKind;
  provenance: 'recorded' | 'computed' | 'proposed';
  turnState?: StatusEdgeTurn;
  label?: string;
}

export interface CanvasScene {
  schemaVersion: 1;
  nodes: readonly CanvasSceneNode[];
  edges: readonly CanvasSceneEdge[];
  bounds: { width: number; height: number };
  warnings: readonly string[];
}
```

- **Layout schema compatibility (`CanvasLayoutRecord`):** Existing `version: 1` records in `true-convo:desk:canvas-layout:v1` stay readable unchanged. Extending `NODE_ID` in `canvas-layout.ts` to allow `room`, `plan`, `task`, and `repo` happens only in the PR that introduces those node kinds, keeping fail-closed rejection for unknown kinds and malformed geometry.

### 3. `AtlasScene` (`apps/desk/src/domain/atlas-scene.ts`)

```ts
export type AtlasNodeKind =
  | 'wiki-note'
  | 'wiki-folder'
  | 'missing-target'
  | 'domain'
  | 'session'
  | 'room'
  | 'plan'
  | 'task'
  | 'work'
  | 'synthesis-thread'
  | 'artifact'
  | 'repo';

export type AtlasHealthFlag =
  | 'orphan'
  | 'duplicate'
  | 'too-long'
  | 'conflict'
  | 'missing-target';

export type AtlasEdgeKind =
  | 'wiki-link'
  | 'markdown-link'
  | 'broken-link'
  | 'belongs-to'
  | 'side-chat-of'
  | 'status-edge'
  | 'proposed-edge'
  | 'confirmed-edge'
  | 'synthesizes';

export interface AtlasSceneNode {
  id: string;
  recordId: string;
  kind: AtlasNodeKind;
  label: string;
  about?: string;
  path?: string;
  spaceId?: string;
  healthFlags: readonly AtlasHealthFlag[];
  degree: { in: number; out: number };
  /** Deterministic starting point; Sigma requires numeric x/y for every node. */
  initialPosition: { x: number; y: number };
}

export interface AtlasSceneEdge {
  id: string;
  source: string;
  target: string;
  kind: AtlasEdgeKind;
  status: 'confirmed' | 'proposed' | 'broken';
  turnState?: StatusEdgeTurn;
  detail?: string;
  repairHint?: {
    repairable: boolean;
    candidatePaths: readonly string[];
    reason?: string;
  };
}

export interface AtlasScene {
  schemaVersion: 1;
  nodes: readonly AtlasSceneNode[];
  edges: readonly AtlasSceneEdge[];
  healthSummary: {
    notes: number;
    folders: number;
    brokenLinks: number;
    orphans: number;
    duplicates: number;
    tooLong: number;
    conflicts: number;
  };
  warnings: readonly string[];
}
```

- **Handling broken links cleanly in WebGL:** Because `sigma` requires both endpoints of every edge to exist as nodes with `(x, y)` coordinates, `buildAtlasScene` emits a distinct synthetic `missing-target:<key>` ghost node for each unresolved link target and connects the source note to it with a `kind: 'broken-link'`, `status: 'broken'` edge carrying any repair hint from `packages/atlas-links` (`planRepairs`).
- **2D-first, 3D-ready:** Every `AtlasSceneNode` and `AtlasSceneEdge` is pure relational data (plus optional synthesis-thread links when Synthesis Threads ship), so the exact same `AtlasScene` can feed `sigma` v4 (2D WebGL2) today, an accessible DOM list fallback when WebGL2 is absent, and an optional 3D view later without changing the data model.

### 4. `packages/atlas-index` Additive Graph Helper

`buildAtlas(notes, options)` in [packages/atlas-index/src/index.mjs](../../packages/atlas-index/src/index.mjs) already resolves markdown and `[[wiki]]` references internally, but only returns `{ writes, removes, unchanged, conflicts, health, counts }`.

PR 1 adds a pure companion function `extractAtlasGraph(notes, options)` in `packages/atlas-index/src/index.mjs` that:
- Reuses the exact same path validation, front-matter `aboutNote`, `refsIn`, NFC lookup, and orphan/broken-link rules as `buildAtlas`.
- Returns `{ nodes: [{ path, folder, about, isIndex, isMap, lines }], edges: [{ source, target, kind, resolved, detail }], health, counts }` in deterministic UTF-16 sorted order.
- Leaves `buildAtlas(...)` and CLI `--json` output completely unchanged (all existing `packages/atlas-index` tests remain green without modification).

## Renderer Adoption: Take / Adapt / Leave

Backed by MIT license verification of `https://github.com/xyflow/xyflow` (`510a0c40`, root `LICENSE` MIT, zero nested license files) and `https://github.com/jacomyal/sigma.js` (`fe51921f`, root `LICENSE.txt` MIT, zero nested license files).

### Cloudwork Canvas: `xyflow` (`@xyflow/react` + `@xyflow/system`, MIT)

- **Take (`use` unchanged via npm):**
  - `@xyflow/react` and `@xyflow/system` for pan/zoom (`XYPanZoom`), pointer drag (`XYDrag`), `NodeResizer`, custom `nodeTypes`/`edgeTypes`, per-node behavior flags (`draggable`, `selectable`, `connectable`, `deletable`), context-menu callbacks (`onNodeContextMenu`, `onEdgeContextMenu`, `onPaneContextMenu`), and built-in keyboard/ARIA hooks (`ariaLabelConfig`).
- **Adapt (Desk's own thin layer):**
  - **Custom Ember node components:** Render Desk's node kinds with Ember CSS tokens ([apps/desk/brand/tokens.css](../../apps/desk/brand/tokens.css)). Interactive action buttons inside nodes carry `nodrag` and `nopan` classes so clicks execute actions instead of dragging.
  - **Preserve existing Canvas guarantees ([canvas-interactions.test.mjs](../../apps/desk/tests/foundation/canvas-interactions.test.mjs)):**
    - Map `positionLocked` -> `draggable: false` and `shapeLocked` -> `NodeResizer` `isVisible={false}` + disabled shape choices.
    - Keep `BrowserCanvas` CAS persistence (`onNodeDragStop` / `onResizeEnd`), `visit.temporary` route-switch retention, `data-preview-refresh-hold="canvas-layout"`, and `beforeunload` dirty guard.
    - Keep Desk's own context menu UI, Space+drag pan, click-select vs. double-click/Enter open (into **Nexus Composer**), Escape cancel, and fullscreen + full-window fallback with Tab focus-trap.
    - Keep a custom edge component calling `nodeAnchor` / `canvasConnectorPath` from [apps/desk/src/domain/canvas-layout.ts](../../apps/desk/src/domain/canvas-layout.ts) so `circle`, rounded `square`, and `triangle` nodes keep exact boundary-attached splines (owner choice D1).
  - Pass explicit `ariaLabelConfig` strings to guard against an upstream description ternary inversion noted during scouting in `A11yDescriptions/index.tsx`.
- **Leave:**
  - `@xyflow/vue`, `@xyflow/svelte`, `<MiniMap>`, `<Controls>`, `<Background>`, `<Attribution>` (hide attribution badge via `proOptions={{ hideAttribution: true }}`; keep MIT license text in `dist/licenses/`), and direct unguarded mutation of React Flow's store as app state.

### Cloudwork Atlas: `sigma.js` (`sigma` v4 + `graphology`, MIT)

- **Take (`use` unchanged via npm):**
  - `sigma` v4 (`v4.0.6`, ESM, `sideEffects: false`, runtime deps `events` + `graphology-utils`) + `graphology` for fast 2D WebGL2 Obsidian-style rendering, spatial picking, camera pan/zoom, and hover/click events.
  - v4 declarative `styles` + built-in primitives (dashed/colored/curved edges for broken links and `"whose turn"` status edges; bordered/colored nodes for orphans, duplicates, conflicts, and space boundaries) — avoiding custom GLSL shaders where built-in layers suffice.
- **Adapt / Build Thin Desk Layer (`rewrite`):**
  - **Thin React wrapper (`SigmaAtlas.tsx`):** `useEffect` mounts/kills `new Sigma(graph, container, options)` on a ref with the `graphology` `Graph` kept outside React state and deterministic `sigma.kill()` cleanup for React 19 StrictMode double-mounts.
  - **Zero-Worker deterministic layout first (owner choice D3):** Seed coordinates deterministically in `buildAtlasScene` and run bounded main-thread ForceAtlas2 (`graphology-layout-forceatlas2`) so no `blob:` Web Worker violates `script-src 'self'`. Re-evaluate `@sigma/layout-fa2-gpu` (MIT, GPU framebuffer ForceAtlas2, zero worker) later only if graphs exceed ~1,000 nodes and float-texture support is verified in macOS `WKWebView`.
  - **Accessible DOM / non-WebGL2 fallback:** Because `sigma` v4 calls `getContext('webgl2')` with no WebGL1 fallback, catch context-creation failure and `webglcontextlost` and render a clean, keyboard-accessible list/health view directly from `AtlasScene` (showing notes, broken links with repair hints, orphans, and status edges).
  - **Atlas UI copy update (owner choice D2):** Update the placeholder copy in [apps/desk/src/features/NexusViews.tsx](../../apps/desk/src/features/NexusViews.tsx) from `"A 3D map of what you know"` to `"Interactive knowledge graph (2D-first, 3D-ready)"` when PR 3 connects real Atlas rendering.
- **Leave:**
  - `'html'` node attachments (`attachment-converter.ts`: uses SVG `<foreignObject>`, `blob:`/`data:` URLs, and inline style strings — breaks strict CSP and taints canvases).
  - `@sigma/node-image`, `node-border`, `node-piechart`, `export-image`, `layer-leaflet`, `layer-maplibre`, `layer-webgl`, `website`.

## CSP, Offline Zero-CDN, Risk Review & Local Verification Spike Results

Desk enforces strict offline/CSP boundaries in [apps/desk/index.html](../../apps/desk/index.html), [apps/desk/vite.config.ts](../../apps/desk/vite.config.ts), [entry-policy.test.mjs](../../apps/desk/tests/foundation/entry-policy.test.mjs), [dev-boundary.test.mjs](../../apps/desk/tests/foundation/dev-boundary.test.mjs), and [development-source.test.ts](../../apps/desk/tests/foundation/development-source.test.ts).

On December 9, 2026 (owner choice D4), an isolated throwaway spike against `apps/desk` (`c301162`, deleted after measurement) installed exact versions `@xyflow/react@13.0.3`, `sigma@4.0.6`, `graphology@0.26.0`, and `graphology-layout-forceatlas2@0.10.1` and verified all four gates live:

1. **Strict CSP & Zero-CDN verified live in Playwright Chromium (`0` CSP violations, `0` console/page errors, `0` external requests):**
   - **Dev (`vite`, nonce CSP, no `'unsafe-inline'`):** Canvas (`@xyflow/react` nodes, custom `canvasConnectorPath` SVG edges, clickable `nodrag nopan` button) and Atlas (`sigma` v4 WebGL2 mount, `sigma.kill()` unmount/remount, and simulated WebGL2-unavailable DOM fallback) all passed cleanly.
   - **Production (`index.html` `style-src 'self'; script-src 'self'; connect-src 'self'`):** Passed cleanly; `@xyflow/react/dist/style.css` emitted as a separate same-origin `.css` file (`assetsInlineLimit: 0`).
   - **Hosted preview (`DESK_CLOUD_PREVIEW=1`, `style-src-elem 'self' 'unsafe-inline'; style-src-attr 'none'`):** Passed cleanly with `0` `securitypolicyviolation` events, confirming both React Flow and Sigma v4 rely on CSSOM (`element.style.*`) rather than HTML `style="..."` attributes.
2. **React 19.3.1 + TypeScript 7.0.2 (`tsc --noEmit`) + Vite 8.3.5 (`build`, `build:native-proof`, `DESK_CLOUD_PREVIEW=1`):**
   - Passed with **0 TypeScript errors** and all three Vite builds succeeding (`158–400 ms`).
   - **Observed gotchas to carry into PR 2 / PR 3:**
     - `sigma@4.0.6` is published as `latest` on npm and removes v3's `allowInvalidContainer` from `SigmaOptions`; PR 3 must code strictly against v4 types.
     - `@xyflow/react@13.0.3` pulls `react-compiler-runtime@1.0.0` (MIT in `package.json`, no standalone LICENSE file in tarball), which emits one benign Vite 8 / Rolldown notice (`[MODULE_LEVEL_DIRECTIVE] "use no memo"`).
3. **Measured Lazy-Loaded Bundle Sizes (`React.lazy` code-splitting):**
   - **Main entry (`index-*.js` / `index-*.css`):** Baseline `764.71 kB` (`220.19 kB` gzip) -> `745.45 kB` (`214.91 kB` gzip) JS and `92.27 kB` (`16.75 kB` gzip) CSS — **0 KB added to Nexus Composer initial load**.
   - **Lazy Cloudwork Canvas chunk (`@xyflow/react` + `@xyflow/system` + `zustand` + `d3-*`):** **`250.61 kB`** raw / **`86.14 kB`** gzip JS + **`15.99 kB`** raw / **`2.70 kB`** gzip CSS.
   - **Lazy Cloudwork Atlas chunk (`sigma@4.0.6` + `graphology@0.26.0` + `graphology-layout-forceatlas2@0.10.1`):** **`448.43 kB`** raw / **`111.91 kB`** gzip JS + **`0 kB`** CSS.
4. **Transitive License Audit & Risk Hold ([docs/plans/risk-review.md](risk-review.md)):**
   - Audited all **26** new runtime/type packages installed across the four direct dependencies (`0` npm vulnerabilities, **100% permissive**, zero copyleft):
     - **MIT (17):** `@xyflow/react@13.0.3`, `@xyflow/system@1.0.1`, `classcat@5.0.5`, `zustand@5.1.0`, `react-compiler-runtime@1.0.0`, `sigma@4.0.6`, `events@3.3.0`, `graphology@0.26.0`, `graphology-types@0.24.8`, `graphology-utils@2.5.2`, `graphology-layout-forceatlas2@0.10.1`, `@types/d3-color@3.1.3`, `@types/d3-drag@3.0.7`, `@types/d3-interpolate@3.0.4`, `@types/d3-selection@3.0.14`, `@types/d3-transition@3.0.9`, `@types/d3-zoom@3.0.9`.
     - **ISC (8):** `d3-color@3.1.1`, `d3-dispatch@3.0.2`, `d3-drag@3.0.1`, `d3-interpolate@3.0.2`, `d3-selection@3.0.1`, `d3-timer@3.0.2`, `d3-transition@3.0.2`, `d3-zoom@3.0.1`.
     - **BSD-3-Clause (1):** `d3-ease@3.0.2`.
   - Adding these packages in PR 2 / PR 3 will trigger the deterministic `needs-owner: risk` hold (`New dependency`). Each dependency PR must update `.github/risk-allowlist.json` (protected path — owner approves on GitHub), add new source files to `DEVELOPMENT_SOURCE_FILES` in [apps/desk/scripts/development-source.mjs](../../apps/desk/scripts/development-source.mjs), and emit third-party license notices into `dist/licenses/` in [apps/desk/vite.config.ts](../../apps/desk/vite.config.ts).
   - *Remaining native check for PR 2 / PR 3:* Playwright Chromium WebGL2 is verified; macOS `WKWebView` WebGL2 rendering in True Convo Test (`build:native-proof`) will be verified during the PR 2 / PR 3 Owner Trial.

## Pull Requests, In Order

1. **PR 0 — Plan (this document):** Merges on the owner's quoted yes after Codex review and independent privacy/security checklist. Touches no code, `PLAN.md`, `STATUS.md`, or claimed files.
2. **PR 1 — Zero-dependency Neutral Scene Contract + `packages/atlas-index` graph helper:**
   - Adds `extractAtlasGraph(notes, options)` in `packages/atlas-index/src/index.mjs` with unit tests (`buildAtlas` output unchanged) and records a dated additive revision note in [docs/plans/atlas-index-engine.md](atlas-index-engine.md).
   - Adds `apps/desk/src/domain/canvas-scene.ts` and `apps/desk/src/domain/atlas-scene.ts` with strict fail-closed validation, deterministic coordinate seeding, and unit tests.
   - Refactors existing SVG `Canvas` in `NexusViews.tsx` to render from `CanvasScene` while passing 100% of existing `canvas-interactions.test.mjs` and `canvas-layout.test.ts` tests.
   - **Zero new npm dependencies, zero `apps/mac` changes, zero fixture churn.**
3. **PR 2 — Cloudwork Canvas on `@xyflow/react` (lazy-loaded chunk):**
   - Gated on PR 1 merging, active `apps/desk` claims clearing, and owner approval of the `@xyflow/react` dependency/risk-allowlist update.
   - Replaces the hand-rolled SVG pan/zoom/drag surface in `Canvas` with the lazy-loaded `@xyflow/react` adapter over `CanvasScene` + `BrowserCanvas`, keeping all shape/lock/CAS/keyboard/fullscreen invariants (D1) and adding `nodrag`/`nopan` clickable node actions.
   - Reports exact gzipped chunk sizes and passes full `npm run check` including strict CSP checks.
4. **PR 3 — Cloudwork Atlas on `sigma` v4 + `graphology` (lazy-loaded chunk + DOM fallback):**
   - Gated on PR 1 merging and owner approval of the `sigma` + `graphology` + `graphology-layout-forceatlas2` dependency/risk-allowlist update.
   - Replaces the Atlas placeholder with the lazy-loaded `SigmaAtlas` WebGL2 viewer over `AtlasScene` (invented sample wiki + Desk records), updates the placeholder heading per D2, uses deterministic seeded + bounded main-thread ForceAtlas2 layout per D3, renders real links, dashed broken-link edges to ghost nodes, orphan/duplicate/too-long/conflict markers, hover neighborhood highlight, click-to-open in **Nexus Composer**, and the automatic non-WebGL2 DOM fallback.
5. **PR 4 — Live Status Edges & Interactive Atlas Synthesis Loop (gated on prerequisites):**
   - Starts only after each named prerequisite passes its owner trial:
     - **Status edges (`"whose turn"`):** gated on [docs/plans/status-feed.md](status-feed.md) + explicit saved session-to-PR link records.
     - **Rooms, Plans, Tasks, Repos nodes:** gated on Engine Join / Work Record ([docs/plans/work-record-views.md](work-record-views.md)) supplying those records to Desk.
     - **Locate -> Plot proposed edges -> Synthesize -> Persist:** gated on Memory Steward / Synthesis Thread wiring and space bindings ([PLAN.md](../../PLAN.md) step 5).

Each code PR updates [STATUS.md](../../STATUS.md).

## When It Goes Wrong

Answering the five questions of [docs/plans/when-it-goes-wrong.md](when-it-goes-wrong.md):

1. **No connection:** Both Canvas and Atlas run 100% locally with zero CDN or outside network requests. If an AI model, local engine helper, or status feed is offline, saved Desk records and local wiki notes still render normally; any unavailable status edge shows `"Unknown"` or its last snapshot time instead of hiding nodes or crashing.
2. **Interrupted:** If the owner quits, reloads, crashes, or the Mac sleeps during a drag, resize, or layout edit, `BrowserCanvas` CAS saves ensure previously committed geometry and `DeskState` are never half-written or corrupted. Unsaved/failed Canvas layout changes remain visible in visit memory across route switches with a `beforeunload` reload guard. Atlas never auto-mutates wiki notes; any unconfirmed proposed edge stays clearly marked as a draft or discards cleanly without touching saved notes.
3. **Empty or first run:** On an empty workspace, Canvas shows `"Create a folder or session in Navigator to begin a map."` On an empty wiki or when filters match zero nodes, Atlas shows a plain empty state naming why nothing appears (for example, `"No notes match your current filter."`) with a one-click **Reset filters** button and never passes an empty/invalid bounding state that crashes Sigma's camera.
4. **Denied or stuck:** Neither view requests a new macOS permission or password prompt. If IndexedDB layout storage is unavailable, corrupt, or changed in another tab (`BrowserCanvas` conflict or newer schema version), Canvas keeps the stored bytes untouched, blocks silent overwrites, lets the owner keep reading and navigating, and offers a clean **Reload saved layout** button. If WebGL2 is unavailable or triggers `webglcontextlost`, Atlas automatically switches to its accessible DOM list/health view with a plain notice and a **Retry graph view** button. Pressing `Escape` always cancels an active drag/resize, closes context menus, or exits fullscreen without trapping focus. Clicking any node action that needs approval routes to the standard cancelable approval flow; dragging a proposed edge across two different spaces shows an explicit cross-space warning and waits for confirmation.
5. **The error message:** Plain English with zero code words or stack traces, for example:
   - `"Canvas layout could not be saved. Your changes remain visible for this visit; the previous saved layout was kept."`
   - `"Interactive graph view is unavailable on this screen. Showing the list and link health view instead."`
   - `"These two items live in different spaces. Connecting them here will not share memories across spaces."`

## Finish Line

1. `npm test` in `packages/atlas-index` and `npm run check` in `apps/desk` (TypeScript 7 typecheck, Vite production + `native-proof` builds, unit tests, Playwright browser tests including `dev-boundary.test.mjs`, `entry-policy.test.mjs`, `development-source.test.ts`, and `canvas-interactions.test.mjs`) pass with zero CSP errors and zero outside network calls.
2. Exact gzipped bundle sizes for the lazy-loaded Canvas and Atlas chunks are recorded in the PR description, confirming **Nexus Composer** initial load stays unchanged.
3. Owner trial checks (one check for every behavior promised above and in "When It Goes Wrong"):
   - **Viewer-only invariant:** Open Canvas and Atlas, select/drag/resize/lock/reshape nodes, switch tabs, and verify `DeskState` (sessions, drafts, folders, notes) is byte-for-byte unchanged.
   - **Navigator & Composer alignment (D8/D9):** Single-click selects a node in Canvas/Atlas; double-click, `Enter`, or context-menu **Open** opens the folder or session cleanly in **Nexus Composer** without mutating workspace records.
   - **Canvas geometry & actions (D1):** Verify custom shapes (`rectangle`, `square`, `circle`, `triangle`), boundary-attached connectors, `positionLocked` / `shapeLocked`, Space+drag pan, zoom, Escape cancel, fullscreen + focus trap, and `nodrag`/`nopan` clickable node actions (planned actions clearly marked `Planned · not connected`).
   - **Atlas knowledge graph & health (D2/D3):** Load the invented sample wiki in Atlas and verify real links, dashed broken-link edges to ghost nodes (with repair hints from `packages/atlas-links`), orphan and duplicate highlights, hover neighborhood isolation, and zero external requests offline.
   - **No connection / offline:** Disconnect network (and stop local models); confirm both Canvas and Atlas load, pan, zoom, filter, and navigate cleanly.
   - **Interrupted / layout conflict & plain-English errors:** Trigger a Canvas write failure, a competing-tab revision conflict, and corrupt/unavailable IndexedDB storage; confirm committed bytes stay intact, temporary geometry survives switching tabs, reload warns before discarding unsaved layout changes, the **Reload saved layout** button recovers cleanly, and every warning uses plain English with no code words or stack traces.
   - **Empty / first run:** Open both Canvas and Atlas on an empty workspace and under zero-match filters; confirm plain empty states and one-click **Reset filters** work without errors.
   - **WebGL2 unavailable fallback:** Simulate missing/lost WebGL2 context in Playwright; confirm Atlas automatically switches to the accessible DOM list/health view with the plain-English notice (`"Interactive graph view is unavailable on this screen. Showing the list and link health view instead."`) and **Retry graph view** button.
   - **Cross-space warning (PR 4):** Once space bindings and drag-to-propose edges land in PR 4, drag a proposed edge between two nodes in different spaces; confirm the plain-English cross-space warning appears (`"These two items live in different spaces. Connecting them here will not share memories across spaces."`), requires explicit confirmation, and never widens memory visibility or cloud sharing.
   - **Native proof (`apps/mac` WKWebView):** Load `build:native-proof` in True Convo Test and verify both Canvas and Atlas render cleanly under `./` relative asset paths and strict CSP.

## Owner Decisions (December 9, 2026)

1. **D1 — Custom Canvas shapes in React Flow (Decided: Yes):** Keep compatibility with the 4 existing shapes (`rectangle`, `square`, `circle`, `triangle`) and rounded ray-intersection connectors (`canvasConnectorPath`) for saved `CanvasLayoutRecord` v1 records via a custom React Flow edge/node renderer, while defaulting new operational node kinds (`room`, `plan`, `task`, `repo`) to structured Ember cards.
2. **D2 — Atlas placeholder copy (Decided: Yes):** When PR 3 connects real `sigma` v4 rendering, update the placeholder heading in `NexusViews.tsx` from `"A 3D map of what you know"` to `"Interactive knowledge graph (2D-first, 3D-ready)"`.
3. **D3 — Atlas layout engine (Decided: Yes):** Start with deterministic seeded coordinates + bounded main-thread ForceAtlas2 (`graphology-layout-forceatlas2`, zero Web Workers, zero WebGL float-texture extension risk), and benchmark `@sigma/layout-fa2-gpu` later only if graphs exceed ~1,000 nodes.
4. **D4 — Local verification spike & promotion (Decided: Option A spike passed, then promoted now):** Ran the isolated throwaway spike first, verified all CSP / React 19 / TS 7 / WebGL2 / bundle / transitive-license gates, deleted the throwaway copy, and promoted this plan PR to `OPEN-CONVO`.

---
— Antigravity, Cloudwork Canvas & Atlas neutral scene plan thread
