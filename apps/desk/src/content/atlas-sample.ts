import type { AtlasIndexGraphInput, AtlasLinkRepairPlanInput } from '../domain/atlas-scene';

/**
 * Invented sample wiki graph matching packages/atlas-index extractAtlasGraph()
 * output. Used for offline preview until a live local wiki folder connects.
 */
export const SAMPLE_ATLAS_WIKI: AtlasIndexGraphInput = Object.freeze<AtlasIndexGraphInput>({
  nodes: [
    {
      path: 'INDEX.md',
      folder: '',
      about: 'Hand-written index note (conflicts with generated INDEX.md).',
      isIndex: true,
      isMap: false,
      lines: 14,
    },
    {
      path: 'MAP.md',
      folder: '',
      about: 'Generated root map of the sample wiki.',
      isIndex: false,
      isMap: true,
      lines: 12,
    },
    {
      path: 'archive/basil-a.md',
      folder: 'archive',
      about: 'Duplicate copy of spring basil germination notes.',
      isIndex: false,
      isMap: false,
      lines: 18,
    },
    {
      path: 'archive/basil-b.md',
      folder: 'archive',
      about: 'Duplicate copy of spring basil germination notes.',
      isIndex: false,
      isMap: false,
      lines: 18,
    },
    {
      path: 'garden/plan.md',
      folder: 'garden',
      about: 'Balcony herb garden layout and planting sequence.',
      isIndex: false,
      isMap: false,
      lines: 42,
    },
    {
      path: 'garden/seeds.md',
      folder: 'garden',
      about: 'Seed packets and frost-date planting windows.',
      isIndex: false,
      isMap: false,
      lines: 28,
    },
    {
      path: 'garden/sunlight.md',
      folder: 'garden',
      about: 'South-facing rail sun hours across spring and summer.',
      isIndex: false,
      isMap: false,
      lines: 24,
    },
    {
      path: 'garden/watering.md',
      folder: 'garden',
      about: 'Morning drip schedule and moisture check cues.',
      isIndex: false,
      isMap: false,
      lines: 31,
    },
    {
      path: 'notes/rain-barrel-idea.md',
      folder: 'notes',
      about: 'Unlinked rainwater catchment sketch.',
      isIndex: false,
      isMap: false,
      lines: 15,
    },
    {
      path: 'workshop/containers.md',
      folder: 'workshop',
      about: 'Terracotta and cedar planter drainage measurements.',
      isIndex: false,
      isMap: false,
      lines: 245,
    },
    {
      path: 'workshop/soil-mix.md',
      folder: 'workshop',
      about: 'Lightweight potting mix ratios for balcony herbs.',
      isIndex: false,
      isMap: false,
      lines: 36,
    },
  ],
  edges: [
    {
      source: 'garden/plan.md',
      target: 'garden/watering.md',
      kind: 'markdown-link',
      resolved: true,
      detail: 'watering.md',
    },
    {
      source: 'garden/plan.md',
      target: 'garden/sunlight.md',
      kind: 'markdown-link',
      resolved: true,
      detail: 'sunlight.md',
    },
    {
      source: 'garden/plan.md',
      target: 'workshop/containers.md',
      kind: 'wiki-link',
      resolved: true,
      detail: '[[containers]]',
    },
    {
      source: 'garden/plan.md',
      target: null,
      kind: 'markdown-link',
      resolved: false,
      detail: '../old/seeds.md',
    },
    {
      source: 'garden/watering.md',
      target: 'workshop/soil-mix.md',
      kind: 'markdown-link',
      resolved: true,
      detail: '../workshop/soil-mix.md',
    },
    {
      source: 'garden/watering.md',
      target: null,
      kind: 'wiki-link',
      resolved: false,
      detail: '[[compost-guide]]',
    },
    {
      source: 'garden/seeds.md',
      target: 'garden/sunlight.md',
      kind: 'wiki-link',
      resolved: true,
      detail: '[[sunlight]]',
    },
    {
      source: 'workshop/containers.md',
      target: 'workshop/soil-mix.md',
      kind: 'markdown-link',
      resolved: true,
      detail: 'soil-mix.md',
    },
    {
      source: 'archive/basil-a.md',
      target: 'garden/seeds.md',
      kind: 'wiki-link',
      resolved: true,
      detail: '[[seeds]]',
    },
    {
      source: 'archive/basil-b.md',
      target: 'garden/seeds.md',
      kind: 'wiki-link',
      resolved: true,
      detail: '[[seeds]]',
    },
  ],
  health: [
    {
      kind: 'broken-link',
      path: 'garden/plan.md',
      detail: '../old/seeds.md',
    },
    {
      kind: 'broken-link',
      path: 'garden/watering.md',
      detail: '[[compost-guide]]',
    },
    {
      kind: 'conflict',
      path: 'INDEX.md',
      detail: 'Hand-written INDEX.md left untouched.',
    },
    {
      kind: 'duplicate',
      path: 'archive/basil-a.md',
      detail: 'Same text: archive/basil-a.md, archive/basil-b.md',
    },
    {
      kind: 'orphan',
      path: 'notes/rain-barrel-idea.md',
      detail: 'No other note links here.',
    },
    {
      kind: 'too-long',
      path: 'workshop/containers.md',
      detail: '245 lines is over the limit of 200.',
    },
  ],
  counts: {
    notes: 9,
    folders: 4,
    'broken-link': 2,
    orphan: 1,
    duplicate: 1,
    'too-long': 1,
    conflict: 1,
  },
});

/**
 * Invented link repair plan matching packages/atlas-links planRepairs() output
 * for SAMPLE_ATLAS_WIKI.
 */
export const SAMPLE_ATLAS_REPAIRS: AtlasLinkRepairPlanInput = Object.freeze({
  repairs: [
    {
      path: 'garden/plan.md',
      line: 9,
      from: '../old/seeds.md',
      to: 'seeds.md',
      dest: 'garden/seeds.md',
    },
  ],
  needsYou: [
    {
      path: 'garden/watering.md',
      line: 14,
      link: '[[compost-guide]]',
      candidates: [],
      reason: 'No matching note found.',
    },
  ],
});
