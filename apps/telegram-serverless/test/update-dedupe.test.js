import assert from 'node:assert/strict';
import test from 'node:test';

import { claimTelegramUpdate } from '../tgcloud/lib/update-dedupe.js';

test('concurrent webhook deliveries claim a Telegram update only once', async () => {
  const values = new Map();
  const store = {
    async add(key, value, options) {
      if (values.has(key)) return false;
      values.set(key, { value, options });
      return true;
    },
  };
  const claims = await Promise.all([
    claimTelegramUpdate(9001, store),
    claimTelegramUpdate(9001, store),
    claimTelegramUpdate(9001, store),
  ]);
  assert.equal(claims.filter(Boolean).length, 1);
  assert.deepEqual(values.get('update:processed:9001'), {
    value: 1,
    options: { ttl: 604800 },
  });
});

test('missing or unsafe Telegram update IDs fail closed', async () => {
  let called = false;
  const store = { add: async () => { called = true; return true; } };
  assert.equal(await claimTelegramUpdate(undefined, store), false);
  assert.equal(await claimTelegramUpdate(Number.MAX_SAFE_INTEGER + 1, store), false);
  assert.equal(called, false);
});
