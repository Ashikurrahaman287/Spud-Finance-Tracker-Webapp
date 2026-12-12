export const SUPABASE_URL = 'REPLACE_WITH_HOSTED_SUPABASE_HTTPS_URL';
export const SUPABASE_PUBLISHABLE_KEY = 'REPLACE_WITH_SUPABASE_PUBLISHABLE_KEY';
export const BACKEND_API_BASE_URL = 'REPLACE_WITH_VERCEL_HTTPS_ORIGIN';
export const TELEGRAM_MINI_APP_URL = 'REPLACE_WITH_TGCLOUD_MINI_APP_URL';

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
