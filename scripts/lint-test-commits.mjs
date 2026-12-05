#!/usr/bin/env node
// Per-commit test guards (AGENTS.md, Test Economy). Run through
// scripts/lint-test-commits.sh.
//
// Guard 1, test cap: a commit fails when it adds more than MAX_NET_TESTS net
// tests, or adds tests and more than MAX_FIXTURE_LINES store or database
// fixture-building lines to test files, unless its message carries
//   Test-Growth: <why fewer tests or fixtures would not do>
// Guard 2, oracle overlap: a new hand-written test in a suite that tests a
// parity domain needs a comment directly above it that starts
//   // Oracle gap: <what the oracle cannot see>
//
// A test is a Swift Testing `@Test` or a UI test `func test…`. Test identity is
// Suite/function name read from the file, so a rewritten @Test attribute or a
// test moved between files of the same suite is not a new test, and an added
// argument in an existing test's `arguments:` list is not a test at all.
// Oracle replay files (*Oracle*), fixtures and JSON are harness code and skipped.
//
// "Parity-covered" (guard 2) is the oracleSuites list of config/parity/domains.json:
// the suites that file maps to each domain. A suite is not guessed from names.
//
// Usage:
//   scripts/lint-test-commits.sh                       # HEAD
//   scripts/lint-test-commits.sh --range A..B
//   scripts/lint-test-commits.sh --since 30.days       # commits newer than a date
//   scripts/lint-test-commits.sh --unpushed            # commits on no remote, after the baseline
//   scripts/lint-test-commits.sh --message-file FILE   # a draft message, checked against the staged diff
//   --report                                           # print every flagged commit and the numbers; never fails
//   --table                                            # one tab-separated row per commit: sha, net, new, fixture lines, parity-suite tests without a comment
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const MAX_NET_TESTS = 10;
const MAX_FIXTURE_LINES = 5;
const ORACLE_GAP_MARKER = 'Oracle gap:';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
process.chdir(root);

const git = (args, { allowFail = false } = {}) => {
  try {
    return execFileSync('git', args, { encoding: 'utf8', maxBuffer: 1 << 30, stdio: ['ignore', 'pipe', 'pipe'] });
  } catch (error) {
    if (allowFail) return '';
    throw error;
  }
};

function usage(code) {
  const header = [];
  for (const line of fs.readFileSync(fileURLToPath(import.meta.url), 'utf8').split('\n').slice(1)) {
    if (!line.startsWith('//')) break;
    header.push(line.replace(/^\/\/ ?/, ''));
  }
  const text = header.join('\n');
  (code ? process.stderr : process.stdout).write(`${text}\n`);
  process.exit(code);
}

const options = { range: '', since: '', unpushed: false, messageFile: '', report: false, table: false };
const argv = process.argv.slice(2);
for (let i = 0; i < argv.length; i++) {
  const arg = argv[i];
  const value = () => {
    if (!argv[i + 1]) { console.error(`error: ${arg} requires a value`); process.exit(2); }
    return argv[++i];
  };
  if (arg === '--range') options.range = value();
  else if (arg === '--since') options.since = value();
  else if (arg === '--message-file') options.messageFile = value();
  else if (arg === '--unpushed') options.unpushed = true;
  else if (arg === '--report') options.report = true;
  else if (arg === '--table') options.table = true;
  else if (arg === '-h' || arg === '--help') usage(0);
  else { console.error(`error: unknown option: ${arg}`); usage(2); }
}
if ([options.range, options.since, options.messageFile].filter(Boolean).length + (options.unpushed ? 1 : 0) > 1) {
  console.error('error: use only one of --range, --since, --unpushed and --message-file');
  process.exit(2);
}

// Fixture-building patterns: one regex line in a config file shared with
// scripts/lint-test-growth.sh.
const fixtureLines = fs.readFileSync('config/structure/test-fixture-builders.txt', 'utf8')
  .split('\n').filter((line) => line.trim() && !line.startsWith('#'));
const fixturePattern = new RegExp(fixtureLines.join('|'));

// Suites the parity map names for a domain.
const paritySuites = new Set();
for (const domain of JSON.parse(fs.readFileSync('config/parity/domains.json', 'utf8')).domains) {
  for (const suite of domain.oracleSuites ?? []) paritySuites.add(suite);
}

const testPaths = ['ActualistTests', 'ActualistUITests', ':!*Oracle*', ':!*/Fixtures/*', ':!*.json'];
const isUITest = (file) => file.startsWith('ActualistUITests/');
const swiftTestLine = /^[+-]\s*@Test\b/;
const uiTestLine = /^[+-]\s*func\s+(test\w*)\s*\(/;
const funcName = /\bfunc\s+(`[^`]+`|\w+)/;
const typeLine = /^(?:public\s+|final\s+)*(?:struct|class|actor|extension|enum)\s+(\w+)/;

function readFile(rev, file) {
  if (!rev) return [];
  const spec = rev === ':' ? `:${file}` : `${rev}:${file}`;
  return git(['show', spec], { allowFail: true }).split('\n');
}

// Name of the test whose @Test attribute is on 1-based `line`, as Suite/function.
function testKey(lines, line, file) {
  let suite = '';
  for (let i = line - 1; i >= 0; i--) {
    const match = typeLine.exec(lines[i] ?? '');
    if (match) { suite = match[1]; break; }
  }
  let name = `line ${line}`;
  for (let i = line - 1; i < Math.min(lines.length, line + 8); i++) {
    const match = funcName.exec(lines[i] ?? '');
    if (match) { name = match[1]; break; }
  }
  return { key: `${suite}/${name}`, suite, file, line };
}

// Does a `// Oracle gap:` comment sit in the comment and attribute block directly above the test?
function hasOracleGap(lines, line) {
  for (let i = line - 2; i >= 0; i--) {
    const text = (lines[i] ?? '').trim();
    if (text.startsWith('//')) {
      if (text.includes(ORACLE_GAP_MARKER)) return true;
    } else if (!text.startsWith('@')) {
      return false;
    }
  }
  return false;
}

// `diffArgs` is a `git show` / `git diff` argument list; `oldRev` and `newRev` name the
// revisions of the two sides (newRev ':' is the index).
function analyse(diffText, oldRev, newRev) {
  const added = []; // { key, suite, file, line }
  const removed = [];
  let fixtures = 0;
  const fixtureByFile = new Map();
  const addedByFile = new Map();
  let oldFile = '';
  let newFile = '';
  let oldLine = 0;
  let newLine = 0;
  const cache = new Map();
  const content = (rev, file) => {
    const id = `${rev}|${file}`;
    if (!cache.has(id)) cache.set(id, readFile(rev, file));
    return cache.get(id);
  };
  for (const raw of diffText.split('\n')) {
    if (raw.startsWith('--- ')) { oldFile = raw.slice(4).replace(/^a\//, ''); if (raw.includes('/dev/null')) oldFile = ''; continue; }
    if (raw.startsWith('+++ ')) { newFile = raw.slice(4).replace(/^b\//, ''); if (raw.includes('/dev/null')) newFile = ''; continue; }
    const hunk = /^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/.exec(raw);
    if (hunk) { oldLine = Number(hunk[1]); newLine = Number(hunk[2]); continue; }
    if (raw.startsWith('+') && newFile) {
      const isTest = swiftTestLine.test(raw) || (isUITest(newFile) && uiTestLine.test(raw));
      if (isTest) {
        const lines = content(newRev, newFile);
        const entry = isUITest(newFile) && uiTestLine.test(raw)
          ? { key: `${path.basename(newFile, '.swift')}/${uiTestLine.exec(raw)[1]}`, suite: '', file: newFile, line: newLine }
          : testKey(lines, newLine, newFile);
        added.push(entry);
        addedByFile.set(newFile, (addedByFile.get(newFile) ?? 0) + 1);
      } else if (fixturePattern.test(raw) && !/\bfunc\s+make/.test(raw)) {
        fixtureByFile.set(newFile, (fixtureByFile.get(newFile) ?? 0) + 1);
      }
      newLine++;
    } else if (raw.startsWith('-') && oldFile) {
      if (swiftTestLine.test(raw)) removed.push(testKey(content(oldRev, oldFile), oldLine, oldFile));
      else if (isUITest(oldFile) && uiTestLine.test(raw)) {
        removed.push({ key: `${path.basename(oldFile, '.swift')}/${uiTestLine.exec(raw)[1]}`, suite: '', file: oldFile, line: oldLine });
      }
      oldLine++;
    } else if (raw.startsWith(' ')) {
      oldLine++; newLine++;
    }
  }
  for (const [file, count] of fixtureByFile) if (addedByFile.get(file)) fixtures += count;

  // A test counts as new, or gone, only when its identity is not on the other side too.
  const removedKeys = new Set(removed.map((test) => test.key));
  const addedKeys = new Set(added.map((test) => test.key));
  const fresh = added.filter((test) => !removedKeys.has(test.key));
  const gone = removed.filter((test) => !addedKeys.has(test.key));
  const stale = [];
  for (const test of fresh) {
    if (!paritySuites.has(test.suite)) continue;
    if (!hasOracleGap(content(newRev, test.file), test.line)) stale.push(test);
  }
  return { fresh, gone, net: fresh.length - gone.length, fixtures, oracleOverlap: stale };
}

function judge(stats, message) {
  const problems = [];
  const trailer = /^Test-Growth:[ \t]*(\S.{7,})$/m.test(message);
  if (stats.net > MAX_NET_TESTS && !trailer) {
    problems.push(`adds ${stats.net} net tests (the cap is ${MAX_NET_TESTS}); add "Test-Growth: <why fewer would not do>" or parameterize and drop tests`);
  }
  if (stats.fresh.length > 0 && stats.fixtures > MAX_FIXTURE_LINES && !trailer) {
    problems.push(`adds ${stats.fixtures} store or database fixture lines alongside new tests (the cap is ${MAX_FIXTURE_LINES}); add "Test-Growth: <why a lighter fixture would not do>" or share a fixture`);
  }
  if (stats.net > 0 && stats.oracleOverlap.length > 0) {
    const list = stats.oracleOverlap.slice(0, 5).map((test) => `${test.file}:${test.line} ${test.key}`).join('\n    ');
    problems.push(`${stats.oracleOverlap.length} new test(s) in parity-covered suites lack a "// ${ORACLE_GAP_MARKER} <what the oracle cannot see>" comment above them:\n    ${list}`);
  }
  return problems;
}

function commitList() {
  if (options.since) return git(['log', '--no-merges', `--since=${options.since}`, '--format=%H']).trim().split('\n').filter(Boolean);
  if (options.range) return git(['rev-list', '--no-merges', options.range]).trim().split('\n').filter(Boolean);
  if (options.unpushed) {
    // A checkout without a remote checks HEAD alone, as lint-commit-messages.sh does.
    const hasRemote = Boolean(git(['remote']).trim());
    const revArgs = hasRemote ? ['HEAD'] : ['HEAD^!'];
    // Commits that predate the guard are not held to it. The exclusion goes before `--not`,
    // which would turn it into an inclusion.
    const baselineFile = 'config/structure/test-commit-baseline.txt';
    if (fs.existsSync(baselineFile)) {
      const line = fs.readFileSync(baselineFile, 'utf8').split('\n').find((text) => /^[0-9a-f]{40}\b/.test(text));
      const sha = line ? line.slice(0, 40) : '';
      if (hasRemote && sha && git(['rev-parse', '--verify', '--quiet', `${sha}^{commit}`], { allowFail: true }).trim()) {
        revArgs.push(`^${sha}`);
      }
    }
    if (hasRemote) revArgs.push('--not', '--remotes');
    return git(['rev-list', '--no-merges', ...revArgs]).trim().split('\n').filter(Boolean);
  }
  return [git(['rev-parse', 'HEAD']).trim()];
}

const rows = [];
if (options.messageFile) {
  if (!fs.existsSync(options.messageFile)) { console.error(`error: message file not found: ${options.messageFile}`); process.exit(2); }
  const diff = git(['diff', '--cached', '-M', '-U0', '--', ...testPaths]);
  rows.push({ label: 'staged changes', message: fs.readFileSync(options.messageFile, 'utf8'), stats: analyse(diff, 'HEAD', ':') });
} else {
  const commits = commitList();
  if (commits.length === 0) { console.log('skip: no commits to check'); process.exit(0); }
  for (const commit of commits) {
    const diff = git(['show', '-M', '-U0', '--format=', commit, '--', ...testPaths]);
    const hasParent = git(['rev-parse', '--verify', '--quiet', `${commit}^`], { allowFail: true }).trim();
    rows.push({
      label: `${commit.slice(0, 8)} ${git(['log', '-1', '--format=%s', commit]).trim().slice(0, 70)}`,
      message: git(['log', '-1', '--format=%B', commit]),
      stats: analyse(diff, hasParent ? `${commit}^` : '', commit),
    });
  }
}

let failed = 0;
let net = 0;
let flagged = 0;
for (const row of rows) {
  net += row.stats.net;
  if (options.table) {
    console.log([row.label.slice(0, 8), row.stats.net, row.stats.fresh.length, row.stats.fixtures, row.stats.oracleOverlap.length].join('\t'));
    continue;
  }
  const problems = judge(row.stats, row.message);
  if (problems.length > 0) {
    flagged++;
    if (options.report) {
      console.log(`${row.label}: net ${row.stats.net >= 0 ? '+' : ''}${row.stats.net}, ${row.stats.fixtures} fixture lines, ${row.stats.oracleOverlap.length} in parity suites`);
    } else {
      console.error(`error: ${row.label}:`);
      for (const problem of problems) console.error(`  - ${problem}`);
      failed = 1;
    }
  }
}
if (options.table) process.exit(0);
if (options.report) {
  console.log(`checked ${rows.length} commits: ${flagged} would be flagged; net tests ${net >= 0 ? '+' : ''}${net}`);
  process.exit(0);
}
if (failed) {
  console.error('\nTest guard failed. A test earns its place by catching a regression no other');
  console.error('test catches (AGENTS.md, Test Economy). Cut or parameterize tests, or state the');
  console.error('reason in the commit message trailer shown above.');
  process.exit(1);
}
console.log(`Test commit lint passed (${rows.length} commit${rows.length === 1 ? '' : 's'}).`);
