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
      'Invalid Telegram identity request',
      400,
    );

  const { telegram_user_id } = auth.body;
  if (
    typeof telegram_user_id !== 'number' ||
    !Number.isSafeInteger(telegram_user_id) ||
    telegram_user_id < 1
  ) {
    return apiError(
      request,
      'VALIDATION_ERROR',
      'Invalid Telegram identity request',
      400,
    );
  }

  const { data, error } = await auth.supabase.rpc(
    'lookup_telegram_auth_user',
    { p_telegram_user_id: telegram_user_id },
  );
  if (error) {
    return apiError(
      request,
      'INTERNAL_ERROR',
      'Telegram account status could not be verified',
      500,
    );
  }

  return success(request, {
    linked: typeof data === 'string',
    user_id: typeof data === 'string' ? data : null,
  });
}
