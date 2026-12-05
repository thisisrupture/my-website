const RESERVED = new Set([
  "/essay",
  "/preppit",
  "/thanks",
  "/focused-acceleration-model",
  "/dayone",
  "/robots.txt",
  "/sitemap-index.xml",
  "/sitemap-0.xml",
  "/index.html",
]);

export function normalisePath(input) {
  if (typeof input !== "string") return "";
  let value = input.trim();
  if (
    value.length > 1
    && ((value.startsWith('"') && value.endsWith('"')) || (value.startsWith("'") && value.endsWith("'")))
  ) {
    value = value.slice(1, -1).trim();
  }
  if (!value) return "";
  if (/^https?:\/\//i.test(value)) {
    try {
      value = new URL(value).pathname;
    } catch {
      return "";
    }
  }
  if (!value.startsWith("/")) value = `/${value}`;
  try {
    value = decodeURIComponent(value);
  } catch {
    return "";
  }
  if (value.includes("\0") || value.includes("\\") || value.includes("..") || value.includes("//")) {
    return "";
  }
  if (value.length > 1 && value.endsWith("/")) value = value.slice(0, -1);
  return value;
}

export function isSecretPath(pathname) {
  if (!pathname || RESERVED.has(pathname) || pathname.includes(".")) return false;
  const segment = pathname.slice(1);
  if (!/^[A-Za-z0-9][A-Za-z0-9_-]{17,127}$/.test(segment)) return false;
  return true;
}
