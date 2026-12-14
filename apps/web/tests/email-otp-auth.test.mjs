import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
import test from "node:test";
import typescript from "typescript";

const webRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const helperPath = path.join(
  webRoot,
  "src",
  "lib",
  "supabase",
  "email-otp.ts",
);
const helperSource = await readFile(helperPath, "utf8");
const { outputText } = typescript.transpileModule(helperSource, {
  compilerOptions: {
    module: typescript.ModuleKind.ESNext,
    target: typescript.ScriptTarget.ES2022,
  },
});
const helperUrl = `data:text/javascript;base64,${Buffer.from(outputText).toString("base64")}`;
const helper = await import(helperUrl);

test("email and OTP validators enforce the configured manual-code format", () => {
  assert.equal(helper.normalizeEmail(" User@Example.COM "), "user@example.com");
  assert.equal(helper.isValidEmail("user@example.com"), true);
  assert.equal(helper.isValidEmail("not-an-email"), false);
  assert.equal(helper.isValidOtp("12345678"), true);
  assert.equal(helper.isValidOtp("123456"), false);
  assert.equal(helper.isValidOtp("12345"), false);
  assert.equal(helper.isValidOtp("1234567"), false);
  assert.equal(helper.isValidOtp("123456789"), false);
});

test("email verification input accepts eight-digit codes", async () => {
  const componentSource = await readFile(
    path.join(webRoot, "src", "components", "auth", "email-otp-auth-form.tsx"),
    "utf8",
  );
  assert.match(componentSource, /maxLength=\{8\}/);
});

test("OTP requests distinguish registration from login account creation", async () => {
  let requestArgs;
  const supabase = {
    auth: {
      signInWithOtp: async (args) => {
        requestArgs = args;
        return { error: null };
      },
    },
  };

  await helper.requestEmailOtp(supabase, "user@example.com", true);
  assert.deepEqual(requestArgs, {
    email: "user@example.com",
    options: { shouldCreateUser: true },
  });

  await helper.requestEmailOtp(supabase, "user@example.com", false);
  assert.deepEqual(requestArgs, {
    email: "user@example.com",
    options: { shouldCreateUser: false },
  });
});

test("OTP verification uses the native email code method", async () => {
  let verifyArgs;
  const supabase = {
    auth: {
      verifyOtp: async (args) => {
        verifyArgs = args;
        return {
          data: { user: { id: "user-id" }, session: { access_token: "token" } },
          error: null,
        };
      },
    },
  };

  const result = await helper.verifyEmailOtp(
    supabase,
    "user@example.com",
    "12345678",
  );
  assert.deepEqual(verifyArgs, {
    email: "user@example.com",
    token: "12345678",
    type: "email",
  });
  assert.equal(result.data.user.id, "user-id");
});

test("authentication source contains no password-authentication calls", async () => {
  const componentSource = await readFile(
    path.join(webRoot, "src", "components", "auth", "email-otp-auth-form.tsx"),
    "utf8",
  );
  const cssSource = await readFile(
    path.join(webRoot, "src", "app", "globals.css"),
    "utf8",
  );

  assert.doesNotMatch(
    componentSource,
    /\bsignInWithPassword\b|\bresetPasswordForEmail\b|\bpassword\b/i,
  );
  assert.doesNotMatch(cssSource, /auth-password-control|password-visibility/i);
});

test("bot pairing route preserves unique Telegram-to-Supabase linking", async () => {
  const pairRoute = await readFile(
    path.join(
      webRoot,
      "src",
      "app",
      "api",
      "internal",
      "bot",
      "v1",
      "pair",
      "route.ts",
    ),
    "utf8",
  );
  const statusRoute = await readFile(
    path.join(
      webRoot,
      "src",
      "app",
      "api",
      "internal",
      "bot",
      "v1",
      "status",
      "route.ts",
    ),
    "utf8",
  );

  assert.match(pairRoute, /consume_telegram_pairing/);
  assert.match(pairRoute, /error\?\.code === ['"]P0002['"]/);
  assert.match(pairRoute, /error\?\.code === ['"]23505['"]/);
  assert.match(
    pairRoute,
    /This Telegram account or Supabase account is already linked to another account/,
  );
  assert.match(pairRoute, /'INTERNAL_ERROR'.*'Telegram account linking could not be completed'/s);
  assert.match(statusRoute, /lookup_telegram_auth_user/);
});
