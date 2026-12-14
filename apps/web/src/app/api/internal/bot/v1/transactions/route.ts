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
      'Invalid transaction request',
      400,
    );

  const {
    telegram_user_id,
    transaction_type,
    amount,
    category,
    description,
    transaction_date,
    draft_id,
  } = auth.body;
  const parsedDate =
    typeof transaction_date === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(transaction_date)
      ? new Date(`${transaction_date}T00:00:00.000Z`)
      : null;
  const isValidTransactionDate =
    parsedDate !== null &&
    Number.isFinite(parsedDate.getTime()) &&
    typeof transaction_date === 'string' &&
    parsedDate.toISOString().slice(0, 10) === transaction_date;
  if (
    typeof telegram_user_id !== 'number' ||
    !Number.isSafeInteger(telegram_user_id) ||
    telegram_user_id < 1 ||
    (transaction_type !== 'income' && transaction_type !== 'expense') ||
    typeof amount !== 'string' ||
    !/^\d{1,13}(?:\.\d{1,3})?$/.test(amount) ||
    Number(amount) <= 0 ||
    typeof category !== 'string' ||
    category.trim().length < 1 ||
    category.length > 80 ||
    typeof description !== 'string' ||
    description.length > 500 ||
    !isValidTransactionDate ||
    typeof draft_id !== 'string' ||
    !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(draft_id)
  ) {
    return apiError(
      request,
      'VALIDATION_ERROR',
      'Invalid transaction details',
      400,
    );
  }

  const { data, error } = await auth.supabase.rpc('bot_post_income_expense', {
    p_telegram_user_id: telegram_user_id,
    p_transaction_type: transaction_type,
    p_amount: amount,
    p_category_name: category.trim(),
    p_description: description.trim(),
    p_transaction_date: transaction_date,
    p_idempotency_key: `tg:${telegram_user_id}:${draft_id}`,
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
  const persistedTransaction =
    isRecord(data) &&
    typeof data.transaction_id === 'string' &&
    UUID_PATTERN.test(data.transaction_id) &&
    typeof data.currency_code === 'string' &&
    /^[A-Z]{3}$/.test(data.currency_code) &&
    typeof data.amount_minor === 'number' &&
    Number.isSafeInteger(data.amount_minor) &&
    data.amount_minor > 0 &&
    typeof data.duplicate === 'boolean';
  if (!persistedTransaction) {
    console.error('[bot-transactions] write RPC returned no persistence confirmation');
    return apiError(
      request,
      'INTERNAL_ERROR',
      'The backend could not confirm that the transaction was recorded',
      500,
    );
  }
  return success(request, data, 201);
}
