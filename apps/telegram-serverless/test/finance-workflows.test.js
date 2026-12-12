import assert from 'node:assert/strict';
import test from 'node:test';

import {
  createFinanceWorkflows,
  formatMinor,
  formatReport,
  parseAmount,
  parseDate,
} from '../tgcloud/lib/finance-workflows.js';

function setup(apiOverrides = {}, now = Date.parse('2026-12-11T00:00:00Z') / 1000) {
  let currentTime = now;
  const flows = new Map();
  const writes = [];
  const api = {
    getContext: async (_telegramUserId, transactionType = null) => ({
      workspaceId: 'workspace-a',
      accountId: 'account-a',
      currencyCode: 'BDT',
      timezone: 'Asia/Dhaka',
      categories: [
        { id: 'cat-food', name: 'Food', category_type: 'expense', is_active: true },
        { id: 'cat-salary', name: 'Salary', category_type: 'income', is_active: true },
      ].filter((category) => !transactionType || category.category_type === transactionType),
    }),
    createTransaction: async (_userId, input) => {
      writes.push(['transaction', input]);
      return { id: 'transaction-a' };
    },
    listObligations: async () => ({ records: [
      { id: 'obligation-a', record_type: 'debt', person_name: 'Mina', outstanding_minor: 50000, currency_code: 'BDT', status: 'outstanding' },
    ] }),
    createObligation: async (_userId, input) => {
      writes.push(['create_obligation', input]);
      return { balance_minor: '25000' };
    },
    settleObligation: async (_userId, input) => {
      writes.push(['settle_obligation', input]);
      return { balance_minor: '40000' };
    },
    getReport: async () => ({
      period: 'today', timezone: 'Asia/Dhaka', from_date: '2026-12-11', through_date: '2026-12-11', has_activity: true,
      currencies: [{
        currency_code: 'BDT', income_minor: '10000', income_count: 2, income_categories: [], expense_minor: '2000', expense_count: 1, expense_categories: [],
        net_cash_flow_minor: '8000', outstanding_debt_minor: '40000', outstanding_credit_minor: '0',
        borrowed_principal_minor: '50000', repaid_principal_minor: '10000', lent_principal_minor: '0', collected_principal_minor: '0',
        highest_expense: { amount_minor: '2000', description: 'Food' },
      }],
    }),
    ...apiOverrides,
  };
  const workflows = createFinanceWorkflows({
    api,
    drafts: {
      get: async (id) => flows.get(id) ?? null,
      save: async (id, value) => flows.set(id, structuredClone(value)),
      delete: async (id) => flows.delete(id),
    },
    nowSeconds: () => currentTime,
  });
  return { workflows, flows, writes, api, setNow: (value) => { currentTime = value; } };
}

test('amount parsing preserves exact minor units and rejects excess precision', () => {
  assert.deepEqual(parseAmount('123.45', 'BDT', false), { major: '123.45', minor: 12345 });
  assert.deepEqual(parseAmount('5', 'JPY', false), { major: '5', minor: 5 });
  assert.equal(parseAmount('1.001', 'BDT', false), null);
  assert.equal(parseAmount('0', 'BDT', false), null);
  assert.deepEqual(parseAmount('0', 'BDT', true), { major: '0', minor: 0 });
  assert.equal(formatMinor('12345', 'BDT'), 'BDT 123.45');
});

test('transaction conversation loads dynamic category, confirms, writes exact minor units once', async () => {
  const state = setup();
  assert.match(await state.workflows.handleCommand(77, 'expense'), /positive amount/);
  assert.match(await state.workflows.handleMessage(77, '12.34', 100), /category by number/);
  assert.match(await state.workflows.handleMessage(77, '1', 101), /optional description/);
  assert.match(await state.workflows.handleMessage(77, 'Lunch', 102), /date as/);
  assert.match(await state.workflows.handleMessage(77, 'today', 103), /Reply YES/);
  assert.match(await state.workflows.handleMessage(77, 'yes', 104), /Expense saved/);

  assert.equal(state.writes.length, 1);
  assert.deepEqual(state.writes[0][1], {
    idempotencyKey: state.writes[0][1].idempotencyKey,
    workspaceId: 'workspace-a',
    accountId: 'account-a',
    transactionType: 'expense',
    amountMinor: 1234,
    currencyCode: 'BDT',
    transactionDate: '2026-12-11',
    description: 'Lunch',
    categoryId: 'cat-food',
  });
  assert.match(state.writes[0][1].idempotencyKey, /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-8[0-9a-f]{3}-[0-9a-f]{12}$/);
  assert.equal(state.flows.has(77), false);
});

test('transaction retries reuse the persisted idempotency key after a backend failure', async () => {
  let attempts = 0;
  const state = setup({
    createTransaction: async (_userId, input) => {
      attempts += 1;
      if (attempts === 1) throw new Error('Temporary backend failure.');
      state.writes.push(['transaction', input]);
      return { id: 'transaction-a' };
    },
  });
  await state.workflows.handleCommand(77, 'income');
  await state.workflows.handleMessage(77, '1', 200);
  await state.workflows.handleMessage(77, '1', 201);
  await state.workflows.handleMessage(77, '-', 202);
  await state.workflows.handleMessage(77, 'today', 203);
  const failure = await state.workflows.handleMessage(77, 'yes', 204);
  assert.equal(failure, 'Temporary backend failure.');
  const firstKey = state.flows.get(77).idempotencyKey;
  assert.ok(firstKey);
  assert.match(await state.workflows.handleMessage(77, 'yes', 205), /Income saved/);
  assert.equal(state.writes[0][1].idempotencyKey, firstKey);
});

test('conversation draft resumes in an independent workflow invocation', async () => {
  const state = setup();
  await state.workflows.handleCommand(77, 'expense', 210);
  const nextInvocation = createFinanceWorkflows({
    api: state.api,
    drafts: {
      get: async (id) => state.flows.get(id) ?? null,
      save: async (id, value) => state.flows.set(id, structuredClone(value)),
      delete: async (id) => state.flows.delete(id),
    },
    nowSeconds: () => Date.parse('2026-12-11T00:00:00Z') / 1000,
  });
  assert.match(await nextInvocation.handleMessage(77, '9.99', 211), /category by number/);
  assert.equal(state.flows.get(77).amountMinor, 999);
});

test('debt partial repayment uses shared API, separate interest/fees, and exact operation id', async () => {
  const state = setup();
  await state.workflows.handleCommand(77, 'debt');
  assert.match(await state.workflows.handleMessage(77, 'settle 1', 300), /principal repayment amount/);
  await state.workflows.handleMessage(77, '100', 301);
  await state.workflows.handleMessage(77, '5', 302);
  await state.workflows.handleMessage(77, '2', 303);
  await state.workflows.handleMessage(77, 'today', 304);
  assert.match(await state.workflows.handleMessage(77, 'yes', 305), /Repayment recorded/);
  assert.deepEqual(state.writes[0][1], {
    draftId: state.writes[0][1].draftId,
    workspaceId: 'workspace-a',
    recordType: 'debt',
    obligationId: 'obligation-a',
    principalAmount: '100',
    interestAmount: '5',
    feesAmount: '2',
    eventDate: '2026-12-11',
  });
});

test('credit collection uses the existing settlement API with principal, interest, and fees separated', async () => {
  const state = setup({
    listObligations: async () => ({ records: [
      { id: 'credit-a', record_type: 'credit', person_name: 'Rafi', outstanding_minor: 30000, currency_code: 'BDT', status: 'outstanding' },
    ] }),
  });
  await state.workflows.handleCommand(77, 'credit', 350);
  await state.workflows.handleMessage(77, 'collect 1', 351);
  await state.workflows.handleMessage(77, '125', 352);
  await state.workflows.handleMessage(77, '5', 353);
  await state.workflows.handleMessage(77, '2', 354);
  await state.workflows.handleMessage(77, 'today', 355);
  assert.match(await state.workflows.handleMessage(77, 'yes', 356), /Collection recorded/);
  assert.deepEqual(state.writes[0][1], {
    draftId: state.writes[0][1].draftId,
    workspaceId: 'workspace-a',
    recordType: 'credit',
    obligationId: 'credit-a',
    principalAmount: '125',
    interestAmount: '5',
    feesAmount: '2',
    eventDate: '2026-12-11',
  });
});

test('credit creation preserves due-date and principal flow without turning principal into income', async () => {
  const state = setup();
  await state.workflows.handleCommand(77, 'credit');
  await state.workflows.handleMessage(77, 'new', 400);
  await state.workflows.handleMessage(77, 'Rafi', 401);
  await state.workflows.handleMessage(77, '250', 402);
  await state.workflows.handleMessage(77, 'Books', 403);
  await state.workflows.handleMessage(77, 'today', 404);
  await state.workflows.handleMessage(77, 'today', 405);
  assert.match(await state.workflows.handleMessage(77, 'yes', 406), /Credit recorded/);
  assert.equal(state.writes[0][0], 'create_obligation');
  assert.equal(state.writes[0][1].recordType, 'credit');
  assert.equal(state.writes[0][1].amount, '250');
  assert.equal(state.writes[0][1].dueOn, '2026-12-11');
});

test('obligation history uses Vercel event data and workspace timezone formatting', async () => {
  const state = setup({
    listObligations: async (_id, _type, includeSettled) => ({ records: includeSettled ? [
      { id: 'debt-a', person_name: 'Mina', outstanding_minor: '40000', currency_code: 'BDT', status: 'partially_settled' },
    ] : [] }),
    getObligationDetail: async () => ({
      record: { id: 'debt-a', person_name: 'Mina', currency_code: 'BDT', status: 'partially_settled' },
      events: [{
        event_type: 'repayment', principal_minor: '10000', interest_minor: '500',
        fees_minor: '200', balance_after_minor: '40000', transaction_date: '2026-12-10T18:00:00.000Z',
      }],
    }),
  });
  await state.workflows.handleCommand(77, 'debt');
  assert.match(await state.workflows.handleMessage(77, 'history', 600), /Debt and credit history/);
  const detail = await state.workflows.handleMessage(77, 'history 1', 601);
  assert.match(detail, /repayment: principal BDT 100\.00, interest BDT 5\.00, fees BDT 2\.00, balance BDT 400\.00 \(2026-12-11\)/);
});

test('cancellation and expiry remove unfinished drafts', async () => {
  const state = setup();
  await state.workflows.handleCommand(77, 'expense');
  assert.equal(await state.workflows.cancel(77), true);
  await state.workflows.handleCommand(77, 'expense');
  const expired = setup();
  await expired.workflows.handleCommand(77, 'expense');
  expired.setNow(1_800_001_300);
  assert.match(await expired.workflows.handleMessage(77, '1', 500), /draft expired/i);
  assert.equal(expired.flows.has(77), false);
});

test('date parsing follows the workspace timezone and reports use backend date windows', async () => {
  const instant = new Date('2026-12-10T18:30:00.000Z');
  assert.equal(parseDate('today', 'Asia/Dhaka', instant), '2026-12-11');
  assert.equal(parseDate('2026-02-30', 'UTC', instant), null);
  const state = setup();
  const report = await state.workflows.handleCommand(77, 'today');
  assert.match(report, /2026-12-11 to 2026-12-11 \(Asia\/Dhaka\)/);
  assert.match(report, /Borrowed BDT 500.00; repaid BDT 100.00/);
  assert.match(report, /income BDT 100.00 \(2\); expenses BDT 20.00 \(1\)/);
  assert.match(report, /Highest expense: BDT 20.00 · Food/);
  assert.match(formatReport({ has_activity: false, currencies: [] }, 'last7'), /No financial activity/);
});
