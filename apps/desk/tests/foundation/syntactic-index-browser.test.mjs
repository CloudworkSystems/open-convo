import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { existsSync } from 'node:fs';
import { createServer } from 'node:net';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { after, before, test } from 'node:test';
import { chromium, expect } from '@playwright/test';
import {
  installNativeWriteFailure,
  readNativeRecordRaw,
  returningTab,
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

test('Continuity Syntactic Index: empty state, sample load, confirm tentative, 550-char add, search, tune/Escape/undo, remove/undo, reload', async () => {
  const { context, page, verify } = await isolatedPage();
  try {
    await openSyntacticIndex(page);
    await expect(page.locator('[data-si-storage-banner]')).toContainText(
      'Glossary entries stay in this workspace and are not sent to any AI model.',
    );
    await expect(page.locator('[data-si-empty]')).toContainText('No terms saved yet.');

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

    // Search miss + Clear search.
    await page.getByLabel('Search terms or definitions').fill('nonexistent-xyz');
    await expect(page.locator('[data-si-no-matches]')).toContainText(
      'No terms match "nonexistent-xyz".',
    );
    await page.getByRole('button', { name: 'Clear search' }).click();
    await expect(page.locator('[data-si-term="asm"]')).toBeVisible();

    // Tune -> Escape discards unsaved edit and restores focus to Tune button.
    const asmCard = page.locator('[data-si-term="asm"]');
    await asmCard.getByRole('button', { name: 'Tune' }).click();
    const tuneDef = asmCard.getByLabel('Definition');
    await tuneDef.fill('Temporary unsaved edit');
    await tuneDef.press('Escape');
    await expect(asmCard.locator('[data-si-tune-form]')).toHaveCount(0);
    await expect(asmCard.locator('[data-si-tune-trigger="asm"]')).toBeFocused();
    await expect(asmCard).toContainText(longDef);

    // Tune -> Save changes -> Undo restores prior definition.
    await asmCard.getByRole('button', { name: 'Tune' }).click();
    await asmCard.getByLabel('Definition').fill('Assistant Stage Manager calling standby cues.');
    await asmCard.getByRole('button', { name: 'Save changes' }).click();
    await expect(page.locator('[data-si-notice]')).toContainText('Updated "ASM"');
    await expect(asmCard).toContainText('Assistant Stage Manager calling standby cues.');
    await asmCard.getByRole('button', { name: 'Undo' }).click();
    await expect(page.locator('[data-si-notice]')).toContainText('Undid last change to "ASM".');
    await expect(asmCard).toContainText(longDef);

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

test('pre-state secret refusal keeps safe draft and excludes rejected secret from saved browser storage', async () => {
  const { context, page, verify } = await isolatedPage();
  try {
    await openSyntacticIndex(page);
    await page.getByLabel('Term', { exact: true }).fill('Q2Q');
    await page.getByLabel('Definition', { exact: true }).fill('Cue-to-Cue technical rehearsal.');
    await expect(page.locator('.save-status')).toContainText('saved');

    // Reload to confirm the safe draft survived.
    await page.reload({ waitUntil: 'networkidle' });
    await page.getByRole('button', { name: 'CONTINUITY' }).click();
    await page.getByRole('tab', { name: 'Syntactic Index' }).click();
    await expect(page.getByLabel('Term', { exact: true })).toHaveValue('Q2Q');
    await expect(page.getByLabel('Definition', { exact: true })).toHaveValue('Cue-to-Cue technical rehearsal.');

    // Attempt to paste a secret-like token into Definition.
    const token = 'sk-1234567890abcdefghijklmnop';
    await page.getByLabel('Definition', { exact: true }).fill(`Token ${token}`);
    await expect(page.locator('[data-si-error]')).toContainText(
      'That text looks like a password, token, or private key, so it was not saved.',
    );
    const errorText = await page.locator('[data-si-error]').textContent();
    assert.equal(errorText?.includes(token), false, 'Error message must not echo secret token.');
    await expect(page.getByLabel('Definition', { exact: true })).toHaveValue('Cue-to-Cue technical rehearsal.');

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

test('storage failure blocks "Saved" confirmation, preserves draft, disables mutations, and keeps Copy Markdown working', async () => {
  const { context, page, verify } = await isolatedPage();
  try {
    await installNativeWriteFailure(context);
    await openSyntacticIndex(page);
    await page.getByRole('button', { name: 'Load sample glossary' }).click();
    await expect(page.locator('[data-si-term="q2q"]')).toBeVisible();
    await expect(page.locator('.save-status')).toContainText('saved');

    // Type an unsaved term, then enable the IndexedDB write failure before clicking Save term.
    await page.getByLabel('Term', { exact: true }).fill('SL');
    await page.getByLabel('Definition', { exact: true }).fill('Stage Left.');
    await expect(page.locator('.save-status')).toContainText('saved');

    await page.evaluate(() => {
      window.__deskFailWrites = true;
    });
    await page.getByRole('button', { name: 'Save term' }).click();

    // Must NOT announce "Saved" and must NOT add "SL" to the saved list.
    await expect(page.locator('[data-si-notice]')).toHaveCount(0);
    await expect(page.locator('[data-si-term="sl"]')).toHaveCount(0);
    await expect(page.locator('[data-si-blocked-reason]')).toContainText(
      'Editing the Syntactic Index is off until saving works again.',
    );
    // Editable draft values survive and mutating controls stay disabled.
    await expect(page.getByLabel('Term', { exact: true })).toHaveValue('SL');
    await expect(page.getByLabel('Definition', { exact: true })).toHaveValue('Stage Left.');
    await expect(page.getByRole('button', { name: 'Save term' })).toBeDisabled();

    // Reading, searching, and Preview/Copy Markdown remain available while save is blocked.
    await page.getByLabel('Search terms or definitions').fill('Q2Q');
    await expect(page.locator('[data-si-term="q2q"]')).toBeVisible();
    await page.locator('[data-si-markdown-preview] summary').click();
    await expect(page.getByRole('button', { name: 'Copy Markdown' })).toBeEnabled();

    verify();
  } finally {
    await context.close();
  }
});
