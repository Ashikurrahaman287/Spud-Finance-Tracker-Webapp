import { fetch, kv } from 'sdk';

import { createBackendApi } from './backend-api.js';
import { createAuthRuntime } from './auth-runtime.js';
import { createFinanceWorkflows } from './finance-workflows.js';
import { createUserFlowLock } from './user-flow-lock.js';
import {
  BACKEND_API_BASE_URL,
  hasBackendConfig,
  hasSupabasePublicConfig,
  SUPABASE_PUBLISHABLE_KEY,
} from './public-config.js';

function createRuntime() {
  if (!hasBackendConfig() || !hasSupabasePublicConfig()) return null;
  const authRuntime = createAuthRuntime();
  if (!authRuntime) return null;

  const api = createBackendApi({
    baseUrl: BACKEND_API_BASE_URL,
    publishableKey: SUPABASE_PUBLISHABLE_KEY,
    fetcher: fetch,
    resolveSession: (telegramUserId) => authRuntime.resolveSession(telegramUserId),
  });
  const workflows = createFinanceWorkflows({
    api,
    drafts: {
      get: (telegramUserId) => kv.get(`draft:${telegramUserId}`),
      save: (telegramUserId, draft, ttl) => kv.set(`draft:${telegramUserId}`, draft, { ttl }),
      delete: (telegramUserId) => kv.delete(`draft:${telegramUserId}`),
    },
  });
  return workflows;
}

export async function handleFinanceCommand(telegramUserId, command, updateId) {
  const workflows = createRuntime();
  if (!workflows) return 'Finance Tracker is not configured for this bot. Try again later.';
  try {
    const withLock = createUserFlowLock(kv);
    const locked = await withLock(telegramUserId, () =>
      workflows.handleCommand(telegramUserId, command, updateId),
    );
    return locked.acquired
      ? locked.result
      : 'Another finance request is being processed. Try again shortly.';
  } catch {
    return 'Finance Tracker could not complete that request. Try again shortly.';
  }
}

export async function handleFinanceMessage(telegramUserId, text, updateId) {
  const workflows = createRuntime();
  if (!workflows) return null;
  try {
    const withLock = createUserFlowLock(kv);
    const locked = await withLock(telegramUserId, () =>
      workflows.handleMessage(telegramUserId, text, updateId),
    );
    return locked.acquired
      ? locked.result
      : 'Another finance request is being processed. Try again shortly.';
  } catch {
    return 'Finance Tracker could not complete that step. Your draft is still available; retry or use /cancel.';
  }
}

export function cancelFinancialDraft(telegramUserId) {
  const withLock = createUserFlowLock(kv);
  return withLock(telegramUserId, () => kv.delete(`draft:${telegramUserId}`))
    .then((locked) => locked.acquired ? 'cancelled' : 'busy');
}
