import Link from "next/link";

const features = [
  {
    number: "01",
    title: "Keep every entry together",
    description:
      "Record income and spending in one organized workspace, so your day-to-day activity is easier to follow.",
  },
  {
    number: "02",
    title: "See the bigger picture",
    description:
      "Use clear summaries and reports to understand where your money is going over time.",
  },
  {
    number: "03",
    title: "Log on your terms",
    description:
      "Use the web app, or connect the Telegram companion to record activity from a private chat.",
  },
];

export default function Home() {
  return (
    <main className="marketing-home">
      <header className="marketing-header">
        <Link className="marketing-brand" href="/" aria-label="Spud Finance Tracker home">
          <span className="marketing-brand-mark" aria-hidden="true">S</span>
          <span>Spud <strong>Finance Tracker</strong></span>
        </Link>

        <nav className="marketing-nav" aria-label="Main navigation">
          <Link href="#features">Features</Link>
          <Link href="#how-it-works">How it works</Link>
          <Link className="marketing-nav-login" href="/login">Sign in</Link>
          <Link className="marketing-nav-signup" href="/register">Create account</Link>
        </nav>
      </header>

      <section className="marketing-hero" aria-labelledby="hero-title">
        <div className="marketing-hero-copy">
          <p className="marketing-eyebrow">
            <span className="marketing-eyebrow-dot" aria-hidden="true" />
            A calmer way to manage your money
          </p>
          <h1 id="hero-title">
            Every event
            <br />
            deserves to be
            <br />
            <span>tracked.</span>
          </h1>
          <p className="marketing-lede">
            Spud Finance Tracker brings your income and spending into one clear,
            simple workspace—so you can focus on what matters.
          </p>
          <div className="marketing-actions">
            <Link className="marketing-button marketing-button-primary" href="/login">
              Open your workspace
              <span aria-hidden="true">↗</span>
            </Link>
            <Link className="marketing-button marketing-button-secondary" href="#features">
              Explore features
            </Link>
          </div>
          <p className="marketing-note">
            A personal finance workspace for your everyday life.
          </p>
        </div>

        <div className="marketing-preview-wrap" aria-label="Illustrative dashboard preview">
          <div className="marketing-preview-orbit marketing-preview-orbit-one" />
          <div className="marketing-preview-orbit marketing-preview-orbit-two" />
          <div className="marketing-preview">
            <div className="preview-topbar">
              <div>
                <span className="preview-kicker">YOUR OVERVIEW</span>
                <p className="preview-title">A little more clarity.</p>
              </div>
              <span className="preview-avatar" aria-hidden="true">S</span>
            </div>

            <div className="preview-balance">
              <span>Monthly snapshot</span>
              <strong>Stay in the know</strong>
              <div className="preview-chart" aria-hidden="true">
                <span style={{ height: "28%" }} />
                <span style={{ height: "43%" }} />
                <span style={{ height: "36%" }} />
                <span style={{ height: "62%" }} />
                <span style={{ height: "49%" }} />
                <span style={{ height: "76%" }} />
                <span style={{ height: "57%" }} />
                <span style={{ height: "88%" }} />
                <span style={{ height: "68%" }} />
                <span style={{ height: "96%" }} />
                <span style={{ height: "72%" }} />
                <span style={{ height: "84%" }} />
              </div>
              <div className="preview-chart-labels" aria-hidden="true">
                <span>WEEK 1</span>
                <span>WEEK 2</span>
                <span>WEEK 3</span>
                <span>WEEK 4</span>
              </div>
            </div>

            <div className="preview-activity">
              <div className="preview-activity-heading">
                <span>Recent activity</span>
                <span>Activity at a glance</span>
              </div>
              <div className="preview-activity-row">
                <span className="preview-activity-icon preview-activity-icon-green" aria-hidden="true">↗</span>
                <span className="preview-activity-name"><strong>Income</strong><small>Added to your records</small></span>
                <span className="preview-activity-tag">INCOME</span>
              </div>
              <div className="preview-activity-row">
                <span className="preview-activity-icon preview-activity-icon-sand" aria-hidden="true">↘</span>
                <span className="preview-activity-name"><strong>Everyday spending</strong><small>Organized by category</small></span>
                <span className="preview-activity-tag">EXPENSE</span>
              </div>
            </div>
          </div>
          <span className="preview-caption">A simple view of your financial activity</span>
        </div>
      </section>

      <section className="marketing-values" aria-label="Product highlights">
        <p>Made for clear, everyday money habits</p>
        <span><i aria-hidden="true">✓</i> One organized workspace</span>
        <span><i aria-hidden="true">✓</i> Clear financial summaries</span>
        <span><i aria-hidden="true">✓</i> Web and Telegram access</span>
      </section>

      <section className="marketing-features" id="features" aria-labelledby="features-title">
        <div className="marketing-section-heading">
          <p className="marketing-eyebrow">The essentials, made simple</p>
          <h2 id="features-title">A clearer picture starts with the little things.</h2>
        </div>
        <div className="marketing-feature-grid">
          {features.map((feature) => (
            <article className="marketing-feature-card" key={feature.number}>
              <span className="feature-number">{feature.number}</span>
              <h3>{feature.title}</h3>
              <p>{feature.description}</p>
            </article>
          ))}
        </div>
      </section>

      <section className="marketing-cta" id="how-it-works" aria-labelledby="cta-title">
        <div>
          <p className="marketing-eyebrow">Make your money easier to follow</p>
          <h2 id="cta-title">Small entries. A clearer whole.</h2>
          <p>Sign in to your workspace and keep your financial activity in view.</p>
        </div>
        <Link className="marketing-button marketing-button-light" href="/login">
          Go to sign in
          <span aria-hidden="true">↗</span>
        </Link>
      </section>

      <footer className="marketing-footer">
        <Link className="marketing-brand" href="/" aria-label="Spud Finance Tracker home">
          <span className="marketing-brand-mark" aria-hidden="true">S</span>
          <span>Spud <strong>Finance Tracker</strong></span>
        </Link>
        <span>Every event deserves to be tracked.</span>
        <span>© {new Date().getFullYear()} Spud Finance Tracker</span>
      </footer>
    </main>
  );
}
