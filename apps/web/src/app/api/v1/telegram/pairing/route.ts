import { createHash, randomBytes } from 'node:crypto';
import { apiError, success } from '@/lib/api/response';
import { getAuthenticatedUserId } from '@/lib/api/session';
import { createSupabaseServerClient } from '@/lib/supabase/server';

export const dynamic = 'force-dynamic';

export async function POST(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId)
    return apiError(
      request,
      'UNAUTHENTICATED',
      'Authentication is required',
      401,
    );

  const token = randomBytes(32).toString('hex');
  const tokenHash = createHash('sha256').update(token).digest('hex');
  const supabase = await createSupabaseServerClient();
  const { error } = await supabase.rpc('issue_telegram_pairing_token', {
    p_token_hash: tokenHash,
  });
  if (error)
    return apiError(
      request,
      'INTERNAL_ERROR',
      'Telegram identity verification could not be prepared',
      500,
    );

  return success(request, { token, expires_in_seconds: 600 });
}
