"use client";

import { useCallback, useEffect, useRef, useState, type FormEvent } from "react";
import { useRouter } from "next/navigation";
import { formatMinorAmount } from "@/lib/finance/format-money";

type Account = { id: string; name: string; currency_code: string };
type Category = { id: string; name: string; category_type: string };
type Transaction = {
  id: string;
  transaction_type: "income" | "expense" | "transfer";
  amount_minor: number;
  currency_code: string;
  transaction_date: string;
  description: string;
  status: string;
  source: string;
  category_names: string[];
};
type Props = {
  workspaceId: string;
  timezone: string;
  accounts: Account[];
  categories: Category[];
};

const zeroDecimal = new Set(["BIF", "CLP", "DJF", "GNF", "ISK", "JPY", "KMF", "KRW", "PYG", "RWF", "UGX", "UYI", "VND", "VUV", "XAF", "XOF", "XPF"]);
const threeDecimal = new Set(["BHD", "IQD", "JOD", "KWD", "LYD", "OMR", "TND"]);

function fractionDigits(currency: string): number {
  if (zeroDecimal.has(currency)) return 0;
  if (threeDecimal.has(currency)) return 3;
  return 2;
}

function minorToInput(value: number, currency: string): string {
  const digits = fractionDigits(currency);
  const factor = 10 ** digits;
  return digits === 0 ? String(value) : (value / factor).toFixed(digits);
}

function dateInTimezone(value: string, timezone: string): string {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: timezone || "UTC",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(new Date(value));
  const values = Object.fromEntries(parts.map((part) => [part.type, part.value]));
  return `${values.year}-${values.month}-${values.day}`;
}

function minorAmount(raw: string, currency: string): number | null {
  const digits = fractionDigits(currency);
  const match = /^(\d{1,13})(?:\.(\d+))?$/.exec(raw.trim());
  if (!match || (match[2] ?? "").length > digits) return null;
  const result = Number(`${match[1]}${(match[2] ?? "").padEnd(digits, "0")}`);
  return Number.isSafeInteger(result) && result > 0 && result <= 9_000_000_000_000_000 ? result : null;
}

export function TransactionHistory({ workspaceId, timezone, accounts, categories }: Props) {
  const router = useRouter();
  const [items, setItems] = useState<Transaction[]>([]);
  const [nextCursor, setNextCursor] = useState<string | null>(null);
  const [type, setType] = useState("");
  const [status, setStatus] = useState("posted");
  const [categoryId, setCategoryId] = useState("");
  const [from, setFrom] = useState("");
  const [to, setTo] = useState("");
  const [search, setSearch] = useState("");
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState("");
  const [editing, setEditing] = useState<Transaction | null>(null);
  const [editType, setEditType] = useState<"income" | "expense">("expense");
  const [editAccountId, setEditAccountId] = useState("");
  const [editCategoryId, setEditCategoryId] = useState("");
  const [editAmount, setEditAmount] = useState("");
  const [editDate, setEditDate] = useState("");
  const [editDescription, setEditDescription] = useState("");
  const [savingEdit, setSavingEdit] = useState(false);
  const [expandedId, setExpandedId] = useState<string | null>(null);
  const initialLoadCompleted = useRef(false);

  const load = useCallback(async (cursor?: string) => {
    setLoading(true);
    setError("");
    const params = new URLSearchParams({ limit: "25", sort: "newest" });
    params.set("workspace_id", workspaceId);
    if (type) params.set("type", type);
    if (status) params.set("status", status);
    if (categoryId) params.set("category_id", categoryId);
    if (from) params.set("from", from);
    if (to) params.set("to", to);
    if (search.trim()) params.set("search", search.trim());
    if (cursor) params.set("cursor", cursor);
    try {
      const response = await fetch(`/api/v1/transactions?${params}`, { cache: "no-store" });
      const result: unknown = await response.json();
      if (!response.ok || !result || typeof result !== "object" || !("success" in result) || result.success !== true || !("data" in result) || !result.data || typeof result.data !== "object" || !("items" in result.data) || !Array.isArray(result.data.items)) {
        setError("Transactions could not be loaded. Check your filters and try again.");
        return;
      }
      const responseData = result.data as { items: Transaction[]; next_cursor?: unknown };
      const records = responseData.items;
      setItems((current) => cursor ? [...current, ...records] : records);
      setNextCursor(typeof responseData.next_cursor === "string" ? responseData.next_cursor : null);
    } catch {
      setError("Transactions could not be loaded. Check your connection and try again.");
    } finally {
      setLoading(false);
    }
  }, [categoryId, from, search, status, to, type, workspaceId]);

  useEffect(() => {
    if (initialLoadCompleted.current) return;
    initialLoadCompleted.current = true;
    void load();
  }, [load]);

  useEffect(() => {
    const refresh = () => { void load(); };
    window.addEventListener("focus", refresh);
    window.addEventListener("finance:transactions-updated", refresh);
    return () => {
      window.removeEventListener("focus", refresh);
      window.removeEventListener("finance:transactions-updated", refresh);
    };
  }, [load]);

  function beginEdit(transaction: Transaction) {
    const compatible = accounts.find((account) => account.currency_code === transaction.currency_code);
    setEditing(transaction);
    setEditType(transaction.transaction_type === "income" ? "income" : "expense");
    setEditAccountId(compatible?.id ?? "");
    setEditCategoryId(categories.find((category) => category.name === transaction.category_names[0] && category.category_type === transaction.transaction_type)?.id ?? "");
    setEditAmount(minorToInput(transaction.amount_minor, transaction.currency_code));
    setEditDate(dateInTimezone(transaction.transaction_date, timezone));
    setEditDescription(transaction.description);
  }

  async function saveCorrection(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!editing) return;
    const account = accounts.find((item) => item.id === editAccountId);
    if (!account || account.currency_code !== editing.currency_code) {
      setError("Choose an active account in the transaction currency.");
      return;
    }
    const amountMinor = minorAmount(editAmount, account.currency_code);
    if (amountMinor === null || !editDate) {
      setError("Enter a valid amount and date.");
      return;
    }
    setSavingEdit(true);
    setError("");
    try {
      const response = await fetch("/api/v1/transactions", {
        method: "PATCH",
        headers: { "Content-Type": "application/json", "Idempotency-Key": crypto.randomUUID() },
        body: JSON.stringify({
          workspace_id: workspaceId,
          transaction_id: editing.id,
          account_id: account.id,
          transaction_type: editType,
          amount_minor: amountMinor,
          currency_code: account.currency_code,
          transaction_date: editDate,
          description: editDescription.trim(),
          ...(editCategoryId ? { category_id: editCategoryId } : {}),
        }),
      });
      const result: unknown = await response.json();
      if (!response.ok || !result || typeof result !== "object" || !("success" in result) || result.success !== true) {
        setError("Transaction correction could not be saved.");
        return;
      }
      setEditing(null);
      await load();
      router.refresh();
    } catch {
      setError("Transaction correction could not be saved. Check your connection and try again.");
    } finally {
      setSavingEdit(false);
    }
  }

  async function reverseTransaction(transaction: Transaction) {
    if (!window.confirm("Delete this transaction? The ledger will preserve an equal and opposite reversal for audit history.")) return;
    setError("");
    try {
      const response = await fetch("/api/v1/transactions", {
        method: "DELETE",
        headers: { "Content-Type": "application/json", "Idempotency-Key": crypto.randomUUID() },
        body: JSON.stringify({ workspace_id: workspaceId, transaction_id: transaction.id, reason: "Deleted from web transaction history" }),
      });
      const result: unknown = await response.json();
      if (!response.ok || !result || typeof result !== "object" || !("success" in result) || result.success !== true) {
        setError("Transaction could not be reversed.");
        return;
      }
      await load();
      router.refresh();
    } catch {
      setError("Transaction could not be reversed. Check your connection and try again.");
    }
  }

  const editCategories = categories.filter((category) => category.category_type === editType);

  return (
    <section className="transaction-history">
      <form className="transaction-filters" onSubmit={(event) => { event.preventDefault(); void load(); }}>
        <label className="auth-field"><span>Type</span><select value={type} onChange={(event) => setType(event.target.value)}><option value="">All</option><option value="income">Income</option><option value="expense">Expense</option><option value="transfer">Transfer</option></select></label>
        <label className="auth-field"><span>Status</span><select value={status} onChange={(event) => setStatus(event.target.value)}><option value="posted">Posted</option><option value="reversed">Reversed</option><option value="voided">Voided</option><option value="">All statuses</option></select></label>
        <label className="auth-field"><span>Category</span><select value={categoryId} onChange={(event) => setCategoryId(event.target.value)}><option value="">All categories</option>{categories.map((category) => <option key={category.id} value={category.id}>{category.name} · {category.category_type}</option>)}</select></label>
        <label className="auth-field"><span>From</span><input type="date" value={from} onChange={(event) => setFrom(event.target.value)} /></label>
        <label className="auth-field"><span>Through</span><input type="date" value={to} onChange={(event) => setTo(event.target.value)} /></label>
        <label className="auth-field transaction-search"><span>Search description</span><input maxLength={100} value={search} onChange={(event) => setSearch(event.target.value)} /></label>
        <button className="ui-button ui-button--primary" type="submit" disabled={loading}>{loading ? "Loading..." : "Apply filters"}</button>
      </form>
      {error && <p className="auth-message auth-message--error" role="alert">{error}</p>}
      {items.length === 0 && !loading ? <p className="report-empty">No transactions match these filters.</p> : (
        <div className="finance-table-wrap">
          <table className="finance-table">
            <thead><tr><th>Description</th><th>Type</th><th>Category</th><th>Date</th><th>Source</th><th>Status</th><th className="finance-table-amount">Amount</th><th>Actions</th></tr></thead>
            <tbody>
              {items.map((transaction) => (
                <tr key={transaction.id}>
                  <td>{transaction.description || "—"}</td>
                  <td>{transaction.transaction_type}</td>
                  <td>{transaction.category_names.length ? transaction.category_names.join(", ") : "Uncategorized"}</td>
                  <td>{new Intl.DateTimeFormat(undefined, { dateStyle: "medium", timeStyle: "short", timeZone: timezone }).format(new Date(transaction.transaction_date))}</td>
                  <td>{transaction.source}</td>
                  <td>{transaction.status}</td>
                  <td className="finance-table-amount">{formatMinorAmount(transaction.amount_minor, transaction.currency_code)}</td>
                  <td>
                    <div className="transaction-row-actions">
                      <button className="ui-button ui-button--ghost" type="button" onClick={() => setExpandedId(expandedId === transaction.id ? null : transaction.id)}>{expandedId === transaction.id ? "Hide" : "Details"}</button>
                      {transaction.status === "posted" && (transaction.transaction_type === "income" || transaction.transaction_type === "expense") && <button className="ui-button ui-button--outline" type="button" onClick={() => beginEdit(transaction)}>Edit</button>}
                      {transaction.status === "posted" && (transaction.transaction_type === "income" || transaction.transaction_type === "expense") && <button className="ui-button ui-button--destructive" type="button" onClick={() => void reverseTransaction(transaction)}>Delete</button>}
                    </div>
                    {expandedId === transaction.id && <p className="transaction-detail-copy">Record {transaction.id} · {transaction.category_names.join(", ") || "No category"} · {transaction.status}</p>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {nextCursor && <button className="ui-button ui-button--outline transaction-load-more" disabled={loading} onClick={() => void load(nextCursor)} type="button">{loading ? "Loading..." : "Load more"}</button>}
      {editing && (
        <section className="transaction-edit-panel" aria-labelledby="transaction-edit-title">
          <div className="page-heading-row"><h2 id="transaction-edit-title">Correct transaction</h2><button className="ui-button ui-button--ghost" type="button" onClick={() => setEditing(null)}>Close</button></div>
          <p>Posted transactions are immutable. Saving creates a ledger reversal and a corrected replacement.</p>
          <form className="transaction-form-grid" onSubmit={saveCorrection}>
            <label className="auth-field"><span>Type</span><select value={editType} onChange={(event) => { setEditType(event.target.value as "income" | "expense"); setEditCategoryId(""); }}><option value="income">Income</option><option value="expense">Expense</option></select></label>
            <label className="auth-field"><span>Account</span><select value={editAccountId} onChange={(event) => setEditAccountId(event.target.value)}>{accounts.filter((account) => account.currency_code === editing.currency_code).map((account) => <option key={account.id} value={account.id}>{account.name}</option>)}</select></label>
            <label className="auth-field"><span>Amount ({editing.currency_code})</span><input inputMode="decimal" value={editAmount} onChange={(event) => setEditAmount(event.target.value)} required /></label>
            <label className="auth-field"><span>Date</span><input type="date" value={editDate} onChange={(event) => setEditDate(event.target.value)} required /></label>
            <label className="auth-field"><span>Category</span><select value={editCategoryId} onChange={(event) => setEditCategoryId(event.target.value)}><option value="">Uncategorized</option>{editCategories.map((category) => <option key={category.id} value={category.id}>{category.name}</option>)}</select></label>
            <label className="auth-field"><span>Description</span><input maxLength={500} value={editDescription} onChange={(event) => setEditDescription(event.target.value)} /></label>
            <button className="ui-button ui-button--primary" disabled={savingEdit} type="submit">{savingEdit ? "Saving..." : "Save correction"}</button>
          </form>
        </section>
      )}
    </section>
  );
}
