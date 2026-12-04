#!/usr/bin/env node

// Checks the committed UncategorizedCount fixture without an oracle: manifest pins, helper and
// generator hashes, case identity against cases.mjs, and the recorded shape of every case.
// Regeneration is generate.mjs.
import { verifyFixture } from '../parity/lib/oracle-harness.mjs';
import { CASES, TIME_ZONE } from './cases.mjs';
import { helperPaths } from './generate.mjs';

verifyFixture({
  scriptUrl: import.meta.url,
  label: 'uncategorized-count',
  fixtureName: 'UncategorizedCount',
  contractName: 'uncategorized-count-contract.json',
  manifestName: 'uncategorized-count-manifest.json',
  helperPaths,
  cases: CASES,
  timeZone: TIME_ZONE,
  oracleOnlyIDs: ['total-balance'],
  checkContract(contract, note) {
    if (!Array.isArray(contract.world?.accounts)) note('world.accounts is missing');
  },
  checkRecord(record, planned, note) {
    if (planned.kind === 'total') {
      if (typeof record.value !== 'number') note('total value is not a number');
      return;
    }
    if (typeof record.counted !== 'number') note('counted is missing');
    if (typeof record.listedMobile !== 'boolean' || typeof record.listedDesktop !== 'boolean') note('list membership is missing');
    if (record.stored === null) note('the seeded row was not stored');
  },
});
