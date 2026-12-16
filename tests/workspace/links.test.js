import assert from "node:assert/strict";
import test from "node:test";
import { renderPage, safeHref } from "../../functions/_lib/render.js";
import { buildView } from "../../functions/_lib/sheet.js";

const METRICS = [
  ["Metric", "Value", "Period", "Source", "Pulled (UK)"],
  ["Search clicks", "1", "4 Nov to 3 Dec 2026", "Google Search Console", "2026-12-04 11:50"],
];

function page(items) {
  return renderPage({
    view: {
      today: items.filter((item) => item.list === "Today"),
      groups: [{
        agent: "Kit",
        waiting: items.filter((item) => !item.done && item.list === "Waiting").length,
        items: items.filter((item) => item.list !== "Today"),
      }],
      headlines: [{ metric: "Search clicks", value: "1", period: "4 Nov to 3 Dec 2026", source: "Google Search Console" }],
      metrics: [],
      updatedLabel: "4 December 2026, 11:50 UK",
      metricsBroken: false,
    },
  });
}

test("safe links are opened in a new tab and everything else is plain text", () => {
  assert.equal(safeHref("https://github.com/thisisrupture/my-website/pull/2"), "https://github.com/thisisrupture/my-website/pull/2");
  assert.equal(safeHref("http://example.com/listing"), "http://example.com/listing");
  assert.equal(safeHref("grokbot://agent/chat/42"), "grokbot://agent/chat/42");
  assert.equal(safeHref("javascript:alert(1)"), "");
  assert.equal(safeHref("JaVaScRiPt:alert(1)"), "");
  assert.equal(safeHref(" javascript:alert(1)"), "");
  assert.equal(safeHref("data:text/html,<script>alert(1)</script>"), "");
  assert.equal(safeHref("file:///etc/passwd"), "");
  assert.equal(safeHref("//evil.example/phish"), "");
  assert.equal(safeHref("grokbot:not-a-url"), "");

  const html = page([
    {
      id: "pr",
      item: "Read the <script>alert(1)</script> pull request",
      agent: "Kit",
      list: "Today",
      link: "https://github.com/thisisrupture/my-website/pull/2?tab=1&view=files",
      done: false,
      notes: "",
    },
    {
      id: "chat",
      item: "Open the agent chat",
      agent: "Kit",
      list: "Waiting",
      link: "grokbot://agent/chat/42",
      done: false,
      notes: "",
    },
    {
      id: "bad",
      item: "Ignore this script",
      agent: "Kit",
      list: "Waiting",
      link: "javascript:alert(1)",
      done: false,
      notes: "",
    },
    {
      id: "odd",
      item: 'Quote "break',
      agent: "Kit",
      list: "Optional",
      link: 'https://example.com/a?q="><script>alert(1)</script>',
      done: false,
      notes: "",
    },
  ]);

  assert.match(html, /href="https:\/\/github.com\/thisisrupture\/my-website\/pull\/2\?tab=1&amp;view=files"/);
  assert.match(html, /target="_blank"/);
  assert.match(html, /rel="noopener noreferrer"/);
  assert.match(html, /Read the &lt;script&gt;alert\(1\)&lt;\/script&gt; pull request/);
  assert.match(html, /href="grokbot:\/\/agent\/chat\/42"/);
  assert.equal(html.toLowerCase().includes("javascript:"), false);
  assert.equal(html.includes("<script>"), false);
  assert.match(html, /Ignore this script/);
  assert.match(html, /Quote &quot;break/);
  assert.match(html, /Waiting on you <b>2<\/b>/);
  assert.match(html, /method="get"/);
  assert.match(html, />Reload</);
  assert.match(html, /Last updated 4 December 2026, 11:50 UK\./);
});

test("a missing Link column leaves titles as text", () => {
  const view = buildView([
    ["ID", "Item", "Agent", "List", "Status"],
    ["one", "Plain title", "Kit", "Waiting", "To do"],
    ["two", "Done title", "Kit", "Waiting", "Done"],
    ["three", "Optional title", "Flo", "Optional", "To do"],
  ], METRICS);
  assert.equal(view.today.length, 0);
  const kit = view.groups.find((group) => group.agent === "Kit");
  const flo = view.groups.find((group) => group.agent === "Flo");
  assert.equal(kit.items[0].link, "");
  assert.equal(kit.waiting, 1);
  assert.equal(flo.waiting, 0);
  const html = renderPage({ view });
  assert.match(html, /<p class="name">Plain title<\/p>/);
  assert.match(html, /Waiting on you <b>1<\/b>/);
  assert.equal(html.includes("Waiting on you <b>0</b>"), false);
  assert.equal((html.match(/Waiting on you/g) || []).length, 1);
});

test("the Link column is read wherever it sits", () => {
  const view = buildView([
    ["Link", "Status", "List", "Agent", "Item", "ID"],
    ["https://example.com/thread", "To do", "Waiting", "SEO agent", "Read the mail", "mail"],
  ], METRICS);
  assert.equal(view.groups[0].items[0].link, "https://example.com/thread");
  assert.equal(view.groups[0].waiting, 1);
});
