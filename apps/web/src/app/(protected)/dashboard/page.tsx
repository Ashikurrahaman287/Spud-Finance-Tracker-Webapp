import Link from "next/link";
import { redirect } from "next/navigation";
import { EmptyState } from "@/components/ui/primitives";
import type { FinancialReport } from "@/components/reports/financial-reports";
import { formatMinorAmount } from "@/lib/finance/format-money";
import { createSupabaseServerClient } from "@/lib/supabase/server";

type DashboardPageProps = {
  searchParams: Promise<{ period?: string; from?: string; to?: string }>;
};

const periods = [
  { value: "today", label: "Today" },
  { value: "last7", label: "Last 7 days" },
  { value: "last30", label: "Last 30 days" },
];

export default async function DashboardPage({ searchParams }: DashboardPageProps) {
  const params = await searchParams;
  const supabase = await createSupabaseServerClient();
  const { data: claimsData, error: claimsError } = await supabase.auth.getClaims();
  if (claimsError || !claimsData?.claims?.sub) redirect("/login");

  const userId = claimsData.claims.sub;
  const { data: membership, error: membershipError } = await supabase
    .from("workspace_members")
    .select("workspace_id,workspaces(name)")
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

  const period = params.from || params.to ? "custom" : periods.some((option) => option.value === params.period) ? params.period! : "last30";
  const from = params.from && /^\d{4}-\d{2}-\d{2}$/.test(params.from) ? params.from : null;
  const through = params.to && /^\d{4}-\d{2}-\d{2}$/.test(params.to) ? params.to : null;
  const [profileResult, accountsResult, transactionsResult, reportResult] = await Promise.all([
    supabase.from("profiles").select("full_name,display_name").eq("id", userId).maybeSingle(),
    supabase
      .from("financial_accounts")
      .select("id,name,account_type,account_class,currency_code,opening_balance_minor")
      .eq("workspace_id", membership.workspace_id)
      .eq("is_active", true)
      .order("created_at", { ascending: true }),
    supabase
      .from("transactions")
      .select("id,transaction_type,amount_minor,currency_code,transaction_date,description,source,status")
      .eq("workspace_id", membership.workspace_id)
      .eq("status", "posted")
      .order("transaction_date", { ascending: false })
      .limit(10),
    supabase.rpc("get_workspace_financial_report", {
      p_period: period,
      p_from_date: period === "custom" ? from : null,
      p_through_date: period === "custom" ? through : null,
    }),
  ]);

  if (accountsResult.error || transactionsResult.error || reportResult.error) {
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
  const report = reportResult.data as FinancialReport;
  const balanceByCurrency = new Map<string, bigint>();
  for (const account of accounts) {
    const balance = BigInt(String(account.balanceMinor));
    balanceByCurrency.set(
      account.currency_code,
      (balanceByCurrency.get(account.currency_code) ?? BigInt(0)) + balance,
    );
  }
  const currencies = report.currencies;

  return (
    <section className="page-section">
      <div className="page-heading-row">
        <div>
          <p className="auth-eyebrow">Private overview</p>
          <h1>Welcome, {profileResult.data?.display_name?.trim() || profileResult.data?.full_name?.trim() || "Finance Tracker user"}</h1>
          <p className="dashboard-workspace-name">{(membership.workspaces as { name?: string } | null)?.name ?? "My workspace"}</p>
        </div>
        <Link className="ui-button ui-button--outline page-action-link" href="/accounts">Manage accounts</Link>
      </div>

      <div className="dashboard-toolbar">
        <div className="dashboard-period-nav" aria-label="Dashboard date range">
          {periods.map((option) => (
            <Link
              aria-current={period === option.value ? "page" : undefined}
              className={period === option.value ? "is-selected" : ""}
              href={`/dashboard?period=${option.value}`}
              key={option.value}
            >
              {option.label}
            </Link>
          ))}
        </div>
        <form className="dashboard-custom-range" action="/dashboard">
          <input aria-label="From date" name="from" type="date" required defaultValue={period === "custom" ? from ?? "" : ""} />
          <span>to</span>
          <input aria-label="Through date" name="to" type="date" required defaultValue={period === "custom" ? through ?? "" : ""} />
          <button className="ui-button ui-button--outline" type="submit">Apply</button>
        </form>
      </div>
      <p className="dashboard-date-caption">{report.from_date} – {report.through_date} · {report.timezone}</p>

      <div className="dashboard-quick-actions">
        <Link className="ui-button ui-button--primary" href="/transactions">Add transaction</Link>
        <Link className="ui-button ui-button--outline" href="/debts">Manage debt</Link>
        <Link className="ui-button ui-button--outline" href="/credits">Manage credit</Link>
      </div>

      <section className="dashboard-kpis" aria-label="Financial summary">
        {currencies.map((summary) => (
          <div className="dashboard-kpi-row" key={summary.currency_code}>
            <article className="dashboard-kpi"><span>Income · {summary.currency_code}</span><strong>{formatMinorAmount(summary.income_minor, summary.currency_code)}</strong></article>
            <article className="dashboard-kpi"><span>Expenses · {summary.currency_code}</span><strong>{formatMinorAmount(summary.expense_minor, summary.currency_code)}</strong></article>
            <article className="dashboard-kpi"><span>Net cash flow · {summary.currency_code}</span><strong>{formatMinorAmount(summary.net_cash_flow_minor, summary.currency_code)}</strong></article>
            <article className="dashboard-kpi"><span>Current account balance · {summary.currency_code}</span><strong>{formatMinorAmount(String(balanceByCurrency.get(summary.currency_code) ?? BigInt(0)), summary.currency_code)}</strong></article>
            <article className="dashboard-kpi"><span>Outstanding debt · {summary.currency_code}</span><strong>{formatMinorAmount(summary.outstanding_debt_minor, summary.currency_code)}</strong></article>
            <article className="dashboard-kpi"><span>Outstanding credit · {summary.currency_code}</span><strong>{formatMinorAmount(summary.outstanding_credit_minor, summary.currency_code)}</strong></article>
          </div>
        ))}
        {currencies.length === 0 && <EmptyState title="No report currency" description="Set a preferred currency in Settings to see a financial overview." />}
      </section>

      <div className="dashboard-grid">
        <article className="dashboard-panel">
          <div className="dashboard-panel-heading"><h2>Income vs expenses</h2><span>{report.period}</span></div>
          {currencies.length === 0 ? <EmptyState title="No activity yet" description="Income and expenses will appear here as you record them." /> : currencies.map((summary) => {
            const income = Number(summary.income_minor);
            const expenses = Number(summary.expense_minor);
            const max = Math.max(income, expenses, 1);
            return (
              <div className="dashboard-chart" key={summary.currency_code}>
                <strong>{summary.currency_code}</strong>
                <div className="dashboard-chart-row"><span>Income</span><i className="dashboard-chart-track"><b className="dashboard-chart-income" style={{ width: `${income / max * 100}%` }} /></i><small>{formatMinorAmount(summary.income_minor, summary.currency_code)}</small></div>
                <div className="dashboard-chart-row"><span>Expenses</span><i className="dashboard-chart-track"><b className="dashboard-chart-expense" style={{ width: `${expenses / max * 100}%` }} /></i><small>{formatMinorAmount(summary.expense_minor, summary.currency_code)}</small></div>
              </div>
            );
          })}
        </article>
        <article className="dashboard-panel">
          <div className="dashboard-panel-heading"><h2>Expense categories</h2><Link href="/reports">Full report</Link></div>
          {currencies.flatMap((summary) => summary.expense_categories.map((category) => ({ summary, category }))).length === 0 ? (
            <EmptyState title="No expenses in this period" description="Category totals appear when posted expenses are available." />
          ) : currencies.map((summary) => (
            <div className="dashboard-category-group" key={summary.currency_code}>
              {summary.expense_categories.slice(0, 5).map((category) => (
                <div className="dashboard-category-row" key={`${summary.currency_code}-${category.category}`}>
                  <span>{category.category}</span><strong>{formatMinorAmount(category.amount_minor, summary.currency_code)}</strong>
                  <i><b style={{ width: `${Math.min(100, Number(category.percentage))}%` }} /></i>
                </div>
              ))}
            </div>
          ))}
        </article>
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
