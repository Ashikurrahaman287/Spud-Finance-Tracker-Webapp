import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import test from 'node:test';

const webRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const sourceRoot = path.join(webRoot, 'src');

async function source(relativePath) {
  return readFile(path.join(sourceRoot, relativePath), 'utf8');
}

test('pairing separates invalid tokens, account conflicts, and RPC failures', async () => {
  const route = await source('app/api/internal/bot/v1/pair/route.ts');

  assert.match(route, /consume_telegram_pairing/);
  assert.match(route, /error\?\.code === 'P0002'/);
  assert.match(route, /error\?\.code === '23505'/);
  assert.match(route, /'INTERNAL_ERROR'.*'Telegram account linking could not be completed'/s);
  assert.match(route, /typeof data !== 'string'.*UUID_PATTERN\.test\(data\)/s);
  assert.doesNotMatch(
    route,
    /if \(error\)\s*return apiError\(\s*request,\s*'CONFLICT',\s*'Pairing token is invalid/s,
  );
});

test('bot transaction API requires the persisted transaction result shape', async () => {
  const route = await source('app/api/internal/bot/v1/transactions/route.ts');

  assert.match(route, /bot_post_income_expense/);
  assert.match(route, /data\.transaction_id/);
  assert.match(route, /typeof data\.duplicate === 'boolean'/);
  assert.match(route, /'The backend could not confirm that the transaction was recorded'/);
});

test('transaction history loads on entry and refreshes the selected workspace', async () => {
  const history = await source('components/transactions/transaction-history.tsx');
  const route = await source('app/api/v1/transactions/route.ts');

  assert.match(history, /initialLoadCompleted/);
  assert.match(history, /void load\(\)/);
  assert.match(history, /finance:transactions-updated/);
  assert.match(history, /params\.set\("workspace_id", workspaceId\)/);
  assert.match(history, /cache: "no-store"/);
  assert.match(route, /searchParams\.get\("workspace_id"\)/);
  assert.match(route, /\.eq\("workspace_id", workspaceId\)/);
  assert.match(route, /\.eq\("workspace_id", membership\.workspace_id\)/);
});

test('Telegram identity connects through same-email OTP without a manual link command or code UI', async () => {
  const botHealth = await readFile(
    path.join(
      webRoot,
      '..',
      'bot',
      'src',
      'finance_tracker_bot',
      'routers',
      'health.py',
    ),
    'utf8',
  );
  const settings = await source('components/settings/settings-form.tsx');

  assert.doesNotMatch(botHealth, /Command\(["']link["']/);
  assert.doesNotMatch(botHealth, /BotCommand\(command=["']link["']/);
  assert.match(botHealth, /same email address/);
  assert.doesNotMatch(
    settings,
    /<code>\/link|send\s+\/link|pairing code|Generate Telegram pairing code/i,
  );
  assert.match(settings, /\/login/);
  assert.doesNotMatch(settings, /api\/v1\/telegram\/pairing/);
});

test('Telegram financial context and web history use the same authenticated workspace records', async () => {
  const botApi = await readFile(
    path.join(
      webRoot,
      '..',
      'bot',
      'src',
      'finance_tracker_bot',
      'services',
      'api_client.py',
    ),
    'utf8',
  );
  const botSummary = await source('app/api/internal/bot/v1/summary/route.ts');
  const botTransactions = await source('app/api/internal/bot/v1/transactions/route.ts');
  const dashboardRoute = await source('app/api/v1/dashboard/route.ts');
  const historyRoute = await source('app/api/v1/transactions/route.ts');

  assert.match(botApi, /\/api\/internal\/bot\/v1\/summary/);
  assert.match(botApi, /\/api\/internal\/bot\/v1\/transactions/);
  assert.match(botSummary, /bot_get_financial_summary/);
  assert.match(botTransactions, /bot_post_income_expense/);
  assert.match(dashboardRoute, /getAuthenticatedUserId/);
  assert.match(historyRoute, /getAuthenticatedUserId/);
  assert.match(historyRoute, /\.eq\("workspace_id", membership\.workspace_id\)/);
});

test('Telegram activity reports are HMAC-authenticated, paginated, and identity-scoped', async () => {
  const route = await source('app/api/internal/bot/v1/activity/route.ts');
  const migration = await readFile(
    path.join(webRoot, '..', '..', 'supabase', 'migrations', '20261214000100_telegram_financial_activity_reports.sql'),
    'utf8',
  );
  const botApi = await readFile(
    path.join(
      webRoot,
      '..',
      'bot',
      'src',
      'finance_tracker_bot',
      'services',
      'api_client.py',
    ),
    'utf8',
  );

  assert.match(route, /authenticateBotRequest\(request\)/);
  assert.match(route, /bot_get_financial_activity/);
  assert.match(route, /MAX_OFFSET = 50_000/);
  assert.match(route, /MAX_PAGE_SIZE = 250/);
  assert.match(route, /isValidMonthStart/);
  assert.match(migration, /private\.resolve_telegram_workspace\(p_telegram_user_id, false\)/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.bot_get_financial_activity[\s\S]*TO service_role/);
  assert.match(migration, /'closing_balance_minor'/);
  assert.match(migration, /'net_cash_flow_minor'/);
  assert.match(botApi, /snapshot_at/);
  assert.match(botApi, /Financial activity changed while the report was loading/);
  assert.doesNotMatch(route, /workspace_id|supabase_user_id/);
});

test('monthly report command offers PDF/XLSX and uses private in-memory exports', async () => {
  const router = await readFile(
    path.join(
      webRoot,
      '..',
      'bot',
      'src',
      'finance_tracker_bot',
      'routers',
      'monthly_reports.py',
    ),
    'utf8',
  );
  const reportService = await readFile(
    path.join(
      webRoot,
      '..',
      'bot',
      'src',
      'finance_tracker_bot',
      'services',
      'financial_reports.py',
    ),
    'utf8',
  );
  const health = await readFile(
    path.join(
      webRoot,
      '..',
      'bot',
      'src',
      'finance_tracker_bot',
      'routers',
      'health.py',
    ),
    'utf8',
  );

  assert.match(router, /Command\("month"/);
  assert.match(router, /monthly:pdf/);
  assert.match(router, /monthly:xlsx/);
  assert.match(router, /BufferedInputFile/);
  assert.match(router, /chat\.type != "private"/);
  assert.match(reportService, /workbook\.create_sheet\("Transactions"\)/);
  assert.match(reportService, /SimpleDocTemplate/);
  assert.match(health, /BotCommand\(command="month"/);
  assert.match(health, /Command\("l7"/);
  assert.doesNotMatch(health, /Command\("l7\."/);
});
