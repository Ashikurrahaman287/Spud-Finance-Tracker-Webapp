import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import test from 'node:test';

import {
  createSupabaseAuth,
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

test('normalizes email and validates one-time codes', () => {
  assert.equal(normalizeEmail('  Person@Example.com '), 'person@example.com');
  assert.equal(normalizeEmail('bad email'), null);
  assert.equal(isValidOtp('12345678'), true);
  assert.equal(isValidOtp('123456'), false);
  assert.equal(isValidOtp('1234567'), false);
  assert.equal(isValidOtp('123456789'), false);
  assert.equal(isValidOtp('12345x'), false);
});

test('Telegram Mini App input requires exactly eight digits', async () => {
  const html = await readFile(new URL('../miniapp/index.html', import.meta.url), 'utf8');
  assert.match(html, /pattern="\[0-9\]\{8\}"/);
  assert.match(html, /maxlength="8"/);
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

test('email OTP uses the public Auth endpoint and supports new or existing users', async () => {
  let request;
  const auth = createSupabaseAuth({
    ...config,
    fetcher: async (url, options) => {
      request = { url, options };
      return makeResponse(200, {});
    },
  });

  const result = await auth.requestEmailOtp('person@example.com');

  assert.equal(result.ok, true);
  assert.equal(request.url, `${config.url}/auth/v1/otp`);
  assert.equal(request.options.headers.apikey, config.publishableKey);
  assert.equal(
    request.options.headers.Authorization,
    `Bearer ${config.publishableKey}`,
  );
  assert.deepEqual(JSON.parse(request.options.body), {
    email: 'person@example.com',
    create_user: true,
  });
  assert.equal('SUPABASE_SECRET_KEY' in request.options.headers, false);
});

test('existing-user login requests an OTP without enabling user creation', async () => {
  let request;
  const auth = createSupabaseAuth({
    ...config,
    fetcher: async (url, options) => {
      request = { url, options };
      return makeResponse(200, {});
    },
  });
  await auth.requestEmailOtp('person@example.com', false);
  await auth.resendEmailOtp('person@example.com', false);
  assert.deepEqual(JSON.parse(request.options.body), {
    email: 'person@example.com',
    create_user: false,
  });
});

test('verify and resend share the passwordless email OTP flow', async () => {
  const requests = [];
  const auth = createSupabaseAuth({
    ...config,
    fetcher: async (url, options) => {
      requests.push({ url, body: JSON.parse(options.body) });
      return makeResponse(200, {});
    },
  });

  await auth.verifyEmailOtp('person@example.com', '12345678');
  await auth.resendEmailOtp('person@example.com');

  assert.deepEqual(requests, [
    {
      url: `${config.url}/auth/v1/verify`,
      body: { email: 'person@example.com', token: '12345678', type: 'email' },
    },
    {
      url: `${config.url}/auth/v1/otp`,
      body: { email: 'person@example.com', create_user: true },
    },
  ]);
});

test('profile initialization and sign-out use the authenticated access token', async () => {
  const requests = [];
  const auth = createSupabaseAuth({
    ...config,
    fetcher: async (url, options) => {
      requests.push({ url, options });
      return makeResponse(200, {});
    },
  });

  await auth.ensureProfile('user-access');
  await auth.signOut('user-access');

  assert.equal(
    requests[0].url,
    `${config.url}/rest/v1/rpc/ensure_authenticated_profile`,
  );
  assert.equal(requests[0].options.headers.Authorization, 'Bearer user-access');
  assert.equal(requests[1].url, `${config.url}/auth/v1/logout?scope=local`);
  assert.equal(requests[1].options.headers.Authorization, 'Bearer user-access');
});

test('session refresh sends only the refresh token to the public Auth endpoint', async () => {
  let request;
  const auth = createSupabaseAuth({
    ...config,
    fetcher: async (url, options) => {
      request = { url, options };
      return makeResponse(200, { access_token: 'rotated-access' });
    },
  });
  await auth.refreshSession('refresh-token');
  assert.equal(request.url, `${config.url}/auth/v1/token?grant_type=refresh_token`);
  assert.deepEqual(JSON.parse(request.options.body), { refresh_token: 'refresh-token' });
  assert.equal(request.options.headers.Authorization, `Bearer ${config.publishableKey}`);
});

test('provider failures are sanitized and never return response details', async () => {
  const auth = createSupabaseAuth({
    ...config,
    fetcher: async () =>
      makeResponse(429, { message: 'sensitive provider detail' }),
  });

  const result = await auth.resendEmailOtp('person@example.com');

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
    await auth.requestEmailOtp('person@example.com'),
    {
      ok: false,
      error: { kind: 'network' },
    },
  );
});
