import assert from 'node:assert/strict';
import test from 'node:test';

import { resolveTelegramSession } from '../tgcloud/lib/session.js';

function createStore(entries = []) {
  const sessions = new Map(entries);
  return {
    sessions,
    readSession: async (id) => sessions.get(id) ?? null,
    writeSession: async (id, value) => sessions.set(id, value),
    deleteSession: async (id) => sessions.delete(id),
  };
}

function makeSession(telegramUserId, overrides = {}) {
  return {
    telegramUserId,
    supabaseUserId: `supabase-${telegramUserId}`,
    accessToken: 'access-token',
    refreshToken: 'refresh-token',
    expiresAt: 2000,
    ...overrides,
  };
}

test('returns a live session without refreshing it', async () => {
  const store = createStore([[7, makeSession(7)]]);
  let refreshed = false;

  const result = await resolveTelegramSession({
    telegramUserId: 7,
    ...store,
    refreshSession: async () => {
      refreshed = true;
    },
    nowSeconds: 1000,
  });

  assert.equal(result.authenticated, true);
  assert.equal(result.session.supabaseUserId, 'supabase-7');
  assert.equal(refreshed, false);
});

test('refreshes an expiring session and persists the rotated token pair', async () => {
  const store = createStore([[7, makeSession(7, { expiresAt: 1050 })]]);
  let usedRefreshToken;

  const result = await resolveTelegramSession({
    telegramUserId: 7,
    ...store,
    refreshSession: async (token) => {
      usedRefreshToken = token;
      return {
        ok: true,
        data: {
          access_token: 'rotated-access',
          refresh_token: 'rotated-refresh',
          expires_in: 3600,
          user: { id: 'supabase-7' },
        },
      };
    },
    nowSeconds: 1000,
  });

  assert.equal(usedRefreshToken, 'refresh-token');
  assert.equal(result.authenticated, true);
  assert.equal(result.session.accessToken, 'rotated-access');
  assert.equal(result.session.refreshToken, 'rotated-refresh');
  assert.equal(store.sessions.get(7).refreshToken, 'rotated-refresh');
});

test('deletes revoked or expired sessions', async () => {
  const store = createStore([[7, makeSession(7, { expiresAt: 1050 })]]);

  const result = await resolveTelegramSession({
    telegramUserId: 7,
    ...store,
    refreshSession: async () => ({
      ok: false,
      error: { kind: 'provider_error' },
    }),
    nowSeconds: 1000,
  });

  assert.deepEqual(result, { authenticated: false });
  assert.equal(store.sessions.has(7), false);
});

test('rejects a rotated session for a different Supabase identity', async () => {
  const store = createStore([[7, makeSession(7, { expiresAt: 1050 })]]);

  const result = await resolveTelegramSession({
    telegramUserId: 7,
    ...store,
    refreshSession: async () => ({
      ok: true,
      data: {
        access_token: 'other-access',
        refresh_token: 'other-refresh',
        expires_in: 3600,
        user: { id: 'supabase-other-user' },
      },
    }),
    nowSeconds: 1000,
  });

  assert.deepEqual(result, { authenticated: false });
  assert.equal(store.sessions.has(7), false);
});

test('queries only the requested Telegram identity', async () => {
  const store = createStore([
    [7, makeSession(7)],
    [8, makeSession(8)],
  ]);
  const result = await resolveTelegramSession({
    telegramUserId: 8,
    ...store,
    refreshSession: async () => {
      throw new Error('must not refresh');
    },
    nowSeconds: 1000,
  });

  assert.equal(result.session.supabaseUserId, 'supabase-8');
  assert.equal(
    result.session.supabaseUserId === store.sessions.get(7).supabaseUserId,
    false,
  );
});

test('rejects a session row that does not match the requested Telegram identity', async () => {
  const store = createStore([[7, makeSession(8)]]);
  const result = await resolveTelegramSession({
    telegramUserId: 7,
    ...store,
    refreshSession: async () => {
      throw new Error('must not refresh a mismatched session');
    },
    nowSeconds: 1000,
  });

  assert.deepEqual(result, { authenticated: false });
  assert.equal(store.sessions.has(7), false);
});
