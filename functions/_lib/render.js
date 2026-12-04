import { escapeHtml } from "./codec.js";

const GRAIN = "data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='140' height='140'%3E%3Cfilter id='n'%3E%3CfeTurbulence type='fractalNoise' baseFrequency='0.9' numOctaves='2' stitchTiles='stitch'/%3E%3C/filter%3E%3Crect width='100%25' height='100%25' filter='url(%23n)'/%3E%3C/svg%3E";

function shell(main) {
  return `<!DOCTYPE html>
<html lang="en-GB">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>What to do next</title>
  <meta name="robots" content="noindex, nofollow">
  <meta name="referrer" content="no-referrer">
  <link rel="icon" href="/favicon.svg">
  <link rel="stylesheet" href="/styles/tokens.css">
  <style>
    body { margin: 0; background: var(--paper); color: var(--ink); }
    .grain {
      position: fixed; inset: 0; z-index: 1; pointer-events: none; opacity: 0.045;
      background-image: url("${GRAIN}");
    }
    @media (prefers-reduced-motion: reduce) { .grain { display: none; } }
    .page {
      position: relative; z-index: 2;
      max-width: 720px; margin: 0 auto;
      padding: calc(20px + env(safe-area-inset-top, 0px)) 16px calc(48px + env(safe-area-inset-bottom, 0px));
    }
    .mark {
      display: inline-flex; align-items: baseline; gap: 2px;
      font-family: var(--font-mono); font-size: 15px; font-weight: 600;
      letter-spacing: 0.14em; text-transform: uppercase; color: var(--ink); text-decoration: none;
    }
    .dot {
      width: 7px; height: 7px; border-radius: 50%; background: var(--coral);
      display: inline-block; margin-left: 5px; transform: translateY(-1px);
    }
    h1 {
      font-family: var(--font-serif); font-weight: 700; letter-spacing: -0.012em;
      font-size: clamp(2rem, 8vw, 2.75rem); line-height: 1.08; margin: 28px 0 8px;
    }
    h2 {
      font-family: var(--font-serif); font-weight: 700; font-size: 1.5rem;
      line-height: 1.2; margin: 36px 0 4px;
    }
    h3 {
      font-family: var(--font-sans); font-weight: 700; font-size: 1.05rem;
      margin: 22px 0 0; display: flex; flex-wrap: wrap; align-items: center; gap: 8px;
    }
    p { margin: 0 0 0.6em; }
    ul { list-style: none; margin: 0; padding: 0; }
    .item .name { overflow-wrap: anywhere; }
    .lede { color: var(--fg-muted); max-width: 38ch; }
    .banner { border-left: 4px solid var(--coral); padding: 8px 12px; margin: 16px 0; }
    label { display: block; font-family: var(--font-mono); font-size: 0.75rem; letter-spacing: 0.12em; text-transform: uppercase; color: var(--fg-muted); margin-top: 22px; }
    input[type="password"] {
      font: inherit; color: inherit; background: transparent; width: 100%;
      border: 0; border-bottom: 2px solid var(--ink); border-radius: 0;
      padding: 12px 0; margin: 0 0 8px;
    }
    button {
      font-family: var(--font-sans); font-size: 0.95rem; font-weight: 600; color: var(--ink);
      background: var(--paper); border: 1.5px solid var(--ink); border-radius: 6px;
      min-height: 44px; padding: 0 14px; cursor: pointer;
    }
    button.primary, button.done { background: var(--mint); }
    button.primary { width: 100%; margin-top: 12px; }
    button.undo { background: transparent; font-weight: 500; }
    button:active { transform: translateY(1px); }
    @media (prefers-reduced-motion: reduce) { button:active { transform: none; } }
    :focus-visible { outline: 2px solid var(--ink); outline-offset: 3px; }
    .count, .meta, .when, .notes, .figure small, .metric small {
      font-family: var(--font-mono); font-size: 0.75rem; letter-spacing: 0.04em; color: var(--fg-muted);
    }
    .progress {
      margin-top: 36px; border: 2px solid var(--ink); background: var(--paper-2);
      padding: 8px 16px 12px;
    }
    .progress h2 { margin-top: 12px; }
    .updated-row { display: flex; align-items: center; justify-content: space-between; gap: 12px; margin: 4px 0 8px; }
    .updated {
      font-family: var(--font-serif); font-size: clamp(1.25rem, 4vw, 1.6rem);
      font-weight: 700; line-height: 1.2; color: var(--ink); margin: 0;
    }
    button.reload { background: var(--paper); flex: 0 0 auto; }
    .count { margin-bottom: 8px; }
    .item {
      display: flex; gap: 16px; align-items: flex-start; justify-content: space-between;
      border-top: 1px solid rgba(48, 48, 48, 0.35); padding: 16px 0;
    }
    .item .body { flex: 1; min-width: 0; }
    .item .name { margin: 0 0 4px; font-size: 1.05rem; line-height: 1.4; }
    .item .name a { color: inherit; text-underline-offset: 3px; }
    .is-done .name, .is-done .name a { color: var(--fg-muted); }
    .badge {
      font-family: var(--font-mono); font-size: 0.68rem; font-weight: 600;
      letter-spacing: 0.08em; text-transform: uppercase; line-height: 1;
      border: 1.5px solid var(--ink); border-radius: 999px; background: var(--mint);
      padding: 5px 8px;
    }
    .badge b { font-weight: 700; }
    .notes { white-space: pre-wrap; overflow-wrap: anywhere; margin-top: 6px; }
    .box {
      width: 16px; height: 16px; border: 1.5px solid var(--ink); display: inline-block;
      margin-right: 8px; vertical-align: -2px; position: relative;
    }
    .is-done .box { background: var(--mint); }
    .is-done .box::after {
      content: ""; position: absolute; left: 3px; top: 3px; width: 7px; height: 4px;
      border-left: 2px solid var(--ink); border-bottom: 2px solid var(--ink); transform: rotate(-45deg);
    }
    .figures { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; margin-top: 16px; }
    .figure { border: 1.5px solid var(--ink); padding: 14px; min-width: 0; }
    .figure b {
      display: block; font-family: var(--font-serif); font-weight: 700;
      font-size: clamp(1.6rem, 6vw, 2.2rem); line-height: 1.1; margin-bottom: 8px;
      overflow-wrap: anywhere;
    }
    .figure span { display: block; font-weight: 600; line-height: 1.3; }
    .metric {
      display: flex; gap: 16px; justify-content: space-between; align-items: baseline;
      border-top: 1px solid rgba(48, 48, 48, 0.35); padding: 14px 0;
    }
    .metric strong { display: block; font-weight: 600; }
    .metric b { font-family: var(--font-serif); font-size: 1.25rem; font-weight: 700; }
    .metric small, .figure small { display: block; margin-top: 4px; overflow-wrap: anywhere; }
    .logout { margin-top: 40px; }
    .logout button { background: transparent; font-weight: 500; }
    .setup { max-width: 46ch; }
  </style>
</head>
<body>
  <div class="grain" aria-hidden="true"></div>
  <main class="page">
    <a class="mark" href="/">This is Rupture<span class="dot"></span></a>
    <h1>What to do next</h1>
    ${main}
  </main>
</body>
</html>`;
}

function banner(message) {
  if (!message) return "";
  return `<p class="banner" role="alert">${escapeHtml(message)}</p>`;
}

export function renderSetup() {
  return shell(`
    ${banner("This page is not set up yet.")}
    <p class="lede setup">On Cloudflare Pages, set WORKSPACE_PATH, WORKSPACE_PASSWORD and WORKSPACE_SESSION_SECRET for Production, then redeploy.</p>
  `);
}

export function renderLogin(error) {
  return shell(`
    ${banner(error)}
    <p class="lede">Enter the password to open this page.</p>
    <form method="post">
      <input type="hidden" name="action" value="login">
      <label for="password">Password</label>
      <input id="password" name="password" type="password" autocomplete="current-password" required maxlength="500">
      <button class="primary" type="submit">Continue</button>
    </form>
  `);
}

export function renderError(message) {
  return shell(banner(message));
}

const ALLOWED_PROTOCOLS = new Set(["http:", "https:", "grokbot:"]);

export function safeHref(raw) {
  const value = String(raw ?? "").trim();
  if (!value || value.length > 2000 || /[\u0000-\u001F\u007F\s]/.test(value)) return "";
  let url;
  try {
    url = new URL(value);
  } catch {
    return "";
  }
  const protocol = url.protocol.toLowerCase();
  if (!ALLOWED_PROTOCOLS.has(protocol)) return "";
  const href = url.href;
  if (protocol === "grokbot:" && !href.toLowerCase().startsWith("grokbot://")) return "";
  if ((protocol === "http:" || protocol === "https:") && !url.hostname) return "";
  return href;
}

function itemTitle(item) {
  const text = escapeHtml(item.item);
  const href = safeHref(item.link);
  if (!href) return text;
  return `<a href="${escapeHtml(href)}" target="_blank" rel="noopener noreferrer">${text}</a>`;
}

function itemRow(item, meta) {
  const classes = item.done ? "item is-done" : "item";
  const when = item.done
    ? `<p class="when">${item.doneLabel ? `Done ${escapeHtml(item.doneLabel)}` : "Done"}</p>`
    : "";
  const notes = item.notes ? `<p class="notes">${escapeHtml(item.notes)}</p>` : "";
  const control = item.id
    ? `<form method="post">
        <input type="hidden" name="action" value="status">
        <input type="hidden" name="id" value="${escapeHtml(item.id)}">
        <input type="hidden" name="status" value="${item.done ? "To do" : "Done"}">
        <button class="${item.done ? "undo" : "done"}" type="submit"><span class="box" aria-hidden="true"></span>${item.done ? "Undo" : "Done"}</button>
      </form>`
    : "";
  return `<li class="${classes}" data-id="${escapeHtml(item.id)}">
    <div class="body">
      <p class="name">${itemTitle(item)}</p>
      ${meta ? `<p class="meta">${escapeHtml(meta)}</p>` : ""}
      ${when}
      ${notes}
    </div>
    ${control}
  </li>`;
}

function countLine(items, emptyMessage, doneMessage) {
  if (items.length === 0) return `<p class="count">${emptyMessage}</p>`;
  const open = items.filter((item) => !item.done).length;
  if (open === 0) return `<p class="count">${doneMessage}</p>`;
  return `<p class="count">${open} to do</p>`;
}

function metricBits(metric) {
  const bits = [metric.period, metric.source].filter(Boolean).join(". ");
  return bits ? `<small>${escapeHtml(bits)}</small>` : "";
}

export function renderPage({ error, view }) {
  if (!view) {
    return shell(`
      ${banner(error || "The list could not be loaded. Nothing on it was changed.")}
      <form method="post" class="logout">
        <input type="hidden" name="action" value="logout">
        <button type="submit">Log out</button>
      </form>
    `);
  }
  const today = view.today.map((item) => itemRow(item, item.agent)).join("");
  const groups = view.groups.map((group) => {
    const waiting = Number.isFinite(group.waiting)
      ? group.waiting
      : group.items.filter((item) => !item.done && String(item.list || "").toLowerCase() === "waiting").length;
    const badge = waiting > 0
      ? `<span class="badge">Waiting on you <b>${waiting}</b></span>`
      : "";
    return `
    <h3>${escapeHtml(group.agent)}${badge}</h3>
    <ul>
      ${group.items.map((item) => itemRow(item, item.list)).join("")}
    </ul>`;
  }).join("");
  const figures = view.headlines.map((metric) => `
    <article class="figure">
      <b>${escapeHtml(metric.value || "No figure")}</b>
      <span>${escapeHtml(metric.metric)}</span>
      ${metricBits(metric)}
    </article>
  `).join("");
  const restMetrics = view.metrics.map((metric) => `
    <li class="metric">
      <div>
        <strong>${escapeHtml(metric.metric)}</strong>
        ${metricBits(metric)}
      </div>
      <b>${escapeHtml(metric.value || "No figure")}</b>
    </li>
  `).join("");
  const updated = view.updatedLabel
    ? `Last updated ${escapeHtml(view.updatedLabel)}.`
    : "Last updated time is not in the sheet.";
  const metricsBody = view.metricsBroken
    ? `<p class="lede">The metrics could not be read.</p>`
    : `${figures ? `<div class="figures">${figures}</div>` : ""}
       ${restMetrics ? `<ul>${restMetrics}</ul>` : ""}
       ${!figures && !restMetrics ? `<p class="lede">No metrics yet.</p>` : ""}`;

  return shell(`
    ${banner(error)}
    <section id="today" aria-labelledby="today-heading">
      <h2 id="today-heading">Today</h2>
      ${countLine(view.today, "Nothing is on today's list.", "All done for today.")}
      <ul>${today}</ul>
    </section>
    <section id="rest" aria-labelledby="rest-heading">
      <h2 id="rest-heading">The rest</h2>
      ${view.groups.length ? groups : `<p class="lede">Nothing else is waiting.</p>`}
    </section>
    <section id="progress" class="progress" aria-labelledby="progress-heading">
      <h2 id="progress-heading">SEO and AI progress</h2>
      <div class="updated-row">
        <p class="updated">${updated}</p>
        <form method="get">
          <button class="reload" type="submit">Reload</button>
        </form>
      </div>
      ${metricsBody}
    </section>
    <form method="post" class="logout">
      <input type="hidden" name="action" value="logout">
      <button type="submit">Log out</button>
    </form>
  `);
}
