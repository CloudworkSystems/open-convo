import test from 'node:test';
import assert from 'node:assert/strict';
import {
  chmodSync,
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  renameSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  applyOperation,
  buildStartupDigest,
  CATEGORIES,
  detectFirstUseFlags,
  DIGEST_HEADER,
  emptyState,
  fromClarityPreferredTerm,
  hasControlCharacters,
  lookupTerm,
  MAX_FILE_BYTES,
  normalizeTerm,
  parseSyntacticIndex,
  renderSyntacticIndex,
  SECRET_REFUSAL,
  TENTATIVE_PREFIX,
} from '../src/index.mjs';
import {
  acquireSampleLock,
  INDEX_FILE,
  LOCK_FILE,
  LOG_FILE,
  MARKER_FILE,
  RECLAIM_LOCK_FILE,
  runSampleCommand,
} from '../src/sample.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const FIXTURE_MD = readFileSync(join(HERE, 'fixtures', 'sample-index.md'), 'utf8');
const NOW = '2026-10-15T12:00:00Z';

function makeTempDir(prefix = 'si-test-') {
  return mkdtempSync(join(tmpdir(), prefix));
}

function makeClarityRecord(overrides = {}) {
  const base = {
    schema_version: 'open-convo.communication-preference.v1',
    id: 'communication-preference-sample-001',
    kind: 'communication_preference',
    status: 'active',
    owner_visible: true,
    preference: {
      version: 1,
      active: true,
      category: 'terminology',
      trigger: 'deployment pipeline',
      statement: 'When "deployment pipeline" is relevant, use "release step".',
      preferred_wording: 'release step',
      durability: 'core',
      scope: ['owner_private', 'topic:terminology'],
      retrieval: { mode: 'active_owner_private', passive_promotion_allowed: false },
    },
    approval: {
      signal: 'remember_preferred_term',
      strength: 'explicit_approved',
      direct_user_action: true,
    },
    provenance: {
      source_action: 'remember_preferred_term',
      source_record_id: 'msg-secret-999',
      source_refs: ['trueconvo://session/sess-42/message/msg-secret-999#preferred-term'],
      captured_at: NOW,
    },
    audit: {
      created_at: NOW,
      updated_at: NOW,
      actions: [{ action: 'remember', actor: 'owner-private-id', at: NOW, reason: 'explicit' }],
    },
    access: { visibility: 'owner_private', owner_id: 'owner-private-id' },
  };
  return {
    ...base,
    ...overrides,
    preference: { ...base.preference, ...(overrides.preference ?? {}) },
    approval: { ...base.approval, ...(overrides.approval ?? {}) },
  };
}

// ---------------------------------------------------------------------------
// 1. Parse and deterministic round-trip
// ---------------------------------------------------------------------------
test('1. parse and deterministic round-trip including escaped pipes and [tentative] prefix', () => {
  const { state } = parseSyntacticIndex(FIXTURE_MD);
  assert.equal(state.entries.length, 6);
  assert.equal(state.lastUpdated, '2026-10-15');
  const pipeEntry = state.entries.find((e) => e.term === 'Pipe Rule');
  assert.equal(pipeEntry.definition, 'Use `a|b` syntax in cue sheets to mark simultaneous triggers.');

  const rendered1 = renderSyntacticIndex(state);
  const rendered2 = renderSyntacticIndex(parseSyntacticIndex(rendered1).state);
  assert.equal(rendered1, rendered2);

  // Backslash + pipe edge case and [tentative] round-trip.
  const s0 = emptyState({ lastUpdated: '2026-10-15' });
  const r1 = applyOperation(s0, {
    opId: 'op-1',
    kind: 'capture',
    now: NOW,
    actor: 'agent',
    actorId: 'agent-a',
    term: 'Cue\\|Split',
    definition: 'Literal backslash-pipe \\| and pipe | in one cue.',
    category: 'conventions',
    status: 'tentative',
    source: 'slash_si',
  });
  assert.match(r1.markdown, /\[tentative\] /);
  const reparsed = parseSyntacticIndex(r1.markdown).state;
  assert.equal(reparsed.entries.length, 1);
  assert.equal(reparsed.entries[0].term, 'Cue\\|Split');
  assert.equal(reparsed.entries[0].definition, 'Literal backslash-pipe \\| and pipe | in one cue.');
  assert.equal(reparsed.entries[0].status, 'tentative');
  assert.equal(renderSyntacticIndex(reparsed), r1.markdown);
});

// ---------------------------------------------------------------------------
// 2. Parse refusals
// ---------------------------------------------------------------------------
test('2. parse refusals: missing section, unknown heading, duplicates (case & NFC/NFD), control chars, secrets, >256 KiB', () => {
  // Missing section
  const missingSec = FIXTURE_MD.replace('## File Paths\n\n| Term | Definition |\n|---|---|\n', '');
  assert.throws(() => parseSyntacticIndex(missingSec), /missing required section "File Paths"/i);

  // Unknown heading
  const unknownSec = `${FIXTURE_MD}\n## Extra Random Section\n\n| Term | Definition |\n|---|---|\n`;
  assert.throws(() => parseSyntacticIndex(unknownSec), /Unknown Syntactic Index section on line/);

  // Case-insensitive duplicate across rows
  const dupCase = FIXTURE_MD.replace(
    '| SR | Stage Right (the performer\'s right when facing the audience). |',
    '| SR | Stage Right (the performer\'s right when facing the audience). |\n| q2q | Lowercase duplicate. |',
  );
  assert.throws(() => parseSyntacticIndex(dupCase), /Duplicate term on line/);

  // Unicode NFC vs NFD duplicate ("café" composed vs decomposed)
  const nfc = 'caf\u00e9';
  const nfd = 'cafe\u0301';
  const dupUnicode = FIXTURE_MD.replace(
    '| Green Room | Backstage lounge where performers wait before entrances. |',
    `| ${nfc} | Composed spelling. |\n| ${nfd} | Decomposed spelling. |`,
  );
  assert.throws(() => parseSyntacticIndex(dupUnicode), /Duplicate term/);

  // Control character
  const withCtrl = `${FIXTURE_MD.slice(0, 40)}\u0007${FIXTURE_MD.slice(40)}`;
  assert.throws(() => parseSyntacticIndex(withCtrl), /disallowed control character/i);

  // Hand-pasted secret in Markdown cell (refused without echoing secret)
  const syntheticSecret = ['sk', 'example000123456'].join('-');
  const withSecret = FIXTURE_MD.replace(
    '| Green Room | Backstage lounge where performers wait before entrances. |',
    `| Green Room | Token ${syntheticSecret} pasted by mistake. |`,
  );
  assert.throws(
    () => parseSyntacticIndex(withSecret),
    (err) => {
      assert.equal(err.message, SECRET_REFUSAL);
      assert.ok(!err.message.includes(syntheticSecret));
      return true;
    },
  );

  // > 256 KiB file
  const oversized = `${FIXTURE_MD}${' '.repeat(MAX_FILE_BYTES + 100)}`;
  assert.throws(() => parseSyntacticIndex(oversized), /exceeds the .*byte limit/i);
});

// ---------------------------------------------------------------------------
// 3. Lookup ranking
// ---------------------------------------------------------------------------
test('3. lookup ranking: exact > prefix > substring, not_found, includeTentative flag', () => {
  let state = emptyState({ lastUpdated: '2026-10-15' });
  const add = (opId, term, def, status = 'active') => {
    state = applyOperation(state, {
      opId,
      kind: 'capture',
      now: NOW,
      actor: status === 'active' ? 'person' : 'agent',
      actorId: status === 'active' ? 'person' : 'agent-a',
      term,
      definition: def,
      category: 'acronyms',
      status,
      source: status === 'active' ? 'manual' : 'slash_si',
    }).state;
  };
  add('op-1', 'Cue', 'Exact match cue term.');
  add('op-2', 'CueSheet', 'Prefix match cue sheet.');
  add('op-3', 'Q2Q', 'Substring match referencing cue timing.');
  add('op-4', 'CueDraft', 'Tentative cue prefix entry.', 'tentative');

  const res = lookupTerm(state, 'cue');
  assert.equal(res.status, 'found');
  assert.equal(res.exact.term, 'Cue');
  assert.deepEqual(
    res.matches.map((m) => m.term),
    ['Cue', 'CueDraft', 'CueSheet', 'Q2Q'],
  );

  const activeOnly = lookupTerm(state, 'cue', { includeTentative: false });
  assert.deepEqual(
    activeOnly.matches.map((m) => m.term),
    ['Cue', 'CueSheet', 'Q2Q'],
  );

  const missing = lookupTerm(state, 'nonexistent-term');
  assert.equal(missing.status, 'not_found');
  assert.equal(missing.exact, null);
  assert.deepEqual(missing.matches, []);
});

// ---------------------------------------------------------------------------
// 4. First-use flag detection
// ---------------------------------------------------------------------------
test('4. first-use flag detection: explicit index:, phonetic/lexical inline shorthands, prose/code/URL skips', () => {
  const explicit1 = detectFirstUseFlags('index: Q2Q, Cue-to-Cue rehearsal');
  assert.equal(explicit1.length, 1);
  assert.equal(explicit1[0].kind, 'explicit_index');
  assert.equal(explicit1[0].term, 'Q2Q');
  assert.equal(explicit1[0].definition, 'Cue-to-Cue rehearsal');

  const explicit2 = detectFirstUseFlags('Index: SR - Stage Right');
  assert.equal(explicit2.length, 1);
  assert.equal(explicit2[0].term, 'SR');
  assert.equal(explicit2[0].definition, 'Stage Right');

  const inlinePos = detectFirstUseFlags(
    'We run Q2Q (Cue-to-Cue rehearsal) on SR (Stage Right) with StageOp (Stage Operator) tonight.',
  );
  assert.deepEqual(
    inlinePos.map((c) => ({ kind: c.kind, term: c.term, def: c.definition })),
    [
      { kind: 'first_use_flag', term: 'Q2Q', def: 'Cue-to-Cue rehearsal' },
      { kind: 'first_use_flag', term: 'SR', def: 'Stage Right' },
      { kind: 'first_use_flag', term: 'StageOp', def: 'Stage Operator' },
    ],
  );

  // Ordinary parenthetical prose, code blocks, URLs, years, filler asides MUST be skipped.
  const negatives = [
    'We rehearse tonight (after the show).',
    "Let's meet Monday (at noon).",
    'We visited NASA (in Houston).',
    'We visited NASA (my favorite stop).',
    'Ask StageOp (my favorite stop) later.',
    'Check Q2Q (see above) or SR (optional).',
    'See season (2026) notes.',
    'Inline `SR (Stage Right)` stays untouched.',
    '```\nQ2Q (Cue-to-Cue rehearsal)\nindex: SR, Stage Right\n```',
    'Link https://example.com/SR (Stage Right) ignored when part of URL.',
  ];
  for (const sample of negatives) {
    assert.deepEqual(detectFirstUseFlags(sample), [], `Expected zero matches for: ${sample}`);
  }
});

// ---------------------------------------------------------------------------
// 5. Capture, tune, remove, and undo (including rename undo-after-undo)
// ---------------------------------------------------------------------------
test('5. capture, tune, remove, undo, stale revision refusal, and dual-term rename undo-after-undo', () => {
  let state = emptyState({ lastUpdated: '2026-10-15' });

  // Capture A
  const c1 = applyOperation(state, {
    opId: 'op-1',
    kind: 'capture',
    now: NOW,
    actor: 'person',
    actorId: 'person',
    term: 'Alpha',
    definition: 'First rehearsal slot.',
    category: 'conventions',
    status: 'active',
    source: 'manual',
  });
  state = c1.state;

  // Duplicate capture refused (case-insensitive)
  assert.throws(
    () =>
      applyOperation(state, {
        opId: 'op-dup',
        kind: 'capture',
        now: NOW,
        actor: 'person',
        actorId: 'person',
        term: 'alpha',
        definition: 'Duplicate.',
        category: 'conventions',
        status: 'active',
        source: 'manual',
      }),
    /already in the Syntactic Index/i,
  );

  // In-place tune + undo of in-place tune (must NOT be blocked by same entry occupying same name)
  const tInPlace = applyOperation(state, {
    opId: 'op-2',
    kind: 'tune',
    now: NOW,
    actor: 'person',
    actorId: 'person',
    expectedRevision: state.revision,
    term: 'Alpha',
    definition: 'Updated first rehearsal slot.',
  });
  state = tInPlace.state;
  assert.equal(state.entries[0].definition, 'Updated first rehearsal slot.');

  // Stale expectedRevision refused
  assert.throws(
    () =>
      applyOperation(state, {
        opId: 'op-stale',
        kind: 'tune',
        now: NOW,
        actor: 'person',
        actorId: 'person',
        expectedRevision: 0,
        term: 'Alpha',
        definition: 'Stale.',
      }),
    /changed since you loaded it/i,
  );

  const uInPlace = applyOperation(state, {
    opId: 'op-3',
    kind: 'undo',
    now: NOW,
    actor: 'person',
    actorId: 'person',
    expectedRevision: state.revision,
    targetOpId: 'op-2',
  });
  state = uInPlace.state;
  assert.equal(state.entries[0].definition, 'First rehearsal slot.');

  // Rename Alpha -> Beta (op-4)
  const tRename = applyOperation(state, {
    opId: 'op-4',
    kind: 'tune',
    now: NOW,
    actor: 'person',
    actorId: 'person',
    expectedRevision: state.revision,
    term: 'Alpha',
    newTerm: 'Beta',
  });
  state = tRename.state;

  // Capture a brand-new Alpha (op-5) -> blocks undoing op-4
  const cNewA = applyOperation(state, {
    opId: 'op-5',
    kind: 'capture',
    now: NOW,
    actor: 'person',
    actorId: 'person',
    term: 'Alpha',
    definition: 'New meaning for Alpha.',
    category: 'conventions',
    status: 'active',
    source: 'manual',
  });
  state = cNewA.state;

  assert.throws(
    () =>
      applyOperation(state, {
        opId: 'op-try-undo-rename-1',
        kind: 'undo',
        now: NOW,
        actor: 'person',
        actorId: 'person',
        expectedRevision: state.revision,
        targetOpId: 'op-4',
      }),
    /op-5/,
  );

  // Tune Beta (op-6) -> also blocks undoing op-4
  state = applyOperation(state, {
    opId: 'op-6',
    kind: 'tune',
    now: NOW,
    actor: 'person',
    actorId: 'person',
    expectedRevision: state.revision,
    term: 'Beta',
    definition: 'Tuned Beta.',
  }).state;

  // Undo op-5 (new Alpha capture) -> op-6 still blocks op-4
  state = applyOperation(state, {
    opId: 'op-7',
    kind: 'undo',
    now: NOW,
    actor: 'person',
    actorId: 'person',
    expectedRevision: state.revision,
    targetOpId: 'op-5',
  }).state;

  assert.throws(
    () =>
      applyOperation(state, {
        opId: 'op-try-undo-rename-2',
        kind: 'undo',
        now: NOW,
        actor: 'person',
        actorId: 'person',
        expectedRevision: state.revision,
        targetOpId: 'op-4',
      }),
    /op-6/,
  );

  // Undo op-6 (Beta tune) -> now BOTH conflicting ops are undone, so undoing op-4 MUST succeed!
  state = applyOperation(state, {
    opId: 'op-8',
    kind: 'undo',
    now: NOW,
    actor: 'person',
    actorId: 'person',
    expectedRevision: state.revision,
    targetOpId: 'op-6',
  }).state;

  state = applyOperation(state, {
    opId: 'op-9',
    kind: 'undo',
    now: NOW,
    actor: 'person',
    actorId: 'person',
    expectedRevision: state.revision,
    targetOpId: 'op-4',
  }).state;
  assert.equal(state.entries.length, 1);
  assert.equal(state.entries[0].term, 'Alpha');
  assert.equal(state.entries[0].definition, 'First rehearsal slot.');

  // Remove and undo remove
  state = applyOperation(state, {
    opId: 'op-10',
    kind: 'remove',
    now: NOW,
    actor: 'person',
    actorId: 'person',
    expectedRevision: state.revision,
    term: 'Alpha',
  }).state;
  assert.equal(state.entries.length, 0);

  state = applyOperation(state, {
    opId: 'op-11',
    kind: 'undo',
    now: NOW,
    actor: 'person',
    actorId: 'person',
    expectedRevision: state.revision,
    targetOpId: 'op-10',
  }).state;
  assert.equal(state.entries.length, 1);
  assert.equal(state.entries[0].term, 'Alpha');
});

// ---------------------------------------------------------------------------
// 6. Actor, caller-id, and evidenceText boundaries (including P3 notes N1 & N2)
// ---------------------------------------------------------------------------
test('6. actor, actorId, and evidenceText boundaries (including kind mismatch & non-persistence)', () => {
  let state = emptyState({ lastUpdated: '2026-10-15' });
  const secretMarkerInEvidence = 'EVIDENCE-SENTINEL-MUST-NOT-PERSIST';
  const inlineEvidence = `Note ${secretMarkerInEvidence}: We run Q2Q (Cue-to-Cue rehearsal) tonight.`;

  // Agent active capture WITHOUT evidenceText refused
  assert.throws(
    () =>
      applyOperation(state, {
        opId: 'op-no-ev',
        kind: 'capture',
        now: NOW,
        actor: 'agent',
        actorId: 'agent-a',
        term: 'Q2Q',
        definition: 'Cue-to-Cue rehearsal',
        category: 'acronyms',
        status: 'active',
        source: 'first_use_flag',
      }),
    /evidenceText/i,
  );

  // Agent active capture with mismatched source vs candidate.kind (N1: explicit_index claim with inline-only evidence) refused
  assert.throws(
    () =>
      applyOperation(state, {
        opId: 'op-kind-mismatch',
        kind: 'capture',
        now: NOW,
        actor: 'agent',
        actorId: 'agent-a',
        term: 'Q2Q',
        definition: 'Cue-to-Cue rehearsal',
        category: 'acronyms',
        status: 'active',
        source: 'explicit_index',
        evidenceText: inlineEvidence,
      }),
    /does not match/i,
  );

  // Agent active capture WITH matching evidenceText succeeds and NEVER persists evidenceText (N2)
  const capActive = applyOperation(state, {
    opId: 'op-ev-ok',
    kind: 'capture',
    now: NOW,
    actor: 'agent',
    actorId: 'agent-a',
    term: 'Q2Q',
    definition: 'Cue-to-Cue rehearsal',
    category: 'acronyms',
    status: 'active',
    source: 'first_use_flag',
    evidenceText: inlineEvidence,
  });
  state = capActive.state;
  assert.ok(!capActive.markdown.includes(secretMarkerInEvidence));
  assert.ok(!JSON.stringify(state).includes(secretMarkerInEvidence));

  // Agent active capture for slash_si refused
  assert.throws(
    () =>
      applyOperation(state, {
        opId: 'op-si-active',
        kind: 'capture',
        now: NOW,
        actor: 'agent',
        actorId: 'agent-a',
        term: 'FOH',
        definition: 'Front of House sound booth.',
        category: 'acronyms',
        status: 'active',
        source: 'slash_si',
      }),
    /tentative status/i,
  );

  // Agent tentative capture for slash_si succeeds
  state = applyOperation(state, {
    opId: 'op-si-tent',
    kind: 'capture',
    now: NOW,
    actor: 'agent',
    actorId: 'agent-a',
    term: 'FOH',
    definition: 'Front of House sound booth.',
    category: 'acronyms',
    status: 'tentative',
    source: 'slash_si',
  }).state;

  // Agent cannot promote tentative -> active
  assert.throws(
    () =>
      applyOperation(state, {
        opId: 'op-agent-promote',
        kind: 'tune',
        now: NOW,
        actor: 'agent',
        actorId: 'agent-a',
        expectedRevision: state.revision,
        term: 'FOH',
        status: 'active',
      }),
    /Only the person may promote/i,
  );

  // Agent cannot remove
  assert.throws(
    () =>
      applyOperation(state, {
        opId: 'op-agent-rm',
        kind: 'remove',
        now: NOW,
        actor: 'agent',
        actorId: 'agent-a',
        expectedRevision: state.revision,
        term: 'FOH',
      }),
    /Only the person may remove/i,
  );

  // Second agent (agent-b) CANNOT undo agent-a's tentative capture
  assert.throws(
    () =>
      applyOperation(state, {
        opId: 'op-agent-b-undo',
        kind: 'undo',
        now: NOW,
        actor: 'agent',
        actorId: 'agent-b',
        expectedRevision: state.revision,
        targetOpId: 'op-si-tent',
      }),
    /own unconfirmed tentative capture/i,
  );

  // Agent-a CAN undo its own tentative capture
  state = applyOperation(state, {
    opId: 'op-agent-a-undo',
    kind: 'undo',
    now: NOW,
    actor: 'agent',
    actorId: 'agent-a',
    expectedRevision: state.revision,
    targetOpId: 'op-si-tent',
  }).state;
  assert.equal(state.entries.length, 1);

  // Agent cannot undo a person capture
  state = applyOperation(state, {
    opId: 'op-person-cap',
    kind: 'capture',
    now: NOW,
    actor: 'person',
    actorId: 'person',
    term: 'SL',
    definition: 'Stage Left.',
    category: 'acronyms',
    status: 'active',
    source: 'manual',
  }).state;
  assert.throws(
    () =>
      applyOperation(state, {
        opId: 'op-agent-undo-person',
        kind: 'undo',
        now: NOW,
        actor: 'agent',
        actorId: 'agent-a',
        expectedRevision: state.revision,
        targetOpId: 'op-person-cap',
      }),
    /own unconfirmed tentative capture/i,
  );
});

// ---------------------------------------------------------------------------
// 7. Secret refusal on parse, capture, and tune (never echoing secret text)
// ---------------------------------------------------------------------------
test('7. secret refusal on capture and tune without echoing secret value', () => {
  let state = emptyState({ lastUpdated: '2026-10-15' });
  state = applyOperation(state, {
    opId: 'op-1',
    kind: 'capture',
    now: NOW,
    actor: 'person',
    actorId: 'person',
    term: 'SafeTerm',
    definition: 'Safe definition.',
    category: 'conventions',
    status: 'active',
    source: 'manual',
  }).state;

  const syntheticSecrets = [
    ['sk', 'dummy12345678'].join('-'),
    ['ghp', 'dummy12345678'].join('_'),
    `-----BEGIN ${'PRIVATE KEY'}-----`,
    `Bearer ${'dummyTokenValue999'}`,
    `password=${'NotARealPass123'}`,
  ];

  for (let i = 0; i < syntheticSecrets.length; i++) {
    const val = syntheticSecrets[i];
    assert.throws(
      () =>
        applyOperation(state, {
          opId: `op-sec-cap-${i}`,
          kind: 'capture',
          now: NOW,
          actor: 'person',
          actorId: 'person',
          term: `Bad${i}`,
          definition: `Contains ${val}`,
          category: 'conventions',
          status: 'active',
          source: 'manual',
        }),
      (err) => {
        assert.equal(err.message, SECRET_REFUSAL);
        assert.ok(!err.message.includes(val));
        return true;
      },
    );

    assert.throws(
      () =>
        applyOperation(state, {
          opId: `op-sec-tune-${i}`,
          kind: 'tune',
          now: NOW,
          actor: 'person',
          actorId: 'person',
          expectedRevision: state.revision,
          term: 'SafeTerm',
          definition: `Updated with ${val}`,
        }),
      (err) => {
        assert.equal(err.message, SECRET_REFUSAL);
        assert.ok(!err.message.includes(val));
        return true;
      },
    );
  }
});

// ---------------------------------------------------------------------------
// 8. Startup digest
// ---------------------------------------------------------------------------
test('8. startup digest framing header, maxChars bound, tentative filtering & prefix, exact omitted count', () => {
  // Empty glossary
  const empty = emptyState({ lastUpdated: '2026-10-15' });
  const dEmpty = buildStartupDigest(empty, { maxChars: 200 });
  assert.ok(dEmpty.startsWith(DIGEST_HEADER));
  assert.ok(dEmpty.length <= 200);
  assert.match(dEmpty, /No terms in Syntactic Index yet/);

  // Tentative-only glossary
  const tentOnly = applyOperation(empty, {
    opId: 'op-t1',
    kind: 'capture',
    now: NOW,
    actor: 'agent',
    actorId: 'agent-a',
    term: 'FOH',
    definition: 'Front of House audio console.',
    category: 'acronyms',
    status: 'tentative',
    source: 'slash_si',
  }).state;

  const dDefault = buildStartupDigest(tentOnly, { maxChars: 200 });
  assert.match(dDefault, /No terms in Syntactic Index yet/);

  const dIncTent = buildStartupDigest(tentOnly, { maxChars: 250, includeTentative: true });
  assert.ok(dIncTent.startsWith(DIGEST_HEADER));
  assert.ok(dIncTent.includes(`- FOH: ${TENTATIVE_PREFIX}Front of House audio console.`));
  assert.ok(!dIncTent.includes('No terms in Syntactic Index yet'));

  // Overflow truncation without cutting mid-sentence
  const { state: sample } = parseSyntacticIndex(FIXTURE_MD);
  const dShort = buildStartupDigest(sample, { maxChars: 250 });
  assert.ok(dShort.startsWith(DIGEST_HEADER));
  assert.ok(dShort.length <= 250);
  const entryLines = dShort
    .split('\n')
    .filter((l) => l.startsWith('- '));
  const omittedMatch = dShort.match(/\((\d+) more terms? in Syntactic Index: look up to inspect\)/);
  assert.ok(omittedMatch, 'Expected omitted count footer');
  assert.equal(entryLines.length + Number(omittedMatch[1]), sample.entries.length);
  // Every included entry line is complete (ends with a period in our fixture).
  for (const l of entryLines) {
    assert.ok(l.endsWith('.'), `Entry line was truncated mid-sentence: ${l}`);
  }
});

// ---------------------------------------------------------------------------
// 9. packages/clarity handoff
// ---------------------------------------------------------------------------
test('9. fromClarityPreferredTerm maps preferred_wording -> term, excludes provenance, enforces 120-char/secret limits', () => {
  const rec = makeClarityRecord();
  const payload = fromClarityPreferredTerm(rec);
  assert.deepEqual(payload, {
    kind: 'capture',
    term: 'release step',
    definition: 'Preferred term or spelling (use instead of "deployment pipeline").',
    category: 'conventions',
    status: 'active',
    source: 'clarity_preferred_term',
  });
  // Verify forbidden metadata is completely absent
  const serialized = JSON.stringify(payload);
  for (const forbidden of [
    'communication-preference-sample-001',
    'msg-secret-999',
    'sess-42',
    'owner-private-id',
    'source_refs',
    'provenance',
    'audit',
  ]) {
    assert.ok(!serialized.includes(forbidden), `Forbidden field leaked: ${forbidden}`);
  }

  // Applies cleanly as actor: person, refused as actor: agent (N3)
  const applied = applyOperation(emptyState({ lastUpdated: '2026-10-15' }), {
    ...payload,
    opId: 'op-clarity-1',
    now: NOW,
    actor: 'person',
    actorId: 'person',
  });
  assert.equal(applied.state.entries[0].term, 'release step');

  assert.throws(
    () =>
      applyOperation(emptyState({ lastUpdated: '2026-10-15' }), {
        ...payload,
        opId: 'op-clarity-agent',
        now: NOW,
        actor: 'agent',
        actorId: 'steward',
      }),
    /tentative status/i,
  );

  // Refusals: undone, non-terminology, non-direct-action, missing preferred_wording, oversized (>120 chars)
  assert.throws(
    () => fromClarityPreferredTerm(makeClarityRecord({ status: 'undone', preference: { active: false } })),
    /Only active Clarity preferences/i,
  );
  assert.throws(
    () => fromClarityPreferredTerm(makeClarityRecord({ preference: { category: 'explanation_structure' } })),
    /Only terminology Clarity preferences/i,
  );
  assert.throws(
    () => fromClarityPreferredTerm(makeClarityRecord({ approval: { direct_user_action: false } })),
    /direct user approval/i,
  );
  assert.throws(
    () => fromClarityPreferredTerm(makeClarityRecord({ preference: { preferred_wording: null } })),
    /missing preferred_wording/i,
  );
  assert.throws(
    () => fromClarityPreferredTerm(makeClarityRecord({ preference: { preferred_wording: 'x'.repeat(121) } })),
    /120-character limit/i,
  );
});

// ---------------------------------------------------------------------------
// 10. Sample driver, locking, race-free stale reclaim, and crash/race guards
// ---------------------------------------------------------------------------
test('10. sample driver guards, 0600 permissions, two-writer stale-lock reclaim race, and interrupted remove recovery', () => {
  const base = makeTempDir();
  try {
    // Folder without SAMPLE-ONLY refused
    const unmarked = join(base, 'unmarked');
    mkdirSync(unmarked);
    assert.throws(
      () => runSampleCommand(['--dir', unmarked, 'lookup', '--query', 'Q2Q']),
      /not a sample Syntactic Index folder/i,
    );

    // Folder containing .git refused
    const gitDir = join(base, 'has-git');
    mkdirSync(join(gitDir, '.git'), { recursive: true });
    assert.throws(() => runSampleCommand(['--dir', gitDir, 'init']), /Refused folder containing \.git/i);

    // Valid init creates 0600 files
    const sampleDir = join(base, 'sample');
    mkdirSync(sampleDir);
    runSampleCommand(['--dir', sampleDir, 'init', '--now', NOW]);
    assert.equal(lstatSync(join(sampleDir, INDEX_FILE)).mode & 0o777, 0o600);
    assert.equal(lstatSync(join(sampleDir, LOG_FILE)).mode & 0o777, 0o600);
    assert.equal(lstatSync(join(sampleDir, MARKER_FILE)).mode & 0o777, 0o600);

    // Mode preservation on replace (0640 stays 0640)
    chmodSync(join(sampleDir, INDEX_FILE), 0o640);
    runSampleCommand([
      '--dir', sampleDir, 'capture', '--term', 'Q2Q', '--definition', 'Cue-to-Cue rehearsal',
      '--category', 'acronyms', '--source', 'first_use_flag', '--now', NOW,
    ]);
    assert.equal(lstatSync(join(sampleDir, INDEX_FILE)).mode & 0o777, 0o640);

    // Verify evidenceText stays out of .si-log.jsonl and SYNTACTIC_INDEX.md (N2)
    const evSentinel = 'DRIVER-EVIDENCE-SENTINEL';
    runSampleCommand([
      '--dir', sampleDir, 'capture', '--actor', 'agent', '--actor-id', 'agent-a',
      '--term', 'SR', '--definition', 'Stage Right', '--category', 'acronyms',
      '--status', 'active', '--source', 'first_use_flag',
      '--evidence', `Line ${evSentinel}: SR (Stage Right) cue.`, '--now', NOW,
    ]);
    assert.ok(!readFileSync(join(sampleDir, LOG_FILE), 'utf8').includes(evSentinel));
    assert.ok(!readFileSync(join(sampleDir, INDEX_FILE), 'utf8').includes(evSentinel));

    // Live lock contention refused
    const liveRelease = acquireSampleLock(sampleDir, NOW);
    try {
      assert.throws(
        () =>
          runSampleCommand([
            '--dir', sampleDir, 'capture', '--term', 'SL', '--definition', 'Stage Left',
            '--category', 'acronyms', '--now', NOW,
          ]),
        /Another Syntactic Index save is running/i,
      );
    } finally {
      liveRelease();
    }

    // Malformed lock refused as busy and reported by check (NEVER auto-deleted)
    writeFileSync(join(sampleDir, LOCK_FILE), '', { mode: 0o600 });
    assert.throws(() => acquireSampleLock(sampleDir, NOW), /lock file is unreadable or busy/i);
    assert.throws(() => runSampleCommand(['--dir', sampleDir, 'check']), /\.si\.lock file is malformed/i);
    assert.ok(existsSync(join(sampleDir, LOCK_FILE)));
    rmSync(join(sampleDir, LOCK_FILE));

    // Dead-PID stale lock: two writers observe the EXACT SAME stale .si.lock concurrently.
    // Winner reclaims first while Loser is paused right after reading the stale lock;
    // when Loser resumes and acquires .si.lock.reclaim, it detects the changed (dev, ino)
    // and live PID, refuses as busy, and NEVER deletes Winner's live .si.lock.
    const deadPid = 99999999;
    writeFileSync(
      join(sampleDir, LOCK_FILE),
      `${JSON.stringify({ pid: deadPid, token: 'dead-tok', at: NOW })}\n`,
      { mode: 0o600 },
    );
    let winnerRelease = null;
    try {
      assert.throws(
        () =>
          acquireSampleLock(sampleDir, NOW, {
            token: 'loser-token',
            onAfterInspectStale() {
              winnerRelease = acquireSampleLock(sampleDir, NOW, { token: 'winner-token' });
            },
          }),
        /replaced the lock/i,
      );
      assert.ok(typeof winnerRelease === 'function');
      const lockContent = JSON.parse(readFileSync(join(sampleDir, LOCK_FILE), 'utf8'));
      assert.equal(lockContent.token, 'winner-token');
      assert.ok(!existsSync(join(sampleDir, RECLAIM_LOCK_FILE)));
    } finally {
      winnerRelease?.();
    }

    // Simulate active .si.lock.reclaim blocking a second reclaimer without touching .si.lock
    writeFileSync(
      join(sampleDir, LOCK_FILE),
      `${JSON.stringify({ pid: deadPid, token: 'dead-tok-2', at: NOW })}\n`,
      { mode: 0o600 },
    );
    writeFileSync(
      join(sampleDir, RECLAIM_LOCK_FILE),
      `${JSON.stringify({ pid: process.pid, token: 'active-reclaim', at: NOW })}\n`,
      { mode: 0o600 },
    );
    assert.throws(() => acquireSampleLock(sampleDir, NOW), /\.si\.lock\.reclaim/i);
    assert.ok(existsSync(join(sampleDir, LOCK_FILE)));
    rmSync(join(sampleDir, RECLAIM_LOCK_FILE));
    rmSync(join(sampleDir, LOCK_FILE));

    // Out-of-band file edit detected by check and refused before mutation
    const originalMd = readFileSync(join(sampleDir, INDEX_FILE), 'utf8');
    writeFileSync(join(sampleDir, INDEX_FILE), originalMd.replace('Stage Right', 'Stage Left Edited'));
    assert.throws(
      () => runSampleCommand(['--dir', sampleDir, 'check']),
      /file does not match its log/i,
    );
    writeFileSync(join(sampleDir, INDEX_FILE), originalMd);
    assert.match(runSampleCommand(['--dir', sampleDir, 'check']), /match/);

    // Interrupted `remove` between log write and glossary rename:
    // log retains full `before` snapshot and `check` reports the unfinished write cleanly.
    assert.throws(
      () =>
        runSampleCommand(['--dir', sampleDir, 'remove', '--term', 'Q2Q', '--now', NOW], {
          afterLogWrite() {
            throw new Error('simulated crash between log and glossary rename');
          },
        }),
      /simulated crash/,
    );
    assert.throws(
      () => runSampleCommand(['--dir', sampleDir, 'check']),
      /last Syntactic Index change did not finish cleanly\. The previous entry state is saved in the log/i,
    );
    const logLines = readFileSync(join(sampleDir, LOG_FILE), 'utf8').trim().split('\n');
    const lastOp = JSON.parse(logLines[logLines.length - 1]);
    assert.equal(lastOp.kind, 'remove');
    assert.equal(lastOp.before.term, 'Q2Q');
    assert.equal(lastOp.before.definition, 'Cue-to-Cue rehearsal');
  } finally {
    rmSync(base, { recursive: true, force: true });
  }
});

// ---------------------------------------------------------------------------
// 11. Isolation check on src/index.mjs
// ---------------------------------------------------------------------------
test('11. src/index.mjs isolation: no fs, network, child_process, Date.now(), or new Date()', () => {
  const source = readFileSync(join(HERE, '..', 'src', 'index.mjs'), 'utf8');
  assert.doesNotMatch(source, /\bfrom\s+['"](?:node:)?(?:fs|http|https|net|tls|dns|dgram|child_process|worker_threads)['"]/);
  assert.doesNotMatch(source, /\bfetch\s*\(/);
  assert.doesNotMatch(source, /\bDate\.now\s*\(/);
  assert.doesNotMatch(source, /\bnew\s+Date\s*\(/);
  assert.equal(CATEGORIES.length, 6);
  assert.equal(normalizeTerm('  Caf\u00e9  Bar '), normalizeTerm('cafe\u0301 bar'));
});

// ---------------------------------------------------------------------------
// Owner trial end-to-end scripted walk (every step in docs/plans/syntactic-index-engine.md)
// ---------------------------------------------------------------------------
test('Owner trial scripted walk on isolated invented folder', () => {
  const dir = makeTempDir('si-trial-');
  try {
    assert.match(runSampleCommand(['--dir', dir, 'init', '--now', NOW]), /Initialized/);
    assert.match(
      runSampleCommand(['--dir', dir, 'lookup', '--query', 'Q2Q']),
      /No terms in the Syntactic Index yet/,
    );
    assert.match(
      runSampleCommand(['--dir', dir, 'detect', '--text', 'We run Q2Q (Cue-to-Cue rehearsal) tonight']),
      /\[first_use_flag\] Q2Q: Cue-to-Cue rehearsal/,
    );
    assert.match(
      runSampleCommand(['--dir', dir, 'detect', '--text', 'We rehearse tonight (after the show)']),
      /No first-use flags detected/,
    );
    runSampleCommand([
      '--dir', dir, 'capture', '--term', 'Q2Q', '--definition', 'Cue-to-Cue rehearsal',
      '--category', 'acronyms', '--source', 'first_use_flag', '--now', NOW,
    ]);
    assert.throws(
      () =>
        runSampleCommand([
          '--dir', dir, 'capture', '--term', 'q2q', '--definition', 'Dup',
          '--category', 'acronyms', '--now', NOW,
        ]),
      /already in the Syntactic Index/i,
    );
    runSampleCommand([
      '--dir', dir, 'capture', '--actor', 'agent', '--actor-id', 'agent-a',
      '--term', 'FOH', '--definition', 'Front of House booth.', '--category', 'acronyms',
      '--status', 'tentative', '--source', 'slash_si', '--now', NOW,
    ]);
    assert.ok(readFileSync(join(dir, INDEX_FILE), 'utf8').includes('[tentative] Front of House booth.'));
    assert.throws(
      () =>
        runSampleCommand([
          '--dir', dir, 'undo', '--actor', 'agent', '--actor-id', 'agent-b',
          '--target', 'op-2', '--now', NOW,
        ]),
      /own unconfirmed tentative capture/i,
    );
    assert.throws(
      () =>
        runSampleCommand([
          '--dir', dir, 'tune', '--actor', 'agent', '--actor-id', 'agent-a',
          '--term', 'FOH', '--status', 'active', '--now', NOW,
        ]),
      /Only the person may promote/i,
    );
    runSampleCommand([
      '--dir', dir, 'tune', '--term', 'FOH', '--status', 'active',
      '--definition', 'Front of House sound and light booth.', '--now', NOW,
    ]);
    const dummySecret = ['sk', 'trial00001234'].join('-');
    assert.throws(
      () =>
        runSampleCommand([
          '--dir', dir, 'capture', '--term', 'BadKey', '--definition', dummySecret,
          '--category', 'conventions', '--now', NOW,
        ]),
      (err) => err.message === SECRET_REFUSAL && !err.message.includes(dummySecret),
    );
    const digestOut = runSampleCommand(['--dir', dir, 'digest', '--max-chars', '250']);
    assert.ok(digestOut.startsWith(DIGEST_HEADER.trimEnd()));
    assert.ok(digestOut.length <= 250);
    assert.match(runSampleCommand(['--dir', dir, 'check']), /match/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

// ---------------------------------------------------------------------------
// Regression tests covering Codex code-review findings F1 through F14
// ---------------------------------------------------------------------------
test('Regressions F1-F14: secrets, detect masking, reserved prefix, digest fit, driver guards, insertion order', () => {
  // F1: quoted password with short leading word refused on capture & parse
  const quotedPass = ['password', '"my secret pass"'].join('=');
  assert.throws(
    () =>
      applyOperation(emptyState({ lastUpdated: '2026-10-15' }), {
        opId: 'f1-op',
        kind: 'capture',
        now: NOW,
        actor: 'person',
        actorId: 'person',
        term: 'LoginNote',
        definition: `Never store ${quotedPass} here.`,
        category: 'conventions',
        status: 'active',
        source: 'manual',
      }),
    (err) => err.message === SECRET_REFUSAL && !err.message.includes('my secret pass'),
  );

  // F2: detectFirstUseFlags omits secret-bearing candidates; unknown heading with secret refuses without echoing
  const dummyTok = ['sk', 'detect00001234'].join('-');
  assert.deepEqual(detectFirstUseFlags(`index: BadKey, Use ${dummyTok} daily`), []);
  const badHeadingMd = `${FIXTURE_MD}\n## Heading with ${dummyTok}\n\n| Term | Definition |\n|---|---|\n`;
  assert.throws(
    () => parseSyntacticIndex(badHeadingMd),
    (err) => err.message === SECRET_REFUSAL && !err.message.includes(dummyTok),
  );

  // F7: ~~~ code fences and cross-sentence parentheticals are rejected
  assert.deepEqual(detectFirstUseFlags('~~~\nSR (Stage Right)\n~~~'), []);
  assert.deepEqual(detectFirstUseFlags('Note SR (Stage ends here. Right afterwards).'), []);

  // F8: active definition cannot start with reserved "[tentative] " prefix
  assert.throws(
    () =>
      applyOperation(emptyState({ lastUpdated: '2026-10-15' }), {
        opId: 'f8-op',
        kind: 'capture',
        now: NOW,
        actor: 'person',
        actorId: 'person',
        term: 'HoldCue',
        definition: '[tentative] Wait on standby.',
        category: 'conventions',
        status: 'active',
        source: 'manual',
      }),
    /reserved "\[tentative\]" prefix/i,
  );

  // F9: explicit index: keeps colons inside terms
  const colonSplit = detectFirstUseFlags('index: call: standby, Wait backstage');
  assert.equal(colonSplit.length, 1);
  assert.equal(colonSplit[0].term, 'call: standby');
  assert.equal(colonSplit[0].definition, 'Wait backstage');

  // F10: Q2Q (Cue-to-Cue), XMLParser (XML Parser), and v2 (Version Two) all match
  const shorthandMatches = detectFirstUseFlags(
    'Use Q2Q (Cue-to-Cue), XMLParser (XML Parser), and v2 (Version Two).',
  );
  assert.deepEqual(
    shorthandMatches.map((c) => c.term),
    ['Q2Q', 'XMLParser', 'v2'],
  );

  // F11: digest fits a single 90-char entry inside 200 chars without omitting it
  const oneEntryState = applyOperation(emptyState({ lastUpdated: '2026-10-15' }), {
    opId: 'f11-op',
    kind: 'capture',
    now: NOW,
    actor: 'person',
    actorId: 'person',
    term: 'SR',
    definition: 'A'.repeat(90),
    category: 'acronyms',
    status: 'active',
    source: 'manual',
  }).state;
  const dFit = buildStartupDigest(oneEntryState, { maxChars: 200 });
  assert.ok(dFit.length <= 200);
  assert.ok(dFit.includes(`- SR: ${'A'.repeat(90)}`));
  assert.ok(!dFit.includes('more term'));

  // F14: undo of remove preserves original insertion order under sort: "preserve"
  let ord = emptyState({ lastUpdated: '2026-10-15' });
  ord = applyOperation(ord, {
    opId: 'ord-1', kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
    term: 'First', definition: 'One.', category: 'acronyms', status: 'active', source: 'manual',
  }).state;
  ord = applyOperation(ord, {
    opId: 'ord-2', kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
    term: 'Second', definition: 'Two.', category: 'acronyms', status: 'active', source: 'manual',
  }).state;
  ord = applyOperation(ord, {
    opId: 'ord-3', kind: 'remove', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: ord.revision, term: 'First',
  }).state;
  ord = applyOperation(ord, {
    opId: 'ord-4', kind: 'undo', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: ord.revision, targetOpId: 'ord-3',
  }).state;
  assert.deepEqual(ord.entries.map((e) => e.term), ['First', 'Second']);
  const preservedMd = renderSyntacticIndex(ord, { sort: 'preserve' });
  assert.ok(preservedMd.indexOf('| First |') < preservedMd.indexOf('| Second |'));

  // F3, F4, F5, F6, F12, F13 driver regressions
  const base = makeTempDir('si-reg-');
  try {
    // F5: interrupted init cleans up partial files so retry succeeds
    const initDir = join(base, 'init-test');
    mkdirSync(initDir);
    assert.throws(
      () =>
        runSampleCommand(['--dir', initDir, 'init', '--now', NOW], {
          beforeMarkerWrite() {
            throw new Error('crash before marker');
          },
        }),
      /crash before marker/,
    );
    assert.equal(existsSync(join(initDir, MARKER_FILE)), false);
    assert.equal(existsSync(join(initDir, INDEX_FILE)), false);
    assert.match(runSampleCommand(['--dir', initDir, 'init', '--now', NOW]), /Initialized/);

    // F6: oversized PID (2**32) treated as malformed, NEVER auto-reclaimed
    writeFileSync(
      join(initDir, LOCK_FILE),
      `${JSON.stringify({ pid: 2 ** 32, token: 'bad-pid', at: NOW })}\n`,
      { mode: 0o600 },
    );
    assert.throws(() => acquireSampleLock(initDir, NOW), /lock file is unreadable or busy/i);
    assert.throws(() => runSampleCommand(['--dir', initDir, 'check']), /\.si\.lock file is malformed/i);
    assert.ok(existsSync(join(initDir, LOCK_FILE)));
    rmSync(join(initDir, LOCK_FILE));

    // F12: missing flag value (--actor with no value) fails cleanly
    assert.throws(
      () => runSampleCommand(['--dir', initDir, 'remove', '--term', 'SR', '--actor']),
      /Flag --actor requires a value/i,
    );

    // F13: custom --op-id op-2 does not block subsequent auto-generated capture
    runSampleCommand([
      '--dir', initDir, 'capture', '--term', 'SR', '--definition', 'Stage Right',
      '--category', 'acronyms', '--op-id', 'op-2', '--now', NOW,
    ]);
    assert.match(
      runSampleCommand([
        '--dir', initDir, 'capture', '--term', 'SL', '--definition', 'Stage Left',
        '--category', 'acronyms', '--now', NOW,
      ]),
      /Saved capture \(op-3/,
    );

    // F3 + F4: concurrent manual edit between log write and rename is NOT overwritten,
    // AND check during live save reports busy rather than interrupted-write
    const idxPath = join(initDir, INDEX_FILE);
    let checkCode = null;
    assert.throws(
      () =>
        runSampleCommand(
          ['--dir', initDir, 'capture', '--term', 'FOH', '--definition', 'Front of House', '--now', NOW],
          {
            afterLogWrite() {
              try {
                runSampleCommand(['--dir', initDir, 'check']);
              } catch (e) {
                checkCode = e.code;
              }
              writeFileSync(idxPath, `${readFileSync(idxPath, 'utf8')}Manual edit\n`);
            },
          },
        ),
      /changed while saving/i,
    );
    assert.equal(checkCode, 'lock-busy');
    assert.ok(readFileSync(idxPath, 'utf8').includes('Manual edit'));

    // F4: truncated glossary reports promised log-mismatch message; missing log reports missing-log
    writeFileSync(idxPath, '# Syntactic');
    assert.throws(
      () => runSampleCommand(['--dir', initDir, 'check']),
      /file does not match its log\. Your log keeps the last saved state/i,
    );
    rmSync(join(initDir, LOG_FILE));
    assert.throws(
      () => runSampleCommand(['--dir', initDir, 'check']),
      /log \(\.si-log\.jsonl\) is missing/i,
    );
  } finally {
    rmSync(base, { recursive: true, force: true });
  }
});

test('Regressions round 2: multi-line code span, long mixed-case, exact digest footer, multi-remove undo order, reclaim lock block, unknown flag, resumable init, log rollback', () => {
  // F7: multi-line CommonMark inline code span masked cleanly
  assert.deepEqual(detectFirstUseFlags('Example:\n`line 1\nSR (Stage Right)\nline 3`'), []);
  assert.deepEqual(detectFirstUseFlags('Example ``SR (Stage Right)`` inline double-backtick.'), []);

  // F10: mixed-case shorthand > 16 chars
  const longMixed = detectFirstUseFlags('Ask LightingSupervisor (Lighting Supervisor) before blackout.');
  assert.equal(longMixed.length, 1);
  assert.equal(longMixed[0].term, 'LightingSupervisor');

  // F11: two-entry digest at 200 chars fits entry 1 + singular "1 more term" footer
  let two = emptyState({ lastUpdated: '2026-10-15' });
  const headerLen = DIGEST_HEADER.length;
  const singularFooterLen = '(1 more term in Syntactic Index: look up to inspect)\n'.length;
  const exactLineBudget = 200 - headerLen - singularFooterLen;
  const def1 = 'D'.repeat(exactLineBudget - '- AA: \n'.length);
  two = applyOperation(two, {
    opId: 'd1', kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
    term: 'AA', definition: def1, category: 'acronyms', status: 'active', source: 'manual',
  }).state;
  two = applyOperation(two, {
    opId: 'd2', kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
    term: 'BB', definition: 'E'.repeat(60), category: 'acronyms', status: 'active', source: 'manual',
  }).state;
  const dTwo = buildStartupDigest(two, { maxChars: 200 });
  assert.equal(dTwo.length, 200);
  assert.ok(dTwo.includes(`- AA: ${def1}\n`));
  assert.ok(dTwo.includes('(1 more term in Syntactic Index: look up to inspect)\n'));

  // F14: A, B, C -> remove B -> remove A -> undo B -> [B, C], then undo A -> [A, B, C]
  let abc = emptyState({ lastUpdated: '2026-10-15' });
  for (const [idx, t] of ['AA', 'BB', 'CC'].entries()) {
    abc = applyOperation(abc, {
      opId: `cap-${idx}`, kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
      term: t, definition: `Term ${t}.`, category: 'acronyms', status: 'active', source: 'manual',
    }).state;
  }
  abc = applyOperation(abc, {
    opId: 'rm-b', kind: 'remove', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: abc.revision, term: 'BB',
  }).state;
  abc = applyOperation(abc, {
    opId: 'rm-a', kind: 'remove', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: abc.revision, term: 'AA',
  }).state;
  abc = applyOperation(abc, {
    opId: 'undo-b', kind: 'undo', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: abc.revision, targetOpId: 'rm-b',
  }).state;
  assert.deepEqual(abc.entries.map((e) => e.term), ['BB', 'CC']);
  abc = applyOperation(abc, {
    opId: 'undo-a', kind: 'undo', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: abc.revision, targetOpId: 'rm-a',
  }).state;
  assert.deepEqual(abc.entries.map((e) => e.term), ['AA', 'BB', 'CC']);

  const base = makeTempDir('si-reg2-');
  try {
    // F5: hard-interrupted init (leaving empty log + 0-entry glossary without SAMPLE-ONLY) retries cleanly in place
    const halfInit = join(base, 'half-init');
    mkdirSync(halfInit);
    writeFileSync(join(halfInit, LOG_FILE), '', { mode: 0o600 });
    writeFileSync(join(halfInit, INDEX_FILE), renderSyntacticIndex(emptyState({ lastUpdated: '2026-10-15' })), { mode: 0o600 });
    assert.match(runSampleCommand(['--dir', halfInit, 'init', '--now', NOW]), /Initialized/);
    assert.match(runSampleCommand(['--dir', halfInit, 'check']), /match/);

    // F15: leftover .si.lock.reclaim blocks new captures even when .si.lock is absent
    writeFileSync(
      join(halfInit, RECLAIM_LOCK_FILE),
      `${JSON.stringify({ pid: 99999999, token: 'leftover', at: NOW })}\n`,
      { mode: 0o600 },
    );
    assert.throws(
      () =>
        runSampleCommand([
          '--dir', halfInit, 'capture', '--term', 'SR', '--definition', 'Stage Right', '--now', NOW,
        ]),
      /\.si\.lock\.reclaim/i,
    );
    rmSync(join(halfInit, RECLAIM_LOCK_FILE));

    // F16: mistyped --expected-revison flag rejected
    runSampleCommand([
      '--dir', halfInit, 'capture', '--term', 'SR', '--definition', 'Stage Right', '--now', NOW,
    ]);
    assert.throws(
      () =>
        runSampleCommand([
          '--dir', halfInit, 'remove', '--term', 'SR', '--expected-revison', '0', '--now', NOW,
        ]),
      /Unknown CLI flag/i,
    );

    // F3: concurrent manual edit detected before rename rolls back .si-log.jsonl so log stays clean
    const idxPath = join(halfInit, INDEX_FILE);
    const logBefore = readFileSync(join(halfInit, LOG_FILE), 'utf8');
    const mdBefore = readFileSync(idxPath, 'utf8');
    assert.throws(
      () =>
        runSampleCommand(
          ['--dir', halfInit, 'capture', '--term', 'SL', '--definition', 'Stage Left', '--now', NOW],
          {
            afterLogWrite() {
              writeFileSync(idxPath, `${mdBefore}Manual note\n`);
            },
          },
        ),
      /changed while saving/i,
    );
    assert.equal(readFileSync(join(halfInit, LOG_FILE), 'utf8'), logBefore);
    writeFileSync(idxPath, mdBefore);
    assert.match(runSampleCommand(['--dir', halfInit, 'check']), /match/);

    // F4: a save completing mid-check retries once and reports clean match (never falsely interrupted)
    let savedDuringCheck = false;
    const checkMsg = runSampleCommand(['--dir', halfInit, 'check'], {
      afterCheckRead({ attempt }) {
        if (attempt === 0 && !savedDuringCheck) {
          savedDuringCheck = true;
          runSampleCommand([
            '--dir', halfInit, 'capture', '--term', 'SL', '--definition', 'Stage Left', '--now', NOW,
          ]);
        }
      },
    });
    assert.match(checkMsg, /match \(2 entries, revision 2\)/);
  } finally {
    rmSync(base, { recursive: true, force: true });
  }
});

test('Regressions round 3: escaped backtick before code span, hyphenated mixed-case, exact 2-entry 200-char digest, same-order multi-remove undo, handwritten init guard, single-dash flag refusal', () => {
  // F7: escaped backtick before multiline code span still masks the code span
  assert.deepEqual(detectFirstUseFlags('Literal \\` then `\nSR (Stage Right)\n`'), []);

  // F10: Assistant-Stage-Manager matches
  const hyph = detectFirstUseFlags('Ask Assistant-Stage-Manager (Assistant Stage Manager) for cues.');
  assert.equal(hyph.length, 1);
  assert.equal(hyph[0].term, 'Assistant-Stage-Manager');

  // F11: 2 entries + header fit in EXACTLY 200 chars -> BOTH included (zero omitted)
  let fit2 = emptyState({ lastUpdated: '2026-10-15' });
  const rem = 200 - DIGEST_HEADER.length;
  const line1Len = Math.floor(rem / 2);
  const line2Len = rem - line1Len;
  fit2 = applyOperation(fit2, {
    opId: 'f11-1', kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
    term: 'AA', definition: 'X'.repeat(line1Len - '- AA: \n'.length),
    category: 'acronyms', status: 'active', source: 'manual',
  }).state;
  fit2 = applyOperation(fit2, {
    opId: 'f11-2', kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
    term: 'BB', definition: 'Y'.repeat(line2Len - '- BB: \n'.length),
    category: 'acronyms', status: 'active', source: 'manual',
  }).state;
  const dFit2 = buildStartupDigest(fit2, { maxChars: 200 });
  assert.equal(dFit2.length, 200);
  assert.ok(dFit2.includes('- AA: '));
  assert.ok(dFit2.includes('- BB: '));
  assert.ok(!dFit2.includes('more term'));

  // F14: A, B, C -> remove A -> remove B -> undo A -> undo B => [A, B, C]
  let ord2 = emptyState({ lastUpdated: '2026-10-15' });
  for (const [idx, t] of ['AA', 'BB', 'CC'].entries()) {
    ord2 = applyOperation(ord2, {
      opId: `c-${idx}`, kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
      term: t, definition: `Def ${t}.`, category: 'acronyms', status: 'active', source: 'manual',
    }).state;
  }
  ord2 = applyOperation(ord2, {
    opId: 'r-a', kind: 'remove', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: ord2.revision, term: 'AA',
  }).state;
  ord2 = applyOperation(ord2, {
    opId: 'r-b', kind: 'remove', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: ord2.revision, term: 'BB',
  }).state;
  ord2 = applyOperation(ord2, {
    opId: 'u-a', kind: 'undo', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: ord2.revision, targetOpId: 'r-a',
  }).state;
  ord2 = applyOperation(ord2, {
    opId: 'u-b', kind: 'undo', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: ord2.revision, targetOpId: 'r-b',
  }).state;
  assert.deepEqual(ord2.entries.map((e) => e.term), ['AA', 'BB', 'CC']);

  const base = makeTempDir('si-reg3-');
  try {
    // F5: handwritten intro on 0-entry glossary is REFUSED by init; dead-PID init temp file IS cleaned & resumed
    const handDir = join(base, 'handwritten');
    mkdirSync(handDir);
    const customIntro = renderSyntacticIndex(emptyState({ lastUpdated: '2026-10-15' })).replace(
      'An index of terms',
      'My personal handwritten notes',
    );
    writeFileSync(join(handDir, INDEX_FILE), customIntro, { mode: 0o600 });
    assert.throws(() => runSampleCommand(['--dir', handDir, 'init', '--now', NOW]), /empty folder/i);

    const tmpDir = join(base, 'stale-tmp');
    mkdirSync(tmpDir);
    const deadTmp = join(tmpDir, '.tmp-SYNTACTIC_INDEX.md-99999999-abcdef01');
    writeFileSync(deadTmp, 'partial', { mode: 0o600 });
    assert.match(runSampleCommand(['--dir', tmpDir, 'init', '--now', NOW]), /Initialized/);
    assert.equal(existsSync(deadTmp), false);

    // F5: dead-PID lock temp file (.tmp-.si.lock-...) is also cleaned on init retry
    const lockTmpDir = join(base, 'stale-lock-tmp');
    mkdirSync(lockTmpDir);
    const deadLockTmp = join(lockTmpDir, '.tmp-.si.lock-99999999-abcdef02');
    writeFileSync(deadLockTmp, '{"pid":99999999}', { mode: 0o600 });
    assert.match(runSampleCommand(['--dir', lockTmpDir, 'init', '--now', NOW]), /Initialized/);
    assert.equal(existsSync(deadLockTmp), false);

    // F16: single-dash typo `-expected-revision 0` and unquoted secret arg refused WITHOUT echoing value
    runSampleCommand([
      '--dir', tmpDir, 'capture', '--term', 'SR', '--definition', 'Stage Right', '--now', NOW,
    ]);
    const leakyArg = ['password', 'ShouldNeverEcho99'].join('=');
    assert.throws(
      () =>
        runSampleCommand([
          '--dir', tmpDir, 'remove', '--term', 'SR', '-expected-revision', '0', leakyArg, '--now', NOW,
        ]),
      (err) => {
        assert.match(err.message, /Unexpected positional argument/i);
        assert.ok(!err.message.includes('expected-revision'));
        assert.ok(!err.message.includes(leakyArg));
        return true;
      },
    );

    // F14: reused term order preserved (capture A, B; remove A; capture A again => [B, A]; remove B; undo B => [B, A])
    let reuse = emptyState({ lastUpdated: '2026-10-15' });
    reuse = applyOperation(reuse, {
      opId: 're-1', kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
      term: 'AA', definition: 'Old A.', category: 'acronyms', status: 'active', source: 'manual',
    }).state;
    reuse = applyOperation(reuse, {
      opId: 're-2', kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
      term: 'BB', definition: 'B.', category: 'acronyms', status: 'active', source: 'manual',
    }).state;
    reuse = applyOperation(reuse, {
      opId: 're-3', kind: 'remove', now: NOW, actor: 'person', actorId: 'person',
      expectedRevision: reuse.revision, term: 'AA',
    }).state;
    reuse = applyOperation(reuse, {
      opId: 're-4', kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
      term: 'AA', definition: 'New A.', category: 'acronyms', status: 'active', source: 'manual',
    }).state;
    reuse = applyOperation(reuse, {
      opId: 're-5', kind: 'remove', now: NOW, actor: 'person', actorId: 'person',
      expectedRevision: reuse.revision, term: 'BB',
    }).state;
    reuse = applyOperation(reuse, {
      opId: 're-6', kind: 'undo', now: NOW, actor: 'person', actorId: 'person',
      expectedRevision: reuse.revision, targetOpId: 're-5',
    }).state;
    assert.deepEqual(reuse.entries.map((e) => e.term), ['BB', 'AA']);
  } finally {
    rmSync(base, { recursive: true, force: true });
  }
});

test('Regressions round 4: zero secret echo on --flag=value or unknown verb, and parsed-glossary remove/undo/recapture order', () => {
  // F16: --flag=value and lone unknown verb must NEVER echo untrusted values
  const secretVal = ['password', 'NeverEcho42'].join('=');
  assert.throws(
    () => runSampleCommand(['capture', `--definition=${secretVal}`]),
    (err) => {
      assert.match(err.message, /separate --flag value/i);
      assert.ok(!err.message.includes('NeverEcho42'));
      return true;
    },
  );
  assert.throws(
    () => runSampleCommand([`--${secretVal}`]),
    (err) => {
      assert.match(err.message, /separate --flag value/i);
      assert.ok(!err.message.includes('NeverEcho42'));
      return true;
    },
  );
  assert.throws(
    () => runSampleCommand(['--sk-NeverEcho42']),
    (err) => {
      assert.match(err.message, /Unknown CLI flag/i);
      assert.ok(!err.message.includes('NeverEcho42'));
      return true;
    },
  );
  assert.throws(
    () => runSampleCommand([secretVal]),
    (err) => {
      assert.match(err.message, /Unknown verb/i);
      assert.ok(!err.message.includes('NeverEcho42'));
      return true;
    },
  );

  // F14: parsed [A, B] -> remove A -> undo A -> remove A -> recapture A -> remove B -> undo B => [B, A]
  let seed2 = emptyState({ lastUpdated: '2026-10-15' });
  seed2 = applyOperation(seed2, {
    opId: 's0', kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
    term: 'AA', definition: 'First pre-log term.', category: 'acronyms', status: 'active', source: 'manual',
  }).state;
  seed2 = applyOperation(seed2, {
    opId: 's1', kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
    term: 'BB', definition: 'Second pre-log term.', category: 'acronyms', status: 'active', source: 'manual',
  }).state;
  const parsedMd = renderSyntacticIndex(seed2);
  let st = parseSyntacticIndex(parsedMd).state;
  assert.equal(st.log.length, 0);
  st = applyOperation(st, {
    opId: 'r0', kind: 'remove', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: st.revision, term: 'AA',
  }).state;
  st = applyOperation(st, {
    opId: 'r1', kind: 'undo', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: st.revision, targetOpId: 'r0',
  }).state;
  assert.deepEqual(st.entries.map((e) => e.term), ['AA', 'BB']);
  st = applyOperation(st, {
    opId: 'r2', kind: 'remove', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: st.revision, term: 'AA',
  }).state;
  st = applyOperation(st, {
    opId: 'r3', kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
    term: 'AA', definition: 'Recaptured A.', category: 'acronyms', status: 'active', source: 'manual',
  }).state;
  assert.deepEqual(st.entries.map((e) => e.term), ['BB', 'AA']);
  st = applyOperation(st, {
    opId: 'r4', kind: 'remove', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: st.revision, term: 'BB',
  }).state;
  st = applyOperation(st, {
    opId: 'r5', kind: 'undo', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: st.revision, targetOpId: 'r4',
  }).state;
  assert.deepEqual(st.entries.map((e) => e.term), ['BB', 'AA']);

  // Also verify pre-log rename before undo of sibling remove: [AA, BB, CC] -> remove BB -> tune AA->XX -> undo BB => [XX, BB, CC]
  let seed3 = applyOperation(seed2, {
    opId: 's2', kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
    term: 'CC', definition: 'Third pre-log term.', category: 'acronyms', status: 'active', source: 'manual',
  }).state;
  let st3 = parseSyntacticIndex(renderSyntacticIndex(seed3)).state;
  assert.equal(st3.log.length, 0);
  st3 = applyOperation(st3, {
    opId: 'p0', kind: 'remove', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: st3.revision, term: 'BB',
  }).state;
  st3 = applyOperation(st3, {
    opId: 'p1', kind: 'tune', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: st3.revision, term: 'AA', newTerm: 'XX',
  }).state;
  st3 = applyOperation(st3, {
    opId: 'p2', kind: 'undo', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: st3.revision, targetOpId: 'p0',
  }).state;
  assert.deepEqual(st3.entries.map((e) => e.term), ['XX', 'BB', 'CC']);
});

test('Regressions round 5: zero echo on recognized-flag errors, inline code inside parenthetical skipped, undo-rename before undo-remove preserves order', () => {
  const secretVal = ['password', 'DEMO_ONLY_99'].join('=');
  const base = makeTempDir('si-reg5-');
  try {
    const dir = join(base, 'sample');
    mkdirSync(dir);
    runSampleCommand(['--dir', dir, 'init', '--now', NOW]);

    // F16: values passed to recognized flags (--target, --category, --term, --status, --source, --op-id, --query)
    // must NEVER echo into error messages or not-found output
    for (const argv of [
      ['--dir', dir, 'undo', '--target', secretVal, '--now', NOW],
      ['--dir', dir, 'capture', '--term', 'SR', '--definition', 'Stage Right', '--category', secretVal, '--now', NOW],
      ['--dir', dir, 'capture', '--term', 'SR', '--definition', 'Stage Right', '--status', secretVal, '--now', NOW],
      ['--dir', dir, 'capture', '--term', 'SR', '--definition', 'Stage Right', '--source', secretVal, '--now', NOW],
      ['--dir', dir, 'capture', '--term', 'SR', '--definition', 'Stage Right', '--op-id', secretVal, '--now', NOW],
      ['--dir', dir, 'remove', '--term', secretVal, '--now', NOW],
      ['--dir', dir, 'tune', '--term', secretVal, '--definition', 'Other', '--now', NOW],
    ]) {
      assert.throws(
        () => runSampleCommand(argv),
        (err) => {
          assert.ok(!err.message.includes('DEMO_ONLY_99'), `Secret leaked for ${argv.join(' ')}: ${err.message}`);
          return true;
        },
      );
    }
    runSampleCommand([
      '--dir', dir, 'capture', '--term', 'SR', '--definition', 'Stage Right', '--now', NOW,
    ]);
    const lookupOut = runSampleCommand(['--dir', dir, 'lookup', '--query', secretVal]);
    assert.ok(!lookupOut.includes('DEMO_ONLY_99'));
  } finally {
    rmSync(base, { recursive: true, force: true });
  }

  // Inline code or URL inside parenthetical must NOT silently drop words and produce a truncated candidate
  assert.deepEqual(detectFirstUseFlags('SR (Stage Right during `Act II` only)'), []);
  assert.deepEqual(detectFirstUseFlags('SR (Stage Right see https://example.com/stage only)'), []);

  // F14: parsed [AA, BB] -> tune AA->XX -> remove BB -> undo tune -> undo remove BB => [AA, BB]
  let seed = emptyState({ lastUpdated: '2026-10-15' });
  seed = applyOperation(seed, {
    opId: 'k0', kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
    term: 'AA', definition: 'First.', category: 'acronyms', status: 'active', source: 'manual',
  }).state;
  seed = applyOperation(seed, {
    opId: 'k1', kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
    term: 'BB', definition: 'Second.', category: 'acronyms', status: 'active', source: 'manual',
  }).state;
  let st = parseSyntacticIndex(renderSyntacticIndex(seed)).state;
  st = applyOperation(st, {
    opId: 't0', kind: 'tune', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: st.revision, term: 'AA', newTerm: 'XX',
  }).state;
  st = applyOperation(st, {
    opId: 'r1', kind: 'remove', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: st.revision, term: 'BB',
  }).state;
  st = applyOperation(st, {
    opId: 'u2', kind: 'undo', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: st.revision, targetOpId: 't0',
  }).state;
  st = applyOperation(st, {
    opId: 'u3', kind: 'undo', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: st.revision, targetOpId: 'r1',
  }).state;
  assert.deepEqual(st.entries.map((e) => e.term), ['AA', 'BB']);

  // Reciprocal double-rename case: parsed [AA, BB] -> remove AA -> tune BB->YY -> remove YY -> undo remove AA -> tune AA->XX -> undo remove YY => [XX, YY]
  let st2 = parseSyntacticIndex(renderSyntacticIndex(seed)).state;
  st2 = applyOperation(st2, {
    opId: 'd0', kind: 'remove', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: st2.revision, term: 'AA',
  }).state;
  st2 = applyOperation(st2, {
    opId: 'd1', kind: 'tune', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: st2.revision, term: 'BB', newTerm: 'YY',
  }).state;
  st2 = applyOperation(st2, {
    opId: 'd2', kind: 'remove', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: st2.revision, term: 'YY',
  }).state;
  st2 = applyOperation(st2, {
    opId: 'd3', kind: 'undo', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: st2.revision, targetOpId: 'd0',
  }).state;
  st2 = applyOperation(st2, {
    opId: 'd4', kind: 'tune', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: st2.revision, term: 'AA', newTerm: 'XX',
  }).state;
  st2 = applyOperation(st2, {
    opId: 'd5', kind: 'undo', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: st2.revision, targetOpId: 'd2',
  }).state;
  assert.deepEqual(st2.entries.map((e) => e.term), ['XX', 'YY']);
});

test('Regressions round 6: legacy secret opId refused without echo, quoted index: skipped, file:// URL skipped, repeated remove undo order, accurate category list', () => {
  // F1: pre-existing log record containing a secret opId is refused without echoing it
  const legacySecret = ['password', 'LEGACY_LOG_99'].join('=');
  let baseSt = applyOperation(emptyState({ lastUpdated: '2026-10-15' }), {
    opId: 'add-sr', kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
    term: 'SR', definition: 'Stage Right', category: 'acronyms', status: 'active', source: 'manual',
  }).state;
  baseSt = applyOperation(baseSt, {
    opId: 'tune-sr', kind: 'tune', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: baseSt.revision, term: 'SR', definition: 'Stage Right entrance',
  }).state;
  // Simulate a legacy log written by an older version with a secret opId
  baseSt.log[1].opId = legacySecret;
  assert.throws(
    () =>
      applyOperation(baseSt, {
        opId: 'undo-sr', kind: 'undo', now: NOW, actor: 'person', actorId: 'person',
        expectedRevision: baseSt.revision, targetOpId: 'add-sr',
      }),
    (err) => {
      assert.equal(err.code, 'secret-refused');
      assert.ok(!err.message.includes('LEGACY_LOG_99'));
      return true;
    },
  );

  // F2: inline code before `index:` must not be treated as an explicit index: line
  assert.deepEqual(
    detectFirstUseFlags('`index: OLD, Old meaning` index: SR, Stage Right'),
    [],
  );

  // F3: file:// and mailto: URIs inside parenthetical or index: are skipped
  assert.deepEqual(
    detectFirstUseFlags('SR (Stage Right see file:///samples/stage.pdf)'),
    [],
  );
  assert.deepEqual(
    detectFirstUseFlags('SR (Stage Right contact mailto:stage@example.com)'),
    [],
  );

  // F4: parsed [AA, BB] -> remove BB -> remove AA -> undo BB -> remove BB again -> undo AA -> undo 2nd BB => [AA, BB]
  let seed = emptyState({ lastUpdated: '2026-10-15' });
  seed = applyOperation(seed, {
    opId: 's0', kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
    term: 'AA', definition: 'First.', category: 'acronyms', status: 'active', source: 'manual',
  }).state;
  seed = applyOperation(seed, {
    opId: 's1', kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
    term: 'BB', definition: 'Second.', category: 'acronyms', status: 'active', source: 'manual',
  }).state;
  let rep = parseSyntacticIndex(renderSyntacticIndex(seed)).state;
  rep = applyOperation(rep, {
    opId: 'r-b1', kind: 'remove', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: rep.revision, term: 'BB',
  }).state;
  rep = applyOperation(rep, {
    opId: 'r-a1', kind: 'remove', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: rep.revision, term: 'AA',
  }).state;
  rep = applyOperation(rep, {
    opId: 'u-b1', kind: 'undo', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: rep.revision, targetOpId: 'r-b1',
  }).state;
  rep = applyOperation(rep, {
    opId: 'r-b2', kind: 'remove', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: rep.revision, term: 'BB',
  }).state;
  rep = applyOperation(rep, {
    opId: 'u-a1', kind: 'undo', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: rep.revision, targetOpId: 'r-a1',
  }).state;
  rep = applyOperation(rep, {
    opId: 'u-b2', kind: 'undo', now: NOW, actor: 'person', actorId: 'person',
    expectedRevision: rep.revision, targetOpId: 'r-b2',
  }).state;
  assert.deepEqual(rep.entries.map((e) => e.term), ['AA', 'BB']);

  // F5: invalid category error lists ONLY real accepted categories (every listed id succeeds)
  let catErr = '';
  assert.throws(
    () =>
      applyOperation(emptyState({ lastUpdated: '2026-10-15' }), {
        opId: 'cat-bad', kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
        term: 'SR', definition: 'Stage Right', category: 'unknown', status: 'active', source: 'manual',
      }),
    (err) => {
      catErr = err.message;
      return /Expected one of:/.test(err.message);
    },
  );
  const listed = catErr.split('Expected one of: ')[1].replace(/\.$/, '').split(', ');
  assert.deepEqual(listed, CATEGORIES.map((c) => c.id));
  for (const catId of listed) {
    const ok = applyOperation(emptyState({ lastUpdated: '2026-10-15' }), {
      opId: `cat-ok-${catId}`, kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
      term: 'SR', definition: 'Stage Right', category: catId, status: 'active', source: 'manual',
    });
    assert.equal(ok.state.entries[0].category, catId);
  }
});

test('Regressions round 7: quoted/list fenced code skipped, Index: prose falls through, lookup/digest lock-busy and symlink-refused before read, lookup limit clamped at 50, concurrent rename and denied write rollback', () => {
  // F7: fenced code blocks inside Markdown blockquotes and quoted list items are masked
  assert.deepEqual(detectFirstUseFlags('> ~~~\n> SR (Stage Right)\n> ~~~'), []);
  assert.deepEqual(detectFirstUseFlags('>> ```\n>> Q2Q (Cue-to-Cue rehearsal)\n>> ```'), []);
  assert.deepEqual(detectFirstUseFlags('> - ~~~text\n>   SR (Stage Right)\n>   ~~~'), []);
  assert.deepEqual(detectFirstUseFlags('10. > ~~~text\n    > SR (Stage Right)\n    > ~~~'), []);
  assert.deepEqual(detectFirstUseFlags('10. > ~~~text\n    >     ~~~\n    > SR (Stage Right)\n    > ~~~'), []);
  assert.deepEqual(detectFirstUseFlags('~~~\n    ~~~\nSR (Stage Right)\n~~~'), []);
  assert.deepEqual(detectFirstUseFlags('- ```\n  SR (Stage Right)\n  ```'), []);
  // F7a, F7b, F7c: CommonMark list continuation fence, unclosed list fence followed by new fence, tab-indented closer
  assert.deepEqual(detectFirstUseFlags('10. Example\n\n    ~~~text\n    SR (Stage Right)\n    ~~~'), []);
  assert.deepEqual(detectFirstUseFlags('- ~~~\n  sample\n\n~~~\nSR (Stage Right)\n~~~'), []);
  const tabClose = detectFirstUseFlags('- ~~~\n  sample\n\t~~~\n  SR (Stage Right)');
  assert.equal(tabClose.length, 1);
  assert.equal(tabClose[0].term, 'SR');
  // Lazy list paragraph continuation, thematic break / non-1 ordered list not opening fake list, indented code block, block-scoped inline code
  assert.deepEqual(
    detectFirstUseFlags('10. Example\ncontinued here\n\n    ~~~text\n    SR (Stage Right)\n    ~~~'),
    [],
  );
  assert.deepEqual(detectFirstUseFlags('* * *\n  ~~~\nSR (Stage Right)\n~~~'), []);
  assert.deepEqual(detectFirstUseFlags('Rehearsal notes\n2. Example\n   ~~~\nSR (Stage Right)\n~~~'), []);
  assert.deepEqual(detectFirstUseFlags('Sample:\n\n    SR (Stage Right)'), []);
  assert.deepEqual(
    detectFirstUseFlags('- Type a literal ` here.\n- Use `SR (Stage Right)` as the example.'),
    [],
  );
  // Sibling numbered item opening fence, Setext heading underline, and HTML comment before indented code
  assert.deepEqual(
    detectFirstUseFlags('1. Read this\n2. ~~~text\n   SR (Stage Right)\n   ~~~'),
    [],
  );
  assert.deepEqual(
    detectFirstUseFlags('1. Type ` here\n2. Use `SR (Stage Right)` as example'),
    [],
  );
  assert.deepEqual(detectFirstUseFlags('Examples\n========\n    SR (Stage Right)'), []);
  assert.deepEqual(detectFirstUseFlags('<!-- Examples -->\n    SR (Stage Right)'), []);
  assert.deepEqual(detectFirstUseFlags('<!--\nSR (Stage Right)\n-->'), []);
  assert.deepEqual(detectFirstUseFlags('<!--\nSR (Stage Right)\n--!>'), []);
  const afterBangComment = detectFirstUseFlags('<!-- note --!> SR (Stage Right)');
  assert.equal(afterBangComment.length, 1);
  assert.equal(afterBangComment[0].term, 'SR');
  assert.deepEqual(detectFirstUseFlags('<!--!> SR (Stage Right) -->'), []);
  assert.deepEqual(detectFirstUseFlags('<div>before <!--!> SR (Stage Right) --></div>'), []);
  // HTML <pre><code> masked across lines; <p> prose preserved
  assert.deepEqual(detectFirstUseFlags('<pre><code>\nSR (Stage Right)\n</code></pre>'), []);
  assert.deepEqual(detectFirstUseFlags('<pre>\n~~~\n</pre>\n\n~~~\nSR (Stage Right)\n~~~'), []);
  const pTag = detectFirstUseFlags('<p>We call it SR (Stage Right).</p>');
  assert.equal(pTag.length, 1);
  assert.equal(pTag[0].term, 'SR');
  assert.deepEqual(detectFirstUseFlags('<p>Example: <code>SR (Stage Right)</code>.</p>'), []);
  const indentedP = detectFirstUseFlags('<p>\n    We call it SR (Stage Right).\n</p>');
  assert.equal(indentedP.length, 1);
  assert.equal(indentedP[0].term, 'SR');
  const afterPre = detectFirstUseFlags('<pre>example</pre><p>We call it SR (Stage Right).</p>');
  assert.equal(afterPre.length, 1);
  assert.equal(afterPre[0].term, 'SR');
  assert.deepEqual(detectFirstUseFlags('<p>Example: <code>SR (Stage Right)</code >.</p>'), []);
  assert.deepEqual(
    detectFirstUseFlags('<p>Use a backtick (`). Example: <code>echo `date` # SR (Stage Right)</code>.</p>'),
    [],
  );
  const preThenIndentedP = detectFirstUseFlags('<pre>example</pre><p>\n    We call it SR (Stage Right).\n</p>');
  assert.equal(preThenIndentedP.length, 1);
  assert.equal(preThenIndentedP[0].term, 'SR');
  // Blank line inside <div><pre><code>, adjacent multiline </pre><pre>, multiline </pre><p>, and literal `<code>` in backticks
  assert.deepEqual(
    detectFirstUseFlags('<div><pre><code>Example:\n\nSR (Stage Right)\n</code></pre></div>'),
    [],
  );
  assert.deepEqual(
    detectFirstUseFlags('<pre>\nsample one\n</pre><pre>\nSR (Stage Right)\n</pre>'),
    [],
  );
  const mlPreThenP = detectFirstUseFlags('<pre>\nexample\n</pre><p>\n    We call it SR (Stage Right).\n</p>');
  assert.equal(mlPreThenP.length, 1);
  assert.equal(mlPreThenP[0].term, 'SR');
  const litTag = detectFirstUseFlags('Use `<code>` to open the example for SR (Stage Right) and `</code>` to close it.');
  assert.equal(litTag.length, 1);
  assert.equal(litTag[0].term, 'SR');
  assert.deepEqual(
    detectFirstUseFlags('Use `<code>` for examples like <code>ls</code> or `SR (Stage Right)`.'),
    [],
  );
  const divAfterPre = detectFirstUseFlags(
    '<div>\n    <pre>\n        example\n    </pre>\n    We call it SR (Stage Right).\n</div>',
  );
  assert.equal(divAfterPre.length, 1);
  assert.equal(divAfterPre[0].term, 'SR');
  assert.deepEqual(
    detectFirstUseFlags('<details>\n<pre>\nFirst cue\n\nSecond cue\n</pre>\n~~~text\nSR (Stage Right)\n~~~\n</details>'),
    [],
  );
  assert.deepEqual(
    detectFirstUseFlags('<details>\n<pre>\nFirst cue\n\nSecond cue\n</pre></details>\n~~~text\nSR (Stage Right)\n~~~'),
    [],
  );

  // F8: quoted code before `index:` AND `Index:` without delimiter both fall through to inline parentheticals
  const fall = detectFirstUseFlags('`Example` index: is the directive. SR (Stage Right) is our shorthand.');
  assert.equal(fall.length, 1);
  assert.equal(fall[0].term, 'SR');
  assert.equal(fall[0].definition, 'Stage Right');

  const proseIdx = detectFirstUseFlags('Index: The first entry is SR (Stage Right).');
  assert.equal(proseIdx.length, 1);
  assert.equal(proseIdx[0].term, 'SR');
  assert.equal(proseIdx[0].definition, 'Stage Right');

  // F10: lookupTerm caps limit > 50 to 50 instead of throwing
  let st = emptyState({ lastUpdated: '2026-10-15' });
  st = applyOperation(st, {
    opId: 'lim-1', kind: 'capture', now: NOW, actor: 'person', actorId: 'person',
    term: 'SR', definition: 'Stage Right', category: 'acronyms', status: 'active', source: 'manual',
  }).state;
  const clamped = lookupTerm(st, 'SR', { limit: 75 });
  assert.equal(clamped.status, 'found');
  assert.equal(clamped.matches.length, 1);

  const base = makeTempDir('si-reg7-');
  try {
    const dir = join(base, 'sample');
    mkdirSync(dir);
    runSampleCommand(['--dir', dir, 'init', '--now', NOW]);

    // F9: lookup and digest during an active save report lock-busy (never interrupted-write)
    const duringCodes = [];
    runSampleCommand(
      ['--dir', dir, 'capture', '--term', 'SR', '--definition', 'Stage Right', '--now', NOW],
      {
        afterLogWrite() {
          for (const argv of [
            ['--dir', dir, 'lookup', '--query', 'SR'],
            ['--dir', dir, 'digest'],
          ]) {
            try {
              runSampleCommand(argv);
            } catch (err) {
              duringCodes.push(err.code);
            }
          }
        },
      },
    );
    assert.deepEqual(duringCodes, ['lock-busy', 'lock-busy']);
    assert.match(runSampleCommand(['--dir', dir, 'check']), /match \(1 entries, revision 1\)/);

    // F6: concurrent editor save via atomic rename over SYNTACTIC_INDEX.md is caught, preserved, and log rolls back
    const idxPath = join(dir, INDEX_FILE);
    const logBefore = readFileSync(join(dir, LOG_FILE), 'utf8');
    const mdBefore = readFileSync(idxPath, 'utf8');
    assert.throws(
      () =>
        runSampleCommand(
          ['--dir', dir, 'capture', '--term', 'SL', '--definition', 'Stage Left', '--now', NOW],
          {
            afterLogWrite() {
              const edTmp = join(dir, '.editor-tmp');
              writeFileSync(edTmp, `${mdBefore}Manual note\n`, { mode: 0o600 });
              renameSync(edTmp, idxPath);
            },
          },
        ),
      (err) => err.code === 'concurrent-edit',
    );
    assert.ok(readFileSync(idxPath, 'utf8').includes('Manual note'));
    assert.equal(readFileSync(join(dir, LOG_FILE), 'utf8'), logBefore);

    // Restore clean glossary and verify F9 symlink refusal on lookup & digest (broken symlink proves target is never opened)
    writeFileSync(idxPath, mdBefore, { mode: 0o600 });
    const symDir = join(base, 'sym-sample');
    mkdirSync(symDir);
    runSampleCommand(['--dir', symDir, 'init', '--now', NOW]);
    rmSync(join(symDir, INDEX_FILE));
    symlinkSync(join(base, 'does-not-exist-outside.md'), join(symDir, INDEX_FILE));
    for (const argv of [
      ['--dir', symDir, 'lookup', '--query', 'SR'],
      ['--dir', symDir, 'digest'],
      ['--dir', symDir, 'check'],
    ]) {
      assert.throws(() => runSampleCommand(argv), (err) => err.code === 'symlink-refused');
    }
    const symLogDir = join(base, 'sym-log-sample');
    mkdirSync(symLogDir);
    runSampleCommand(['--dir', symLogDir, 'init', '--now', NOW]);
    rmSync(join(symLogDir, LOG_FILE));
    symlinkSync(join(base, 'does-not-exist-log.jsonl'), join(symLogDir, LOG_FILE));
    assert.throws(
      () =>
        runSampleCommand([
          '--dir', symLogDir, 'capture', '--term', 'SR', '--definition', 'Stage Right', '--now', NOW,
        ]),
      (err) => err.code === 'symlink-refused',
    );

    // F11: non-concurrent failure replacing SYNTACTIC_INDEX.md (e.g. replaced by symlink after log write) rolls back log
    assert.throws(
      () =>
        runSampleCommand(
          ['--dir', dir, 'capture', '--term', 'SL', '--definition', 'Stage Left', '--now', NOW],
          {
            afterLogWrite() {
              rmSync(idxPath);
              symlinkSync(join(base, 'outside.md'), idxPath);
            },
          },
        ),
      (err) => err.code === 'symlink-refused',
    );
    assert.equal(readFileSync(join(dir, LOG_FILE), 'utf8'), logBefore);
  } finally {
    rmSync(base, { recursive: true, force: true });
  }
});


test('Browser runtime compatibility: empty render, parse, and capture work with Buffer unavailable', () => {
  const src = readFileSync(new URL('../src/index.mjs', import.meta.url), 'utf8');
  assert.equal(/\bBuffer\b/.test(src), false, 'src/index.mjs must not reference Node-only Buffer');

  const savedBuffer = globalThis.Buffer;
  Object.defineProperty(globalThis, 'Buffer', {
    value: undefined,
    writable: true,
    configurable: true,
  });
  try {
    const empty = emptyState({ lastUpdated: '2026-12-10' });
    const renderedEmpty = renderSyntacticIndex(empty);
    const parsedEmpty = parseSyntacticIndex(renderedEmpty);
    assert.equal(parsedEmpty.state.entries.length, 0);

    const captured = applyOperation(empty, {
      kind: 'capture',
      opId: 'op-browser-1',
      now: '2026-12-10T12:00:00Z',
      actor: 'person',
      actorId: 'person',
      term: 'Q2Q',
      definition: 'Cue-to-Cue rehearsal running lighting and sound cues.',
      category: 'acronyms',
      status: 'active',
      source: 'manual',
    });
    assert.equal(captured.state.entries.length, 1);
    const reparsed = parseSyntacticIndex(captured.markdown);
    assert.equal(reparsed.state.entries[0].term, 'Q2Q');
    assert.equal(lookupTerm(reparsed.state, 'q2q').exact?.term, 'Q2Q');

    assert.equal(hasControlCharacters('Stage Right'), false);
    assert.equal(hasControlCharacters('Line1\nLine2'), true);
    assert.equal(hasControlCharacters('Bad\u2028Char'), true);

    // Terms whose case-folded normalizedTerm matches a secret prefix (e.g. SK-STAGECUES -> sk-stagecues) are refused,
    // while uppercase non-secret codes inside definitions remain allowed and round-trip cleanly.
    assert.throws(
      () =>
        applyOperation(empty, {
          kind: 'capture',
          opId: 'op-browser-secret',
          now: '2026-12-10T12:00:01Z',
          actor: 'person',
          actorId: 'person',
          term: 'SK-STAGECUES',
          definition: 'Invented stage code.',
          category: 'acronyms',
          status: 'active',
          source: 'manual',
        }),
      (err) => err?.code === 'secret-refused' && !String(err.message).includes('SK-STAGECUES'),
    );
    const uppercaseDefCapture = applyOperation(empty, {
      kind: 'capture',
      opId: 'op-browser-def-code',
      now: '2026-12-10T12:00:02Z',
      actor: 'person',
      actorId: 'person',
      term: 'Cue',
      definition: 'Refers to SK-STAGECUES lighting sheet.',
      category: 'conventions',
      status: 'active',
      source: 'manual',
    });
    assert.equal(parseSyntacticIndex(uppercaseDefCapture.markdown).state.entries[0].term, 'Cue');
  } finally {
    Object.defineProperty(globalThis, 'Buffer', {
      value: savedBuffer,
      writable: true,
      configurable: true,
    });
  }
});
