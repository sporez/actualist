#!/usr/bin/env node

// Generates the common-payees fixture from Actual's own handlers at the pinned release.
// Usage and flow: README.md.
import { pathToFileURL } from 'node:url';
import { generateFixture, withNormalizedIDs } from '../parity/lib/oracle-harness.mjs';
import { CASES, TIME_ZONE, TODAY } from './cases.mjs';

export const helperPaths = [
  'scripts/common-payees-parity/cases.mjs',
  'scripts/common-payees-parity/oracle-runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
  'scripts/parity/lib/oracle-harness.mjs',
];
// Pinned in the generator: a different Actual source fails before anything is written.
const expectedSourceHashes = {
  'packages/loot-core/src/server/payees/app.ts':
    '1a43aa76ea22fe96a2b10f9b93727d4ec7f1f80138dd2a4a776f5a4687507b76',
  'packages/loot-core/src/server/db/index.ts':
    '7a626d81b749ff00710bd95efc851d911291be3ca299636e4644f8509799c3b9',
  'packages/loot-core/src/server/aql/views.ts':
    '8eaef3aa83330cee6eab6a7d53bb0f4c0b54976aaf98a995344d8a32e35f2663',
  'packages/loot-core/src/server/db/mappings.ts':
    '6ec833744859b6e14f9a83a91cbfa99980bfe1b69750c567a146e7b2ff0573b9',
  'packages/desktop-client/src/payees/queries.ts':
    '802a1bb055deafddaa622c87816e8227fb83733258649f8277464750787f8fb4',
  'packages/desktop-client/src/components/autocomplete/PayeeAutocomplete.tsx':
    'ffdf393b24163c41409bd26714f85855b63df9c256b4be76a682d8ca6c11ab9b',
  'packages/desktop-client/src/hooks/useCommonPayees.ts':
    '0a0758e5270d742e72d7cdf48da81e03143b61dda9925f11541eca21ea07af3f',
};

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  await generateFixture({
    scriptUrl: import.meta.url,
    label: 'common-payees',
    fixtureName: 'CommonPayees',
    contractName: 'common-payees-contract.json',
    manifestName: 'common-payees-manifest.json',
    helperPaths,
    expectedSourceHashes,
    timeZone: TIME_ZONE,
    packages: ['loot-core', 'desktop-client'],
    contractTop: { today: TODAY },
    plannedIDs: CASES.map(item => item.id),
    oracleOnly: [{
      id: 'favorite-ignored',
      reason: "Actual's payee autocomplete puts favorites first in client code (getPayeeSuggestions), outside the handler this domain records; the handler ignores the favorite flag, which the Swift picker order cannot show apart from its own favorites-first rule.",
    }],
    execution: "Each case's payees and transactions seeded through loot-core's db functions on an offline in-memory SQLite database, then Actual's real common-payees-get and payees-get handlers called as the desktop client's payee queries call them. Under IS_TESTING Actual's clock is 2017-01-01, so the 12-week window ends there.",
    scope: 'synthetic local handler behavior only; no server round trip',
    normalization: [
      'a case records common (id and name per payee, in Actual\'s order), listed (the ids payees-get returns) and the stored rows of accounts, payees, payee_mapping and transactions the seed left',
      'offsets map each seeded transaction to its day offset from the clock day; the Swift replay dates its rows from the real day by the same offsets',
      'names, values and amounts are never normalized',
    ],
    async build({ runRunner }) {
      const raw = runRunner({
        packageRelative: 'packages/loot-core',
        template: 'oracle-runner.template',
        runnerName: 'common-payees.test.ts',
        plan: { today: TODAY, cases: CASES },
        dataDirectory: true,
      });
      return raw.map((record, index) => withNormalizedIDs({
        id: record.id,
        kind: CASES[index].kind,
        input: CASES[index].input,
        common: record.common,
        listed: record.listed,
        offsets: record.offsets,
        world: record.world,
      }));
    },
  });
}
