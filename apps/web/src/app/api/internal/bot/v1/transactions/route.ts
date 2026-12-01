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
  if (error) {
    if (error.message.includes('A single active workspace is required')) {
      return apiError(
        request,
        'CONFLICT',
        'Your Telegram account is linked, but your web account must have exactly one active workspace before recording transactions.',
        409,
      );
    }
    if (error.message.includes('Set a preferred currency')) {
      return apiError(
        request,
        'CONFLICT',
        'Choose a preferred currency in website Settings before recording Telegram transactions.',
        409,
      );
    }
    if (error.message.includes('Exactly one active account in the preferred currency is required')) {
      return apiError(
        request,
        'CONFLICT',
        'Add exactly one active account in your preferred currency on the website Accounts page. The bot needs one matching account to choose where to record the transaction.',
        409,
      );
    }
    return apiError(
      request,
      'CONFLICT',
      'Transaction could not be posted. Check your workspace, preferred currency, and active account setup in the web app.',
      409,
    );
  }
  return success(request, data, 201);
}
