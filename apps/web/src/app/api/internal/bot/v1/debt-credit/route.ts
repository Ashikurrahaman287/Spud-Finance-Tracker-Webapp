import { apiError, success } from '@/lib/api/response';
import {
  authenticateBotRequest,
  isBotAuthError,
  isRecord,
} from '@/lib/api/bot-auth';

export const dynamic = 'force-dynamic';

const AMOUNT_PATTERN = /^\d{1,13}(?:\.\d{1,3})?$/;
const UUID_PATTERN =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

function validDate(value: unknown): value is string {
  if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value))
    return false;
  const parsed = new Date(`${value}T00:00:00.000Z`);
  return Number.isFinite(parsed.getTime()) && parsed.toISOString().slice(0, 10) === value;
}

function validAmount(value: unknown, allowZero = false): value is string {
  return (
    typeof value === 'string' &&
    AMOUNT_PATTERN.test(value) &&
    (allowZero ? Number(value) >= 0 : Number(value) > 0)
  );
}

export async function POST(request: Request) {
  const auth = await authenticateBotRequest(request);
  if (isBotAuthError(auth)) return auth;
  if (!isRecord(auth.body))
    return apiError(request, 'VALIDATION_ERROR', 'Invalid debt or credit request', 400);

  const {
    action,
    telegram_user_id,
    record_type,
    obligation_id,
    include_history,
  } = auth.body;
  if (
    typeof telegram_user_id !== 'number' ||
    !Number.isSafeInteger(telegram_user_id) ||
    telegram_user_id < 1 ||
    (record_type !== 'debt' && record_type !== 'credit')
  ) {
    return apiError(request, 'VALIDATION_ERROR', 'Invalid debt or credit request', 400);
  }

  if (action === 'list' || action === 'past' || action === 'detail' || action === 'history') {
    if (
      (action !== 'list' &&
        (typeof obligation_id !== 'string' || !UUID_PATTERN.test(obligation_id))) ||
      (include_history !== undefined && typeof include_history !== 'boolean')
    ) {
      return apiError(request, 'VALIDATION_ERROR', 'Invalid debt or credit request', 400);
    }
    const { data, error } =
      action === 'past'
        ? await auth.supabase.rpc('bot_list_debt_credit_history', {
            p_telegram_user_id: telegram_user_id,
            p_record_type: record_type,
          })
        : await auth.supabase.rpc('bot_get_debt_credit', {
            p_telegram_user_id: telegram_user_id,
            p_record_type: record_type,
            p_obligation_id:
              action === 'list'
                ? null
                : typeof obligation_id === 'string'
                  ? obligation_id
                  : null,
            p_include_history: action === 'history' || include_history === true,
          });
    if (error)
      return apiError(request, 'CONFLICT', 'Debt or credit records could not be loaded', 409);
    return success(request, data);
  }

  if (action === 'create') {
    const {
      person_name,
      amount,
      description,
      opened_on,
      due_on,
      draft_id,
    } = auth.body;
    if (
      typeof person_name !== 'string' ||
      person_name.trim().length < 1 ||
      person_name.length > 120 ||
      !validAmount(amount) ||
      (description !== undefined &&
        description !== null &&
        (typeof description !== 'string' || description.length > 500)) ||
      !validDate(opened_on) ||
      (due_on !== null && due_on !== undefined && !validDate(due_on)) ||
      typeof draft_id !== 'string' ||
      !UUID_PATTERN.test(draft_id)
    ) {
      return apiError(request, 'VALIDATION_ERROR', 'Invalid debt or credit details', 400);
    }
    const { data, error } = await auth.supabase.rpc('bot_create_debt_credit', {
      p_telegram_user_id: telegram_user_id,
      p_record_type: record_type,
      p_person_name: person_name.trim(),
      p_amount: amount,
      p_description: typeof description === 'string' ? description.trim() : '',
      p_opened_on: opened_on,
      p_due_on: typeof due_on === 'string' ? due_on : null,
      p_idempotency_key: draft_id,
    });
    if (error)
      return apiError(
        request,
        'CONFLICT',
        'Debt or credit could not be recorded. Check your account setup and dates.',
        409,
      );
    return success(request, data, 201);
  }

  if (action === 'settle') {
    const {
      principal_amount,
      interest_amount,
      fees_amount,
      event_date,
      draft_id,
    } = auth.body;
    if (
      typeof obligation_id !== 'string' ||
      !UUID_PATTERN.test(obligation_id) ||
      !validAmount(principal_amount) ||
      !validAmount(interest_amount, true) ||
      !validAmount(fees_amount, true) ||
      !validDate(event_date) ||
      typeof draft_id !== 'string' ||
      !UUID_PATTERN.test(draft_id)
    ) {
      return apiError(request, 'VALIDATION_ERROR', 'Invalid repayment or collection details', 400);
    }
    const { data, error } = await auth.supabase.rpc('bot_settle_debt_credit', {
      p_telegram_user_id: telegram_user_id,
      p_obligation_id: obligation_id,
      p_principal_amount: principal_amount,
      p_interest_amount: interest_amount,
      p_fees_amount: fees_amount,
      p_event_date: event_date,
      p_idempotency_key: draft_id,
    });
    if (error)
      return apiError(
        request,
        'CONFLICT',
        'Repayment or collection could not be recorded. Check the balance and account setup.',
        409,
      );
    return success(request, data, 201);
  }

  return apiError(request, 'VALIDATION_ERROR', 'Invalid debt or credit action', 400);
}