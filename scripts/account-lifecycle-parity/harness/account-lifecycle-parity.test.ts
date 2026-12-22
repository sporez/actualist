import MockDate from 'mockdate';
import {
  afterAll,
  afterEach,
  beforeAll,
  beforeEach,
  expect,
  test,
  vi,
} from 'vitest';

import * as asyncStorage from '#platform/server/asyncStorage';
import * as db from '#server/db';
import { loadMappings } from '#server/db/mappings';
import { handlers } from '#server/main';
import { runHandler } from '#server/mutators';
import * as serverPost from '#server/post';
import { app as schedulesApp } from '#server/schedules/app';
import * as serverConfig from '#server/server-config';
import { setSyncingMode } from '#server/sync';
import { loadRules } from '#server/transactions/transaction-rules';
import { clearUndo } from '#server/undo';
import { currentDay } from '#shared/months';

import {
  accountRow,
  crdtCount,
  crdtMarker,
  crdtMessagesSince,
  domainSnapshot,
  FIXED_DATE_INTEGER,
  FIXED_DAY,
  scheduleRows,
  transactionRows,
  writeOracle,
  type JSONPrimitive,
  type JSONValue,
  type NormalizedMessage,
  type OracleCase,
} from './account-lifecycle-parity-support';

vi.mock('#server/post', async importOriginal => {
  const actual = await importOriginal<typeof import('#server/post')>();
  const rejectUnexpectedTransport = (method: string) =>
    vi.fn(() => {
      throw new Error(`Unexpected synthetic oracle ${method} transport call`);
    });

  return {
    ...actual,
    del: rejectUnexpectedTransport('del'),
    get: rejectUnexpectedTransport('get'),
    patch: rejectUnexpectedTransport('patch'),
    post: vi.fn(),
    postBinary: rejectUnexpectedTransport('postBinary'),
  };
});

// A SimpleFIN link ends with Actual's first download (`bankSync.syncAccount`). Actualist links
// without downloading, a deliberate difference, so the link cases replace that download with an
// empty result. What the fixture pins is the bank and account cells written before it.
vi.mock('#server/accounts/sync', async importOriginal => {
  const actual = await importOriginal<typeof import('#server/accounts/sync')>();
  return {
    ...actual,
    syncAccount: vi.fn(async () => ({ added: [], updated: [] })),
  };
});

type AccountSeed = {
  id: string;
  name: string;
  offBudget?: boolean;
  closed?: boolean;
  link?: {
    provider: 'goCardless' | 'simpleFin' | 'pluggyai' | 'akahu' | 'enableBanking';
    bankID: string;
    remoteAccountID: string;
  };
};

type ClosingTransferResult = {
  operationMessages: NormalizedMessage[];
  afterOperation: Awaited<ReturnType<typeof domainSnapshot>>;
  sourceTransaction: Record<string, JSONPrimitive>;
  destinationTransaction: Record<string, JSONPrimitive>;
};

const cases: OracleCase[] = [];
let previousIsTesting: boolean;
const postMock = vi.mocked(serverPost.post);
const tokenMock = vi.mocked(asyncStorage.getItem);
const mockedTransportEntries = [
  ['del', serverPost.del],
  ['get', serverPost.get],
  ['patch', serverPost.patch],
  ['post', serverPost.post],
  ['postBinary', serverPost.postBinary],
] as const;

function jsonObject(value: unknown): Record<string, JSONValue> {
  const normalized: unknown = JSON.parse(JSON.stringify(value));
  if (typeof normalized !== 'object' || normalized === null || Array.isArray(normalized)) {
    throw new Error('Oracle case section must normalize to an object');
  }
  return normalized as Record<string, JSONValue>;
}

function recordCase(
  id: string,
  input: unknown,
  assertions: string[],
  observed: unknown,
): void {
  cases.push({
    id,
    input: jsonObject(input),
    assertions,
    observed: jsonObject(observed),
  });
}

function message(
  dataset: string,
  row: string,
  column: string,
  value: JSONPrimitive,
): NormalizedMessage {
  return { dataset, row, column, value };
}

function expectCell(
  messages: NormalizedMessage[],
  expected: NormalizedMessage,
): void {
  expect(messages).toContainEqual(expected);
}

function rowWithID(
  rows: Array<Record<string, JSONPrimitive>>,
  id: string,
): Record<string, JSONPrimitive> {
  const row = rows.find(value => value.id === id);
  if (!row) throw new Error(`Missing synthetic row ${id}`);
  return row;
}

async function seedAccount(seed: AccountSeed): Promise<void> {
  if (seed.link) {
    const existingBank = await db.first<{ id: string }>(
      'SELECT id FROM banks WHERE id = ?',
      [seed.link.bankID],
    );
    if (!existingBank) {
      await db.insertWithUUID('banks', {
        id: seed.link.bankID,
        bank_id: `remote-${seed.link.bankID}`,
        name: `Synthetic ${seed.link.bankID}`,
      });
    }
  }
  await db.insertAccount({
    id: seed.id,
    name: seed.name,
    offbudget: seed.offBudget ? 1 : 0,
    closed: seed.closed ? 1 : 0,
    ...(seed.link
      ? {
          account_id: seed.link.remoteAccountID,
          bank: seed.link.bankID,
          balance_current: 12_345,
          balance_available: 12_000,
          balance_limit: 50_000,
          account_sync_source: seed.link.provider,
          bank_sync_status: 'ok',
          last_sync: 'synthetic-last-sync',
        }
      : {}),
  });
  await db.insertPayee({
    id: `transfer-${seed.id}`,
    name: '',
    transfer_acct: seed.id,
  });
}

async function seedTransaction({
  id,
  account,
  amount,
  payee = null,
  category = null,
  notes = null,
}: {
  id: string;
  account: string;
  amount: number;
  payee?: string | null;
  category?: string | null;
  notes?: string | null;
}): Promise<void> {
  await runHandler(
    handlers['transaction-add'],
    {
      id,
      account,
      amount,
      payee,
      category,
      notes,
      date: FIXED_DAY,
      cleared: true,
    },
    { name: 'transaction-add' },
  );
}

async function seedSplitFamily(account: string): Promise<void> {
  await db.insertTransaction({
    id: 'split-parent',
    account,
    amount: 1_000,
    date: FIXED_DAY,
    is_parent: true,
    cleared: true,
  });
  await db.insertTransaction({
    id: 'split-child-a',
    account,
    amount: 400,
    date: FIXED_DAY,
    is_child: true,
    parent_id: 'split-parent',
    cleared: true,
  });
  await db.insertTransaction({
    id: 'split-child-b',
    account,
    amount: 600,
    date: FIXED_DAY,
    is_child: true,
    parent_id: 'split-parent',
    cleared: true,
  });
}

async function seedHiddenCategory(): Promise<void> {
  await db.insertCategoryGroup({
    id: 'expense-group',
    name: 'Synthetic expenses',
    is_income: 0,
  });
  await db.insertCategory({
    id: 'hidden-category',
    name: 'Synthetic hidden category',
    cat_group: 'expense-group',
    hidden: 1,
    is_income: 0,
  });
}

function normalizedRemoteCalls(): Array<Record<string, JSONValue>> {
  return postMock.mock.calls.map(call => {
    const headers = call[2] as Record<string, string> | undefined;
    return {
      url: String(call[0]),
      body: JSON.parse(JSON.stringify(call[1] ?? null)) as JSONValue,
      tokenHeaderPresent: Boolean(headers?.['X-ACTUAL-TOKEN']),
    };
  });
}

async function runClosingTransfer({
  sourceOffBudget,
  destinationOffBudget,
  balance,
  categoryID,
}: {
  sourceOffBudget: boolean;
  destinationOffBudget: boolean;
  balance: number;
  categoryID?: string;
}): Promise<ClosingTransferResult> {
  await seedAccount({
    id: 'source',
    name: 'Synthetic source',
    offBudget: sourceOffBudget,
  });
  await seedAccount({
    id: 'destination',
    name: 'Synthetic destination',
    offBudget: destinationOffBudget,
  });
  await seedTransaction({ id: 'opening-row', account: 'source', amount: balance });
  clearUndo();
  const marker = await crdtMarker();
  await runHandler(
    handlers['account-close'],
    {
      id: 'source',
      transferAccountId: 'destination',
      categoryId: categoryID,
    },
    { name: 'account-close' },
  );
  const operationMessages = await crdtMessagesSince(marker);
  const afterOperation = await domainSnapshot();
  const closingTransactions = afterOperation.transactions.filter(
    row => row.notes === 'Closing account' && row.tombstone === 0,
  );
  expect(closingTransactions).toHaveLength(2);
  const sourceTransaction = closingTransactions.find(row => row.acct === 'source');
  const destinationTransaction = closingTransactions.find(
    row => row.acct === 'destination',
  );
  expect(sourceTransaction).toBeDefined();
  expect(destinationTransaction).toBeDefined();
  if (!sourceTransaction || !destinationTransaction) {
    throw new Error('Closing transfer did not produce both synthetic legs');
  }

  expect(await accountRow('source')).toMatchObject({ closed: 1, tombstone: 0 });
  expect(sourceTransaction).toMatchObject({
    amount: -balance,
    date: FIXED_DATE_INTEGER,
    notes: 'Closing account',
    cleared: 1,
    reconciled: 0,
    starting_balance_flag: 0,
    schedule: null,
    tombstone: 0,
  });
  expect(destinationTransaction).toMatchObject({
    amount: balance,
    date: FIXED_DATE_INTEGER,
    notes: 'Closing account',
    category: null,
    cleared: 0,
    reconciled: 0,
    starting_balance_flag: 0,
    schedule: null,
    tombstone: 0,
  });
  expect(sourceTransaction.transferred_id).toBe(destinationTransaction.id);
  expect(destinationTransaction.transferred_id).toBe(sourceTransaction.id);
  expect(sourceTransaction.description).toBe('transfer-destination');
  expect(destinationTransaction.description).toBe('transfer-source');
  expectCell(operationMessages, message('accounts', 'source', 'closed', 1));
  expectCell(
    operationMessages,
    message('transactions', String(sourceTransaction.id), 'amount', -balance),
  );
  expectCell(
    operationMessages,
    message(
      'transactions',
      String(destinationTransaction.id),
      'amount',
      balance,
    ),
  );

  return {
    operationMessages,
    afterOperation,
    sourceTransaction,
    destinationTransaction,
  };
}

beforeAll(() => {
  if (!vi.isMockFunction(asyncStorage.getItem)) {
    throw new Error(
      'Account lifecycle oracle requires mocked asyncStorage.getItem',
    );
  }
  for (const [name, transport] of mockedTransportEntries) {
    if (!vi.isMockFunction(transport)) {
      throw new Error(
        `Account lifecycle oracle requires mocked #server/post.${name}`,
      );
    }
  }
});

beforeEach(async () => {
  previousIsTesting = global.IS_TESTING;
  try {
    vi.clearAllMocks();
    await global.emptyDatabase()();
    await loadMappings();
    await loadRules();
    clearUndo();
    setSyncingMode('offline');
    serverConfig.setServer('https://sync.example');
    tokenMock.mockResolvedValue(null);
    postMock.mockRejectedValue(
      new Error('Unexpected synthetic oracle post transport call'),
    );

    MockDate.set(`${FIXED_DAY}T12:00:00.000Z`);
    global.IS_TESTING = false;
    expect(currentDay()).toBe(FIXED_DAY);
  } catch (error) {
    try {
      global.IS_TESTING = previousIsTesting;
    } finally {
      MockDate.reset();
    }
    throw error;
  }
});

afterEach(async () => {
  try {
    await schedulesApp.stopServices();
  } finally {
    try {
      clearUndo();
    } finally {
      try {
        setSyncingMode('disabled');
      } finally {
        try {
          global.IS_TESTING = previousIsTesting;
        } finally {
          MockDate.reset();
        }
      }
    }
  }
});

afterAll(() => {
  writeOracle(cases);
});

test('rename open account and History inverse emit only the name cell', async () => {
  await seedAccount({ id: 'source', name: 'Before' });
  clearUndo();
  const marker = await crdtMarker();
  await runHandler(
    handlers['account-update'],
    { id: 'source', name: 'After' },
    { name: 'account-update' },
  );
  const operationMessages = await crdtMessagesSince(marker);
  const afterOperation = await accountRow('source');
  expect(operationMessages).toEqual([
    message('accounts', 'source', 'name', 'After'),
  ]);
  expect(afterOperation).toMatchObject({ name: 'After', closed: 0, tombstone: 0 });

  const undoMarker = await crdtMarker();
  await runHandler(handlers.undo, undefined, { name: 'undo' });
  const undoMessages = await crdtMessagesSince(undoMarker);
  const afterUndo = await accountRow('source');
  expect(undoMessages).toEqual([
    message('accounts', 'source', 'name', 'Before'),
  ]);
  expect(afterUndo.name).toBe('Before');

  recordCase(
    'rename-open-history',
    { account: { id: 'source', name: 'Before', closed: false }, name: 'After' },
    [
      'account-update emits only accounts.name',
      'History undo restores the previous name on the same account ID',
    ],
    { operationMessages, afterOperation, undoMessages, afterUndo },
  );
});

test('rename closed account preserves lifecycle and unrelated cells', async () => {
  await seedAccount({ id: 'source', name: 'Closed before', closed: true });
  clearUndo();
  const before = await accountRow('source');
  const marker = await crdtMarker();
  await runHandler(
    handlers['account-update'],
    { id: 'source', name: 'Closed after' },
    { name: 'account-update' },
  );
  const operationMessages = await crdtMessagesSince(marker);
  const after = await accountRow('source');
  expect(operationMessages).toEqual([
    message('accounts', 'source', 'name', 'Closed after'),
  ]);
  expect(after).toEqual({ ...before, name: 'Closed after' });

  recordCase(
    'rename-closed',
    {
      account: { id: 'source', name: 'Closed before', closed: true },
      name: 'Closed after',
    },
    [
      'closed accounts accept account-update',
      'the exact normalized CRDT delta is accounts.name only',
    ],
    { before, operationMessages, after },
  );
});

test('rename core handler records its unchanged whitespace and duplicate input boundary', async () => {
  await seedAccount({ id: 'source', name: 'Original' });
  await seedAccount({ id: 'peer', name: 'Duplicate' });
  clearUndo();
  const marker = await crdtMarker();
  await runHandler(
    handlers['account-update'],
    { id: 'source', name: 'Original' },
    { name: 'account-update' },
  );
  await runHandler(
    handlers['account-update'],
    { id: 'source', name: '  Original  ' },
    { name: 'account-update' },
  );
  await runHandler(
    handlers['account-update'],
    { id: 'source', name: 'Duplicate' },
    { name: 'account-update' },
  );
  await runHandler(
    handlers['account-update'],
    { id: 'source', name: 'duplicate' },
    { name: 'account-update' },
  );
  const operationMessages = await crdtMessagesSince(marker);
  const after = await domainSnapshot();
  expect(operationMessages).toEqual([
    message('accounts', 'source', 'name', 'Original'),
    message('accounts', 'source', 'name', '  Original  '),
    message('accounts', 'source', 'name', 'Duplicate'),
    message('accounts', 'source', 'name', 'duplicate'),
  ]);
  expect(rowWithID(after.accounts, 'source').name).toBe('duplicate');
  expect(rowWithID(after.accounts, 'peer').name).toBe('Duplicate');

  recordCase(
    'rename-handler-input-boundary',
    {
      source: { id: 'source', name: 'Original' },
      peer: { id: 'peer', name: 'Duplicate' },
      submittedNames: [
        'Original',
        '  Original  ',
        'Duplicate',
        'duplicate',
      ],
    },
    [
      'the core handler emits a name cell even when the value is unchanged',
      'the core handler does not trim outer whitespace',
      'the core handler does not reject exact or case-variant duplicate names',
      'desktop input validation is therefore a separate boundary, not handler behavior',
    ],
    { operationMessages, after },
  );
});

test('reopen, repeated reopen, and History preserve the same identity', async () => {
  await seedAccount({ id: 'source', name: 'Closed', closed: true });
  clearUndo();
  const firstMarker = await crdtMarker();
  await runHandler(
    handlers['account-reopen'],
    { id: 'source' },
    { name: 'account-reopen' },
  );
  const firstMessages = await crdtMessagesSince(firstMarker);
  expect(firstMessages).toEqual([
    message('accounts', 'source', 'closed', 0),
  ]);
  expect(await accountRow('source')).toMatchObject({ id: 'source', closed: 0 });

  const undoMarker = await crdtMarker();
  await runHandler(handlers.undo, undefined, { name: 'undo' });
  const undoMessages = await crdtMessagesSince(undoMarker);
  expect(undoMessages).toEqual([
    message('accounts', 'source', 'closed', 1),
  ]);

  const repeatMarker = await crdtMarker();
  await runHandler(
    handlers['account-reopen'],
    { id: 'source' },
    { name: 'account-reopen' },
  );
  await runHandler(
    handlers['account-reopen'],
    { id: 'source' },
    { name: 'account-reopen' },
  );
  const repeatMessages = await crdtMessagesSince(repeatMarker);
  expect(repeatMessages).toEqual([
    message('accounts', 'source', 'closed', 0),
    message('accounts', 'source', 'closed', 0),
  ]);
  const afterRepeat = await accountRow('source');

  recordCase(
    'reopen-repeat-history',
    { account: { id: 'source', closed: true }, repeatedCalls: 2 },
    [
      'reopen writes accounts.closed = 0 on the same ID',
      'History undo restores closed = 1',
      'the pinned upstream handler emits another closed = 0 cell for a repeated reopen',
    ],
    { firstMessages, undoMessages, repeatMessages, afterRepeat },
  );
});

test('empty close tombstones only the account and History restores it', async () => {
  await seedAccount({ id: 'source', name: 'Empty' });
  clearUndo();
  const marker = await crdtMarker();
  await runHandler(
    handlers['account-close'],
    { id: 'source' },
    { name: 'account-close' },
  );
  const operationMessages = await crdtMessagesSince(marker);
  const afterOperation = await domainSnapshot();
  expect(operationMessages).toEqual([
    message('accounts', 'source', 'tombstone', 1),
  ]);
  expect(rowWithID(afterOperation.accounts, 'source').tombstone).toBe(1);
  expect(rowWithID(afterOperation.payees, 'transfer-source')).toMatchObject({
    tombstone: 0,
    transfer_acct: 'source',
  });

  const undoMarker = await crdtMarker();
  await runHandler(handlers.undo, undefined, { name: 'undo' });
  const undoMessages = await crdtMessagesSince(undoMarker);
  const afterUndo = await domainSnapshot();
  expect(undoMessages).toEqual([
    message('accounts', 'source', 'tombstone', 0),
  ]);
  expect(rowWithID(afterUndo.accounts, 'source').tombstone).toBe(0);

  recordCase(
    'close-empty-history',
    { account: { id: 'source', livePhysicalTransactionCount: 0 } },
    [
      'empty close tombstones the account instead of setting closed',
      'empty close leaves the transfer payee live',
      'History undo resurrects the account',
    ],
    { operationMessages, afterOperation, undoMessages, afterUndo },
  );
});

test('nonempty exact-zero close writes closed without a transfer', async () => {
  await seedAccount({ id: 'source', name: 'Zero' });
  await seedTransaction({ id: 'zero-row', account: 'source', amount: 0 });
  clearUndo();
  const marker = await crdtMarker();
  await runHandler(
    handlers['account-close'],
    { id: 'source' },
    { name: 'account-close' },
  );
  const operationMessages = await crdtMessagesSince(marker);
  const after = await domainSnapshot();
  expect(operationMessages).toEqual([
    message('accounts', 'source', 'closed', 1),
  ]);
  expect(rowWithID(after.accounts, 'source')).toMatchObject({
    closed: 1,
    tombstone: 0,
  });
  expect(after.transactions.filter(row => row.notes === 'Closing account')).toEqual(
    [],
  );

  recordCase(
    'close-zero',
    { account: { id: 'source', physicalRows: [{ id: 'zero-row', amount: 0 }] } },
    [
      'a physical live row prevents empty deletion',
      'exact zero closes with accounts.closed = 1 and creates no transfer',
    ],
    { operationMessages, after },
  );
});

test('positive on-budget close creates signed transfer and History removes it', async () => {
  const result = await runClosingTransfer({
    sourceOffBudget: false,
    destinationOffBudget: false,
    balance: 4_250,
  });
  expect(result.sourceTransaction.category).toBeNull();
  const undoMarker = await crdtMarker();
  await runHandler(handlers.undo, undefined, { name: 'undo' });
  const undoMessages = await crdtMessagesSince(undoMarker);
  const afterUndo = await domainSnapshot();
  expect(rowWithID(afterUndo.accounts, 'source').closed).toBe(0);
  const undoneClosingRows = afterUndo.transactions.filter(
    row => row.notes === 'Closing account',
  );
  expect(undoneClosingRows).toHaveLength(2);
  expect(undoneClosingRows.every(row => row.tombstone === 1)).toBe(true);
  expect(undoMessages.filter(value => value.dataset === 'accounts')).toContainEqual(
    message('accounts', 'source', 'closed', 0),
  );

  recordCase(
    'close-positive-on-to-on-history',
    {
      source: { id: 'source', offBudget: false, balance: 4_250 },
      destination: { id: 'destination', offBudget: false },
    },
    [
      'source closing amount is -balance and destination amount is balance',
      'same-budget-type transfer category is null',
      'History restores open state and tombstones both created transfer legs',
    ],
    { ...result, undoMessages, afterUndo },
  );
});

test('negative on-budget close reverses transfer signs', async () => {
  const result = await runClosingTransfer({
    sourceOffBudget: false,
    destinationOffBudget: false,
    balance: -2_300,
  });
  expect(result.sourceTransaction.amount).toBe(2_300);
  expect(result.destinationTransaction.amount).toBe(-2_300);

  recordCase(
    'close-negative-on-to-on',
    {
      source: { id: 'source', offBudget: false, balance: -2_300 },
      destination: { id: 'destination', offBudget: false },
    },
    [
      'negative balances use the same source = -balance rule',
      'the paired destination keeps the original signed balance',
    ],
    result,
  );
});

test('on-budget to off-budget close preserves the selected hidden category', async () => {
  await seedHiddenCategory();
  const result = await runClosingTransfer({
    sourceOffBudget: false,
    destinationOffBudget: true,
    balance: 3_100,
    categoryID: 'hidden-category',
  });
  expect(result.sourceTransaction.category).toBe('hidden-category');
  expect(result.destinationTransaction.category).toBeNull();
  expectCell(
    result.operationMessages,
    message(
      'transactions',
      String(result.sourceTransaction.id),
      'category',
      'hidden-category',
    ),
  );

  recordCase(
    'close-on-to-off-hidden-category',
    {
      source: { id: 'source', offBudget: false, balance: 3_100 },
      destination: { id: 'destination', offBudget: true },
      category: { id: 'hidden-category', hidden: true },
    },
    [
      'on-budget to off-budget keeps the supplied category on the source leg',
      'a hidden live category is accepted by the real handler path',
      'the paired destination leg remains uncategorized',
    ],
    result,
  );
});

test('off-budget to on-budget close needs no category', async () => {
  const result = await runClosingTransfer({
    sourceOffBudget: true,
    destinationOffBudget: false,
    balance: 1_700,
  });
  expect(result.sourceTransaction.category).toBeNull();
  expect(result.destinationTransaction.category).toBeNull();

  recordCase(
    'close-off-to-on',
    {
      source: { id: 'source', offBudget: true, balance: 1_700 },
      destination: { id: 'destination', offBudget: false },
      category: null,
    },
    [
      'off-budget to on-budget succeeds without a category',
      'both persisted transfer legs are uncategorized',
    ],
    result,
  );
});

test('off-budget to off-budget close clears category semantics', async () => {
  const result = await runClosingTransfer({
    sourceOffBudget: true,
    destinationOffBudget: true,
    balance: 900,
  });
  expect(result.sourceTransaction.category).toBeNull();
  expect(result.destinationTransaction.category).toBeNull();

  recordCase(
    'close-off-to-off',
    {
      source: { id: 'source', offBudget: true, balance: 900 },
      destination: { id: 'destination', offBudget: true },
      category: null,
    },
    [
      'off-budget to off-budget succeeds without a category',
      'same-type transfer cleanup leaves both legs uncategorized',
    ],
    result,
  );
});

test('self-transfer close refuses before any CRDT/domain mutation', async () => {
  await seedAccount({ id: 'source', name: 'Self' });
  await seedTransaction({ id: 'balance-row', account: 'source', amount: 500 });
  clearUndo();
  const before = await domainSnapshot();
  const marker = await crdtMarker();
  const countBefore = await crdtCount();
  await expect(
    runHandler(
      handlers['account-close'],
      { id: 'source', transferAccountId: 'source' },
      { name: 'account-close' },
    ),
  ).rejects.toThrow(/transfer account can not be the account being closed/);
  const operationMessages = await crdtMessagesSince(marker);
  const after = await domainSnapshot();
  expect(operationMessages).toEqual([]);
  expect(await crdtCount()).toBe(countBefore);
  expect(after).toEqual(before);

  recordCase(
    'close-self-transfer-refusal',
    {
      source: { id: 'source', balance: 500 },
      transferAccountId: 'source',
    },
    [
      'self transfer throws the pinned API error',
      'refusal emits zero CRDT cells and leaves selected domain rows unchanged',
    ],
    { operationMessages, before, after },
  );
});

test('split parent is excluded while children contribute to close balance', async () => {
  await seedAccount({ id: 'source', name: 'Split source' });
  await seedAccount({ id: 'destination', name: 'Split destination' });
  await seedSplitFamily('source');
  await seedTransaction({ id: 'ordinary-row', account: 'source', amount: 300 });
  clearUndo();
  const marker = await crdtMarker();
  await runHandler(
    handlers['account-close'],
    { id: 'source', transferAccountId: 'destination' },
    { name: 'account-close' },
  );
  const operationMessages = await crdtMessagesSince(marker);
  const after = await domainSnapshot();
  const sourceClosingRow = after.transactions.find(
    row => row.acct === 'source' && row.notes === 'Closing account',
  );
  expect(sourceClosingRow).toBeDefined();
  expect(sourceClosingRow?.amount).toBe(-1_300);
  expect(after.transactions.filter(row => row.acct === 'source')).toHaveLength(5);

  recordCase(
    'close-split-balance',
    {
      source: {
        id: 'source',
        rows: [
          { id: 'split-parent', amount: 1_000, isParent: true },
          { id: 'split-child-a', amount: 400, isChild: true },
          { id: 'split-child-b', amount: 600, isChild: true },
          { id: 'ordinary-row', amount: 300 },
        ],
      },
      destination: { id: 'destination' },
    },
    [
      'close balance sums live non-parent rows: 400 + 600 + 300',
      'the physical parent still contributes to transaction count',
      'the source closing leg is -1300 rather than double-counting the parent',
    ],
    { operationMessages, after, sourceClosingRow },
  );
});

async function seedSourceSchedule(): Promise<void> {
  await runHandler(
    handlers['schedule/create'],
    {
      schedule: {
        id: 'schedule-source',
        name: 'Synthetic schedule',
        posts_transaction: true,
      },
      conditions: [
        { op: 'is', field: 'account', value: 'source' },
        { op: 'is', field: 'amount', value: -775 },
        { op: 'is', field: 'date', value: FIXED_DAY },
      ],
    },
    { name: 'schedule/create' },
  );
}

async function forceDelete() {
  clearUndo();
  const marker = await crdtMarker();
  await runHandler(
    handlers['account-close'],
    { id: 'source', forced: true },
    { name: 'account-close' },
  );
  const operationMessages = await crdtMessagesSince(marker);
  const after = await domainSnapshot();
  return { operationMessages, after };
}

test('forced simple delete tombstones source rows, transfer payee, and account', async () => {
  await seedAccount({ id: 'source', name: 'Forced simple' });
  await seedTransaction({ id: 'simple-a', account: 'source', amount: 100 });
  await seedTransaction({ id: 'simple-b', account: 'source', amount: -40 });
  const { operationMessages, after } = await forceDelete();
  for (const transactionID of ['simple-a', 'simple-b']) {
    expectCell(
      operationMessages,
      message('transactions', transactionID, 'tombstone', 1),
    );
    expect(rowWithID(after.transactions, transactionID).tombstone).toBe(1);
  }
  expectCell(operationMessages, message('accounts', 'source', 'tombstone', 1));
  expectCell(
    operationMessages,
    message('payees', 'transfer-source', 'tombstone', 1),
  );
  expect(rowWithID(after.accounts, 'source').tombstone).toBe(1);
  expect(rowWithID(after.payees, 'transfer-source').tombstone).toBe(1);

  recordCase(
    'forced-delete-simple',
    { account: { id: 'source', transactionIDs: ['simple-a', 'simple-b'] } },
    [
      'forced close tombstones every source transaction',
      'forced close tombstones the source transfer payee and account',
      'no synthetic balancing transfer is created',
    ],
    { operationMessages, after },
  );
});

test('forced split-transfer graph delete preserves and detaches opposite leg', async () => {
  await seedAccount({ id: 'source', name: 'Graph source' });
  await seedAccount({ id: 'destination', name: 'Graph destination' });
  await seedSplitFamily('source');
  await seedTransaction({
    id: 'source-transfer',
    account: 'source',
    amount: -700,
    payee: 'transfer-destination',
    notes: 'Synthetic existing transfer',
  });
  const seededRows = await transactionRows(['source', 'destination']);
  const sourceTransfer = rowWithID(seededRows, 'source-transfer');
  const counterpartID = String(sourceTransfer.transferred_id);
  expect(counterpartID).not.toBe('null');
  const { operationMessages, after } = await forceDelete();
  for (const sourceID of [
    'split-parent',
    'split-child-a',
    'split-child-b',
    'source-transfer',
  ]) {
    expect(rowWithID(after.transactions, sourceID).tombstone).toBe(1);
    expectCell(
      operationMessages,
      message('transactions', sourceID, 'tombstone', 1),
    );
  }
  const counterpart = rowWithID(after.transactions, counterpartID);
  expect(counterpart).toMatchObject({
    acct: 'destination',
    amount: 700,
    description: null,
    transferred_id: null,
    tombstone: 0,
  });
  expectCell(
    operationMessages,
    message('transactions', counterpartID, 'description', null),
  );
  expectCell(
    operationMessages,
    message('transactions', counterpartID, 'transferred_id', null),
  );
  expect(rowWithID(after.payees, 'transfer-source').tombstone).toBe(1);
  expect(rowWithID(after.accounts, 'source').tombstone).toBe(1);

  recordCase(
    'forced-delete-split-transfer-graph',
    {
      source: {
        id: 'source',
        splitFamily: ['split-parent', 'split-child-a', 'split-child-b'],
        transfer: 'source-transfer',
      },
      destination: { id: 'destination', counterpartID },
    },
    [
      'forced close tombstones split parent, split children, and source transfer',
      'the opposite transfer row survives with amount/date/notes/account intact',
      'the opposite row clears payee and transfer_id only',
      'the source transfer payee and account are tombstoned',
    ],
    { operationMessages, seededRows, after, counterpart },
  );
});

test('forced deletion unlinks before deleting a balanced scheduled account', async () => {
  schedulesApp.startServices();
  await seedAccount({
    id: 'source', name: 'Linked zero',
    link: { provider: 'simpleFin', bankID: 'bank-1', remoteAccountID: 'remote-account' },
  });
  await seedTransaction({ id: 'settled', account: 'source', amount: 100 });
  await seedTransaction({ id: 'outstanding', account: 'source', amount: -100 });
  await db.run("UPDATE transactions SET reconciled = 1 WHERE id = 'settled'");
  await db.run("UPDATE transactions SET cleared = 0 WHERE id = 'outstanding'");
  await seedSourceSchedule();
  const schedules = await scheduleRows();
  const result = await forceDelete();
  expect(result.after.transactions.map(row => row.tombstone)).toEqual([1, 1]);
  expect(result.after.accounts[0]).toMatchObject({ bank: null, tombstone: 1, closed: 0 });
  expect(await scheduleRows()).toEqual(schedules);
  recordCase('forced-delete-linked-zero', { provider: 'simpleFin', balance: 0 },
    ['unlink and delete both rows without changing the schedule or rule'], result);
});

test('forced deletion requires a transfer payee before the batch', async () => {
  await seedAccount({ id: 'source', name: 'Missing payee' });
  await seedTransaction({ id: 'ordinary', account: 'source', amount: 100 });
  await db.run("DELETE FROM payees WHERE transfer_acct = 'source'");
  const before = await domainSnapshot();
  const marker = await crdtMarker();
  await expect(forceDelete()).rejects.toThrow('Transfer payee with account ID source not found.');
  const operationMessages = await crdtMessagesSince(marker);
  const after = await domainSnapshot();
  expect(operationMessages).toEqual([]);
  expect(after).toEqual(before);
  recordCase('forced-delete-missing-payee', { transferPayee: null },
    ['missing transfer payee refuses the batch'], { operationMessages, after, threw: true });
});

test('forced deletion unlinks before discovering the missing transfer payee', async () => {
  await seedAccount({
    id: 'source', name: 'Missing payee',
    link: { provider: 'simpleFin', bankID: 'bank-1', remoteAccountID: 'remote-account' },
  });
  await seedTransaction({ id: 'ordinary', account: 'source', amount: 100 });
  await db.run("DELETE FROM payees WHERE transfer_acct = 'source'");
  const before = await domainSnapshot();
  const marker = await crdtMarker();
  await expect(forceDelete()).rejects.toThrow('Transfer payee with account ID source not found.');
  const operationMessages = await crdtMessagesSince(marker);
  const after = await domainSnapshot();
  const cleared = ['account_id', 'bank', 'balance_current', 'balance_available',
    'balance_limit', 'account_sync_source', 'bank_sync_status'];
  expect(operationMessages).toEqual(cleared.map(column => message('accounts', 'source', column, null)));
  expect(after).toEqual({
    ...before,
    accounts: [{ ...before.accounts[0], ...Object.fromEntries(cleared.map(key => [key, null])) }],
  });
  recordCase('forced-delete-linked-missing-payee', { provider: 'simpleFin', transferPayee: null },
    ['unlink commits before the missing payee refuses deletion'], { before, operationMessages, after, threw: true });
});

test('forced deletion skips undated rows and children without a live parent', async () => {
  await seedAccount({ id: 'source', name: 'Filtered rows' });
  await seedSplitFamily('source');
  await seedTransaction({ id: 'undated', account: 'source', amount: 100 });
  await db.run("UPDATE transactions SET date = NULL WHERE id = 'undated'");
  await db.run("UPDATE transactions SET tombstone = 1 WHERE id = 'split-parent'");
  await db.run("UPDATE transactions SET parent_id = 'missing' WHERE id = 'split-child-b'");
  const before = await transactionRows(['source']);
  const result = await forceDelete();
  expect(result.after.transactions).toEqual(before);
  expect(result.after.payees[0].tombstone).toBe(1);
  recordCase('forced-delete-filtered-rows', { visibleRows: 0 },
    ['physical rows trigger forced deletion but no transaction is selected'], result);
});

test('forced deletion detaches the surviving split child in place', async () => {
  await seedAccount({ id: 'source', name: 'Child source' });
  await seedAccount({ id: 'destination', name: 'Child destination' });
  await seedSplitFamily('destination');
  await seedTransaction({ id: 'paired', account: 'source', amount: -400 });
  await db.run(`UPDATE transactions SET description = 'transfer-source',
    transferred_id = 'paired', notes = 'Child note', reconciled = 1 WHERE id = 'split-child-a'`);
  await db.run(`UPDATE transactions SET description = 'transfer-destination',
    transferred_id = 'split-child-a' WHERE id = 'paired'`);
  const seededRows = await transactionRows(['source', 'destination']);
  const result = await forceDelete();
  const counterpart = rowWithID(result.after.transactions, 'split-child-a');
  expect(counterpart).toEqual({
    ...rowWithID(seededRows, 'split-child-a'), description: null, transferred_id: null,
  });
  recordCase('forced-delete-surviving-child', { counterpartID: 'split-child-a' },
    ['preserve the child and its family, clearing only the payee and transfer link'],
    { ...result, seededRows, counterpart });
});

test('forced deletion clears every named opposite, even a missing or unrelated row', async () => {
  await seedAccount({ id: 'source', name: 'Mixed links' });
  await seedAccount({ id: 'destination', name: 'Other account' });
  await db.insertPayee({ id: 'shop', name: 'Shop' });
  for (const [id, account, amount, opposite, payee] of [
    ['wrong', 'source', -10, 'unrelated', 'transfer-destination'],
    ['dangling', 'source', -20, 'missing', 'transfer-destination'],
    ['unrelated', 'destination', -30, null, 'shop'],
    ['valid', 'source', -40, 'peer', 'transfer-destination'],
    ['peer', 'destination', 40, 'valid', 'transfer-source'],
    ['internal-a', 'source', -50, 'internal-b', 'transfer-source'],
    ['internal-b', 'source', 50, 'internal-a', 'transfer-source'],
    ['old', 'source', -60, 'deleted', 'transfer-destination'],
    ['deleted', 'destination', 60, 'old', 'transfer-source'],
  ] as const) {
    await seedTransaction({ id, account, amount });
    await db.run('UPDATE transactions SET transferred_id = ?, description = ? WHERE id = ?',
      [opposite, payee, id]);
  }
  await db.run("UPDATE transactions SET tombstone = 1 WHERE id = 'deleted'");
  const seededRows = await transactionRows(['source', 'destination']);
  const result = await forceDelete();
  for (const id of ['unrelated', 'missing', 'peer', 'internal-a', 'internal-b', 'deleted']) {
    for (const column of ['description', 'transferred_id']) {
      expectCell(result.operationMessages, message('transactions', id, column, null));
    }
    expect(rowWithID(result.after.transactions, id)).toMatchObject({
      description: null, transferred_id: null,
    });
  }
  const counterpart = rowWithID(result.after.transactions, 'peer');
  recordCase('forced-delete-damaged-links', { counterpartID: 'peer' },
    ['clear named rows even without a return link, including a missing row',
     'clear reciprocal legs even when both are deleted or one is already tombstoned'],
    { ...result, seededRows, counterpart });
});

// The account cells a link writes; the download tail's last_sync and bank_sync_status are not.
const LINK_COLUMNS = new Set(['account_id', 'bank', 'account_sync_source']);

type SimpleFinExternalAccount = {
  account_id: string;
  name: string;
  institution: string | null;
  orgDomain: string | null;
  orgId: string;
  balance: string;
};

// The account shape the desktop client builds from the SimpleFIN accounts response
// (useBuiltInBankSyncProviders): institution is SimpleFIN's org.name.
function simpleFinAccount(
  overrides: Partial<SimpleFinExternalAccount> = {},
): SimpleFinExternalAccount {
  return {
    account_id: 'remote-account-simplefin',
    name: 'Synthetic checking',
    institution: 'Synthetic Bank',
    orgDomain: 'synthetic.example',
    orgId: 'org-synthetic',
    balance: '0.00',
    ...overrides,
  };
}

async function seedBank(id: string, bankID: string, name: string): Promise<void> {
  await db.insertWithUUID('banks', { id, bank_id: bankID, name });
}

// Links the unlinked account `source` the way the link modal does for an existing account.
async function linkSimpleFinSource(externalAccount: SimpleFinExternalAccount) {
  await seedAccount({ id: 'source', name: 'Synthetic source' });
  clearUndo();
  const marker = await crdtMarker();
  await runHandler(
    handlers['simplefin-accounts-link'],
    { externalAccount, upgradingId: 'source' },
    { name: 'simplefin-accounts-link' },
  );
  const operationMessages = await crdtMessagesSince(marker);
  const after = await domainSnapshot();
  const account = await accountRow('source');
  return {
    operationMessages,
    linkMessages: operationMessages.filter(
      item =>
        item.dataset === 'banks' ||
        (item.dataset === 'accounts' && LINK_COLUMNS.has(item.column)),
    ),
    bankRows: after.banks.map(({ id, bank_id, name }) => ({ id, bank_id, name })),
    accountLink: {
      account_id: account.account_id,
      bank: account.bank,
      account_sync_source: account.account_sync_source,
    },
    after,
  };
}

test('SimpleFIN link creates the bank row through messages', async () => {
  const externalAccount = simpleFinAccount();
  const observed = await linkSimpleFinSource(externalAccount);
  const bank = observed.accountLink.bank;
  expect(typeof bank).toBe('string');
  expectCell(observed.linkMessages, message('banks', String(bank), 'bank_id', 'synthetic.example'));
  expectCell(observed.linkMessages, message('banks', String(bank), 'name', 'Synthetic Bank'));
  expectCell(observed.linkMessages, message('accounts', 'source', 'account_sync_source', 'simpleFin'));
  expect(postMock).not.toHaveBeenCalled();

  recordCase(
    'link-simplefin-new-bank',
    { account: { id: 'source', linked: false }, externalAccount },
    [
      'a new bank row is inserted through bank_id and name messages',
      'the account points at the new bank with its SimpleFIN account id and source',
      'the first download is replaced by an empty result',
    ],
    observed,
  );
});

test('SimpleFIN link reuses a bank with the same id and name', async () => {
  await seedBank('bank-existing', 'synthetic.example', 'Synthetic Bank');
  const externalAccount = simpleFinAccount();
  const observed = await linkSimpleFinSource(externalAccount);
  expect(observed.linkMessages.filter(item => item.dataset === 'banks')).toEqual([]);
  expect(observed.accountLink.bank).toBe('bank-existing');

  recordCase(
    'link-simplefin-existing-bank',
    {
      account: { id: 'source', linked: false },
      bank: { id: 'bank-existing', bank_id: 'synthetic.example', name: 'Synthetic Bank' },
      externalAccount,
    },
    [
      'a bank row with the same bank_id and name is reused',
      'no banks message is written',
    ],
    observed,
  );
});

test('SimpleFIN link creates a new bank when the name differs', async () => {
  await seedBank('bank-existing', 'synthetic.example', 'Other Bank');
  const externalAccount = simpleFinAccount();
  const observed = await linkSimpleFinSource(externalAccount);
  expect(observed.accountLink.bank).not.toBe('bank-existing');
  expect(observed.bankRows).toHaveLength(2);

  recordCase(
    'link-simplefin-same-domain-other-name',
    {
      account: { id: 'source', linked: false },
      bank: { id: 'bank-existing', bank_id: 'synthetic.example', name: 'Other Bank' },
      externalAccount,
    },
    [
      'the same bank_id with a different name is a separate connection',
      'a second bank row is inserted',
    ],
    observed,
  );
});

test('SimpleFIN link without institution or domain uses the org id and a null name', async () => {
  const externalAccount = simpleFinAccount({ institution: null, orgDomain: null });
  const observed = await linkSimpleFinSource(externalAccount);
  const bank = String(observed.accountLink.bank);
  expectCell(observed.linkMessages, message('banks', bank, 'bank_id', 'org-synthetic'));
  expectCell(observed.linkMessages, message('banks', bank, 'name', null));

  recordCase(
    'link-simplefin-no-institution-or-domain',
    { account: { id: 'source', linked: false }, externalAccount },
    [
      'bank_id falls back to the org id',
      'a missing institution is stored as a null name',
    ],
    observed,
  );
});

test('SimpleFIN unlink clears local link cells without a remote call', async () => {
  await seedAccount({
    id: 'source',
    name: 'SimpleFIN',
    link: {
      provider: 'simpleFin',
      bankID: 'bank-simplefin',
      remoteAccountID: 'remote-account-simplefin',
    },
  });
  clearUndo();
  const marker = await crdtMarker();
  await runHandler(
    handlers['account-unlink'],
    { id: 'source' },
    { name: 'account-unlink' },
  );
  const operationMessages = await crdtMessagesSince(marker);
  const after = await accountRow('source');
  expect(operationMessages).toEqual([
    message('accounts', 'source', 'account_id', null),
    message('accounts', 'source', 'bank', null),
    message('accounts', 'source', 'balance_current', null),
    message('accounts', 'source', 'balance_available', null),
    message('accounts', 'source', 'balance_limit', null),
    message('accounts', 'source', 'account_sync_source', null),
    message('accounts', 'source', 'bank_sync_status', null),
  ]);
  expect(after).toMatchObject({
    account_id: null,
    bank: null,
    balance_current: null,
    balance_available: null,
    balance_limit: null,
    account_sync_source: null,
    bank_sync_status: null,
    last_sync: 'synthetic-last-sync',
  });
  expect(postMock).not.toHaveBeenCalled();

  recordCase(
    'unlink-simplefin',
    {
      account: {
        id: 'source',
        provider: 'simpleFin',
        linked: true,
        lastSync: 'synthetic-last-sync',
      },
    },
    [
      'SimpleFIN unlink clears the seven pinned local link/balance/status cells',
      'last_sync is preserved',
      'SimpleFIN unlink makes no remote provider call',
    ],
    { operationMessages, after, remoteCalls: normalizedRemoteCalls() },
  );
});

test('GoCardless last bank reference calls mocked remote removal', async () => {
  await seedAccount({
    id: 'source',
    name: 'GoCardless last',
    link: {
      provider: 'goCardless',
      bankID: 'bank-gocardless',
      remoteAccountID: 'remote-account-gocardless',
    },
  });
  tokenMock.mockResolvedValue('synthetic-token');
  postMock.mockResolvedValueOnce({});
  clearUndo();
  const marker = await crdtMarker();
  await runHandler(
    handlers['account-unlink'],
    { id: 'source' },
    { name: 'account-unlink' },
  );
  const operationMessages = await crdtMessagesSince(marker);
  const remoteCalls = normalizedRemoteCalls();
  expect(remoteCalls).toHaveLength(1);
  expect(remoteCalls[0]).toMatchObject({
    body: { requisitionId: 'remote-bank-gocardless' },
    tokenHeaderPresent: true,
  });
  expect(String(remoteCalls[0].url)).toMatch(/\/remove-account$/);
  expect(await accountRow('source')).toMatchObject({ bank: null });

  recordCase(
    'unlink-gocardless-last-reference',
    { account: { id: 'source', provider: 'goCardless' }, bankReferenceCount: 1 },
    [
      'local unlink happens before remote removal',
      'the last bank reference calls the mocked remove-account route once',
      'fixture output records token presence but not token bytes',
    ],
    { operationMessages, after: await accountRow('source'), remoteCalls },
  );
});

test('GoCardless shared bank suppresses remote removal', async () => {
  const link = {
    provider: 'goCardless' as const,
    bankID: 'bank-gocardless',
    remoteAccountID: 'remote-account-a',
  };
  await seedAccount({ id: 'source', name: 'GoCardless A', link });
  await seedAccount({
    id: 'peer',
    name: 'GoCardless B',
    link: { ...link, remoteAccountID: 'remote-account-b' },
  });
  tokenMock.mockResolvedValue('synthetic-token');
  clearUndo();
  const marker = await crdtMarker();
  await runHandler(
    handlers['account-unlink'],
    { id: 'source' },
    { name: 'account-unlink' },
  );
  const operationMessages = await crdtMessagesSince(marker);
  expect(postMock).not.toHaveBeenCalled();
  expect(await accountRow('source')).toMatchObject({ bank: null });
  expect(await accountRow('peer')).toMatchObject({ bank: 'bank-gocardless' });

  recordCase(
    'unlink-gocardless-shared-bank',
    {
      account: { id: 'source', provider: 'goCardless' },
      peer: { id: 'peer', sameBank: true },
    },
    [
      'source local link cells clear',
      'a remaining shared-bank reference suppresses remote removal',
      'the peer link is unchanged',
    ],
    {
      operationMessages,
      source: await accountRow('source'),
      peer: await accountRow('peer'),
      remoteCalls: normalizedRemoteCalls(),
    },
  );
});

test('GoCardless unlink without token remains a local success', async () => {
  await seedAccount({
    id: 'source',
    name: 'GoCardless no token',
    link: {
      provider: 'goCardless',
      bankID: 'bank-gocardless',
      remoteAccountID: 'remote-account-gocardless',
    },
  });
  tokenMock.mockResolvedValue(null);
  clearUndo();
  const marker = await crdtMarker();
  await runHandler(
    handlers['account-unlink'],
    { id: 'source' },
    { name: 'account-unlink' },
  );
  const operationMessages = await crdtMessagesSince(marker);
  expect(postMock).not.toHaveBeenCalled();
  const after = await accountRow('source');
  expect(after.bank).toBeNull();

  recordCase(
    'unlink-gocardless-without-token',
    { account: { id: 'source', provider: 'goCardless' }, userTokenPresent: false },
    [
      'GoCardless local link cells clear before token lookup decides remote work',
      'an absent token suppresses remote removal without reverting local unlink',
    ],
    { operationMessages, after, remoteCalls: normalizedRemoteCalls() },
  );
});

test('GoCardless remote failure is swallowed after local unlink', async () => {
  await seedAccount({
    id: 'source',
    name: 'GoCardless remote failure',
    link: {
      provider: 'goCardless',
      bankID: 'bank-gocardless',
      remoteAccountID: 'remote-account-gocardless',
    },
  });
  tokenMock.mockResolvedValue('synthetic-token');
  postMock.mockRejectedValueOnce(new Error('synthetic remote failure'));
  clearUndo();
  const marker = await crdtMarker();
  await expect(
    runHandler(
      handlers['account-unlink'],
      { id: 'source' },
      { name: 'account-unlink' },
    ),
  ).resolves.toBe('ok');
  const operationMessages = await crdtMessagesSince(marker);
  const after = await accountRow('source');
  expect(after.bank).toBeNull();
  expect(postMock).toHaveBeenCalledOnce();

  recordCase(
    'unlink-gocardless-remote-failure',
    {
      account: { id: 'source', provider: 'goCardless' },
      remoteResult: 'synthetic rejection',
    },
    [
      'remote removal is mocked and attempted once',
      'the handler swallows the remote rejection',
      'local unlink remains committed',
    ],
    { operationMessages, after, remoteCalls: normalizedRemoteCalls() },
  );
});

test.each([
  ['close', 'bank'], ['delete', 'config'],
] as const)('GoCardless %s stops after unlink without a %s', async (action, missing) => {
  await seedAccount({
    id: 'source', name: 'Linked close',
    link: { provider: 'goCardless', bankID: 'bank-1', remoteAccountID: 'remote-account' },
  });
  if (action === 'close') {
    await seedTransaction({ id: 'zero-row', account: 'source', amount: 0 });
  }
  if (missing === 'bank') await db.run("DELETE FROM banks WHERE id = 'bank-1'");
  tokenMock.mockResolvedValue('synthetic-token');
  clearUndo();
  const marker = await crdtMarker();
  const config = missing === 'config' ? vi.spyOn(serverConfig, 'getServer').mockReturnValue(null) : null;
  try {
    await expect(runHandler(handlers['account-close'], { id: 'source' }, { name: 'account-close' }))
      .rejects.toThrow(missing === 'bank' ? 'Bank with ID bank-1 not found.' : 'Failed to get server config.');
  } finally {
    config?.mockRestore();
  }
  const operationMessages = await crdtMessagesSince(marker);
  const after = await accountRow('source');
  expect(operationMessages).toHaveLength(7);
  expect(after).toMatchObject({ closed: 0, tombstone: 0, bank: null, account_sync_source: null });
  expect(postMock).not.toHaveBeenCalled();
  recordCase(
    `${action}-gocardless-missing-${missing}`,
    { action, missing },
    ['the handler throws after unlink and before changing closed or tombstone'],
    { operationMessages, after, remoteCalls: normalizedRemoteCalls(), threw: true },
  );
});

test.each([
  ['simpleFin', 'close'],
  ['pluggyai', 'close'], ['pluggyai', 'delete'],
  ['akahu', 'close'], ['akahu', 'delete'],
  ['enableBanking', 'close'], ['enableBanking', 'delete'],
  ['goCardless', 'close'], ['goCardless', 'delete'],
] as const)('%s %s leaves the provider unlinked after undo', async (provider, action) => {
  const column = action === 'close' ? 'closed' : 'tombstone';
  await seedAccount({
    id: 'source',
    name: 'Linked close',
    link: { provider, bankID: 'bank-1', remoteAccountID: 'remote-account' },
  });
  if (action === 'close') {
    await seedTransaction({ id: 'zero-row', account: 'source', amount: 0 });
  }
  let verifiedOrder = false;
  tokenMock.mockResolvedValue('synthetic-token');
  if (provider === 'goCardless') {
    postMock.mockImplementationOnce(async () => {
      expect(await accountRow('source')).toMatchObject({
        closed: 0, tombstone: 0, bank: null, account_id: null, account_sync_source: null,
        balance_current: null, balance_available: null, balance_limit: null, bank_sync_status: null,
      });
      // The handler swallows POST errors, including any assertion failure here.
      verifiedOrder = true;
      return { status: 'ok' };
    });
  }
  clearUndo();
  const marker = await crdtMarker();
  await runHandler(handlers['account-close'], { id: 'source' }, { name: 'account-close' });
  const operationMessages = await crdtMessagesSince(marker);
  const after = await accountRow('source');
  expect(operationMessages).toHaveLength(8);
  expectCell(operationMessages, message('accounts', 'source', column, 1));
  expectCell(operationMessages, message('accounts', 'source', 'bank', null));
  expect(postMock).toHaveBeenCalledTimes(provider === 'goCardless' ? 1 : 0);
  expect(verifiedOrder).toBe(provider === 'goCardless');

  const undoMarker = await crdtMarker();
  await runHandler(handlers.undo, undefined, { name: 'undo' });
  const undoMessages = await crdtMessagesSince(undoMarker);
  const afterUndo = await accountRow('source');
  expect(undoMessages).toEqual([message('accounts', 'source', column, 0)]);
  expect(afterUndo).toMatchObject({
    closed: 0, tombstone: 0, bank: null, account_id: null,
    account_sync_source: null, last_sync: 'synthetic-last-sync',
  });

  recordCase(
    provider === 'simpleFin' ? 'close-unlink-undo-boundary' : `${action}-unlink-${provider}`,
    { account: { id: 'source', provider, balance: 0, livePhysicalTransactionCount: action === 'close' ? 1 : 0 } },
    [
      `${action} emits seven unlink cells followed by ${column} = 1`,
      `History undo emits only ${column} = 0`,
      'the local provider link remains cleared after undo',
    ],
    { operationMessages, after, undoMessages, afterUndo, remoteCalls: normalizedRemoteCalls() },
  );
});

test('schedule reference survives close and reopen while posting eligibility changes', async () => {
  schedulesApp.startServices();
  await seedAccount({ id: 'source', name: 'Scheduled account' });
  await seedTransaction({ id: 'zero-row', account: 'source', amount: 0 });
  await seedSourceSchedule();
  const before = await scheduleRows();
  clearUndo();

  const closeMarker = await crdtMarker();
  await runHandler(
    handlers['account-close'],
    { id: 'source' },
    { name: 'account-close' },
  );
  const closeMessages = await crdtMessagesSince(closeMarker);
  const afterClose = await scheduleRows();
  expect(afterClose).toEqual(before);
  expect(closeMessages).toEqual([
    message('accounts', 'source', 'closed', 1),
  ]);

  const closedServiceMarker = await crdtMarker();
  await runHandler(handlers['schedule/force-run-service'], undefined, {
    name: 'schedule/force-run-service',
  });
  const closedServiceMessages = await crdtMessagesSince(closedServiceMarker);
  const closedScheduledTransactions = (
    await transactionRows(['source'])
  ).filter(row => row.schedule === 'schedule-source' && row.tombstone === 0);
  expect(closedServiceMessages).toEqual([]);
  expect(closedScheduledTransactions).toEqual([]);

  const reopenMarker = await crdtMarker();
  await runHandler(
    handlers['account-reopen'],
    { id: 'source' },
    { name: 'account-reopen' },
  );
  const reopenMessages = await crdtMessagesSince(reopenMarker);
  const afterReopen = await scheduleRows();
  expect(afterReopen).toEqual(before);
  expect(reopenMessages).toEqual([
    message('accounts', 'source', 'closed', 0),
  ]);

  const openServiceMarker = await crdtMarker();
  await runHandler(handlers['schedule/force-run-service'], undefined, {
    name: 'schedule/force-run-service',
  });
  const openServiceMessages = await crdtMessagesSince(openServiceMarker);
  const openScheduledTransactions = (
    await transactionRows(['source'])
  ).filter(row => row.schedule === 'schedule-source' && row.tombstone === 0);
  expect(openScheduledTransactions).toHaveLength(1);
  expect(openScheduledTransactions[0]).toMatchObject({
    acct: 'source',
    amount: -775,
    date: FIXED_DATE_INTEGER,
    schedule: 'schedule-source',
  });
  expect(
    openServiceMessages.some(
      value =>
        value.dataset === 'transactions' &&
        value.row === openScheduledTransactions[0].id,
    ),
  ).toBe(true);

  recordCase(
    'schedule-close-reopen-eligibility',
    {
      account: { id: 'source' },
      schedule: {
        id: 'schedule-source',
        postsTransaction: true,
        amount: -775,
        date: FIXED_DAY,
      },
    },
    [
      'close and reopen emit no schedule/rule/date cells',
      'the schedule account reference remains byte-for-byte unchanged',
      'automatic service posts nothing while the account is closed',
      'automatic service posts the scheduled transaction after reopen',
    ],
    {
      before,
      closeMessages,
      afterClose,
      closedServiceMessages,
      closedScheduledTransactions,
      reopenMessages,
      afterReopen,
      openServiceMessages,
      openScheduledTransactions,
    },
  );
});
