import {
  DEFAULT_LIMITS,
  SESSION_MAX_AGE,
  configured,
  createSession,
  ipBlocked,
  noteIpFailure,
  passwordMatches,
  readFailures,
  readSession,
  writeFailures,
} from "./auth.js";
import { clearCookie, parseCookies, setCookie } from "./cookies.js";
import { escapeHtml } from "./codec.js";
import { isSecretPath, normalisePath } from "./paths.js";
import { renderError, renderLogin, renderPage, renderSetup } from "./render.js";
import {
  SheetError,
  buildView,
  createSheetClient,
  planStatusWrite,
  ukDateString,
} from "./sheet.js";

const TRY_MAX_AGE = 30 * 60;
const SESSION_NAME = "ws";
const TRIES_NAME = "ws_tries";

const COPY = {
  badPassword: "That password is not right.",
  locked: "Too many attempts. Please wait 15 minutes, then try again.",
  load: "The list could not be loaded. Nothing on it was changed.",
  access: "The list could not be loaded. Share the sheet with the service account email as Editor, then reload this page.",
  auth: "The list could not be loaded. Check the service account key was pasted in full, then redeploy.",
  config: "The list is not connected yet. Add the Google service account on the host, share the sheet with it as Editor, then redeploy.",
  shape: "The sheet could not be read. The To do tab needs ID, Item and Status columns.",
  save: "That could not be saved. The list is unchanged.",
  missing: "That item is not on the list.",
  unhandled: "This page could not be opened. Try again in a minute.",
};

function securityHeaders() {
  const headers = new Headers();
  headers.set("content-type", "text/html; charset=utf-8");
  headers.set("x-robots-tag", "noindex, nofollow");
  headers.set("cache-control", "private, no-store");
  headers.set("cdn-cache-control", "no-store");
  headers.set("referrer-policy", "no-referrer");
  headers.set("x-content-type-options", "nosniff");
  headers.set(
    "content-security-policy",
    "default-src 'self'; style-src 'self' 'unsafe-inline' https://fonts.googleapis.com; font-src 'self' https://fonts.gstatic.com; img-src 'self' data:; base-uri 'none'; form-action 'self'; frame-ancestors 'none'; script-src 'none'; connect-src 'none'",
  );
  return headers;
}

function html(status, body, cookies = []) {
  const headers = securityHeaders();
  for (const cookie of cookies) headers.append("set-cookie", cookie);
  return new Response(body, { status, headers });
}

function redirect(path, cookies = []) {
  const headers = securityHeaders();
  headers.set("location", path);
  for (const cookie of cookies) headers.append("set-cookie", cookie);
  return new Response(
    `<!DOCTYPE html><html lang="en-GB"><head><meta charset="utf-8"><meta name="robots" content="noindex, nofollow"><title>What to do next</title></head><body><p><a href="${escapeHtml(path)}">Continue</a></p></body></html>`,
    { status: 303, headers },
  );
}

function clientIp(request) {
  const direct = request.headers.get("cf-connecting-ip");
  if (direct) return direct.trim();
  const forwarded = request.headers.get("x-forwarded-for") || "";
  return forwarded.split(",")[0].trim();
}

function loadMessage(error) {
  if (error instanceof SheetError) {
    if (error.code === "access") return COPY.access;
    if (error.code === "auth") return COPY.auth;
    if (error.code === "config") return COPY.config;
    if (error.code === "shape") return COPY.shape;
  }
  return COPY.load;
}

async function loadView(env, deps) {
  if (deps.loadView) return deps.loadView();
  const client = createSheetClient(env);
  const data = await client.load();
  return buildView(data.todo, data.metrics);
}

async function applyStatus(env, id, status, now, deps) {
  if (deps.applyStatus) return deps.applyStatus(id, status);
  const client = createSheetClient(env);
  const data = await client.load();
  const plan = planStatusWrite(data.todo, id, status, ukDateString(now));
  if (!plan) return { ok: false };
  await client.write(plan.updates);
  return { ok: true };
}

async function showList(env, now, deps, error) {
  try {
    const view = await loadView(env, deps);
    return html(200, renderPage({ view, error }));
  } catch (err) {
    console.error("workspace_sheet_read", err instanceof SheetError ? err.code : "upstream");
    return html(200, renderPage({ view: null, error: error || loadMessage(err) }));
  }
}

function triesCookie(secret, token) {
  return setCookie(TRIES_NAME, token, { path: secret, maxAge: TRY_MAX_AGE });
}

async function rejectLogin(env, secret, now, limits, failures, ip) {
  noteIpFailure(ip, now, limits);
  let count = failures.valid ? failures.count : limits.failures;
  let lockUntil = failures.valid ? failures.lockUntil : now + limits.lockMs;
  if (lockUntil && lockUntil <= now) {
    count = 0;
    lockUntil = 0;
  }
  if (!(lockUntil > now)) {
    count += 1;
    if (count >= limits.failures) lockUntil = now + limits.lockMs;
  }
  const token = await writeFailures(env.WORKSPACE_SESSION_SECRET, count, lockUntil);
  const locked = lockUntil > now;
  return html(
    locked ? 429 : 401,
    renderLogin(locked ? COPY.locked : COPY.badPassword),
    [triesCookie(secret, token)],
  );
}

async function login(request, form, env, secret, now, limits) {
  const ip = clientIp(request);
  const cookies = parseCookies(request.headers.get("cookie"));
  const failures = await readFailures(cookies[TRIES_NAME], env.WORKSPACE_SESSION_SECRET);
  if (ipBlocked(ip, now, limits) || !failures.valid || failures.lockUntil > now) {
    const cookiesOut = [];
    if (!failures.valid) {
      const token = await writeFailures(env.WORKSPACE_SESSION_SECRET, limits.failures, now + limits.lockMs);
      cookiesOut.push(triesCookie(secret, token));
    }
    return html(429, renderLogin(COPY.locked), cookiesOut);
  }
  const password = form ? String(form.get("password") ?? "") : "";
  const matches = await passwordMatches(password, env.WORKSPACE_PASSWORD, env.WORKSPACE_SESSION_SECRET);
  if (!matches) return rejectLogin(env, secret, now, limits, failures, ip);
  const session = await createSession(env, now);
  return redirect(secret, [
    setCookie(SESSION_NAME, session, { path: secret, maxAge: SESSION_MAX_AGE }),
    clearCookie(TRIES_NAME, secret),
  ]);
}

async function readBody(request) {
  const length = Number(request.headers.get("content-length") || 0);
  if (Number.isFinite(length) && length > 20000) return null;
  try {
    return await request.formData();
  } catch {
    return null;
  }
}

export function gate(context) {
  try {
    const env = context?.env || {};
    const request = context?.request;
    if (!request || typeof request.url !== "string") return false;
    const secret = normalisePath(env.WORKSPACE_PATH || "");
    if (!isSecretPath(secret)) return false;
    return normalisePath(new URL(request.url).pathname) === secret;
  } catch {
    return false;
  }
}

export async function handleWorkspace(context, deps = {}) {
  const env = context.env || {};
  const secret = normalisePath(env.WORKSPACE_PATH || "");
  const now = deps.now ? deps.now() : Date.now();
  const limits = deps.limits || DEFAULT_LIMITS;
  const request = context.request;

  if (!configured(env) || !isSecretPath(secret)) {
    return html(503, renderSetup());
  }

  const method = request.method;
  if (method === "POST") {
    const form = await readBody(request);
    const action = form ? String(form.get("action") || "") : "";
    const cookies = parseCookies(request.headers.get("cookie"));
    const session = await readSession(cookies[SESSION_NAME], env, now);

    if (action === "login" || (action !== "status" && action !== "logout" && form?.has("password"))) {
      return login(request, form, env, secret, now, limits);
    }
    if (action === "logout") {
      return redirect(secret, [clearCookie(SESSION_NAME, secret)]);
    }
    if (!session) return html(401, renderLogin());
    if (action !== "status") return showList(env, now, deps, COPY.missing);

    const status = String(form.get("status") || "");
    const id = String(form.get("id") || "").trim();
    if ((status !== "Done" && status !== "To do") || !id || id.length > 200) {
      return showList(env, now, deps, COPY.missing);
    }
    try {
      const result = await applyStatus(env, id, status, now, deps);
      if (!result?.ok) return showList(env, now, deps, COPY.missing);
      return redirect(secret);
    } catch (err) {
      console.error("workspace_sheet_write", err instanceof SheetError ? err.code : "upstream");
      return showList(env, now, deps, COPY.save);
    }
  }

  if (method !== "GET" && method !== "HEAD") {
    return html(405, renderError(COPY.unhandled));
  }

  const cookies = parseCookies(request.headers.get("cookie"));
  const session = await readSession(cookies[SESSION_NAME], env, now);
  if (!session) return html(200, renderLogin());
  return showList(env, now, deps);
}

export async function route(context, handle = handleWorkspace) {
  if (!gate(context)) return context.next();
  try {
    return await handle(context);
  } catch {
    console.error("workspace_unhandled");
    return html(500, renderError(COPY.unhandled));
  }
}
