const MINOR_UNITS_ZERO = new Set([
  'BIF', 'CLP', 'DJF', 'GNF', 'ISK', 'JPY', 'KMF', 'KRW', 'PYG', 'RWF',
  'UGX', 'UYI', 'VND', 'VUV', 'XAF', 'XOF', 'XPF',
]);
const MINOR_UNITS_THREE = new Set(['BHD', 'IQD', 'JOD', 'KWD', 'LYD', 'OMR', 'TND']);

export class BackendApiError extends Error {}

BackendApiError.prototype.kind = 'backend';

export function createBackendApi({ baseUrl, publishableKey, fetcher, resolveSession }) {
  const origin = validOrigin(baseUrl);
  if (!origin || typeof publishableKey !== 'string' || !publishableKey.startsWith('sb_publishable_') || typeof fetcher !== 'function' || typeof resolveSession !== 'function') {
    throw new Error('Authenticated backend API configuration is incomplete.');
  }

  async function request(telegramUserId, pathname, options = {}, accessToken = null) {
    const resolved = accessToken
      ? { authenticated: true, session: { accessToken } }
      : await resolveSession(telegramUserId);
    if (!resolved?.authenticated || !resolved.session?.accessToken) {
      throw new BackendApiError('Sign in with /login before using financial commands.');
    }

    const headers = {
      apikey: publishableKey,
      Authorization: `Bearer ${resolved.session.accessToken}`,
      Accept: 'application/json',
      ...(options.headers ?? {}),
    };
    if (options.body !== undefined) headers['Content-Type'] = 'application/json';

    let response;
    try {
      response = await fetcher(`${origin}${pathname}`, {
        method: options.method ?? 'GET',
        headers,
        body: options.body === undefined ? undefined : JSON.stringify(options.body),
      });
    } catch {
      throw new BackendApiError('Finance Tracker backend is unavailable. Try again shortly.');
    }

    let envelope;
    try {
      envelope = await response.json();
    } catch {
      throw new BackendApiError('Finance Tracker backend returned an invalid response.');
    }
    if (!response.ok || envelope?.success !== true) {
      const message = envelope?.error?.message;
      const error = new BackendApiError(typeof message === 'string' ? message : 'Finance Tracker request could not be completed.');
      if (response.status === 409 || response.status === 403) error.kind = 'conflict';
      throw error;
    }
    return envelope.data;
  }

  return {
    async getContext(telegramUserId, transactionType = null) {
      const [dashboard, settings, categories] = await Promise.all([
        request(telegramUserId, '/api/v1/dashboard'),
        request(telegramUserId, '/api/v1/settings'),
        transactionType ? request(telegramUserId, '/api/v1/categories') : Promise.resolve([]),
      ]);
      const currencyCode = settings?.preferred_currency;
      const workspaceId = dashboard?.workspace?.id;
      const matchingAccounts = (dashboard?.accounts ?? []).filter(
        (account) => account?.is_active === true && account.currency_code === currencyCode,
      );
      if (typeof workspaceId !== 'string') {
        throw new BackendApiError('Complete workspace setup in the web app before using financial commands.');
      }
      if (typeof currencyCode !== 'string' || matchingAccounts.length !== 1) {
        throw new BackendApiError('The web app needs a preferred currency and exactly one active account in that currency.');
      }
      return {
        workspaceId,
        accountId: matchingAccounts[0].id,
        currencyCode,
        timezone: typeof settings.timezone === 'string' ? settings.timezone : 'UTC',
        categories: (categories ?? []).filter((category) =>
          category?.is_active === true && (!transactionType || category.category_type === transactionType),
        ),
      };
    },
    getCategories(telegramUserId, transactionType) {
      return request(telegramUserId, '/api/v1/categories').then((categories) =>
        (categories ?? []).filter((category) => category?.is_active === true && category.category_type === transactionType),
      );
    },
    async createTransaction(telegramUserId, input) {
      return request(telegramUserId, '/api/v1/transactions', {
        method: 'POST',
        headers: { 'Idempotency-Key': input.idempotencyKey },
        body: {
          workspace_id: input.workspaceId,
          account_id: input.accountId,
          transaction_type: input.transactionType,
          amount_minor: input.amountMinor,
          currency_code: input.currencyCode,
          transaction_date: input.transactionDate,
          description: input.description,
          category_id: input.categoryId,
        },
      });
    },
    listObligations(telegramUserId, recordType, includeSettled = false) {
      const params = new URLSearchParams({ type: recordType, all: String(includeSettled) });
      return request(telegramUserId, `/api/v1/debt-credit?${params}`);
    },
    getObligationDetail(telegramUserId, recordType, obligationId) {
      const params = new URLSearchParams({ type: recordType, id: obligationId, history: 'true' });
      return request(telegramUserId, `/api/v1/debt-credit?${params}`);
    },
    createObligation(telegramUserId, input) {
      return request(telegramUserId, '/api/v1/debt-credit', {
        method: 'POST',
        body: {
          action: 'create',
          workspace_id: input.workspaceId,
          record_type: input.recordType,
          person_name: input.personName,
          amount: input.amount,
          description: input.description,
          opened_on: input.openedOn,
          due_on: input.dueOn,
          draft_id: input.draftId,
        },
      });
    },
    settleObligation(telegramUserId, input) {
      return request(telegramUserId, '/api/v1/debt-credit', {
        method: 'POST',
        body: {
          action: 'settle',
          workspace_id: input.workspaceId,
          record_type: input.recordType,
          obligation_id: input.obligationId,
          principal_amount: input.principalAmount,
          interest_amount: input.interestAmount,
          fees_amount: input.feesAmount,
          event_date: input.eventDate,
          draft_id: input.draftId,
        },
      });
    },
    getReport(telegramUserId, period) {
      const params = new URLSearchParams({ period });
      return request(telegramUserId, `/api/v1/reports/overview?${params}`);
    },
    linkTelegramIdentity(accessToken, initData) {
      return request(null, '/api/v1/telegram/link', {
        method: 'POST',
        body: { init_data: initData },
      }, accessToken);
    },
  };
}

export function minorUnits(currencyCode) {
  if (MINOR_UNITS_ZERO.has(currencyCode)) return 0;
  if (MINOR_UNITS_THREE.has(currencyCode)) return 3;
  return 2;
}

function validOrigin(value) {
  try {
    const parsed = new URL(value);
    if (parsed.protocol !== 'https:' || parsed.pathname !== '/' || parsed.search || parsed.hash || parsed.username || parsed.password) return null;
    return parsed.origin;
  } catch {
    return null;
  }
}
