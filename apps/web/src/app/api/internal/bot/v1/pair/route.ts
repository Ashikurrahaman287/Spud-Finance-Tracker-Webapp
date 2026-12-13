import { createHash } from 'node:crypto';
import { apiError, success } from '@/lib/api/response';
import {
  authenticateBotRequest,
  isBotAuthError,
  isRecord,
} from '@/lib/api/bot-auth';

export const dynamic = 'force-dynamic';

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
  const { data: pairingToken, error: tokenError } = await auth.supabase
    .from('telegram_pairing_tokens')
    .select('user_id,expires_at,consumed_at')
    .eq('token_hash', tokenHash)
    .maybeSingle();
  if (
    tokenError ||
    !pairingToken ||
    pairingToken.consumed_at !== null ||
    Date.parse(pairingToken.expires_at) <= Date.now()
  ) {
    return apiError(
      request,
      'CONFLICT',
      'Pairing token is invalid, expired, or already used',
      409,
    );
  }

  const { data: existingLinks, error: linkError } = await auth.supabase
    .from('telegram_accounts')
    .select('telegram_user_id')
    .eq('user_id', pairingToken.user_id)
    .eq('status', 'active')
    .limit(2);
  if (linkError) {
    return apiError(
      request,
      'INTERNAL_ERROR',
      'Telegram account linking could not be verified',
      500,
    );
  }
  if (
    existingLinks?.some(
      (link) => link.telegram_user_id !== telegram_user_id,
    )
  ) {
    return apiError(
      request,
      'CONFLICT',
      'This Supabase account is already linked to another Telegram account',
      409,
    );
  }

  const { data, error } = await auth.supabase.rpc('consume_telegram_pairing', {
    p_token_hash: tokenHash,
    p_telegram_user_id: telegram_user_id,
    p_telegram_username: telegram_username ?? null,
    p_first_name: first_name ?? null,
    p_last_name: last_name ?? null,
  });
  if (error?.code === '23505')
    return apiError(
      request,
      'CONFLICT',
      'This Telegram account or Supabase account is already linked to another account',
      409,
    );
  if (error)
    return apiError(
      request,
      'CONFLICT',
      'Pairing token is invalid, expired, or already used',
      409,
    );

  return success(request, { linked: true, user_id: data });
}
