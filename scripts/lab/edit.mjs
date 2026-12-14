// One edit to a lab budget through Actual's own client, as a second client
// would make it (see README.md, "edit"). Names are looked up, so the caller
// needs no ids.
import * as api from '@harness/api';

const only = (rows, what) => {
  if (rows.length === 0) throw new Error(`no ${what}`);
  return rows[0];
};
const cents = text => {
  const value = Number(text);
  if (!Number.isInteger(value)) throw new Error(`"${text}" is not an amount in cents`);
  return value;
};
const category = async name => only((await api.getCategories()).filter(c => c.name === name), `category named "${name}"`);
const payee = async name => only((await api.getPayees()).filter(p => p.name === name), `payee named "${name}"`);
const account = async name => only((await api.getAccounts()).filter(a => a.name === name), `account named "${name}"`);

// [argument count, edit]; each edit returns the line to print.
const EDITS = {
  // The first rule that sets <category> sets <new category> instead.
  rule: [2, async (from, to) => {
    const [old, next] = [await category(from), await category(to)];
    const setsOld = a => a.op === 'set' && a.field === 'category' && a.value === old.id;
    const rule = only((await api.getRules()).filter(r => r.actions.some(setsOld)), `rule that sets "${from}"`);
    await api.updateRule({ ...rule, actions: rule.actions.map(a => (setsOld(a) ? { ...a, value: next.id } : a)) });
    return `rule sets "${to}" instead of "${from}"`;
  }],
  payee: [2, async (from, to) => {
    await api.updatePayee((await payee(from)).id, { name: to });
    return `payee "${from}" is now "${to}"`;
  }],
  // Creates the saved filter, or points an existing one at another payee.
  filter: [2, async (name, payeeName) => {
    const value = (await payee(payeeName)).id;
    const { data: filters } = await api.aqlQuery(api.q('transaction_filters').select('*'));
    const existing = filters.find(f => f.name === name);
    const state = { id: existing?.id, name, conditionsOp: 'and', conditions: [{ field: 'payee', op: 'is', value, type: 'id' }] };
    await api.internal.send(existing ? 'filter-update' : 'filter-create', { state, filters });
    return `saved filter "${name}" ${existing ? 'now matches' : 'created, matches'} payee "${payeeName}"`;
  }],
  note: [2, async (name, text) => {
    await api.updateNote((await category(name)).id, text);
    return `note of "${name}" is now "${text}"`;
  }],
  // The account's newest transaction that is no transfer, split or starting balance.
  transaction: [3, async (name, amount, notes) => {
    const { id } = await account(name);
    const { data } = await api.aqlQuery(
      api.q('transactions')
        .filter({ account: id, is_parent: false, is_child: false, transfer_id: null, starting_balance_flag: false })
        .select(['id', 'date', 'amount', 'payee.name'])
        .orderBy({ date: 'desc' }),
    );
    const row = only(data, `plain transaction in "${name}"`);
    await api.updateTransaction(row.id, { amount: cents(amount), notes });
    return `"${row['payee.name']}" on ${row.date} in "${name}": ${row.amount} is now ${amount}, notes "${notes}"`;
  }],
  budget: [3, async (month, name, amount) => {
    if (!/^\d{4}-\d{2}$/.test(month)) throw new Error('budget needs YYYY-MM');
    await api.setBudgetAmount(month, (await category(name)).id, cents(amount));
    return `"${name}" in ${month} is now budgeted ${amount}`;
  }],
};

export async function runEdit(kind, args) {
  const [count, edit] = EDITS[kind] ?? [];
  if (!edit) throw new Error(`unknown edit "${kind}" (${Object.keys(EDITS).join(', ')})`);
  if (args.length !== count) throw new Error(`edit ${kind} needs ${count} values, got ${args.length}`);
  return edit(...args);
}
