import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { existsSync, readFileSync } from 'node:fs';
import { createServer } from 'node:net';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { after, before, test } from 'node:test';
import { chromium, expect } from '@playwright/test';
import {
  WORKSPACE_DATABASE_NAME,
  installNativeWriteFailure,
  readNativeRecord,
  readNativeRecordRaw,
  returningTab,
  writeNativeRecordRaw,
} from './browser-persistence.mjs';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '../..');
let server;
let browser;
let origin;
let output = '';
const pause = (milliseconds) => new Promise((done) => setTimeout(done, milliseconds));

async function cleanup() {
  try {
    await browser?.close();
  } finally {
    browser = undefined;
    if (server) {
      const running = server.exitCode === null && server.signalCode === null;
      const exited = running ? once(server, 'exit') : Promise.resolve();
      try {
        process.kill(-server.pid, 'SIGTERM');
      } catch {
        if (running) server.kill('SIGTERM');
      }
      if (!(await Promise.race([exited.then(() => true), pause(2_000).then(() => false)]))) {
        try {
          process.kill(-server.pid, 'SIGKILL');
        } catch {
          server.kill('SIGKILL');
        }
        await exited;
      }
    }
    server = undefined;
  }
}

before(
  async () => {
    try {
      const probe = createServer();
      probe.listen(0, '127.0.0.1');
      await once(probe, 'listening');
      const port = probe.address().port;
      await new Promise((done, reject) =>
        probe.close((error) => (error ? reject(error) : done())),
      );
      origin = `http://127.0.0.1:${port}`;
      server = spawn(
        'npm',
        ['run', 'dev', '--', '--host', '127.0.0.1', '--port', String(port), '--strictPort'],
        { cwd: root, env: process.env, detached: true, stdio: ['ignore', 'pipe', 'pipe'] },
      );
      for (const stream of [server.stdout, server.stderr]) {
        stream.on('data', (part) => {
          output = (output + part).slice(-8_000);
        });
      }
      let available = false;
      for (let attempt = 0; attempt < 120; attempt += 1) {
        if (server.exitCode !== null) throw new Error(`Preview exited: ${output}`);
        try {
          if ((await fetch(origin)).ok) {
            available = true;
            break;
          }
        } catch {
          /* startup */
        }
        await pause(100);
      }
      assert.ok(available, `Preview did not become ready: ${output}`);
      const executablePath =
        process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE ||
        ['/usr/bin/chromium', '/usr/bin/chromium-browser'].find(existsSync);
      browser = await chromium.launch({
        ...(executablePath ? { executablePath } : {}),
        headless: true,
      });
    } catch (error) {
      await cleanup();
      throw error;
    }
  },
  { timeout: 25_000 },
);
after(cleanup);

async function isolatedPage(options = {}) {
  const context = await browser.newContext({
    viewport: { width: 1440, height: 1000 },
    acceptDownloads: true,
    ...options,
  });
  await returningTab(context);
  const outside = [];
  const privateApi = [];
  const errors = [];
  await context.route('**/*', (route) => {
    const url = new URL(route.request().url());
    if (url.origin !== origin) {
      outside.push(url.href);
      return route.abort();
    }
    if (url.pathname.startsWith('/api/')) privateApi.push(url.pathname);
    return route.continue();
  });
  const page = await context.newPage();
  page.on('pageerror', (error) => errors.push(error.message));
  page.on('console', (message) => {
    if (message.type() === 'error') errors.push(message.text());
  });
  return {
    context,
    page,
    verify: () => {
      assert.deepEqual(outside, [], 'Syntactic Index requested another origin.');
      assert.deepEqual(privateApi, [], 'Syntactic Index requested a private or legacy API.');
      assert.deepEqual(errors, [], `Unexpected page/console errors: ${errors.join('; ')}`);
    },
  };
}

async function openSyntacticIndex(page) {
  await page.goto(origin, { waitUntil: 'networkidle' });
  await page.getByRole('button', { name: 'CONTINUITY' }).click();
  await expect(page.getByRole('tab', { name: 'Chosen memories' })).toHaveAttribute(
    'aria-selected',
    'true',
  );
  await page.getByRole('tab', { name: 'Syntactic Index' }).click();
  await expect(page.getByRole('tab', { name: 'Syntactic Index' })).toHaveAttribute(
    'aria-selected',
    'true',
  );
}

test('Continuity Syntactic Index: first-run search, sample load, confirm tentative, 550-char add, keyboard Tune+immediate Escape, undo, scroll, reload', async () => {
  const { context, page, verify } = await isolatedPage({ viewport: { width: 1280, height: 640 } });
  try {
    await openSyntacticIndex(page);
    await expect(page.locator('[data-si-storage-banner]')).toContainText(
      'Glossary entries stay in this workspace and are not sent to any AI model.',
    );
    await expect(page.locator('[data-si-empty]')).toContainText('No terms saved yet.');

    // F10: First-run search works on an empty glossary before loading sample entries.
    await page.getByLabel('Search terms or definitions').fill('missing-first-run');
    await expect(page.locator('[data-si-no-matches]')).toContainText(
      'No terms match "missing-first-run".',
    );
    await page.getByRole('button', { name: 'Clear search' }).click();
    await expect(page.locator('[data-si-empty]')).toBeVisible();

    // Load invented sample glossary and verify tentative badge on FOH.
    await page.getByRole('button', { name: 'Load sample glossary' }).click();
    await expect(page.locator('[data-si-notice]')).toContainText('Loaded invented sample glossary');
    const fohCard = page.locator('[data-si-term="foh"]');
    await expect(fohCard.locator('[data-si-tentative-badge]')).toHaveText('Tentative');

    // Confirm tentative entry clears the Tentative badge.
    await fohCard.getByRole('button', { name: 'Confirm' }).click();
    await expect(page.locator('[data-si-notice]')).toContainText('Confirmed "FOH"');
    await expect(fohCard.locator('[data-si-tentative-badge]')).toHaveCount(0);

    // Add a new term with a 550-character definition.
    const longDef = 'Backstage cue note. '.repeat(28).trim();
    assert.ok(longDef.length > 500 && longDef.length <= 1000);
    await page.getByLabel('Term', { exact: true }).fill('ASM');
    await page.getByLabel('Category', { exact: true }).selectOption('agents');
    await page.getByLabel('Definition', { exact: true }).fill(longDef);
    await page.getByRole('button', { name: 'Save term' }).click();
    await expect(page.locator('[data-si-notice]')).toContainText('Saved "ASM" to Syntactic Index.');
    await expect(page.locator('[data-si-term="asm"]')).toContainText(longDef);

    // F5: Continuity container scrolls cleanly to reach Preview Markdown in a 640px-tall window.
    const scrollMetrics = await page.locator('[data-si-page]').evaluate((el) => {
      const style = getComputedStyle(el);
      el.scrollTop = el.scrollHeight;
      return {
        overflowY: style.overflowY,
        scrollHeight: el.scrollHeight,
        clientHeight: el.clientHeight,
        scrollTop: el.scrollTop,
      };
    });
    assert.equal(scrollMetrics.overflowY, 'auto');
    assert.ok(
      scrollMetrics.scrollHeight > scrollMetrics.clientHeight && scrollMetrics.scrollTop > 0,
      'Syntactic Index page must scroll inside a constrained viewport.',
    );

    // F7: Open Tune by keyboard (Enter) and IMMEDIATELY press Escape without manually focusing any field.
    const asmCard = page.locator('[data-si-term="asm"]');
    const tuneButton = asmCard.locator('[data-si-tune-trigger="asm"]');
    await tuneButton.focus();
    await page.keyboard.press('Enter');
    await expect(asmCard.locator('[data-si-tune-form]')).toBeVisible();
    await expect(asmCard.getByLabel('Term', { exact: true })).toBeFocused();
    await page.keyboard.press('Escape');
    await expect(asmCard.locator('[data-si-tune-form]')).toHaveCount(0);
    await expect(tuneButton).toBeFocused();

    // Tune -> Save changes -> F11: open Tune, run Undo while Tune is open, then Save changes is refused instead of overwriting Undo.
    await tuneButton.click();
    await asmCard.getByLabel('Definition', { exact: true }).fill('Assistant Stage Manager calling standby cues.');
    await asmCard.getByRole('button', { name: 'Save changes' }).click();
    await expect(page.locator('[data-si-notice]')).toContainText('Updated "ASM"');
    await expect(asmCard).toContainText('Assistant Stage Manager calling standby cues.');

    await tuneButton.click();
    await asmCard.getByLabel('Category', { exact: true }).selectOption('conventions');
    await asmCard.getByRole('button', { name: 'Undo' }).click();
    await expect(page.locator('[data-si-notice]')).toContainText('Undid last change to "ASM".');
    await expect(asmCard).toContainText(longDef);
    await asmCard.getByRole('button', { name: 'Save changes' }).click();
    await expect(asmCard.locator('[data-si-tune-error]')).toContainText(
      'The Syntactic Index changed before this edit ran.',
    );
    await expect(asmCard).toContainText(longDef);
    await asmCard.getByRole('button', { name: 'Cancel' }).click();

    // Remove -> Undo removal restores the card.
    await asmCard.getByRole('button', { name: 'Remove' }).click();
    await expect(page.locator('[data-si-term="asm"]')).toHaveCount(0);
    await page.locator('[data-si-undo-remove-banner]').getByRole('button', { name: 'Undo removal' }).click();
    await expect(page.locator('[data-si-term="asm"]')).toBeVisible();

    // Preview Markdown disclosure renders canonical Markdown table.
    await page.locator('[data-si-markdown-preview] summary').click();
    await expect(page.locator('.si-markdown-code')).toContainText('| ASM |');

    // Reload and verify entries persist cleanly.
    await page.reload({ waitUntil: 'networkidle' });
    await page.getByRole('button', { name: 'CONTINUITY' }).click();
    await page.getByRole('tab', { name: 'Syntactic Index' }).click();
    await expect(page.locator('[data-si-term="asm"]')).toContainText(longDef);
    await expect(page.locator('[data-si-term="foh"]')).toHaveAttribute('data-si-status', 'active');

    verify();
  } finally {
    await context.close();
  }
});

test('F1: pasting a secret into existing draft text is blocked before insertion and absent from saved and recovery download state', async () => {
  const { context, page, verify } = await isolatedPage();
  try {
    await installNativeWriteFailure(context);
    await openSyntacticIndex(page);
    await page.getByLabel('Term', { exact: true }).fill('Q2Q');
    await page.getByLabel('Definition', { exact: true }).fill('Cue');
    await expect(page.locator('.save-status')).toContainText('saved');

    // Paste a secret token directly into the end of existing word "Cue" (no separating space).
    const token = 'sk-1234567890abcdefghijklmnop';
    const defField = page.getByLabel('Definition', { exact: true });
    await defField.focus();
    await defField.evaluate((el, secret) => {
      el.setSelectionRange(el.value.length, el.value.length);
      const dt = new DataTransfer();
      dt.setData('text/plain', secret);
      const pasteEvent = new ClipboardEvent('paste', {
        clipboardData: dt,
        bubbles: true,
        cancelable: true,
      });
      const allowed = el.dispatchEvent(pasteEvent);
      if (allowed) {
        // Simulate browser insertion only if React did not call preventDefault().
        el.value += secret;
        el.dispatchEvent(new Event('input', { bubbles: true }));
      }
    }, token);

    await expect(page.locator('[data-si-error]')).toContainText(
      'That text looks like a password, token, or private key, so it was not saved.',
    );
    const errorText = await page.locator('[data-si-error]').textContent();
    assert.equal(errorText?.includes(token), false, 'Error message must not echo secret token.');
    await expect(defField).toHaveValue('Cue');

    // Trigger a save failure and download attempted work to prove the recovery download is also clean.
    await page.evaluate(() => {
      window.__deskFailWrites = true;
    });
    await page.getByRole('button', { name: 'Save term' }).click();
    await expect(page.getByRole('button', { name: 'Download sample work' })).toBeVisible();
    const [download] = await Promise.all([
      page.waitForEvent('download'),
      page.getByRole('button', { name: 'Download sample work' }).click(),
    ]);
    const downloadPath = await download.path();
    assert.ok(downloadPath);
    const downloadedJson = readFileSync(downloadPath, 'utf8');
    assert.equal(
      downloadedJson.includes(token),
      false,
      'Rejected secret must never enter downloadable recovery state.',
    );

    const rawStored = await readNativeRecordRaw(page);
    assert.equal(
      JSON.stringify(rawStored).includes(token),
      false,
      'Rejected secret must never enter saved browser storage.',
    );
    verify();
  } finally {
    await context.close();
  }
});

test('F3 & Rule 4: storage failure hides unconfirmed entry and "Saved", preserves draft, keeps Copy Markdown working, and recovers on Retry save', async () => {
  const { context, page, verify } = await isolatedPage();
  try {
    await installNativeWriteFailure(context);
    await openSyntacticIndex(page);
    await page.getByRole('button', { name: 'Load sample glossary' }).click();
    await expect(page.locator('[data-si-term="q2q"]')).toBeVisible();
    await expect(page.locator('.save-status')).toContainText('saved');

    // Type an unsaved term, then enable write failure before clicking Save term.
    await page.getByLabel('Term', { exact: true }).fill('SL');
    await page.getByLabel('Definition', { exact: true }).fill('Stage Left.');
    await expect(page.locator('.save-status')).toContainText('saved');

    await page.evaluate(() => {
      window.__deskFailWrites = true;
    });
    await page.getByRole('button', { name: 'Save term' }).click();

    // Must NOT announce "Saved" and must NOT display "SL" as a confirmed card.
    await expect(page.locator('[data-si-notice]')).toHaveCount(0);
    await expect(page.locator('[data-si-term="sl"]')).toHaveCount(0);
    await expect(page.locator('[data-si-blocked-reason]')).toContainText(
      'Editing the Syntactic Index is off until saving works again.',
    );
    // Editable draft values survive and mutating controls stay disabled.
    await expect(page.getByLabel('Term', { exact: true })).toHaveValue('SL');
    await expect(page.getByLabel('Definition', { exact: true })).toHaveValue('Stage Left.');
    await expect(page.getByRole('button', { name: 'Save term' })).toBeDisabled();

    // Reading, searching, and Copy Markdown stay available while blocked.
    await page.getByLabel('Search terms or definitions').fill('Q2Q');
    await expect(page.locator('[data-si-term="q2q"]')).toBeVisible();
    await page.getByLabel('Search terms or definitions').fill('');
    await page.locator('[data-si-markdown-preview] summary').click();
    await expect(page.getByRole('button', { name: 'Copy Markdown' })).toBeEnabled();

    // F3: Switch to Chosen memories and back while failed — form still keeps "SL" / "Stage Left."!
    await page.getByRole('tab', { name: 'Chosen memories' }).click();
    await page.getByRole('tab', { name: 'Syntactic Index' }).click();
    await expect(page.getByLabel('Term', { exact: true })).toHaveValue('SL');
    await expect(page.getByLabel('Definition', { exact: true })).toHaveValue('Stage Left.');

    // F3: Clear storage failure and press Retry save — recovers cleanly, commits "SL", clears error and form!
    await page.evaluate(() => {
      window.__deskFailWrites = false;
    });
    await page.getByRole('button', { name: 'Retry save' }).click();
    await expect(page.locator('.save-status')).toContainText('saved');
    await expect(page.locator('[data-si-blocked-reason]')).toHaveCount(0);
    await expect(page.locator('[data-si-error]')).toHaveCount(0);
    await expect(page.locator('[data-si-term="sl"]')).toBeVisible();
    await expect(page.getByLabel('Term', { exact: true })).toHaveValue('');

    verify();
  } finally {
    await context.close();
  }
});

test('F6: crossing 1 MiB workspace size limit keeps safe pasted text editable even after removing another term', async () => {
  const { context, page, verify } = await isolatedPage();
  try {
    await openSyntacticIndex(page);
    await page.getByRole('button', { name: 'Load sample glossary' }).click();
    await expect(page.locator('[data-si-term="q2q"]')).toBeVisible();
    await expect(page.locator('.save-status')).toContainText('saved');

    // Seed the workspace strictly under 1 MiB so typing a 900-char definition crosses 1 MiB.
    const existing = await readNativeRecord(page);
    const goalId = existing.goals[0].id;
    const filler = 'n'.repeat(50_000);
    for (let i = 0; i < 20; i += 1) {
      existing.notes.push({
        id: `44444444-4444-4444-8444-${String(i + 1).padStart(12, '0')}`,
        goalId,
        body: filler,
        createdAt: existing.updatedAt,
      });
    }
    const baseBytes = Buffer.byteLength(JSON.stringify(existing), 'utf8');
    const padLen = 1_048_576 - baseBytes - 850;
    assert.ok(padLen > 0);
    existing.notes.push({
      id: '44444444-4444-4444-8444-000000000099',
      goalId,
      body: 'p'.repeat(padLen),
      createdAt: existing.updatedAt,
    });
    const seededRaw = JSON.stringify(existing);
    assert.ok(Buffer.byteLength(seededRaw, 'utf8') < 1_048_576);
    await writeNativeRecordRaw(page, WORKSPACE_DATABASE_NAME, seededRaw, { notify: false });

    await page.reload({ waitUntil: 'networkidle' });
    await page.getByRole('button', { name: 'CONTINUITY' }).click();
    await page.getByRole('tab', { name: 'Syntactic Index' }).click();

    const longSafeDef = 'Safe theater definition text. '.repeat(32).trim();
    await page.getByLabel('Term', { exact: true }).fill('LX');
    await page.getByLabel('Definition', { exact: true }).fill(longSafeDef);

    await expect(page.locator('[data-si-error]')).toContainText(
      'This workspace is at its size limit, so that glossary change was not saved.',
    );
    // Clicking Save term after a size refusal must NOT arm pendingSubmit or erase the draft on later removal (F6).
    await page.getByRole('button', { name: 'Save term' }).click();
    await expect(page.locator('[data-si-error]')).toContainText(
      'This workspace is at its size limit, so that glossary change was not saved.',
    );
    // Switching to Chosen memories keeps data-preview-refresh-hold active for the unsaved local draft (F6).
    await page.getByRole('tab', { name: 'Chosen memories' }).click();
    await expect(page.locator('[data-preview-refresh-hold]')).toHaveCount(1);
    await page.getByRole('tab', { name: 'Syntactic Index' }).click();

    // Safe pasted text stays editable in the form even after removing another term (F6).
    await expect(page.getByLabel('Definition', { exact: true })).toHaveValue(longSafeDef);
    await page.locator('[data-si-term="sr"]').getByRole('button', { name: 'Remove' }).click();
    await expect(page.locator('[data-si-term="sr"]')).toHaveCount(0);
    await expect(page.getByLabel('Definition', { exact: true })).toHaveValue(longSafeDef);

    verify();
  } finally {
    await context.close();
  }
});

test('Round 4 regressions (F1-F5): case-folded secret refusal, Activity gating, Tune refresh hold & Retry recovery, and Discard draft refusal', async () => {
  const { context, page, verify } = await isolatedPage();
  try {
    await installNativeWriteFailure(context);
    await openSyntacticIndex(page);
    await page.getByRole('button', { name: 'Load sample glossary' }).click();
    await expect(page.locator('[data-si-term="sr"]')).toBeVisible();
    await expect(page.locator('.save-status')).toContainText('saved');

    // F1: typing SK-STAGECUES (normalizes to sk-stagecues) is refused before state and never blocks subsequent saves.
    await page.getByLabel('Term', { exact: true }).fill('SK-STAGECUES');
    await expect(page.locator('[data-si-error]')).toContainText(
      'That text looks like a password, token, or private key, so it was not saved.',
    );
    await expect(page.getByLabel('Term', { exact: true })).toHaveValue('');

    // F2: failed capture hides its "Saved Syntactic Index term ..." entry in Activity until Retry confirms it.
    await page.getByLabel('Term', { exact: true }).fill('Stage Cue');
    await page.getByLabel('Definition', { exact: true }).fill('Cue called from prompt desk.');
    await expect(page.locator('.save-status')).toContainText('saved');
    await page.evaluate(() => {
      window.__deskFailWrites = true;
    });
    await page.getByRole('button', { name: 'Save term' }).click();
    await expect(page.locator('[data-si-term="stage cue"]')).toHaveCount(0);

    // Open ungrouped Activity in Navigator Details rail — failed capture must NOT appear there.
    await page.getByRole('button', { name: 'NEXUS' }).click();
    await page.getByRole('button', { name: 'Ungrouped sessions', exact: true }).click();
    const detailsToggle = page.getByRole('button', { name: 'Show session details' });
    if (await detailsToggle.isVisible()) await detailsToggle.click();
    const activitySummary = page.locator('.session-activity summary');
    await activitySummary.click();
    await expect(page.locator('.session-activity')).not.toContainText('Saved Syntactic Index term "Stage Cue".');

    // Retry save confirms it — now Activity shows the entry!
    await page.evaluate(() => {
      window.__deskFailWrites = false;
    });
    await page.getByRole('button', { name: 'Retry save' }).click();
    await expect(page.locator('.save-status')).toContainText('saved');
    await expect(page.locator('.session-activity')).toContainText('Saved Syntactic Index term "Stage Cue".');

    // Return to Syntactic Index for F3 & F4: open Tune with empty Add form, edit definition, blur & switch tabs -> refresh hold stays mounted.
    await page.getByRole('button', { name: 'CONTINUITY' }).click();
    await page.getByRole('tab', { name: 'Syntactic Index' }).click();
    const srCard = page.locator('[data-si-term="sr"]');
    await srCard.getByRole('button', { name: 'Tune' }).click();
    const tuneDef = srCard.getByLabel('Definition', { exact: true });
    await tuneDef.fill('Stage Right updated definition.');
    await tuneDef.blur();
    await expect(page.locator('[data-preview-refresh-hold]').first()).toBeVisible();
    await page.getByRole('tab', { name: 'Chosen memories' }).click();
    await expect(page.locator('[data-preview-refresh-hold]')).toHaveCount(1);
    await page.getByRole('tab', { name: 'Syntactic Index' }).click();

    // F4: trigger an Add-form duplicate error while Tune is open, then fail Tune save & Retry save ->
    // closes Tune, clears Tune storage error, renders the "Updated" notice independently of the Add error,
    // and re-opening Tune saves cleanly with no revision conflict.
    const addForm = page.locator('.si-add-form');
    await addForm.getByLabel('Term', { exact: true }).fill('SR');
    await addForm.getByLabel('Definition', { exact: true }).fill('Duplicate stage right.');
    await addForm.getByRole('button', { name: 'Save term' }).click();
    await expect(page.locator('[data-si-error]')).toContainText('already in your Syntactic Index');
    await page.evaluate(() => {
      window.__deskFailWrites = true;
    });
    await srCard.getByRole('button', { name: 'Save changes' }).click();
    await expect(srCard.locator('[data-si-tune-error]')).toBeVisible();
    await page.evaluate(() => {
      window.__deskFailWrites = false;
    });
    await page.getByRole('button', { name: 'Retry save' }).click();
    await expect(page.locator('.save-status')).toContainText('saved');
    await expect(srCard.locator('[data-si-tune-form]')).toHaveCount(0);
    await expect(page.locator('[data-si-notice]')).toContainText('Updated "SR" in Syntactic Index.');
    await expect(srCard).toContainText('Stage Right updated definition.');
    await srCard.getByRole('button', { name: 'Tune' }).click();
    await srCard.getByLabel('Definition', { exact: true }).fill('Stage Right second edit.');
    await srCard.getByRole('button', { name: 'Save changes' }).click();
    await expect(srCard.locator('[data-si-tune-form]')).toHaveCount(0);
    await expect(srCard).toContainText('Stage Right second edit.');

    // F5: on a >1 MiB workspace with a saved glossary draft, Discard draft keeps draft visible & shows error when Desk refuses discard.
    await page.getByLabel('Term', { exact: true }).fill('LX');
    await page.getByLabel('Definition', { exact: true }).fill('Lighting cue.');
    await expect(page.locator('.save-status')).toContainText('saved');
    const oversized = await readNativeRecord(page);
    const firstSessionId = oversized.sessions[0].id;
    oversized.drafts[firstSessionId] = 'z'.repeat(1_050_000);
    await writeNativeRecordRaw(page, WORKSPACE_DATABASE_NAME, JSON.stringify(oversized), { notify: false });
    await page.reload({ waitUntil: 'networkidle' });
    await page.getByRole('button', { name: 'CONTINUITY' }).click();
    await page.getByRole('tab', { name: 'Syntactic Index' }).click();
    await expect(page.getByLabel('Term', { exact: true })).toHaveValue('LX');
    await page.getByRole('button', { name: 'Discard draft' }).click();
    await expect(page.locator('[data-si-error]')).toContainText(
      'This workspace is at its size limit, so that glossary change was not saved.',
    );
    await expect(page.getByLabel('Term', { exact: true })).toHaveValue('LX');
    await expect(page.getByLabel('Definition', { exact: true })).toHaveValue('Lighting cue.');

    verify();
  } finally {
    await context.close();
  }
});
