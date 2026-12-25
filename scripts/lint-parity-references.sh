#!/usr/bin/env bash
# A Swift file in an app, widget or watch source folder whose comments say it follows
# Actual ("Actual's", "like Actual", "matches upstream", loot-core or
# desktop-client paths, .ts file names) must be in a parity domain's paths in
# config/parity/domains.json, or be listed with its reason in
# config/parity/unmapped-actual-references.txt. The list only shrinks: an entry
# fails once its file is mapped, deleted, or no longer names Actual behaviour.
# The regex and the comment scan are in scripts/parity/lib/parity-references.mjs.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

exec node --input-type=module -e "
import { lintParityReferences } from '$ROOT_DIR/scripts/parity/lib/parity-references.mjs';
const { unlisted, errors, referencing, listed } = lintParityReferences();
for (const error of errors) console.error('error: ' + error);
if (unlisted.length) {
  console.error('These files name Actual behaviour in a comment but match no parity domain path:');
  for (const file of unlisted) console.error('  ' + file);
  console.error('');
  console.error('Add each to the paths of the domain whose oracle replays it (config/parity/domains.json).');
  console.error('If no oracle covers it yet, or the mention is not a port, list it with a reason in');
  console.error('config/parity/unmapped-actual-references.txt; a new line needs the maintainer\\'s approval.');
}
if (errors.length || unlisted.length) {
  console.error('Parity reference lint failed.');
  process.exit(1);
}
console.log('Parity reference lint passed: ' + referencing + ' files name Actual behaviour, ' + listed + ' listed as unmapped.');
"
