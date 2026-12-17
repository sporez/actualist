// Synthetic QIF files only. The registry derives each result from the pinned importer.
import { mulberry32 } from '../sync-merkle/cases.mjs';
import { base64, between, chance, encodeText, named, pad, pick } from './case-kit.mjs';

const categories = ['Food', 'Fruit', 'Transit'].map(name => ({ name, id: name.toLowerCase() }));
const formats = [
  ['mm dd yyyy', '04/21/2026'], ['dd mm yyyy', '21/04/2026'], ['yyyy mm dd', '2026-04-21'],
  ['mm dd yy', "04/21'26"], ['dd mm yy', "21/04'26"], ['yy mm dd', '26-04-21'],
];
const record = (date = '04/21/2026', amount = '-4.75', fields = 'PSample Market\nMReceipt\nLFood:Fruit') =>
  `D${date}\nT${amount}\n${fields}\n^`;
const file = (...rows) => ['!Type:Bank', ...rows].join('\n');
function input(text, opts = {}, encoding = 'utf8') {
  const prefs = [];
  if (opts.format) prefs.push(['parse-date-local-qif', opts.format]);
  if (opts.swap) prefs.push(['qif-swap-payee-memo-local', 'true']);
  if (opts.flip) prefs.push(['flip-amount-local-qif', 'true']);
  if (opts.csv) prefs.push(['csv-in-out-mode-local', 'true'], ['csv-out-value-local', 'Debit']);
  return {
    fileName: opts.fileName ?? 'statement.qif', bytesBase64: base64(encodeText(text, encoding)),
    accountId: 'local', prefs, categories, importNotes: opts.notes ?? true,
    clearTransactions: opts.clear ?? true, startDate: opts.since ?? null, multiplier: opts.multiplier ?? '',
  };
}

export function qifCases(seed) {
  const cases = [];
  const add = (id, description, text, options, encoding) =>
    cases.push(named('parseQIF/' + id, input(text, options, encoding), description));
  const one = record();
  add('header', 'header only', file());
  add('empty', 'zero bytes', '');
  add('no-header', 'no QIF file type', one);
  add('bad-header', 'dollar sign inside type', '!Type:Bank$\n' + one);
  add('unknown', 'unknown detail code after a complete transaction', file(one, 'Xextra'));
  add('second-header', 'multiple account sections', file(one, '!Type:Cash', one));
  add('whitespace', 'nonempty line that becomes blank after trimming', file(one, '  '));
  add('blanks', 'empty lines, unanchored type and empty record', '\nPrefix!Type:\n\n^\n' + one);
  add('nonterminated', 'last entry without terminator', file(one.slice(0, -2)));
  add('crlf', 'uppercase extension, CRLF and extra fields', '!Type:CCard\r\n' +
    record('03/15/2026', '-32.1', 'U-35\nC*\nN03\nACity\nARegion\nPTea &amp; Co &amp; More\nMNote').replaceAll('\n', '\r\n'),
    { fileName: 'CARD.QIF', clear: false });
  add('splits', 'split detail codes with and without subcategories', file(record('02/20/2026', '5',
    'N12\nPSample\nSFood:Fruit\nEApples\n$3.00\nSTransit\n$2.00')));
  add('duplicate-field', 'same field repeated including a plain category after a subcategory', file(record(
    '01/15/2026', '0', 'T-10\nPOriginal\nP  Updated  \nM  Memo\nLFood:Fruit:Other\nLTransit')));
  add('drops', 'missing date, missing amount, U only, malformed amount, zero and retained row indices',
    file('T12\n^', 'D2026-01-01\n^', 'D2026-01-01\nU33\n^', record('invalid', 'N/A'), record('04/03/2026', '0'), one));
  add('none', 'all records dropped', file('T15\n^', 'D12/03/2026\nT\n^'));
  add('bad-date', 'date needs correction', file(record('not a date')));
  add('empty-date', 'explicit D with no text', file(record('')));
  add('bad-cutoff', 'invalid date survives a cutoff', file(one, record('invalid')), { since: '2026-09-01' });
  add('cutoff', 'inclusive date cutoff and stable tie order', file(record('04/20/2026'), one,
    record('04/22/2026'), record('04/21/2026', '5')), { since: '2026-04-21' });
  add('all-before', 'cutoff excludes every row', file(one), { since: '2026-04-22' });
  add('swap', 'memo takes precedence and falls back to payee without duplicating notes',
    file(one, record('04/21/2026', '6', 'POnly payee'), record('04/21/2026', '7', 'MOnly memo')), { swap: true });
  add('no-notes', 'swapping while suppressing notes', file(one), { swap: true, notes: false });
  add('no-payee', 'unmapped category and no payee', file(record('04/21/2026', '10', 'MOnly memo\nL[Elsewhere]')));
  add('amounts', 'sign, currency, decimal comma, rounding and zero', file(...['-0', '€42,25', '(1,250.00)', '−11', '0.005']
    .map(amount => record('04/21/2026', amount))), { flip: true, multiplier: '2.5' });
  add('csv-in-out-mode', 'CSV in/out enabled before a negative QIF import', file(one), { csv: true });
  add('utf8-bom', 'UTF-8 BOM and non-ASCII payee', file(record('04/21/2026', '5', 'PCafé 🍋')), {}, 'utf8-bom');
  add('latin1', 'invalid UTF-8 inside a payee', file(record('04/21/2026', '5', 'PCafé')), {}, 'latin1');
  add('utf16', 'UTF-16 bytes read by the UTF-8 reader', file(one), {}, 'utf16le-bom');
  for (const [format, date] of formats) {
    add('date-' + format.replaceAll(' ', '-'), 'saved ' + format, file(record(date)), { format });
  }

  const random = mulberry32(seed);
  for (let i = 0; i < 48; i++) {
    const rows = Array.from({ length: 24 }, (_, j) => {
      const day = j === 0 ? '25' : pad(between(random, 0, 26), 2);
      const amount = pick(random, ['-2', '1,25', '(0.50)', '0', '10 USD', '−2.55', '11.23456']);
      const details = [pick(random, ['PSample', 'PCafé', 'PA &amp; B']), 'MItem ' + j,
        pick(random, ['LFood:', 'LFood:Fruit', 'LTransit', 'LUnknown', 'L[Transfer]'])];
      if (chance(random, 0.5)) details.push('U99');
      return record('2026-04-' + day, amount, details.join('\n'));
    });
    cases.push({
      id: 'parseQIF/seeded-' + pad(i), source: 'generated', seed,
      description: 'mixed QIF amounts, categories, memo settings and date ordering',
      input: input(file(...rows), {
        swap: chance(random, 0.5), notes: chance(random, 0.5), clear: chance(random, 0.5),
        flip: chance(random, 0.5), multiplier: pick(random, ['0', '0.25', '3', '']),
        since: pick(random, [null, '2026-04-12']), format: pick(random, [null, 'yyyy mm dd']),
      }),
    });
  }
  return cases;
}

export function qifFailures(output, plan) {
  if (output?.error) {
    if (plan.source === 'generated') return ['seeded QIF failed to parse'];
    return ['parse', 'date'].includes(output.error.kind) ? [] : ['unexpected QIF error'];
  }
  if (!Array.isArray(output?.transactions) || typeof output.format !== 'string') return ['missing QIF rows or date format'];
  if (plan.source === 'generated' && !output.transactions.length) return ['empty seeded QIF'];
  if (output.transactions.some(row => !Number.isInteger(row.sourceIndex) || typeof row.date !== 'string'
    || (!Number.isInteger(row.amount) && row.amount?.$js !== '-0') || typeof row.cleared !== 'boolean')) {
    return ['invalid QIF transaction'];
  }
  return [];
}
