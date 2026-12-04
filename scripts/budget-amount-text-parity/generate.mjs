#!/usr/bin/env node

// Generates the budget-amount-text fixture from Actual's own mobile budget header at the pinned release.
// Usage and flow: README.md.
import { pathToFileURL } from 'node:url';
import { generateFixture } from '../parity/lib/oracle-harness.mjs';
import { CASES, TIME_ZONE } from './cases.mjs';

export const helperPaths = [
  'scripts/budget-amount-text-parity/cases.mjs',
  'scripts/budget-amount-text-parity/header-runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
  'scripts/parity/lib/oracle-harness.mjs',
];
// Pinned in the generator: a different Actual source fails before anything is written.
const expectedSourceHashes = {
  'packages/desktop-client/src/components/mobile/budget/BudgetTable.tsx':
    '666f15f256d50d05582581341a591c339b5ac6355b1bc725e4f6e27f279a3993',
  'packages/desktop-client/src/spreadsheet/bindings.ts':
    '369829fef24616bc76cf6a4b664ef5286ac53940aabdf2d5e6779f6dc593265f',
  'packages/desktop-client/src/hooks/useFormat.ts':
    '9d4634120e54d6fc18330b7f1a941974739d1d3ec033521de7e1affe6e1b7a20',
  'packages/loot-core/src/shared/util.ts':
    '9ea3252854b0cc2f9f237cd9a2fa9b2e23fa856921ce5841cb0b44141a0a6dd1',
  'packages/loot-core/src/shared/months.ts':
    '7fb8010b085fb87c0dfcd09f24acc1d7d5ec958e7981b2a335917491328a2aa5',
};
// The labels Actual's header can show for the two budget types; the generator only locates one in the
// text the component rendered. A header with none of them fails the run.
const LABELS = ['Overbudgeted', 'To Budget', 'Projected savings', 'Overspent', 'Saved'];

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  await generateFixture({
    scriptUrl: import.meta.url,
    label: 'budget-amount-text',
    fixtureName: 'BudgetAmountText',
    contractName: 'budget-amount-text-contract.json',
    manifestName: 'budget-amount-text-manifest.json',
    helperPaths,
    expectedSourceHashes,
    timeZone: TIME_ZONE,
    packages: ['desktop-client'],
    plannedIDs: CASES.map(item => item.id),
    execution: "Actual's own mobile BudgetTable rendered under vitest with the real providers, synced preferences (budget type, number format, Hide decimal places) and number-format global of the case; only the sheet-value hook is replaced, answering the case's To Budget (envelope) or Total Saved and Projected savings (tracking) binding by name. The header's summary button is read for its label and amount text.",
    scope: 'synthetic rendered-component behavior only; no server round trip',
    normalization: [
      'a case records the month rendered and the current month, the header summary button text, and label and amountText: the label is the first of the known header labels in that text and amountText is the rest, trimmed',
      'amounts are integer minor units; the amount text is exactly what the component printed',
    ],
    async build({ runRunner }) {
      const raw = runRunner({
        packageRelative: 'packages/desktop-client',
        template: 'header-runner.template',
        runnerName: 'budget-amount-text.test.tsx',
        plan: { cases: CASES },
      });
      return raw.map((record, index) => {
        const summary = record.summaryText ?? '';
        const label = LABELS.find(candidate => summary.startsWith(candidate));
        if (!label) throw new Error(`${record.id}: no known label at the start of "${summary}"`);
        return {
          id: record.id,
          kind: CASES[index].kind,
          input: CASES[index].input,
          month: record.month,
          currentMonth: record.currentMonth,
          summaryText: summary,
          label,
          amountText: summary.slice(label.length).trim(),
        };
      });
    },
  });
}
