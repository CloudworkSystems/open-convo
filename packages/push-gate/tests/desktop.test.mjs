import { test } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { tmpdir } from 'node:os';
import { desktopCommand } from '../src/desktop.mjs';
import { main } from '../src/cli.mjs';

const upstream = 'https://github.com/pingdotgg/t3code.git';
const paths = ['apps/web/src/branding.ts', 'apps/web/src/components/Sidebar.tsx', 'apps/web/src/vite-env.d.ts', 'apps/web/vite.config.ts'];
function makeRepo(dir) {
  mkdirSync(dir);
  const git = (...args) => execFileSync('git', ['-c', 'user.name=Example', '-c', 'user.email=example@example.invalid',
    '-c', 'core.hooksPath=/dev/null', '-c', 'commit.gpgsign=false', ...args], {
    cwd: dir, encoding: 'utf8', stdio: 'pipe',
    env: { PATH: process.env.PATH, GIT_CONFIG_NOSYSTEM: '1', GIT_CONFIG_GLOBAL: '/dev/null', GIT_ALLOW_PROTOCOL: '' },
  }).trim();
  git('init', '-q', '-b', 'main');
  const write = (path, data) => {
    mkdirSync(dirname(join(dir, path)), { recursive: true });
    writeFileSync(join(dir, path), data);
  };
  const commit = () => {
    git('add', '-A');
    git('commit', '-qm', 'Example');
    return git('rev-parse', 'HEAD');
  };
  return { git, write, commit };
}

function example(t) {
  const root = mkdtempSync(join(tmpdir(), 'gate-example-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const target = join(root, 'public');
  const source = join(root, 'source');
  const host = makeRepo(target);
  host.write('packages/push-gate/package.json', '{}\n');
  host.write('apps/old.txt', 'preserve\n');
  const base = host.commit();
  host.git('switch', '-qc', 'codex/desktop');
  const app = makeRepo(source);
  app.git('remote', 'add', 'upstream', upstream);
  app.git('remote', 'set-url', '--push', 'upstream', 'DISABLED');
  app.write('LICENSE', 'Example license\n');
  app.write('TRADEMARK.md', 'Example policy\n');
  for (const path of paths) app.write(path, 'before\n');
  const pin = app.commit();
  app.git('tag', 'v0.1.18', pin);
  app.write('overlay/core-connections.json', JSON.stringify({
    upstreamCommit: pin, upstreamTag: 'v0.1.18', upstreamUrl: upstream, permittedCoreTouches: paths.map((path) => ({ path })),
  }) + '\n');
  app.write('overlay/README.md', 'Public channels\n');
  app.write('overlay/.gitignore', '.local/\n');
  app.write('overlay/.local/notes.md', 'Local reports must stay here\n');
  for (const path of paths) app.write(path, 'after\n');
  const revision = app.commit();
  const run = (command, id = revision, mainId = host.git('rev-parse', 'main')) =>
    desktopCommand(command, [source, id, mainId], { target, pin, originalMain: base });
  const acceptFixture = () => {
    host.git('switch', '-q', 'main');
    host.git('merge', '--ff-only', 'codex/desktop');
    host.git('switch', '-q', 'codex/desktop');
  };
  return { target, source, app, host, revision, base, pin, run, acceptFixture };
}

test('prepare stages exactly one desktop folder, preserves the applications, verifies offline and updates forward', (t) => {
  const { target, app, host, revision, run, acceptFixture } = example(t);
  const prepared = run('prepare-desktop');
  assert.equal(prepared.staged, true);
  assert.equal(prepared.tree, app.git('rev-parse', 'HEAD^{tree}'));
  assert.ok(host.git('diff', '--cached', '--name-only').split('\n').every((path) => path.startsWith('desktop/')));
  assert.equal(existsSync(join(target, 'desktop/overlay/.local')), false);
  assert.equal(readFileSync(join(target, 'apps/old.txt'), 'utf8'), 'preserve\n');
  assert.equal(readFileSync(join(target, 'desktop/LICENSE'), 'utf8'), 'Example license\n');
  assert.equal(app.git('status', '--porcelain'), '');
  host.commit();
  assert.deepEqual(run('verify-desktop'), { ...prepared, staged: false });
  acceptFixture();
  assert.equal(run('prepare-desktop').staged, false);
  app.write('overlay/channels/example.mjs', 'export const label = "A";\n');
  const updated = app.commit();
  assert.equal(run('prepare-desktop', updated).staged, true);
  host.commit();
  assert.equal(run('verify-desktop', updated).tree, app.git('rev-parse', 'HEAD^{tree}'));
  acceptFixture();
  app.git('switch', '-q', '--detach', revision);
  assert.throws(() => run('prepare-desktop', revision), /merge-base/);
  assert.equal(host.git('status', '--porcelain'), '');
});

test('wrong base, wrong source, dirty source, enabled upstream push and main are refused', (t) => {
  const { run, app, host, base, revision } = example(t);
  assert.throws(() => run('prepare-desktop', revision, revision), /main revision/);
  assert.throws(() => run('prepare-desktop', base), /exact desktop/);
  app.write('overlay/README.md', 'unsaved\n');
  assert.throws(() => run('prepare-desktop'), /clean copy/);
  app.git('restore', 'overlay/README.md');
  app.git('remote', 'set-url', '--push', 'upstream', upstream);
  assert.throws(() => run('prepare-desktop'), /pushing disabled/);
  host.git('switch', '-q', 'main');
  assert.throws(() => run('prepare-desktop'), /never main/);
  assert.equal(host.git('status', '--porcelain'), '');
});

test('keeps private files, unregistered changes and personal paths out of the public tree', (t) => {
  const { app, host, run } = example(t);
  app.write('overlay/editions/private/test.mjs', 'example\n');
  assert.throws(() => run('prepare-desktop', app.commit()), /unregistered path/);
  app.git('rm', '-q', 'overlay/editions/private/test.mjs');
  app.write('overlay/channels/notes.md', 'Example /Users/invented/draft\n');
  assert.throws(() => run('prepare-desktop', app.commit()), /private/);
  app.git('rm', '-q', 'overlay/channels/notes.md');
  app.write('.github/workflows/extra.yml', 'example\n');
  assert.throws(() => run('prepare-desktop', app.commit()), /unregistered path/);
  assert.equal(host.git('status', '--porcelain'), '');
});

test('preparation and verification accept ordinary task and desk names in source and patch text', (t) => {
  const { app, host, run } = example(t);
  app.write('overlay/channels/list.css', '.task-notification-indicator { display: block; }\n');
  app.write(paths[0], 'export const name = "desk-native-participant-contract";\n');
  const revision = app.commit();
  assert.equal(run('prepare-desktop', revision).staged, true);
  host.commit();
  assert.equal(run('verify-desktop', revision).tree, app.git('rev-parse', 'HEAD^{tree}'));
});

test('a standalone key-like value still stops both commands without printing its contents', (t) => {
  const { app, host, run } = example(t);
  const invented = 'sk-' + 'x'.repeat(18);
  const refused = (error) => /credential-like/.test(error.message) && !error.message.includes(invented);
  const path = 'overlay/channels/example.mjs';
  app.write(path, invented + '\n');
  const revision = app.commit();
  assert.throws(() => run('prepare-desktop', revision), refused);
  assert.equal(host.git('status', '--porcelain'), '');
  app.write(path, 'export const label = "Example";\n');
  const clean = app.commit();
  run('prepare-desktop', clean);
  host.write('desktop/' + path, 'const example = "' + invented + '";\n');
  host.commit();
  assert.throws(() => run('verify-desktop', clean), refused);
});

test('whitespace refusal explains the next check and leaves the public copy untouched', (t) => {
  const { app, host, run } = example(t);
  app.write('overlay/README.md', 'An example with trailing spaces  \n');
  assert.throws(() => run('prepare-desktop', app.commit()), (error) =>
    /whitespace/i.test(error.message) && !error.message.includes('An example'));
  assert.equal(host.git('status', '--porcelain'), '');
});

test('an unrelated public commit, including a reverted change, cannot travel in the review history', (t) => {
  const { host, run } = example(t);
  host.write('apps/old.txt', 'changed\n');
  host.commit();
  host.write('apps/old.txt', 'preserve\n');
  host.commit();
  assert.throws(() => run('prepare-desktop'), /fresh review/);
  assert.throws(() => run('verify-desktop'), /one desktop-only/);
});

test('verification rejects a modified snapshot and preparation cannot silently replace it', (t) => {
  const { host, run, acceptFixture } = example(t);
  run('prepare-desktop');
  host.write('desktop/overlay/README.md', 'wrong content\n');
  host.commit();
  assert.throws(() => run('verify-desktop'), /reconstructed/);
  acceptFixture();
  assert.throws(() => run('prepare-desktop'), /reconstructed/);
  assert.equal(host.git('status', '--porcelain'), '');
});

test('a matching manifest alone cannot substitute for the exact tested desktop revision', (t) => {
  const { host, app, revision, run, target } = example(t);
  run('prepare-desktop');
  app.write('overlay/README.md', 'Different desktop revision\n');
  const other = app.commit();
  const file = 'desktop/source.json';
  host.write(file, readFileSync(join(target, file), 'utf8').replace(revision, other));
  host.commit();
  assert.throws(() => run('verify-desktop', other), /exact local desktop commit/);
});

test('desktop commands cannot ask for a key, contact a service or create queue files', async (t) => {
  const { target } = example(t);
  const fail = () => assert.fail('unexpected external operation');
  const home = join(target, 'unused');
  const errors = [];
  const deps = { env: { PUSH_GATE_HOME: home }, loadSeam: fail, fetchImpl: fail, spawnImpl: fail, err: (line) => errors.push(line) };
  assert.equal(await main(['prepare-desktop', '.'], deps), 2);
  assert.equal(await main(['verify-desktop', '.', 'bad', 'bad'], deps), 1);
  assert.match(errors[1], /40-character/);
  assert.equal(existsSync(home), false);
});
