export const SUPABASE_URL = 'https://lxydtwjlxswybtaidifb.supabase.co';
export const SUPABASE_PUBLISHABLE_KEY = 'sb_publishable_AjcIQZ_9ohbwLIX9zmEjlA_lZjfS_87';
export const BACKEND_API_BASE_URL = 'https://spud-finance-tracker-webapp.vercel.app/';
export const TELEGRAM_MINI_APP_URL = 'https://t.me/SPUDFNCTRACKER_2026_BOT/SPUDFNC';

export function hasSupabasePublicConfig() {
  return (
    SUPABASE_URL.startsWith('https://') &&
    !SUPABASE_URL.includes('REPLACE_') &&
    SUPABASE_PUBLISHABLE_KEY.startsWith('sb_publishable_') &&
    !SUPABASE_PUBLISHABLE_KEY.includes('REPLACE_')
  );
}

export function hasBackendConfig() {
  if (!BACKEND_API_BASE_URL.startsWith('https://') || BACKEND_API_BASE_URL.includes('REPLACE_')) return false;
  try {
    const url = new URL(BACKEND_API_BASE_URL);
    return url.pathname === '/' && !url.search && !url.hash && !url.username && !url.password;
  } catch {
    return false;
  }
}

export function hasMiniAppUrl() {
  return (
    TELEGRAM_MINI_APP_URL.startsWith('https://app') &&
    TELEGRAM_MINI_APP_URL.endsWith('.tgcloud.ai/')
  );
}
