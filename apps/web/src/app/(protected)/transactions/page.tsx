import Link from "next/link";
import { redirect } from "next/navigation";
import { EmptyState } from "@/components/ui/primitives";
import { formatMinorAmount } from "@/lib/finance/format-money";
import { createSupabaseServerClient } from "@/lib/supabase/server";

export default async function TransactionsPage() {
  const supabase = await createSupabaseServerClient();
  const { data: claimsData, error: claimsError } = await supabase.auth.getClaims();
  if (claimsError || !claimsData?.claims?.sub) redirect("/login");

  const { data: membership, error: membershipError } = await supabase
    .from("workspace_members")
    .select("workspace_id")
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

  const { data: transactions, error } = await supabase
    .from("transactions")
    .select("id,transaction_type,amount_minor,currency_code,transaction_date,description,status,source")
    .eq("workspace_id", membership.workspace_id)
    .neq("status", "voided")
    .order("transaction_date", { ascending: false })
    .limit(100);

  if (error) {
    return (
      <section className="page-section">
        <h1>Transactions</h1>
        <EmptyState title="Transactions unavailable" description="We could not load your financial records. Refresh the page or try again later." />
      </section>
    );
  }

  return (
    <section className="page-section">
      <div className="page-heading-row">
        <div>
          <p className="auth-eyebrow">Transaction history</p>
          <h1>Transactions</h1>
        </div>
        <span className="ui-badge ui-badge--neutral">{transactions.length} recent records</span>
      </div>

      {transactions.length === 0 ? (
        <EmptyState title="No transactions yet" description="Income and expenses recorded on the website or by your linked Telegram bot will appear here." />
      ) : (
        <div className="finance-table-wrap">
          <table className="finance-table">
            <thead>
              <tr>
                <th scope="col">Description</th>
                <th scope="col">Type</th>
                <th scope="col">Date</th>
                <th scope="col">Source</th>
                <th className="finance-table-amount" scope="col">Amount</th>
              </tr>
            </thead>
            <tbody>
              {transactions.map((transaction) => (
                <tr key={transaction.id}>
                  <td>{transaction.description || "—"}</td>
                  <td><span className={`ui-badge ui-badge--${transaction.transaction_type === "income" ? "success" : transaction.transaction_type === "expense" ? "error" : "neutral"}`}>{transaction.transaction_type}</span></td>
                  <td>{new Date(transaction.transaction_date).toLocaleString()}</td>
                  <td>{transaction.source}</td>
                  <td className="finance-table-amount">{formatMinorAmount(transaction.amount_minor, transaction.currency_code)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </section>
  );
}
