// The parity-reference lint behind scripts/lint-parity-references.sh. A Swift
// file whose comments say it follows Actual (a possessive "Actual's", "like
// Actual", "matches upstream", a loot-core or desktop-client path, a .ts or
// .tsx file name) is a port, and a port must sit in a parity domain's paths
// (config/parity/domains.json) so scripts/parity.sh touched asks for its
// oracle when it changes. A port that has no oracle yet, or a mention that is
// not a port, is listed with its reason in
// config/parity/unmapped-actual-references.txt. That list only shrinks: an
// entry fails once its file is mapped, deleted or no longer mentions Actual.
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { repositoryRoot } from './oracle-pin.mjs';
import { globToRegExp, loadDomains, trackedFiles } from './domains.mjs';

export const allowlistPath = join(repositoryRoot, 'config/parity/unmapped-actual-references.txt');
const SOURCE_ROOTS = ['Actualist/', 'ActualistWidget/', 'ActualistWatch/', 'ActualistWatchWidgets/'];

// A claim of following Actual, or a citation of its source. "Actualist" never
// matches: every alternative needs "Actual" followed by 's, a space and a
// verb, or a preceding comparison word.
export const REFERENCE = new RegExp([
  "\\bActual(?:'s|\u2019s)",
  '\\b(?:[Ll]ike|[Aa]s|[Mm]atch(?:es|ing)?|[Mm]irror(?:s|ing)?|[Pp]ort of|[Ff]ollow(?:s|ing)) (?:upstream|Actual)\\b',
  '\\bActual (?:does|parity)\\b',
  'loot-core',
  'desktop-client',
  '\\b[Uu]pstream\\b',
  '\\b[A-Za-z][\\w-]*\\.tsx?\\b',
].join('|'));

// Comment text with consecutive whole-line comments joined, since a phrase
// often wraps ("like\n/// Actual"). A `//` after `:` or a quote (a URL, a
// string) is not a comment.
export function commentBlocks(source) {
  const blocks = [];
  let current = [];
  let start = 0;
  const flush = () => {
    if (current.length) blocks.push({ line: start, text: current.join(' ') });
    current = [];
  };
  source.split('\n').forEach((line, index) => {
    const match = line.match(/(?<![:"\\])\/\/+\s?(.*)$/);
    if (!match) {
      flush();
      return;
    }
    if (/^\s*\/\//.test(line)) {
      if (!current.length) start = index + 1;
      current.push(match[1]);
    } else {
      flush();
      blocks.push({ line: index + 1, text: match[1] });
    }
  });
  flush();
  return blocks;
}

export function referenceLines(path) {
  return commentBlocks(readFileSync(join(repositoryRoot, path), 'utf8'))
    .filter((block) => REFERENCE.test(block.text))
    .map((block) => block.line);
}

// `path  reason` per line; blank lines and `#` comments are ignored.
export function loadAllowlist() {
  if (!existsSync(allowlistPath)) return { entries: [], errors: [`${allowlistPath} is missing`] };
  const entries = [];
  const errors = [];
  readFileSync(allowlistPath, 'utf8').split('\n').forEach((raw, index) => {
    const line = raw.trim();
    if (!line || line.startsWith('#')) return;
    const match = line.match(/^(\S+)\s+(.+)$/);
    if (!match) {
      errors.push(`unmapped-actual-references.txt:${index + 1}: ${line} has no reason`);
      return;
    }
    entries.push({ path: match[1], reason: match[2], line: index + 1 });
  });
  return { entries, errors };
}

export function lintParityReferences() {
  const files = trackedFiles().filter((file) => file.endsWith('.swift') && SOURCE_ROOTS.some((root) => file.startsWith(root)));
  const patterns = loadDomains().flatMap((domain) => (domain.paths ?? []).map(globToRegExp));
  const mapped = (file) => patterns.some((pattern) => pattern.test(file));
  const { entries, errors } = loadAllowlist();
  const listed = new Map();
  for (const entry of entries) {
    if (listed.has(entry.path)) errors.push(`unmapped-actual-references.txt:${entry.line}: ${entry.path} is listed twice`);
    listed.set(entry.path, entry);
  }

  const unlisted = [];
  let referencing = 0;
  for (const file of files) {
    const lines = referenceLines(file);
    if (!lines.length) continue;
    referencing += 1;
    if (!mapped(file) && !listed.has(file)) unlisted.push(`${file}:${lines[0]}`);
  }
  for (const entry of listed.values()) {
    const where = `unmapped-actual-references.txt:${entry.line}: ${entry.path}`;
    if (!files.includes(entry.path)) errors.push(`${where} no longer exists; remove the entry`);
    else if (mapped(entry.path)) errors.push(`${where} is now in a parity domain's paths; remove the entry`);
    else if (!referenceLines(entry.path).length) errors.push(`${where} no longer names Actual behaviour; remove the entry`);
  }
  return { unlisted, errors, referencing, listed: listed.size };
}
