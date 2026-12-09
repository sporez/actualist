// The budget-notes plan: the seed world and every case's user input. Pure input, no expectations;
// the runners decide what Actual's UI sends and record what its handlers and components did.
// Sources are listed in README.md.
export const TIME_ZONE = 'UTC';

export const WORLD = {
  accounts: [{ id: 'acct-1', name: 'Checking' }],
  groups: [{ id: 'grp-food', name: 'Food' }],
  categories: [
    { id: 'cat-rent', name: 'Rent', group: 'grp-food' },
    { id: 'cat-gone', name: 'Gone', group: 'grp-food', deleted: true },
  ],
};

// Where a note lives. `noteID` is the id the Actual UI saves under (BudgetPage's category, group and
// month notes, AccountPage's account notes); `kind` and `entityID` name the same note for Actualist.
const targets = {
  category: { kind: 'category', entityID: 'cat-rent', noteID: 'cat-rent' },
  group: { kind: 'categoryGroup', entityID: 'grp-food', noteID: 'grp-food' },
  account: { kind: 'account', entityID: 'acct-1', noteID: 'account-acct-1' },
  month: { kind: 'budgetMonth', entityID: '2026-09', noteID: 'budget-2026-09' },
  deleted: { kind: 'category', entityID: 'cat-gone', noteID: 'cat-gone' },
  missing: { kind: 'category', entityID: 'cat-nowhere', noteID: 'cat-nowhere' },
};

// `stored`: the notes row before (null for no row). `typed`: the text Actual's notes editor holds when
// the user saves, which is the whole note. `userBody`: what the same edit leaves in Actualist's
// editor, which hides the lines it keeps for budget templates.
const write = (id, target, stored, typed, userBody = typed) => ({
  id, kind: 'write', input: { target: targets[target], stored, typed, userBody },
});

// `stored`: the notes row's note (null for no row).
const read = (id, stored) => ({
  id, kind: 'read', input: { target: targets.category, stored },
});

export const CASES = [
  write('write-category-new', 'category', null, 'Pay on the 1st'),
  write('write-category-replace', 'category', 'old', 'new'),
  write('write-group-new', 'group', null, 'Everyday food'),
  write('write-account-new', 'account', null, 'Joint account'),
  write('write-month-new', 'month', null, 'Vacation month'),
  write('write-clear-to-empty', 'category', 'old', ''),
  write('write-whitespace-only', 'category', 'old', '   '),
  write('write-empty-without-row', 'category', null, ''),
  write('write-trailing-newline', 'category', null, 'two lines\n'),
  write('write-padded', 'category', null, '  padded  '),
  write('write-crlf', 'category', null, 'a\r\nb'),
  write('write-unchanged', 'category', 'same', 'same'),
  write('write-template-edit', 'category', '#template 100\nRent', '#template 100\nRent due', 'Rent due'),
  write('write-template-between-lines', 'category', 'Rent\n#template 100\nMonthly', 'Rent due\n#template 100\nMonthly', 'Rent due\nMonthly'),
  write('write-template-only-clear', 'category', '#template 100', '', ''),
  write('write-template-line-removed', 'category', 'Rent\n#template 100', 'Rent', 'Rent'),
  write('write-goal-and-cleanup-kept', 'category', '#goal 500\nRent\n#cleanup source', '#goal 500\nRent due\n#cleanup source', 'Rent due'),
  write('write-template-typed', 'category', null, '#template 50', '#template 50'),
  write('write-deleted-category', 'deleted', null, 'note on a deleted category'),
  write('write-missing-category', 'missing', null, 'note on a missing category'),
  read('read-no-row', null),
  read('read-empty-text', ''),
  read('read-whitespace', '   '),
  read('read-newlines', '\n\n'),
  read('read-text', 'Rent is due on the 1st'),
  read('read-template-only', '#template 100'),
  read('read-text-and-template', 'Rent\n#template 100'),
];
