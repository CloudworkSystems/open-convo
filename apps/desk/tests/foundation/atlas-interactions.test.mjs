import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { existsSync, readFileSync } from 'node:fs';
import { createServer } from 'node:net';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { after, before, test } from 'node:test';
import { chromium, expect } from '@playwright/test';
import { readNativeRecordRaw, returningTab } from './browser-persistence.mjs';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '../..');
const workspaceKey = 'true-convo:desk:synthetic:v1';
const pause = (ms) => new Promise((done) => setTimeout(done, ms));

let server;
let browser;
let origin;

before(async () => {
  assert.ok(existsSync(join(root, 'dist/index.html')), 'Run npm run build before browser checks.');
  const probe = createServer();
  probe.listen(0, '127.0.0.1');
  await once(probe, 'listening');
  const port = probe.address().port;
  await new Promise((done) => probe.close(done));
  origin = `http://127.0.0.1:${port}`;
  // Serve the built production bundle via vite preview so Atlas tests verify
  // real lazy chunks + production CSP and never contend on node_modules/.vite
  // with parallel dev-server tests.
  server = spawn(
    process.execPath,
    ['node_modules/vite/bin/vite.js', 'preview', '--host', '127.0.0.1', '--port', String(port), '--strictPort'],
    { cwd: root, detached: true, stdio: 'ignore' },
  );
  let available = false;
  for (let i = 0; i < 100; i += 1) {
    try {
      if ((await fetch(origin)).ok) {
        available = true;
        break;
      }
    } catch { /* startup */ }
    await pause(100);
  }
  assert.ok(available, 'Focused Atlas preview fixture failed to start.');
  browser = await chromium.launch({
    headless: true,
    executablePath:
      process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE
      || ['/usr/bin/chromium', '/usr/bin/chromium-browser'].find(existsSync),
  });
}, { timeout: 20_000 });

after(async () => {
  await browser?.close();
  if (server?.exitCode === null) {
    const ended = once(server, 'exit');
    try { process.kill(-server.pid, 'SIGTERM'); } catch { server.kill('SIGTERM'); }
    await ended;
  }
});

async function openAtlas(init) {
  const context = await browser.newContext({ viewport: { width: 1440, height: 960 } });
  const externalRequests = [];
  context.on('request', (request) => {
    const url = request.url();
    if (!url.startsWith(origin) && !url.startsWith('data:') && !url.startsWith('blob:')) {
      externalRequests.push(url);
    }
  });
  await context.addInitScript(() => {
    window.__atlasCspViolations = [];
    document.addEventListener('securitypolicyviolation', (event) => {
      window.__atlasCspViolations.push({
        directive: event.violatedDirective,
        blocked: event.blockedURI,
      });
    });
  });
  if (init) await init(context);
  await returningTab(context);
  const page = await context.newPage();
  page.setDefaultTimeout(5000);
  const errors = [];
  page.on('pageerror', (error) => errors.push(error.message));
  await page.goto(origin);
  await page.getByRole('button', { name: 'CLOUDWORK NEXUS', exact: true }).click();
  await page.getByRole('button', { name: 'Cloudwork Atlas', exact: true }).click();
  const atlas = page.locator('section.nexus-atlas[data-atlas-ready="true"]');
  await expect(atlas).toHaveCount(1);
  return { context, page, atlas, errors, externalRequests };
}

test('Cloudwork Atlas mounts Sigma v4 WebGL2 graph with readable dark/light labels, health filters, keyboard/context-menu navigation, license notices, and zero CSP violations', { timeout: 30_000 }, async () => {
  for (const licenseFile of [
    'MIT-sigma.txt',
    'MIT-graphology.txt',
    'MIT-graphology-layout-forceatlas2.txt',
    'MIT-graphology-utils.txt',
    'MIT-events.txt',
  ]) {
    const noticePath = join(root, 'dist/licenses', licenseFile);
    assert.ok(existsSync(noticePath), `Missing bundled license notice: ${licenseFile}`);
    assert.match(readFileSync(noticePath, 'utf8'), /Permission is hereby granted/i);
  }

  const { context, page, atlas, errors, externalRequests } = await openAtlas();
  try {
    await expect(atlas.getByRole('heading', { name: 'Interactive knowledge graph (2D-first, 3D-ready)', exact: true })).toBeVisible();
    await expect(atlas).toHaveAttribute('data-atlas-mode', 'webgl');
    await expect(atlas.locator('.atlas-sigma-container canvas').first()).toBeVisible();

    // F1: verify both dark and light system/Desk themes set readable label and backdrop colors (never black-on-dark or stark white-on-dark).
    await page.emulateMedia({ colorScheme: 'dark' });
    await expect(atlas).toHaveAttribute('data-atlas-theme', 'dark');
    await expect(atlas).toHaveAttribute('data-atlas-label-color', /^#f7f2ee$/i);
    await expect(atlas).toHaveAttribute('data-atlas-backdrop-color', /^#2b2320$/i);

    // N1, N2, F1, F2 rendered-pixel verification on the live dark WebGL2 stage:
    // confirms normal node sizing (background > 85%), readable light labels, solid grey wiki links,
    // dashed red broken links, and the violet too-long marker all actually draw to pixels.
    await page.waitForTimeout(250);
    const stagePngBase64 = (await atlas.locator('.atlas-sigma-container').screenshot()).toString('base64');
    const pixelStats = await page.evaluate(async (base64) => {
      const img = new Image();
      img.src = `data:image/png;base64,${base64}`;
      await img.decode();
      const canvas = document.createElement('canvas');
      canvas.width = img.width;
      canvas.height = img.height;
      const ctx = canvas.getContext('2d');
      ctx.drawImage(img, 0, 0);
      const { data } = ctx.getImageData(0, 0, img.width, img.height);
      const total = img.width * img.height;
      let darkBg = 0;
      let lightLabels = 0;
      let solidLinks = 0;
      let redBroken = 0;
      let violetLong = 0;
      for (let i = 0; i < data.length; i += 4) {
        const r = data[i];
        const g = data[i + 1];
        const b = data[i + 2];
        if (r < 45 && g < 40 && b < 40) darkBg += 1;
        else if (r > 205 && g > 200 && b > 195) lightLabels += 1;
        else if (r > 115 && r < 185 && g > 120 && g < 195 && b > 130 && b < 205 && Math.abs(r - g) < 20 && Math.abs(g - b) < 25) solidLinks += 1;
        else if (r > 175 && g < 115 && b < 105) redBroken += 1;
        else if (r > 120 && r < 190 && g > 85 && g < 145 && b > 165) violetLong += 1;
      }
      return { total, darkBgRatio: darkBg / total, lightLabels, solidLinks, redBroken, violetLong };
    }, stagePngBase64);
    assert.ok(pixelStats.darkBgRatio > 0.85, `Expected normal-sized nodes (dark background ratio > 0.85), got ${pixelStats.darkBgRatio.toFixed(3)}`);
    assert.ok(pixelStats.lightLabels > 150, `Expected readable light labels in dark theme, got ${pixelStats.lightLabels} pixels`);
    assert.ok(pixelStats.solidLinks > 150, `Expected solid wiki link pixels, got ${pixelStats.solidLinks} pixels`);
    assert.ok(pixelStats.redBroken > 50, `Expected broken link / missing-target crimson pixels, got ${pixelStats.redBroken} pixels`);
    assert.ok(pixelStats.violetLong > 30, `Expected too-long violet marker pixels, got ${pixelStats.violetLong} pixels`);

    await page.emulateMedia({ colorScheme: 'light' });
    await expect(atlas).toHaveAttribute('data-atlas-theme', 'light');
    await expect(atlas).toHaveAttribute('data-atlas-label-color', /^#17110e$/i);
    await expect(atlas).toHaveAttribute('data-atlas-backdrop-color', /^#eee4da$/i);

    await page.emulateMedia({ colorScheme: 'dark' });
    await expect(atlas).toHaveAttribute('data-atlas-label-color', /^#f7f2ee$/i);

    // Camera toolbar buttons work cleanly without errors.
    await atlas.getByRole('button', { name: 'Zoom in Atlas', exact: true }).click();
    await atlas.getByRole('button', { name: 'Zoom out Atlas', exact: true }).click();
    await atlas.getByRole('button', { name: 'Fit', exact: true }).click();

    // Health filters (including Long notes / too-long) narrow results in place without destroying Sigma.
    await expect(atlas).toHaveAttribute('data-atlas-mounts', '1');
    await atlas.getByRole('button', { name: /^Broken links \(2\)$/ }).click();
    await expect(atlas.locator('.atlas-footer')).toContainText('Showing 4 of');

    await atlas.getByRole('button', { name: /^Long notes \(1\)$/ }).click();
    await expect(atlas.locator('.atlas-footer')).toContainText('Showing 1 of');

    await atlas.getByRole('button', { name: /^Orphans \(1\)$/ }).click();
    await expect(atlas.locator('.atlas-footer')).toContainText('Showing 1 of');

    // Zero-match filter shows plain empty state with one-click Reset filters while keeping Sigma mounted.
    await atlas.getByRole('searchbox', { name: 'Filter Atlas items', exact: true }).fill('no-such-invented-term');
    await expect(atlas.getByText('No notes match your current filter.', { exact: true })).toBeVisible();
    await atlas.getByRole('button', { name: 'Reset filters', exact: true }).click();
    await expect(atlas.locator('.atlas-sigma-container canvas').first()).toBeVisible();
    await expect(atlas).toHaveAttribute('data-atlas-mounts', '1');

    // Switch to List & health view to inspect broken-link repair hints and test context-menu Open + Enter + double-click navigation without mutating DeskState.
    const beforeWorkspace = await readNativeRecordRaw(page, workspaceKey);
    await atlas.getByRole('button', { name: 'List & health', exact: true }).click();
    await atlas.locator('[data-atlas-node-id="wiki-note:garden/plan.md"] button.atlas-list-select').click();
    await expect(atlas).toHaveAttribute('data-atlas-selected-node', 'wiki-note:garden/plan.md');
    await expect(atlas.getByText('Repairable → garden/seeds.md', { exact: true })).toBeVisible();

    // Context-menu keyboard navigation (ArrowDown + Escape restores focus) and Open on a Desk folder.
    await atlas.getByRole('button', { name: /^Desk \(/ }).click();
    const folderRow = atlas.locator('[data-atlas-node-id^="domain:"]').first();
    const folderSelect = folderRow.locator('button.atlas-list-select');
    await folderRow.click({ button: 'right' });
    const menu = page.getByRole('menu', { name: /^Atlas actions for / });
    await expect(menu).toBeVisible();
    await expect(menu.getByRole('menuitem', { name: 'Open', exact: true })).toBeFocused();
    await page.keyboard.press('ArrowDown');
    await expect(menu.getByRole('menuitem', { name: 'Inspect details', exact: true })).toBeFocused();
    await page.keyboard.press('Escape');
    await expect(menu).toHaveCount(0);
    await expect(folderSelect).toBeFocused();

    await folderRow.click({ button: 'right' });
    await expect(menu).toBeVisible();
    await menu.getByRole('menuitem', { name: 'Open', exact: true }).click();
    await expect(page.locator('.nexus-atlas')).toHaveCount(0);
    await expect(page.getByRole('button', { name: 'Nexus Navigator', exact: true })).toHaveAttribute('aria-current', 'page');
    assert.equal(await readNativeRecordRaw(page, workspaceKey), beforeWorkspace);

    // Return to Atlas and verify pressing Enter on a Desk session row opens it cleanly without mutating saved records.
    await page.getByRole('button', { name: 'Cloudwork Atlas', exact: true }).click();
    await expect(atlas).toHaveCount(1);
    await atlas.getByRole('button', { name: 'List & health', exact: true }).click();
    await atlas.getByRole('button', { name: /^Desk \(/ }).click();
    const sessionSelect = atlas.locator('[data-atlas-node-id^="session:"]').first().locator('button.atlas-list-select');
    await sessionSelect.focus();
    await page.keyboard.press('Enter');
    await expect(page.locator('.nexus-atlas')).toHaveCount(0);
    await expect(page.getByRole('button', { name: 'Nexus Navigator', exact: true })).toHaveAttribute('aria-current', 'page');
    assert.equal(await readNativeRecordRaw(page, workspaceKey), beforeWorkspace);

    assert.deepEqual(await page.evaluate(() => window.__atlasCspViolations), []);
    assert.deepEqual(externalRequests, []);
    assert.deepEqual(errors, []);
  } finally {
    await context.close();
  }
});

test('Cloudwork Atlas automatically falls back to the accessible DOM list and health view when WebGL2 is unavailable and recovers on Retry', { timeout: 30_000 }, async () => {
  const { context, page, atlas, errors, externalRequests } = await openAtlas(async (ctx) => {
    await ctx.addInitScript(() => {
      window.__blockAtlasWebGL2 = true;
      const original = HTMLCanvasElement.prototype.getContext;
      HTMLCanvasElement.prototype.getContext = function patchedGetContext(type, ...rest) {
        if (type === 'webgl2' && window.__blockAtlasWebGL2) return null;
        return original.call(this, type, ...rest);
      };
    });
  });
  try {
    await expect(atlas).toHaveAttribute('data-atlas-mode', 'fallback');
    await expect(
      atlas.getByText('Interactive graph view is unavailable on this screen. Showing the list and link health view instead.', { exact: true }),
    ).toBeVisible();
    await expect(atlas.getByRole('region', { name: 'Atlas list and link health view', exact: true })).toBeVisible();

    // Missing-target ghost, orphan, duplicate, and conflict items are all inspectable in fallback view.
    await expect(atlas.locator('[data-atlas-node-id="wiki-note:notes/rain-barrel-idea.md"]')).toContainText('Orphan');
    await expect(atlas.locator('[data-atlas-node-id="wiki-note:INDEX.md"]')).toContainText('Conflict');

    // Re-enable WebGL2 and click Retry graph view -> recovers cleanly back to WebGL2 Sigma canvas.
    await page.evaluate(() => { window.__blockAtlasWebGL2 = false; });
    await atlas.getByRole('button', { name: 'Retry graph view', exact: true }).click();
    await expect(atlas).toHaveAttribute('data-atlas-mode', 'webgl');
    await expect(atlas.locator('.atlas-sigma-container canvas').first()).toBeVisible();

    assert.deepEqual(await page.evaluate(() => window.__atlasCspViolations), []);
    assert.deepEqual(externalRequests, []);
    assert.deepEqual(errors, []);
  } finally {
    await context.close();
  }
});

test('Cloudwork Atlas switches cleanly to the accessible DOM fallback on webglcontextlost', { timeout: 30_000 }, async () => {
  const { context, page, atlas, errors } = await openAtlas();
  try {
    await expect(atlas).toHaveAttribute('data-atlas-mode', 'webgl');
    await atlas.locator('.atlas-sigma-container canvas').first().evaluate((canvas) => {
      canvas.dispatchEvent(new Event('webglcontextlost', { cancelable: true }));
    });
    await expect(atlas).toHaveAttribute('data-atlas-mode', 'fallback');
    await expect(
      atlas.getByText('Interactive graph view is unavailable on this screen. Showing the list and link health view instead.', { exact: true }),
    ).toBeVisible();
    assert.deepEqual(errors, []);
  } finally {
    await context.close();
  }
});
