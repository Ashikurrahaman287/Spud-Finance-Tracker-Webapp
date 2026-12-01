'use client';

import { useState, type FormEvent } from 'react';
import { createSupabaseBrowserClient } from '@/lib/supabase/client';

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
  initialName: string;
  initialCurrency: string;
  initialTimezone: string;
  initialLanguage: string;
  workspaceName: string;
};

export function SettingsForm(props: Props) {
  const [name, setName] = useState(props.initialName);
  const [currency, setCurrency] = useState(props.initialCurrency);
  const [timezone, setTimezone] = useState(props.initialTimezone);
  const [language, setLanguage] = useState(props.initialLanguage);
  const [pending, setPending] = useState(false);
  const [message, setMessage] = useState('');
  const [pairingPending, setPairingPending] = useState(false);
  const [pairingCode, setPairingCode] = useState('');
  const [pairingMessage, setPairingMessage] = useState('');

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
          .update({ full_name: name.trim() })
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
      <div className="auth-form">
        <h2>Connect Telegram</h2>
        <p>
          Generate a one-time code, then send <code>/link YOUR_CODE</code> to
          the Finance Tracker bot in a private chat. The code expires in 10
          minutes.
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
