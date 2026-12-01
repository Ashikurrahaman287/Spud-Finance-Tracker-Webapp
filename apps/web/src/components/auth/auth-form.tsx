"use client";

import Link from "next/link";
import { useRouter } from "next/navigation";
import { useState, type FormEvent } from "react";
import { createSupabaseBrowserClient } from "@/lib/supabase/client";

type AuthMode = "login" | "signup" | "forgot-password" | "reset-password";

type AuthFormProps = {
  mode: AuthMode;
  initialNotice?: string;
  resetAllowed?: boolean;
};

const copy: Record<AuthMode, { title: string; description: string }> = {
  login: {
    title: "Welcome back",
    description: "Sign in with the email address and password for your account.",
  },
  signup: {
    title: "Create your account",
    description: "Sign up with your email and confirm it with the one-time code we send you.",
  },
  "forgot-password": {
    title: "Reset your password",
    description: "Enter your account email and we’ll send you a secure password reset link.",
  },
  "reset-password": {
    title: "Choose a new password",
    description: "Use a strong password you have not used here before.",
  },
};

function isValidEmail(value: string): boolean {
  return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value.trim());
}

function isStrongPassword(value: string): boolean {
  return (
    value.length >= 12 &&
    /[a-z]/.test(value) &&
    /[A-Z]/.test(value) &&
    /\d/.test(value) &&
    /[^A-Za-z0-9]/.test(value)
  );
}

export function AuthForm({ mode, initialNotice, resetAllowed = true }: AuthFormProps) {
  const router = useRouter();
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [passwordConfirmation, setPasswordConfirmation] = useState("");
  const [verificationCode, setVerificationCode] = useState("");
  const [verificationPending, setVerificationPending] = useState(false);
  const [profileSetupPending, setProfileSetupPending] = useState(false);
  const [passwordVisible, setPasswordVisible] = useState(false);
  const [pending, setPending] = useState(false);
  const [errorMessage, setErrorMessage] = useState("");
  const [notice, setNotice] = useState(initialNotice ?? "");
  const heading = copy[mode];

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setErrorMessage("");
    setNotice("");

    if ((mode === "login" || mode === "signup" || mode === "forgot-password") && !isValidEmail(email)) {
      setErrorMessage("Enter a valid email address.");
      return;
    }

    if (mode === "signup" && verificationPending) {
      const code = verificationCode.trim();
      if (!/^\d{6,12}$/.test(code)) {
        setErrorMessage("Enter the verification code from your email.");
        return;
      }
    } else if ((mode === "signup" || mode === "reset-password") && !isStrongPassword(password)) {
      setErrorMessage("Use at least 12 characters with upper- and lowercase letters, a number, and a symbol.");
      return;
    }

    if (
      (mode === "signup" && !verificationPending) ||
      mode === "reset-password"
    ) {
      if (password !== passwordConfirmation) {
        setErrorMessage("The passwords do not match.");
        return;
      }
    }

    if (mode === "reset-password" && !resetAllowed) {
      setErrorMessage("This recovery session is not valid. Request a new link.");
      return;
    }

    if (mode === "login" && password.length === 0) {
      setErrorMessage("Enter your password.");
      return;
    }

    setPending(true);
    try {
      const supabase = createSupabaseBrowserClient();

      if (mode === "signup" && verificationPending) {
        const { data, error } = await supabase.auth.verifyOtp({
          email: email.trim().toLowerCase(),
          token: verificationCode.trim(),
          type: "signup",
        });
        if (error || !data.user) {
          setErrorMessage("That code is invalid or expired. Check your email and try again.");
          return;
        }

        setProfileSetupPending(true);
        const { error: profileError } = await supabase.rpc("ensure_authenticated_profile");
        if (profileError) {
          setVerificationPending(false);
          setErrorMessage("Your email is verified. Account setup is temporarily unavailable; try again shortly, or sign in after setup is restored.");
          return;
        }

        setProfileSetupPending(false);
        router.replace("/onboarding");
        router.refresh();
        return;
      }

      if (mode === "signup") {
        const { data, error } = await supabase.auth.signUp({
          email: email.trim().toLowerCase(),
          password,
          options: {
            emailRedirectTo: `${window.location.origin}/auth/callback?next=/onboarding`,
          },
        });
        if (error) {
          setErrorMessage("We could not start sign-up. Check your details and try again.");
          return;
        }

        if (data.session && data.user) {
          const { error: profileError } = await supabase.rpc("ensure_authenticated_profile");
          if (profileError) {
            setErrorMessage("Your account was created, but setup could not finish. Please sign in or contact support.");
            return;
          }
          router.replace("/onboarding");
          router.refresh();
          return;
        }

        setVerificationPending(true);
        setNotice("If this address can be registered, a verification code has been sent. Check your inbox and spam folder.");
        return;
      }

      if (mode === "login") {
        const { error } = await supabase.auth.signInWithPassword({
          email: email.trim().toLowerCase(),
          password,
        });
        if (error) {
          setErrorMessage("Email or password is incorrect, or the email has not been confirmed.");
          return;
        }

        const { error: profileError } = await supabase.rpc("ensure_authenticated_profile");
        if (profileError) {
          setErrorMessage("Your sign-in succeeded, but account setup is temporarily unavailable. Please try again later.");
          return;
        }

        const { data: profile, error: profileReadError } = await supabase
          .from("profiles")
          .select("onboarding_status")
          .maybeSingle();
        if (profileReadError) {
          setErrorMessage("Your sign-in succeeded, but workspace setup could not be loaded. Please try again later.");
          return;
        }

        router.replace(profile?.onboarding_status === "completed" ? "/dashboard" : "/onboarding");
        router.refresh();
        return;
      }

      if (mode === "forgot-password") {
        const { error } = await supabase.auth.resetPasswordForEmail(
          email.trim().toLowerCase(),
          { redirectTo: `${window.location.origin}/auth/callback?next=/reset-password` },
        );
        if (error) {
          setErrorMessage("We could not send a reset email right now. Please try again later.");
          return;
        }
        setNotice("If an account exists for that address, a password reset email has been sent.");
        return;
      }

      const { error } = await supabase.auth.updateUser({ password });
      if (error) {
        setErrorMessage("We couldn't update your password. The recovery link may have expired.");
        return;
      }
      await supabase.auth.signOut();
      router.replace("/login?status=password-updated");
      router.refresh();
    } catch {
      setErrorMessage("Authentication is not configured or could not be reached. Try again later.");
    } finally {
      setPending(false);
    }
  }

  async function resendVerificationCode() {
    setErrorMessage("");
    setNotice("");
    setPending(true);
    try {
      const supabase = createSupabaseBrowserClient();
      const { error } = await supabase.auth.resend({
        type: "signup",
        email: email.trim().toLowerCase(),
      });
      if (error) {
        setErrorMessage("We could not resend a code yet. Wait a little and try again.");
        return;
      }
      setNotice("If this address can be registered, a new verification code has been sent.");
    } catch {
      setErrorMessage("Authentication is not configured or could not be reached. Try again later.");
    } finally {
      setPending(false);
    }
  }

  const isRecoveryBlocked = mode === "reset-password" && !resetAllowed;
  const showPasswordFields =
    mode === "login" ||
    mode === "reset-password" ||
    (mode === "signup" && !verificationPending);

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
        <p className="auth-eyebrow">{mode === "signup" ? "Get started" : "Account access"}</p>
        <h1 id="auth-title">
          {mode === "signup" && profileSetupPending
            ? "Finish setting up"
            : mode === "signup" && verificationPending
              ? "Check your email"
              : heading.title}
        </h1>
        <p className="auth-description">
          {mode === "signup" && profileSetupPending
            ? "Your email is verified. Complete profile setup to continue."
            : mode === "signup" && verificationPending
              ? `Enter the one-time verification code sent to ${email}.`
              : heading.description}
        </p>

        {notice && !isRecoveryBlocked && (
          <p className="auth-message auth-message--notice" role="status">{notice}</p>
        )}
        {errorMessage && <p className="auth-message auth-message--error" role="alert">{errorMessage}</p>}

        {mode === "signup" && profileSetupPending ? (
          <div className="auth-form">
            <p className="auth-message auth-message--notice" role="status">
              Your email is confirmed. Your account session is active, but the profile setup step did not finish. You can retry without requesting another code.
            </p>
            <button
              className="auth-submit"
              disabled={pending}
              onClick={async () => {
                setErrorMessage("");
                setPending(true);
                try {
                  const supabase = createSupabaseBrowserClient();
                  const { error } = await supabase.rpc("ensure_authenticated_profile");
                  if (error) {
                    setErrorMessage("Account setup is still unavailable. Please try again later.");
                    return;
                  }
                  setProfileSetupPending(false);
                  router.replace("/onboarding");
                  router.refresh();
                } catch {
                  setErrorMessage("Authentication is not configured or could not be reached. Try again later.");
                } finally {
                  setPending(false);
                }
              }}
              type="button"
            >
              {pending ? "Please wait..." : "Retry account setup"}
            </button>
          </div>
        ) : mode === "forgot-password" ? (
          <form className="auth-form" onSubmit={handleSubmit} noValidate>
            <label className="auth-field" htmlFor="email">
              <span>Email address</span>
              <input
                autoComplete="email"
                id="email"
                maxLength={254}
                name="email"
                onChange={(event) => setEmail(event.target.value)}
                required
                type="email"
                value={email}
              />
            </label>
            <button className="auth-submit" disabled={pending} type="submit">
              {pending ? "Please wait..." : "Send reset email"}
            </button>
          </form>
        ) : isRecoveryBlocked ? (
          <p className="auth-message auth-message--notice" role="status">
            {notice || "This recovery link is invalid or expired. Request a new link to continue."}
          </p>
        ) : (
          <form className="auth-form" onSubmit={handleSubmit} noValidate>
            {(mode === "login" || mode === "signup") && (
              <label className="auth-field" htmlFor="email">
                <span>Email address</span>
                <input
                  autoComplete="email"
                  disabled={mode === "signup" && verificationPending}
                  id="email"
                  maxLength={254}
                  name="email"
                  onChange={(event) => setEmail(event.target.value)}
                  required
                  type="email"
                  value={email}
                />
              </label>
            )}

            {mode === "signup" && verificationPending && (
              <label className="auth-field" htmlFor="verification-code">
                <span>Email verification code</span>
                <input
                  autoComplete="one-time-code"
                  autoFocus
                  id="verification-code"
                  inputMode="numeric"
                  maxLength={12}
                  name="verificationCode"
                  onChange={(event) => setVerificationCode(event.target.value.replace(/\D/g, ""))}
                  required
                  type="text"
                  value={verificationCode}
                />
              </label>
            )}

            {showPasswordFields && (
              <label className="auth-field" htmlFor="password">
                <span>{mode === "reset-password" ? "New password" : "Password"}</span>
                <span className="auth-password-control">
                  <input
                    autoComplete={
                      mode === "login" ? "current-password" : "new-password"
                    }
                    id="password"
                    name="password"
                    onChange={(event) => setPassword(event.target.value)}
                    required
                    type={passwordVisible ? "text" : "password"}
                    value={password}
                  />
                  <button
                    aria-label={passwordVisible ? "Hide password" : "Show password"}
                    className="password-visibility"
                    onClick={() => setPasswordVisible((visible) => !visible)}
                    type="button"
                  >
                    {passwordVisible ? "Hide" : "Show"}
                  </button>
                </span>
              </label>
            )}

            {(mode === "signup" && !verificationPending || mode === "reset-password") && (
              <label className="auth-field" htmlFor="password-confirmation">
                <span>Confirm password</span>
                <input
                  autoComplete="new-password"
                  id="password-confirmation"
                  name="passwordConfirmation"
                  onChange={(event) => setPasswordConfirmation(event.target.value)}
                  required
                  type={passwordVisible ? "text" : "password"}
                  value={passwordConfirmation}
                />
              </label>
            )}

            <button className="auth-submit" disabled={pending} type="submit">
              {pending
                ? "Please wait..."
                : mode === "login"
                  ? "Sign in"
                  : mode === "signup"
                    ? verificationPending
                      ? "Verify email"
                      : "Create account"
                    : "Update password"}
            </button>
          </form>
        )}

        <nav className="auth-links" aria-label="Account links">
          {mode === "login" && (
            <>
              <Link href="/forgot-password">Forgot password?</Link>
              <Link href="/register">Create an account</Link>
            </>
          )}
          {mode === "signup" && verificationPending && (
            <>
              <button
                className="auth-link-button"
                disabled={pending}
                onClick={resendVerificationCode}
                type="button"
              >
                Resend code
              </button>
              <button
                className="auth-link-button"
                disabled={pending}
                onClick={() => {
                  setVerificationPending(false);
                  setVerificationCode("");
                  setErrorMessage("");
                  setNotice("");
                }}
                type="button"
              >
                Use another email
              </button>
            </>
          )}
          {mode === "signup" && !verificationPending && <Link href="/login">Already have an account? Sign in</Link>}
          {mode === "forgot-password" && <Link href="/login">Return to sign in</Link>}
          {mode === "reset-password" && <Link href="/forgot-password">Request a new reset email</Link>}
        </nav>
      </section>

      <footer className="auth-footer">
        <span>Private by design</span>
        <span>Email-verified account access</span>
      </footer>
    </main>
  );
}
