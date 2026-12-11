import assert from 'node:assert/strict';
import test from 'node:test';

import { createRegistrationService } from '../tgcloud/lib/registration-service.js';

function setup({
  authOverrides = {},
  allow = true,
  existingLink = null,
  now = 1000,
} = {}) {
  const pending = new Map();
  const sessions = new Map();
  const links = new Map(existingLink ? [[7, existingLink]] : []);
  const attempts = new Map();
  const calls = [];
  const lock = new Set();
  const auth = {
    signUp: async (...args) => {
      calls.push(['signUp', ...args]);
      return { ok: true, data: {} };
    },
    verifySignup: async (...args) => {
      calls.push(['verifySignup', ...args]);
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
    resendSignup: async (...args) => {
      calls.push(['resendSignup', ...args]);
      return { ok: true, data: {} };
    },
    ensureProfile: async () => ({ ok: true, data: {} }),
    ...authOverrides,
  };
  const service = createRegistrationService({
    auth,
    pendingStore: {
      get: async (id) => pending.get(id) ?? null,
      save: async (id, value) => pending.set(id, value),
      delete: async (id) => pending.delete(id),
    },
    sessionStore: {
      save: async (id, value) => sessions.set(id, value),
      delete: async (id) => sessions.delete(id),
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
    sessionService: {
      resolve: async (id) => ({
        authenticated: sessions.has(id),
        session: sessions.get(id),
      }),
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
    sessions,
    links,
    calls,
    lock,
    setNow: (value) => {
      now = value;
    },
  };
}

const validInput = {
  email: ' person@example.com ',
  password: 'Strong-Passphrase9',
};

test('new signup creates a temporary pending state without persisting the password', async () => {
  const state = setup();
  const result = await state.service.begin(7, validInput);

  assert.deepEqual(result, { status: 'verification_pending' });
  assert.deepEqual(state.pending.get(7), {
    email: 'person@example.com',
    expiresAt: 4600,
  });
  assert.equal(
    JSON.stringify(state.pending.get(7)).includes(validInput.password),
    false,
  );
  assert.deepEqual(state.calls[0], [
    'signUp',
    'person@example.com',
    validInput.password,
  ]);
});

test('invalid email and weak password never call Supabase', async () => {
  const state = setup();
  assert.deepEqual(
    await state.service.begin(7, { ...validInput, email: 'not-an-email' }),
    { status: 'invalid_email' },
  );
  assert.deepEqual(
    await state.service.begin(7, { ...validInput, password: 'weak' }),
    { status: 'weak_password' },
  );
  assert.equal(state.calls.length, 0);
});

test('existing-account signup response stays generic and does not inspect identity enumeration fields', async () => {
  const state = setup({
    authOverrides: {
      signUp: async () => ({
        ok: true,
        data: { user: { identities: [] }, session: null },
      }),
    },
  });

  assert.deepEqual(await state.service.begin(7, validInput), {
    status: 'verification_pending',
  });
});

test('repeated start for the same pending email does not create another signup', async () => {
  const state = setup();
  await state.service.begin(7, validInput);
  const result = await state.service.begin(7, validInput);

  assert.deepEqual(result, { status: 'verification_pending' });
  assert.equal(state.calls.filter(([name]) => name === 'signUp').length, 1);
});

test('a different email cannot replace an active registration without cancelling it', async () => {
  const state = setup();
  await state.service.begin(7, validInput);
  const result = await state.service.begin(7, {
    ...validInput,
    email: 'other@example.com',
  });

  assert.deepEqual(result, { status: 'registration_in_progress' });
  assert.equal(state.calls.filter(([name]) => name === 'signUp').length, 1);
});

test('invalid and expired OTPs share a generic response and do not persist a session', async () => {
  const state = setup({
    authOverrides: {
      verifySignup: async () => ({
        ok: false,
        error: { kind: 'invalid_code' },
      }),
    },
  });
  await state.service.begin(7, validInput);
  assert.deepEqual(await state.service.verify(7, { code: '123456' }), {
    status: 'invalid_or_expired_code',
  });
  assert.equal(state.sessions.has(7), false);

  state.setNow(5000);
  assert.deepEqual(await state.service.verify(7, { code: '123456' }), {
    status: 'registration_expired',
  });
  assert.equal(state.pending.has(7), false);
});

test('valid OTP binds the Telegram identity, stores only session tokens, and ensures the profile', async () => {
  const state = setup();
  await state.service.begin(7, validInput);
  const result = await state.service.verify(7, { code: '123456' });

  assert.deepEqual(result, { status: 'registered' });
  assert.deepEqual(state.links.get(7), { supabaseUserId: 'supabase-7' });
  assert.equal(state.sessions.get(7).refreshToken, 'refresh-7');
  assert.equal(state.pending.has(7), false);
  assert.equal(
    JSON.stringify(state.sessions.get(7)).includes(validInput.password),
    false,
  );
});

test('resend uses the pending email and handles provider rate limits', async () => {
  const state = setup();
  await state.service.begin(7, validInput);
  assert.deepEqual(await state.service.resend(7), {
    status: 'verification_pending',
  });
  assert.deepEqual(state.calls.at(-1), ['resendSignup', 'person@example.com']);

  const limited = setup({
    authOverrides: {
      resendSignup: async () => ({
        ok: false,
        error: { kind: 'rate_limited' },
      }),
    },
  });
  await limited.service.begin(7, validInput);
  assert.deepEqual(await limited.service.resend(7), { status: 'rate_limited' });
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
      verifySignup: async () => {
        verifyAttempts += 1;
        return { ok: false, error: { kind: 'invalid_code' } };
      },
    },
  });
  await state.service.begin(7, validInput);
  for (let attempt = 0; attempt < 5; attempt += 1) {
    await state.service.verify(7, { code: '123456' });
  }
  assert.deepEqual(await state.service.verify(7, { code: '123456' }), {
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

test('registration refuses a Telegram identity already bound to another account', async () => {
  const state = setup({ existingLink: { supabaseUserId: 'existing-account' } });

  assert.deepEqual(await state.service.begin(7, validInput), {
    status: 'login_required',
  });
  assert.equal(state.calls.length, 0);
});

test('Supabase failures clear pending registration without exposing provider details', async () => {
  const state = setup({
    authOverrides: {
      signUp: async () => ({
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
