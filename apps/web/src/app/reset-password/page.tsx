import Link from "next/link";
import { cookies } from "next/headers";
import { AuthForm } from "@/components/auth/auth-form";
import { createSupabaseServerClient } from "@/lib/supabase/server";
import { isSupabaseConfigured } from "@/lib/supabase/config";

export default async function ResetPasswordPage() {
  await cookies();

  if (!isSupabaseConfigured()) {
    return <AuthForm mode="reset-password" resetAllowed={false} initialNotice="Supabase Auth is not configured in this environment." />;
  }

  const supabase = await createSupabaseServerClient();
  const { data, error } = await supabase.auth.getClaims();
  if (error || !data?.claims?.sub) {
    return (
      <main className="auth-shell">
        <section className="auth-panel" aria-labelledby="expired-title">
          <p className="auth-eyebrow">Account access</p>
          <h1 id="expired-title">Recovery link expired</h1>
          <p className="auth-description">Request a new recovery link to choose a password.</p>
          <p className="auth-links"><Link href="/forgot-password">Request a new link</Link></p>
        </section>
      </main>
    );
  }

  return <AuthForm mode="reset-password" />;
}
