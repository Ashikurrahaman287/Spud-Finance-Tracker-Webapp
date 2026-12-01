"use client";

import Link from "next/link";
import { useRouter } from "next/navigation";
import { useState, type FormEvent } from "react";
import { createSupabaseBrowserClient } from "@/lib/supabase/client";

type AuthMode = "login" | "forgot-password" | "reset-password";

type AuthFormProps = {
  mode: AuthMode;
  initialNotice?: string;
  resetAllowed?: boolean;
};

const copy: Record<AuthMode, { title: string; description: string }> = {
  login: {
    title: "Welcome back",
    description: "Sign in with the Telegram ID and password issued for your account.",
  },
  "forgot-password": {
    title: "Recover your account",
    description: "Recovery is verified through the official Telegram bot, not by email.",
  },
  "reset-password": {
    title: "Choose a new password",
    description: "Use a strong password you have not used here before.",
  },
};

function isStrongPassword(value: string): boolean {
  return (
    value.length >= 12 &&
    /[a-z]/.test(value) &&
    /[A-Z]/.test(value) &&
    /\d/.test(value) &&
    /[^A-Za-z0-9]/.test(value)
  );
}

function isValidTelegramId(value: string): boolean {
  const id = value.trim();
  return /^[1-9]\d{0,18}$/.test(id) &&
    (id.length < 19 || id <= "9223372036854775807");
}

export function AuthForm({ mode, initialNotice, resetAllowed = true }: AuthFormProps) {
  const router = useRouter();
  const [telegramUserId, setTelegramUserId] = useState("");
  const [password, setPassword] = useState("");
  const [passwordConfirmation, setPasswordConfirmation] = useState("");
  const [passwordVisible, setPasswordVisible] = useState(false);
  const [pending, setPending] = useState(false);
  const [errorMessage, setErrorMessage] = useState("");
  const [notice, setNotice] = useState(initialNotice ?? "");
  const heading = copy[mode];

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setErrorMessage("");
    setNotice("");

    if (mode === "login" && !isValidTelegramId(telegramUserId)) {
      setErrorMessage("Enter the numeric Telegram ID linked to your account.");
      return;
    }
    if (mode === "login" && password.length === 0) {
      setErrorMessage("Enter your password.");
      return;
    }
    if (mode === "reset-password" && !isStrongPassword(password)) {
      setErrorMessage("Use at least 12 characters with upper- and lowercase letters, a number, and a symbol.");
      return;
    }
    if (mode === "reset-password" && password !== passwordConfirmation) {
      setErrorMessage("The passwords do not match.");
      return;
    }
    if (mode === "reset-password" && !resetAllowed) {
      setErrorMessage("This recovery session is not valid. Request a new link.");
      return;
    }

    setPending(true);
    try {
      const supabase = createSupabaseBrowserClient();

      if (mode === "login") {
        const response = await fetch("/api/auth/login", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ telegram_user_id: telegramUserId.trim(), password }),
        });
        if (!response.ok) {
          setErrorMessage("Telegram ID or password is incorrect.");
          return;
        }
        router.replace("/dashboard");
        router.refresh();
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

  return (
    <main className="auth-shell">
      <header className="auth-topbar">
        <Link className="wordmark" href="/" aria-label="Finance Tracker home">
          <span className="brand-mark" aria-hidden="true">F</span>
          <span>Finance Tracker</span>
        </Link>
        <span className="status-label">PRIVATE WORKSPACE</span>
      </header>

      <section className="auth-panel" aria-labelledby="auth-title">
        <p className="auth-eyebrow">Account access</p>
        <h1 id="auth-title">{heading.title}</h1>
        <p className="auth-description">{heading.description}</p>

        {notice && !(mode === "reset-password" && !resetAllowed) && (
          <p className="auth-message auth-message--notice" role="status">{notice}</p>
        )}
        {errorMessage && <p className="auth-message auth-message--error" role="alert">{errorMessage}</p>}

        {mode === "forgot-password" ? (
          <p className="auth-message auth-message--notice" role="status">
            Request recovery from the official Telegram bot. It verifies your numeric Telegram ID and sends a one-time Supabase recovery link to that Telegram chat. Bot recovery is not available until the bot integration is deployed.
          </p>
        ) : mode === "reset-password" && !resetAllowed ? (
          <p className="auth-message auth-message--notice" role="status">
            {notice || "This recovery link is invalid or expired. Request a new link to continue."}
          </p>
        ) : (
          <form className="auth-form" onSubmit={handleSubmit} noValidate>
            {mode === "login" && (
              <label className="auth-field" htmlFor="telegram-user-id">
                <span>Telegram numeric ID</span>
                <input
                  autoComplete="username"
                  id="telegram-user-id"
                  inputMode="numeric"
                  maxLength={19}
                  name="telegramUserId"
                  onChange={(event) => setTelegramUserId(event.target.value)}
                  required
                  type="text"
                  value={telegramUserId}
                />
              </label>
            )}

            {(mode === "login" || mode === "reset-password") && (
              <label className="auth-field" htmlFor="password">
                <span>{mode === "reset-password" ? "New password" : "Password"}</span>
                <span className="auth-password-control">
                  <input
                    autoComplete={mode === "login" ? "current-password" : "new-password"}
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

            {mode === "reset-password" && (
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
              {pending ? "Please wait..." : mode === "login" ? "Sign in" : "Update password"}
            </button>
          </form>
        )}

        <nav className="auth-links" aria-label="Account links">
          {mode === "login" && (
            <Link href="/forgot-password">Forgot password?</Link>
          )}
          {mode === "forgot-password" && <Link href="/login">Return to sign in</Link>}
          {mode === "reset-password" && <Link href="/forgot-password">Request a new recovery link</Link>}
        </nav>
      </section>

      <footer className="auth-footer">
        <span>Private by design</span>
        <span>Telegram-created account access</span>
      </footer>
    </main>
  );
}
