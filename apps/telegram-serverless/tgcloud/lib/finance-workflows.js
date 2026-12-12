import { minorUnits } from './backend-api.js';

const DRAFT_TTL_SECONDS = 1200;
const MAX_LEDGER_MINOR = 9_000_000_000_000_000n;
const ZERO_DECIMAL = new Set(['BIF', 'CLP', 'DJF', 'GNF', 'ISK', 'JPY', 'KMF', 'KRW', 'PYG', 'RWF', 'UGX', 'UYI', 'VND', 'VUV', 'XAF', 'XOF', 'XPF']);
const THREE_DECIMAL = new Set(['BHD', 'IQD', 'JOD', 'KWD', 'LYD', 'OMR', 'TND']);

export function createFinanceWorkflows({ api, drafts, nowSeconds = () => Math.floor(Date.now() / 1000), makeDraftId = deterministicUuid }) {
  async function saveDraft(telegramUserId, draft) {
    const ttl = Math.max(1, draft.expiresAt - nowSeconds());
    await drafts.save(telegramUserId, draft, ttl);
  }

  async function startTransaction(telegramUserId, transactionType) {
    try {
      const context = await api.getContext(telegramUserId, transactionType);
      if (!context.categories.length) return `There are no active ${transactionType} categories. Add one in the web app first.`;
      await saveDraft(telegramUserId, {
        kind: 'transaction',
        step: 'amount',
        transactionType,
        context,
        expiresAt: nowSeconds() + DRAFT_TTL_SECONDS,
      });
      return `${transactionType === 'income' ? 'Income' : 'Expense'} entry started. Send a positive amount in ${context.currencyCode}. This draft expires in 20 minutes; use /cancel to discard it.`;
    } catch (error) {
      return safeError(error);
    }
  }

  async function startObligation(telegramUserId, recordType) {
    try {
      const context = await api.getContext(telegramUserId);
      const result = await api.listObligations(telegramUserId, recordType, false);
      const records = (Array.isArray(result?.records) ? result.records : []).map((record) => ({
        id: record.id,
        record_type: record.record_type,
        person_name: record.person_name,
        outstanding_minor: record.outstanding_minor,
        currency_code: record.currency_code,
        status: record.status,
      }));
      await saveDraft(telegramUserId, {
        kind: 'obligation',
        step: 'menu',
        recordType,
        context,
        records,
        expiresAt: nowSeconds() + DRAFT_TTL_SECONDS,
      });
      const label = recordType === 'debt' ? 'Debt' : 'Credit';
      const rows = records.slice(0, 20).map((record, index) =>
        `${index + 1}. ${record.person_name}: ${formatMinor(record.outstanding_minor, record.currency_code || context.currencyCode)} (${record.status})`,
      );
      return `${label} management (${context.currencyCode}).${rows.length ? `\n${rows.join('\n')}` : '\nNo outstanding records.'}\nReply NEW to record one, SETTLE <number> to ${recordType === 'debt' ? 'repay' : 'collect'}, HISTORY to see all records, or /cancel.`;
    } catch (error) {
      return safeError(error);
    }
  }

  async function handleCommand(telegramUserId, command) {
    if (command === 'income' || command === 'expense') return startTransaction(telegramUserId, command);
    if (command === 'debt' || command === 'credit') return startObligation(telegramUserId, command);
    const periods = { today: 'today', l7: 'last7', l30: 'last30' };
    if (periods[command]) {
      try {
        return formatReport(await api.getReport(telegramUserId, periods[command]), periods[command]);
      } catch (error) {
        return safeError(error);
      }
    }
    return 'That financial command is not available.';
  }

  async function handleMessage(telegramUserId, rawText, updateId) {
    const draft = await drafts.get(telegramUserId);
    if (!draft) return null;
    if (!Number.isSafeInteger(draft.expiresAt) || draft.expiresAt <= nowSeconds()) {
      await drafts.delete(telegramUserId);
      return 'This draft expired. Start again with /income, /expense, /debt, or /credit.';
    }

    const text = typeof rawText === 'string' ? rawText.trim() : '';
    try {
      if (draft.kind === 'transaction') return await continueTransaction(telegramUserId, draft, text, updateId);
      if (draft.kind === 'obligation') return await continueObligation(telegramUserId, draft, text, updateId);
      await drafts.delete(telegramUserId);
      return null;
    } catch (error) {
      return safeError(error);
    }
  }

  async function continueTransaction(telegramUserId, draft, text, updateId) {
    const { currencyCode, categories } = draft.context;
    if (draft.step === 'amount') {
      const amount = parseAmount(text, currencyCode, false);
      if (!amount) return `Enter a valid positive amount in ${currencyCode}.`;
      draft.amount = amount.major;
      draft.amountMinor = amount.minor;
      draft.step = 'category';
      await saveDraft(telegramUserId, draft);
      return `Choose a ${draft.transactionType} category by number:\n${categories.map((category, index) => `${index + 1}. ${category.name}`).join('\n')}`;
    }
    if (draft.step === 'category') {
      const index = Number(text);
      const selected = Number.isInteger(index) && index >= 1
        ? categories[index - 1]
        : categories.find((category) => category.name.toLowerCase() === text.toLowerCase());
      if (!selected) return 'Choose a category number from the list.';
      draft.categoryId = selected.id;
      draft.categoryName = selected.name;
      draft.step = 'description';
      await saveDraft(telegramUserId, draft);
      return 'Send an optional description (up to 500 characters), or send - to skip.';
    }
    if (draft.step === 'description') {
      if (text.length > 500) return 'Keep the description at 500 characters or fewer, or send - to skip.';
      draft.description = text === '-' ? '' : text;
      draft.step = 'date';
      await saveDraft(telegramUserId, draft);
      return 'Send a date as YYYY-MM-DD, or send today.';
    }
    if (draft.step === 'date') {
      const date = parseDate(text, draft.context.timezone, new Date(nowSeconds() * 1000));
      if (!date) return 'Enter a valid date as YYYY-MM-DD, or send today.';
      draft.transactionDate = date;
      draft.step = 'confirm';
      await saveDraft(telegramUserId, draft);
      return `Confirm ${draft.transactionType}: ${formatMinor(draft.amountMinor, currencyCode)}\nCategory: ${draft.categoryName}\nDescription: ${draft.description || '(none)'}\nDate: ${date}\nReply YES to save or /cancel to discard.`;
    }
    if (draft.step === 'confirm') {
      if (!/^yes$/i.test(text)) return 'Reply YES to save this transaction, or /cancel to discard it.';
      draft.idempotencyKey ??= makeDraftId(telegramUserId, updateId);
      await saveDraft(telegramUserId, draft);
      const result = await api.createTransaction(telegramUserId, {
        idempotencyKey: draft.idempotencyKey,
        workspaceId: draft.context.workspaceId,
        accountId: draft.context.accountId,
        transactionType: draft.transactionType,
        amountMinor: draft.amountMinor,
        currencyCode,
        transactionDate: draft.transactionDate,
        description: draft.description,
        categoryId: draft.categoryId,
      });
      await drafts.delete(telegramUserId);
      return `${draft.transactionType === 'income' ? 'Income' : 'Expense'} saved: ${formatMinor(draft.amountMinor, currencyCode)}${result?.duplicate ? ' (already recorded)' : ''}.`;
    }
    await drafts.delete(telegramUserId);
    return 'This draft is invalid. Start again with /income or /expense.';
  }

  async function continueObligation(telegramUserId, draft, text, updateId) {
    const { currencyCode } = draft.context;
    if (draft.step === 'menu') {
      if (/^history$/i.test(text)) {
        const result = await api.listObligations(telegramUserId, draft.recordType, true);
        const records = (Array.isArray(result?.records) ? result.records : []).map((record) => ({
          id: record.id,
          person_name: record.person_name,
          outstanding_minor: record.outstanding_minor,
          currency_code: record.currency_code,
          status: record.status,
        }));
        draft.records = records;
        await saveDraft(telegramUserId, draft);
        if (!records.length) return 'No debt or credit history was found. Reply NEW to record an item or /cancel.';
        return `Debt and credit history:\n${records.slice(0, 20).map((record, index) => `${index + 1}. ${record.person_name}: ${formatMinor(record.outstanding_minor, record.currency_code || draft.context.currencyCode)} (${record.status})`).join('\n')}\nReply NEW to record an item, SETTLE <number> to pay/collect, or /cancel.`;
      }
      const historyMatch = /^history\s+(\d+)$/i.exec(text);
      if (historyMatch) {
        const record = draft.records[Number(historyMatch[1]) - 1];
        if (!record || typeof record.id !== 'string') return 'Choose a record number from the list before requesting history.';
        const detail = await api.getObligationDetail(telegramUserId, draft.recordType, record.id);
        const currency = detail?.record?.currency_code || record.currency_code || currencyCode;
        const events = (detail?.events ?? []).slice(-10).map((event) =>
          `${event.event_type}: principal ${formatMinor(event.principal_minor, currency)}, interest ${formatMinor(event.interest_minor, currency)}, fees ${formatMinor(event.fees_minor, currency)}, balance ${formatMinor(event.balance_after_minor, currency)} (${formatDateAtTimezone(event.transaction_date, draft.context.timezone)})`,
        );
        return `${detail?.record?.person_name || record.person_name} · ${detail?.record?.status || record.status}\n${events.length ? events.join('\n') : 'No event history.'}`;
      }
      if (/^new$/i.test(text)) {
        draft.step = 'person';
        await saveDraft(telegramUserId, draft);
        return `Who is the ${draft.recordType === 'debt' ? 'lender' : 'borrower'}?`;
      }
      const match = /^(?:settle|repay|collect)\s+(\d+)$/i.exec(text);
      if (match) {
        const record = draft.records[Number(match[1]) - 1];
        if (!record || typeof record.id !== 'string') return 'Choose a record number from the outstanding list.';
        draft.selectedRecord = record;
        draft.settlementCurrency = record.currency_code || currencyCode;
        draft.step = 'settlement_principal';
        await saveDraft(telegramUserId, draft);
        return `Enter the principal ${draft.recordType === 'debt' ? 'repayment' : 'collection'} amount. Outstanding: ${formatMinor(record.outstanding_minor, draft.settlementCurrency)}.`;
      }
      return 'Reply NEW to create a record, SETTLE <number> to continue, or /cancel.';
    }
    if (draft.step === 'person') {
      if (!text || text.length > 120) return 'Enter a name between 1 and 120 characters.';
      draft.personName = text;
      draft.step = 'principal';
      await saveDraft(telegramUserId, draft);
      return `Enter the principal amount in ${currencyCode}.`;
    }
    if (draft.step === 'principal') {
      const amount = parseAmount(text, currencyCode, false);
      if (!amount) return `Enter a valid positive amount in ${currencyCode}.`;
      draft.principal = amount.major;
      draft.step = 'obligation_description';
      await saveDraft(telegramUserId, draft);
      return 'Send an optional description (up to 500 characters), or send - to skip.';
    }
    if (draft.step === 'obligation_description') {
      if (text.length > 500) return 'Keep the description at 500 characters or fewer, or send - to skip.';
      draft.description = text === '-' ? '' : text;
      draft.step = 'opened_on';
      await saveDraft(telegramUserId, draft);
      return 'Send the opening date as YYYY-MM-DD, or send today.';
    }
    if (draft.step === 'opened_on') {
      const date = parseDate(text, draft.context.timezone, new Date(nowSeconds() * 1000));
      if (!date) return 'Enter a valid date as YYYY-MM-DD, or send today.';
      draft.openedOn = date;
      draft.step = 'due_on';
      await saveDraft(telegramUserId, draft);
      return 'Send a due date as YYYY-MM-DD, or send none.';
    }
    if (draft.step === 'due_on') {
      const dueOn = /^none$/i.test(text) ? null : parseDate(text, draft.context.timezone, new Date(nowSeconds() * 1000));
      if (text && !/^none$/i.test(text) && !dueOn) return 'Enter a valid date or send none.';
      if (dueOn && dueOn < draft.openedOn) return 'Due date cannot be before the opening date.';
      draft.dueOn = dueOn;
      draft.step = 'create_confirm';
      await saveDraft(telegramUserId, draft);
      return `Confirm ${draft.recordType}: ${formatMinor(parseAmount(draft.principal, currencyCode, false).minor, currencyCode)} with ${draft.personName}\nDate: ${draft.openedOn}; due: ${dueOn || 'none'}\nReply YES to save or /cancel.`;
    }
    if (draft.step === 'create_confirm') {
      if (!/^yes$/i.test(text)) return 'Reply YES to save this record, or /cancel to discard it.';
      draft.idempotencyKey ??= makeDraftId(telegramUserId, updateId);
      await saveDraft(telegramUserId, draft);
      const result = await api.createObligation(telegramUserId, {
        draftId: draft.idempotencyKey,
        workspaceId: draft.context.workspaceId,
        recordType: draft.recordType,
        personName: draft.personName,
        amount: draft.principal,
        description: draft.description,
        openedOn: draft.openedOn,
        dueOn: draft.dueOn,
      });
      await drafts.delete(telegramUserId);
      return `${draft.recordType === 'debt' ? 'Debt' : 'Credit'} recorded. Outstanding: ${formatMinor(result?.balance_minor, currencyCode)}.`;
    }
    if (draft.step === 'settlement_principal') {
      const settlementCurrency = draft.settlementCurrency || currencyCode;
      const amount = parseAmount(text, settlementCurrency, false);
      const outstanding = asMinor(draft.selectedRecord?.outstanding_minor);
      if (!amount || outstanding === null || amount.minor > outstanding) return `Enter a valid principal amount no greater than ${formatMinor(draft.selectedRecord?.outstanding_minor, settlementCurrency)}.`;
      draft.settlementPrincipal = amount.major;
      draft.step = 'settlement_interest';
      await saveDraft(telegramUserId, draft);
      return 'Enter interest (use 0 if none).';
    }
    if (draft.step === 'settlement_interest') {
      const amount = parseAmount(text, draft.settlementCurrency || currencyCode, true);
      if (!amount) return 'Enter a valid interest amount, or 0.';
      draft.interest = amount.major;
      draft.step = 'settlement_fees';
      await saveDraft(telegramUserId, draft);
      return 'Enter fees (use 0 if none).';
    }
    if (draft.step === 'settlement_fees') {
      const amount = parseAmount(text, draft.settlementCurrency || currencyCode, true);
      if (!amount) return 'Enter valid fees, or 0.';
      draft.fees = amount.major;
      draft.step = 'settlement_date';
      await saveDraft(telegramUserId, draft);
      return 'Send the payment date as YYYY-MM-DD, or send today.';
    }
    if (draft.step === 'settlement_date') {
      const date = parseDate(text, draft.context.timezone, new Date(nowSeconds() * 1000));
      if (!date) return 'Enter a valid date as YYYY-MM-DD, or send today.';
      draft.eventDate = date;
      draft.step = 'settlement_confirm';
      await saveDraft(telegramUserId, draft);
      const settlementCurrency = draft.settlementCurrency || currencyCode;
      const principal = parseAmount(draft.settlementPrincipal, settlementCurrency, false);
      return `Confirm ${draft.recordType === 'debt' ? 'repayment' : 'collection'} for ${draft.selectedRecord.person_name}: principal ${formatMinor(principal.minor, settlementCurrency)}, interest ${formatMinor(parseAmount(draft.interest, settlementCurrency, true).minor, settlementCurrency)}, fees ${formatMinor(parseAmount(draft.fees, settlementCurrency, true).minor, settlementCurrency)} on ${date}. Reply YES to save or /cancel.`;
    }
    if (draft.step === 'settlement_confirm') {
      if (!/^yes$/i.test(text)) return 'Reply YES to save this operation, or /cancel to discard it.';
      draft.idempotencyKey ??= makeDraftId(telegramUserId, updateId);
      await saveDraft(telegramUserId, draft);
      const result = await api.settleObligation(telegramUserId, {
        draftId: draft.idempotencyKey,
        workspaceId: draft.context.workspaceId,
        recordType: draft.recordType,
        obligationId: draft.selectedRecord.id,
        principalAmount: draft.settlementPrincipal,
        interestAmount: draft.interest,
        feesAmount: draft.fees,
        eventDate: draft.eventDate,
      });
      await drafts.delete(telegramUserId);
      return `${draft.recordType === 'debt' ? 'Repayment' : 'Collection'} recorded. Remaining principal: ${formatMinor(result?.balance_minor, currencyCode)}.`;
    }
    await drafts.delete(telegramUserId);
    return 'This draft is invalid. Start again with /debt or /credit.';
  }

  return {
    handleCommand,
    handleMessage,
    cancel: (telegramUserId) => drafts.delete(telegramUserId),
  };
}

export function parseAmount(value, currencyCode, allowZero) {
  if (typeof value !== 'string') return null;
  const match = /^(\d{1,13})(?:\.(\d+))?$/.exec(value.trim());
  const precision = minorUnits(currencyCode);
  if (!match || (match[2] ?? '').length > precision) return null;
  const major = match[1] + (match[2] ? `.${match[2]}` : '');
  const minor = BigInt(match[1]) * (10n ** BigInt(precision)) + BigInt((match[2] ?? '').padEnd(precision, '0') || '0');
  if ((!allowZero && minor === 0n) || minor > MAX_LEDGER_MINOR || minor > BigInt(Number.MAX_SAFE_INTEGER)) return null;
  return { major, minor: Number(minor) };
}

export function parseDate(value, timezone = 'UTC', now = new Date()) {
  if (typeof value !== 'string') return null;
  if (value.trim().toLowerCase() === 'today') {
    try {
      const parts = Object.fromEntries(new Intl.DateTimeFormat('en-CA', {
        timeZone: timezone || 'UTC', year: 'numeric', month: '2-digit', day: '2-digit',
      }).formatToParts(now).map((part) => [part.type, part.value]));
      return `${parts.year}-${parts.month}-${parts.day}`;
    } catch {
      return null;
    }
  }
  const date = value.trim();
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) return null;
  const parsed = new Date(`${date}T00:00:00.000Z`);
  return Number.isFinite(parsed.getTime()) && parsed.toISOString().slice(0, 10) === date ? date : null;
}

export function formatDateAtTimezone(value, timezone = 'UTC') {
  if (typeof value !== 'string' || !Number.isFinite(new Date(value).getTime())) return 'date unavailable';
  try {
    const parts = Object.fromEntries(new Intl.DateTimeFormat('en-CA', {
      timeZone: timezone || 'UTC', year: 'numeric', month: '2-digit', day: '2-digit',
    }).formatToParts(new Date(value)).map((part) => [part.type, part.value]));
    return `${parts.year}-${parts.month}-${parts.day}`;
  } catch {
    return 'date unavailable';
  }
}

export function formatMinor(value, currencyCode) {
  const amount = asMinor(value);
  if (amount === null) return `${currencyCode} 0`;
  const digits = minorUnits(currencyCode);
  const scale = 10n ** BigInt(digits);
  const negative = amount < 0n;
  const absolute = negative ? -amount : amount;
  const whole = (absolute / scale).toString().replace(/\B(?=(\d{3})+(?!\d))/g, ',');
  const fraction = digits ? `.${(absolute % scale).toString().padStart(digits, '0')}` : '';
  return `${currencyCode} ${negative ? '-' : ''}${whole}${fraction}`;
}

export function formatReport(report, period) {
  const title = { today: "Today's financial report", last7: "Last 7 days' financial report", last30: "Last 30 days' financial report" }[period] ?? 'Financial report';
  const lines = [title, `Dates: ${report?.from_date ?? ''} to ${report?.through_date ?? ''} (${report?.timezone ?? 'UTC'})`];
  if (report?.has_activity !== true) lines.push('No financial activity in this period.');
  for (const currency of report?.currencies ?? []) {
    if (typeof currency?.currency_code !== 'string') continue;
    const code = currency.currency_code;
    lines.push(
      `${code}: income ${formatMinor(currency.income_minor, code)} (${currency.income_count ?? 0}); expenses ${formatMinor(currency.expense_minor, code)} (${currency.expense_count ?? 0}); net ${formatMinor(currency.net_cash_flow_minor, code)}`,
      `Outstanding debt ${formatMinor(currency.outstanding_debt_minor, code)}; credit ${formatMinor(currency.outstanding_credit_minor, code)}`,
      `Borrowed ${formatMinor(currency.borrowed_principal_minor, code)}; repaid ${formatMinor(currency.repaid_principal_minor, code)}; lent ${formatMinor(currency.lent_principal_minor, code)}; collected ${formatMinor(currency.collected_principal_minor, code)}`,
    );
    if (currency.highest_expense && currency.highest_expense.amount_minor !== undefined) {
      const description = typeof currency.highest_expense.description === 'string'
        ? ` · ${currency.highest_expense.description}`
        : '';
      lines.push(`Highest expense: ${formatMinor(currency.highest_expense.amount_minor, code)}${description}`);
    }
    for (const [label, categories] of [['Income', currency.income_categories], ['Expenses', currency.expense_categories]]) {
      for (const category of categories ?? []) {
        if (typeof category?.category === 'string') lines.push(`${label} · ${category.category}: ${formatMinor(category.amount_minor, code)}`);
      }
    }
  }
  return lines.join('\n').slice(0, 3900);
}

function asMinor(value) {
  if (typeof value === 'number' && Number.isSafeInteger(value)) return BigInt(value);
  if (typeof value === 'string' && /^-?\d+$/.test(value)) {
    try { return BigInt(value); } catch { return null; }
  }
  return null;
}

function safeError(error) {
  return error instanceof Error ? error.message : 'Finance Tracker request could not be completed.';
}

function deterministicUuid(telegramUserId, updateId) {
  if (!Number.isSafeInteger(telegramUserId) || telegramUserId < 1 || !Number.isSafeInteger(updateId) || updateId < 0) {
    throw new Error('Telegram update could not be identified safely.');
  }
  const seed = `${BigInt(telegramUserId).toString(16).padStart(13, '0')}${BigInt(updateId).toString(16).padStart(8, '0')}`;
  const chars = Array(32).fill('0');
  const available = Array.from({ length: 32 }, (_, index) => index).filter((index) => index !== 12 && index !== 16);
  seed.split('').forEach((character, index) => { chars[available[index]] = character; });
  chars[12] = '4';
  chars[16] = '8';
  const hex = chars.join('');
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
}
