const EMAIL_PATTERN = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const OTP_PATTERN = /^\d{6,12}$/;
const AUTH_API = '/auth/v1';
const VERIFY_EMAIL_PATH = `${AUTH_API}/verify`;

export function normalizeEmail(value) {
  if (typeof value !== 'string') return null;
  const email = value.trim().toLowerCase();
  return email.length <= 254 && EMAIL_PATTERN.test(email) ? email : null;
}

export function isValidOtp(value) {
  return typeof value === 'string' && OTP_PATTERN.test(value.trim());
}

export function createSupabaseAuth({ url, publishableKey, fetcher }) {
  if (
    !isProjectUrl(url) ||
    !isPublishableKey(publishableKey) ||
    typeof fetcher !== 'function'
  ) {
    throw new Error('Supabase public Auth configuration is incomplete.');
  }

  async function post(path, body, accessToken) {
    let response;
    try {
      response = await fetcher(`${url}${path}`, {
        method: 'POST',
        headers: {
          apikey: publishableKey,
          Authorization: `Bearer ${accessToken ?? publishableKey}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify(body),
      });
    } catch {
      return { ok: false, error: { kind: 'network' } };
    }

    let data;
    try {
      data = await response.json();
    } catch {
      return { ok: false, error: { kind: 'invalid_response' } };
    }

    if (!response.ok) {
      if (response.status === 429) {
        return { ok: false, error: { kind: 'rate_limited' } };
      }
      if (
        path === VERIFY_EMAIL_PATH &&
        (response.status === 400 || response.status === 422)
      ) {
        return { ok: false, error: { kind: 'invalid_code' } };
      }
      return { ok: false, error: { kind: 'provider_error' } };
    }

    return { ok: true, data };
  }

  return {
    requestEmailOtp(email, createUser = true) {
      return post(`${AUTH_API}/otp`, { email, create_user: createUser });
    },
    verifyEmailOtp(email, token) {
      return post(VERIFY_EMAIL_PATH, { email, token, type: 'email' });
    },
    resendEmailOtp(email, createUser = true) {
      return post(`${AUTH_API}/otp`, { email, create_user: createUser });
    },
    ensureProfile(accessToken) {
      return post('/rest/v1/rpc/ensure_authenticated_profile', {}, accessToken);
    },
    signOut(accessToken) {
      return post(`${AUTH_API}/logout?scope=local`, {}, accessToken);
    },
    refreshSession(refreshToken) {
      return post(`${AUTH_API}/token?grant_type=refresh_token`, {
        refresh_token: refreshToken,
      });
    },
  };
}

function isProjectUrl(value) {
  return (
    typeof value === 'string' &&
    /^https:\/\/[a-z0-9.-]+$/i.test(value) &&
    !value.includes('REPLACE_')
  );
}

function isPublishableKey(value) {
  return (
    typeof value === 'string' &&
    value.startsWith('sb_publishable_') &&
    value.length > 'sb_publishable_'.length
  );
}
