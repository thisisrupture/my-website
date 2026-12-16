import assert from "node:assert/strict";
import test from "node:test";
import { DEFAULT_LIMITS, SESSION_MAX_AGE } from "../../functions/_lib/auth.js";
import { onRequest } from "../../functions/_middleware.js";
import { handleWorkspace, route } from "../../functions/_lib/handle.js";
import { buildView, SheetError } from "../../functions/_lib/sheet.js";

const PATH = "/w-testpath1234567890";
const PASSWORD = "correct-horse-battery";
const SESSION_SECRET = "0123456789abcdef0123456789abcdef";
const LIMITS = { failures: 3, lockMs: 15 * 60 * 1000, ipMax: 30 };

const TODO = [
  ["ID", "Item", "Agent", "List", "Status", "Done on (UK)", "Notes"],
  ["video", "Review the demo", "Flo", "Today", "To do", "", "A note"],
  ["old", "Send the pitches", "SEO agent", "Today", "Done", "2026-12-04", ""],
  ["reddit", "Restart Reddit", "Kit", "Waiting", "To do", "", ""],
  ["odd", "A <script>alert(1)</script> item", "Kit & Co", "Optional", "To do", "", "a & b"],
];

const METRICS = [
  ["Metric", "Value", "Period", "Source", "Pulled (UK)"],
  ["Search clicks", "1", "4 Nov to 3 Dec 2026", "Google Search Console", "2026-12-04 11:50"],
  ["Search impressions", "44", "4 Nov to 3 Dec 2026", "Google Search Console", "2026-12-04 11:50"],
  ["Click-through rate", "2.3%", "4 Nov to 3 Dec 2026", "Google Search Console", "2026-12-04 11:50"],
  ["Average position", "10.6", "4 Nov to 3 Dec 2026", "Google Search Console", "2026-12-04 11:50"],
  ["Accounts (not deleted)", "3", "Now", "Supabase", "2026-12-04 11:50"],
  ["", "", "", "", ""],
  ["HOW TO REFRESH", "", "", "", ""],
  ["Search Console", "do not show this secret instruction", "", "", ""],
];

function baseEnv(extra = {}) {
  return {
    WORKSPACE_PATH: PATH,
    WORKSPACE_PASSWORD: PASSWORD,
    WORKSPACE_SESSION_SECRET: SESSION_SECRET,
    ...extra,
  };
}

let ipSerial = 0;

function context({
  method = "GET",
  path = PATH,
  env = baseEnv(),
  cookie = "",
  body = null,
  ip = "",
} = {}) {
  const headers = new Headers();
  if (cookie) headers.set("cookie", cookie);
  headers.set("cf-connecting-ip", ip || `203.0.113.${(ipSerial += 1) % 250}`);
  const request = new Request(`https://www.thisisrupture.com${path}`, {
    method,
    headers,
    body: body ? new URLSearchParams(body) : undefined,
  });
  return {
    request,
    env,
    async next() {
      return new Response("next-body", {
        status: 200,
        headers: {
          "content-type": "text/html; charset=utf-8",
          "cache-control": "public, max-age=0, must-revalidate",
          "x-from-next": "yes",
        },
      });
    },
  };
}

function sheetDeps(now = () => Date.parse("2026-12-04T12:00:00Z")) {
  const state = {};
  const calls = [];
  return {
    limits: LIMITS,
    now,
    calls,
    async loadView() {
      const rows = TODO.map((row) => {
        const copy = row.slice();
        const change = state[copy[0]];
        if (change) {
          copy[4] = change.status;
          copy[5] = change.date;
        }
        return copy;
      });
      return buildView(rows, METRICS);
    },
    async applyStatus(id, status) {
      calls.push({ id, status });
      if (id === "missing") return { ok: false };
      state[id] = { status, date: status === "Done" ? "2026-12-04" : "" };
      return { ok: true };
    },
  };
}

async function send(options, deps = sheetDeps()) {
  const ctx = context(options);
  const response = await handleWorkspace(ctx, deps);
  return { response, deps };
}

function cookiesOf(response) {
  const cookies = {};
  for (const line of response.headers.getSetCookie()) {
    const [pair] = line.split(";");
    const at = pair.indexOf("=");
    cookies[pair.slice(0, at)] = { value: pair.slice(at + 1), line };
  }
  return cookies;
}

function assertNoindex(response, html) {
  assert.match(response.headers.get("x-robots-tag"), /noindex,\s*nofollow/i);
  assert.match(html, /name="robots" content="noindex, nofollow"/);
  assert.match(response.headers.get("cache-control"), /no-store/);
  assert.equal(html.includes("\u2014"), false);
  assert.equal(html.includes("\u2013"), false);
}

test("the login cookie lasts 30 days and locks after 8 failures", () => {
  assert.equal(SESSION_MAX_AGE, 30 * 24 * 60 * 60);
  assert.equal(DEFAULT_LIMITS.failures, 8);
  assert.equal(DEFAULT_LIMITS.lockMs, 15 * 60 * 1000);
});

test("a wrong password is rejected and does not set a session", async () => {
  const { response } = await send({
    method: "POST",
    body: { action: "login", password: "not-the-password" },
  });
  const html = await response.text();
  assert.equal(response.status, 401);
  assert.match(html, /That password is not right/);
  assert.equal(cookiesOf(response).ws, undefined);
  assert.ok(cookiesOf(response).ws_tries);
  assertNoindex(response, html);
});

test("the right password sets a secure cookie and the cookie opens the list", async () => {
  const deps = sheetDeps();
  const { response } = await send({
    method: "POST",
    body: { action: "login", password: PASSWORD },
  }, deps);
  const cookies = cookiesOf(response);
  assert.equal(response.status, 303);
  assert.equal(response.headers.get("location"), PATH);
  assert.match(cookies.ws.line, /HttpOnly/i);
  assert.match(cookies.ws.line, /Secure/);
  assert.match(cookies.ws.line, /SameSite=Lax/i);
  assert.match(cookies.ws.line, new RegExp(`Path=${PATH}`));
  assert.match(cookies.ws.line, /Max-Age=2592000/);
  assert.match(cookies.ws_tries.line, /Max-Age=0/);
  assert.match(response.headers.get("x-robots-tag"), /noindex/);

  const opened = await send({
    cookie: `ws=${cookies.ws.value}`,
  }, deps);
  const html = await opened.response.text();
  assert.equal(opened.response.status, 200);
  assert.match(html, /Review the demo/);
  assert.match(html, /SEO and AI progress/);
  assert.match(html, /Last updated 4 December 2026, 11:50 UK\./);
  assert.match(html, /Search clicks/);
  assert.match(html, />1</);
  assert.match(html, /class="item" data-id="video"/);
  assert.match(html, /class="item is-done" data-id="old"/);
  assert.match(html, /Done 4 December 2026/);
  assert.doesNotMatch(html, /Enter the password/);
  assert.doesNotMatch(html, /HOW TO REFRESH/);
  assert.doesNotMatch(html, /secret instruction/);
  assert.doesNotMatch(html, /<script>alert/);
  assert.match(html, /&lt;script&gt;/);
  assert.match(html, /a &amp; b/);
  assert.match(html, /Kit &amp; Co/);
  assert.ok(html.indexOf('id="today"') < html.indexOf('id="rest"'));
  assert.ok(html.indexOf('id="rest"') < html.indexOf('id="progress"'));
  assert.ok(html.indexOf("Review the demo") < html.indexOf("Restart Reddit"));
  assertNoindex(opened.response, html);
});

test("a saved tick is still done on the next load", async () => {
  const deps = sheetDeps();
  const login = await send({
    method: "POST",
    body: { action: "login", password: PASSWORD },
  }, deps);
  const cookie = `ws=${cookiesOf(login.response).ws.value}`;
  const saved = await send({
    method: "POST",
    cookie,
    body: { action: "status", id: "video", status: "Done" },
  }, deps);
  assert.equal(saved.response.status, 303);
  assert.deepEqual(deps.calls, [{ id: "video", status: "Done" }]);
  const reloaded = await send({ cookie }, deps);
  const html = await reloaded.response.text();
  assert.match(html, /class="item is-done" data-id="video"/);
  assert.match(html, /Undo/);
});

test("marking done without a cookie does not write", async () => {
  const deps = sheetDeps();
  const { response } = await send({
    method: "POST",
    body: { action: "status", id: "video", status: "Done" },
  }, deps);
  assert.equal(response.status, 401);
  assert.deepEqual(deps.calls, []);
  assert.match(await response.text(), /Enter the password/);
});

test("a tampered, expired, or stale cookie does not open the list", async () => {
  const now = Date.parse("2026-12-04T12:00:00Z");
  const deps = sheetDeps(() => now);
  const login = await send({
    method: "POST",
    body: { action: "login", password: PASSWORD },
  }, deps);
  const token = cookiesOf(login.response).ws.value;
  const tampered = await send({ cookie: `ws=${token.slice(0, -1)}a` }, deps);
  assert.match(await tampered.response.text(), /Enter the password/);

  const later = sheetDeps(() => now + 31 * 24 * 60 * 60 * 1000);
  const expired = await send({ cookie: `ws=${token}` }, later);
  assert.match(await expired.response.text(), /Enter the password/);

  const changed = baseEnv({ WORKSPACE_PASSWORD: "a-different-password" });
  const stale = await send({
    cookie: `ws=${token}`,
    env: changed,
  }, sheetDeps(() => now));
  assert.match(await stale.response.text(), /Enter the password/);
});

test("too many wrong passwords lock the page, including a later right password", async () => {
  const deps = sheetDeps();
  const ip = "198.51.100.40";
  let cookie = "";
  for (let attempt = 1; attempt <= 2; attempt += 1) {
    const { response } = await send({
      method: "POST",
      ip,
      cookie,
      body: { action: "login", password: "wrong-password" },
    }, deps);
    assert.equal(response.status, 401);
    cookie = `ws_tries=${cookiesOf(response).ws_tries.value}`;
  }
  const locked = await send({
    method: "POST",
    ip,
    cookie,
    body: { action: "login", password: "wrong-password" },
  }, deps);
  assert.equal(locked.response.status, 429);
  cookie = `ws_tries=${cookiesOf(locked.response).ws_tries.value}`;
  const still = await send({
    method: "POST",
    ip,
    cookie,
    body: { action: "login", password: PASSWORD },
  }, deps);
  assert.equal(still.response.status, 429);
  assert.equal(cookiesOf(still.response).ws, undefined);
  assert.match(await still.response.text(), /Too many attempts/);
});

test("a tampered attempt cookie locks the page", async () => {
  const deps = sheetDeps();
  const ip = "198.51.100.41";
  const first = await send({
    method: "POST",
    ip,
    body: { action: "login", password: "wrong-password" },
  }, deps);
  const value = cookiesOf(first.response).ws_tries.value;
  const flipped = `${value.slice(0, -1)}${value.endsWith("a") ? "b" : "a"}`;
  const { response } = await send({
    method: "POST",
    ip,
    cookie: `ws_tries=${flipped}`,
    body: { action: "login", password: PASSWORD },
  }, deps);
  assert.equal(response.status, 429);
  assert.equal(cookiesOf(response).ws, undefined);
});

test("the same visitor is limited even if the attempt cookie is dropped", async () => {
  const deps = sheetDeps();
  deps.limits = { failures: 100, lockMs: 15 * 60 * 1000, ipMax: 3 };
  const ip = "198.51.100.42";
  for (let attempt = 0; attempt < 3; attempt += 1) {
    const { response } = await send({
      method: "POST",
      ip,
      body: { action: "login", password: "wrong-password" },
    }, deps);
    assert.equal(response.status, 401);
  }
  const blocked = await send({
    method: "POST",
    ip,
    body: { action: "login", password: PASSWORD },
  }, deps);
  assert.equal(blocked.response.status, 429);
  const other = await send({
    method: "POST",
    ip: "198.51.100.43",
    body: { action: "login", password: PASSWORD },
  }, deps);
  assert.equal(other.response.status, 303);
});

test("requests without the secret path keep the normal response", async () => {
  for (const path of [
    "/",
    "/essay",
    "/essay/",
    "/preppit/",
    "/focused-acceleration-model/",
    "/thanks/",
    "/dayone/index.html",
    "/dayone/console.html",
    "/robots.txt",
    "/sitemap-0.xml",
    "/no-such-page",
    `${PATH}-extra`,
    `${PATH}/more`,
  ]) {
    const response = await route(context({ path }));
    assert.equal(response.status, 200, path);
    assert.equal(response.headers.get("x-from-next"), "yes", path);
    assert.equal(response.headers.get("x-robots-tag"), null, path);
    assert.equal(response.headers.get("cache-control"), "public, max-age=0, must-revalidate", path);
    assert.equal(await response.text(), "next-body", path);
  }
});

test("the secret path answers, including the trailing slash, and a short path does not", async () => {
  const opened = await route(context({ path: `${PATH}/` }));
  const html = await opened.text();
  assert.match(html, /Enter the password/);
  assert.match(opened.headers.get("x-robots-tag"), /noindex/);

  const withQuery = await route(context({ path: `${PATH}?from=phone` }));
  assert.match(await withQuery.text(), /Enter the password/);

  const full = baseEnv();
  full.WORKSPACE_PATH = `https://www.thisisrupture.com${PATH}/`;
  const fromFull = await route(context({ env: full }));
  assert.match(await fromFull.text(), /Enter the password/);

  const quoted = baseEnv({ WORKSPACE_PATH: `"${PATH}"` });
  const fromQuoted = await route(context({ env: quoted }));
  assert.match(await fromQuoted.text(), /Enter the password/);

  for (const workspacePath of ["/w-short", "/focused-acceleration-model", "/essay", ""]) {
    const response = await route(context({ env: baseEnv({ WORKSPACE_PATH: workspacePath }) }));
    assert.equal(await response.text(), "next-body", workspacePath || "(empty)");
  }

  const unset = await route(context({ env: {} }));
  assert.equal(await unset.text(), "next-body");
});

test("a broken path check falls through to the normal page", async () => {
  const response = await route({
    env: baseEnv(),
    request: { get url() { throw new Error("boom"); } },
    async next() { return new Response("safe", { status: 200 }); },
  });
  assert.equal(await response.text(), "safe");
});

test("an internal fault on the secret path stays noindex and does not leak", async () => {
  const response = await route(context(), async () => {
    throw new Error("database password=supersecret");
  });
  const html = await response.text();
  assert.equal(response.status, 500);
  assert.match(response.headers.get("x-robots-tag"), /noindex/);
  assert.equal(html.includes("supersecret"), false);
  assert.equal(html.includes("database"), false);
});

test("the page stays closed when the password or session secret is missing", async () => {
  for (const environment of [
    baseEnv({ WORKSPACE_PASSWORD: "short" }),
    baseEnv({ WORKSPACE_SESSION_SECRET: "too-short" }),
    baseEnv({ WORKSPACE_PASSWORD: "" }),
  ]) {
    const { response } = await send({ env: environment, method: "POST", body: { action: "login", password: "short" } });
    const html = await response.text();
    assert.equal(response.status, 503);
    assert.equal(cookiesOf(response).ws, undefined);
    assert.match(html, /not set up yet/);
    assertNoindex(response, html);
  }
});

test("logout clears the cookie", async () => {
  const deps = sheetDeps();
  const login = await send({
    method: "POST",
    body: { action: "login", password: PASSWORD },
  }, deps);
  const cookie = `ws=${cookiesOf(login.response).ws.value}`;
  const out = await send({
    method: "POST",
    cookie,
    body: { action: "logout" },
  }, deps);
  assert.equal(out.response.status, 303);
  assert.match(cookiesOf(out.response).ws.line, /Max-Age=0/);
  const after = await send({}, deps);
  assert.match(await after.response.text(), /Enter the password/);
});

test("a failed save does not pretend the tick stuck", async () => {
  const deps = sheetDeps();
  const login = await send({
    method: "POST",
    body: { action: "login", password: PASSWORD },
  }, deps);
  const cookie = `ws=${cookiesOf(login.response).ws.value}`;
  deps.applyStatus = async () => {
    throw new SheetError("access");
  };
  const saved = await send({
    method: "POST",
    cookie,
    body: { action: "status", id: "video", status: "Done" },
  }, deps);
  const html = await saved.response.text();
  assert.match(html, /could not be saved/);
  assert.match(html, /class="item" data-id="video"/);
});

test("the middleware entry point is the same gate", async () => {
  const response = await onRequest(context({ path: "/essay/" }));
  assert.equal(await response.text(), "next-body");
});
