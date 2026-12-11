import Link from "next/link";
import { redirect } from "next/navigation";
import { EmptyState } from "@/components/ui/primitives";
import { TransactionManager } from "@/components/transactions/transaction-manager";
import { TransactionHistory } from "@/components/transactions/transaction-history";
import { formatMinorAmount } from "@/lib/finance/format-money";
import { createSupabaseServerClient } from "@/lib/supabase/server";

export default async function TransactionsPage() {
  const supabase = await createSupabaseServerClient();
  const { data: claimsData, error: claimsError } = await supabase.auth.getClaims();
  if (claimsError || !claimsData?.claims?.sub) redirect("/login");

  const { data: membership, error: membershipError } = await supabase
    .from("workspace_members")
    .select("workspace_id,workspaces(timezone)")
    .eq("user_id", claimsData.claims.sub)
    .eq("status", "active")
    .order("joined_at", { ascending: true })
    .limit(1)
    .maybeSingle();

  if (membershipError) {
    return (
      <section className="page-section">
        <h1>Transactions</h1>
        <EmptyState title="Transactions unavailable" description="We could not load your workspace. Refresh the page or try again later." />
      </section>
    );
  }

  if (!membership) {
    return (
      <section className="page-section">
        <h1>Transactions</h1>
        <EmptyState title="Workspace setup required" description="Complete onboarding before viewing financial activity." />
        <Link className="ui-button ui-button--primary page-action-link" href="/onboarding">Continue setup</Link>
      </section>
    );
  }

  const [accountsResult, categoriesResult] = await Promise.all([
    supabase
      .from("financial_accounts")
      .select("id,name,currency_code")
      .eq("workspace_id", membership.workspace_id)
      .eq("is_active", true)
      .order("created_at", { ascending: true }),
    supabase
      .from("categories")
      .select("id,name,category_type")
      .eq("workspace_id", membership.workspace_id)
      .eq("is_active", true)
      .order("name", { ascending: true }),
  ]);

  if (accountsResult.error || categoriesResult.error) {
    return (
      <section className="page-section">
        <h1>Transactions</h1>
        <EmptyState title="Transactions unavailable" description="We could not load the data needed for your financial records. Refresh the page or try again later." />
      </section>
    );
  }
  const accounts = accountsResult.data ?? [];
  const categories = categoriesResult.data ?? [];

  return (
    <section className="page-section">
      <div className="page-heading-row">
        <div>
          <p className="auth-eyebrow">Transaction history</p>
          <h1>Transactions</h1>
        </div>
        <span className="ui-badge ui-badge--neutral">Shared with Telegram</span>
      </div>

      <TransactionManager
        accounts={accounts}
        categories={categories}
        workspaceId={membership.workspace_id}
      />
      <TransactionHistory
        accounts={accounts}
        categories={categories}
        timezone={(membership.workspaces as { timezone?: string } | null)?.timezone ?? "UTC"}
        workspaceId={membership.workspace_id}
      />
    </section>
  );
}
