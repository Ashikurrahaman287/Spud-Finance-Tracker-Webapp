import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';
import test from 'node:test';

import { verifyTelegramInitData } from '../src/lib/telegram/verify-init-data.js';

function signedInitData(botToken, values) {
  const data = new URLSearchParams(Object.entries(values).map(([key, value]) => [key, String(value)]));
  const checkString = [...data.entries()].sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)).map(([key, value]) => `${key}=${value}`).join('\n');
  const secret = createHmac('sha256', 'WebAppData').update(botToken).digest();
  data.set('hash', createHmac('sha256', secret).update(checkString).digest('hex'));
  return data.toString();
}

const botToken = '123456789:test-only-fixture-token';
const now = 1_800_000_000;

function fixture(overrides = {}) {
  return signedInitData(botToken, {
    auth_date: now,
    query_id: 'AAEAAAE',
    user: JSON.stringify({ id: 987654321, first_name: 'Test', username: 'test_user' }),
    ...overrides,
  });
}

test('valid Telegram Mini App initData verifies and returns only the trusted identity fields', () => {
  assert.deepEqual(verifyTelegramInitData(fixture(), botToken, now), {
    telegramUserId: 987654321,
    username: 'test_user',
    firstName: 'Test',
    lastName: null,
  });
});

test('initData rejects wrong bot token, stale auth_date, and duplicate fields', () => {
  assert.equal(verifyTelegramInitData(fixture(), 'different-token', now), null);
  assert.equal(verifyTelegramInitData(fixture({ auth_date: now - 86_401 }), botToken, now), null);
  assert.equal(verifyTelegramInitData(`${fixture()}&user=forged`, botToken, now), null);
});

test('initData rejects malformed or unsafe Telegram users', () => {
  assert.equal(verifyTelegramInitData('not-a-query-string', botToken, now), null);
  assert.equal(verifyTelegramInitData(fixture({ user: JSON.stringify({ id: 0 }) }), botToken, now), null);
  assert.equal(verifyTelegramInitData('x'.repeat(8193), botToken, now), null);
});
