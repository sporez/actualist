#!/usr/bin/env node

// Checks the committed BudgetNotes fixture without an oracle: manifest pins, helper and generator
// hashes, case identity against cases.mjs, and the recorded shape of every case. Regeneration is
// generate.mjs.
import { verifyFixture } from '../parity/lib/oracle-harness.mjs';
import { CASES, TIME_ZONE } from './cases.mjs';
import { helperPaths } from './generate.mjs';

verifyFixture({
  scriptUrl: import.meta.url,
  label: 'budget-notes',
  fixtureName: 'BudgetNotes',
  contractName: 'budget-notes-contract.json',
  manifestName: 'budget-notes-manifest.json',
  helperPaths,
  cases: CASES,
  timeZone: TIME_ZONE,
  checkRecord(record, planned, note) {
    for (const table of ['accounts', 'category_groups', 'categories', 'notes']) {
      if (!Array.isArray(record.before?.[table])) note(`before.${table} is missing`);
    }
    if (planned.kind === 'read') {
      if (typeof record.hasNotes !== 'boolean') note('hasNotes is missing');
      if (!Array.isArray(record.aqlRows)) note('aqlRows is missing');
      return;
    }
    if (record.handlerCall !== null && record.handlerCall?.method !== 'notes-save') note('handlerCall is malformed');
    if (!Array.isArray(record.messages) || !Array.isArray(record.writes) || !Array.isArray(record.notes)) note('write observation is missing');
    if (record.handlerCall === null && record.messages?.length !== 0) note('no call was sent but messages were written');
  },
});
