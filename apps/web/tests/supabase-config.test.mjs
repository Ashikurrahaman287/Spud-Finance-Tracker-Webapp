import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
import typescript from 'typescript';

const webRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const supabaseRoot = path.resolve(webRoot, '..', '..', 'supabase');
const configPath = path.join(webRoot, 'src', 'lib', 'supabase', 'config.ts');
const source = await readFile(configPath, 'utf8');
const { outputText } = typescript.transpileModule(source, {
  compilerOptions: {
    module: typescript.ModuleKind.ESNext,
    target: typescript.ScriptTarget.ES2022,
  },
});
const configModuleUrl = `data:text/javascript;base64,${Buffer.from(outputText).toString('base64')}`;
const config = await import(configModuleUrl);
const instrumentationPath = path.join(webRoot, 'src', 'instrumentation.ts');
const instrumentationSource = await readFile(instrumentationPath, 'utf8');
const instrumentationJs = typescript.transpileModule(instrumentationSource, {
  compilerOptions: {
    module: typescript.ModuleKind.ESNext,
    target: typescript.ScriptTarget.ES2022,
  },
}).outputText.replace('"./lib/supabase/config"', JSON.stringify(configModuleUrl));
const instrumentationUrl = `data:text/javascript;base64,${Buffer.from(instrumentationJs).toString('base64')}`;
const instrumentation = await import(instrumentationUrl);

function setPublicEnvironment(values) {
  for (const name of [
    'NEXT_PUBLIC_SUPABASE_URL',
    'NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY',
    'NEXT_PUBLIC_SUPABASE_ANON_KEY',
    'NEXT_PUBLIC_APP_URL',
  ]) {
    if (Object.hasOwn(values, name)) process.env[name] = values[name];
    else delete process.env[name];
  }
}

test('publishable key takes precedence and legacy anon key is accepted as fallback', (t) => {
  t.after(() => setPublicEnvironment({}));
  setPublicEnvironment({
    NEXT_PUBLIC_SUPABASE_URL: 'https://project.supabase.co',
    NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY: 'sb_publishable_current',
    NEXT_PUBLIC_SUPABASE_ANON_KEY: 'legacy-anon',
  });
  assert.deepEqual(config.getSupabasePublicConfig(), {
    url: 'https://project.supabase.co',
    publishableKey: 'sb_publishable_current',
  });

  delete process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY;
  assert.deepEqual(config.getSupabasePublicConfig(), {
    url: 'https://project.supabase.co',
    publishableKey: 'legacy-anon',
  });
});

test('missing Supabase public config names the required alternatives', (t) => {
  t.after(() => setPublicEnvironment({}));
  setPublicEnvironment({});
  assert.throws(
    () => config.getSupabasePublicConfig(),
    /NEXT_PUBLIC_SUPABASE_URL.*NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY.*NEXT_PUBLIC_SUPABASE_ANON_KEY/,
  );
});

test('non-local Supabase URLs must use HTTPS', (t) => {
  t.after(() => setPublicEnvironment({}));
  setPublicEnvironment({
    NEXT_PUBLIC_SUPABASE_URL: 'http://project.example',
    NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY: 'public-key',
  });
  assert.throws(() => config.getSupabasePublicConfig(), /must use HTTPS/);
});

test('bearer token parser accepts only a single non-whitespace token', () => {
  assert.equal(config.getBearerAccessToken('Bearer eyJhbGciOi.test-token'), 'eyJhbGciOi.test-token');
  assert.equal(config.getBearerAccessToken('Basic credentials'), null);
  assert.equal(config.getBearerAccessToken('Bearer token with-spaces'), null);
  assert.equal(config.getBearerAccessToken(null), null);
});

test('canonical app URL must be an origin and uses the same-origin fallback when unset', (t) => {
  t.after(() => setPublicEnvironment({}));
  setPublicEnvironment({});
  assert.equal(config.getPublicAppUrl('https://preview.example'), 'https://preview.example');

  process.env.NEXT_PUBLIC_APP_URL = 'https://finance.example/path';
  assert.throws(() => config.validatePublicAppUrl(), /must be an HTTPS origin/);

  process.env.NEXT_PUBLIC_APP_URL = 'https://finance.example';
  assert.equal(config.getPublicAppUrl('https://preview.example'), 'https://finance.example');
});

test('local Supabase Magic Link email template sends the OTP expected by web login', async () => {
  const supabaseConfig = await readFile(path.join(supabaseRoot, 'config.toml'), 'utf8');
  const magicLinkTemplate = await readFile(path.join(supabaseRoot, 'templates', 'magic_link.html'), 'utf8');
  const magicLinkConfig = supabaseConfig.split('[auth.email.template.magic_link]')[1]?.split(/^\[/m)[0] ?? '';

  assert.match(magicLinkConfig, /content_path\s*=\s*"\.\/supabase\/templates\/magic_link\.html"/);
  assert.match(magicLinkTemplate, /\{\{\s*\.Token\s*\}\}/);
  assert.doesNotMatch(magicLinkTemplate, /ConfirmationURL|TokenHash/);
});

test('local Supabase confirmation template uses the configured eight-digit OTP', async () => {
  const supabaseConfig = await readFile(path.join(supabaseRoot, 'config.toml'), 'utf8');
  const confirmationTemplate = await readFile(
    path.join(supabaseRoot, 'templates', 'confirmation.html'),
    'utf8',
  );
  const emailConfig = supabaseConfig.split('[auth.email]')[1]?.split(/^\[/m)[0] ?? '';

  assert.match(emailConfig, /otp_length\s*=\s*8/);
  assert.match(confirmationTemplate, /\{\{\s*\.Token\s*\}\}/);
  assert.doesNotMatch(confirmationTemplate, /ConfirmationURL|TokenHash/);
});

test('Next server startup validates required config but build instrumentation does not', (t) => {
  const previousPhase = process.env.NEXT_PHASE;
  t.after(() => {
    setPublicEnvironment({});
    if (previousPhase === undefined) delete process.env.NEXT_PHASE;
    else process.env.NEXT_PHASE = previousPhase;
  });

  setPublicEnvironment({});
  process.env.NEXT_PHASE = 'phase-production-server';
  assert.throws(() => instrumentation.register(), /Supabase public configuration is incomplete/);

  process.env.NEXT_PHASE = 'phase-production-build';
  assert.doesNotThrow(() => instrumentation.register());
});