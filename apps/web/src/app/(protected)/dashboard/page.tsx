import Link from "next/link";
import { redirect } from "next/navigation";
import { EmptyState } from "@/components/ui/primitives";
import { formatMinorAmount } from "@/lib/finance/format-money";
import { createSupabaseServerClient } from "@/lib/supabase/server";

export default async function DashboardPage() {
  const supabase = await createSupabaseServerClient();
  const { data: claimsData, error: claimsError } = await supabase.auth.getClaims();
  if (claimsError || !claimsData?.claims?.sub) redirect("/login");

  const userId = claimsData.claims.sub;
  const { data: membership, error: membershipError } = await supabase
    .from("workspace_members")
    .select("workspace_id")
    .eq("user_id", userId)
    .eq("status", "active")
    .order("joined_at", { ascending: true })
    .limit(1)
    .maybeSingle();

  if (membershipError) {
    return (
      <section className="page-section">
        <h1>Dashboard</h1>
        <EmptyState title="Dashboard unavailable" description="We could not load your workspace. Refresh the page or try again later." />
      </section>
    );
  }

  if (!membership) {
    return (
      <section className="page-section">
        <p className="auth-eyebrow">Private overview</p>
        <h1>Finish your workspace setup</h1>
        <EmptyState
          title="No workspace found"
          description="Complete onboarding to create your private finance workspace."
        />
        <Link className="ui-button ui-button--primary page-action-link" href="/onboarding">Continue setup</Link>
      </section>
    );
  }

  const [profileResult, accountsResult, transactionsResult] = await Promise.all([
    supabase.from("profiles").select("full_name,display_name").eq("id", userId).maybeSingle(),
    supabase
      .from("financial_accounts")
      .select("id,name,account_type,currency_code,opening_balance_minor")
      .eq("workspace_id", membership.workspace_id)
      .eq("is_active", true)
      .order("created_at", { ascending: true }),
    supabase
      .from("transactions")
      .select("id,transaction_type,amount_minor,currency_code,transaction_date,description,source,status")
      .eq("workspace_id", membership.workspace_id)
      .neq("status", "voided")
      .order("transaction_date", { ascending: false })
      .limit(10),
  ]);

  if (accountsResult.error || transactionsResult.error) {
    return (
      <section className="page-section">
        <h1>Dashboard</h1>
        <EmptyState title="Dashboard unavailable" description="We could not load your financial records. Refresh the page or try again later." />
      </section>
    );
  }

  const accounts = await Promise.all(
    (accountsResult.data ?? []).map(async (account) => {
      const { data: balance, error } = await supabase.rpc("get_account_balance", {
        p_account_id: account.id,
      });
      return {
        ...account,
        balanceMinor: error || typeof balance !== "number" ? account.opening_balance_minor : balance,
      };
    }),
  );
  const transactions = transactionsResult.data ?? [];

  return (
    <section className="page-section">
      <div className="page-heading-row">
        <div>
          <p className="auth-eyebrow">Private overview</p>
          <h1>Welcome, {profileResult.data?.display_name?.trim() || profileResult.data?.full_name?.trim() || "Finance Tracker user"}</h1>
        </div>
        <Link className="ui-button ui-button--outline page-action-link" href="/accounts">Manage accounts</Link>
      </div>

      <div className="dashboard-grid">
        <article className="dashboard-panel">
          <h2>Accounts</h2>
          {accounts.length === 0 ? (
            <EmptyState title="No accounts yet" description="Add an account to see its balance and enable transaction entry." />
          ) : (
            <ul className="finance-record-list">
              {accounts.map((account) => (
                <li className="finance-record-row" key={account.id}>
                  <span className="finance-record-icon" aria-hidden="true">◈</span>
                  <span className="finance-record-copy">
                    <strong>{account.name}</strong>
                    <small>{account.account_type.replaceAll("_", " ")}</small>
                  </span>
                  <strong className="finance-record-amount">
                    {formatMinorAmount(account.balanceMinor, account.currency_code)}
                  </strong>
                </li>
              ))}
            </ul>
          )}
        </article>

        <article className="dashboard-panel">
          <div className="dashboard-panel-heading">
            <h2>Recent activity</h2>
            <Link href="/transactions">View all</Link>
          </div>
          {transactions.length === 0 ? (
            <EmptyState title="No transactions yet" description="Transactions recorded on the website or by your linked Telegram bot will appear here." />
          ) : (
            <ul className="finance-record-list">
              {transactions.map((transaction) => (
                <li className="finance-record-row" key={transaction.id}>
                  <span className={`finance-record-icon finance-record-icon--${transaction.transaction_type}`} aria-hidden="true">
                    {transaction.transaction_type === "income" ? "↗" : transaction.transaction_type === "expense" ? "↘" : "⇄"}
                  </span>
                  <span className="finance-record-copy">
                    <strong>{transaction.description || transaction.transaction_type}</strong>
                    <small>
                      {new Date(transaction.transaction_date).toLocaleDateString()} · {transaction.source}
                    </small>
                  </span>
                  <strong className="finance-record-amount">
                    {formatMinorAmount(transaction.amount_minor, transaction.currency_code)}
                  </strong>
                </li>
              ))}
            </ul>
          )}
        </article>
      </div>
    </section>
  );
}
