"use client";

import { useState, type FormEvent } from "react";
import { useRouter } from "next/navigation";

type Category = {
  id: string;
  name: string;
  category_type: "income" | "expense";
  is_system: boolean;
  is_active: boolean;
};

type Props = {
  workspaceId: string;
  categories: Category[];
};

export function CategoryManager({ workspaceId, categories }: Props) {
  const router = useRouter();
  const [categoryType, setCategoryType] = useState<"income" | "expense">("expense");
  const [name, setName] = useState("");
  const [editingId, setEditingId] = useState<string | null>(null);
  const [editingName, setEditingName] = useState("");
  const [pending, setPending] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");
  const visibleCategories = categories.filter((category) => category.category_type === categoryType);

  async function createCategory(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const trimmedName = name.trim();
    if (!trimmedName || trimmedName.length > 80) {
      setError("Category names must contain 1 to 80 characters.");
      return;
    }
    setPending(true);
    setError("");
    setNotice("");
    try {
      const response = await fetch("/api/v1/categories", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ workspace_id: workspaceId, name: trimmedName, category_type: categoryType }),
      });
      const result: unknown = await response.json();
      if (!response.ok || !result || typeof result !== "object" || !("success" in result) || result.success !== true) {
        setError("Category could not be created. Check its name and your workspace access.");
        return;
      }
      setName("");
      setNotice("Category added.");
      router.refresh();
    } catch {
      setError("Category could not be created. Check your connection and try again.");
    } finally {
      setPending(false);
    }
  }

  async function updateCategory(category: Category, changes: { name?: string; is_active?: boolean }) {
    setPending(true);
    setError("");
    setNotice("");
    try {
      const response = await fetch("/api/v1/categories", {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ workspace_id: workspaceId, category_id: category.id, ...changes }),
      });
      const result: unknown = await response.json();
      if (!response.ok || !result || typeof result !== "object" || !("success" in result) || result.success !== true) {
        setError("Category could not be updated. Check its name and your workspace access.");
        return;
      }
      setEditingId(null);
      setNotice(changes.is_active === undefined ? "Category renamed." : changes.is_active ? "Category restored." : "Category archived.");
      router.refresh();
    } catch {
      setError("Category could not be updated. Check your connection and try again.");
    } finally {
      setPending(false);
    }
  }

  function submitRename(event: FormEvent<HTMLFormElement>, category: Category) {
    event.preventDefault();
    const nextName = editingName.trim();
    if (!nextName || nextName.length > 80) {
      setError("Category names must contain 1 to 80 characters.");
      return;
    }
    void updateCategory(category, { name: nextName });
  }

  return (
    <div className="category-manager">
      <div className="transaction-type-toggle" aria-label="Category type">
        <button type="button" aria-pressed={categoryType === "expense"} className={categoryType === "expense" ? "is-selected" : ""} onClick={() => setCategoryType("expense")}>Expenses</button>
        <button type="button" aria-pressed={categoryType === "income"} className={categoryType === "income" ? "is-selected" : ""} onClick={() => setCategoryType("income")}>Income</button>
      </div>
      <form className="category-create-form" onSubmit={createCategory}>
        <label className="auth-field" htmlFor="new-category-name">
          <span>New {categoryType} category</span>
          <input id="new-category-name" maxLength={80} required value={name} onChange={(event) => setName(event.target.value)} />
        </label>
        <button className="ui-button ui-button--primary" type="submit" disabled={pending || !name.trim()}>{pending ? "Saving..." : "Add category"}</button>
      </form>
      {error && <p className="auth-message auth-message--error" role="alert">{error}</p>}
      {notice && <p className="auth-message auth-message--notice" role="status">{notice}</p>}
      {visibleCategories.length === 0 ? (
        <p className="auth-message">No {categoryType} categories yet.</p>
      ) : (
        <div className="finance-table-wrap">
          <table className="finance-table">
            <thead><tr><th scope="col">Category</th><th scope="col">Kind</th><th scope="col">Status</th><th scope="col">Actions</th></tr></thead>
            <tbody>
              {visibleCategories.map((category) => (
                <tr key={category.id}>
                  <td>
                    {editingId === category.id ? (
                      <form className="category-rename-form" onSubmit={(event) => submitRename(event, category)}>
                        <input aria-label="Category name" maxLength={80} value={editingName} onChange={(event) => setEditingName(event.target.value)} />
                        <button className="ui-button ui-button--primary" type="submit" disabled={pending}>Save</button>
                        <button className="ui-button ui-button--outline" type="button" onClick={() => setEditingId(null)}>Cancel</button>
                      </form>
                    ) : category.name}
                    {category.is_system && <span className="ui-badge ui-badge--neutral category-system-badge">Default</span>}
                  </td>
                  <td>{category.category_type}</td>
                  <td>{category.is_active ? "Active" : "Archived"}</td>
                  <td>
                    <div className="category-actions">
                      {editingId !== category.id && <button className="ui-button ui-button--outline" type="button" disabled={pending} onClick={() => { setEditingId(category.id); setEditingName(category.name); }}>Rename</button>}
                      <button className="ui-button ui-button--ghost" type="button" disabled={pending} onClick={() => {
                        if (!category.is_active && !window.confirm(`Restore ${category.name}?`)) return;
                        if (category.is_active && !window.confirm(`Archive ${category.name}? Existing transactions will retain this category.`)) return;
                        void updateCategory(category, { is_active: !category.is_active });
                      }}>{category.is_active ? "Archive" : "Restore"}</button>
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
