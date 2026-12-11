"use client";

import { useState } from "react";
import { formatMinorAmount } from "@/lib/finance/format-money";

type CategoryTotal = {
  category: string;
  amount_minor: string;
  percentage: number;
};

type CurrencyReport = {
  currency_code: string;
  income_minor: string;
  income_count: number;
  income_categories: CategoryTotal[];
  expense_minor: string;
  expense_count: number;
  expense_categories: CategoryTotal[];
  net_cash_flow_minor: string;
  highest_expense: { amount_minor: number; description: string } | null;
  outstanding_debt_minor: string;
  outstanding_credit_minor: string;
  borrowed_principal_minor: string;
  repaid_principal_minor: string;
  lent_principal_minor: string;
  collected_principal_minor: string;
};

export type FinancialReport = {
  period: string;
  timezone: string;
  from_date: string;
  through_date: string;
  has_activity: boolean;
  currencies: CurrencyReport[];
};

const periodOptions = [
  { id: "today", label: "Today" },
  { id: "last7", label: "Last 7 days" },
  { id: "last30", label: "Last 30 days" },
] as const;

function money(amountMinor: number | string, currency: string): string {
  return formatMinorAmount(amountMinor, currency);
}

function amountWidth(amount: string, total: string): number {
  const totalAmount = Number(total);
  if (!totalAmount) return 0;
  return Math.min(100, Math.max(0, (Number(amount) / totalAmount) * 100));
}

export function FinancialReports({ initialReport }: { initialReport: FinancialReport | null }) {
  const [report, setReport] = useState(initialReport);
  const [period, setPeriod] = useState<string>(initialReport?.period ?? "last30");
  const [from, setFrom] = useState(initialReport?.from_date ?? "");
  const [through, setThrough] = useState(initialReport?.through_date ?? "");
  const [customRange, setCustomRange] = useState(false);
  const [pending, setPending] = useState(false);
  const [error, setError] = useState("");

  async function load(nextPeriod: string, startDate?: string, endDate?: string) {
    setPending(true);
    setError("");
    const params = new URLSearchParams({ period: nextPeriod });
    if (nextPeriod === "custom") {
      if (!startDate || !endDate || startDate > endDate) {
        setError("Choose a valid start and end date.");
        setPending(false);
        return;
      }
      params.set("from", startDate);
      params.set("to", endDate);
    }
    try {
      const response = await fetch(`/api/v1/reports/overview?${params}`, { cache: "no-store" });
      const result: unknown = await response.json();
      if (!response.ok || !result || typeof result !== "object" || !("success" in result) || result.success !== true || !("data" in result)) {
        setError("Report could not be loaded. Check your workspace and date range.");
        return;
      }
      const next = result.data as FinancialReport;
      setReport(next);
      setPeriod(nextPeriod);
    } catch {
      setError("Report could not be loaded. Check your connection and try again.");
    } finally {
      setPending(false);
    }
  }

  return (
    <div className="reports-view">
      <div className="reports-toolbar" aria-label="Report date range">
        {periodOptions.map((option) => (
          <button
            aria-pressed={!customRange && period === option.id}
            className={`report-period-button${!customRange && period === option.id ? " is-selected" : ""}`}
            key={option.id}
            onClick={() => {
              setCustomRange(false);
              void load(option.id);
            }}
            type="button"
          >
            {option.label}
          </button>
        ))}
        <button
          aria-pressed={customRange}
          className={`report-period-button${customRange ? " is-selected" : ""}`}
          onClick={() => setCustomRange(true)}
          type="button"
        >
          Custom range
        </button>
      </div>
      {customRange && (
        <form className="report-custom-range" onSubmit={(event) => { event.preventDefault(); void load("custom", from, through); }}>
          <label className="auth-field"><span>From</span><input type="date" value={from} onChange={(event) => setFrom(event.target.value)} required /></label>
          <label className="auth-field"><span>Through</span><input type="date" value={through} onChange={(event) => setThrough(event.target.value)} required /></label>
          <button className="ui-button ui-button--primary" type="submit" disabled={pending}>{pending ? "Loading..." : "Apply dates"}</button>
        </form>
      )}
      {error && <p className="auth-message auth-message--error" role="alert">{error}</p>}
      {pending && <p className="reports-loading" role="status">Updating report...</p>}
      {report && (
        <>
          <div className="report-period-caption">{report.from_date} – {report.through_date} · {report.timezone}</div>
          {!report.has_activity && <p className="auth-message">No financial activity in this date range.</p>}
          {report.currencies.map((summary) => (
            <section className="report-currency-section" key={summary.currency_code}>
              <h2>{summary.currency_code}</h2>
              <div className="report-kpi-grid">
                <article className="report-kpi"><span>Total income</span><strong>{money(summary.income_minor, summary.currency_code)}</strong><small>{summary.income_count} transactions</small></article>
                <article className="report-kpi"><span>Total expenses</span><strong>{money(summary.expense_minor, summary.currency_code)}</strong><small>{summary.expense_count} transactions</small></article>
                <article className="report-kpi"><span>Net cash flow</span><strong>{money(summary.net_cash_flow_minor, summary.currency_code)}</strong><small>Income minus expenses</small></article>
              </div>
              <div className="report-analysis-grid">
                <section className="report-analysis-panel">
                  <h3>Income by category</h3>
                  {summary.income_categories.length === 0 ? <p className="report-empty">No income in this range.</p> : summary.income_categories.map((category) => (
                    <div className="report-category-row" key={`income-${category.category}`}>
                      <div><span>{category.category}</span><strong>{money(category.amount_minor, summary.currency_code)} <small>{category.percentage.toFixed(1)}%</small></strong></div>
                      <span className="report-bar"><i className="report-bar--income" style={{ width: `${amountWidth(category.amount_minor, summary.income_minor)}%` }} /></span>
                    </div>
                  ))}
                </section>
                <section className="report-analysis-panel">
                  <h3>Expenses by category</h3>
                  {summary.expense_categories.length === 0 ? <p className="report-empty">No expenses in this range.</p> : summary.expense_categories.map((category) => (
                    <div className="report-category-row" key={`expense-${category.category}`}>
                      <div><span>{category.category}</span><strong>{money(category.amount_minor, summary.currency_code)} <small>{category.percentage.toFixed(1)}%</small></strong></div>
                      <span className="report-bar"><i className="report-bar--expense" style={{ width: `${amountWidth(category.amount_minor, summary.expense_minor)}%` }} /></span>
                    </div>
                  ))}
                </section>
              </div>
              <section className="report-analysis-panel report-debt-panel">
                <h3>Debt and credit</h3>
                <div className="report-debt-grid">
                  <div><span>Outstanding debt</span><strong>{money(summary.outstanding_debt_minor, summary.currency_code)}</strong></div>
                  <div><span>Outstanding credit</span><strong>{money(summary.outstanding_credit_minor, summary.currency_code)}</strong></div>
                  <div><span>Principal borrowed</span><strong>{money(summary.borrowed_principal_minor, summary.currency_code)}</strong></div>
                  <div><span>Principal repaid</span><strong>{money(summary.repaid_principal_minor, summary.currency_code)}</strong></div>
                  <div><span>Principal lent</span><strong>{money(summary.lent_principal_minor, summary.currency_code)}</strong></div>
                  <div><span>Principal collected</span><strong>{money(summary.collected_principal_minor, summary.currency_code)}</strong></div>
                </div>
                {summary.highest_expense && <p className="report-highest-expense">Highest expense: <strong>{money(summary.highest_expense.amount_minor, summary.currency_code)}</strong>{summary.highest_expense.description ? ` · ${summary.highest_expense.description}` : ""}</p>}
              </section>
            </section>
          ))}
        </>
      )}
    </div>
  );
}
