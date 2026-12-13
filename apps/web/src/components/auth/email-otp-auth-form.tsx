"use client";

import Link from "next/link";
import { useRouter } from "next/navigation";
import { useEffect, useState, type FormEvent } from "react";

import { createSupabaseBrowserClient } from "@/lib/supabase/client";
import {
  isValidEmail,
  isValidOtp,
  normalizeEmail,
  requestEmailOtp,
  verifyEmailOtp,
} from "@/lib/supabase/email-otp";

type AuthMode = "login" | "register";

type Props = {
  mode: AuthMode;
  initialNotice?: string;
};

const RESEND_COOLDOWN_SECONDS = 60;

export function EmailOtpAuthForm({ mode, initialNotice }: Props) {
  const router = useRouter();
  const [email, setEmail] = useState("");
  const [code, setCode] = useState("");
  const [codeRequested, setCodeRequested] = useState(false);
  const [profileSetupPending, setProfileSetupPending] = useState(false);
  const [pending, setPending] = useState(false);
  const [errorMessage, setErrorMessage] = useState("");
  const [notice, setNotice] = useState(initialNotice ?? "");
  const [resendCooldown, setResendCooldown] = useState(0);
  const normalizedEmail = normalizeEmail(email);

  useEffect(() => {
    if (resendCooldown <= 0) return;
    const timer = window.setTimeout(
      () => setResendCooldown((current) => Math.max(0, current - 1)),
      1000,
    );
    return () => window.clearTimeout(timer);
  }, [resendCooldown]);

  async function continueAfterVerification() {
    const supabase = createSupabaseBrowserClient();
    const { error: profileError } = await supabase.rpc(
      "ensure_authenticated_profile",
    );
    if (profileError) {
      setProfileSetupPending(true);
      setErrorMessage(
        "Your email is verified, but account setup is temporarily unavailable. Retry shortly.",
      );
      return;
    }

    const { data: profile, error: profileReadError } = await supabase
      .from("profiles")
      .select("onboarding_status")
      .maybeSingle();
    if (profileReadError) {
      setProfileSetupPending(true);
      setErrorMessage(
        "Your sign-in succeeded, but account setup could not be loaded. Retry shortly.",
      );
      return;
    }

    router.replace(
      profile?.onboarding_status === "completed" ? "/dashboard" : "/onboarding",
    );
    router.refresh();
  }

  async function requestCode() {
    if (!isValidEmail(normalizedEmail)) {
      setErrorMessage("Enter a valid email address.");
      return;
    }

    setPending(true);
    setErrorMessage("");
    setNotice("");
    try {
      const supabase = createSupabaseBrowserClient();
      const { error } = await requestEmailOtp(
        supabase,
        normalizedEmail,
        mode === "register",
      );
      if (error) {
        setErrorMessage(
          "We could not request a code right now. Wait a little and try again.",
        );
        return;
      }

      setCodeRequested(true);
      setCode("");
      setResendCooldown(RESEND_COOLDOWN_SECONDS);
      setNotice(
        "If this address can sign in or register, a verification code has been sent. Check your inbox and spam folder.",
      );
    } catch {
      setErrorMessage(
        "Authentication is not configured or could not be reached. Try again later.",
      );
    } finally {
      setPending(false);
    }
  }

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!codeRequested) {
      await requestCode();
      return;
    }

    const otp = code.trim();
    if (!isValidOtp(otp)) {
      setErrorMessage("Enter the numeric verification code from your email.");
      return;
    }

    setPending(true);
    setErrorMessage("");
    setNotice("");
    try {
      const supabase = createSupabaseBrowserClient();
      const { data, error } = await verifyEmailOtp(
        supabase,
        normalizedEmail,
        otp,
      );
      setCode("");
      if (error || !data.user || !data.session) {
        setErrorMessage(
          "That code is invalid or expired. Check your email and try again.",
        );
        return;
      }

      await continueAfterVerification();
    } catch {
      setErrorMessage(
        "Authentication is not configured or could not be reached. Try again later.",
      );
    } finally {
      setPending(false);
    }
  }

  async function resendCode() {
    await requestCode();
  }

  async function retryProfileSetup() {
    setPending(true);
    setErrorMessage("");
    try {
      await continueAfterVerification();
    } catch {
      setErrorMessage("Account setup is still unavailable. Retry shortly.");
    } finally {
      setPending(false);
    }
  }

  function useAnotherEmail() {
    setCodeRequested(false);
    setCode("");
    setErrorMessage("");
    setNotice("");
    setProfileSetupPending(false);
    setResendCooldown(0);
  }

  const title = profileSetupPending
    ? "Finish setting up"
    : codeRequested
      ? "Check your email"
      : mode === "register"
        ? "Create your account"
        : "Welcome back";

  return (
    <main className="auth-shell">
      <header className="auth-topbar">
        <Link className="wordmark" href="/" aria-label="Spud Finance Tracker home">
          <span className="brand-mark" aria-hidden="true">S</span>
          <span>Spud Finance Tracker</span>
        </Link>
        <span className="status-label">PRIVATE WORKSPACE</span>
      </header>

      <section className="auth-panel" aria-labelledby="auth-title">
        <p className="auth-eyebrow">
          {mode === "register" ? "Get started" : "Account access"}
        </p>
        <h1 id="auth-title">{title}</h1>
        <p className="auth-description">
          {profileSetupPending
            ? "Your email is verified. Complete account setup to continue."
            : codeRequested
              ? `Enter the one-time code sent to ${normalizedEmail}.`
              : "Enter your email. We will send a one-time code for new and existing accounts."}
        </p>

        {notice && (
          <p className="auth-message auth-message--notice" role="status">
            {notice}
          </p>
        )}
        {errorMessage && (
          <p className="auth-message auth-message--error" role="alert">
            {errorMessage}
          </p>
        )}

        {profileSetupPending ? (
          <div className="auth-form">
            <button
              className="auth-submit"
              disabled={pending}
              onClick={retryProfileSetup}
              type="button"
            >
              {pending ? "Please wait..." : "Retry account setup"}
            </button>
          </div>
        ) : (
          <form className="auth-form" onSubmit={handleSubmit} noValidate>
            <label className="auth-field" htmlFor="email">
              <span>Email address</span>
              <input
                autoComplete="email"
                autoFocus
                disabled={codeRequested || pending}
                id="email"
                inputMode="email"
                maxLength={254}
                name="email"
                onChange={(event) => setEmail(event.target.value)}
                required
                type="email"
                value={email}
              />
            </label>

            {codeRequested && (
              <label className="auth-field" htmlFor="verification-code">
                <span>Email verification code</span>
                <input
                  autoComplete="one-time-code"
                  autoFocus
                  id="verification-code"
                  inputMode="numeric"
                  maxLength={6}
                  name="verificationCode"
                  onChange={(event) =>
                    setCode(event.target.value.replace(/\D/g, ""))
                  }
                  required
                  type="text"
                  value={code}
                />
              </label>
            )}

            <button className="auth-submit" disabled={pending} type="submit">
              {pending
                ? "Please wait..."
                : codeRequested
                  ? "Verify code"
                  : "Send verification code"}
            </button>
          </form>
        )}

        <nav className="auth-links" aria-label="Account links">
          {codeRequested && !profileSetupPending && (
            <>
              <button
                className="auth-link-button"
                disabled={pending || resendCooldown > 0}
                onClick={resendCode}
                type="button"
              >
                {resendCooldown > 0
                  ? `Resend code (${resendCooldown}s)`
                  : "Resend code"}
              </button>
              <button
                className="auth-link-button"
                disabled={pending}
                onClick={useAnotherEmail}
                type="button"
              >
                Use another email
              </button>
            </>
          )}
          {!codeRequested && mode === "login" && (
            <Link href="/register">Create an account</Link>
          )}
          {!codeRequested && mode === "register" && (
            <Link href="/login">Already have an account? Sign in</Link>
          )}
        </nav>
      </section>

      <footer className="auth-footer">
        <span>Private by design</span>
        <span>Email one-time-code access</span>
      </footer>
    </main>
  );
}