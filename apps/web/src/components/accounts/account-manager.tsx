"use client";

import { useState, type FormEvent } from "react";
import { useRouter } from "next/navigation";
import { formatMinorAmount } from "@/lib/finance/format-money";

type Account = {
  id: string;
  name: string;
  account_type: string;
  currency_code: string;
  balance_minor: number;
};

type Props = {
  workspaceId: string;
  currency: string;
  accounts: Account[];
};

export function AccountManager({ workspaceId, currency, accounts }: Props) {
  const router = useRouter();
  const [name, setName] = useState("");
  const [accountType, setAccountType] = useState("cash");
  const [pending, setPending] = useState(false);
  const [error, setError] = useState("");

  async function createAccount(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setPending(true);
    setError("");

    try {
      const response = await fetch("/api/v1/accounts", {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "Idempotency-Key": crypto.randomUUID(),
        },
        body: JSON.stringify({
          workspace_id: workspaceId,
          name: name.trim(),
          account_type: accountType,
          currency_code: currency,
          opening_balance_minor: 0,
        }),
      });
      const result = await response.json();
      if (!response.ok || result.success !== true) {
        setError(
          typeof result.error?.message === "string"
            ? result.error.message
            : "Account could not be created. Please try again.",
        );
        return;
      }

      setName("");
      router.refresh();
    } catch {
      setError("Account could not be created. Check your connection and try again.");
    } finally {
      setPending(false);
    }
  }

  return (
    <div className="account-manager">
      {accounts.length === 0 ? (
        <p className="account-manager-intro">
          Add an active account in {currency} to start tracking balances and allow your linked Telegram bot to record transactions.
        </p>
      ) : (
        <ul className="finance-record-list account-record-list">
          {accounts.map((account) => (
            <li className="finance-record-row" key={account.id}>
              <span className="finance-record-icon" aria-hidden="true">◈</span>
              <span className="finance-record-copy">
                <strong>{account.name}</strong>
                <small>{account.account_type.replaceAll("_", " ")} · {account.currency_code}</small>
              </span>
              <strong className="finance-record-amount">
                {formatMinorAmount(account.balance_minor, account.currency_code)}
              </strong>
            </li>
          ))}
        </ul>
      )}

      <form className="account-create-form" onSubmit={createAccount}>
        <h2>Add an account</h2>
        <label className="auth-field" htmlFor="account-name">
          <span>Account name</span>
          <input
            id="account-name"
            maxLength={100}
            onChange={(event) => setName(event.target.value)}
            placeholder="Cash wallet"
            required
            value={name}
          />
        </label>
        <label className="auth-field" htmlFor="account-type">
          <span>Account type</span>
          <select id="account-type" onChange={(event) => setAccountType(event.target.value)} value={accountType}>
            <option value="cash">Cash</option>
            <option value="bank">Bank</option>
            <option value="mobile_wallet">Mobile wallet</option>
            <option value="savings">Savings</option>
          </select>
        </label>
        {error && <p className="auth-message auth-message--error" role="alert">{error}</p>}
        <button className="auth-submit" disabled={pending || !name.trim()} type="submit">
          {pending ? "Creating..." : "Create account"}
        </button>
      </form>
    </div>
  );
}
