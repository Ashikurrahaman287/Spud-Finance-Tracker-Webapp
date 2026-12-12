import 'server-only';

import { createHash, randomBytes } from 'node:crypto';
import { apiError, success } from '@/lib/api/response';
import { getAuthenticatedUserId } from '@/lib/api/session';
import { createSupabaseAdminClient } from '@/lib/supabase/admin';
import { createSupabaseServerClient } from '@/lib/supabase/server';
import { verifyTelegramInitData } from '@/lib/telegram/verify-init-data';

type TelegramLinkDatabase = {
  public: {
    Tables: { _empty: never };
    Views: { _empty: never };
    Functions: {
      consume_telegram_pairing: {
        Args: {
          p_token_hash: string;
          p_telegram_user_id: number;
          p_telegram_username?: string | null;
          p_first_name?: string | null;
          p_last_name?: string | null;
        };
        Returns: string;
      };
    };
    Enums: { _empty: never };
    CompositeTypes: { _empty: never };
  };
};

export const dynamic = 'force-dynamic';

export async function POST(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, 'UNAUTHENTICATED', 'Authentication is required', 401);

  const contentLength = Number(request.headers.get('content-length') ?? 0);
  if (Number.isFinite(contentLength) && contentLength > 16_384) {
    return apiError(request, 'VALIDATION_ERROR', 'Request is too large', 413);
  }
  let body: unknown;
  try {
    const rawBody = await request.text();
    if (Buffer.byteLength(rawBody, 'utf8') > 16_384) {
      return apiError(request, 'VALIDATION_ERROR', 'Request is too large', 413);
    }
    body = JSON.parse(rawBody);
  } catch {
    return apiError(request, 'VALIDATION_ERROR', 'Invalid Telegram identity proof', 400);
  }
  if (!body || typeof body !== 'object' || Array.isArray(body) || typeof (body as { init_data?: unknown }).init_data !== 'string') {
    return apiError(request, 'VALIDATION_ERROR', 'Invalid Telegram identity proof', 400);
  }

  const botToken = process.env.TELEGRAM_BOT_TOKEN;
  if (!botToken || botToken.startsWith('SERVER_ONLY_PLACEHOLDER') || botToken.startsWith('REPLACE_')) {
    return apiError(request, 'INTERNAL_ERROR', 'Telegram identity linking is not configured', 500);
  }
  const identity = verifyTelegramInitData((body as { init_data: string }).init_data, botToken);
  if (!identity) return apiError(request, 'UNAUTHENTICATED', 'Telegram identity proof is invalid or expired', 401);

  const tokenHash = createHash('sha256').update(randomBytes(32)).digest('hex');
  const userClient = await createSupabaseServerClient();
  const { error: issueError } = await userClient.rpc('issue_telegram_pairing_token', {
    p_token_hash: tokenHash,
  });
  if (issueError) return apiError(request, 'FORBIDDEN', 'Telegram identity could not be linked to this account', 403);

  let adminClient;
  try {
    adminClient = createSupabaseAdminClient<TelegramLinkDatabase>();
  } catch {
    return apiError(request, 'INTERNAL_ERROR', 'Telegram identity linking is not configured', 500);
  }
  const { data: linkedUserId, error: consumeError } = await adminClient.rpc('consume_telegram_pairing', {
    p_token_hash: tokenHash,
    p_telegram_user_id: identity.telegramUserId,
    p_telegram_username: identity.username,
    p_first_name: identity.firstName,
    p_last_name: identity.lastName,
  });
  if (consumeError || linkedUserId !== userId) {
    return apiError(request, 'CONFLICT', 'This Telegram identity is already linked or could not be linked.', 409);
  }
  return success(request, { linked: true });
}
