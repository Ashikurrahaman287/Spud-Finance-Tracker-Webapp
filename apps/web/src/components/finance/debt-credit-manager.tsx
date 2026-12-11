"use client";

import { useCallback, useEffect, useState, type FormEvent } from "react";
import { useRouter } from "next/navigation";
import { formatMinorAmount } from "@/lib/finance/format-money";

type RecordType = "debt" | "credit";
type Obligation = {
  id: string;
  record_type: RecordType;
  person_name: string;
  original_principal_minor: number;
  outstanding_minor: number;
  currency_code: string;
  description: string;
  opened_on: string;
  due_on: string | null;
  status: "outstanding" | "partially_settled" | "settled";
};
type Event = {
  id: string;
  event_type: "opened" | "repayment" | "collection";
  principal_minor: number;
  interest_minor: number;
  fees_minor: number;
  balance_after_minor: number;
  status_after: string;
  transaction_date: string;
};
type Props = {
  recordType: RecordType;
  workspaceId: string;
  currency: string;
  timezone: string;
};

const zeroDecimal = new Set(["BIF", "CLP", "DJF", "GNF", "ISK", "JPY", "KMF", "KRW", "PYG", "RWF", "UGX", "UYI", "VND", "VUV", "XAF", "XOF", "XPF"]);
const threeDecimal = new Set(["BHD", "IQD", "JOD", "KWD", "LYD", "OMR", "TND"]);

function fractionDigits(currency: string): number {
  if (zeroDecimal.has(currency)) return 0;
  if (threeDecimal.has(currency)) return 3;
  return 2;
}

function amountMinor(value: string, currency: string, allowZero = false): string | null {
  const digits = fractionDigits(currency);
  const match = /^(\d{1,13})(?:\.(\d+))?$/.exec(value.trim());
  if (!match || (match[2] ?? "").length > digits) return null;
  const amount = BigInt(`${match[1]}${(match[2] ?? "").padEnd(digits, "0")}`);
  return amount > BigInt(9_000_000_000_000_000) || (!allowZero && amount === BigInt(0)) ? null : amount.toString();
}

function todayInTimezone(timezone: string): string {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: timezone || "UTC",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(new Date());
  const values = Object.fromEntries(parts.map((part) => [part.type, part.value]));
  return `${values.year}-${values.month}-${values.day}`;
}

async function responseData(response: Response): Promise<Record<string, unknown> | null> {
  const result: unknown = await response.json();
  if (!response.ok || !result || typeof result !== "object" || !("success" in result) || result.success !== true || !("data" in result) || !result.data || typeof result.data !== "object") return null;
  return result.data as Record<string, unknown>;
}

export function DebtCreditManager({ recordType, workspaceId, currency, timezone }: Props) {
  const router = useRouter();
  const [records, setRecords] = useState<Obligation[]>([]);
  const [selectedRecord, setSelectedRecord] = useState<Obligation | null>(null);
  const [events, setEvents] = useState<Event[]>([]);
  const [showAll, setShowAll] = useState(false);
  const [search, setSearch] = useState("");
  const [loading, setLoading] = useState(false);
  const [pending, setPending] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");
  const [creating, setCreating] = useState(false);
  const [confirmCreate, setConfirmCreate] = useState(false);
  const [personName, setPersonName] = useState("");
  const [principal, setPrincipal] = useState("");
  const [description, setDescription] = useState("");
  const [openedOn, setOpenedOn] = useState(() => todayInTimezone(timezone));
  const [dueOn, setDueOn] = useState("");
  const [settlement, setSettlement] = useState<Obligation | null>(null);
  const [confirmSettlement, setConfirmSettlement] = useState(false);
  const [settlePrincipal, setSettlePrincipal] = useState("");
  const [interest, setInterest] = useState("0");
  const [fees, setFees] = useState("0");
  const [settlementDate, setSettlementDate] = useState(() => todayInTimezone(timezone));
  const [editing, setEditing] = useState<Obligation | null>(null);
  const [editPerson, setEditPerson] = useState("");
  const [editDescription, setEditDescription] = useState("");
  const [editDueOn, setEditDueOn] = useState("");

  const loadRecords = useCallback(async (searchTerm = "") => {
    setLoading(true);
    setError("");
    const params = new URLSearchParams({ type: recordType, all: String(showAll) });
    if (searchTerm.trim()) params.set("search", searchTerm.trim());
    try {
      const data = await responseData(await fetch(`/api/v1/debt-credit?${params}`, { cache: "no-store" }));
      if (!data || !Array.isArray(data.records)) {
        setError("Records could not be loaded. Check your workspace access.");
        return;
      }
      setRecords(data.records as Obligation[]);
    } catch {
      setError("Records could not be loaded. Check your connection and try again.");
    } finally {
      setLoading(false);
    }
  }, [recordType, showAll]);

  useEffect(() => {
    const timer = window.setTimeout(() => { void loadRecords(); }, 0);
    return () => window.clearTimeout(timer);
  }, [loadRecords]);

  async function openDetails(record: Obligation) {
    setPending(true);
    setError("");
    try {
      const params = new URLSearchParams({ type: recordType, id: record.id, history: "true" });
      const data = await responseData(await fetch(`/api/v1/debt-credit?${params}`, { cache: "no-store" }));
      if (!data || !data.record || !Array.isArray(data.events)) {
        setError("Record details could not be loaded.");
        return;
      }
      setSelectedRecord(data.record as Obligation);
      setEvents(data.events as Event[]);
    } catch {
      setError("Record details could not be loaded. Check your connection and try again.");
    } finally {
      setPending(false);
    }
  }

  function reviewCreation(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const minor = amountMinor(principal, currency);
    if (!personName.trim() || !minor || !openedOn || (dueOn && dueOn < openedOn)) {
      setError("Enter a person, valid principal, and valid dates.");
      return;
    }
    setError("");
    setConfirmCreate(true);
  }

  async function saveCreation() {
    const minor = amountMinor(principal, currency);
    if (!minor) return;
    setPending(true);
    setError("");
    try {
      const data = await responseData(await fetch("/api/v1/debt-credit", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          action: "create",
          workspace_id: workspaceId,
          record_type: recordType,
          person_name: personName.trim(),
          amount: principal.trim(),
          description: description.trim(),
          opened_on: openedOn,
          due_on: dueOn || null,
          draft_id: crypto.randomUUID(),
        }),
      }));
      if (!data) {
        setError("Record could not be created. Check your active account and transaction date.");
        return;
      }
      setNotice(`${recordType === "debt" ? "Debt" : "Credit"} recorded.`);
      setCreating(false);
      setConfirmCreate(false);
      setPersonName("");
      setPrincipal("");
      setDescription("");
      setDueOn("");
      await loadRecords(search);
      router.refresh();
    } catch {
      setError("Record could not be created. Check your connection and try again.");
    } finally {
      setPending(false);
    }
  }

  function reviewSettlement(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!settlement) return;
    const principalMinor = amountMinor(settlePrincipal, currency);
    const interestMinor = amountMinor(interest || "0", currency, true);
    const feesMinor = amountMinor(fees || "0", currency, true);
    if (!principalMinor || !interestMinor || !feesMinor || BigInt(principalMinor) > BigInt(settlement.outstanding_minor) || !settlementDate) {
      setError("Enter valid settlement amounts no greater than the outstanding principal.");
      return;
    }
    setError("");
    setConfirmSettlement(true);
  }

  async function saveSettlement() {
    if (!settlement) return;
    const principalMinor = amountMinor(settlePrincipal, currency);
    const interestMinor = amountMinor(interest || "0", currency, true);
    const feesMinor = amountMinor(fees || "0", currency, true);
    if (!principalMinor || !interestMinor || !feesMinor) return;
    setPending(true);
    setError("");
    try {
      const data = await responseData(await fetch("/api/v1/debt-credit", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          action: "settle",
          workspace_id: workspaceId,
          record_type: recordType,
          obligation_id: settlement.id,
          principal_amount: settlePrincipal,
          interest_amount: interest || "0",
          fees_amount: fees || "0",
          event_date: settlementDate,
          draft_id: crypto.randomUUID(),
        }),
      }));
      if (!data) {
        setError("Payment could not be recorded. Check the balance and active account.");
        return;
      }
      setNotice(recordType === "debt" ? "Repayment recorded." : "Collection recorded.");
      setSettlement(null);
      setConfirmSettlement(false);
      setSettlePrincipal("");
      setInterest("0");
      setFees("0");
      await loadRecords(search);
      if (selectedRecord?.id === settlement.id) await openDetails({ ...settlement, outstanding_minor: Number(data.balance_minor) });
      router.refresh();
    } catch {
      setError("Payment could not be recorded. Check your connection and try again.");
    } finally {
      setPending(false);
    }
  }

  function beginEdit(record: Obligation) {
    setEditing(record);
    setEditPerson(record.person_name);
    setEditDescription(record.description);
    setEditDueOn(record.due_on ?? "");
  }

  async function saveEdit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!editing) return;
    setPending(true);
    setError("");
    try {
      const data = await responseData(await fetch("/api/v1/debt-credit", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          action: "edit",
          workspace_id: workspaceId,
          record_type: recordType,
          obligation_id: editing.id,
          person_name: editPerson.trim(),
          description: editDescription.trim(),
          due_on: editDueOn || null,
        }),
      }));
      if (!data) {
        setError("Record details could not be updated.");
        return;
      }
      setEditing(null);
      setNotice("Record details updated.");
      await loadRecords(search);
      router.refresh();
    } catch {
      setError("Record details could not be updated. Check your connection and try again.");
    } finally {
      setPending(false);
    }
  }

  const title = recordType === "debt" ? "Debt" : "Credit";
  const settlementWord = recordType === "debt" ? "repayment" : "collection";

  return (
    <div className="obligation-manager">
      <div className="obligation-toolbar">
        <div className="transaction-type-toggle" aria-label={`${title} records`}>
          <button type="button" className={!showAll ? "is-selected" : ""} aria-pressed={!showAll} onClick={() => setShowAll(false)}>Outstanding</button>
          <button type="button" className={showAll ? "is-selected" : ""} aria-pressed={showAll} onClick={() => setShowAll(true)}>All records</button>
        </div>
        <form className="obligation-search" onSubmit={(event) => { event.preventDefault(); void loadRecords(search); }}>
          <label className="auth-field"><span>Search person</span><input value={search} maxLength={100} onChange={(event) => setSearch(event.target.value)} /></label>
          <button className="ui-button ui-button--outline" type="submit" disabled={loading}>Search</button>
        </form>
        <button className="ui-button ui-button--primary" type="button" onClick={() => { setCreating((value) => !value); setConfirmCreate(false); }}>{recordType === "debt" ? "Add debt" : "Add credit"}</button>
      </div>
      {error && <p className="auth-message auth-message--error" role="alert">{error}</p>}
      {notice && <p className="auth-message auth-message--notice" role="status">{notice}</p>}

      {creating && !confirmCreate && (
        <form className="transaction-create-form" onSubmit={reviewCreation}>
          <h2>{recordType === "debt" ? "Record borrowed money" : "Record money lent"}</h2>
          <div className="transaction-form-grid">
            <label className="auth-field"><span>Person</span><input maxLength={120} required value={personName} onChange={(event) => setPersonName(event.target.value)} /></label>
            <label className="auth-field"><span>Principal ({currency})</span><input inputMode="decimal" required value={principal} onChange={(event) => setPrincipal(event.target.value)} /></label>
            <label className="auth-field"><span>Description (optional)</span><input maxLength={500} value={description} onChange={(event) => setDescription(event.target.value)} /></label>
            <label className="auth-field"><span>{recordType === "debt" ? "Borrowing date" : "Lending date"}</span><input type="date" required value={openedOn} onChange={(event) => setOpenedOn(event.target.value)} /></label>
            <label className="auth-field"><span>{recordType === "debt" ? "Due date (optional)" : "Expected repayment (optional)"}</span><input type="date" value={dueOn} onChange={(event) => setDueOn(event.target.value)} /></label>
          </div>
          <button className="ui-button ui-button--primary" type="submit">Review {recordType}</button>
        </form>
      )}
      {creating && confirmCreate && (
        <section className="obligation-confirmation" aria-label="Confirm record">
          <h2>Confirm {recordType}</h2>
          <p>Person: <strong>{personName}</strong></p>
          <p>Original principal: <strong>{formatMinorAmount(amountMinor(principal, currency) ?? "0", currency)}</strong></p>
          <p>Date: {openedOn} · Due: {dueOn || "None"}</p>
          <div className="transaction-row-actions"><button className="ui-button ui-button--primary" type="button" disabled={pending} onClick={() => void saveCreation()}>{pending ? "Saving..." : "Confirm and save"}</button><button className="ui-button ui-button--outline" type="button" onClick={() => setConfirmCreate(false)}>Back</button><button className="ui-button ui-button--ghost" type="button" onClick={() => { setCreating(false); setConfirmCreate(false); }}>Cancel</button></div>
        </section>
      )}

      {loading ? <p className="reports-loading" role="status">Loading records...</p> : records.length === 0 ? <p className="report-empty">No {showAll ? "records" : "outstanding records"} found.</p> : (
        <div className="finance-table-wrap">
          <table className="finance-table">
            <thead><tr><th>Person</th><th>Opened</th><th>Due</th><th>Status</th><th>Original</th><th>Outstanding</th><th>Actions</th></tr></thead>
            <tbody>{records.map((record) => (
              <tr key={record.id}>
                <td>{record.person_name}<br /><small>{record.description || "—"}</small></td>
                <td>{record.opened_on}</td><td>{record.due_on || "—"}</td>
                <td>{record.status === "settled" ? "Settled" : record.status === "partially_settled" ? "Partially settled" : "Outstanding"}</td>
                <td>{formatMinorAmount(record.original_principal_minor, record.currency_code)}</td>
                <td>{formatMinorAmount(record.outstanding_minor, record.currency_code)}</td>
                <td><div className="transaction-row-actions"><button className="ui-button ui-button--ghost" type="button" onClick={() => void openDetails(record)}>Details / history</button>{record.status !== "settled" && <><button className="ui-button ui-button--outline" type="button" onClick={() => { setSettlement(record); setConfirmSettlement(false); setSettlementDate(todayInTimezone(timezone)); }}>Record {settlementWord}</button><button className="ui-button ui-button--ghost" type="button" onClick={() => beginEdit(record)}>Edit</button></>}</div></td>
              </tr>
            ))}</tbody>
          </table>
        </div>
      )}

      {editing && (
        <form className="transaction-create-form" onSubmit={saveEdit}>
          <h2>Edit permitted details</h2>
          <div className="transaction-form-grid">
            <label className="auth-field"><span>Person</span><input maxLength={120} required value={editPerson} onChange={(event) => setEditPerson(event.target.value)} /></label>
            <label className="auth-field"><span>Description</span><input maxLength={500} value={editDescription} onChange={(event) => setEditDescription(event.target.value)} /></label>
            <label className="auth-field"><span>Due date</span><input type="date" value={editDueOn} onChange={(event) => setEditDueOn(event.target.value)} /></label>
          </div>
          <div className="transaction-row-actions"><button className="ui-button ui-button--primary" type="submit" disabled={pending}>{pending ? "Saving..." : "Save details"}</button><button className="ui-button ui-button--outline" type="button" onClick={() => setEditing(null)}>Cancel</button></div>
        </form>
      )}

      {settlement && !confirmSettlement && (
        <form className="transaction-create-form" onSubmit={reviewSettlement}>
          <h2>Record {settlementWord}</h2>
          <p>Person: <strong>{settlement.person_name}</strong> · Outstanding principal: <strong>{formatMinorAmount(settlement.outstanding_minor, settlement.currency_code)}</strong></p>
          <div className="transaction-form-grid">
            <label className="auth-field"><span>Principal {recordType === "debt" ? "repaid" : "collected"} ({currency})</span><input inputMode="decimal" required value={settlePrincipal} onChange={(event) => setSettlePrincipal(event.target.value)} /></label>
            <label className="auth-field"><span>Interest {recordType === "debt" ? "paid" : "received"} (optional)</span><input inputMode="decimal" value={interest} onChange={(event) => setInterest(event.target.value)} /></label>
            <label className="auth-field"><span>Fees / charges (optional)</span><input inputMode="decimal" value={fees} onChange={(event) => setFees(event.target.value)} /></label>
            <label className="auth-field"><span>Date</span><input type="date" required value={settlementDate} onChange={(event) => setSettlementDate(event.target.value)} /></label>
          </div>
          <button className="ui-button ui-button--primary" type="submit">Review {settlementWord}</button>
        </form>
      )}
      {settlement && confirmSettlement && (
        <section className="obligation-confirmation" aria-label="Confirm settlement">
          <h2>Confirm {settlementWord}</h2>
          <p>{recordType === "debt" ? "Amount repaid" : "Amount collected"}: <strong>{formatMinorAmount(amountMinor(settlePrincipal, currency) ?? "0", currency)}</strong></p>
          <p>Interest: {formatMinorAmount(amountMinor(interest || "0", currency, true) ?? "0", currency)} · Fees: {formatMinorAmount(amountMinor(fees || "0", currency, true) ?? "0", currency)}</p>
          <p>Remaining principal: {formatMinorAmount((BigInt(settlement.outstanding_minor) - BigInt(amountMinor(settlePrincipal, currency) ?? "0")).toString(), currency)} · Date: {settlementDate}</p>
          <div className="transaction-row-actions"><button className="ui-button ui-button--primary" type="button" disabled={pending} onClick={() => void saveSettlement()}>{pending ? "Saving..." : "Confirm and save"}</button><button className="ui-button ui-button--outline" type="button" onClick={() => setConfirmSettlement(false)}>Back</button><button className="ui-button ui-button--ghost" type="button" onClick={() => { setSettlement(null); setConfirmSettlement(false); }}>Cancel</button></div>
        </section>
      )}

      {selectedRecord && (
        <section className="obligation-history">
          <div className="page-heading-row"><h2>History · {selectedRecord.person_name}</h2><button className="ui-button ui-button--ghost" type="button" onClick={() => { setSelectedRecord(null); setEvents([]); }}>Close</button></div>
          <p>Original principal: {formatMinorAmount(selectedRecord.original_principal_minor, selectedRecord.currency_code)} · Outstanding: {formatMinorAmount(selectedRecord.outstanding_minor, selectedRecord.currency_code)} · {selectedRecord.status}</p>
          {events.length === 0 ? <p className="report-empty">No history events.</p> : <ol className="obligation-event-list">{events.map((event) => <li key={event.id}><strong>{event.event_type === "opened" ? "Opened" : event.event_type === "repayment" ? "Repayment" : "Collection"}</strong><span>{new Date(event.transaction_date).toLocaleDateString()}</span><span>Principal: {formatMinorAmount(event.principal_minor, selectedRecord.currency_code)}</span><span>Interest: {formatMinorAmount(event.interest_minor, selectedRecord.currency_code)} · Fees: {formatMinorAmount(event.fees_minor, selectedRecord.currency_code)}</span><span>Remaining: {formatMinorAmount(event.balance_after_minor, selectedRecord.currency_code)}</span></li>)}</ol>}
        </section>
      )}
    </div>
  );
}
