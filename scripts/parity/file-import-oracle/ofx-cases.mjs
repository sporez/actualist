// Synthetic statements. All expected values, including failures, come from Actual's parseFile.
import { mulberry32 } from '../sync-merkle/cases.mjs';
import { base64, between, chance, digits, encodeText, named, pad, pick } from './case-kit.mjs';

const sgmlHeader = 'OFXHEADER:100\r\nDATA:OFXSGML\r\nVERSION:102\r\nSECURITY:NONE\r\nENCODING:USASCII\r\nCHARSET:1252\r\n\r\n';
const xmlHeader = '<?xml version="1.0" encoding="UTF-8"?>\n<?OFX OFXHEADER="200" VERSION="220"?>\n';
const fields = { TRNTYPE: 'DEBIT', DTPOSTED: '20260403120000[-4:EDT]', TRNAMT: '-4.75', FITID: 'f-003', NAME: 'Sample Market', MEMO: 'Receipt' };

function entry(overrides = {}, sgml = false) {
  const values = Object.entries({ ...fields, ...overrides }).filter(([, value]) => value !== null);
  return '<STMTTRN>\n' + values.map(([tag, value]) =>
    `<${tag}>${value}${sgml ? '' : `</${tag}>`}`).join('\n') + '\n</STMTTRN>';
}

const bank = rows => `<STMTTRNRS><STMTRS><CURDEF>USD</CURDEF><BANKTRANLIST>${rows.join('\n')}</BANKTRANLIST></STMTRS></STMTTRNRS>`;
const credit = rows => `<CCSTMTTRNRS><CCSTMTRS><BANKTRANLIST>${rows.join('\n')}</BANKTRANLIST></CCSTMTRS></CCSTMTTRNRS>`;
const investment = rows => `<INVSTMTTRNRS><INVSTMTRS><INVTRANLIST>${rows.map(row => `<INVBANKTRAN>${row}</INVBANKTRAN>`).join('')}</INVTRANLIST></INVSTMTRS></INVSTMTTRNRS>`;
const section = (body, type = 'BANK') => `<${type}MSGSRSV1>${body}</${type}MSGSRSV1>`;
const document = (body, header = xmlHeader) => `${header}<OFX>\n${body}\n</OFX>`;
const file = (rows, header) => document(section(bank(rows)), header);
const input = (text, options = {}, encoding = 'utf8') => ({
  fileName: 'statement.ofx', bytesBase64: base64(encodeText(text, encoding)),
  fallbackMissingPayeeToMemo: true, swapPayeeAndMemo: false, importNotes: true, clearTransactions: true, ...options,
});

export function ofxCases(seed) {
  const cases = [];
  const add = (id, description, text, options, encoding) =>
    cases.push(named('parseOFX/' + id, input(text, options, encoding), description));
  const one = entry();
  const older = entry({ FITID: 'f-001', DTPOSTED: '20260401', NAME: 'Café &amp; Co.' });
  const other = entry({ FITID: 'f-004', TRNTYPE: 'CREDIT', TRNAMT: '0.005', DTPOSTED: '20260403110000.000[+2:CEST]' });
  const missing = entry({ FITID: 'f-005', NAME: null });
  const noMemo = entry({ FITID: 'f-006', MEMO: null });
  const qfx = { fileName: 'statement.qfx' };
  add('bank', 'bank XML with posting time and UTC offset', file([one]));
  add('credit', 'credit card QFX with two statements, repeated dates and cutoff', document(section(
    credit([older, one]) + credit([other]), 'CREDITCARD')), { ...qfx, startDate: '2026-04-03' });
  add('bank-multiple', 'two bank statements in ascending order', document(section(bank([older]) + bank([one, other]))), { clearTransactions: false });
  add('investment', 'two investment cash movements', document(section(investment([one, older]), 'INVSTMT')));
  add('investment-single', 'the pinned INVBANKTRAN traversal on a single object', document(section(investment([one]), 'INVSTMT')));
  add('card-first', 'the card section takes priority over bank and investment', document(
    section(bank([older])) + section(investment([one, missing]), 'INVSTMT') + section(credit([other]), 'CREDITCARD')));
  add('empty', 'empty list of bank transactions', file([]));
  add('no-statements', 'OFX with no statement section', document('<SIGNONMSGSRSV1/>'));
  add('no-since', 'all transactions precede the cutoff', file([older]), { startDate: '2026-04-02' });
  add('sgml', 'unclosed tags, dotted names, raw ampersand, escaped entities, mixed closing tags', file([
    entry({ NAME: 'A & B', MEMO: '  &lt;a&gt; &amp; &#39; &quot; &#038;  ', 'CHECK.NUM': '003' }, true),
    one,
  ], sgmlHeader), qfx);
  add('entities', 'XML and HTML entity layers, non-BMP characters', file([
    entry({ NAME: 'A &amp;amp; B &amp;lt;é&amp;gt;', MEMO: '&amp;#39; &amp;quot; &amp;#038; 🏦' }),
  ]));
  add('latin1', '8859-1 header uses Windows-1252 smart quotes', file([
    entry({ NAME: '\x93Café\x94', MEMO: 'Cost \x80' }, true),
  ], sgmlHeader.replace('1252', '8859-1')), {}, 'latin1');
  add('cp1252', 'Windows-1252 QFX with accented and euro bytes', file([
    entry({ NAME: 'Café \x80' }, true),
  ], sgmlHeader), qfx, 'latin1');
  add('utf8', 'declared UTF-8 wins over charset', file([older], sgmlHeader.replace('USASCII', 'utf-8')), { fileName: 'CARD.QFX' });
  add('root-space', 'an extra space before the root bracket', file([one], '').replace('<OFX>', '<OFX >'));
  add('blank-ids', 'missing and empty institution IDs', file([entry({ FITID: null }), entry({ FITID: '' })]));
  add('fallback', 'using the memo as payee does not repeat it in notes', file([one, missing, noMemo, entry({ NAME: null, MEMO: null })]));
  add('no-fallback', 'keep the memo as notes with a missing payee', file([missing]), { fallbackMissingPayeeToMemo: false });
  add('swap', 'swap name and memo before falling back', file([one, missing, noMemo]), { swapPayeeAndMemo: true });
  add('no-notes', 'suppress notes without suppressing fallback', file([one, missing]), { importNotes: false });
  add('amounts', 'comma decimal, grouping, parentheses, partial numbers, rounding, zero and unparseable amounts',
    file(['-19,78', '$1,234.56', '(£30.01)', '1.2.3', '1.005', '-0.005', '0', '1-2', '--1', 'USD', '.', '-', null]
      .map((TRNAMT, i) => entry({ TRNAMT, FITID: 'a-' + i }))));
  add('date-rollover', 'JavaScript day and month rollover', file([entry({ DTPOSTED: '20260229' }), entry({ DTPOSTED: '20261301' })]));
  add('missing-date', 'no DTPOSTED in the source', file([entry({ DTPOSTED: null })]));
  add('bad-date', 'invalid date makes the whole statement unreadable', file([one, entry({ DTPOSTED: 'not-a-date' })]));
  add('cut-short', 'incomplete document fails XML and SGML', file([one]).slice(0, -12));
  add('no-root', 'text without an OFX body', 'No statement here.');

  // Batch the seeded inputs in files to exercise sorting and source identity alongside amount conversion.
  const random = mulberry32(seed);
  for (let i = 0; i < 64; i++) {
    const sgml = chance(random, 0.5);
    const rows = Array.from({ length: 32 }, (_, j) => {
      const base = digits(random, between(random, 1, 8)) + pick(random, ['.', ',', '..', '']) + digits(random, between(random, 1, 5));
      return entry({
        FITID: `ref-${i}-${j}`, DTPOSTED: '202609' + pad(between(random, 0, 29), 2),
        TRNAMT: pick(random, [base, '-' + base, '(' + base + ')', '$' + base, 'n/a', '--' + base, base + ' USD']),
        NAME: pick(random, ['Sample', 'A &amp; B', null]), MEMO: pick(random, ['Memo', null, 'Reference ' + j]),
      }, sgml);
    });
    const text = document(chance(random, 0.5) ? section(bank(rows)) : section(credit(rows), 'CREDITCARD'), sgml ? sgmlHeader : xmlHeader);
    cases.push({
      id: 'parseOFX/seeded-' + pad(i), source: 'generated', seed,
      description: 'seeded XML or SGML with mixed amounts, transaction dates and optional payees',
      input: input(text, {
        fileName: pick(random, ['synthetic.ofx', 'synthetic.qfx']), swapPayeeAndMemo: chance(random, 0.5),
        fallbackMissingPayeeToMemo: chance(random, 0.5), importNotes: chance(random, 0.5),
        clearTransactions: chance(random, 0.5), startDate: pick(random, ['', '2026-09-12']) || null,
      }),
    });
  }
  // V8 cannot count the regex alternatives within html2Plain or sgml2Xml.
  const namedText = id => Buffer.from(cases.find(c => c.id === 'parseOFX/' + id).input.bytesBase64, 'base64').toString();
  const sgml = namedText('sgml');
  for (const token of ['&lt;', '&gt;', '&#39;', '&quot;', '&amp;', '&#038;', 'A & B', '<CHECK.NUM>', '</FITID>']) {
    if (!sgml.includes(token)) throw new Error('Missing SGML alternative: ' + token);
  }
  if (!namedText('root-space').includes('<OFX >') || !sgml.includes('<OFX>')) throw new Error('Missing OFX root variation');
  return cases;
}

// Structural checks only. Catch an oracle setup error that would turn ordinary inputs into refusals.
export function ofxFailures(output, plan) {
  if (typeof output?.error === 'string') {
    return plan.source === 'generated' ? ['a seeded statement failed to parse'] : [];
  }
  if (!Array.isArray(output?.transactions)) return ['statement has no transactions array or error'];
  if (plan.source === 'generated' && !output.transactions.length) return ['seeded statement unexpectedly empty'];
  if (output.transactions.some(row => !Number.isInteger(row.sourceIndex) || typeof row.date !== 'string'
    || (!Number.isInteger(row.amount) && row.amount?.$js !== '-0') || typeof row.unreadable !== 'boolean' || typeof row.cleared !== 'boolean'
    || (row.imported_id != null && typeof row.imported_id !== 'string'))) return ['malformed statement row'];
  return [];
}
