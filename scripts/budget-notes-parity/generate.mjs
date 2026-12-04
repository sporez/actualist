#!/usr/bin/env node

// Generates the budget-notes fixture from Actual's own handlers and notes button at the pinned release.
// Usage and flow: README.md.
import { pathToFileURL } from 'node:url';
import { generateFixture, withNormalizedIDs } from '../parity/lib/oracle-harness.mjs';
import { CASES, TIME_ZONE, WORLD } from './cases.mjs';

export const helperPaths = [
  'scripts/budget-notes-parity/cases.mjs',
  'scripts/budget-notes-parity/write-runner.template',
  'scripts/budget-notes-parity/button-runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
  'scripts/parity/lib/oracle-harness.mjs',
];
// Pinned in the generator: a different Actual source fails before anything is written.
const expectedSourceHashes = {
  'packages/loot-core/src/server/notes/app.ts':
    '1e3685565bc2adf0f310ba0fa689709f145e8ae7318e772dc2932c540a513256',
  'packages/loot-core/src/server/db/index.ts':
    '7a626d81b749ff00710bd95efc851d911291be3ca299636e4644f8509799c3b9',
  'packages/loot-core/src/server/db/mappings.ts':
    '6ec833744859b6e14f9a83a91cbfa99980bfe1b69750c567a146e7b2ff0573b9',
  'packages/desktop-client/src/components/NotesButton.tsx':
    '67257035fa65d9c7a11e9c9ab155f635206558fa50896fd91ae5235591cf59e8',
  'packages/desktop-client/src/hooks/useNotes.ts':
    '4ca0591ea6722f7d6bd299d0cd30430c8b53558cf5dcd4ea2372b03aa6da60b3',
  'packages/desktop-client/src/components/modals/NotesModal.tsx':
    '0bd6aece679d017d434668c1c4d99eba628e7bc0070d051b1aefca3044303a24',
  'packages/desktop-client/src/components/mobile/budget/BudgetPage.tsx':
    'a4c33e2d7d3674a40f2dbcbbc992e13c0587acb3153a2830d6a08b461344dcf1',
  'packages/desktop-client/src/components/mobile/accounts/AccountPage.tsx':
    '037560ecf9dcaef1ade6217f02c6ce0bf20b6063feeb71371eb7c30ba9d42e14',
};

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  await generateFixture({
    scriptUrl: import.meta.url,
    label: 'budget-notes',
    fixtureName: 'BudgetNotes',
    contractName: 'budget-notes-contract.json',
    manifestName: 'budget-notes-manifest.json',
    helperPaths,
    expectedSourceHashes,
    timeZone: TIME_ZONE,
    packages: ['loot-core', 'desktop-client'],
    plannedIDs: CASES.map(item => item.id),
    execution: "Loot-core runner: a synthetic budget seeded through db functions on an offline in-memory SQLite database; a write case sends notes-save as the notes modal does (nothing when the text is unchanged) and records the CRDT messages and the notes rows; a read case records the AQL read useNotes runs and notes-get. Desktop-client runner: Actual's own NotesButton rendered with the read case's rows as its query data, recording whether it shows the note as present.",
    scope: 'synthetic local behavior only; no server round trip',
    normalization: [
      'write cases record handlerCall (null when the modal sends nothing), messages (every CRDT message in order), writes (the net cell writes) and the notes rows after',
      'read cases record the stored note, the rows of the AQL read, the notes-get answer and hasNotes as the rendered NotesButton shows it',
      'names, values and text are never normalized',
    ],
    async build({ runRunner }) {
      const raw = runRunner({
        packageRelative: 'packages/loot-core',
        template: 'write-runner.template',
        runnerName: 'budget-notes.test.ts',
        plan: { world: WORLD, cases: CASES },
        dataDirectory: true,
      });
      const reads = raw.filter(record => record.aqlRows !== undefined);
      const buttons = runRunner({
        packageRelative: 'packages/desktop-client',
        template: 'button-runner.template',
        runnerName: 'budget-notes-button.test.tsx',
        plan: {
          cases: reads.map(record => ({
            id: record.id,
            noteID: CASES.find(item => item.id === record.id).input.target.noteID,
            aqlRows: record.aqlRows,
          })),
        },
      });
      const hasNotes = new Map(buttons.map(entry => [entry.id, entry.hasNotes]));
      const records = raw.map((record, index) => {
        const planned = CASES[index];
        const output = { id: record.id, kind: planned.kind, input: planned.input, before: record.before };
        if (planned.kind === 'read') {
          if (!hasNotes.has(record.id)) throw new Error(`${record.id}: the button runner recorded nothing`);
          Object.assign(output, { aqlRows: record.aqlRows, notesGet: record.notesGet, hasNotes: hasNotes.get(record.id) });
        } else {
          const last = new Map();
          for (const message of record.messages) last.set(JSON.stringify([message.dataset, message.row, message.column]), message);
          Object.assign(output, {
            handlerCall: record.handlerCall,
            ...(record.handlerError === undefined ? {} : { handlerError: record.handlerError }),
            messages: record.messages,
            writes: [...last.values()].sort((a, b) => JSON.stringify([a.dataset, a.row, a.column]).localeCompare(JSON.stringify([b.dataset, b.row, b.column]))),
            notes: record.after.notes,
          });
        }
        return withNormalizedIDs(output);
      });
      return records;
    },
  });
}
