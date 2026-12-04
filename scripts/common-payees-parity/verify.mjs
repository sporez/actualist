#!/usr/bin/env node

// Checks the committed CommonPayees fixture without an oracle: manifest pins, helper and generator
// hashes, case identity against cases.mjs, and the recorded shape of every case. Regeneration is
// generate.mjs.
import { verifyFixture } from '../parity/lib/oracle-harness.mjs';
import { CASES, TIME_ZONE } from './cases.mjs';
import { helperPaths } from './generate.mjs';

verifyFixture({
  scriptUrl: import.meta.url,
  label: 'common-payees',
  fixtureName: 'CommonPayees',
  contractName: 'common-payees-contract.json',
  manifestName: 'common-payees-manifest.json',
  helperPaths,
  cases: CASES,
  timeZone: TIME_ZONE,
  oracleOnlyIDs: ['favorite-ignored'],
  checkRecord(record, _planned, note) {
    if (!Array.isArray(record.common) || !record.common.every(entry => typeof entry.id === 'string')) note('common is malformed');
    if (!Array.isArray(record.listed)) note('listed is missing');
    for (const table of ['accounts', 'payees', 'payee_mapping', 'transactions']) {
      if (!Array.isArray(record.world?.[table])) note(`world.${table} is missing`);
    }
    if (record.common?.length > 10) note('more than ten common payees');
  },
});
