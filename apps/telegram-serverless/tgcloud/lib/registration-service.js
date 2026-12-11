import {
  isStrongPassword,
  isValidOtp,
  normalizeEmail,
} from './supabase-auth.js';

const REGISTRATION_TTL_SECONDS = 3600;
const RATE_WINDOW_SECONDS = 3600;
const MAX_REGISTRATIONS_PER_WINDOW = 3;
const MAX_RESENDS_PER_WINDOW = 3;
const MAX_OTP_ATTEMPTS_PER_WINDOW = 5;

export function createRegistrationService({
  auth,
  pendingStore,
  sessionStore,
  identityStore,
  sessionService,
  allowAttempt,
  acquireRegistration,
  releaseRegistration,
  nowSeconds = () => Math.floor(Date.now() / 1000),
}) {
  async function begin(telegramUserId, input) {
    if (!isValidTelegramUserId(telegramUserId))
      return { status: 'invalid_request' };

    const email = normalizeEmail(input?.email);
    if (!email) return { status: 'invalid_email' };
    if (!isStrongPassword(input?.password)) return { status: 'weak_password' };

    const link = await identityStore.get(telegramUserId);
    if (link) return { status: 'login_required' };

    const currentSession = await sessionService.resolve(telegramUserId);
    if (currentSession.authenticated) return { status: 'already_registered' };

    const pending = await pendingStore.get(telegramUserId);
    if (pending && pending.expiresAt > nowSeconds()) {
      return {
        status:
          pending.email === email
            ? 'verification_pending'
            : 'registration_in_progress',
      };
    }
    if (pending) await clearPending(telegramUserId);

    if (
      !(await allowAttempt(
        `signup:${telegramUserId}`,
        MAX_REGISTRATIONS_PER_WINDOW,
        RATE_WINDOW_SECONDS,
      ))
    ) {
      return { status: 'rate_limited' };
    }
    if (
      !(await acquireRegistration(
        telegramUserId,
        email,
        REGISTRATION_TTL_SECONDS,
      ))
    ) {
      return { status: 'registration_in_progress' };
    }

    const expiresAt = nowSeconds() + REGISTRATION_TTL_SECONDS;
    await pendingStore.save(telegramUserId, { email, expiresAt });

    const result = await auth.signUp(email, input.password);
    if (!result.ok) {
      await clearPending(telegramUserId);
      return result.error.kind === 'rate_limited'
        ? { status: 'rate_limited' }
        : { status: 'unavailable' };
    }

    return { status: 'verification_pending' };
  }

  async function resend(telegramUserId) {
    const pending = await getActivePending(telegramUserId);
    if (!pending) return { status: 'registration_expired' };

    if (
      !(await allowAttempt(
        `resend:${telegramUserId}`,
        MAX_RESENDS_PER_WINDOW,
        RATE_WINDOW_SECONDS,
      ))
    ) {
      return { status: 'rate_limited' };
    }

    const result = await auth.resendSignup(pending.email);
    if (!result.ok) {
      return result.error.kind === 'rate_limited'
        ? { status: 'rate_limited' }
        : { status: 'unavailable' };
    }
    return { status: 'verification_pending' };
  }

  async function verify(telegramUserId, input) {
    if (!isValidOtp(input?.code)) return { status: 'invalid_code' };
    const pending = await getActivePending(telegramUserId);
    if (!pending) return { status: 'registration_expired' };

    if (
      !(await allowAttempt(
        `verify:${telegramUserId}`,
        MAX_OTP_ATTEMPTS_PER_WINDOW,
        RATE_WINDOW_SECONDS,
      ))
    ) {
      return { status: 'rate_limited' };
    }

    const result = await auth.verifySignup(pending.email, input.code.trim());
    if (!result.ok) {
      if (result.error.kind === 'invalid_code')
        return { status: 'invalid_or_expired_code' };
      if (result.error.kind === 'rate_limited')
        return { status: 'rate_limited' };
      return { status: 'unavailable' };
    }

    const session = sessionFromAuthResponse(
      telegramUserId,
      result.data,
      nowSeconds(),
    );
    if (!session) return { status: 'unavailable' };

    const existingLink = await identityStore.get(telegramUserId);
    if (
      existingLink &&
      existingLink.supabaseUserId !== session.supabaseUserId
    ) {
      await clearPending(telegramUserId);
      return { status: 'login_required' };
    }

    const linked = await identityStore.link(
      telegramUserId,
      session.supabaseUserId,
    );
    if (!linked) {
      await clearPending(telegramUserId);
      return { status: 'login_required' };
    }

    await sessionStore.save(telegramUserId, session);
    await clearPending(telegramUserId);

    const profile = await auth.ensureProfile(session.accessToken);
    return profile.ok
      ? { status: 'registered' }
      : { status: 'verified_profile_pending' };
  }

  async function cancel(telegramUserId) {
    if (!isValidTelegramUserId(telegramUserId))
      return { status: 'invalid_request' };
    await clearPending(telegramUserId);
    return { status: 'cancelled' };
  }

  async function getSessionStatus(telegramUserId) {
    if (!isValidTelegramUserId(telegramUserId))
      return { status: 'invalid_request' };
    const result = await sessionService.resolve(telegramUserId);
    if (!result.authenticated) return { status: 'signed_out' };

    const link = await identityStore.get(telegramUserId);
    if (!link || link.supabaseUserId !== result.session.supabaseUserId) {
      await sessionStore.delete(telegramUserId);
      return { status: 'signed_out' };
    }

    const profile = await auth.ensureProfile(result.session.accessToken);
    return profile.ok
      ? { status: 'signed_in' }
      : { status: 'profile_setup_pending' };
  }

  async function getActivePending(telegramUserId) {
    if (!isValidTelegramUserId(telegramUserId)) return null;
    const pending = await pendingStore.get(telegramUserId);
    if (!pending) return null;
    if (pending.expiresAt <= nowSeconds()) {
      await clearPending(telegramUserId);
      return null;
    }
    return pending;
  }

  async function clearPending(telegramUserId) {
    await pendingStore.delete(telegramUserId);
    await releaseRegistration(telegramUserId);
  }

  return { begin, resend, verify, cancel, getSessionStatus };
}

function sessionFromAuthResponse(telegramUserId, data, now) {
  const userId = data?.user?.id;
  const accessToken = data?.access_token;
  const refreshToken = data?.refresh_token;
  const expiresAt = Number.isSafeInteger(data?.expires_at)
    ? data.expires_at
    : now + Number(data?.expires_in);

  if (
    typeof userId !== 'string' ||
    userId.length === 0 ||
    typeof accessToken !== 'string' ||
    accessToken.length === 0 ||
    typeof refreshToken !== 'string' ||
    refreshToken.length === 0 ||
    !Number.isSafeInteger(expiresAt) ||
    expiresAt <= now
  ) {
    return null;
  }

  return {
    telegramUserId,
    supabaseUserId: userId,
    accessToken,
    refreshToken,
    expiresAt,
  };
}

function isValidTelegramUserId(value) {
  return Number.isSafeInteger(value) && value > 0;
}
