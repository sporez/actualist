#!/usr/bin/env node

// Generates the cleanup-groups fixture from Actual's own cleanup group functions at the pinned release.
// Usage and flow: README.md.
import { pathToFileURL } from 'node:url';
import { generateFixture, withNormalizedIDs } from '../parity/lib/oracle-harness.mjs';
import { CASES, TIME_ZONE, WORLD } from './cases.mjs';

export const helperPaths = [
  'scripts/cleanup-groups-parity/cases.mjs',
  'scripts/cleanup-groups-parity/oracle-runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
  'scripts/parity/lib/oracle-harness.mjs',
];
// Pinned in the generator: a different Actual source fails before anything is written.
const expectedSourceHashes = {
  'packages/loot-core/src/server/budget/cleanup-groups.ts':
    '04c2c3818684fb8e749da476a2efa6e4bcabf620131137321bd29ed5be2253ec',
  'packages/loot-core/src/server/budget/goal-template.ts':
    '446052b7e18f3c48cb6e0cc1d006d7b0bd92a60e4d10400de83b1bce4f112279',
  'packages/loot-core/src/server/budget/cleanup-template-notes.ts':
    'bc51c8d2a429df43dc8ba0241601f2481525286c2b66ec27109ae05e52014c8d',
  'packages/loot-core/src/server/db/index.ts':
    '7a626d81b749ff00710bd95efc851d911291be3ca299636e4644f8509799c3b9',
};

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  await generateFixture({
    scriptUrl: import.meta.url,
    label: 'cleanup-groups',
    fixtureName: 'CleanupGroups',
    contractName: 'cleanup-groups-contract.json',
    manifestName: 'cleanup-groups-manifest.json',
    helperPaths,
    expectedSourceHashes,
    timeZone: TIME_ZONE,
    plannedIDs: CASES.map(item => item.id),
    oracleOnly: CASES.filter(item => item.kind === 'resolve').map(item => ({
      id: item.id,
      reason: "Actualist never creates or renames cleanup groups (it only tombstones orphaned ones when a template is applied), so Actual's createCleanupGroup has no counterpart.",
    })),
    execution: "A synthetic budget seeded through loot-core's db functions on an offline in-memory SQLite database, each case's cleanup definitions stored, then Actual's real tombstoneOrphanCleanupGroups (orphan cases) or createCleanupGroup (resolve cases) called, recording the cleanup_groups rows before and after and any thrown error.",
    scope: 'synthetic local behavior only; no server round trip',
    normalization: [
      'ids Actual mints (id1, ... from the loot-core test uuid mock) are uuid-N by first appearance in the case; setup ids are explicit',
      'an orphan case records the stored rows before and after and the error the function threw, if any; Actual\'s function writes with plain SQL, so it records no sync messages',
      'names and values are never normalized',
    ],
    async build({ runRunner }) {
      const raw = runRunner({
        packageRelative: 'packages/loot-core',
        template: 'oracle-runner.template',
        runnerName: 'cleanup-groups.test.ts',
        plan: { world: WORLD, cases: CASES },
        dataDirectory: true,
      });
      return raw.map((record, index) => withNormalizedIDs({
        id: record.id,
        kind: CASES[index].kind,
        input: CASES[index].input,
        before: record.before,
        ...(record.error === undefined ? {} : { error: record.error }),
        ...(record.result === undefined ? {} : { result: record.result }),
        after: record.after,
      }));
    },
  });
}
