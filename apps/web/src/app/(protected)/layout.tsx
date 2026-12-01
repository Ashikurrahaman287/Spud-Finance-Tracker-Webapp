import Link from "next/link";
import { redirect } from "next/navigation";
import { cookies } from "next/headers";
import type { ReactNode } from "react";
import { LogoutButton } from "@/components/auth/logout-button";
import { createSupabaseServerClient } from "@/lib/supabase/server";
import { isSupabaseConfigured } from "@/lib/supabase/config";

export default async function ProtectedLayout({ children }: Readonly<{ children: ReactNode }>) {
  await cookies();

  if (!isSupabaseConfigured()) {
    redirect("/login?status=unconfigured");
  }

  const supabase = await createSupabaseServerClient();
  const { data, error } = await supabase.auth.getClaims();
  if (error || !data?.claims?.sub) {
    redirect("/login");
  }

  return (
    <div className="workspace-shell">
      <header className="workspace-topbar">
        <Link className="wordmark" href="/dashboard">
          <span className="brand-mark" aria-hidden="true">F</span>
          <span>Finance Tracker</span>
        </Link>
        <nav className="workspace-nav" aria-label="Main navigation">
          <Link href="/dashboard">Overview</Link>
          <Link href="/accounts">Accounts</Link>
          <Link href="/transactions">Transactions</Link>
          <Link href="/settings">Settings</Link>
        </nav>
        <LogoutButton />
      </header>
      <main className="workspace-content">{children}</main>
    </div>
  );
}
