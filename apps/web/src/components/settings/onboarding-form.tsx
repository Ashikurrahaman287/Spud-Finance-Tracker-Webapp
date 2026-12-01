"use client";

import { useState, type FormEvent } from "react";
import { useRouter } from "next/navigation";
import { createSupabaseBrowserClient } from "@/lib/supabase/client";

const currencies = ["BDT", "USD", "EUR", "GBP", "INR", "AED", "SGD", "MYR", "JPY", "CAD", "AUD"];
const timezones = ["Asia/Dhaka", "UTC", "America/New_York", "Europe/London", "Asia/Dubai", "Asia/Singapore"];

type Props = {
  initialName: string;
  initialCurrency: string;
  initialTimezone: string;
  initialLanguage: string;
  onboardingStatus: string;
};

export function OnboardingForm(props: Props) {
  const router = useRouter();
  const [name, setName] = useState(props.initialName);
  const [workspaceName, setWorkspaceName] = useState("My Finance");
  const [currency, setCurrency] = useState(props.initialCurrency);
  const [timezone, setTimezone] = useState(props.initialTimezone);
  const [language, setLanguage] = useState(props.initialLanguage);
  const [pending, setPending] = useState(false);
  const [error, setError] = useState("");

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setError("");
    setPending(true);
    try {
      const supabase = createSupabaseBrowserClient();
      const { error: initError } = await supabase.rpc("initialize_default_workspace", {
        p_workspace_name: workspaceName,
        p_currency: currency,
        p_timezone: timezone,
        p_language: language,
      });
      if (initError) throw initError;

      const { error: completeError } = await supabase.rpc("complete_onboarding", {
        p_full_name: name,
        p_workspace_name: workspaceName,
        p_currency: currency,
        p_timezone: timezone,
        p_language: language,
      });
      if (completeError) throw completeError;

      router.replace("/dashboard");
      router.refresh();
    } catch {
      setError("Your onboarding could not be saved. Check the values and try again.");
    } finally {
      setPending(false);
    }
  }

  return (
    <section className="workspace-placeholder onboarding-page">
      <p className="auth-eyebrow">Workspace setup</p>
      <h1>{props.onboardingStatus === "completed" ? "Review your setup" : "Set up your workspace"}</h1>
      <form className="auth-form" onSubmit={submit}>
        {error && <p className="auth-message auth-message--error" role="alert">{error}</p>}
        <label className="auth-field"><span>Full name</span><input value={name} onChange={(event) => setName(event.target.value)} required /></label>
        <label className="auth-field"><span>Workspace name</span><input value={workspaceName} onChange={(event) => setWorkspaceName(event.target.value)} required /></label>
        <label className="auth-field"><span>Preferred currency</span><select value={currency} onChange={(event) => setCurrency(event.target.value)}>{currencies.map((value) => <option key={value}>{value}</option>)}</select></label>
        <label className="auth-field"><span>Timezone</span><select value={timezone} onChange={(event) => setTimezone(event.target.value)}>{timezones.map((value) => <option key={value}>{value}</option>)}</select></label>
        <label className="auth-field"><span>Language</span><select value={language} onChange={(event) => setLanguage(event.target.value)}><option value="en">English</option><option value="bn">Bangla</option></select></label>
        <button className="auth-submit" disabled={pending} type="submit">{pending ? "Saving..." : "Finish setup"}</button>
      </form>
    </section>
  );
}
