import assert from 'node:assert/strict';
import test from 'node:test';

import {
  createSupabaseAuth,
  isStrongPassword,
  isValidOtp,
  normalizeEmail,
} from '../tgcloud/lib/supabase-auth.js';

const config = {
  url: 'https://spud-example.supabase.co',
  publishableKey: 'sb_publishable_example_key',
};

function makeResponse(status, data) {
  return { ok: status >= 200 && status < 300, status, json: async () => data };
}

test('normalizes email and enforces the existing password policy', () => {
  assert.equal(normalizeEmail('  Person@Example.com '), 'person@example.com');
  assert.equal(normalizeEmail('bad email'), null);
  assert.equal(isStrongPassword('Valid-Passphrase9'), true);
  assert.equal(isStrongPassword('short'), false);
  assert.equal(isStrongPassword('alllowercase123!'), false);
  assert.equal(isValidOtp('123456'), true);
  assert.equal(isValidOtp('12345x'), false);
});

test('fails closed when the public project configuration is missing', () => {
  assert.throws(
    () =>
      createSupabaseAuth({
        url: 'REPLACE_URL',
        publishableKey: '',
        fetcher: async () => {},
      }),
    /configuration is incomplete/,
  );
});

test('signup uses the public Auth endpoint and never adds service credentials', async () => {
  let request;
  const auth = createSupabaseAuth({
    ...config,
    fetcher: async (url, options) => {
      request = { url, options };
      return makeResponse(200, { user: { id: 'auth-user-id' }, session: null });
    },
  });

  const result = await auth.signUp('person@example.com', 'Valid-Passphrase9');

  assert.equal(result.ok, true);
  assert.equal(request.url, `${config.url}/auth/v1/signup`);
  assert.equal(request.options.headers.apikey, config.publishableKey);
  assert.equal(
    request.options.headers.Authorization,
    `Bearer ${config.publishableKey}`,
  );
  assert.deepEqual(JSON.parse(request.options.body), {
    email: 'person@example.com',
    password: 'Valid-Passphrase9',
  });
  assert.equal('SUPABASE_SECRET_KEY' in request.options.headers, false);
});

test('verify uses Supabase signup OTP semantics and resend uses signup mode', async () => {
  const requests = [];
  const auth = createSupabaseAuth({
    ...config,
    fetcher: async (url, options) => {
      requests.push({ url, body: JSON.parse(options.body) });
      return makeResponse(200, {});
    },
  });

  await auth.verifySignup('person@example.com', '123456');
  await auth.resendSignup('person@example.com');

  assert.deepEqual(requests, [
    {
      url: `${config.url}/auth/v1/verify`,
      body: { email: 'person@example.com', token: '123456', type: 'signup' },
    },
    {
      url: `${config.url}/auth/v1/resend`,
      body: { email: 'person@example.com', type: 'signup' },
    },
  ]);
});

test('refresh rotates via the Auth endpoint and profile setup uses the user access token', async () => {
  const requests = [];
  const auth = createSupabaseAuth({
    ...config,
    fetcher: async (url, options) => {
      requests.push({ url, options });
      return makeResponse(200, {
        access_token: 'fresh-access',
        refresh_token: 'rotated-refresh',
      });
    },
  });

  await auth.refresh('old-refresh');
  await auth.ensureProfile('user-access');

  assert.equal(
    requests[0].url,
    `${config.url}/auth/v1/token?grant_type=refresh_token`,
  );
  assert.deepEqual(JSON.parse(requests[0].options.body), {
    refresh_token: 'old-refresh',
  });
  assert.equal(
    requests[1].url,
    `${config.url}/rest/v1/rpc/ensure_authenticated_profile`,
  );
  assert.equal(requests[1].options.headers.Authorization, 'Bearer user-access');
});

test('provider failures are sanitized and never return response details', async () => {
  const auth = createSupabaseAuth({
    ...config,
    fetcher: async () =>
      makeResponse(429, { message: 'sensitive provider detail' }),
  });

  const result = await auth.resendSignup('person@example.com');

  assert.deepEqual(result, { ok: false, error: { kind: 'rate_limited' } });
  assert.doesNotMatch(JSON.stringify(result), /sensitive provider detail/);
});

test('network failures are sanitized', async () => {
  const auth = createSupabaseAuth({
    ...config,
    fetcher: async () => {
      throw new Error('private request payload');
    },
  });

  assert.deepEqual(
    await auth.signUp('person@example.com', 'Valid-Passphrase9'),
    {
      ok: false,
      error: { kind: 'network' },
    },
  );
});
