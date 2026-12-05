export function parseCookies(header) {
  const cookies = {};
  if (!header) return cookies;
  for (const part of header.split(";")) {
    const splitAt = part.indexOf("=");
    if (splitAt === -1) continue;
    const name = part.slice(0, splitAt).trim();
    if (!name) continue;
    cookies[name] = part.slice(splitAt + 1).trim();
  }
  return cookies;
}

const BASE = "HttpOnly; Secure; SameSite=Lax";

export function setCookie(name, value, { path, maxAge }) {
  return `${name}=${value}; ${BASE}; Path=${path}; Max-Age=${maxAge}`;
}

export function clearCookie(name, path) {
  return `${name}=; ${BASE}; Path=${path}; Max-Age=0`;
}
