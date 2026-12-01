import Link from "next/link";

export default function Home() {
  return (
    <main className="site-shell">
      <header className="topline">
        <Link className="wordmark" href="/" aria-label="Finance Tracker home">
          <span className="brand-mark" aria-hidden="true">F</span>
          <span>Finance Tracker</span>
        </Link>
        <span className="status-label">PROJECT FOUNDATION</span>
      </header>

      <section className="intro" aria-labelledby="page-title">
        <p className="eyebrow">Personal finance, thoughtfully built</p>
        <h1 id="page-title">Finance Tracker</h1>
        <p className="intro-copy">
          The foundation for a private finance workspace across web and Telegram.
        </p>
        <div className="platform-line" aria-label="Project platforms">
          <span>Web application</span>
          <span className="platform-divider" aria-hidden="true" />
          <span>Telegram bot</span>
          <span className="platform-divider" aria-hidden="true" />
          <span>Shared backend</span>
        </div>
      </section>

      <footer className="page-footer">
        <span>Private by design</span>
        <span>Foundation stage</span>
      </footer>
    </main>
  );
}
