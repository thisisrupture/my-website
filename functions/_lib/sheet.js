import { bytesToBase64Url } from "./codec.js";

export const DEFAULT_SHEET_ID = "1NoXO2w9mxFhj-uPAOtC327u45QmDpm4zsEEW32f3l8E";
export const TODO_TAB = "To do";
export const METRICS_TAB = "Metrics";

const SHEETS_SCOPE = "https://www.googleapis.com/auth/spreadsheets";
const TOKEN_URL = "https://oauth2.googleapis.com/token";
const MONTHS = [
  "January", "February", "March", "April", "May", "June",
  "July", "August", "September", "October", "November", "December",
];

export class SheetError extends Error {
  constructor(code) {
    super(code);
    this.code = code;
  }
}

function normHeader(value) {
  return String(value ?? "").replace(/^\uFEFF/, "").trim().toLowerCase().replace(/\s+/g, " ");
}

function cell(row, index) {
  if (!row || index < 0 || index >= row.length || row[index] == null) return "";
  return String(row[index]).trim();
}

function findHeader(headers, names) {
  return headers.findIndex((header) => names.includes(header));
}

export function columnLetter(index) {
  let number = index + 1;
  let letters = "";
  while (number > 0) {
    number -= 1;
    letters = String.fromCharCode(65 + (number % 26)) + letters;
    number = Math.floor(number / 26);
  }
  return letters;
}

function a1(tab, column, row) {
  return `'${String(tab).replace(/'/g, "''")}'!${column}${row}`;
}

export function ukDateString(now = Date.now()) {
  return new Intl.DateTimeFormat("en-CA", {
    timeZone: "Europe/London",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(new Date(now));
}

export function formatUkStamp(raw) {
  const match = String(raw ?? "").trim().match(/^(\d{4})-(\d{2})-(\d{2})(?:[ T](\d{1,2}):(\d{2}))?$/);
  if (!match) return null;
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  const hour = match[4] == null ? 0 : Number(match[4]);
  const minute = match[5] == null ? 0 : Number(match[5]);
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  const monthName = MONTHS[month - 1];
  const label = match[4] == null
    ? `${day} ${monthName} ${year} UK`
    : `${day} ${monthName} ${year}, ${String(hour).padStart(2, "0")}:${String(minute).padStart(2, "0")} UK`;
  return {
    label,
    sort: year * 1e8 + month * 1e6 + day * 1e4 + hour * 100 + minute,
  };
}

function parseTodo(values) {
  if (!values || values.length === 0) throw new SheetError("shape");
  const headers = values[0].map(normHeader);
  const idCol = findHeader(headers, ["id"]);
  const itemCol = findHeader(headers, ["item", "task", "title", "what", "what to do"]);
  const statusCol = findHeader(headers, ["status"]);
  const agentCol = findHeader(headers, ["agent"]);
  const listCol = findHeader(headers, ["list", "bucket"]);
  const doneCol = headers.findIndex((header) => header === "done on" || header.startsWith("done on ") || header === "done");
  const notesCol = findHeader(headers, ["notes", "note"]);
  const linkCol = findHeader(headers, ["link", "url", "href"]);
  if (idCol < 0 || itemCol < 0 || statusCol < 0) throw new SheetError("shape");

  const items = [];
  for (let index = 1; index < values.length; index += 1) {
    const row = values[index] || [];
    const id = cell(row, idCol);
    const item = cell(row, itemCol);
    if (!id && !item) continue;
    const status = cell(row, statusCol);
    const doneOn = doneCol >= 0 ? cell(row, doneCol) : "";
    const doneStamp = formatUkStamp(doneOn);
    items.push({
      id,
      item: item || id,
      agent: agentCol >= 0 ? cell(row, agentCol) : "",
      list: listCol >= 0 ? cell(row, listCol) : "",
      notes: notesCol >= 0 ? cell(row, notesCol) : "",
      link: linkCol >= 0 ? cell(row, linkCol) : "",
      done: status.toLowerCase() === "done",
      doneLabel: doneStamp ? doneStamp.label.replace(/ UK$/, "") : "",
      sheetRow: index + 1,
    });
  }
  return { items, statusCol, doneCol };
}

function splitItems(items) {
  const open = [];
  const done = [];
  for (const item of items) (item.done ? done : open).push(item);
  return open.concat(done);
}

const HEADLINES = [
  { key: "clicks", test: (name) => /click/i.test(name) && !/through|rate/i.test(name) },
  { key: "impressions", test: (name) => /impression/i.test(name) },
  { key: "ctr", test: (name) => /click-through|\bctr\b/i.test(name) },
  { key: "position", test: (name) => /average position|^position$/i.test(name) },
];

function parseMetrics(values) {
  const empty = { headlines: [], metrics: [], updatedLabel: null, metricsBroken: false };
  if (!values || values.length === 0) return { ...empty, metricsBroken: true };
  const headers = values[0].map(normHeader);
  const metricCol = findHeader(headers, ["metric", "name", "measure"]);
  const valueCol = findHeader(headers, ["value", "number"]);
  const periodCol = findHeader(headers, ["period", "range", "window"]);
  const sourceCol = findHeader(headers, ["source"]);
  const pulledCol = headers.findIndex((header) => header.startsWith("pulled") || header === "updated" || header.startsWith("last updated"));
  if (metricCol < 0 || valueCol < 0) return { ...empty, metricsBroken: true };

  const rows = [];
  for (let index = 1; index < values.length; index += 1) {
    const row = values[index] || [];
    const metric = cell(row, metricCol);
    const value = cell(row, valueCol);
    const period = periodCol >= 0 ? cell(row, periodCol) : "";
    const source = sourceCol >= 0 ? cell(row, sourceCol) : "";
    const pulled = pulledCol >= 0 ? cell(row, pulledCol) : "";
    if (!metric && !value && !period && !source && !pulled) break;
    if (/^how to refresh$/i.test(metric)) break;
    if (!metric) continue;
    rows.push({ metric, value, period, source, pulled });
  }

  const used = new Set();
  const headlines = [];
  for (const headline of HEADLINES) {
    const found = rows.find((row) => !used.has(row) && headline.test(row.metric));
    if (!found) continue;
    used.add(found);
    headlines.push(found);
  }
  let updated = null;
  for (const row of rows) {
    const stamp = formatUkStamp(row.pulled);
    if (stamp && (!updated || stamp.sort > updated.sort)) updated = stamp;
  }
  return {
    headlines,
    metrics: rows.filter((row) => !used.has(row)),
    updatedLabel: updated ? updated.label : null,
    metricsBroken: false,
  };
}

export function buildView(todoValues, metricValues) {
  const parsed = parseTodo(todoValues);
  const today = splitItems(parsed.items.filter((item) => item.list.toLowerCase() === "today"));
  const rest = parsed.items.filter((item) => item.list.toLowerCase() !== "today");
  const groups = new Map();
  for (const item of rest) {
    const agent = item.agent || "Other";
    if (!groups.has(agent)) groups.set(agent, []);
    groups.get(agent).push(item);
  }
  const metrics = parseMetrics(metricValues);
  return {
    today,
    groups: [...groups.entries()].map(([agent, items]) => {
      const sorted = splitItems(items);
      const waiting = sorted.filter((item) => !item.done && item.list.toLowerCase() === "waiting").length;
      return { agent, items: sorted, waiting };
    }),
    ...metrics,
  };
}

export function planStatusWrite(values, id, status, date) {
  if (status !== "Done" && status !== "To do") return null;
  if (!id || String(id).length > 200) return null;
  const target = String(id).trim();
  if (!target) return null;
  if (!values || values.length === 0) return null;
  const headers = values[0].map(normHeader);
  const idCol = findHeader(headers, ["id"]);
  const statusCol = findHeader(headers, ["status"]);
  const doneCol = headers.findIndex((header) => header === "done on" || header.startsWith("done on "));
  if (idCol < 0 || statusCol < 0) return null;
  const updates = [];
  const safeDate = /^\d{4}-\d{2}-\d{2}$/.test(date || "") ? date : "";
  for (let index = 1; index < values.length; index += 1) {
    if (cell(values[index], idCol) !== target) continue;
    const row = index + 1;
    updates.push({ range: a1(TODO_TAB, columnLetter(statusCol), row), value: status });
    if (doneCol >= 0) {
      updates.push({
        range: a1(TODO_TAB, columnLetter(doneCol), row),
        value: status === "Done" ? safeDate : "",
      });
    }
  }
  return updates.length ? { updates } : null;
}

function pemToPkcs8(pem) {
  const base64 = String(pem)
    .replace(/-----BEGIN PRIVATE KEY-----/g, "")
    .replace(/-----END PRIVATE KEY-----/g, "")
    .replace(/\s/g, "");
  const binary = atob(base64);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) bytes[i] = binary.charCodeAt(i);
  return bytes;
}

export function parseServiceAccount(raw) {
  if (!raw) throw new SheetError("config");
  if (typeof raw === "object" && raw.client_email && raw.private_key) return raw;
  let text = String(raw).trim().replace(/^\uFEFF/, "");
  if ((text.startsWith("'") && text.endsWith("'")) || (text.startsWith('"') && text.endsWith('"'))) {
    try {
      const unwrapped = JSON.parse(text);
      if (typeof unwrapped === "string") text = unwrapped;
    } catch {
      text = text.slice(1, -1);
    }
  }
  let parsed = null;
  try {
    parsed = JSON.parse(text);
  } catch {
    try {
      parsed = JSON.parse(atob(text.replace(/\s/g, "")));
    } catch {
      throw new SheetError("config");
    }
  }
  if (!parsed || typeof parsed !== "object" || !parsed.client_email || !parsed.private_key) {
    throw new SheetError("config");
  }
  if (!String(parsed.private_key).includes("BEGIN PRIVATE KEY")) throw new SheetError("config");
  return parsed;
}

function sheetIdFrom(env) {
  const id = (env.GOOGLE_SHEET_ID || DEFAULT_SHEET_ID).trim();
  if (!/^[A-Za-z0-9_-]+$/.test(id)) throw new SheetError("config");
  return id;
}

async function accessToken(account, fetchImpl, cache) {
  const now = Math.floor(Date.now() / 1000);
  if (cache.token && cache.exp > now + 60) return cache.token;
  let key;
  try {
    key = await crypto.subtle.importKey(
      "pkcs8",
      pemToPkcs8(account.private_key),
      { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
      false,
      ["sign"],
    );
  } catch {
    throw new SheetError("config");
  }
  const header = bytesToBase64Url(new TextEncoder().encode(JSON.stringify({ alg: "RS256", typ: "JWT" })));
  const body = bytesToBase64Url(new TextEncoder().encode(JSON.stringify({
    iss: account.client_email,
    scope: SHEETS_SCOPE,
    aud: TOKEN_URL,
    iat: now - 60,
    exp: now + 3600,
  })));
  const unsigned = `${header}.${body}`;
  const signature = await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5",
    key,
    new TextEncoder().encode(unsigned),
  );
  const assertion = `${unsigned}.${bytesToBase64Url(new Uint8Array(signature))}`;
  let response;
  try {
    response = await fetchImpl(TOKEN_URL, {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({
        grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
        assertion,
      }),
    });
  } catch {
    throw new SheetError("upstream");
  }
  if (!response.ok) throw new SheetError(response.status === 401 ? "auth" : "upstream");
  let payload;
  try {
    payload = await response.json();
  } catch {
    throw new SheetError("upstream");
  }
  if (!payload.access_token) throw new SheetError("auth");
  cache.token = payload.access_token;
  cache.exp = now + (Number(payload.expires_in) || 3600);
  return cache.token;
}

function statusError(status) {
  if (status === 401) return new SheetError("auth");
  if (status === 403 || status === 404) return new SheetError("access");
  return new SheetError("upstream");
}

export function createSheetClient(env, fetchImpl = fetch) {
  const account = parseServiceAccount(env.GOOGLE_SERVICE_ACCOUNT_JSON);
  const spreadsheetId = sheetIdFrom(env);
  const cache = { token: "", exp: 0 };

  async function authed(url, init = {}) {
    const token = await accessToken(account, fetchImpl, cache);
    let response;
    try {
      response = await fetchImpl(url, {
        ...init,
        headers: {
          ...(init.headers || {}),
          authorization: `Bearer ${token}`,
        },
      });
    } catch {
      throw new SheetError("upstream");
    }
    if (!response.ok) throw statusError(response.status);
    return response;
  }

  return {
    async load() {
      const url = "https://sheets.googleapis.com/v4/spreadsheets/"
        + `${spreadsheetId}/values:batchGet?`
        + `ranges=${encodeURIComponent(`'${TODO_TAB}'!A:Z`)}`
        + `&ranges=${encodeURIComponent(`'${METRICS_TAB}'!A:Z`)}`
        + "&majorDimension=ROWS&valueRenderOption=FORMATTED_VALUE";
      const response = await authed(url);
      let payload;
      try {
        payload = await response.json();
      } catch {
        throw new SheetError("upstream");
      }
      const ranges = payload.valueRanges || [];
      return {
        todo: ranges[0]?.values || [],
        metrics: ranges[1]?.values || [],
      };
    },
    async write(updates) {
      if (!updates?.length) return;
      await authed(`https://sheets.googleapis.com/v4/spreadsheets/${spreadsheetId}/values:batchUpdate`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({
          valueInputOption: "RAW",
          data: updates.map((update) => ({ range: update.range, values: [[update.value]] })),
        }),
      });
    },
  };
}
