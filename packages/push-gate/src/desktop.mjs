// Local, offline preparation only. The existing gate still owns every GitHub write.
// This module never loads the sign-in helper, executes source files or opens the queue.
import { execFileSync } from 'node:child_process';
import { mkdtempSync, realpathSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { checkBranch } from './checks.mjs';
import { secretLookalike } from './errors.mjs';

const PIN = '54edf6af83e72fefa86c2977afdd762b9075101c';
const ORIGINAL_MAIN = '7a1b29decb5425dd2f458c7b2b81acb7f8af2ca9';
const UPSTREAM = 'https://github.com/pingdotgg/t3code.git';
const CORE = [
  'apps/web/src/branding.ts',
  'apps/web/src/components/Sidebar.tsx',
  'apps/web/src/vite-env.d.ts',
  'apps/web/vite.config.ts',
];
const SHA = /^[0-9a-f]{40}$/;
const SOURCE = /^overlay\/(?:(?:README\.md|\.gitignore|core-connections\.json)|(?:contracts|editions\/openconvo|runtime|scripts|tests|channels)\/(?:[A-Za-z0-9_-]+\/)*[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*\.(?:mjs|mts|json|css|md|ts|jsx|tsx))$/;
const NOTICES = ['LICENSE', 'TRADEMARK.md'];
const README = [
  '# OpenConvo Desktop',
  '',
  'This is an unofficial fork based on the T3 Code source. It is independent of T3 Tools, Inc., which does not endorse or maintain it.',
  '',
  'This folder contains the free MIT overlay and the small changes to the pinned upstream source. The original applications and their history remain in the rest of this repository. This source snapshot does not install or update any application.',
  '',
  'Read source.json for the exact upstream commit, desktop revision and expected Git tree (the identifier for all source files and their modes). Keep LICENSE and TRADEMARK.md with the source.',
  '',
  'From a separate clean copy of the upstream commit shown in source.json, create a local branch. Set DESKTOP to the absolute path of this folder. Run the following commands in that copy only.',
  '',
  '    git apply --index --unidiff-zero "$DESKTOP/core.patch"',
  '    cp -R "$DESKTOP/overlay" ./overlay',
  '    git add -- overlay',
  '    git write-tree',
  '',
  'Compare the last line to desktopTree in source.json before using the result. See overlay/README.md for checks. Review branding and distribution separately before any release.',
  '',
].join('\n');

export class DesktopError extends Error {}
function requireThat(ok, reason) {
  if (!ok) throw new DesktopError(reason);
}

// Keep Git local, even on a partial clone. Do not inherit a caller's index or credentials.
function gitAt(dir, extra = {}) {
  const env = {
    PATH: process.env.PATH, LC_ALL: 'C', GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_NOSYSTEM: '1',
    GIT_NO_LAZY_FETCH: '1', GIT_NO_REPLACE_OBJECTS: '1', GIT_OPTIONAL_LOCKS: '0',
    GIT_ALLOW_PROTOCOL: '', GIT_TERMINAL_PROMPT: '0', ...extra,
  };
  return (args, input) => {
    try {
      return execFileSync('git', ['-c', 'core.hooksPath=/dev/null', '-c', 'core.fsmonitor=false', ...args], {
        cwd: dir, env, input, maxBuffer: 12 * 1024 * 1024, timeout: 60_000, stdio: 'pipe', encoding: 'utf8',
      });
    } catch (error) {
      // Git includes source lines in its diagnostics. Return only a fixed hint.
      if (args[0] === 'apply' && /\bwhitespace errors?\b/.test(error.stderr ?? '')) {
        throw new DesktopError('Git refused whitespace in the patch. Check trailing spaces and blank lines at the end of files.');
      }
      throw new DesktopError('Local Git could not complete ' + args[0] + '. Check the clean copies, pinned source and revision IDs.');
    }
  };
}

function entries(git, commit, path) {
  return git(['ls-tree', '-rz', commit, '--', path]).split('\0').filter(Boolean).map((line) => {
    const parts = /^(\d+) blob ([0-9a-f]{40})\t([^\n\t]+)$/.exec(line);
    requireThat(parts && ['100644', '100755'].includes(parts[1]), 'Only regular source files are supported.');
    const [, mode, id, name] = parts;
    return { mode, id, name };
  });
}

function safeText(data) {
  // Let names like task-notification-indicator pass while checking standalone prefixes.
  requireThat(!/[\0\ufffd]|\/(?:Users|home)\/[^/\s]+\/|-----BEGIN [A-Z ]*PRIVATE KEY-----|(?:gh[pousr]_|github_pat_|(?<![A-Za-z0-9])sk-)[A-Za-z0-9_-]{18,}/.test(data)
    && !secretLookalike(data) && !/from\s*['"][^'"]*(?:trueconvo-desktop|editions\/trueconvo)/i.test(data),
    'A file contains private, binary or credential-like material. Review the source locally.');
  return data;
}

function read(git, record) {
  const data = safeText(git(['cat-file', 'blob', record.id]));
  requireThat(git(['hash-object', '--stdin'], data).trim() === record.id, 'A source file is not plain UTF-8.');
  return data;
}

function changed(git, from, to) {
  return git(['diff', '--no-renames', '--name-only', '-z', from, to, '--']).split('\0').filter(Boolean);
}

function assertManifest(files, pin) {
  let connections;
  try { connections = JSON.parse(files.get('overlay/core-connections.json').data); }
  catch { throw new DesktopError('The overlay registration file is missing or damaged.'); }
  const registered = connections.permittedCoreTouches;
  requireThat(connections.upstreamCommit === pin && connections.upstreamTag === 'v0.1.18'
    && connections.upstreamUrl === UPSTREAM && Array.isArray(registered)
    && registered.length === CORE.length && CORE.every((path) => registered.some((entry) => entry?.path === path)),
  'The upstream pin or the approved list of desktop connections changed. Review Push Gate first.');
}

function record(value) { return { mode: '100644', data: value }; }
function json(value) { return JSON.stringify(value, null, 2) + '\n'; }

function collect(source, revision, pin) {
  requireThat(source(['rev-parse', 'HEAD']).trim() === revision && !source(['status', '--porcelain=v1', '-uall']),
    'Commit and test the exact desktop revision in a clean copy first.');
  requireThat(source(['remote', 'get-url', 'upstream']).trim() === UPSTREAM
    && source(['remote', 'get-url', '--all', '--push', 'upstream']).trim() === 'DISABLED',
  'Use the OpenConvo Desktop copy with upstream pushing disabled.');
  source(['merge-base', '--is-ancestor', pin, revision]);
  const paths = changed(source, pin, revision);
  requireThat(paths.every((path) => CORE.includes(path) || SOURCE.test(path)), 'The desktop changes include an unregistered path.');
  const files = new Map();
  for (const file of entries(source, revision, 'overlay')) {
    requireThat(SOURCE.test(file.name), 'Only public overlay source paths can be added.');
    files.set(file.name, { mode: file.mode, data: read(source, file) });
  }
  assertManifest(files, pin);
  const patch = source(['diff', '--no-color', '--no-ext-diff', '--no-textconv', '--no-renames', '--full-index',
    '--src-prefix=a/', '--dst-prefix=b/', '--unified=0', pin, revision, '--', ...CORE]);
  files.set('core.patch', record(safeText(patch)));
  for (const name of NOTICES) files.set(name, record(source(['show', pin + ':' + name])));
  files.set('README.md', record(README));
  files.set('source.json', record(json({
    format: 1, upstream: UPSTREAM, upstreamCommit: pin, desktopCommit: revision,
    desktopTree: source(['rev-parse', revision + '^{tree}']).trim(),
  })));
  return files;
}

// Rebuild the source in a throwaway index. All new objects stay in a temporary
// repository. Nothing in the local T3 tree or its index is checked out or updated.
function verifyTree(source, files, revision, pin, temp) {
  assertManifest(files, pin);
  const patch = files.get('core.patch')?.data;
  requireThat(patch && files.get('README.md')?.data === README, 'Missing desktop patch or attribution.');
  for (const name of NOTICES) {
    requireThat(files.get(name)?.data === source(['show', pin + ':' + name]), 'The upstream notices must match the original files.');
  }
  for (const [name, file] of files) {
    requireThat(SOURCE.test(name) || (['README.md', 'source.json', 'core.patch', ...NOTICES].includes(name) && file.mode === '100644'),
      'Unexpected file in the desktop snapshot.');
  }
  gitAt(temp)(['init', '-q', '--template=']);
  const objects = source(['rev-parse', '--path-format=absolute', '--git-path', 'objects']).trim();
  const index = gitAt(temp, { GIT_ALTERNATE_OBJECT_DIRECTORIES: objects });
  index(['read-tree', pin]);
  index(['apply', '--cached', '--unidiff-zero', '--whitespace=error-all', '-'], patch);
  const edits = index(['diff', '--cached', '--name-status', '--no-renames', pin, '--']).trim().split('\n');
  requireThat(edits.every((line) => CORE.some((path) => line === 'M\t' + path))
    && !index(['diff', '--cached', '--summary', pin, '--']), 'The patch must only edit registered desktop files.');
  addFiles(index, [...files].filter(([path]) => SOURCE.test(path)), '');
  const desktopTree = index(['write-tree']).trim();
  requireThat(files.get('source.json')?.data === json({
    format: 1, upstream: UPSTREAM, upstreamCommit: pin, desktopCommit: revision, desktopTree,
  }), 'The reconstructed source differs from the expected desktop revision.');
  return desktopTree;
}

function addFiles(index, files, prefix) {
  const rows = [];
  for (const [path, { mode, data }] of files) {
    const id = index(['hash-object', '-w', '--stdin'], data).trim();
    rows.push(mode + ' ' + id + '\t' + prefix + path + '\0');
  }
  index(['update-index', '-z', '--index-info'], rows.join(''));
}

// Compute all changes before touching any tracked file. A missing file in a future
// snapshot removes only a previously tracked desktop source, never a local extra.
function stage(target, host, files, temp) {
  const index = gitAt(target, { GIT_INDEX_FILE: join(temp, 'candidate-index') });
  index(['read-tree', 'HEAD']);
  index(['rm', '--cached', '--ignore-unmatch', '-rq', '--', 'desktop/']);
  addFiles(index, files, 'desktop/');
  const patch = index(['diff', '--cached', '--no-ext-diff', '--no-textconv', '--full-index', '--binary',
    '--no-renames', '--src-prefix=a/', '--dst-prefix=b/', 'HEAD', '--', 'desktop/']);
  if (!patch) return false;
  host(['apply', '--index', '--whitespace=error-all', '-'], patch);
  return true;
}

function publicFiles(host, revision) {
  const files = new Map();
  for (const file of entries(host, revision, 'desktop')) {
    requireThat(file.name.startsWith('desktop/'), 'The desktop destination must be a directory.');
    files.set(file.name.slice('desktop/'.length), { mode: file.mode, data: read(host, file) });
  }
  return files;
}

// Production commands use the fixed upstream revision. Tests substitute a tiny
// local fixture here without making the command accept caller-selected pins.
export function desktopCommand(command, [dir, revision, base], { target = process.cwd(), pin = PIN, originalMain = ORIGINAL_MAIN } = {}) {
  requireThat(['prepare-desktop', 'verify-desktop'].includes(command) && dir && SHA.test(revision) && SHA.test(base),
    'Use a local source directory and two full 40-character revision IDs.');
  const host = gitAt(target);
  const source = gitAt(resolve(dir));
  requireThat(realpathSync(target) !== realpathSync(resolve(dir)) && realpathSync(target) === realpathSync(host(['rev-parse', '--show-toplevel']).trim())
    && host(['rev-parse', 'refs/heads/main']).trim() === base && host(['rev-parse', '--verify', base + ':packages/push-gate/package.json']),
  'Run from the public repository root with the checked main revision.');
  const branch = host(['branch', '--show-current']).trim();
  requireThat(!checkBranch(branch), 'Use a separate local review branch, never main.');
  requireThat(!host(['status', '--porcelain=v1', '-uall']) && !host(['status', '--porcelain=v1', '--ignored', '--', 'desktop']),
    'Use a clean public copy with no local extras in desktop.');
  host(['merge-base', '--is-ancestor', originalMain, base]);
  const [head, ...parents] = host(['rev-list', '--parents', '-n', '1', 'HEAD']).trim().split(' ');
  if (command === 'prepare-desktop') {
    requireThat(head === base, 'Start a fresh review branch at the checked main revision.');
  } else {
    const paths = changed(host, base, head);
    requireThat(parents.length === 1 && parents[0] === base && paths.length > 0
      && paths.every((path) => path.startsWith('desktop/')),
    'The review must contain one desktop-only commit on the checked main revision.');
  }
  requireThat(source(['rev-parse', 'refs/tags/v0.1.18^{commit}']).trim() === pin,
    'The upstream tag does not match the approved desktop pin.');
  const temp = mkdtempSync(join(tmpdir(), 'gate-desktop-'));
  try {
    const existing = publicFiles(host, base);
    if (existing.size) {
      const previous = JSON.parse(existing.get('source.json')?.data ?? '{}').desktopCommit;
      requireThat(SHA.test(previous), 'Review the existing desktop files before replacing them.');
      const oldTree = verifyTree(source, existing, previous, pin, temp);
      requireThat(source(['rev-parse', '--verify', previous + '^{tree}']).trim() === oldTree,
        'The previous public desktop must match the local history.');
      source(['merge-base', '--is-ancestor', previous, revision]);
    }
    const files = command === 'prepare-desktop' ? collect(source, revision, pin) : publicFiles(host, head);
    const tree = verifyTree(source, files, revision, pin, temp);
    requireThat(source(['rev-parse', '--verify', revision + '^{tree}']).trim() === tree,
      'The reconstructed files do not match the exact local desktop commit.');
    const staged = command === 'prepare-desktop' && stage(target, host, files, temp);
    return { branch, revision, tree, staged, files: files.size };
  } finally {
    rmSync(temp, { recursive: true, force: true });
  }
}
