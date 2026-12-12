import assert from 'node:assert/strict';
import test from 'node:test';

import { createUserFlowLock } from '../tgcloud/lib/user-flow-lock.js';

test('serializes concurrent state transitions for the same Telegram user', async () => {
  const keys = new Set();
  const store = {
    async add(key, _value, options) {
      if (keys.has(key)) return false;
      keys.add(key);
      assert.deepEqual(options, { ttl: 60 });
      return true;
    },
    async delete(key) { return keys.delete(key); },
  };
  const withLock = createUserFlowLock(store);
  let release;
  const first = withLock(9, () => new Promise((resolve) => { release = resolve; }));
  await Promise.resolve();
  assert.deepEqual(await withLock(9, async () => 'should-not-run'), { acquired: false });
  release('done');
  assert.deepEqual(await first, { acquired: true, result: 'done' });
  assert.equal(keys.size, 0);
});
