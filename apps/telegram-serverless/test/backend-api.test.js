import assert from 'node:assert/strict';
import test from 'node:test';

import { BackendApiError, createBackendApi } from '../tgcloud/lib/backend-api.js';

function createApi(responder) {
  const requests = [];
  const api = createBackendApi({
    baseUrl: 'https://finance.example',
    publishableKey: 'sb_publishable_public',
    resolveSession: async () => ({
      authenticated: true,
      session: { accessToken: 'verified-user-access-token' },
    }),
    fetcher: async (url, options) => {
      requests.push({ url, options });
      const data = await responder(url, options);
      return { ok: true, json: async () => ({ success: true, data }) };
    },
  });
  return { api, requests };
}

test('backend requests use the Supabase user session and public key, never a service key', async () => {
  const { api, requests } = createApi(async (url) => {
    if (url.endsWith('/api/v1/dashboard')) return {
      workspace: { id: 'workspace-a' },
      accounts: [{ id: 'cash-a', is_active: true, currency_code: 'BDT' }],
    };
    if (url.endsWith('/api/v1/settings')) return { preferred_currency: 'BDT', timezone: 'Asia/Dhaka' };
    return [{ id: 'food', name: 'Food', category_type: 'expense', is_active: true }];
  });
  await api.getContext(9);
  const request = requests[0].options;
  assert.equal(request.headers.Authorization, 'Bearer verified-user-access-token');
  assert.equal(request.headers.apikey, 'sb_publishable_public');
  assert.equal('SUPABASE_SECRET_KEY' in request.headers, false);
  assert.equal('SUPABASE_SERVICE_ROLE_KEY' in request.headers, false);
});

test('context requires one active account matching the preferred currency', async () => {
  const { api } = createApi(async (url) => {
    if (url.endsWith('/api/v1/dashboard')) return {
      workspace: { id: 'workspace-a' },
      accounts: [
        { id: 'cash-a', is_active: true, currency_code: 'BDT' },
        { id: 'cash-b', is_active: true, currency_code: 'BDT' },
      ],
    };
    if (url.endsWith('/api/v1/settings')) return { preferred_currency: 'BDT', timezone: 'Asia/Dhaka' };
    return [];
  });
  await assert.rejects(api.getContext(9), /exactly one active account/);
});

test('context rejects a Supabase user without an authorized workspace', async () => {
  const { api } = createApi(async (url) => {
    if (url.endsWith('/api/v1/dashboard')) return { workspace: null, accounts: [] };
    if (url.endsWith('/api/v1/settings')) return { preferred_currency: 'BDT', timezone: 'Asia/Dhaka' };
    return [];
  });
  await assert.rejects(api.getContext(9), /Complete workspace setup/);
});

test('transaction writes carry stable idempotency and exact minor units', async () => {
  const { api, requests } = createApi(async () => ({ id: 'tx-1' }));
  await api.createTransaction(9, {
    idempotencyKey: 'stable-key',
    workspaceId: 'workspace-a',
    accountId: 'cash-a',
    transactionType: 'expense',
    amountMinor: 12345,
    currencyCode: 'BDT',
    transactionDate: '2026-12-11',
    description: 'Lunch',
    categoryId: 'category-a',
  });
  assert.equal(requests[0].options.headers['Idempotency-Key'], 'stable-key');
  assert.equal(JSON.parse(requests[0].options.body).amount_minor, 12345);
});

test('Telegram identity linking sends session bearer and signed initData to Vercel', async () => {
  const { api, requests } = createApi(async () => ({ linked: true }));
  await api.linkTelegramIdentity('otp-access-token', 'telegram-signed-init-data');
  assert.equal(requests[0].url, 'https://finance.example/api/v1/telegram/link');
  assert.equal(requests[0].options.headers.Authorization, 'Bearer otp-access-token');
  assert.deepEqual(JSON.parse(requests[0].options.body), {
    init_data: 'telegram-signed-init-data',
  });
});

test('unconfigured or untrusted backend origins are rejected', () => {
  const options = {
    publishableKey: 'sb_publishable_public',
    fetcher: async () => ({}),
    resolveSession: async () => ({ authenticated: false }),
  };
  assert.throws(() => createBackendApi({ ...options, baseUrl: 'http://localhost:3000' }), /configuration is incomplete/);
});

test('unauthenticated sessions fail closed before any backend request', async () => {
  let requested = false;
  const api = createBackendApi({
    baseUrl: 'https://finance.example',
    publishableKey: 'sb_publishable_public',
    fetcher: async () => { requested = true; },
    resolveSession: async () => ({ authenticated: false }),
  });
  await assert.rejects(api.getReport(9, 'today'), BackendApiError);
  assert.equal(requested, false);
});
