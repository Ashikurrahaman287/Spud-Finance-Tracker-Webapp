import { createHmac, timingSafeEqual } from 'node:crypto';

const MAX_AGE_SECONDS = 24 * 60 * 60;
const FUTURE_SKEW_SECONDS = 30;

export function verifyTelegramInitData(rawInitData, botToken, nowSeconds = Math.floor(Date.now() / 1000)) {
  if (typeof rawInitData !== 'string' || rawInitData.length < 1 || rawInitData.length > 8192) return null;
  if (typeof botToken !== 'string' || botToken.length < 1) return null;

  const parameters = new URLSearchParams(rawInitData);
  const values = new Map();
  for (const [key, value] of parameters) {
    if (values.has(key)) return null;
    values.set(key, value);
  }
  const receivedHash = values.get('hash');
  const authDate = Number(values.get('auth_date'));
  if (
    !receivedHash || !/^[0-9a-f]{64}$/i.test(receivedHash) ||
    !Number.isSafeInteger(authDate) ||
    authDate > nowSeconds + FUTURE_SKEW_SECONDS ||
    nowSeconds - authDate > MAX_AGE_SECONDS
  ) return null;

  values.delete('hash');
  const dataCheckString = [...values.entries()]
    .sort(([left], [right]) => (left < right ? -1 : left > right ? 1 : 0))
    .map(([key, value]) => `${key}=${value}`)
    .join('\n');
  const secretKey = createHmac('sha256', 'WebAppData').update(botToken).digest();
  const expectedHash = createHmac('sha256', secretKey).update(dataCheckString).digest();
  const received = Buffer.from(receivedHash, 'hex');
  if (received.length !== expectedHash.length || !timingSafeEqual(received, expectedHash)) return null;

  let user;
  try {
    user = JSON.parse(values.get('user') ?? 'null');
  } catch {
    return null;
  }
  if (!user || !Number.isSafeInteger(user.id) || user.id < 1) return null;
  return {
    telegramUserId: user.id,
    username: typeof user.username === 'string' ? user.username : null,
    firstName: typeof user.first_name === 'string' ? user.first_name : null,
    lastName: typeof user.last_name === 'string' ? user.last_name : null,
  };
}
