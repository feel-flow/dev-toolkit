import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { once } from 'node:events';
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';

const [root, origin, state, linked] = process.argv.slice(2);
const result = join(root, '.git', 'ff-release-hook-result');

async function waitForFile(path) {
  const deadline = Date.now() + 10000;
  while (!existsSync(path) && Date.now() < deadline) await delay(50);
  assert.ok(existsSync(path), `Missing ${path}`);
}

function refSubject() {
  return execFileSync('git', ['-C', origin, 'log', '-1', '--format=%s', 'refs/heads/ff-release/issue-transaction'],
    { encoding: 'utf8' }).trim();
}

function killHookGroup(pid) {
  if (process.platform === 'win32') {
    execFileSync('taskkill.exe', ['/F', '/T', '/PID', String(pid)]);
  } else {
    process.kill(-pid, 'SIGKILL');
  }
}

const mergeInput = { tool_input: { command: 'gh pr merge 77 --squash' } };
const cases = [
  { hook: 'session-start-sync-drift', input: {}, checkout: root },
  { hook: 'post-merge-dev-toolkit-sync', input: mergeInput, checkout: root },
];
// Windows can refuse removal of a process's working directory while it is open.
if (process.platform !== 'win32') {
  cases.push({ hook: 'post-merge-dev-toolkit-sync', input: mergeInput, checkout: linked });
}
for (const { hook, input, checkout } of cases) {
  const testDir = join(state, checkout === linked ? 'removed-worktree' : hook);
  const status = join(testDir, 'hook-exit');
  const resume = join(testDir, 'continue');
  const env = { ...process.env, CF_RT_TIMEOUT_CASE: testDir };
  if (checkout === linked) {
    execFileSync('git', ['-C', root, 'config', 'extensions.worktreeConfig', 'true']);
    execFileSync('git', ['-C', root, 'config', '--local', 'user.useConfigOnly', 'true']);
    for (const [key, value] of [['user.name', 'Release Hook Fixture'], ['user.email', 'test@example.invalid']]) {
      execFileSync('git', ['-C', linked, 'config', '--worktree', key, value]);
      execFileSync('git', ['-C', root, 'config', '--local', '--unset', key]);
    }
    for (const key of ['GIT_AUTHOR_NAME', 'GIT_AUTHOR_EMAIL', 'GIT_COMMITTER_NAME', 'GIT_COMMITTER_EMAIL']) {
      delete env[key];
    }
  }
  mkdirSync(testDir);
  writeFileSync(join(testDir, 'stdin'), JSON.stringify(input));
  rmSync(result, { force: true });
  // Keep the host's process group alive after the real hook returns. Kill the
  // group while the updater owns the ref, before allowing it to unlock.
  const group = spawn('bash', ['-c', 'bash "$1" <"$2/stdin" >"$2/hook-stdout"; echo $? >"$2/hook-exit"; exec sleep 30',
    'hook-fixture', `.claude/hooks/${hook}.sh`, testDir], {
    cwd: checkout, detached: true, stdio: 'ignore', env,
  });
  const exited = once(group, 'exit');
  try {
    await waitForFile(join(testDir, 'held'));
    assert.match(refSubject(), /^release-issue: held /);
    await waitForFile(status);
    killHookGroup(group.pid);
    await exited;
    if (checkout === linked) execFileSync('git', ['-C', root, 'worktree', 'remove', linked]);
  } finally {
    writeFileSync(resume, '');
    if (group.exitCode === null && group.signalCode === null) killHookGroup(group.pid);
  }
  await waitForFile(result);
  assert.equal(refSubject(), 'release-issue: free');
  assert.match(readFileSync(result, 'utf8'), /\/issues\/1 RELEASE_DUE=no/);
  assert.equal(readFileSync(status, 'utf8').trim(), '0');
  assert.equal(readFileSync(join(testDir, 'hook-stdout'), 'utf8'), '');
}
