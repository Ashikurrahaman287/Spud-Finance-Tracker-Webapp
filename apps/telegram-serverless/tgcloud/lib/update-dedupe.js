const UPDATE_TTL_SECONDS = 7 * 24 * 60 * 60;

export async function claimTelegramUpdate(updateId, store) {
  if (!Number.isSafeInteger(updateId) || updateId < 0) return false;
  return store.add(`update:processed:${updateId}`, 1, { ttl: UPDATE_TTL_SECONDS });
}
