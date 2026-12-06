import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { existsSync } from 'node:fs';
import { createServer } from 'node:net';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { after, before, test } from 'node:test';
import { chromium, expect } from '@playwright/test';
import { returningTab } from './browser-persistence.mjs';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '../..');
let server; let browser; let origin; let output = '';
const pause = (milliseconds) => new Promise((done) => setTimeout(done, milliseconds));
async function cleanup() {
  try { await browser?.close(); } finally {
    browser = undefined;
    if (server) {
      const running = server.exitCode === null && server.signalCode === null;
      const exited = running ? once(server, 'exit') : Promise.resolve();
      try { process.kill(-server.pid, 'SIGTERM'); } catch { if (running) server.kill('SIGTERM'); }
      if (!await Promise.race([exited.then(() => true), pause(2_000).then(() => false)])) {
        try { process.kill(-server.pid, 'SIGKILL'); } catch { server.kill('SIGKILL'); }
        await exited;
      }
    }
    server = undefined;
  }
}
before(async () => {
  try {
    const probe = createServer(); probe.listen(0, '127.0.0.1'); await once(probe, 'listening');
    const port = probe.address().port;
    await new Promise((done, reject) => probe.close((error) => error ? reject(error) : done()));
    origin = `http://127.0.0.1:${port}`;
    server = spawn('npm', ['run', 'dev', '--', '--host', '127.0.0.1', '--port', String(port), '--strictPort'], { cwd: root, env: process.env, detached: true, stdio: ['ignore', 'pipe', 'pipe'] });
    for (const stream of [server.stdout, server.stderr]) stream.on('data', (part) => { output = (output + part).slice(-8_000); });
    let available = false;
    for (let attempt = 0; attempt < 120; attempt += 1) {
      if (server.exitCode !== null) throw new Error(`Preview exited: ${output}`);
      try { if ((await fetch(origin)).ok) { available = true; break; } } catch { /* startup */ }
      await pause(100);
    }
    assert.ok(available, `Preview did not become ready: ${output}`);
    const executablePath = process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE || ['/usr/bin/chromium', '/usr/bin/chromium-browser'].find(existsSync);
    browser = await chromium.launch({ ...(executablePath ? { executablePath } : {}), headless: true });
  } catch (error) { await cleanup(); throw error; }
}, { timeout: 25_000 });
after(cleanup);

async function isolatedPage(options = {}) {
  const context = await browser.newContext({ viewport: { width: 1440, height: 1000 }, ...options }); await returningTab(context);
  const outside = []; const privateApi = []; const errors = [];
  await context.route('**/*', (route) => {
    const url = new URL(route.request().url());
    if (url.origin !== origin) { outside.push(url.href); return route.abort(); }
    if (url.pathname.startsWith('/api/')) privateApi.push(url.pathname);
    return route.continue();
  });
  const page = await context.newPage();
  page.on('pageerror', (error) => errors.push(error.message));
  page.on('console', (message) => { if (message.type() === 'error') errors.push(message.text()); });
  return { context, page, verify: () => {
    assert.deepEqual(outside, [], 'FIRST RUN requested another origin.');
    assert.deepEqual(privateApi, [], 'FIRST RUN requested a private or legacy API.');
    assert.deepEqual(errors, [], 'FIRST RUN reported browser errors.');
  } };
}
async function openSetup(page) {
  await page.goto(origin);
  await expect(page.getByRole('status').filter({ hasText: 'Sample workspace saved in this browser' })).toBeVisible();
  await page.getByRole('button', { name: 'DATA', exact: true }).click();
  await page.getByRole('button', { name: 'View setup' }).click();
  await expect(page.getByRole('heading', { name: 'Your AI tools and this Mac' })).toBeVisible();
}

test('FIRST RUN walks setup check, questions, sharing and the first room on the sample engine', async () => {
  const { context, page, verify } = await isolatedPage();
  try {
    await openSetup(page);
    await expect(page.getByRole('note')).toHaveText('Sample run: invented answers. Nothing is saved and no AI is asked.');
    const tools = page.getByRole('list', { name: 'AI tools' });
    await expect(tools.getByText('Sign-in has expired')).toBeVisible();
    await expect(tools.getByText('claude auth login', { exact: true })).toBeVisible();
    await expect(tools.getByText('Set up with an API key')).toBeVisible();
    await expect(tools.getByText('Not installed')).toBeVisible();
    await page.getByRole('button', { name: 'Check again' }).click();
    await expect(tools.getByText('claude auth login', { exact: true })).toHaveCount(0);
    await expect(tools.getByText('Signed in with your account (sample 1.0)')).toBeVisible();
    await page.getByRole('button', { name: 'Continue' }).click();

    await expect(page.getByText('Question 1 of 4')).toBeVisible();
    await page.getByRole('textbox', { name: /Sample question 1/ }).fill('Invented Sam, short and to the point');
    // Typed and not sent: closing the Desk asks first.
    assert.equal(await page.evaluate(() => !window.dispatchEvent(new Event('beforeunload', { cancelable: true }))), true);
    await page.getByRole('button', { name: 'Answer', exact: true }).click();
    await expect(page.getByText('Should I remember this? (1 of 1)')).toBeVisible();
    await page.getByRole('button', { name: 'Edit', exact: true }).click();
    await page.getByRole('textbox', { name: 'Your wording' }).fill('Your name is Invented Sam.');
    await page.getByRole('button', { name: 'Save my wording' }).click();

    await expect(page.getByText('Question 2 of 4')).toBeVisible();
    await page.getByRole('button', { name: 'Skip', exact: true }).click();
    await expect(page.getByText('Question 3 of 4')).toBeVisible();
    await page.getByRole('textbox', { name: /Sample question 3/ }).fill('Invented weekly planning');
    await page.getByRole('button', { name: 'Answer', exact: true }).click();
    await page.getByRole('button', { name: 'Drop', exact: true }).click();
    await expect(page.getByText('Question 4 of 4')).toBeVisible();
    await page.getByRole('button', { name: 'Stop', exact: true }).click();
    await expect(page.getByText(/Agents give better help when they know a bit about you/)).toBeVisible();
    await page.getByRole('button', { name: 'Continue' }).click();

    await expect(page.getByRole('heading', { name: 'One last question' })).toBeVisible();
    await expect(page.getByText('Your name is Invented Sam.', { exact: true })).toBeVisible();
    await page.getByRole('button', { name: 'Yes', exact: true }).click();

    await expect(page.getByRole('heading', { name: 'Your first room' })).toBeVisible();
    // Before anything is sent: where it goes, and which account may be charged.
    // On the sample engine the line says nothing leaves the page; the real line is checked in first-run.test.ts.
    await expect(page.getByText('Sample run: what you type stays on this page. Nothing is saved and no AI is asked.')).toBeVisible();
    await page.getByRole('textbox', { name: 'Your question' }).fill('How should I plan my week?');
    await page.getByRole('button', { name: 'Ask the room' }).click();
    const answers = page.getByLabel('Answers');
    await expect(answers.getByRole('heading', { name: 'Sample practical one' })).toBeVisible();
    await expect(answers.getByText(/Using the 1 fact you shared/)).toBeVisible();
    await expect(answers.getByRole('heading', { name: 'Sample friendly challenger' })).toBeVisible();
    await expect(answers.getByText('You asked: “How should I plan my week?”. The agents were given 1 fact you have shared.')).toBeVisible();
    await page.getByRole('button', { name: 'Finish setup' }).click();
    await expect(page.getByRole('heading', { name: "You're set up" })).toBeVisible();
    await page.getByRole('button', { name: 'Go to Nexus' }).click();

    // A later question is due now that the first questions are done.
    const card = page.getByRole('complementary', { name: 'One quick question, if you have a moment' });
    await expect(card).toBeVisible();
    // On the sample engine the card says so, and warns of no charge that can't happen.
    await expect(card.getByText('Sample run: what you type stays on this page. Nothing is saved and no AI is asked.')).toBeVisible();
    await card.getByRole('button', { name: 'Stop asking' }).click();
    await expect(page.getByText(/no more questions/)).toBeVisible();
    await page.getByRole('button', { name: 'Close', exact: true }).click();
    verify();
  } finally { await context.close(); }
});

test('FIRST RUN later questions can be turned off and on in Help and application options', async () => {
  const { context, page, verify } = await isolatedPage();
  try {
    await openSetup(page);
    await page.getByRole('button', { name: 'Continue' }).click();
    await page.getByRole('button', { name: 'Stop', exact: true }).click();
    await page.getByRole('button', { name: 'Continue' }).click();
    await page.getByRole('button', { name: 'Not now' }).click();
    await page.getByRole('button', { name: 'Go to Nexus' }).click();
    const card = page.getByRole('complementary', { name: 'One quick question, if you have a moment' });
    await expect(card).toBeVisible();
    await card.getByRole('button', { name: 'Skip', exact: true }).click();
    await expect(page.getByText("Skipped. I won't ask that one again.")).toBeVisible();
    await page.getByRole('button', { name: 'User options', exact: true }).click();
    await page.getByRole('dialog', { name: 'User options', exact: true }).getByRole('button', { name: 'Help', exact: true }).click();
    const help = page.getByRole('dialog', { name: 'Help and application options', exact: true });
    const toggle = help.getByRole('checkbox', { name: /Ask me a question now and then/ });
    await expect(toggle).toBeChecked();
    await toggle.uncheck();
    await expect(toggle).not.toBeChecked();
    await toggle.check();
    await expect(toggle).toBeChecked();
    verify();
  } finally { await context.close(); }
});

test('FIRST RUN still asks the sharing question about a fact kept before Setup was left', async () => {
  const { context, page, verify } = await isolatedPage();
  try {
    await openSetup(page);
    await page.getByRole('button', { name: 'Continue' }).click();
    await page.getByRole('textbox', { name: /Sample question 1/ }).fill('Invented Sam');
    await page.getByRole('button', { name: 'Answer', exact: true }).click();
    await page.getByRole('button', { name: 'Keep', exact: true }).click();
    await expect(page.getByText('Question 2 of 4')).toBeVisible();
    // Leave Setup midway and come back: it starts at the setup check again.
    await page.getByRole('button', { name: 'DATA', exact: true }).click();
    await page.getByRole('button', { name: 'View setup' }).click();
    await expect(page.getByRole('heading', { name: 'Your AI tools and this Mac' })).toBeVisible();
    await page.getByRole('button', { name: 'Continue' }).click();
    await expect(page.getByText('Question 2 of 4')).toBeVisible();
    await page.getByRole('button', { name: 'Stop', exact: true }).click();
    await page.getByRole('button', { name: 'Continue' }).click();
    await expect(page.getByRole('heading', { name: 'One last question' })).toBeVisible();
    await expect(page.getByText('In your words: Invented Sam', { exact: true })).toBeVisible();
    await page.getByRole('button', { name: 'No', exact: true }).click();
    await expect(page.getByText('Ask anything. Two AI agents will talk it over.', { exact: true })).toBeVisible();
    verify();
  } finally { await context.close(); }
});
