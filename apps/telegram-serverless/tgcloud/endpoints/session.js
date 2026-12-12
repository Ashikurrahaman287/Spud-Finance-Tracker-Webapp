import {
  createAuthRuntime,
  telegramUserIdFromContext,
} from '../lib/auth-runtime.js';

export default async function (_input, context) {
  const telegramUserId = telegramUserIdFromContext(context);
  if (!telegramUserId) return { status: 'unavailable' };

  const runtime = createAuthRuntime();
  if (!runtime) return { status: 'configuration_required' };

  const result = await runtime.resolveSession(telegramUserId);
  return { status: result.authenticated ? 'authenticated' : 'unauthenticated' };
}
