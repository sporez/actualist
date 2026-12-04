#!/usr/bin/env node

// Checks the committed BudgetAmountText fixture without an oracle: manifest pins, helper and generator
// hashes, case identity against cases.mjs, and the recorded shape of every case. Regeneration is
// generate.mjs.
import { verifyFixture } from '../parity/lib/oracle-harness.mjs';
import { CASES, TIME_ZONE } from './cases.mjs';
import { helperPaths } from './generate.mjs';

verifyFixture({
  scriptUrl: import.meta.url,
  label: 'budget-amount-text',
  fixtureName: 'BudgetAmountText',
  contractName: 'budget-amount-text-contract.json',
  manifestName: 'budget-amount-text-manifest.json',
  helperPaths,
  cases: CASES,
  timeZone: TIME_ZONE,
  checkRecord(record, _planned, note) {
    for (const field of ['month', 'currentMonth', 'summaryText', 'label', 'amountText']) {
      if (typeof record[field] !== 'string') note(`${field} is missing`);
    }
  },
});
