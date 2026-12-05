import { base64UrlToUtf8, hmacSign, timingSafeEqual, utf8ToBase64Url } from "./codec.js";

export const SESSION_MAX_AGE = 30 * 24 * 60 * 60;
export const DEFAULT_LIMITS = Object.freeze({
  failures: 8,
  lockMs: 15 * 60 * 1000,
  ipMax: 30,
});

const ipHits = new Map();

export function resetLimiter() {
  ipHits.clear();
}

export function ipBlocked(ip, now, limits = DEFAULT_LIMITS) {
  const bucket = ipHits.get(ip || "unknown");
  if (!bucket || now - bucket.start > limits.lockMs) return false;
  return bucket.count >= limits.ipMax;
}

export function noteIpFailure(ip, now, limits = DEFAULT_LIMITS) {
  const key = ip || "unknown";
  let bucket = ipHits.get(key);
  if (!bucket || now - bucket.start > limits.lockMs) {
    bucket = { start: now, count: 0 };
    ipHits.set(key, bucket);
  }
  bucket.count += 1;
  if (ipHits.size > 500) {
    const oldest = ipHits.keys().next().value;
    ipHits.delete(oldest);
  }
  return bucket.count > limits.ipMax;
}

async function seal(secret, payload) {
  const body = utf8ToBase64Url(JSON.stringify(payload));
  const signature = await hmacSign(secret, body);
  return `${body}.${signature}`;
}

async function open(secret, token) {
  if (!token || !secret) return null;
  const splitAt = token.lastIndexOf(".");
  if (splitAt <= 0) return null;
  const body = token.slice(0, splitAt);
  const signature = token.slice(splitAt + 1);
  const expected = await hmacSign(secret, body);
  if (!timingSafeEqual(expected, signature)) return null;
  try {
    return JSON.parse(base64UrlToUtf8(body));
  } catch {
    return null;
  }
}

export async function passwordFingerprint(password, secret) {
  return hmacSign(secret, `pw\n${password}`);
}

export async function passwordMatches(given, expected, secret) {
  const attempt = String(given ?? "");
  const real = String(expected ?? "");
  const left = await hmacSign(secret, `login\n${attempt.slice(0, 500)}`);
  const right = await hmacSign(secret, `login\n${real.slice(0, 500)}`);
  if (attempt.length > 500 || real.length > 500) return false;
  return timingSafeEqual(left, right);
}

export async function createSession(env, now) {
  const fingerprint = await passwordFingerprint(env.WORKSPACE_PASSWORD, env.WORKSPACE_SESSION_SECRET);
  return seal(env.WORKSPACE_SESSION_SECRET, {
    kind: "session",
    v: 1,
    exp: Math.floor(now / 1000) + SESSION_MAX_AGE,
    pw: fingerprint,
  });
}

export async function readSession(token, env, now) {
  const payload = await open(env.WORKSPACE_SESSION_SECRET, token);
  if (!payload || payload.kind !== "session" || payload.v !== 1) return null;
  if (typeof payload.exp !== "number" || payload.exp * 1000 <= now) return null;
  const fingerprint = await passwordFingerprint(env.WORKSPACE_PASSWORD, env.WORKSPACE_SESSION_SECRET);
  if (typeof payload.pw !== "string" || !timingSafeEqual(payload.pw, fingerprint)) return null;
  return payload;
}

export async function readFailures(token, secret) {
  if (!token) return { count: 0, lockUntil: 0, valid: true };
  const payload = await open(secret, token);
  if (!payload || payload.kind !== "tries" || payload.v !== 1) {
    return { count: 0, lockUntil: 0, valid: false };
  }
  return {
    count: Number(payload.n) || 0,
    lockUntil: Number(payload.lock) || 0,
    valid: true,
  };
}

export async function writeFailures(secret, count, lockUntil) {
  return seal(secret, { kind: "tries", v: 1, n: count, lock: lockUntil });
}

export function configured(env) {
  const password = env?.WORKSPACE_PASSWORD || "";
  const sessionSecret = env?.WORKSPACE_SESSION_SECRET || "";
  return password.length >= 8 && password.length <= 500
    && sessionSecret.length >= 24 && sessionSecret.length <= 500;
}
