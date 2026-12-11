import { api, db, kv } from 'sdk';
import { eq } from 'sdk/db';

import { dispatchMessage } from '../lib/dispatch.js';
import { hasMiniAppUrl, TELEGRAM_MINI_APP_URL } from '../lib/public-config.js';
import { telegramPendingRegistrations } from '../schema.js';

export default async function (message) {
  await dispatchMessage(message, (params) => api.sendMessage(params), {
    miniAppUrl: hasMiniAppUrl() ? TELEGRAM_MINI_APP_URL : null,
    cancelRegistration: async (telegramUserId) => {
      await db
        .delete(telegramPendingRegistrations)
        .where(eq(telegramPendingRegistrations.telegramUserId, telegramUserId))
        .run();
      await kv.delete(`auth:registration-lock:${telegramUserId}`);
    },
  });
}
