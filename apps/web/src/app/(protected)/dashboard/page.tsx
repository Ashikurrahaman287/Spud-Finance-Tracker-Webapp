import { redirect } from "next/navigation";
import { createSupabaseServerClient } from "@/lib/supabase/server";
import { EmptyState } from "@/components/ui/primitives";

export default async function DashboardPage() {
  const supabase = await createSupabaseServerClient();
  const { data: claimsData, error } = await supabase.auth.getClaims();
  if (error || !claimsData?.claims?.sub) redirect("/login");

  const { data: profile } = await supabase
    .from("profiles")
    .select("full_name")
    .eq("id", claimsData.claims.sub)
    .maybeSingle();

  return (
    <section className="page-section">
      <p className="auth-eyebrow">Private overview</p>
      <h1>Welcome, {profile?.full_name?.trim() || "Finance Tracker user"}</h1>
      <div className="dashboard-grid">
        <article className="dashboard-panel">
          <h2>Accounts</h2>
          <EmptyState title="No accounts configured" description="Accounts and ledger balances will appear after account setup is completed." />
        </article>
        <article className="dashboard-panel">
          <h2>Recent activity</h2>
          <EmptyState title="No transactions yet" description="Income, expenses, and transfers will appear here once recorded." />
        </article>
      </div>
    </section>
  );
}
