// A place inside the pinned oracle checkout where a generator may write its
// temporary vitest runner without other sessions seeing it.
//
// Several generators can run against the one shared checkout at once, and each
// calls assertPinnedOracle, which fails on any untracked file git can see. A
// runner written into src/ is such a file for as long as it exists, so a
// parallel verify fails even when the runner is removed afterwards. This
// directory sits under the package's `test-results/` (CI test output), which
// upstream's .gitignore ignores in every package, and is checked with `git check-ignore` before anything is written.
// It is removed in the caller's finally, at exit, and on SIGINT or SIGTERM; a
// SIGKILL leaves it behind, still ignored.
import { spawnSync } from 'node:child_process';
import { mkdirSync, rmSync } from 'node:fs';
import { join, relative } from 'node:path';
import { randomBytes } from 'node:crypto';

export function ignoredRunnerDirectory(checkout, packageRelative) {
  const packageRoot = join(checkout, packageRelative);
  const directory = join(packageRoot, 'test-results', `actualist-oracle-${process.pid}-${randomBytes(4).toString('hex')}`);
  const probe = relative(checkout, join(directory, 'runner.test.tsx'));
  const ignored = spawnSync('git', ['-C', checkout, 'check-ignore', '-q', probe]);
  if (ignored.status !== 0) {
    throw new Error(`${probe} is not ignored by the oracle checkout's .gitignore; refusing to write a runner there`);
  }
  mkdirSync(directory, { recursive: true });
  let removed = false;
  const cleanup = () => {
    if (removed) return;
    removed = true;
    rmSync(directory, { force: true, recursive: true });
  };
  const onSignal = signal => {
    cleanup();
    process.exit(signal === 'SIGINT' ? 130 : 143);
  };
  process.once('exit', cleanup);
  process.once('SIGINT', onSignal);
  process.once('SIGTERM', onSignal);
  return {
    directory,
    // The directory relative to the package root, for vitest's include and file filter.
    packageRelative: relative(packageRoot, directory),
    cleanup,
  };
}
