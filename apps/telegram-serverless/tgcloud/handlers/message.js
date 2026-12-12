import { api, db, kv } from 'sdk';
import { eq } from 'sdk/db';

import { dispatchMessage } from '../lib/dispatch.js';
import { createAuthRuntime } from '../lib/auth-runtime.js';
import { hasMiniAppUrl, TELEGRAM_MINI_APP_URL } from '../lib/public-config.js';
import { claimTelegramUpdate } from '../lib/update-dedupe.js';
import { telegramPendingRegistrations } from '../schema.js';
import {
  cancelFinancialDraft,
  handleFinanceCommand,
  handleFinanceMessage,
} from '../lib/finance-runtime.js';

export default async function (message, context) {
  const updateId = context?.update?.update_id;
  if (!(await claimTelegramUpdate(updateId, kv))) return;

  const runtime = createAuthRuntime();
  const incoming = Number.isSafeInteger(updateId)
    ? { ...message, _updateId: updateId }
    : message;
  await dispatchMessage(incoming, (params) => api.sendMessage(params), {
    miniAppUrl: hasMiniAppUrl() ? TELEGRAM_MINI_APP_URL : null,
    cancelRegistration: async (telegramUserId) => {
      await db
        .delete(telegramPendingRegistrations)
        .where(eq(telegramPendingRegistrations.telegramUserId, telegramUserId))
        .run();
      await kv.delete(`auth:registration-lock:${telegramUserId}`);
    },
    cancelDraft: cancelFinancialDraft,
    logout: (telegramUserId) => runtime?.registration.logout(telegramUserId),
    handleFinanceCommand: (telegramUserId, command) =>
      handleFinanceCommand(telegramUserId, command, updateId ?? message.message_id),
    handleFinanceMessage: (telegramUserId, text) =>
      handleFinanceMessage(telegramUserId, text, updateId ?? message.message_id),
  });
}
