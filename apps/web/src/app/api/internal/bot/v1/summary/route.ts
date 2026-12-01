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
      'Invalid summary request',
      400,
    );

  const { telegram_user_id, period } = auth.body;
  if (
    typeof telegram_user_id !== 'number' ||
    !Number.isSafeInteger(telegram_user_id) ||
    telegram_user_id < 1 ||
    (period !== 'today' && period !== 'last7' && period !== 'last30')
  ) {
    return apiError(
      request,
      'VALIDATION_ERROR',
      'Invalid summary request',
      400,
    );
  }

  const { data, error } = await auth.supabase.rpc('bot_get_financial_summary', {
    p_telegram_user_id: telegram_user_id,
    p_period: period,
  });
  if (error)
    return apiError(
      request,
      'CONFLICT',
      'Summary could not be loaded. Link your account and complete workspace setup.',
      409,
    );
  return success(request, data);
}
