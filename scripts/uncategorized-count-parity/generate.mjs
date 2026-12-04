#!/usr/bin/env node

// Generates the uncategorized-count fixture from Actual's own queries at the pinned release.
// Usage and flow: README.md.
import { pathToFileURL } from 'node:url';
import { generateFixture, withNormalizedIDs } from '../parity/lib/oracle-harness.mjs';
import { CASES, TIME_ZONE, TRANSACTIONS, WORLD } from './cases.mjs';

export const helperPaths = [
  'scripts/uncategorized-count-parity/cases.mjs',
  'scripts/uncategorized-count-parity/queries-runner.template',
  'scripts/uncategorized-count-parity/count-runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
  'scripts/parity/lib/oracle-harness.mjs',
];
// Pinned in the generator: a different Actual source fails before anything is written.
const expectedSourceHashes = {
  'packages/desktop-client/src/queries/index.ts':
    '51c38694a72716e1f27b93540a7eb4d8843d96d082580a9835575bf3db94b6bc',
  'packages/desktop-client/src/spreadsheet/bindings.ts':
    '369829fef24616bc76cf6a4b664ef5286ac53940aabdf2d5e6779f6dc593265f',
  'packages/desktop-client/src/components/Titlebar.tsx':
    'be10a1660e4af451d9f885ed848d543ab63a2fd56983f44dc2467f9d660a91f7',
  'packages/desktop-client/src/components/mobile/budget/UncategorizedTransactions.tsx':
    '8c42414dc6a45016005835ad31c851e03bf1fc47acc42ab8bd0e7aa6266fc39e',
  'packages/loot-core/src/server/aql/compiler.ts':
    '6448895f96f1d01bf861aad524d7828b6f751fe5f824b7d88ba2039860dcdfc3',
  'packages/loot-core/src/server/aql/schema/index.ts':
    '2e460034ff87e0aa46cfe52a524e5bec27686e1e3dc028e9546af56ce58359cd',
  'packages/loot-core/src/server/aql/views.ts':
    '8eaef3aa83330cee6eab6a7d53bb0f4c0b54976aaf98a995344d8a32e35f2663',
  'packages/loot-core/src/server/db/index.ts':
    '7a626d81b749ff00710bd95efc851d911291be3ca299636e4644f8509799c3b9',
  'packages/loot-core/src/server/db/mappings.ts':
    '6ec833744859b6e14f9a83a91cbfa99980bfe1b69750c567a146e7b2ff0573b9',
  'packages/loot-core/src/shared/query.ts':
    'e4b93dea21ab9d73af8eeffcee818935c00c9a10427549a643ac133be0dfc685',
};

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  await generateFixture({
    scriptUrl: import.meta.url,
    label: 'uncategorized-count',
    fixtureName: 'UncategorizedCount',
    contractName: 'uncategorized-count-contract.json',
    manifestName: 'uncategorized-count-manifest.json',
    helperPaths,
    expectedSourceHashes,
    timeZone: TIME_ZONE,
    packages: ['loot-core', 'desktop-client'],
    plannedIDs: CASES.map(item => item.id),
    oracleOnly: [{
      id: 'total-balance',
      reason: "Actualist's Uncategorized sheet and Budget alert show no total amount, so the sum Actual's mobile list header shows has no Actualist counterpart.",
    }],
    execution: "Desktop-client runner: the serialized queries Actual's own code builds (bindings.uncategorizedCount and uncategorizedBalance, UncategorizedTransactions' list query, queries.transactions('uncategorized')). Loot-core runner: the world seeded through db.insert* on an offline in-memory SQLite database, then each query run with aqlQuery as the spreadsheet runs the title bar's count; per transaction the count query narrowed to that row's id.",
    scope: 'synthetic local query behavior only; no server round trip',
    normalization: [
      'a transaction case records counted (the title bar count query restricted to the row, 1 or 0), listedMobile and listedDesktop (membership in the two list queries) and the stored category and payee the seed left',
      'total cases record the whole world: the count, the sum and the two lists as sorted id lists',
      'names, values and amounts are never normalized',
    ],
    async build({ runRunner }) {
      const queries = runRunner({
        packageRelative: 'packages/desktop-client',
        template: 'queries-runner.template',
        runnerName: 'uncategorized-queries.test.tsx',
        plan: {},
      });
      const raw = runRunner({
        packageRelative: 'packages/loot-core',
        template: 'count-runner.template',
        runnerName: 'uncategorized-counts.test.ts',
        plan: { world: WORLD, transactions: TRANSACTIONS.map(([, , row]) => row), queries },
        dataDirectory: true,
      });
      const mobile = new Set(raw.mobileList);
      const desktop = new Set(raw.desktopList);
      const storedByID = new Map(raw.stored.map(row => [row.id, row]));
      const scalar = data => (Array.isArray(data) && data.length === 1 ? data[0] : data);
      const records = CASES.map(item => {
        if (item.kind === 'total') {
          const value = item.input.what === 'count' ? scalar(raw.count) : scalar(raw.balance);
          return withNormalizedIDs({
            id: item.id,
            kind: item.kind,
            input: item.input,
            value,
            lists: item.input.what === 'count'
              ? { mobile: [...mobile].sort(), desktop: [...desktop].sort() }
              : undefined,
          });
        }
        const id = item.input.row.id;
        const stored = storedByID.get(id);
        return withNormalizedIDs({
          id: item.id,
          kind: item.kind,
          input: item.input,
          counted: scalar(raw.perTransaction[id]),
          listedMobile: mobile.has(id),
          listedDesktop: desktop.has(id),
          stored: stored ? { category: stored.category, payee: stored.payee, tombstone: stored.tombstone } : null,
        });
      });
      return { records, contractTop: { world: raw.world } };
    },
  });
}
