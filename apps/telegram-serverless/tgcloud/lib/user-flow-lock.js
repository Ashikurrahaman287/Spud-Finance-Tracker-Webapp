const LOCK_TTL_SECONDS = 60;

export function createUserFlowLock(store) {
  return async function withUserFlowLock(telegramUserId, operation) {
    if (!Number.isSafeInteger(telegramUserId) || telegramUserId < 1) {
      return { acquired: false };
    }
    const key = `finance:flow-lock:${telegramUserId}`;
    if (!(await store.add(key, 1, { ttl: LOCK_TTL_SECONDS }))) {
      return { acquired: false };
    }
    try {
      return { acquired: true, result: await operation() };
    } finally {
      await store.delete(key);
    }
  };
}
