#!/usr/bin/env node

// Checks the committed CleanupGroups fixture without an oracle: manifest pins, helper and generator
// hashes, case identity against cases.mjs, and the recorded shape of every case. Regeneration is
// generate.mjs.
import { verifyFixture } from '../parity/lib/oracle-harness.mjs';
import { CASES, TIME_ZONE } from './cases.mjs';
import { helperPaths } from './generate.mjs';

verifyFixture({
  scriptUrl: import.meta.url,
  label: 'cleanup-groups',
  fixtureName: 'CleanupGroups',
  contractName: 'cleanup-groups-contract.json',
  manifestName: 'cleanup-groups-manifest.json',
  helperPaths,
  cases: CASES,
  timeZone: TIME_ZONE,
  oracleOnlyIDs: CASES.filter(item => item.kind === 'resolve').map(item => item.id),
  checkRecord(record, _planned, note) {
    for (const stage of ['before', 'after']) {
      for (const table of ['category_groups', 'categories', 'cleanup_groups']) {
        if (!Array.isArray(record[stage]?.[table])) note(`${stage}.${table} is missing`);
      }
    }
  },
});
