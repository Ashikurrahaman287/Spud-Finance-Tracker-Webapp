'use client';

import { useEffect, useState, type FormEvent } from 'react';
import Link from 'next/link';
import { createSupabaseBrowserClient } from '@/lib/supabase/client';
import { getPublicAppUrl } from '@/lib/supabase/config';

type TelegramAccount = {
  telegram_user_id: number;
  telegram_username: string | null;
  first_name: string | null;
  last_name: string | null;
  linked_at: string;
};

const currencies = [
  'BDT',
  'USD',
  'EUR',
  'GBP',
  'INR',
  'AED',
  'SGD',
  'MYR',
  'JPY',
  'CAD',
  'AUD',
];
const timezones = [
  'Asia/Dhaka',
  'UTC',
  'America/New_York',
  'Europe/London',
  'Asia/Dubai',
  'Asia/Singapore',
];

type Props = {
  initialEmail: string;
  initialName: string;
  initialDisplayName: string;
  initialCurrency: string;
  initialTimezone: string;
  initialLanguage: string;
  workspaceName: string;
  telegramAccount: TelegramAccount | null;
};

export function SettingsForm(props: Props) {
  const email = props.initialEmail;
  const [nextEmail, setNextEmail] = useState("");
  const [name, setName] = useState(props.initialName);
  const [displayName, setDisplayName] = useState(props.initialDisplayName);
  const [currency, setCurrency] = useState(props.initialCurrency);
  const [timezone, setTimezone] = useState(props.initialTimezone);
  const [language, setLanguage] = useState(props.initialLanguage);
  const [pending, setPending] = useState(false);
  const [message, setMessage] = useState('');
  const [emailPending, setEmailPending] = useState(false);
  const [emailMessage, setEmailMessage] = useState("");
  const [pairingPending, setPairingPending] = useState(false);
  const [pairingCode, setPairingCode] = useState('');
  const [pairingMessage, setPairingMessage] = useState('');
  const [telegramAccount, setTelegramAccount] = useState(props.telegramAccount);
  const [telegramStatusError, setTelegramStatusError] = useState('');

  useEffect(() => {
    if (telegramAccount) return;

    let active = true;
    const interval = window.setInterval(async () => {
      try {
        const response = await fetch('/api/v1/telegram/status', { cache: 'no-store' });
        const result: unknown = await response.json();
        if (!active) return;
        if (
          !response.ok ||
          !result ||
          typeof result !== 'object' ||
          !('success' in result) ||
          result.success !== true ||
          !('data' in result) ||
          !result.data
        ) {
          setTelegramStatusError('Telegram link status could not be refreshed. This page will retry.');
          return;
        }
        if (
          typeof result.data !== 'object' ||
          !('linked' in result.data) ||
          typeof result.data.linked !== 'boolean' ||
          !('account' in result.data)
        ) {
          setTelegramStatusError('Telegram link status could not be refreshed. This page will retry.');
          return;
        }
        if (!result.data.linked || !result.data.account) {
          setTelegramStatusError('');
          return;
        }
        if (typeof result.data.account !== 'object') {
          setTelegramStatusError('Telegram link status could not be refreshed. This page will retry.');
          return;
        }
        setTelegramStatusError('');
        setTelegramAccount(result.data.account as TelegramAccount);
      } catch {
        if (active) setTelegramStatusError('Telegram link status could not be refreshed. This page will retry.');
      }
    }, 5000);

    return () => {
      active = false;
      window.clearInterval(interval);
    };
  }, [telegramAccount]);

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setPending(true);
    setMessage('');
    try {
      const supabase = createSupabaseBrowserClient();
      const { data: claims } = await supabase.auth.getClaims();
      const userId = claims?.claims?.sub;
      if (!userId) throw new Error('No authenticated session');

      const [profileResult, settingsResult] = await Promise.all([
        supabase
          .from('profiles')
          .update({
            full_name: name.trim(),
            display_name: displayName.trim() || null,
          })
          .eq('id', userId),
        supabase
          .from('user_settings')
          .update({ preferred_currency: currency, timezone, language })
          .eq('user_id', userId),
      ]);
      if (profileResult.error) throw profileResult.error;
      if (settingsResult.error) throw settingsResult.error;
      setMessage('Settings saved.');
    } catch {
      setMessage('Settings could not be saved.');
    } finally {
      setPending(false);
    }
  }

  async function requestEmailChange(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const normalizedEmail = nextEmail.trim().toLowerCase();
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(normalizedEmail) || normalizedEmail.length > 254) {
      setEmailMessage("Enter a valid email address.");
      return;
    }
    if (normalizedEmail === email.toLowerCase()) {
      setEmailMessage("Enter a different email address.");
      return;
    }
    setEmailPending(true);
    setEmailMessage("");
    try {
      const supabase = createSupabaseBrowserClient();
      const { error } = await supabase.auth.updateUser(
        { email: normalizedEmail },
        { emailRedirectTo: `${getPublicAppUrl(window.location.origin)}/auth/callback?next=/dashboard` },
      );
      if (error) {
        setEmailMessage("We could not request an email change. Try again later.");
        return;
      }
      setEmailMessage("Check your new email address to verify the change. Your current email stays active until verification.");
      setNextEmail("");
    } catch {
      setEmailMessage("Authentication is not configured or could not be reached.");
    } finally {
      setEmailPending(false);
    }
  }

  async function createPairingCode() {
    setPairingPending(true);
    setPairingMessage('');
    setPairingCode('');
    try {
      const response = await fetch('/api/v1/telegram/pairing', {
        method: 'POST',
      });
      const result: unknown = await response.json();
      if (
        !response.ok ||
        !result ||
        typeof result !== 'object' ||
        !('success' in result) ||
        result.success !== true ||
        !('data' in result) ||
        !result.data ||
        typeof result.data !== 'object' ||
        !('token' in result.data) ||
        typeof result.data.token !== 'string'
      ) {
        setPairingMessage('A Telegram pairing code could not be created.');
        return;
      }
      setPairingCode(result.data.token);
    } catch {
      setPairingMessage('A Telegram pairing code could not be created.');
    } finally {
      setPairingPending(false);
    }
  }

  return (
    <section className="workspace-placeholder onboarding-page">
      <p className="auth-eyebrow">Private workspace</p>
      <h1>Settings</h1>
      <p>
        Workspace: <strong>{props.workspaceName}</strong>
      </p>
      <form className="auth-form" onSubmit={submit}>
        {message && (
          <p className="auth-message auth-message--notice" role="status">
            {message}
          </p>
        )}
        <label className="auth-field">
          <span>Full name</span>
          <input
            value={name}
            onChange={(event) => setName(event.target.value)}
            required
          />
        </label>
        <label className="auth-field">
          <span>Display name</span>
          <input
            maxLength={80}
            value={displayName}
            onChange={(event) => setDisplayName(event.target.value)}
          />
        </label>
        <label className="auth-field">
          <span>Preferred currency</span>
          <select
            value={currency}
            onChange={(event) => setCurrency(event.target.value)}
          >
            {currencies.map((value) => (
              <option key={value}>{value}</option>
            ))}
          </select>
        </label>
        <label className="auth-field">
          <span>Timezone</span>
          <select
            value={timezone}
            onChange={(event) => setTimezone(event.target.value)}
          >
            {timezones.map((value) => (
              <option key={value}>{value}</option>
            ))}
          </select>
        </label>
        <label className="auth-field">
          <span>Language</span>
          <select
            value={language}
            onChange={(event) => setLanguage(event.target.value)}
          >
            <option value="en">English</option>
            <option value="bn">Bangla</option>
          </select>
        </label>
        <button className="auth-submit" disabled={pending} type="submit">
          {pending ? 'Saving...' : 'Save settings'}
        </button>
      </form>
      <form className="auth-form settings-email-form" onSubmit={requestEmailChange}>
        <h2>Sign-in email</h2>
        <p>Current email: <strong>{email || "Unavailable"}</strong></p>
        <label className="auth-field" htmlFor="new-sign-in-email">
          <span>Change email address</span>
          <input
            autoComplete="email"
            id="new-sign-in-email"
            inputMode="email"
            maxLength={254}
            onChange={(event) => setNextEmail(event.target.value)}
            type="email"
            value={nextEmail}
          />
        </label>
        {emailMessage && <p className="auth-message auth-message--notice" role="status">{emailMessage}</p>}
        <button className="auth-submit" disabled={emailPending || !nextEmail.trim()} type="submit">
          {emailPending ? "Requesting..." : "Verify new email"}
        </button>
      </form>
      <div className="auth-form">
        <h2>Connect Telegram</h2>
        {telegramAccount ? (
          <p className="auth-message auth-message--notice" role="status">
            Telegram is connected
            {telegramAccount.telegram_username
              ? ` as @${telegramAccount.telegram_username}`
              : ` (Telegram ID ${telegramAccount.telegram_user_id})`}
            {telegramAccount.first_name
              ? ` · ${[telegramAccount.first_name, telegramAccount.last_name].filter(Boolean).join(' ')}`
              : ''}
            . Linked {new Date(telegramAccount.linked_at).toLocaleString()}.
          </p>
        ) : (
          <p className="auth-message" role="status">
            No Telegram account is linked yet. This page checks for a new link automatically.
          </p>
        )}
        {telegramStatusError && (
          <p className="auth-message auth-message--error" role="alert">
            {telegramStatusError}
          </p>
        )}
        <p>
          Generate a one-time code, then send <code>/link YOUR_CODE</code> to
          the Finance Tracker bot in a private chat. The code expires in 10
          minutes.
        </p>
        <p>
          Telegram transactions use your preferred currency and require exactly one active account in that currency. Manage accounts on the <Link href="/accounts">Accounts page</Link>.
        </p>
        {pairingMessage && (
          <p className="auth-message" role="status">
            {pairingMessage}
          </p>
        )}
        {pairingCode && (
          <p className="auth-message auth-message--notice" role="status">
            Pairing code (shown once): <code>{pairingCode}</code>
          </p>
        )}
        <button
          className="auth-submit"
          disabled={pairingPending}
          onClick={createPairingCode}
          type="button"
        >
          {pairingPending
            ? 'Creating code...'
            : 'Generate Telegram pairing code'}
        </button>
      </div>
    </section>
  );
}
