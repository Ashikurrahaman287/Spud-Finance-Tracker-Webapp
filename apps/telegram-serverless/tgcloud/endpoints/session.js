import {
  createAuthRuntime,
  telegramUserIdFromContext,
} from '../lib/auth-runtime.js';

export default async function (_input, context) {
  const telegramUserId = telegramUserIdFromContext(context);
  if (!telegramUserId) return { status: 'signed_out' };

  const runtime = createAuthRuntime();
  if (!runtime) return { status: 'configuration_required' };

  try {
    const result = await runtime.registration.getSessionStatus(telegramUserId);
    return { status: result.status };
  } catch {
    return { status: 'unavailable' };
  }
}
