// Synthetic CAMT.053 statement bytes. Expected rows and public errors come from parseFile.
import { mulberry32 } from '../sync-merkle/cases.mjs';
import { base64, between, chance, encodeText, named, pad, pick } from './case-kit.mjs';

const header = '<?xml version="1.0" encoding="UTF-8"?>';
const statement = rows => '<Stmt>' + rows.join('') + '</Stmt>';
const wrap = (body, declaration = header) => declaration +
  '<Document xmlns="urn:iso:std:iso:20022:tech:xsd:camt.053.001.08"><BkToCstmrStmt>' +
  body + '</BkToCstmrStmt></Document>';
const file = (rows, declaration) => wrap(statement(rows), declaration);
const tag = (key, text) => text == null ? '' : `<${key}>${text}</${key}>`;
const amt = value => value == null ? '' : `<Amt Ccy="EUR">${value}</Amt>`;
const details = (parties, lines = [], body = '') => tag('TxDtls', body + tag('RltdPties', parties) +
  (lines.length ? tag('RmtInf', lines.map(text => tag('Ustrd', text)).join('')) : ''));
const creditor = name => tag('Cdtr', tag('Pty', tag('Nm', name)));
const debtor = name => tag('Dbtr', tag('Nm', name));
const sample = details(creditor('Sample Store') + debtor('Sample Employer'), ['Receipt']);
const entry = ({
  amount = '4.75', side = 'DBIT', booking = '2026-04-03', value = null, id = null,
  info = null, reference = null, tx = null, status = 'BOOK',
} = {}) => tag('Ntry', tag('NtryRef', reference) + amt(amount) + tag('CdtDbtInd', side) +
  tag('Sts', status) + (booking ? tag('BookgDt', tag('Dt', booking)) : '') + tag('ValDt', value) +
  tag('AcctSvcrRef', id) + tag('NtryDtls', tx) + tag('AddtlNtryInf', info));

function input(xml, options = {}, encoding = 'utf8') {
  const prefs = [];
  if (options.swap) prefs.push(['camt-swap-payee-memo-local', 'true']);
  if (options.csv) prefs.push(['csv-in-out-mode-local', 'true'], ['csv-out-value-local', 'Debit']);
  return {
    accountId: 'local', prefs, fileName: options.fileName ?? 'statement.xml', bytesBase64: base64(encodeText(xml, encoding)),
    importNotes: options.notes ?? true, clearTransactions: options.clear ?? true, startDate: options.since ?? null,
  };
}

export function camtCases(seed) {
  const cases = [];
  const add = (id, description, text, options, encoding) =>
    cases.push(named('parseCAMT/' + id, input(text, options, encoding), description));
  const one = entry({ id: 'ref-a', tx: sample });
  const credit = entry({ side: 'CRDT', tx: sample, status: 'PDNG', id: 'ref-b' });
  const prior = entry({ value: tag('Dt', '2026-04-02'), id: 'prior' });
  const next = entry({ value: tag('DtTm', '2026-04-04T00:15:30+12:00'), booking: null, id: 'next' });
  add('debit-credit', 'nested creditor, direct debtor, bank references and pending status', file([one, credit]));
  add('dates', 'multiple statements with mixed value days, booking fallback, ties and offset time',
    wrap(statement([prior, one]) + statement([next, credit])), { fileName: 'STATEMENT.XML', clear: false });
  add('cutoff', 'inclusive cutoff retains original expanded source positions',
    file([prior, one, next, credit]), { since: '2026-04-03' });
  add('all-before', 'no retained transactions', file([prior]), { since: '2026-04-03' });
  add('booked-time', 'no value date and a booking timestamp',
    file([entry({ booking: null }).replace('</Ntry>', '<BookgDt><DtTm>2026-04-03T23:50:00-08:00</DtTm></BookgDt></Ntry>')]));
  add('memo', 'several remittance lines, whitespace, escaped entities and repeated memo text', file([
    entry({ tx: details(creditor('   Tea &amp; Co   '), ['Tea', 'Cake']) }),
    entry({ tx: details(creditor('Ticket 101'), ['101']) }),
    entry({ tx: details(creditor('First') + creditor('Second'), ['  Raw text  ']) }),
  ]));
  add('fallback', 'entry information supplies payee or notes and a reference supplies notes only', file([
    entry({ info: 'Fallback', tx: details(debtor('Wrong side')) }),
    entry({ info: 'Extra', tx: details(creditor('Store')) }),
    entry({ info: 'Store', tx: details(creditor('Store')) }),
    entry({ reference: 'Only ref' }), entry({ id: '' }),
  ]));
  add('swap', 'memo takes precedence with payee fallback', file([one, entry({ info: 'Only payee' }),
    entry({ reference: 'Only ref' })]), { swap: true });
  add('no-notes', 'suppress notes after swapping', file([one]), { swap: true, notes: false });
  const first = details(creditor('Part One') + debtor('Sender'), ['One'], tag('AmtDtls', tag('TxAmt', amt('1.25'))) + amt('99'));
  const second = details(creditor('Part Two'), [], amt('3.50'));
  const fx = details(creditor('FX'), [], tag('AmtDtls',
    tag('InstdAmt', '<Amt Ccy="USD">1.00</Amt>') + tag('TxAmt', amt('1.25'))));
  add('booked', 'foreign instruction before booked amount', file([entry({ tx: fx + second })]));
  add('contradiction', 'batch differs from entry total', file([entry({ amount: '9', tx: first + second })]));
  add('batches', 'multiple details use their own first amount and omit the parent reference', file([
    entry({ tx: first + second, id: 'group', info: 'Parent' }), credit,
    entry({ tx: first + second, side: 'CRDT', id: 'group-2' }),
  ]));
  add('multiple-groups', 'repeated detail groups have no direct transaction detail property',
    file([entry({ id: 'group', tx: first + '</NtryDtls><NtryDtls>' + second, info: 'Batch' })]));
  add('single-detail', 'one detail retains the parent reference and parent amount', file([entry({ tx: first, id: 'bank' })]));
  add('amounts', 'rounding and true zero for debits and credits', file(['0', '1.005', '0.005', '83.70']
    .flatMap(amount => [entry({ amount }), entry({ amount, side: 'CRDT' })])));
  add('utf8', 'UTF-8 signature and no declaration', file([entry({ info: 'Sample 🏦' })], ''), {}, 'utf8-bom');
  add('latin1', 'ISO-8859-1 label, accented name and Windows-1252 euro',
    file([entry({ info: 'Café \x80' })], header.replace('"UTF-8"', "'ISO-8859-1'")), {}, 'latin1');
  add('unsupported', 'unknown encoding label defaults to UTF-8',
    file([entry({ info: 'Café 🏦' })], header.replace('UTF-8', 'unknown-label')));
  add('empty', 'statement with no entries', file([]));
  add('invalid-xml', 'unclosed document after a full entry', file([one]).slice(0, -18));
  add('missing-date', 'neither booking nor value day', file([entry({ booking: null })]));
  add('missing-debit-amount', 'no debit amount at entry or batch detail level',
    file([entry({ amount: null }), entry({ tx: first + details(null) })]));
  add('bad-credit-amount', 'unreadable credit amount', file([entry({ side: 'CRDT', amount: 'invalid' })]));
  add('negative-debit', 'negative amount with debit direction', file([entry({ amount: '-4.75' })]));
  add('missing-direction', 'no debit or credit indicator', file([entry({ side: null })]));
  add('csv-in-out-mode', 'negative CAMT amount after a CSV import with direction columns', file([one]), { csv: true });

  const random = mulberry32(seed);
  for (let i = 0; i < 32; ++i) {
    const rows = Array.from({ length: 12 }, (_, j) => {
      const amount = String(between(random, 0, 50000) / 100);
      const id = chance(random, 0.7) ? `bank-${i}-${j}` : null;
      const side = pick(random, ['DBIT', 'CRDT']);
      const booking = '2026-04-' + (j ? pad(between(random, 0, 27), 2) : '22');
      const tx = pick(random, [sample, null, first, first + second]);
      return entry({ amount: tx === first + second ? '4.75' : amount, id, side, booking, tx,
        info: pick(random, ['Café', 'Batch', null]) });
    });
    cases.push({
      id: 'parseCAMT/seeded-' + pad(i), source: 'generated', seed,
      description: 'mixed debit and credit entries, some with multiple transaction details',
      input: input(file(rows), { swap: chance(random, 0.5), notes: chance(random, 0.5),
        clear: chance(random, 0.5), since: pick(random, [null, '2026-04-12']) }),
    });
  }
  return cases;
}

export function camtFailures(output, plan) {
  if (plan.id === 'parseCAMT/invalid-xml') return typeof output?.error === 'string' ? [] : ['expected a public XML parse error'];
  if (!Array.isArray(output?.transactions)) return ['missing CAMT transactions'];
  if (plan.source === 'generated' && !output.transactions.length) return ['empty seeded CAMT'];
  if (output.transactions.some(row => !Number.isInteger(row.sourceIndex) || typeof row.date !== 'string'
    || (!Number.isInteger(row.amount) && row.amount?.$js !== '-0') || typeof row.cleared !== 'boolean'
    || (row.imported_id != null && typeof row.imported_id !== 'string'))) return ['invalid CAMT row'];
  return [];
}
