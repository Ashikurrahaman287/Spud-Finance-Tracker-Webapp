import Link from "next/link";
import type { ReactNode } from "react";
import { LogoutButton } from "@/components/auth/logout-button";

const nav = [
  ["Dashboard", "/dashboard"],
  ["Accounts", "/accounts"],
  ["Transactions", "/transactions"],
  ["Debt", "/debts"],
  ["Credit", "/credits"],
  ["Reports", "/reports"],
  ["Settings", "/settings"],
] as const;
const mobileNav = [
  ["Home", "/dashboard"],
  ["Transactions", "/transactions"],
  ["Debt", "/debts"],
  ["Credit", "/credits"],
  ["Reports", "/reports"],
] as const;

export function AppShell({ children, title, displayName }: { children: ReactNode; title: string; displayName: string }) {
  const initials = displayName.split(/\s+/).filter(Boolean).slice(0, 2).map((part) => part[0]).join("").toUpperCase() || "FT";
  return (
    <div className="app-shell">
      <aside className="app-sidebar" aria-label="Primary navigation">
        <Link className="app-brand" href="/dashboard"><span className="brand-mark">F</span><span>Finance Tracker</span></Link>
        <nav className="app-nav">
          {nav.map(([label, href]) => <Link key={href} href={href}>{label}</Link>)}
        </nav>
        <div className="app-user"><span className="app-avatar">{initials}</span><span className="app-user-name">{displayName}</span></div>
      </aside>
      <div className="app-main">
        <header className="app-header"><h1>{title}</h1><div className="app-header-actions"><span className="app-avatar app-avatar--small">{initials}</span><LogoutButton /></div></header>
        <main className="app-content">{children}</main>
      </div>
      <nav className="app-mobile-nav" aria-label="Mobile navigation">
        {mobileNav.map(([label, href]) => <Link key={href} href={href}>{label}</Link>)}
      </nav>
    </div>
  );
}
