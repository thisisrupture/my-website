import assert from "node:assert/strict";
import test from "node:test";
import { base64UrlToUtf8 } from "../../functions/_lib/codec.js";
import {
  SheetError,
  buildView,
  createSheetClient,
  parseServiceAccount,
  planStatusWrite,
  ukDateString,
} from "../../functions/_lib/sheet.js";

const TODO = [
  ["Notes", "Done on (UK)", "Status", "List", "Agent", "Item", "ID"],
  ["", "", "To do", "Today", "Flo", "Review the demo", "video"],
  ["", "2026-12-04", "Done", "Today", "SEO agent", "Send the pitches", "old"],
  ["", "", "To do", "Waiting", "Kit", "Restart Reddit", "reddit"],
];

const ORDERED = [
  ["ID", "Item", "Agent", "List", "Status", "Done on (UK)", "Notes"],
  ["video", "Review the demo", "Flo", "Today", "To do", "", ""],
  ["old", "Send the pitches", "SEO agent", "Today", "Done", "2026-12-04", ""],
  ["reddit", "Restart Reddit", "Kit", "Waiting", "To do", "", ""],
];

const METRICS = [
  ["Metric", "Value", "Period", "Source", "Pulled (UK)"],
  ["Search clicks", "1", "4 Nov to 3 Dec 2026", "Google Search Console", "2026-12-04 11:50"],
  ["Search impressions", "44", "4 Nov to 3 Dec 2026", "Google Search Console", "2026-12-04 10:00"],
  ["Click-through rate", "2.3%", "4 Nov to 3 Dec 2026", "Google Search Console", "2026-12-04 11:50"],
  ["Average position", "10.6", "4 Nov to 3 Dec 2026", "Google Search Console", "2026-12-04 11:50"],
  ["Accounts (not deleted)", "3", "Now", "Supabase", "2026-12-04 11:50"],
  [],
  ["HOW TO REFRESH", "do not show this secret instruction"],
];

function pemFrom(der) {
  const bytes = new Uint8Array(der);
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  const base64 = btoa(binary).replace(/(.{64})/g, "$1\n");
  return `-----BEGIN PRIVATE KEY-----\n${base64}\n-----END PRIVATE KEY-----\n`;
}

test("today, the other agents, and the metrics are read from the headers", () => {
  const view = buildView(TODO, METRICS);
  assert.deepEqual(view.today.map((item) => item.id), ["video", "old"]);
  assert.equal(view.today[0].done, false);
  assert.equal(view.today[1].done, true);
  assert.equal(view.today[1].doneLabel, "4 December 2026");
  assert.equal(view.groups.length, 1);
  assert.equal(view.groups[0].agent, "Kit");
  assert.equal(view.groups[0].items[0].list, "Waiting");
  assert.equal(view.groups[0].waiting, 1);
  assert.equal(view.groups[0].items[0].link, "");
  assert.deepEqual(view.headlines.map((metric) => metric.metric), [
    "Search clicks",
    "Search impressions",
    "Click-through rate",
    "Average position",
  ]);
  assert.deepEqual(view.metrics.map((metric) => metric.metric), ["Accounts (not deleted)"]);
  assert.equal(view.updatedLabel, "4 December 2026, 11:50 UK");
  assert.equal(JSON.stringify(view).includes("secret instruction"), false);
});

test("status is written back to the Status and Done on columns", () => {
  const done = planStatusWrite(ORDERED, "reddit", "Done", "2026-12-04");
  assert.deepEqual(done.updates, [
    { range: "'To do'!E4", value: "Done" },
    { range: "'To do'!F4", value: "2026-12-04" },
  ]);
  const undone = planStatusWrite(TODO, "old", "To do", "2026-12-05");
  assert.deepEqual(undone.updates, [
    { range: "'To do'!C3", value: "To do" },
    { range: "'To do'!B3", value: "" },
  ]);
  assert.equal(planStatusWrite(ORDERED, "nobody", "Done", "2026-12-04"), null);
  assert.equal(planStatusWrite(ORDERED, "video", "Archived", "2026-12-04"), null);
  assert.equal(planStatusWrite(ORDERED, "", "Done", "2026-12-04"), null);
});

test("the done date is the UK date", () => {
  assert.equal(ukDateString(Date.parse("2026-06-30T23:30:00Z")), "2026-07-01");
  assert.equal(ukDateString(Date.parse("2026-12-04T11:50:00Z")), "2026-12-04");
});

test("a missing or broken service account is refused", () => {
  assert.throws(() => parseServiceAccount(""), (error) => error instanceof SheetError && error.code === "config");
  assert.throws(() => parseServiceAccount("{not json"), (error) => error.code === "config");
  assert.throws(
    () => createSheetClient({ GOOGLE_SERVICE_ACCOUNT_JSON: "" }),
    (error) => error.code === "config",
  );
});

test("the sheet client signs in once and writes the planned cells", async () => {
  const pair = await crypto.subtle.generateKey(
    {
      name: "RSASSA-PKCS1-v1_5",
      modulusLength: 2048,
      publicExponent: new Uint8Array([1, 0, 1]),
      hash: "SHA-256",
    },
    true,
    ["sign"],
  );
  const account = {
    client_email: "workspace-test@example.com",
    private_key: pemFrom(await crypto.subtle.exportKey("pkcs8", pair.privateKey)),
  };
  const calls = [];
  const fetchImpl = async (url, init = {}) => {
    calls.push({ url: String(url), init });
    const target = String(url);
    if (target.includes("oauth2.googleapis.com")) {
      return Response.json({ access_token: "ya29.test", expires_in: 3600 });
    }
    if (target.includes("batchGet")) {
      return Response.json({ valueRanges: [{ values: ORDERED }, { values: METRICS }] });
    }
    if (target.includes("batchUpdate")) return Response.json({ totalUpdatedCells: 2 });
    return new Response("no", { status: 500 });
  };
  const client = createSheetClient({
    GOOGLE_SERVICE_ACCOUNT_JSON: JSON.stringify(account),
  }, fetchImpl);
  const first = await client.load();
  await client.load();
  assert.equal(calls.filter((call) => call.url.includes("oauth2")).length, 1);
  const plan = planStatusWrite(first.todo, "video", "Done", "2026-12-04");
  await client.write(plan.updates);
  const update = calls.find((call) => call.url.includes("batchUpdate"));
  assert.equal(update.init.headers.authorization, "Bearer ya29.test");
  assert.deepEqual(JSON.parse(update.init.body), {
    valueInputOption: "RAW",
    data: [
      { range: "'To do'!E2", values: [["Done"]] },
      { range: "'To do'!F2", values: [["2026-12-04"]] },
    ],
  });
  const tokenCall = calls.find((call) => call.url.includes("oauth2"));
  const assertion = new URLSearchParams(tokenCall.init.body).get("assertion");
  const payload = JSON.parse(base64UrlToUtf8(assertion.split(".")[1]));
  assert.equal(payload.iss, "workspace-test@example.com");
  assert.equal(payload.scope, "https://www.googleapis.com/auth/spreadsheets");
  assert.equal(payload.aud, "https://oauth2.googleapis.com/token");
  const read = calls.find((call) => call.url.includes("batchGet"));
  assert.match(read.url, /1NoXO2w9mxFhj-uPAOtC327u45QmDpm4zsEEW32f3l8E/);
  assert.deepEqual(new URL(read.url).searchParams.getAll("ranges"), [
    "'To do'!A:Z",
    "'Metrics'!A:Z",
  ]);
});

test("a refused sheet does not include the upstream body", async () => {
  const pair = await crypto.subtle.generateKey(
    {
      name: "RSASSA-PKCS1-v1_5",
      modulusLength: 2048,
      publicExponent: new Uint8Array([1, 0, 1]),
      hash: "SHA-256",
    },
    true,
    ["sign"],
  );
  const client = createSheetClient({
    GOOGLE_SERVICE_ACCOUNT_JSON: JSON.stringify({
      client_email: "workspace-test@example.com",
      private_key: pemFrom(await crypto.subtle.exportKey("pkcs8", pair.privateKey)),
    }),
  }, async (url) => {
    if (String(url).includes("oauth2")) return Response.json({ access_token: "ya29.test", expires_in: 3600 });
    return new Response("service-account@secret.iam.gserviceaccount.com", { status: 403 });
  });
  await assert.rejects(client.load(), (error) => {
    assert.equal(error.code, "access");
    assert.equal(String(error).includes("gserviceaccount"), false);
    assert.equal(error.message.includes("service-account"), false);
    return true;
  });
});

test("a base64 service account key is accepted", () => {
  const json = JSON.stringify({
    client_email: "workspace-test@example.com",
    private_key: "-----BEGIN PRIVATE KEY-----\nabc\n-----END PRIVATE KEY-----\n",
  });
  const parsed = parseServiceAccount(btoa(json));
  assert.equal(parsed.client_email, "workspace-test@example.com");
});
