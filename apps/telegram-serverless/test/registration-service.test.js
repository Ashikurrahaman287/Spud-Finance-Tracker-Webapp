import assert from 'node:assert/strict';
import test from 'node:test';

import { createRegistrationService } from '../tgcloud/lib/registration-service.js';

function setup({
  authOverrides = {},
  allow = true,
  existingLink = null,
  linkIdentityResult = { ok: true },
  now = 1000,
} = {}) {
  const pending = new Map();
  const links = new Map(existingLink ? [[7, existingLink]] : []);
  const sessions = new Map();
  const attempts = new Map();
  const calls = [];
  const lock = new Set();
  const auth = {
    requestEmailOtp: async (...args) => {
      calls.push(['requestEmailOtp', ...args]);
      return { ok: true, data: {} };
    },
    verifyEmailOtp: async (...args) => {
      calls.push(['verifyEmailOtp', ...args]);
      return {
        ok: true,
        data: {
          user: { id: 'supabase-7' },
          access_token: 'access-7',
          refresh_token: 'refresh-7',
          expires_in: 3600,
        },
      };
    },
    resendEmailOtp: async (...args) => {
      calls.push(['resendEmailOtp', ...args]);
      return { ok: true, data: {} };
    },
    ensureProfile: async (...args) => {
      calls.push(['ensureProfile', ...args]);
      return { ok: true, data: {} };
    },
    signOut: async (...args) => {
      calls.push(['signOut', ...args]);
      return { ok: true, data: {} };
    },
    ...authOverrides,
  };
  const service = createRegistrationService({
    auth,
    pendingStore: {
      get: async (id) => pending.get(id) ?? null,
      save: async (id, value) => pending.set(id, value),
      delete: async (id) => pending.delete(id),
    },
    identityStore: {
      get: async (id) => links.get(id) ?? null,
      link: async (id, supabaseUserId) => {
        const current = links.get(id);
        if (current && current.supabaseUserId !== supabaseUserId) return false;
        links.set(id, { supabaseUserId });
        return true;
      },
    },
    linkIdentity: async (...args) => {
      calls.push(['linkIdentity', ...args]);
      return linkIdentityResult;
    },
    sessionStore: {
      get: async (id) => sessions.get(id) ?? null,
      save: async (id, value) => sessions.set(id, value),
      delete: async (id) => sessions.delete(id),
    },
    allowAttempt: async (key, limit) => {
      const count = (attempts.get(key) ?? 0) + 1;
      attempts.set(key, count);
      return allow && count <= limit;
    },
    acquireRegistration: async (id) => {
      if (lock.has(id)) return false;
      lock.add(id);
      return true;
    },
    releaseRegistration: async (id) => lock.delete(id),
    nowSeconds: () => now,
  });

  return {
    service,
    pending,
    links,
    sessions,
    calls,
    lock,
    setNow: (value) => {
      now = value;
    },
  };
}

const validInput = {
  email: ' person@example.com ',
};

test('email OTP request creates temporary pending state without password data', async () => {
  const state = setup();
  const result = await state.service.begin(7, validInput);

  assert.deepEqual(result, { status: 'verification_pending' });
  assert.deepEqual(state.pending.get(7), {
    email: 'person@example.com',
    mode: 'register',
    expiresAt: 4600,
  });
  assert.deepEqual(state.calls[0], ['requestEmailOtp', 'person@example.com', true]);
  assert.equal(JSON.stringify(state.pending.get(7)).includes('password'), false);
});

test('invalid email never calls Supabase', async () => {
  const state = setup();
  assert.deepEqual(
    await state.service.begin(7, { ...validInput, email: 'not-an-email' }),
    { status: 'invalid_email' },
  );
  assert.equal(state.calls.length, 0);
});

test('existing-account signup response stays generic and does not inspect identity enumeration fields', async () => {
  const state = setup({
    authOverrides: {
      requestEmailOtp: async () => ({
        ok: true,
        data: { user: { identities: [] }, session: null },
      }),
    },
  });

  assert.deepEqual(await state.service.begin(7, validInput), {
    status: 'verification_pending',
  });
});

test('repeated start for the same pending email does not request another OTP', async () => {
  const state = setup();
  await state.service.begin(7, validInput);
  const result = await state.service.begin(7, validInput);

  assert.deepEqual(result, { status: 'verification_pending' });
  assert.equal(state.calls.filter(([name]) => name === 'requestEmailOtp').length, 1);
});

test('a different email cannot replace an active OTP request without cancelling it', async () => {
  const state = setup();
  await state.service.begin(7, validInput);
  const result = await state.service.begin(7, {
    ...validInput,
    email: 'other@example.com',
  });

  assert.deepEqual(result, { status: 'registration_in_progress' });
  assert.equal(state.calls.filter(([name]) => name === 'requestEmailOtp').length, 1);
});

test('invalid and expired OTPs share a generic response and do not associate an identity', async () => {
  const state = setup({
    authOverrides: {
      verifyEmailOtp: async () => ({
        ok: false,
        error: { kind: 'invalid_code' },
      }),
    },
  });
  await state.service.begin(7, validInput);
  assert.deepEqual(await state.service.verify(7, { code: '12345678' }), {
    status: 'invalid_or_expired_code',
  });
  assert.equal(state.links.has(7), false);

  state.setNow(5000);
  assert.deepEqual(await state.service.verify(7, { code: '12345678' }), {
    status: 'registration_expired',
  });
  assert.equal(state.pending.has(7), false);
});

test('valid signup OTP links Telegram to Supabase and persists the Supabase session', async () => {
  const state = setup();
  await state.service.begin(7, validInput);
  const result = await state.service.verify(7, { code: '12345678', initData: 'signed-init-data' });

  assert.deepEqual(result, { status: 'authenticated' });
  assert.deepEqual(state.calls.find(([name]) => name === 'linkIdentity'), [
    'linkIdentity', 7, 'access-7', 'signed-init-data',
  ]);
  assert.deepEqual(state.links.get(7), { supabaseUserId: 'supabase-7' });
  assert.equal(state.pending.has(7), false);
  assert.deepEqual(state.sessions.get(7), {
    telegramUserId: 7,
    supabaseUserId: 'supabase-7',
    accessToken: 'access-7',
    refreshToken: 'refresh-7',
    expiresAt: 4600,
    updatedAt: 1000,
  });
  assert.deepEqual(
    state.calls.filter(([name]) => name === 'ensureProfile'),
    [['ensureProfile', 'access-7']],
  );
  assert.equal(state.calls.some(([name]) => name === 'signOut'), false);
  assert.equal(JSON.stringify(state.pending).includes('access-7'), false);
});

test('resend requests a fresh OTP for the pending email and handles rate limits', async () => {
  const state = setup();
  await state.service.begin(7, validInput);
  assert.deepEqual(await state.service.resend(7), {
    status: 'verification_pending',
  });
  assert.deepEqual(state.calls.at(-1), ['resendEmailOtp', 'person@example.com', true]);

  const limited = setup({
    authOverrides: {
      resendEmailOtp: async () => ({
        ok: false,
        error: { kind: 'rate_limited' },
      }),
    },
  });
  await limited.service.begin(7, validInput);
  assert.deepEqual(await limited.service.resend(7), { status: 'rate_limited' });
});

test('login requests OTP without creating a user and preserves mode on resend', async () => {
  const state = setup();
  await state.service.begin(7, { ...validInput, mode: 'login' });

  assert.equal(state.pending.get(7).mode, 'login');
  assert.deepEqual(state.calls[0], ['requestEmailOtp', 'person@example.com', false]);
  await state.service.resend(7);
  assert.deepEqual(state.calls.at(-1), ['resendEmailOtp', 'person@example.com', false]);
});

test('logout revokes and deletes a persisted Supabase session', async () => {
  const state = setup();
  await state.service.begin(7, validInput);
  await state.service.verify(7, { code: '12345678' });

  assert.deepEqual(await state.service.logout(7), { status: 'logged_out' });
  assert.equal(state.sessions.has(7), false);
  assert.deepEqual(state.calls.at(-1), ['signOut', 'access-7']);
});

test('resend rate limiting blocks repeated attempts', async () => {
  const state = setup();
  await state.service.begin(7, validInput);
  await state.service.resend(7);
  await state.service.resend(7);
  await state.service.resend(7);
  assert.deepEqual(await state.service.resend(7), { status: 'rate_limited' });
});

test('OTP verification rate limiting prevents additional guesses', async () => {
  let verifyAttempts = 0;
  const state = setup({
    authOverrides: {
      verifyEmailOtp: async () => {
        verifyAttempts += 1;
        return { ok: false, error: { kind: 'invalid_code' } };
      },
    },
  });
  await state.service.begin(7, validInput);
  for (let attempt = 0; attempt < 5; attempt += 1) {
    await state.service.verify(7, { code: '12345678' });
  }
  assert.deepEqual(await state.service.verify(7, { code: '12345678' }), {
    status: 'rate_limited',
  });
  assert.equal(verifyAttempts, 5);
});

test('cancel and abandoned registration clear pending data', async () => {
  const state = setup();
  await state.service.begin(7, validInput);
  assert.deepEqual(await state.service.cancel(7), { status: 'cancelled' });
  assert.equal(state.pending.has(7), false);
  assert.equal(state.lock.has(7), false);

  await state.service.begin(7, validInput);
  state.setNow(4600);
  assert.deepEqual(await state.service.resend(7), {
    status: 'registration_expired',
  });
  assert.equal(state.pending.has(7), false);
});

test('verified OTP cannot overwrite a Telegram identity bound to another account', async () => {
  const state = setup({ existingLink: { supabaseUserId: 'existing-account' } });

  assert.deepEqual(await state.service.begin(7, validInput), {
    status: 'verification_pending',
  });
  assert.deepEqual(await state.service.verify(7, { code: '12345678' }), {
    status: 'login_required',
  });
  assert.deepEqual(state.links.get(7), { supabaseUserId: 'existing-account' });
  assert.equal(
    state.calls.some(([name]) => name === 'signOut'),
    true,
  );
});

test('Telegram identity link conflicts revoke the OTP session and do not persist a login session', async () => {
  const state = setup({
    linkIdentityResult: { ok: false, error: { kind: 'conflict' } },
  });
  await state.service.begin(7, validInput);
  assert.deepEqual(await state.service.verify(7, { code: '12345678', initData: 'signed-init-data' }), {
    status: 'login_required',
  });
  assert.equal(state.sessions.has(7), false);
  assert.equal(state.calls.some(([name]) => name === 'signOut'), true);
});

test('Supabase failures clear pending registration without exposing provider details', async () => {
  const state = setup({
    authOverrides: {
      requestEmailOtp: async () => ({
        ok: false,
        error: { kind: 'provider_error', detail: 'secret detail' },
      }),
    },
  });

  assert.deepEqual(await state.service.begin(7, validInput), {
    status: 'unavailable',
  });
  assert.equal(state.pending.has(7), false);
});
