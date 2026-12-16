import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import assert from "node:assert/strict";
import test from "node:test";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");

function filesUnder(dir, found = []) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (entry.name === "node_modules" || entry.name === "dist" || entry.name === ".git") continue;
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) filesUnder(full, found);
    else found.push(full);
  }
  return found;
}

test("robots.txt does not advertise the private page", () => {
  const robots = fs.readFileSync(path.join(root, "public/robots.txt"), "utf8");
  assert.match(robots, /Disallow: \/thanks\n/);
  assert.doesNotMatch(robots, /Disallow:\s*\/w-/);
  assert.equal(robots.includes("WORKSPACE"), false);
  assert.equal(robots.toLowerCase().includes("workspace"), false);
});

test("the public site does not link to the private page", () => {
  const text = ["src", "public"].flatMap((dir) => filesUnder(path.join(root, dir)))
    .filter((file) => /\.(astro|html|css|js|svg|txt|xml)$/.test(file))
    .map((file) => fs.readFileSync(file, "utf8"))
    .join("\n");
  assert.equal(text.includes("WORKSPACE_PATH"), false);
  assert.equal(text.includes("Enter the password to open this page"), false);
  assert.equal(text.includes("SEO and AI progress"), false);
  assert.equal(fs.existsSync(path.join(root, "src/pages", "w-testpath1234567890.astro")), false);
});

test("the production build keeps the existing pages and omits the private page", () => {
  execFileSync("npm", ["run", "build"], { cwd: root, stdio: "inherit" });
  const dist = path.join(root, "dist");
  for (const file of [
    "index.html",
    "essay/index.html",
    "preppit/index.html",
    "focused-acceleration-model/index.html",
    "thanks/index.html",
    "dayone/index.html",
    "dayone/console.html",
    "robots.txt",
    "sitemap-index.xml",
    "sitemap-0.xml",
  ]) {
    assert.equal(fs.existsSync(path.join(dist, file)), true, file);
  }

  const home = fs.readFileSync(path.join(dist, "index.html"), "utf8");
  assert.match(home, /A strategy company/);
  assert.match(home, /content="index, follow/);
  const essay = fs.readFileSync(path.join(dist, "essay/index.html"), "utf8");
  assert.match(essay, /content="index, follow/);
  const thanks = fs.readFileSync(path.join(dist, "thanks/index.html"), "utf8");
  assert.match(thanks, /noindex, nofollow/);
  const dayone = fs.readFileSync(path.join(dist, "dayone/index.html"), "utf8");
  assert.match(dayone, /How you do the work/);
  assert.match(dayone, /noindex, nofollow/);
  assert.equal(
    fs.readFileSync(path.join(dist, "robots.txt"), "utf8"),
    fs.readFileSync(path.join(root, "public/robots.txt"), "utf8"),
  );

  const xml = fs.readFileSync(path.join(dist, "sitemap-0.xml"), "utf8");
  const locs = [...xml.matchAll(/<loc>([^<]+)<\/loc>/g)].map((match) => match[1]).sort();
  assert.deepEqual(locs, [
    "https://thisisrupture.com/",
    "https://thisisrupture.com/essay/",
    "https://thisisrupture.com/focused-acceleration-model/",
    "https://thisisrupture.com/preppit/",
  ].sort());
  assert.equal(xml.includes("dayone"), false);
  assert.equal(xml.includes("/w-"), false);

  const html = filesUnder(dist)
    .filter((file) => file.endsWith(".html"))
    .map((file) => fs.readFileSync(file, "utf8"))
    .join("\n");
  assert.equal(html.includes("Enter the password to open this page"), false);
  assert.equal(html.includes("SEO and AI progress"), false);
});
