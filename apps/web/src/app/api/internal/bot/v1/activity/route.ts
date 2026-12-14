import { apiError, success } from '@/lib/api/response';
import {
  authenticateBotRequest,
  isBotAuthError,
  isRecord,
} from '@/lib/api/bot-auth';

export const dynamic = 'force-dynamic';

const MAX_OFFSET = 50_000;
const MAX_PAGE_SIZE = 250;
type Period = 'today' | 'last7' | 'last30' | 'month';

function isPeriod(value: unknown): value is Period {
  return (
    value === 'today' ||
    value === 'last7' ||
    value === 'last30' ||
    value === 'month'
  );
}

function isValidMonthStart(value: unknown): value is string {
  if (typeof value !== 'string' || !/^\d{4}-\d{2}-01$/.test(value)) return false;
  const parsed = new Date(`${value}T00:00:00.000Z`);
  const year = parsed.getUTCFullYear();
  return (
    Number.isFinite(parsed.getTime()) &&
    parsed.toISOString().slice(0, 10) === value &&
    year >= 1900 &&
    year <= 9998
  );
}

export async function POST(request: Request) {
  const auth = await authenticateBotRequest(request);
  if (isBotAuthError(auth)) return auth;
  if (!isRecord(auth.body)) {
    return apiError(request, 'VALIDATION_ERROR', 'Invalid activity request', 400);
  }

  const {
    telegram_user_id,
    period,
    month_start,
    offset,
    limit,
    snapshot_at,
  } = auth.body;
  const validSnapshot =
    snapshot_at === null ||
    snapshot_at === undefined ||
    (typeof snapshot_at === 'string' &&
      Number.isFinite(Date.parse(snapshot_at)) &&
      snapshot_at.length <= 64);

  if (
    typeof telegram_user_id !== 'number' ||
    !Number.isSafeInteger(telegram_user_id) ||
    telegram_user_id < 1 ||
    !isPeriod(period) ||
    (period === 'month'
      ? !isValidMonthStart(month_start)
      : month_start !== null && month_start !== undefined) ||
    typeof offset !== 'number' ||
    !Number.isSafeInteger(offset) ||
    offset < 0 ||
    offset > MAX_OFFSET ||
    typeof limit !== 'number' ||
    !Number.isSafeInteger(limit) ||
    limit < 1 ||
    limit > MAX_PAGE_SIZE ||
    !validSnapshot
  ) {
    return apiError(request, 'VALIDATION_ERROR', 'Invalid activity request', 400);
  }

  const monthStart =
    period === 'month' && isValidMonthStart(month_start) ? month_start : null;
  const { data, error } = await auth.supabase.rpc('bot_get_financial_activity', {
    p_telegram_user_id: telegram_user_id,
    p_period: period,
    p_month_start: monthStart,
    p_offset: offset,
    p_limit: limit,
    p_snapshot_at:
      typeof snapshot_at === 'string' ? snapshot_at : null,
  });
  if (error) {
    if (error.code === '22023') {
      return apiError(
        request,
        'VALIDATION_ERROR',
        'Choose a valid month up to the current month in your workspace timezone.',
        400,
      );
    }
    return apiError(
      request,
      'CONFLICT',
      'Financial activity could not be loaded. Verify Telegram account and workspace setup.',
      409,
    );
  }
  return success(request, data);
}
