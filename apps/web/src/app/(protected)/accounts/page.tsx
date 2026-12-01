import Link from "next/link";
import { redirect } from "next/navigation";
import { EmptyState } from "@/components/ui/primitives";
import { AccountManager } from "@/components/accounts/account-manager";
import { createSupabaseServerClient } from "@/lib/supabase/server";

export default async function AccountsPage() {
  const supabase = await createSupabaseServerClient();
  const { data: claimsData, error: claimsError } = await supabase.auth.getClaims();
  if (claimsError || !claimsData?.claims?.sub) redirect("/login");

  const userId = claimsData.claims.sub;
  const [membershipResult, settingsResult] = await Promise.all([
    supabase
      .from("workspace_members")
      .select("workspace_id")
      .eq("user_id", userId)
      .eq("status", "active")
      .order("joined_at", { ascending: true })
      .limit(1)
      .maybeSingle(),
    supabase.from("user_settings").select("preferred_currency").eq("user_id", userId).maybeSingle(),
  ]);

  if (membershipResult.error || settingsResult.error) {
    return (
      <section className="page-section">
        <h1>Accounts</h1>
        <EmptyState title="Accounts unavailable" description="We could not load your workspace. Refresh the page or try again later." />
      </section>
    );
  }

  if (!membershipResult.data) {
    return (
      <section className="page-section">
        <h1>Accounts</h1>
        <EmptyState title="Workspace setup required" description="Complete onboarding before creating a financial account." />
        <Link className="ui-button ui-button--primary page-action-link" href="/onboarding">Continue setup</Link>
      </section>
    );
  }

  const currency = settingsResult.data?.preferred_currency ?? "BDT";
  const { data: rows, error: accountsError } = await supabase
    .from("financial_accounts")
    .select("id,name,account_type,currency_code")
    .eq("workspace_id", membershipResult.data.workspace_id)
    .eq("is_active", true)
    .order("created_at", { ascending: true });

  if (accountsError) {
    return (
      <section className="page-section">
        <h1>Accounts</h1>
        <EmptyState title="Accounts unavailable" description="We could not load your financial accounts. Refresh the page or try again later." />
      </section>
    );
  }

  const balances = await Promise.all(
    (rows ?? []).map(async (account) => {
      const { data: balance, error } = await supabase.rpc("get_account_balance", {
        p_account_id: account.id,
      });
      return { id: account.id, balance, error };
    }),
  );
  if (balances.some((result) => result.error)) {
    return (
      <section className="page-section">
        <h1>Accounts</h1>
        <EmptyState title="Account balances unavailable" description="We could not load your account balances. Refresh the page or try again later." />
      </section>
    );
  }
  const accounts = (rows ?? []).map((account) => ({
    ...account,
    balance_minor: balances.find((result) => result.id === account.id)?.balance ?? 0,
  }));

  return (
    <section className="page-section">
      <p className="auth-eyebrow">Private accounts</p>
      <h1>Accounts</h1>
      <AccountManager
        accounts={accounts}
        currency={currency}
        workspaceId={membershipResult.data.workspace_id}
      />
    </section>
  );
}
