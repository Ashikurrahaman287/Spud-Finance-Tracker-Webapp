import { isValidOtp, normalizeEmail } from './supabase-auth.js';

const REGISTRATION_TTL_SECONDS = 3600;
const RATE_WINDOW_SECONDS = 3600;
const MAX_REGISTRATIONS_PER_WINDOW = 3;
const MAX_RESENDS_PER_WINDOW = 3;
const MAX_OTP_ATTEMPTS_PER_WINDOW = 5;

export function createRegistrationService({
  auth,
  pendingStore,
  identityStore,
  sessionStore,
  linkIdentity = async () => ({ ok: true }),
  resolveSession = async () => ({ authenticated: false }),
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
    const mode = input?.mode === 'login' ? 'login' : 'register';

    const pending = await pendingStore.get(telegramUserId);
    if (pending && pending.expiresAt > nowSeconds()) {
      return {
        status:
          pending.email === email && pending.mode === mode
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
    await pendingStore.save(telegramUserId, { email, mode, expiresAt });

    const result = await auth.requestEmailOtp(email, mode === 'register');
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

    const result = await auth.resendEmailOtp(pending.email, pending.mode !== 'login');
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

    const result = await auth.verifyEmailOtp(pending.email, input.code.trim());
    if (!result.ok) {
      if (result.error.kind === 'invalid_code')
        return { status: 'invalid_or_expired_code' };
      if (result.error.kind === 'rate_limited')
        return { status: 'rate_limited' };
      return { status: 'unavailable' };
    }

    const verifiedIdentity = identityFromAuthResponse(result.data);
    if (!verifiedIdentity) return { status: 'unavailable' };

    const existingLink = await identityStore.get(telegramUserId);
    if (
      existingLink &&
      existingLink.supabaseUserId !== verifiedIdentity.supabaseUserId
    ) {
      await auth.signOut(verifiedIdentity.accessToken);
      await clearPending(telegramUserId);
      return { status: 'login_required' };
    }

    const identityResult = await linkIdentity(
      telegramUserId,
      verifiedIdentity.accessToken,
      input?.initData,
    );
    if (!identityResult.ok) {
      await auth.signOut(verifiedIdentity.accessToken);
      await clearPending(telegramUserId);
      return identityResult.error?.kind === 'conflict'
        ? { status: 'login_required' }
        : { status: 'unavailable' };
    }

    const linked = await identityStore.link(
      telegramUserId,
      verifiedIdentity.supabaseUserId,
    );
    if (!linked) {
      await auth.signOut(verifiedIdentity.accessToken);
      await clearPending(telegramUserId);
      return { status: 'login_required' };
    }

    const profile = await auth.ensureProfile(verifiedIdentity.accessToken);
    await clearPending(telegramUserId);
    if (!profile.ok) {
      await auth.signOut(verifiedIdentity.accessToken);
      return { status: 'verified_profile_pending' };
    }

    const expiresAt = Number.isSafeInteger(result.data.expires_at)
      ? result.data.expires_at
      : nowSeconds() + Number(result.data.expires_in);
    if (
      typeof result.data.refresh_token !== 'string' ||
      !Number.isSafeInteger(expiresAt) ||
      expiresAt <= nowSeconds()
    ) {
      await auth.signOut(verifiedIdentity.accessToken);
      return { status: 'unavailable' };
    }

    try {
      await sessionStore.save(telegramUserId, {
        telegramUserId,
        supabaseUserId: verifiedIdentity.supabaseUserId,
        accessToken: verifiedIdentity.accessToken,
        refreshToken: result.data.refresh_token,
        expiresAt,
        updatedAt: nowSeconds(),
      });
    } catch {
      await auth.signOut(verifiedIdentity.accessToken);
      return { status: 'unavailable' };
    }
    return { status: 'authenticated' };
  }

  async function cancel(telegramUserId) {
    if (!isValidTelegramUserId(telegramUserId))
      return { status: 'invalid_request' };
    await clearPending(telegramUserId);
    return { status: 'cancelled' };
  }

  async function logout(telegramUserId) {
    if (!isValidTelegramUserId(telegramUserId))
      return { status: 'invalid_request' };
    await clearPending(telegramUserId);
    const resolved = await resolveSession(telegramUserId);
    const session = resolved.session ?? await sessionStore.get(telegramUserId);
    if (!session) return { status: 'logged_out' };
    const result = await auth.signOut(session.accessToken);
    await sessionStore.delete(telegramUserId);
    return result.ok ? { status: 'logged_out' } : { status: 'session_revocation_pending' };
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

  return { begin, resend, verify, cancel, logout };
}

function identityFromAuthResponse(data) {
  const userId = data?.user?.id;
  const accessToken = data?.access_token;

  if (
    typeof userId !== 'string' ||
    userId.length === 0 ||
    typeof accessToken !== 'string' ||
    accessToken.length === 0
  ) {
    return null;
  }

  return { supabaseUserId: userId, accessToken };
}

function isValidTelegramUserId(value) {
  return Number.isSafeInteger(value) && value > 0;
}
