"use client";

import { useState, type FormEvent } from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";

type Account = {
  id: string;
  name: string;
  currency_code: string;
};

type Category = {
  id: string;
  name: string;
  category_type: string;
};

type Props = {
  workspaceId: string;
  accounts: Account[];
  categories: Category[];
};

const zeroDecimalCurrencies = new Set([
  "BIF", "CLP", "DJF", "GNF", "ISK", "JPY", "KMF", "KRW",
  "PYG", "RWF", "UGX", "UYI", "VND", "VUV", "XAF", "XOF", "XPF",
]);
const threeDecimalCurrencies = new Set([
  "BHD", "IQD", "JOD", "KWD", "LYD", "OMR", "TND",
]);

function minorUnits(currency: string): number {
  if (zeroDecimalCurrencies.has(currency)) return 0;
  if (threeDecimalCurrencies.has(currency)) return 3;
  return 2;
}

function localDate(date: Date): string {
  const year = date.getFullYear();
  const month = String(date.getMonth() + 1).padStart(2, "0");
  const day = String(date.getDate()).padStart(2, "0");
  return `${year}-${month}-${day}`;
}

function parseAmountMinor(value: string, digits: number): number | null {
  const match = /^(\d{1,13})(?:\.(\d+))?$/.exec(value.trim());
  if (!match) return null;
  const fraction = match[2] ?? "";
  if (fraction.length > digits) return null;

  const minor = Number(`${match[1]}${fraction.padEnd(digits, "0")}`);
  if (!Number.isSafeInteger(minor) || minor < 1 || minor > 9_000_000_000_000_000) return null;
  return minor;
}

export function TransactionManager({ workspaceId, accounts, categories }: Props) {
  const router = useRouter();
  const [transactionType, setTransactionType] = useState<"expense" | "income">("expense");
  const [accountId, setAccountId] = useState(accounts[0]?.id ?? "");
  const selectedAccount = accounts.find((account) => account.id === accountId);
  const matchingCategories = categories.filter(
    (category) => category.category_type === transactionType,
  );
  const [categoryId, setCategoryId] = useState("");
  const [amount, setAmount] = useState("");
  const [description, setDescription] = useState("");
  const [date, setDate] = useState(() => localDate(new Date()));
  const [pending, setPending] = useState(false);
  const [error, setError] = useState("");
  const [message, setMessage] = useState("");

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!selectedAccount) {
      setError("Create an active account before recording a transaction.");
      return;
    }

    const digits = minorUnits(selectedAccount.currency_code);
    const amountMinor = parseAmountMinor(amount, digits);
    if (amountMinor === null) {
      setError(
        digits === 0
          ? `Enter a positive whole amount in ${selectedAccount.currency_code}.`
          : `Enter a positive amount with no more than ${digits} decimal places.`,
      );
      return;
    }

    setPending(true);
    setError("");
    setMessage("");
    try {
      const selectedDate = date === localDate(new Date())
        ? new Date()
        : new Date(`${date}T12:00:00`);
      const response = await fetch("/api/v1/transactions", {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "Idempotency-Key": crypto.randomUUID(),
        },
        body: JSON.stringify({
          workspace_id: workspaceId,
          account_id: selectedAccount.id,
          transaction_type: transactionType,
          amount_minor: amountMinor,
          currency_code: selectedAccount.currency_code,
          transaction_date: selectedDate.toISOString(),
          description: description.trim(),
          ...(categoryId ? { category_id: categoryId } : {}),
        }),
      });
      const result: unknown = await response.json();
      if (
        !response.ok ||
        !result ||
        typeof result !== "object" ||
        !("success" in result) ||
        result.success !== true
      ) {
        const apiMessage =
          result &&
          typeof result === "object" &&
          "error" in result &&
          result.error &&
          typeof result.error === "object" &&
          "message" in result.error &&
          typeof result.error.message === "string"
            ? result.error.message
            : "";
        setError(apiMessage || "Transaction could not be saved. Please try again.");
        return;
      }

      setAmount("");
      setDescription("");
      setCategoryId("");
      setMessage(`${transactionType === "income" ? "Income" : "Expense"} saved.`);
      router.refresh();
    } catch {
      setError("Transaction could not be saved. Check your connection and try again.");
    } finally {
      setPending(false);
    }
  }

  return (
    <form className="transaction-create-form" onSubmit={submit}>
      <div className="transaction-form-heading">
        <div>
          <h2>Add a transaction</h2>
          <p>Record income or an expense here or in your linked Telegram chat.</p>
        </div>
        <div className="transaction-type-toggle" aria-label="Transaction type">
          <button
            aria-pressed={transactionType === "expense"}
            className={transactionType === "expense" ? "is-selected" : ""}
            onClick={() => {
              setTransactionType("expense");
              setCategoryId("");
            }}
            type="button"
          >
            Expense
          </button>
          <button
            aria-pressed={transactionType === "income"}
            className={transactionType === "income" ? "is-selected" : ""}
            onClick={() => {
              setTransactionType("income");
              setCategoryId("");
            }}
            type="button"
          >
            Income
          </button>
        </div>
      </div>
      {transactionType === "expense" && (
        <p className="transaction-form-note">
          Telegram debt and credit principal is tracked separately from income and expenses; interest and fees are recorded separately.
        </p>
      )}
      {accounts.length === 0 ? (
        <p className="transaction-form-note">
          Add an active financial account on the <Link href="/accounts">Accounts page</Link> before recording transactions.
        </p>
      ) : (
        <div className="transaction-form-grid">
          <label className="auth-field" htmlFor="transaction-account">
            <span>Account</span>
            <select
              id="transaction-account"
              onChange={(event) => setAccountId(event.target.value)}
              required
              value={accountId}
            >
              {accounts.map((account) => (
                <option key={account.id} value={account.id}>
                  {account.name} · {account.currency_code}
                </option>
              ))}
            </select>
          </label>
          <label className="auth-field" htmlFor="transaction-amount">
            <span>Amount ({selectedAccount?.currency_code ?? "currency"})</span>
            <input
              autoComplete="off"
              id="transaction-amount"
              inputMode="decimal"
              maxLength={18}
              onChange={(event) => setAmount(event.target.value)}
              placeholder={selectedAccount ? (minorUnits(selectedAccount.currency_code) === 0 ? "250" : "250.00") : ""}
              required
              value={amount}
            />
          </label>
          <label className="auth-field" htmlFor="transaction-description">
            <span>Description</span>
            <input
              id="transaction-description"
              maxLength={500}
              onChange={(event) => setDescription(event.target.value)}
              placeholder={transactionType === "income" ? "Salary" : "Lunch"}
              required
              value={description}
            />
          </label>
          <label className="auth-field" htmlFor="transaction-date">
            <span>Date</span>
            <input
              id="transaction-date"
              onChange={(event) => setDate(event.target.value)}
              required
              type="date"
              value={date}
            />
          </label>
          {matchingCategories.length > 0 && (
            <label className="auth-field" htmlFor="transaction-category">
              <span>Category (optional)</span>
              <select
                id="transaction-category"
                onChange={(event) => setCategoryId(event.target.value)}
                value={categoryId}
              >
                <option value="">No category</option>
                {matchingCategories.map((category) => (
                  <option key={category.id} value={category.id}>{category.name}</option>
                ))}
              </select>
            </label>
          )}
        </div>
      )}
      {error && <p className="auth-message auth-message--error" role="alert">{error}</p>}
      {message && <p className="auth-message auth-message--notice" role="status">{message}</p>}
      {accounts.length > 0 && (
        <button className="auth-submit transaction-submit" disabled={pending} type="submit">
          {pending ? "Saving..." : `Add ${transactionType}`}
        </button>
      )}
    </form>
  );
}
