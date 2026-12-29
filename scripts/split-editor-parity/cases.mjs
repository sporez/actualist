// The pure plan: one shared synthetic world and the split editor cases. It decides no expected
// outcome; generate.mjs records what Actual does with each case.

export const TIME_ZONE = 'UTC';
export const DATE = '2026-08-15';

export const WORLD = {
  accounts: [
    { id: 'acct-checking', name: 'Checking', offbudget: false },
    { id: 'acct-savings', name: 'Savings', offbudget: false },
    { id: 'acct-brokerage', name: 'Brokerage', offbudget: true },
  ],
  categoryGroups: [
    { id: 'group-spend', name: 'Spending', isIncome: false },
    { id: 'group-income', name: 'Earnings', isIncome: true },
  ],
  categories: [
    { id: 'cat-food', name: 'Food', group: 'group-spend' },
    { id: 'cat-fun', name: 'Fun', group: 'group-spend' },
    { id: 'cat-home', name: 'Home', group: 'group-spend' },
    // A user's own category whose name is also the label of a row without one.
    { id: 'cat-uncategorized', name: 'Uncategorized', group: 'group-spend' },
    { id: 'cat-income', name: 'Salary', group: 'group-income' },
  ],
  payees: [
    { id: 'payee-shop', name: 'Shop', transferAccount: null },
    { id: 'payee-cafe', name: 'Cafe', transferAccount: null },
    { id: 'payee-market', name: 'Market', transferAccount: null },
    { id: 'payee-to-checking', name: '', transferAccount: 'acct-checking' },
    { id: 'payee-to-savings', name: '', transferAccount: 'acct-savings' },
    { id: 'payee-to-brokerage', name: '', transferAccount: 'acct-brokerage' },
  ],
};

const BASE = {
  account: 'acct-checking',
  date: DATE,
  amount: -10000,
  payee: null,
  category: null,
  notes: null,
  cleared: false,
  reconciled: false,
  sort_order: 1000,
};

const transferPayeeFor = account => WORLD.payees.find(payee => payee.transferAccount === account).id;
const accountOfTransferPayee = payee => WORLD.payees.find(item => item.id === payee)?.transferAccount ?? null;

// The other leg of a seeded transfer row, as Actual links the two.
function pairLeg(row, id) {
  return {
    id,
    account: accountOfTransferPayee(row.payee),
    date: row.date,
    amount: -row.amount,
    payee: transferPayeeFor(row.account),
    category: null,
    notes: row.notes ?? null,
    cleared: false,
    reconciled: false,
    sort_order: 900,
    transfer_id: row.id,
  };
}

function plain(overrides = {}) {
  const { pairCategory, ...fields } = overrides;
  const row = { ...BASE, id: 'txn', payee: 'payee-shop', category: 'cat-food', notes: 'weekly', ...fields };
  if (!accountOfTransferPayee(row.payee)) return [row];
  const pair = pairLeg(row, 'txn-pair');
  return [{ ...row, transfer_id: pair.id }, { ...pair, category: pairCategory ?? null }];
}

// A stored split: the parent (its error is computed by Actual's recalculateSplit when seeded), its
// splits `kid-1`, `kid-2`, ... and the other leg of each split that is a transfer.
function split(children, overrides = {}) {
  const parent = { ...BASE, id: 'txn', notes: 'parent note', is_parent: true, ...overrides };
  const rows = [parent];
  children.forEach((child, index) => {
    const row = {
      id: `kid-${index + 1}`,
      account: parent.account,
      date: parent.date,
      payee: null,
      category: null,
      notes: null,
      cleared: parent.cleared,
      reconciled: parent.reconciled,
      sort_order: -(index + 1),
      is_child: true,
      parent_id: parent.id,
      ...child,
    };
    if (accountOfTransferPayee(row.payee)) {
      const pair = pairLeg(row, `${row.id}-pair`);
      rows.push({ ...row, transfer_id: pair.id }, pair);
    } else {
      rows.push(row);
    }
  });
  return rows;
}

const kid = (amount, payee = null, category = null, extra = {}) => ({ amount, payee, category, ...extra });
const cafeFood = amount => kid(amount, 'payee-cafe', 'cat-food', { notes: 'first' });
const marketFun = amount => kid(amount, 'payee-market', 'cat-fun', { notes: 'second' });
const shopHome = amount => kid(amount, 'payee-shop', 'cat-home');
const toSavings = amount => kid(amount, 'payee-to-savings');

// Steps. `index` names a split by its position in the editor at that moment.
const splitStep = { op: 'split' };
const addSplit = { op: 'addSplit' };
const amount = (index, value) => ({ op: 'childAmount', index, value });
const category = (index, value) => ({ op: 'childCategory', index, value });
const payee = (index, value) => ({ op: 'childPayee', index, value });
const notes = (index, value) => ({ op: 'childNotes', index, value });
const remove = index => ({ op: 'deleteChild', index });
const parentPayee = value => ({ op: 'parentPayee', value });
const parentCategory = value => ({ op: 'parentCategory', value });
const parentNotes = value => ({ op: 'parentNotes', value });
const account = value => ({ op: 'account', value });
const cleared = value => ({ op: 'cleared', value });
const save = { op: 'save' };
const deleteTransaction = { op: 'deleteTransaction' };
const fill = (first, second) => [amount(0, first), amount(1, second)];

const mobile = (id, rows, steps, description) => ({ id, client: 'mobile', rows, newTransaction: null, steps, description });
const adding = (id, newTransaction, steps, description) => ({ id, client: 'mobile', rows: [], newTransaction, steps, description });
const desktop = (id, rows, ids, description) => ({
  id, client: 'desktop', rows, newTransaction: null, steps: [{ op: 'batchDelete', ids }], description,
});

const newCategorized = { amount: -10000, account: 'acct-checking', payee: 'payee-shop', category: 'cat-food', notes: 'new one' };
const newBare = { amount: -10000, account: 'acct-checking', payee: null, category: null, notes: '' };

export const CASES = [
  // Splitting a stored transaction.
  mobile('convert-categorized', plain(), [splitStep, ...fill(-6000, -4000), category(1, 'cat-fun'), save],
    'A categorized transaction with a payee and a note is split.'),
  mobile('convert-without-category-or-payee', plain({ payee: null, category: null, notes: null }),
    [splitStep, amount(0, -10000), save], 'An empty transaction is split; the second split stays zero.'),
  mobile('convert-partial-remaining', plain(), [splitStep, amount(0, -2500)], 'One split filled with part of the total.'),
  mobile('convert-over-allocated', plain(), [splitStep, amount(0, -12000)], 'One split larger than the total.'),
  mobile('convert-save-unbalanced', plain(), [splitStep, amount(0, -6000), save],
    'Saving is tried while the splits do not add up.'),
  mobile('convert-inflow', plain({ amount: 10000, category: 'cat-income' }), [splitStep, ...fill(6000, 4000), save],
    'A deposit is split.'),
  mobile('convert-cleared', plain({ cleared: true }), [splitStep, ...fill(-6000, -4000), save], 'A cleared transaction is split.'),
  mobile('convert-reconciled', plain({ cleared: true, reconciled: true }), [splitStep, ...fill(-6000, -4000), save],
    'A reconciled transaction is split.'),
  mobile('convert-starting-balance', plain({ starting_balance_flag: true }), [splitStep, ...fill(-6000, -4000), save],
    'A starting balance row is split.'),
  mobile('convert-off-budget', plain({ account: 'acct-brokerage', category: null }), [splitStep, ...fill(-6000, -4000), save],
    'A transaction in an off-budget account is split.'),
  mobile('convert-transfer-on-budget', plain({ payee: 'payee-to-savings', category: null }),
    [splitStep, ...fill(-6000, -4000), save], 'A transfer between on-budget accounts is split.'),
  mobile('convert-transfer-cross-budget', plain({ payee: 'payee-to-brokerage' }),
    [splitStep, ...fill(-6000, -4000), save], 'A categorized transfer to an off-budget account is split.'),

  // Splitting while adding.
  adding('new-split-categorized', newCategorized, [splitStep, ...fill(-6000, -4000), category(1, 'cat-fun'), save],
    'A new categorized transaction is split before it is added.'),
  adding('new-split-without-category-or-payee', newBare, [splitStep, ...fill(-6000, -4000), save],
    'A new empty transaction is split before it is added.'),
  adding('new-split-zero-amount', { ...newBare, amount: 0 }, [], 'A new transaction with no amount yet.'),

  // Adding splits.
  mobile('add-third-after-convert', plain(), [splitStep, ...fill(-3000, -3000), addSplit, amount(2, -4000), save],
    'A third split added right after splitting a stored transaction.'),
  adding('add-third-new-transaction', newCategorized, [splitStep, ...fill(-3000, -3000), addSplit, amount(2, -4000), save],
    'A third split added while adding a transaction.'),
  mobile('add-to-stored-split', split([cafeFood(-6000), marketFun(-3000)]), [addSplit, amount(2, -1000), save],
    'A split added to a stored split that does not add up.'),
  mobile('add-to-single-child-split', split([cafeFood(-6000)]), [addSplit, amount(1, -4000), save],
    'A split added to a stored split with one split.'),
  mobile('add-after-deleting-middle-child', split([cafeFood(-5000), marketFun(-2000), shopHome(-1000)]),
    [remove(1), addSplit, amount(2, -4000), save], 'A split added after the middle split was deleted.'),
  mobile('add-to-reordered-split',
    split([{ ...cafeFood(-6000), sort_order: -10 }, { ...marketFun(-3000), sort_order: -20 }]),
    [addSplit, amount(2, -1000), save], 'A split added where the stored sort orders are not -1, -2.'),
  mobile('add-after-child-without-payee', split([cafeFood(-6000), kid(-3000, null, 'cat-fun')], { payee: 'payee-shop' }),
    [addSplit, amount(2, -1000), save], 'The last split has no payee and the parent has one.'),
  mobile('add-after-transfer-child', split([cafeFood(-6000), toSavings(-3000)]), [addSplit, amount(2, -1000), save],
    'The last split is a transfer.'),
  mobile('add-to-reconciled-split', split([cafeFood(-6000), marketFun(-3000)], { cleared: true, reconciled: true }),
    [addSplit, amount(2, -1000), save], 'A split added to a reconciled split.'),

  // Deleting splits.
  mobile('delete-zero-child-of-three', split([cafeFood(-6000), marketFun(-4000), shopHome(0)]), [remove(2), save],
    'An empty third split is deleted.'),
  mobile('delete-child-of-three-unbalanced', split([cafeFood(-5000), marketFun(-3000), shopHome(-2000)]), [remove(1)],
    'One of three splits is deleted and the rest no longer add up.'),
  mobile('delete-child-of-three-then-rebalance', split([cafeFood(-5000), marketFun(-3000), shopHome(-2000)]),
    [remove(1), amount(1, -5000), save], 'One of three splits is deleted, then another takes the difference.'),
  mobile('delete-zero-child-of-two', split([cafeFood(-10000), marketFun(0)]), [remove(1), save],
    'The empty one of two splits is deleted, leaving a split that adds up.'),
  mobile('delete-child-of-two-unbalanced', split([cafeFood(-6000), marketFun(-4000)]), [remove(0)],
    'The first of two splits is deleted.'),
  mobile('delete-child-of-two-then-rebalance', split([cafeFood(-6000), marketFun(-4000)]), [remove(0), amount(0, -10000), save],
    'The first of two splits is deleted and the other takes the whole amount.'),
  mobile('delete-child-after-convert', plain(), [splitStep, remove(1)], 'One split is deleted right after splitting.'),
  mobile('delete-both-children-after-convert', plain(), [splitStep, remove(1), remove(0), save],
    'Both splits are deleted right after splitting.'),
  mobile('delete-only-child', split([cafeFood(-10000)]), [remove(0), save], 'The only split is deleted.'),
  mobile('delete-only-child-unbalanced', split([cafeFood(-4000)]), [remove(0), save],
    'The only split, smaller than the total, is deleted.'),
  mobile('delete-all-three-children', split([cafeFood(-5000), marketFun(-3000), shopHome(-2000)]),
    [remove(2), remove(1), remove(0), save], 'Every split is deleted, last first.'),
  adding('delete-child-new-transaction', newCategorized, [splitStep, remove(1), amount(0, -10000), save],
    'A split is deleted while adding a transaction, then the transaction is added.'),
  mobile('delete-transfer-child-of-three', split([cafeFood(-6000), toSavings(-4000), shopHome(0)]),
    [remove(1), amount(1, -4000), save], 'A transfer split is deleted from three.'),
  mobile('delete-transfer-child-of-two', split([cafeFood(-10000), toSavings(0)]), [remove(1), save],
    'A transfer split is deleted from two.'),
  mobile('delete-child-of-reconciled-split',
    split([cafeFood(-6000), marketFun(-4000), shopHome(0)], { cleared: true, reconciled: true }),
    [remove(2), save], 'A split of a reconciled split is deleted.'),

  // Deleting the whole transaction.
  mobile('delete-transaction-split', split([cafeFood(-6000), marketFun(-4000)]), [deleteTransaction], 'A split is deleted.'),
  mobile('delete-transaction-split-with-transfer-child', split([cafeFood(-6000), toSavings(-4000)]), [deleteTransaction],
    'A split holding a transfer is deleted.'),
  mobile('delete-transaction-reconciled-split', split([cafeFood(-6000), marketFun(-4000)], { cleared: true, reconciled: true }),
    [deleteTransaction], 'A reconciled split is deleted.'),
  mobile('delete-transaction-unbalanced-split', split([cafeFood(-6000), marketFun(-1000)]), [deleteTransaction],
    'A split that does not add up is deleted.'),

  // Parent changes while split.
  mobile('parent-payee-change-fills-empty', split([cafeFood(-6000), kid(-3000, null, 'cat-fun'), shopHome(-1000)]),
    [parentPayee('payee-market'), save], 'A payee chosen on a split whose parent had none.'),
  mobile('parent-payee-change-inherited',
    split([kid(-6000, 'payee-shop', 'cat-food'), cafeFood(-4000)], { payee: 'payee-shop' }),
    [parentPayee('payee-market'), save], 'The parent payee changes; one split shares it.'),
  mobile('parent-payee-to-transfer', split([cafeFood(-6000), shopHome(-4000)]), [parentPayee('payee-to-savings'), save],
    'A transfer payee is chosen on a split.'),
  mobile('convert-then-parent-transfer', plain(), [splitStep, ...fill(-6000, -4000), parentPayee('payee-to-savings'), save],
    'A transfer payee is chosen right after splitting a stored transaction.'),
  adding('new-split-parent-transfer', newCategorized, [splitStep, ...fill(-6000, -4000), parentPayee('payee-to-savings'), save],
    'A transfer payee is chosen on a split while adding it.'),
  mobile('convert-then-parent-payee', plain(), [splitStep, ...fill(-6000, -4000), parentPayee('payee-market'), save],
    'Another payee is chosen right after splitting a stored transaction.'),
  adding('new-split-parent-payee', newCategorized, [splitStep, ...fill(-6000, -4000), parentPayee('payee-market'), save],
    'Another payee is chosen on a split while adding it.'),
  mobile('parent-account-change', split([cafeFood(-6000), marketFun(-4000)]), [account('acct-savings'), save],
    'A split moves to another on-budget account.'),
  mobile('parent-account-to-off-budget', split([cafeFood(-6000), marketFun(-4000)]), [account('acct-brokerage'), save],
    'A split moves to an off-budget account.'),
  mobile('off-budget-split-edit-notes',
    split([kid(-6000, 'payee-cafe'), kid(-4000, 'payee-market')], { account: 'acct-brokerage' }),
    [parentNotes('changed'), save], 'The note of a split in an off-budget account is edited.'),
  mobile('parent-notes-edit', split([cafeFood(-6000), marketFun(-4000)]), [parentNotes('changed'), save],
    'The note of a split is edited.'),
  mobile('parent-cleared-then-add', split([cafeFood(-6000), marketFun(-3000)]),
    [cleared(true), addSplit, amount(2, -1000), save], 'A split is marked cleared, then given another split.'),

  // A transaction that is not split, in a budget with a category named Uncategorized.
  mobile('notes-edit-without-category', plain({ category: null }), [parentNotes('changed'), save],
    'The note of a transaction without a category is edited.'),
  mobile('category-named-uncategorized-chosen', plain({ category: null }), [parentCategory('cat-uncategorized'), save],
    'The category named Uncategorized is chosen.'),

  // Split changes, including transfers.
  mobile('child-transfer-on-new-split', plain(), [splitStep, ...fill(-6000, -4000), payee(1, 'payee-to-savings'), save],
    'A new split is made a transfer.'),
  mobile('child-transfer-on-stored-child', split([cafeFood(-6000), marketFun(-4000)]), [payee(1, 'payee-to-savings'), save],
    'A stored split is made a transfer.'),
  mobile('child-transfer-same-day-destination',
    [...split([cafeFood(-6000), marketFun(-4000)]), ...plain({ id: 'earlier', account: 'acct-savings' })],
    [payee(1, 'payee-to-savings'), save], 'A split becomes a transfer to an account with another transaction that day.'),
  mobile('child-transfer-removed', split([cafeFood(-6000), toSavings(-4000)]), [payee(1, 'payee-market'), save],
    'A transfer split gets an ordinary payee.'),
  mobile('child-cross-budget-transfer', split([cafeFood(-6000), marketFun(-4000)]),
    [payee(1, 'payee-to-brokerage'), save], 'A categorized split is made a transfer to an off-budget account.'),
  mobile('child-notes-set-and-cleared', split([cafeFood(-6000), marketFun(-4000)]),
    [notes(0, 'changed'), notes(1, ''), save], 'One split note is changed and one cleared.'),
  mobile('child-category-cleared', split([cafeFood(-6000), marketFun(-4000)]), [category(0, null), save],
    'A split category is cleared.'),
  mobile('child-payee-cleared', split([cafeFood(-6000), marketFun(-4000)]), [payee(0, null), save], 'A split payee is cleared.'),

  // The desktop register deletes selected rows and saves the whole change at once.
  desktop('desktop-delete-child-of-three', split([cafeFood(-5000), marketFun(-3000), shopHome(-2000)]), ['kid-2'],
    'One of three splits is deleted from the register.'),
  desktop('desktop-delete-child-of-two', split([cafeFood(-6000), marketFun(-4000)]), ['kid-1'],
    'One of two splits is deleted from the register.'),
  desktop('desktop-delete-only-child', split([cafeFood(-10000)]), ['kid-1'], 'The only split is deleted from the register.'),
  desktop('desktop-delete-transfer-child', split([cafeFood(-6000), toSavings(-4000), shopHome(0)]), ['kid-2'],
    'A transfer split is deleted from the register.'),
  desktop('desktop-delete-child-of-reconciled-split',
    split([cafeFood(-6000), marketFun(-4000)], { cleared: true, reconciled: true }), ['kid-2'],
    'A split of a reconciled split is deleted from the register.'),
  desktop('desktop-delete-parent', split([cafeFood(-6000), toSavings(-4000)]), ['txn'], 'A split is deleted from the register.'),
];

// Planned saves the mobile page does not offer (it shows the split footer instead).
export const SAVE_NOT_OFFERED = ['convert-save-unbalanced'];

// Cases the Swift replay does not run, with the reason.
export const ORACLE_ONLY = [
  {
    id: 'new-split-zero-amount',
    reason: "records what Actual's mobile editor offers before an amount is entered (no Split button). Actualist offers Split there too, but cannot save a transaction without an amount, so there is no stored result to compare.",
  },
  {
    id: 'child-payee-cleared',
    reason: "Actualist's split payee picker has no 'No payee' choice (TransactionEditorView.childPayeePicker passes no clear action), so a split's payee cannot be emptied.",
  },
];
