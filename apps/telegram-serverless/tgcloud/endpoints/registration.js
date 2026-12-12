import {
  createAuthRuntime,
  telegramUserIdFromContext,
} from '../lib/auth-runtime.js';

export default async function (input, context) {
  const telegramUserId = telegramUserIdFromContext(context);
  if (!telegramUserId) return { status: 'unavailable' };

  const runtime = createAuthRuntime();
  if (!runtime) return { status: 'configuration_required' };

  try {
    switch (input?.action) {
      case 'begin':
        return await runtime.registration.begin(telegramUserId, {
          email: input.email,
          mode: input.mode,
        });
      case 'verify':
        return await runtime.registration.verify(telegramUserId, {
          code: input.code,
          initData: input.init_data,
        });
      case 'resend':
        return await runtime.registration.resend(telegramUserId);
      case 'cancel':
        return await runtime.registration.cancel(telegramUserId);
      case 'logout':
        return await runtime.registration.logout(telegramUserId);
      default:
        return { status: 'invalid_request' };
    }
  } catch {
    return { status: 'unavailable' };
  }
}
