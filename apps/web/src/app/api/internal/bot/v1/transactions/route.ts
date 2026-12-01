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
      'Invalid transaction request',
      400,
    );

  const { telegram_user_id, transaction_type, amount, description, update_id } =
    auth.body;
  if (
    typeof telegram_user_id !== 'number' ||
    !Number.isSafeInteger(telegram_user_id) ||
    telegram_user_id < 1 ||
    (transaction_type !== 'income' &&
      transaction_type !== 'expense' &&
      transaction_type !== 'debt') ||
    typeof amount !== 'string' ||
    !/^\d{1,13}(?:\.\d{1,3})?$/.test(amount) ||
    Number(amount) <= 0 ||
    typeof description !== 'string' ||
    description.trim().length < 1 ||
    description.length > 500 ||
    typeof update_id !== 'number' ||
    !Number.isSafeInteger(update_id) ||
    update_id < 1
  ) {
    return apiError(
      request,
      'VALIDATION_ERROR',
      'Invalid transaction details',
      400,
    );
  }

  const resolvedType = transaction_type === 'income' ? 'income' : 'expense';
  const resolvedDescription =
    transaction_type === 'debt'
      ? `Debt: ${description.trim()}`
      : description.trim();
  const { data, error } = await auth.supabase.rpc('bot_post_income_expense', {
    p_telegram_user_id: telegram_user_id,
    p_transaction_type: resolvedType,
    p_amount: amount,
    p_description: resolvedDescription,
    p_idempotency_key: `tg:${telegram_user_id}:${update_id}`,
  });
  if (error)
    return apiError(
      request,
      'CONFLICT',
      'Transaction could not be posted. Link your account and ensure you have exactly one active workspace and account.',
      409,
    );
  return success(request, data, 201);
}
