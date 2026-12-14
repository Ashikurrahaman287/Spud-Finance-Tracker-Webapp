import { createHash } from 'node:crypto';
import { apiError, success } from '@/lib/api/response';
import {
  authenticateBotRequest,
  isBotAuthError,
  isRecord,
} from '@/lib/api/bot-auth';

export const dynamic = 'force-dynamic';
const UUID_PATTERN =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export async function POST(request: Request) {
  const auth = await authenticateBotRequest(request);
  if (isBotAuthError(auth)) return auth;
  if (!isRecord(auth.body))
    return apiError(
      request,
      'VALIDATION_ERROR',
      'Invalid pairing request',
      400,
    );

  const { token, telegram_user_id, telegram_username, first_name, last_name } =
    auth.body;
  if (
    typeof token !== 'string' ||
    !/^[a-f0-9]{64}$/i.test(token) ||
    typeof telegram_user_id !== 'number' ||
    !Number.isSafeInteger(telegram_user_id) ||
    telegram_user_id < 1 ||
    (telegram_username !== undefined &&
      telegram_username !== null &&
      typeof telegram_username !== 'string') ||
    (first_name !== undefined &&
      first_name !== null &&
      typeof first_name !== 'string') ||
    (last_name !== undefined &&
      last_name !== null &&
      typeof last_name !== 'string')
  ) {
    return apiError(
      request,
      'VALIDATION_ERROR',
      'Invalid pairing request',
      400,
    );
  }

  const tokenHash = createHash('sha256')
    .update(token.toLowerCase())
    .digest('hex');

  const { data, error } = await auth.supabase.rpc('consume_telegram_pairing', {
    p_token_hash: tokenHash,
    p_telegram_user_id: telegram_user_id,
    p_telegram_username: telegram_username ?? null,
    p_first_name: first_name ?? null,
    p_last_name: last_name ?? null,
  });
  if (error?.code === '23505') {
    return apiError(
      request,
      'CONFLICT',
      'This Telegram account or Supabase account is already linked to another account',
      409,
    );
  }
  if (error?.code === 'P0002') {
    return apiError(
      request,
      'CONFLICT',
      'Pairing token is invalid, expired, or already used',
      409,
    );
  }
  if (error?.code === '22023') {
    return apiError(request, 'VALIDATION_ERROR', 'Invalid pairing request', 400);
  }
  if (error) {
    console.error('[telegram-pair] pairing RPC failed', {
      code: error.code || 'unknown',
    });
    return apiError(
      request,
      'INTERNAL_ERROR',
      'Telegram account linking could not be completed',
      500,
    );
  }
  if (typeof data !== 'string' || !UUID_PATTERN.test(data)) {
    console.error('[telegram-pair] pairing RPC returned an invalid identity');
    return apiError(
      request,
      'INTERNAL_ERROR',
      'Telegram account linking could not be confirmed',
      500,
    );
  }

  return success(request, { linked: true, user_id: data });
}
