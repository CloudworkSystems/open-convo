import assert from 'node:assert/strict';
import test from 'node:test';
import { NATIVE_PROOF_LIMITS } from '../../src/adapters/native-host-codec';
import { applyCommand } from '../../src/domain/commands';
import { createDemoState } from '../../src/domain/demo';
import {
  canUndoLogEntry,
  filterSyntacticIndexEntries,
  latestUndoableOpForTerm,
  latestUndoableRemove,
  renderDeskSyntacticIndexMarkdown,
  SI_CONTINUITY_SCOPE,
  SI_INVALID_LENGTH_MESSAGE,
  SI_SECRET_REFUSAL_MESSAGE,
  SI_UNDO_BLOCKED_MESSAGE,
  SI_WORKSPACE_MAX_BYTES,
  SI_WORKSPACE_SIZE_REFUSAL_MESSAGE,
  utf8JsonBytes,
} from '../../src/domain/syntactic-index';
import type { DeskState } from '../../src/domain/types';
import { validateState } from '../../src/domain/validation';

function clock() {
  let step = 0;
  return {
    now: () => new Date(Date.parse('2026-12-10T12:00:00.000Z') + ++step * 1000).toISOString(),
    id: () => `11111111-1111-4111-8111-${String(++step).padStart(12, '0')}`,
  };
}

function revisionZeroState(): DeskState {
  const stamp = '2026-12-10T12:00:00.000Z';
  const folderId = '22222222-2222-4222-8222-000000000001';
  return {
    schemaVersion: 1,
    revision: 0,
    updatedAt: stamp,
    goals: [
      {
        id: folderId,
        title: 'Invented first folder',
        nextStep: 'Open a session and try an invented draft.',
        createdAt: stamp,
        updatedAt: stamp,
      },
    ],
    sessions: [],
    messages: [],
    drafts: {},
    goalDrafts: { [folderId]: { nextStep: null, workTitle: '' } },
    workItems: [],
    notes: [],
    activity: [],
    selection: { goalId: null, sessionId: null, route: 'sessions' },
    preferences: { theme: 'system' },
    capabilities: { mode: 'synthetic', provider: 'demo-only', native: 'unavailable' },
  };
}

test('SI workspace byte limit matches NATIVE_PROOF_LIMITS.recordBytes and fresh saves leave SI absent', () => {
  assert.equal(SI_WORKSPACE_MAX_BYTES, NATIVE_PROOF_LIMITS.recordBytes);
  const demo = createDemoState();
  assert.equal(Object.hasOwn(demo, 'syntacticIndex'), false);
  assert.equal(Object.hasOwn(demo, 'syntacticIndexDrafts'), false);
  assert.equal(validateState(demo).valid, true);
  assert.equal(validateState(revisionZeroState()).valid, true);
});

test('draft scopes isolate Continuity from session drawers and reject secrets before entering DeskState', () => {
  const options = clock();
  let state = createDemoState();
  const sessionId = state.sessions[0].id;

  state = applyCommand(
    state,
    {
      type: 'set-si-draft',
      scope: SI_CONTINUITY_SCOPE,
      draft: { term: 'Q2Q', category: 'acronyms', definition: 'Cue-to-Cue rehearsal.' },
    },
    options,
  );
  state = applyCommand(
    state,
    {
      type: 'set-si-draft',
      scope: sessionId,
      draft: { term: 'SL', category: 'acronyms', definition: 'Stage Left.' },
    },
    options,
  );
  assert.equal(state.syntacticIndexDrafts?.[SI_CONTINUITY_SCOPE]?.term, 'Q2Q');
  assert.equal(state.syntacticIndexDrafts?.[sessionId]?.term, 'SL');
  assert.equal(validateState(state).valid, true);

  // Secret pasted into draft is refused before entering state, preserving the safe draft.
  const token = 'sk-1234567890abcdefghijklmnop';
  assert.throws(
    () =>
      applyCommand(
        state,
        {
          type: 'set-si-draft',
          scope: SI_CONTINUITY_SCOPE,
          draft: { term: 'Q2Q', category: 'acronyms', definition: `Use ${token} here` },
        },
        options,
      ),
    (error: unknown) =>
      error instanceof Error &&
      error.message === SI_SECRET_REFUSAL_MESSAGE &&
      !error.message.includes(token),
  );
  assert.equal(state.syntacticIndexDrafts?.[SI_CONTINUITY_SCOPE]?.definition, 'Cue-to-Cue rehearsal.');
  assert.equal(JSON.stringify(state).includes(token), false);

  // Capturing from Continuity clears only Continuity's draft and keeps the session draft intact.
  state = applyCommand(
    state,
    {
      type: 'si-capture',
      scope: SI_CONTINUITY_SCOPE,
      term: 'Q2Q',
      category: 'acronyms',
      definition: 'Cue-to-Cue rehearsal.',
    },
    options,
  );
  assert.equal(state.syntacticIndexDrafts?.[SI_CONTINUITY_SCOPE], undefined);
  assert.equal(state.syntacticIndexDrafts?.[sessionId]?.term, 'SL');
  assert.equal(state.syntacticIndex?.entries.length, 1);
  assert.equal(validateState(state).valid, true);
});

test('full glossary lifecycle: sample load, confirm tentative, 550-char definition, duplicate/length/undo errors, search, markdown', () => {
  const options = clock();
  let state = createDemoState();

  // Load invented sample glossary (includes 4 active + 1 tentative FOH, all attributed to person per Rule 5).
  state = applyCommand(state, { type: 'si-load-sample' }, options);
  assert.equal(state.syntacticIndex?.entries.length, 5);
  const foh = state.syntacticIndex?.entries.find((entry) => entry.normalizedTerm === 'foh');
  assert.equal(foh?.status, 'tentative');
  assert.equal(foh?.updatedBy, 'person');
  for (const logRecord of state.syntacticIndex!.log) {
    assert.equal(logRecord.actor, 'person');
    assert.equal(logRecord.actorId, 'person');
  }
  assert.equal(validateState(state).valid, true);

  // Confirm tentative entry.
  state = applyCommand(
    state,
    { type: 'si-confirm', term: 'FOH', expectedRevision: state.syntacticIndex!.revision },
    options,
  );
  assert.equal(
    state.syntacticIndex?.entries.find((entry) => entry.normalizedTerm === 'foh')?.status,
    'active',
  );

  // Add a term with a 550-character definition (verifies >500 up to 1,000 works).
  const longDef = 'Stage directions cue. '.repeat(25).trim();
  assert.ok(longDef.length > 500 && longDef.length <= 1000);
  state = applyCommand(
    state,
    { type: 'si-capture', term: 'ASM', category: 'agents', definition: longDef },
    options,
  );
  assert.equal(
    state.syntacticIndex?.entries.find((entry) => entry.normalizedTerm === 'asm')?.definition,
    longDef,
  );

  // Duplicate term on Add is refused with plain Tune guidance.
  assert.throws(
    () =>
      applyCommand(
        state,
        { type: 'si-capture', term: 'asm', category: 'agents', definition: 'Duplicate.' },
        options,
      ),
    /"asm" is already in your Syntactic Index\. Use Tune on that entry to update it\./,
  );

  // Over-limit definition (> 1,000 chars) and multiline term are refused with exact message.
  assert.throws(
    () =>
      applyCommand(
        state,
        { type: 'si-capture', term: 'LX', category: 'acronyms', definition: 'a'.repeat(1001) },
        options,
      ),
    (error: unknown) => error instanceof Error && error.message === SI_INVALID_LENGTH_MESSAGE,
  );
  assert.throws(
    () =>
      applyCommand(
        state,
        { type: 'si-capture', term: 'Line1\nLine2', category: 'acronyms', definition: 'Valid.' },
        options,
      ),
    (error: unknown) => error instanceof Error && error.message === SI_INVALID_LENGTH_MESSAGE,
  );

  // Tune twice and verify older op undo is blocked while latest op undo succeeds.
  const firstTuneState = applyCommand(
    state,
    {
      type: 'si-tune',
      term: 'ASM',
      expectedRevision: state.syntacticIndex!.revision,
      definition: 'Assistant Stage Manager (first tune).',
    },
    options,
  );
  const firstTuneOpId = firstTuneState.syntacticIndex!.log.at(-1)!.opId;
  const secondTuneState = applyCommand(
    firstTuneState,
    {
      type: 'si-tune',
      term: 'ASM',
      expectedRevision: firstTuneState.syntacticIndex!.revision,
      definition: 'Assistant Stage Manager (second tune).',
    },
    options,
  );
  assert.equal(canUndoLogEntry(secondTuneState.syntacticIndex, firstTuneOpId), false);
  assert.throws(
    () =>
      applyCommand(
        secondTuneState,
        {
          type: 'si-undo',
          opId: firstTuneOpId,
          expectedRevision: secondTuneState.syntacticIndex!.revision,
        },
        options,
      ),
    (error: unknown) => error instanceof Error && error.message === SI_UNDO_BLOCKED_MESSAGE,
  );

  const latestOp = latestUndoableOpForTerm(secondTuneState.syntacticIndex, 'asm');
  assert.ok(latestOp);
  const afterUndo = applyCommand(
    secondTuneState,
    {
      type: 'si-undo',
      opId: latestOp.opId,
      expectedRevision: secondTuneState.syntacticIndex!.revision,
    },
    options,
  );
  assert.equal(
    afterUndo.syntacticIndex?.entries.find((entry) => entry.normalizedTerm === 'asm')?.definition,
    'Assistant Stage Manager (first tune).',
  );

  // Remove and undo removal.
  const afterRemove = applyCommand(
    afterUndo,
    { type: 'si-remove', term: 'ASM', expectedRevision: afterUndo.syntacticIndex!.revision },
    options,
  );
  assert.equal(
    afterRemove.syntacticIndex?.entries.some((entry) => entry.normalizedTerm === 'asm'),
    false,
  );
  const removeOp = latestUndoableRemove(afterRemove.syntacticIndex);
  assert.ok(removeOp);
  const restored = applyCommand(
    afterRemove,
    {
      type: 'si-undo',
      opId: removeOp.opId,
      expectedRevision: afterRemove.syntacticIndex!.revision,
    },
    options,
  );
  assert.equal(
    restored.syntacticIndex?.entries.some((entry) => entry.normalizedTerm === 'asm'),
    true,
  );

  // Search and Markdown render.
  const defMatches = filterSyntacticIndexEntries(restored.syntacticIndex, 'backstage lounge', 'all');
  assert.deepEqual(defMatches.map((entry) => entry.term), ['Green Room']);
  const md = renderDeskSyntacticIndexMarkdown(restored.syntacticIndex);
  assert.ok(md.includes('# Syntactic Index'));
  assert.ok(md.includes('| Q2Q |'));
  assert.equal(validateState(restored).valid, true);
});

test('whole-workspace 1 MiB limit refuses glossary writes on revision-0 schema-1 workspaces without mutating prior state', () => {
  const options = clock();
  const state = revisionZeroState();
  // Fill notes strictly under 1 MiB so the pre-edit workspace is valid and < 1 MiB,
  // while one glossary write crosses SI_WORKSPACE_MAX_BYTES.
  const goalId = state.goals[0].id;
  const filler = 'x'.repeat(50_000);
  for (let i = 0; i < 20; i += 1) {
    state.notes.push({
      id: `33333333-3333-4333-8333-${String(i + 1).padStart(12, '0')}`,
      goalId,
      body: filler,
      createdAt: state.updatedAt,
    });
  }
  const remaining = SI_WORKSPACE_MAX_BYTES - utf8JsonBytes(state) - 220;
  assert.ok(remaining > 0);
  state.notes.push({
    id: '33333333-3333-4333-8333-000000000099',
    goalId,
    body: 'y'.repeat(remaining),
    createdAt: state.updatedAt,
  });
  const preEditBytes = utf8JsonBytes(state);
  assert.ok(
    preEditBytes < SI_WORKSPACE_MAX_BYTES,
    `Pre-edit fixture must be under 1 MiB, got ${preEditBytes}`,
  );
  assert.equal(validateState(state).valid, true);
  assert.equal(state.revision, 0);

  assert.throws(
    () =>
      applyCommand(
        state,
        {
          type: 'si-capture',
          term: 'Q2Q',
          category: 'acronyms',
          definition: 'Cue-to-Cue rehearsal running lighting and sound cues.',
        },
        options,
      ),
    (error: unknown) => error instanceof Error && error.message === SI_WORKSPACE_SIZE_REFUSAL_MESSAGE,
  );
  assert.equal(state.syntacticIndex, undefined);
  assert.equal(state.revision, 0);
});

test('validateState refuses tampered syntacticIndex, corrupt undo logs, future dates, or secret-bearing drafts', () => {
  const options = clock();
  const base = applyCommand(createDemoState(), { type: 'si-load-sample' }, options);
  assert.equal(validateState(base).valid, true);

  const badNorm = structuredClone(base);
  badNorm.syntacticIndex!.entries[0].normalizedTerm = 'wrong';
  assert.equal(validateState(badNorm).valid, false);

  // F4: capture record with after: null must fail load validation.
  const badCaptureLog = structuredClone(base);
  badCaptureLog.syntacticIndex!.log[0].after = null;
  assert.equal(validateState(badCaptureLog).valid, false);

  // F4: capture record whose affectedTerms disagrees with after.normalizedTerm must fail.
  const mismatchedSnapshot = structuredClone(base);
  mismatchedSnapshot.syntacticIndex!.log[0].affectedTerms = ['sr'];
  assert.equal(validateState(mismatchedSnapshot).valid, false);

  // F4: undo record targeting a nonexistent opId must fail load validation.
  const danglingUndo = structuredClone(base);
  danglingUndo.syntacticIndex!.log.push({
    opId: '99999999-9999-4999-8999-000000000111',
    kind: 'undo',
    at: base.updatedAt,
    actor: 'person',
    actorId: 'person',
    targetOpId: '99999999-9999-4999-8999-000000000999',
    affectedTerms: ['q2q'],
    before: base.syntacticIndex!.entries[0],
    after: null,
    undoneBy: null,
  });
  assert.equal(validateState(danglingUndo).valid, false);

  // F13: 120-character terms that expand under Unicode normalization/lowercasing (İ -> 121, U+FB2C -> 360) must pass.
  const istanbulTerm = `İ${'a'.repeat(119)}`;
  assert.equal(istanbulTerm.length, 120);
  const withIstanbul = applyCommand(
    base,
    { type: 'si-capture', term: istanbulTerm, category: 'proper-nouns', definition: 'Invented 120-char term.' },
    options,
  );
  assert.equal(validateState(withIstanbul).valid, true);

  const hebrewExpandedTerm = '\uFB2C'.repeat(120);
  assert.equal(hebrewExpandedTerm.length, 120);
  const withHebrew = applyCommand(
    base,
    { type: 'si-capture', term: hebrewExpandedTerm, category: 'proper-nouns', definition: 'Invented expanded Unicode term.' },
    options,
  );
  assert.equal(validateState(withHebrew).valid, true);

  // F4: valid Undo whose snapshot keys were reordered (as macOS NSDictionary serialization can do) must still validate.
  const tuned = applyCommand(
    base,
    {
      type: 'si-tune',
      term: 'Q2Q',
      expectedRevision: base.syntacticIndex!.revision,
      definition: 'Updated Q2Q cue rehearsal.',
    },
    options,
  );
  const tuneOpId = tuned.syntacticIndex!.log.at(-1)!.opId;
  const undone = applyCommand(
    tuned,
    { type: 'si-undo', opId: tuneOpId, expectedRevision: tuned.syntacticIndex!.revision },
    options,
  );
  const reordered = structuredClone(undone);
  const undoRecord = reordered.syntacticIndex!.log.at(-1)!;
  const b = undoRecord.before!;
  undoRecord.before = {
    updatedBy: b.updatedBy,
    updatedAt: b.updatedAt,
    source: b.source,
    status: b.status,
    definition: b.definition,
    category: b.category,
    normalizedTerm: b.normalizedTerm,
    term: b.term,
  };
  assert.equal(validateState(reordered).valid, true);

  // F4: lastUpdated in the future relative to workspace updatedAt must fail load validation.
  const futureDate = structuredClone(base);
  futureDate.syntacticIndex!.lastUpdated = '2099-01-01';
  assert.equal(validateState(futureDate).valid, false);

  const secretDraft = structuredClone(base);
  secretDraft.syntacticIndexDrafts = {
    continuity: {
      term: 'TOK',
      category: 'acronyms',
      definition: 'Secret sk-1234567890abcdefghijklmnop',
    },
  };
  assert.equal(validateState(secretDraft).valid, false);

  const orphanScope = structuredClone(base);
  orphanScope.syntacticIndexDrafts = {
    '99999999-9999-4999-8999-999999999999': {
      term: 'SR',
      category: 'acronyms',
      definition: 'Stage Right',
    },
  };
  assert.equal(validateState(orphanScope).valid, false);

  // F1: uppercase term whose case-folded normalized form matches a secret pattern (SK-STAGECUES -> sk-stagecues)
  // must be refused before entering draft, capture, tune, or persisted state.
  assert.throws(
    () =>
      applyCommand(
        base,
        {
          type: 'set-si-draft',
          scope: SI_CONTINUITY_SCOPE,
          draft: { term: 'SK-STAGECUES', category: 'acronyms', definition: 'Invented stage code.' },
        },
        options,
      ),
    (error: unknown) => error instanceof Error && error.message === SI_SECRET_REFUSAL_MESSAGE,
  );
  assert.throws(
    () =>
      applyCommand(
        base,
        {
          type: 'si-capture',
          term: 'SK-STAGECUES',
          category: 'acronyms',
          definition: 'Invented stage code.',
        },
        options,
      ),
    (error: unknown) => error instanceof Error && error.message === SI_SECRET_REFUSAL_MESSAGE,
  );
  assert.throws(
    () =>
      applyCommand(
        base,
        {
          type: 'si-tune',
          term: 'SR',
          expectedRevision: base.syntacticIndex!.revision,
          newTerm: 'SK-STAGECUES',
        },
        options,
      ),
    (error: unknown) => error instanceof Error && error.message === SI_SECRET_REFUSAL_MESSAGE,
  );
  const forgedNormalizedSecret = structuredClone(base);
  forgedNormalizedSecret.syntacticIndexDrafts = {
    continuity: { term: 'SK-STAGECUES', category: 'acronyms', definition: 'Invented stage code.' },
  };
  assert.equal(validateState(forgedNormalizedSecret).valid, false);
});
