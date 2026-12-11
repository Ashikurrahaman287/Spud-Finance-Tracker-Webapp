const EXPIRY_SKEW_SECONDS = 60;

export async function resolveTelegramSession({
  telegramUserId,
  readSession,
  writeSession,
  deleteSession,
  refreshSession,
  nowSeconds = Math.floor(Date.now() / 1000),
}) {
  const session = await readSession(telegramUserId);
  if (!session) return { authenticated: false };

  if (
    !isValidStoredSession(session) ||
    session.telegramUserId !== telegramUserId
  ) {
    await deleteSession(telegramUserId);
    return { authenticated: false };
  }

  if (session.expiresAt > nowSeconds + EXPIRY_SKEW_SECONDS) {
    return { authenticated: true, session };
  }

  const result = await refreshSession(session.refreshToken);
  const nextSession = result.ok
    ? sessionFromRefresh(result.data, session, nowSeconds)
    : null;
  if (!nextSession) {
    await deleteSession(telegramUserId);
    return { authenticated: false };
  }

  await writeSession(telegramUserId, nextSession);
  return { authenticated: true, session: nextSession };
}

function isValidStoredSession(session) {
  return (
    Number.isSafeInteger(session.telegramUserId) &&
    typeof session.supabaseUserId === 'string' &&
    session.supabaseUserId.length > 0 &&
    typeof session.accessToken === 'string' &&
    session.accessToken.length > 0 &&
    typeof session.refreshToken === 'string' &&
    session.refreshToken.length > 0 &&
    Number.isSafeInteger(session.expiresAt)
  );
}

function sessionFromRefresh(data, previous, nowSeconds) {
  if (
    !data ||
    typeof data.access_token !== 'string' ||
    typeof data.refresh_token !== 'string'
  ) {
    return null;
  }
  if (!data.user || data.user.id !== previous.supabaseUserId) return null;

  const expiresAt = Number.isSafeInteger(data.expires_at)
    ? data.expires_at
    : nowSeconds + Number(data.expires_in);
  if (!Number.isSafeInteger(expiresAt) || expiresAt <= nowSeconds) return null;

  return {
    telegramUserId: previous.telegramUserId,
    supabaseUserId: previous.supabaseUserId,
    accessToken: data.access_token,
    refreshToken: data.refresh_token,
    expiresAt,
  };
}
