export type SupabasePublicConfig = {
  url: string;
  publishableKey: string;
};

function configuredPublicKey(value: string | undefined): string | null {
  const normalized = value?.trim();
  return normalized && !normalized.startsWith("REPLACE_") ? normalized : null;
}

export function getSupabasePublicConfig(): SupabasePublicConfig {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const publishableKey = process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY;
  const anonKey = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  const publicKey = configuredPublicKey(publishableKey) ?? configuredPublicKey(anonKey);

  if (!url || url.startsWith("REPLACE_") || !publicKey) {
    throw new Error(
      "Supabase public configuration is incomplete. Set NEXT_PUBLIC_SUPABASE_URL and either NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY or NEXT_PUBLIC_SUPABASE_ANON_KEY.",
    );
  }

  let parsedUrl: URL;
  try {
    parsedUrl = new URL(url);
  } catch {
    throw new Error("NEXT_PUBLIC_SUPABASE_URL must be a valid absolute URL.");
  }
  if (
    parsedUrl.protocol !== "https:" &&
    !(parsedUrl.protocol === "http:" && ["localhost", "127.0.0.1"].includes(parsedUrl.hostname))
  ) {
    throw new Error("NEXT_PUBLIC_SUPABASE_URL must use HTTPS outside local development.");
  }

  return { url: parsedUrl.origin, publishableKey: publicKey };
}

export function isSupabaseConfigured(): boolean {
  try {
    getSupabasePublicConfig();
    return true;
  } catch {
    return false;
  }
}

export function validatePublicAppUrl(): void {
  const appUrl = process.env.NEXT_PUBLIC_APP_URL;
  if (!appUrl) return;
  if (appUrl.startsWith("REPLACE_")) {
    throw new Error("NEXT_PUBLIC_APP_URL is still set to a placeholder value.");
  }

  let parsedUrl: URL;
  try {
    parsedUrl = new URL(appUrl);
  } catch {
    throw new Error("NEXT_PUBLIC_APP_URL must be a valid absolute URL origin.");
  }
  if (
    parsedUrl.pathname !== "/" ||
    parsedUrl.search ||
    parsedUrl.hash ||
    (parsedUrl.protocol !== "https:" &&
      !(parsedUrl.protocol === "http:" && ["localhost", "127.0.0.1"].includes(parsedUrl.hostname)))
  ) {
    throw new Error(
      "NEXT_PUBLIC_APP_URL must be an HTTPS origin (HTTP is allowed for localhost).",
    );
  }
}

export function getPublicAppUrl(fallbackOrigin: string): string {
  validatePublicAppUrl();
  return process.env.NEXT_PUBLIC_APP_URL?.trim().replace(/\/$/, "") || fallbackOrigin;
}

export function getBearerAccessToken(authorization: string | null): string | null {
  if (!authorization) return null;
  const match = /^Bearer ([^\s]+)$/i.exec(authorization);
  return match?.[1] ?? null;
}
