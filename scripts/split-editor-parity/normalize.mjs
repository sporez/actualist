// Turns the raw run records into the fixture's comparison form: what the page showed becomes ids
// and integer minor units, stored rows are keyed by id, and ids a run minted are renamed by role.
// It changes no amount, flag or sort order, and decides no expected outcome.

const TRANSFER_TITLE = /^Transfer (?:to|from) (.+)$/;
const PAYEE_PLACEHOLDERS = new Set(['', 'Who did you pay?', 'Who paid you?']);

function cents(textValue, context) {
  const number = Number(String(textValue).replace(/[,\s]/g, '').replace('−', '-'));
  if (!Number.isFinite(number)) throw new Error(`${context}: not an amount: ${textValue}`);
  return Math.round(number * 100);
}

export function normalizer(world) {
  const payeeByName = new Map(world.payees.filter(payee => !payee.transferAccount).map(payee => [payee.name, payee.id]));
  const accountByName = new Map(world.accounts.map(account => [account.name, account.id]));
  const categoryByName = new Map(world.categories.map(category => [category.name, category.id]));

  function payeeID(value, context) {
    if (PAYEE_PLACEHOLDERS.has(value)) return null;
    const transfer = TRANSFER_TITLE.exec(value);
    if (transfer) {
      const account = accountByName.get(transfer[1]);
      const payee = world.payees.find(item => item.transferAccount === account);
      if (!payee) throw new Error(`${context}: unknown transfer title ${value}`);
      return payee.id;
    }
    if (!payeeByName.has(value)) throw new Error(`${context}: unknown payee ${value}`);
    return payeeByName.get(value);
  }

  function categoryID(value, context) {
    if (value === '' || value === 'Select a category') return null;
    if (value === 'Transfer') return '@transfer';
    if (value === 'Off budget') return '@off-budget';
    if (!categoryByName.has(value)) throw new Error(`${context}: unknown category ${value}`);
    return categoryByName.get(value);
  }

  // The footer is the page's one split status: it shows the amount left while the splits do not
  // add up (signed as the total, so a positive value is still missing), and the save button
  // otherwise.
  function footer(value, context) {
    const add = /Add new split - (\S+) left/.exec(value);
    if (add) return { remaining: cents(add[1], context), offers: 'addSplit' };
    const left = /Amount left: (\S+)/.exec(value);
    if (left) return { remaining: cents(left[1], context), offers: 'fillEmptySplit' };
    if (/Save changes/.test(value)) return { remaining: 0, offers: 'save' };
    if (/Add transaction/.test(value)) return { remaining: 0, offers: 'add' };
    throw new Error(`${context}: unknown footer ${value}`);
  }

  function state(raw, context) {
    if (raw.closed) return { closed: true };
    const split = raw.splits.length > 0;
    const parentPayee = raw.parentPayee === 'Split' ? null : raw.parentPayee;
    return {
      closed: false,
      split,
      splits: raw.splits.map(item => {
        const magnitude = item.amountText === '' ? 0 : Math.abs(cents(item.amountText, context));
        return {
          amount: item.negative && magnitude !== 0 ? -magnitude : magnitude,
          payee: payeeID(item.payee, context),
          category: categoryID(item.category, context),
          notes: item.notes,
        };
      }),
      payee: split && raw.parentPayee === 'Split' ? null : payeeID(parentPayee, context),
      category: split ? null : categoryID(raw.parentCategory ?? '', context),
      account: accountByName.get(raw.account) ?? null,
      ...footer(raw.footer, context),
      offersSplit: raw.offersSplit,
    };
  }

  function difference(error) {
    if (error === null || error === undefined || error === '') return null;
    const parsed = typeof error === 'string' ? JSON.parse(error) : error;
    return parsed === null ? null : parsed.difference;
  }

  // A parent's stored category is left out: Actual's views read it as null while the row is a
  // parent. A NULL and an empty note read the same. Deleted rows keep only their deletion.
  function row(raw, seededIDs) {
    if (raw.tombstone === 1) return { id: raw.id, tombstone: true };
    const isParent = raw.isParent === 1;
    const isChild = raw.isChild === 1;
    const newPair = !isChild && raw.transferred_id && !seededIDs.has(raw.id);
    return {
      id: raw.id,
      tombstone: false,
      account: raw.acct,
      date: raw.date,
      amount: raw.amount,
      payee: raw.description || null,
      category: isParent ? null : raw.category || null,
      notes: raw.notes ?? '',
      cleared: raw.cleared === 1,
      reconciled: raw.reconciled === 1,
      startingBalance: raw.starting_balance_flag === 1,
      isParent,
      isChild,
      parent: isChild ? raw.parent_id : null,
      transfer: raw.transferred_id || null,
      sortOrder: isChild ? raw.sort_order : newPair && raw.sort_order != null ? 'present' : null,
      error: isParent ? difference(raw.error) : null,
    };
  }

  // Ids a run minted: the added transaction is `txn`, its new splits `new-1`, `new-2`, ... in
  // stored order, and a new transfer's other leg `pair:<id of the row it links to>`.
  function rows(rawRows, seededIDs, context) {
    // The page sends a delete at once, also for a split it never stored; that leaves a row holding
    // only a deletion, which no read shows.
    const normalized = rawRows.map(raw => row(raw, seededIDs)).filter(item => !(item.tombstone && !seededIDs.has(item.id)));
    const names = new Map();
    const live = normalized.filter(item => !seededIDs.has(item.id));
    const added = live.filter(item => !item.isChild && !item.transfer);
    if (added.length > 1) throw new Error(`${context}: ${added.length} new unlinked rows`);
    if (added.length === 1) names.set(added[0].id, 'txn');
    live
      .filter(item => item.isChild)
      .sort(
        (left, right) =>
          right.sortOrder - left.sortOrder ||
          left.amount - right.amount ||
          String(left.payee).localeCompare(String(right.payee)),
      )
      .forEach((item, index) => names.set(item.id, `new-${index + 1}`));
    for (const item of live.filter(value => !value.isChild && value.transfer)) {
      names.set(item.id, `pair:${names.get(item.transfer) ?? item.transfer}`);
    }
    const rename = value => (value === null || value === undefined ? value : (names.get(value) ?? value));
    const result = {};
    for (const item of normalized) {
      const renamed = item.tombstone
        ? { ...item, id: rename(item.id) }
        : { ...item, id: rename(item.id), parent: rename(item.parent), transfer: rename(item.transfer) };
      result[renamed.id] = renamed;
    }
    return Object.fromEntries(Object.entries(result).sort(([left], [right]) => (left < right ? -1 : 1)));
  }

  return { state, rows };
}
