// The plan both runners and the Swift replay share. Pure data: every expectation comes from Actual.
// Times are synthetic. `NOW` is the fixed wall clock most cases run at.
export const TIME_ZONE = 'UTC';
export const NOW = Date.parse('2026-12-03T12:00:00.000Z');
export const MAX_DRIFT = 5 * 60 * 1000;
export const NODE = 'aaaaaaaaaaaaaaaa';
const OTHER = 'bbbbbbbbbbbbbbbb';
const WALL = '2026-09-08T00:00:00.000Z';
const HEX_NODE = '0123456789abcdef';

const iso = millis => new Date(millis).toISOString();
const counterText = counter => counter.toString(16).toUpperCase().padStart(4, '0');
// A canonical timestamp string at `millis`.
export const stamp = (millis, counter = 0, node = OTHER) => `${iso(millis)}-${counterText(counter)}-${node}`;

// Inputs to Timestamp.parse that are not strings. The Swift API takes a String, so these are
// recorded and not replayed.
export const NON_STRING_PARSE = [
  { id: 'parse-input-null', kind: 'null' },
  { id: 'parse-input-undefined', kind: 'undefined' },
  { id: 'parse-input-number', kind: 'number' },
  { id: 'parse-input-object', kind: 'object' },
  { id: 'parse-input-array', kind: 'array' },
  { id: 'parse-input-timestamp-instance', kind: 'instance' },
];

const parse = (id, input) => ({ id: `parse-${id}`, input });

// Strings handed to Timestamp.parse.
export const PARSE = [
  // Well formed.
  parse('zero', '1970-01-01T00:00:00.000Z-0000-0000000000000000'),
  parse('max', '9999-12-31T23:59:59.999Z-FFFF-FFFFFFFFFFFFFFFF'),
  parse('typical', '2015-04-24T22:23:42.123Z-1000-0123456789ABCDEF'),
  parse('node-lowercase', `${WALL}-00AF-${HEX_NODE}`),
  parse('node-uppercase', `${WALL}-00AF-${HEX_NODE.toUpperCase()}`),
  parse('node-mixed-case', `${WALL}-00AF-0123456789aBcDeF`),
  parse('node-non-hex-letters', `${WALL}-0001-ghijklmnopqrstuv`),
  parse('node-one-character', `${WALL}-0001-a`),
  parse('node-eight-characters', `${WALL}-0001-12345678`),
  parse('node-fifteen-characters', `${WALL}-0001-123456789abcdef`),
  parse('node-seventeen-characters', `${WALL}-0001-0123456789abcdef0`),
  parse('counter-lowercase', `${WALL}-00af-${HEX_NODE}`),
  parse('counter-zero', `${WALL}-0000-${HEX_NODE}`),
  parse('counter-one', `${WALL}-0001-${HEX_NODE}`),
  parse('counter-ffff', `${WALL}-FFFF-${HEX_NODE}`),
  parse('counter-fffe', `${WALL}-FFFE-${HEX_NODE}`),
  parse('counter-8000', `${WALL}-8000-${HEX_NODE}`),
  parse('millis-000', '2026-09-08T00:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('millis-001', '2026-09-08T00:00:00.001Z-0000-aaaaaaaaaaaaaaaa'),
  parse('millis-999', '2026-09-08T00:00:00.999Z-0000-aaaaaaaaaaaaaaaa'),
  parse('leap-day', '2024-02-29T12:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('century-leap-day', '2000-02-29T12:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('year-end', '2026-12-31T23:59:59.999Z-0000-aaaaaaaaaaaaaaaa'),
  parse('epoch-plus-one-millisecond', '1970-01-01T00:00:00.001Z-0000-aaaaaaaaaaaaaaaa'),
  parse('year-2100', '2100-06-15T08:30:00.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('year-9999-start', '9999-01-01T00:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),

  // Not parseable in Actual either.
  parse('empty', ''),
  parse('space', ' '),
  parse('word', 'invalid'),
  parse('zero-digit', '0'),
  parse('upstream-short-fields', '1969-1-1T0:0:0.0Z-0-0-0'),
  parse('before-epoch', '1969-01-01T00:00:00.000Z-0000-0000000000000000'),
  parse('one-millisecond-before-epoch', '1969-12-31T23:59:59.999Z-0000-aaaaaaaaaaaaaaaa'),
  parse('year-zero', '0000-01-01T00:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('year-five-digits', '10000-01-01T00:00:00.000Z-FFFF-FFFFFFFFFFFFFFFF'),
  parse('year-two-digits', '99-09-08T00:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('year-extended-positive', '+010000-01-01T00:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('year-extended-negative', '-000001-01-01T00:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('counter-five-digits-too-large', '9999-12-31T23:59:59.999Z-10000-FFFFFFFFFFFFFFFF'),
  parse('counter-fffff', `${WALL}-FFFFF-${HEX_NODE}`),
  parse('counter-not-hex', `${WALL}-GGGG-${HEX_NODE}`),
  parse('counter-empty', `${WALL}--${HEX_NODE}`),
  parse('counter-minus-sign-part', `${WALL}-0000-0000-${HEX_NODE}`),
  parse('missing-node', `${WALL}-0000`),
  parse('missing-counter-and-node', WALL),
  parse('node-with-dash', `${WALL}-0000-abc-def`),
  parse('too-many-parts', `${WALL}-0000-aaaa-bbbb-cccc`),
  parse('month-13', '2026-13-08T00:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('month-00', '2026-00-08T00:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('day-00', '2026-09-00T00:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('day-32', '2026-09-32T00:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('hour-25', '2026-09-08T25:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('minute-60', '2026-09-08T00:60:00.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('second-60', '2026-09-08T00:00:60.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('actualist-pending-draft', 'actualist-pending-00000001'),

  // Calendar edges where a date that does not exist could roll forward.
  parse('april-31', '2026-04-31T00:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('february-30', '2026-02-30T00:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('february-29-common-year', '2026-02-29T00:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('february-29-century-common-year', '2100-02-29T00:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('hour-24-midnight', '2026-09-08T24:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),

  // The wall time written in another shape (Date.parse reads many of them).
  parse('wall-no-millis', '2026-09-08T00:00:00Z-0000-aaaaaaaaaaaaaaaa'),
  parse('wall-two-digit-millis', '2026-09-08T00:00:00.12Z-0000-aaaaaaaaaaaaaaaa'),
  parse('wall-one-digit-millis', '2026-09-08T00:00:00.1Z-0000-aaaaaaaaaaaaaaaa'),
  parse('wall-four-digit-millis', '2026-09-08T00:00:00.1234Z-0000-aaaaaaaaaaaaaaaa'),
  parse('wall-no-zone-letter', '2026-09-08T00:00:00.000-0000-aaaaaaaaaaaaaaaa'),
  parse('wall-lowercase-zone-letter', '2026-09-08T00:00:00.000z-0000-aaaaaaaaaaaaaaaa'),
  parse('wall-lowercase-t', '2026-09-08t00:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('wall-space-separator', '2026-09-08 00:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('wall-date-only', '2026-09-08-0000-aaaaaaaaaaaaaaaa'),
  parse('wall-offset-compact', '2026-09-08T00:00:00.000+0100-0000-aaaaaaaaaaaaaaaa'),
  parse('wall-offset-colon', '2026-09-08T00:00:00.000+01:00-0000-aaaaaaaaaaaaaaaa'),
  parse('wall-offset-negative', '2026-09-08T00:00:00.000-01:00-0000-aaaaaaaaaaaaaaaa'),
  parse('wall-leading-space', ' 2026-09-08T00:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('wall-no-seconds', '2026-09-08T00:00Z-0000-aaaaaaaaaaaaaaaa'),
  parse('wall-short-fields', '2026-9-8T0:0:0.000Z-0000-aaaaaaaaaaaaaaaa'),
  parse('wall-slashes', '2026/09/08T00:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),

  // The counter written in another shape (parseInt reads a hex prefix of the text).
  parse('counter-one-digit', `${WALL}-1-${HEX_NODE}`),
  parse('counter-two-digits', `${WALL}-FF-${HEX_NODE}`),
  parse('counter-three-digits', `${WALL}-0FF-${HEX_NODE}`),
  parse('counter-five-digits-in-range', `${WALL}-0000F-${HEX_NODE}`),
  parse('counter-trailing-junk', `${WALL}-00zz-${HEX_NODE}`),
  parse('counter-hex-prefix', `${WALL}-0x01-${HEX_NODE}`),
  parse('counter-plus-sign', `${WALL}-+001-${HEX_NODE}`),
  parse('counter-leading-space', `${WALL}-  01-${HEX_NODE}`),
  parse('counter-trailing-space', `${WALL}-01  -${HEX_NODE}`),
  parse('counter-fullwidth-digits', `${WALL}-００１２-${HEX_NODE}`),

  // The node written in another shape (Actual checks only its length).
  parse('node-empty', `${WALL}-0000-`),
  parse('node-underscore', `${WALL}-0000-node_one`),
  parse('node-space', `${WALL}-0000-node one`),
  parse('node-leading-space', `${WALL}-0000- abc`),
  parse('node-dot', `${WALL}-0000-node.one`),
  parse('node-colon', `${WALL}-0000-node:one`),
  parse('node-accented', `${WALL}-0000-nodé`),
  parse('node-emoji', `${WALL}-0000-node😀`),
  parse('node-newline', `${WALL}-0000-abc\n`),
  parse('node-sixteen-punctuation', `${WALL}-0000-!!!!!!!!!!!!!!!!`),
  parse('trailing-space', `${WALL}-0000-${HEX_NODE} `),
];

const order = (id, left, right) => ({ id: `order-${id}`, left, right });

// Pairs compared with `<` and `>` on the parsed Timestamp objects (their valueOf is the canonical text).
export const ORDER = [
  order('millis-later', stamp(NOW, 0, NODE), stamp(NOW + 1, 0, NODE)),
  order('millis-earlier', stamp(NOW + 1, 0, NODE), stamp(NOW, 0, NODE)),
  order('counter-later', stamp(NOW, 9, NODE), stamp(NOW, 10, NODE)),
  order('counter-earlier', stamp(NOW, 10, NODE), stamp(NOW, 9, NODE)),
  order('counter-beats-node', stamp(NOW, 1, 'ffffffffffffffff'), stamp(NOW, 2, '0000000000000000')),
  order('node-tiebreak', stamp(NOW, 1, 'aaaaaaaaaaaaaaaa'), stamp(NOW, 1, 'bbbbbbbbbbbbbbbb')),
  order('node-tiebreak-reversed', stamp(NOW, 1, 'bbbbbbbbbbbbbbbb'), stamp(NOW, 1, 'aaaaaaaaaaaaaaaa')),
  order('node-case', stamp(NOW, 1, 'AAAAAAAAAAAAAAAA'), stamp(NOW, 1, 'aaaaaaaaaaaaaaaa')),
  order('node-padding-equal', stamp(NOW, 1, 'abc'), stamp(NOW, 1, '0000000000000abc')),
  order('node-padding-sorts-first', stamp(NOW, 1, 'abc'), stamp(NOW, 1, 'aaaaaaaaaaaaaaab')),
  order('identical', stamp(NOW, 1, NODE), stamp(NOW, 1, NODE)),
  order('counter-lowercase-equal', `${iso(NOW)}-00af-${NODE}`, `${iso(NOW)}-00AF-${NODE}`),
  order('zero-before-first-write', '1970-01-01T00:00:00.000Z-0000-0000000000000000', stamp(NOW, 0, NODE)),
  order('max-after-everything', stamp(NOW, 0xffff, 'ffffffffffffffff'), '9999-12-31T23:59:59.999Z-FFFF-FFFFFFFFFFFFFFFF'),
  order('year-order', '2026-12-03T12:00:00.000Z-0000-aaaaaaaaaaaaaaaa', '2027-01-01T00:00:00.000Z-0000-aaaaaaaaaaaaaaaa'),
];

// Timestamp.since(isoString): the lower bound a sync request sends. `now` is the wall clock the
// Swift side clamps against; `stored` is whether its newest stored timestamp is in the far future.
export const SINCE = [
  { id: 'since-drift-ceiling', iso: iso(NOW + MAX_DRIFT), now: NOW, stored: 'far-future' },
  { id: 'since-drift-ceiling-at-epoch', iso: iso(MAX_DRIFT), now: 0, stored: 'far-future' },
  { id: 'since-nothing-stored', iso: '1970-01-01T00:00:00.000Z', now: NOW, stored: 'none' },
];

const uuid = (id, value) => ({ id: `clientid-${id}`, uuid: value });

// makeClientId with uuid's v4 replaced by a fixed value (uuid itself is random; it writes lower case).
export const CLIENT_IDS = [
  uuid('typical', '110ec58a-a0f2-4ac4-8393-c866d813b8d1'),
  uuid('digits-first', '12345678-1234-4234-8234-123456789abc'),
  uuid('all-zero', '00000000-0000-0000-0000-000000000000'),
  uuid('all-f', 'ffffffff-ffff-4fff-bfff-ffffffffffff'),
  uuid('leading-zeros-in-tail', '9b2e4c1a-3d5f-4a60-8b00-000000000abc'),
];

// Clock scenarios. `node` is Timestamp.init's node (or the node of `initial`). `initial`, when given,
// is the clock's starting timestamp text; otherwise the clock starts at the epoch (Timestamp.init).
const clock = (id, ops, { node = NODE, initial = null } = {}) => ({ id: `clock-${id}`, node, initial, ops });
const send = (now, repeat = 1) => ({ op: 'send', now, repeat });
const recv = (now, ts) => ({ op: 'recv', now, ts });
const recvText = (now, text) => ({ op: 'recvText', now, text });
const recvBatch = (now, texts) => ({ op: 'recvBatch', now, texts });

export const CLOCKS = [
  // Local writes.
  clock('send-from-epoch', [send(0), send(0), send(1)]),
  clock('send-monotonic', [send(NOW), send(NOW + 1), send(NOW + 2)]),
  clock('send-stutter', [send(NOW), send(NOW), send(NOW), send(NOW + 1)]),
  clock('send-regress', [send(NOW), send(NOW - 1), send(NOW - 1), send(NOW + 1)]),
  clock('send-regress-to-drift-limit', [
    send(NOW), send(NOW - MAX_DRIFT + 1), send(NOW - MAX_DRIFT), send(NOW - MAX_DRIFT - 1), send(NOW),
  ]),
  clock('send-before-epoch', [send(-1), send(-MAX_DRIFT), send(-MAX_DRIFT - 1), send(0)]),
  clock('send-counter-overflow', [send(NOW), send(NOW), send(NOW + 1)], { initial: stamp(NOW, 0xfffe, NODE) }),
  clock('send-counter-already-at-limit', [send(NOW), send(NOW), send(NOW), send(NOW + 1)], {
    initial: stamp(NOW, 0xffff, NODE),
  }),
  clock('send-65536-sends-then-overflow', [send(NOW, 65537), send(NOW + 1)]),
  clock('send-initial-at-drift-limit', [send(NOW), send(NOW)], { initial: stamp(NOW + MAX_DRIFT, 0, NODE) }),
  clock('send-initial-over-drift-limit', [send(NOW), send(NOW + 1), send(NOW + 1)], {
    initial: stamp(NOW + MAX_DRIFT + 1, 0, NODE),
  }),
  clock('send-initial-far-future', [send(NOW)], { initial: '9999-12-31T23:59:59.999Z-0000-aaaaaaaaaaaaaaaa' }),
  clock('send-initial-counter-ffff-future-ok', [send(NOW), send(NOW)], {
    initial: stamp(NOW + 1000, 0xfffd, NODE),
  }),

  // The node a clock writes. Timestamp.init pads on the left or keeps the last 16 characters.
  clock('node-lowercase-hex', [send(NOW), send(NOW)], { node: HEX_NODE }),
  clock('node-uppercase', [send(NOW)], { node: 'ABCDEF0123456789' }),
  clock('node-short', [send(NOW), send(NOW)], { node: 'abc' }),
  clock('node-one-character', [send(NOW)], { node: '7' }),
  clock('node-long-keeps-last-sixteen', [send(NOW)], { node: 'XYZ0123456789abcdef' }),
  clock('node-empty', [send(NOW)], { node: '' }),

  // Receiving a remote message. Only the outcome (accepted or why not) is compared for a receive.
  clock('recv-older-than-wall-clock', [recv(NOW, stamp(NOW - 1000, 3))]),
  clock('recv-at-wall-clock', [recv(NOW, stamp(NOW, 0))]),
  clock('recv-at-wall-clock-high-counter', [recv(NOW, stamp(NOW, 0xff))]),
  clock('recv-future-one-second', [recv(NOW, stamp(NOW + 1000, 3))]),
  clock('recv-future-at-drift-limit', [recv(NOW, stamp(NOW + MAX_DRIFT, 0))]),
  clock('recv-future-over-drift-limit', [recv(NOW, stamp(NOW + MAX_DRIFT + 1, 0))]),
  clock('recv-far-future', [recv(NOW, '9999-12-31T23:59:59.999Z-0000-aaaaaaaaaaaaaaaa')]),
  clock('recv-counter-ffff-in-the-future', [recv(NOW, stamp(NOW + 1000, 0xffff))]),
  clock('recv-counter-ffff-in-the-past', [recv(NOW, stamp(NOW - 1000, 0xffff))]),
  clock('recv-counter-ffff-at-wall-clock', [recv(NOW, stamp(NOW, 0xffff))]),
  clock('recv-counter-fffe-in-the-future', [recv(NOW, stamp(NOW + 1000, 0xfffe))]),
  // The local clock is at the limit: refused before and at its millisecond, received after it.
  clock('recv-local-counter-ffff', [
    recv(NOW, stamp(NOW - 1000, 1)), recv(NOW + 1000, stamp(NOW - 1000, 1)), recv(NOW + 1001, stamp(NOW - 1000, 1)),
  ], { initial: stamp(NOW + 1000, 0xffff, NODE) }),
  clock('recv-same-node', [recv(NOW, stamp(NOW + 5, 0, NODE))]),
  clock('recv-invalid-text', [recvText(NOW, 'garbage')]),
  clock('recv-text-past-the-year-limit', [recvText(NOW, '10000-01-01T00:00:00.000Z-0000-aaaaaaaaaaaaaaaa')]),
  clock('recv-text-date-only-wall-time', [recvText(NOW, '2026-12-03-0000-bbbbbbbbbbbbbbbb')]),
  clock('recv-text-short-counter', [recvText(NOW, `${iso(NOW - 5000)}-1-bbbbbbbbbbbbbbbb`)]),
  clock('recv-text-node-with-underscore', [recvText(NOW, `${iso(NOW - 5000)}-0001-node_one`)]),
  clock('recv-drift-leaves-clock-unchanged', [
    send(NOW), recv(NOW, stamp(NOW + MAX_DRIFT + 1, 0)), send(NOW),
  ]),
  clock('recv-overflow-leaves-clock-unchanged', [
    send(NOW), recv(NOW, stamp(NOW + 1000, 0xffff)), send(NOW),
  ]),

  // The write after a receive.
  clock('recv-then-send-future-message', [recv(NOW, stamp(NOW + 1000, 3)), send(NOW)]),
  clock('recv-then-send-older-message', [recv(NOW, stamp(NOW - 1000, 3)), send(NOW)]),
  clock('recv-then-send-next-millisecond', [recv(NOW, stamp(NOW - 1000, 3)), send(NOW + 1)]),
  clock('recv-then-send-equal-millis-higher-counter', [send(NOW), recv(NOW, stamp(NOW, 5)), send(NOW)]),
  clock('recv-then-send-equal-millis-lower-counter', [
    send(NOW), send(NOW), send(NOW), recv(NOW, stamp(NOW, 1)), send(NOW),
  ]),
  clock('recv-then-send-message-older-than-clock', [send(NOW), recv(NOW, stamp(NOW - 5000, 9)), send(NOW)]),
  clock('recv-then-send-local-clock-ahead', [
    send(NOW), send(NOW - 10), recv(NOW - 10, stamp(NOW - 20, 4)), send(NOW - 10),
  ]),
  clock('recv-then-send-twice', [recv(NOW, stamp(NOW + 1000, 3)), recv(NOW, stamp(NOW + 1000, 3)), send(NOW)]),
  clock('recv-then-send-after-wall-clock-passes-the-message', [
    recv(NOW, stamp(NOW + 1000, 3)), send(NOW + 2000),
  ]),

  // A batch: Actual receives only its latest timestamp.
  clock('recv-batch-ok', [recvBatch(NOW, [stamp(NOW - 3000, 1), stamp(NOW - 1000, 2), stamp(NOW - 2000, 9)])]),
  clock('recv-batch-latest-over-drift', [
    recvBatch(NOW, [stamp(NOW - 1000, 1), stamp(NOW + MAX_DRIFT + 1, 0), stamp(NOW + 1000, 2)]),
  ]),
  clock('recv-batch-latest-within-drift', [
    recvBatch(NOW, [stamp(NOW + 1000, 1), stamp(NOW + 2000, 2)]),
  ]),
  clock('recv-batch-invalid-text', [recvBatch(NOW, [stamp(NOW - 1000, 1), 'garbage'])]),
  clock('recv-batch-empty', [recvBatch(NOW, [])]),
  clock('recv-batch-counter-ffff-latest', [recvBatch(NOW, [stamp(NOW - 1000, 1), stamp(NOW + 1000, 0xffff)])]),
];

const server = (id, steps) => ({ id: `server-${id}`, steps });
const step = (timestamps, now = NOW) => ({ now, since: '1970-01-01T00:00:00.000Z-0000-0000000000000000', timestamps });

// Batches posted to the sync server's own message store (sync-simple.js `sync`).
export const SERVERS = [
  server('valid', [step([stamp(NOW, 0, NODE)])]),
  server('valid-batch', [step([stamp(NOW - 2000, 0, NODE), stamp(NOW - 1000, 1, NODE), stamp(NOW, 2, NODE)])]),
  server('empty-batch', [step([])]),
  server('epoch-timestamp', [step(['1970-01-01T00:00:00.000Z-0000-0000000000000000'])]),
  server('max-timestamp', [step(['9999-12-31T23:59:59.999Z-FFFF-FFFFFFFFFFFFFFFF'])]),
  server('at-drift-limit', [step([stamp(NOW + MAX_DRIFT, 0, NODE)])]),
  server('over-drift-limit', [step([stamp(NOW + MAX_DRIFT + 1, 0, NODE)])]),
  server('far-future', [step(['9999-12-31T23:59:59.998Z-0000-aaaaaaaaaaaaaaaa'])]),
  server('drift-uses-the-server-clock', [step([stamp(NOW + MAX_DRIFT, 0, NODE)], NOW - 1)]),
  server('malformed-word', [step(['garbage'])]),
  server('malformed-empty', [step([''])]),
  server('malformed-counter-too-large', [step([`${WALL}-10000-${NODE}`])]),
  server('malformed-before-epoch', [step(['1969-12-31T23:59:59.999Z-0000-aaaaaaaaaaaaaaaa'])]),
  server('malformed-month-13', [step(['2026-13-08T00:00:00.000Z-0000-aaaaaaaaaaaaaaaa'])]),
  server('malformed-missing-node', [step([`${WALL}-0000`])]),
  server('malformed-node-with-dash', [step([`${WALL}-0000-abc-def`])]),
  server('malformed-pending-draft', [step(['actualist-pending-00000001'])]),
  server('lenient-date-only', [step(['2026-09-08-0000-aaaaaaaaaaaaaaaa'])]),
  server('lenient-no-millis', [step(['2026-09-08T00:00:00Z-0000-aaaaaaaaaaaaaaaa'])]),
  server('lenient-short-counter', [step([`${WALL}-1-aaaaaaaaaaaaaaaa`])]),
  server('lenient-node-underscore', [step([`${WALL}-0000-node_one`])]),
  server('lenient-node-empty', [step([`${WALL}-0000-`])]),
  server('lenient-lowercase-counter', [step([`${WALL}-00af-${NODE}`])]),
  server('batch-bad-last-rejects-all', [step([stamp(NOW - 1000, 0, NODE), stamp(NOW, 1, NODE), 'garbage'])]),
  server('batch-drift-then-malformed', [step([stamp(NOW + MAX_DRIFT + 1, 0, NODE), 'garbage'])]),
  server('batch-malformed-then-drift', [step(['garbage', stamp(NOW + MAX_DRIFT + 1, 0, NODE)])]),
  server('batch-valid-then-drift', [step([stamp(NOW, 0, NODE), stamp(NOW + MAX_DRIFT + 1, 0, NODE)])]),
  server('rejected-batch-stores-nothing-then-valid-batch-succeeds', [
    step([stamp(NOW - 1000, 0, NODE), 'garbage']),
    step([stamp(NOW - 1000, 0, NODE)]),
  ]),
  server('duplicate-of-stored-skips-validation', [
    step([stamp(NOW + MAX_DRIFT, 0, NODE)]),
    step([stamp(NOW + MAX_DRIFT, 0, NODE)], NOW - 1),
  ]),
  server('duplicate-inside-batch', [step([stamp(NOW, 0, NODE), stamp(NOW, 0, NODE)])]),
];

// Cases the Swift replay cannot express, with the reason the manifest records.
export const ORACLE_ONLY_REASONS = new Map([
  ...NON_STRING_PARSE.map(entry => [entry.id, 'Actualist reads timestamps only as Swift Strings, so a null, number, object or already parsed Timestamp has no counterpart']),
  ['server-duplicate-of-stored-skips-validation', "the sync server skips validation for a timestamp it already stores (INSERT OR IGNORE); Actualist's SyncTimestamp.validateRemoteBatch has no stored-message set to skip against"],
]);

export function allCaseIDs() {
  return [
    ...PARSE.map(entry => entry.id),
    ...NON_STRING_PARSE.map(entry => entry.id),
    ...ORDER.map(entry => entry.id),
    ...SINCE.map(entry => entry.id),
    ...CLIENT_IDS.map(entry => entry.id),
    ...CLOCKS.map(entry => entry.id),
    ...SERVERS.map(entry => entry.id),
  ];
}
