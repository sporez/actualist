// The cleanup-groups plan: each case is a set of categories' stored cleanup definitions over one
// seed world of cleanup groups, and the question "which groups does Actual tombstone as orphans?".
// Pure input, no expectations. Sources are listed in README.md.
export const TIME_ZONE = 'UTC';

export const WORLD = {
  categoryGroups: [{ id: 'grp-bills', name: 'Bills' }],
  categories: [
    { id: 'cat-a', name: 'Rent', group: 'grp-bills' },
    { id: 'cat-b', name: 'Power', group: 'grp-bills' },
    { id: 'cat-gone', name: 'Retired', group: 'grp-bills', deleted: true },
  ],
  // Live groups, one already tombstoned.
  cleanupGroups: [
    { id: 'cg-used', name: 'Used', tombstone: 0 },
    { id: 'cg-spare', name: 'Spare', tombstone: 0 },
    { id: 'cg-other', name: 'Other', tombstone: 0 },
    { id: 'cg-dead', name: 'Dead', tombstone: 1 },
  ],
};

const entries = (...groupIDs) => JSON.stringify(groupIDs.map(groupId => ({ type: 'source', groupId })));
const orphan = (id, description, defs) => ({ id, kind: 'orphan', input: { description, defs } });

export const CASES = [
  orphan('none-defined', 'no category has a cleanup definition', {}),
  orphan('referenced-by-live', 'a live category references one group', { 'cat-a': entries('cg-used') }),
  orphan('referenced-by-two', 'two live categories reference two groups', { 'cat-a': entries('cg-used'), 'cat-b': entries('cg-other') }),
  orphan('shared-reference', 'two categories reference the same group', { 'cat-a': entries('cg-used'), 'cat-b': entries('cg-used') }),
  orphan('one-category-two-groups', 'one definition lists two groups', { 'cat-a': entries('cg-used', 'cg-other') }),
  orphan('referenced-by-deleted-category', 'only a deleted category references the group', { 'cat-gone': entries('cg-used') }),
  orphan('deleted-and-live-reference', 'a deleted and a live category reference different groups', { 'cat-gone': entries('cg-used'), 'cat-a': entries('cg-other') }),
  orphan('tombstoned-group-referenced', 'a live category references an already deleted group', { 'cat-a': entries('cg-dead') }),
  orphan('unknown-group-referenced', 'a live category references a group that has no row', { 'cat-a': entries('cg-nowhere') }),
  orphan('entry-without-group', 'a definition entry without a group id', { 'cat-a': JSON.stringify([{ type: 'sink' }]) }),
  orphan('empty-group-id', 'a definition entry with an empty group id', { 'cat-a': JSON.stringify([{ type: 'source', groupId: '' }]) }),
  orphan('null-group-id', 'a definition entry with a null group id', { 'cat-a': JSON.stringify([{ type: 'source', groupId: null }]) }),
  orphan('empty-array', 'an empty definition list', { 'cat-a': '[]' }),
  orphan('invalid-json', 'a live category with text that is not JSON', { 'cat-a': 'not json' }),
  orphan('empty-text', 'a live category with an empty definition', { 'cat-a': '' }),
  orphan('invalid-json-with-other-reference', 'invalid JSON beside a valid reference', { 'cat-a': 'not json', 'cat-b': entries('cg-used') }),
  orphan('invalid-json-on-deleted-category', 'a deleted category with text that is not JSON', { 'cat-gone': 'not json', 'cat-a': entries('cg-used') }),
  orphan('json-object-not-list', 'a definition that is an object, not a list', { 'cat-a': JSON.stringify({ groupId: 'cg-used' }) }),
  {
    id: 'resolve-new-name', kind: 'resolve', input: { description: 'a new cleanup group name', name: 'Brand New' },
  },
  {
    id: 'resolve-trimmed-existing', kind: 'resolve', input: { description: 'an existing name with other case and padding', name: '  USED ' },
  },
  {
    id: 'resolve-revives-deleted', kind: 'resolve', input: { description: 'the name of a deleted group', name: 'dead' },
  },
  {
    id: 'resolve-empty-name', kind: 'resolve', input: { description: 'a blank name', name: '   ' },
  },
];
