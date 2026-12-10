// The repo archive page: every repo saved by gitreflector-github, and for one repo
// (#owner/repo) its releases with their files, issues, pull requests and forks.
// Everything from upstream is shown as plain text (textContent), never as HTML.
"use strict";
const main = document.getElementById("main");
const PAGE = 100;

// The site's banner (gitreflector-admin banner): a note across the top of every page.
// Its × hides it in this browser until a new one is put up.
function siteBanner() {
  fetch("/torrents/banner.json", { cache: "no-store" }).then(function (r) { return r.ok ? r.json() : null; }).then(function (b) {
    if (!b || !b.text) return;
    var key = "gitreflector.banner-hidden";
    try { if (localStorage.getItem(key) === String(b.set)) return; } catch (e) {}
    var box = document.createElement("div");
    box.className = "site-banner" + (b.tone === "warning" ? " warning" : "");
    box.setAttribute("role", "note");
    var t = document.createElement("span");
    t.textContent = b.text;
    box.appendChild(t);
    var link = b.link || "";
    if (link.indexOf("https://") === 0 || link.indexOf("http://") === 0 || link.charAt(0) === "/") {
      var a = document.createElement("a");
      a.href = link;
      a.textContent = "More";
      box.appendChild(a);
    }
    var x = document.createElement("button");
    x.type = "button";
    x.textContent = "×";
    x.title = "Hide this note";
    x.setAttribute("aria-label", "Hide this note");
    x.addEventListener("click", function () {
      box.remove();
      try { localStorage.setItem(key, String(b.set)); } catch (e) {}
    });
    box.appendChild(x);
    document.body.insertBefore(box, document.body.firstChild);
  }).catch(function () {});
}
siteBanner();

function el(tag, attrs, ...kids) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v == null || v === false) continue;
    if (k === "text") e.textContent = v;
    else if (k === "class") e.className = v;
    else if (k.startsWith("on")) e.addEventListener(k.slice(2), v);
    else e.setAttribute(k, v === true ? "" : v);
  }
  for (const k of kids.flat()) if (k != null && k !== false) e.append(k);
  return e;
}
function size(b) {
  const u = ["B", "KB", "MB", "GB", "TB"]; let i = 0;
  while (b >= 1024 && i < u.length - 1) { b /= 1024; i++; }
  return (i ? b.toFixed(b < 10 ? 1 : 0) : b) + " " + u[i];
}
// UTC or the browser's own time zone: the site-wide setting chosen on the homepage
let timeZone = "UTC";
try { if (localStorage.getItem("gitreflector.time") === "local") timeZone = undefined; } catch (e) { /* not available */ }
function day(s) {
  return s ? new Date(s).toLocaleDateString(undefined, { day: "numeric", month: "short", year: "numeric", timeZone }) : "";
}
function num(n) { return (n || 0).toLocaleString(); }
function plural(n, word) { return `${num(n)} ${word}${n === 1 ? "" : "s"}`; }
// Choices kept in this browser, under "archive."
function recall(k, d) { try { return localStorage.getItem("archive." + k) ?? d; } catch (e) { return d; } }
function remember(k, v) { try { localStorage.setItem("archive." + k, v); } catch (e) { /* not available */ } }
// A checkbox that remembers itself; calls change() when flipped.
function toggle(key, label, title, change) {
  const box = el("input", { type: "checkbox" });
  box.checked = recall(key, "0") === "1";
  box.addEventListener("change", () => { remember(key, box.checked ? "1" : "0"); change(); });
  return [el("label", { class: "check", title }, box, " " + label), box];
}
// A table that sorts by any column when its heading is clicked (click again to reverse), kept
// per table. columns: { key, label, n (a number: right-aligned, biggest first), sort(item) }.
// fallback: "key:asc" or "key:desc". Blank values always go last.
function sortable(id, columns, fallback, row) {
  let [key, dir] = recall("sort." + id, fallback).split(":");
  if (!columns.some((c) => c.key === key)) [key, dir] = fallback.split(":");
  const head = el("tr"), body = el("tbody");
  let items = [];
  const blank = (v) => v == null || v === "";
  function draw() {
    const col = columns.find((c) => c.key === key), sign = dir === "asc" ? 1 : -1;
    head.replaceChildren(...columns.map((c) => el("th", { class: c.n ? "n" : null,
      "aria-sort": c.key === key ? (dir === "asc" ? "ascending" : "descending") : "none" },
      el("button", { type: "button", class: "sort", title: "Sort by this column", onclick: () => {
        if (c.key === key) dir = dir === "asc" ? "desc" : "asc"; else { key = c.key; dir = c.n ? "desc" : "asc"; }
        remember("sort." + id, key + ":" + dir);
        draw();
      } }, c.label, el("span", { class: "arrow", "aria-hidden": "true", text: c.key === key ? (dir === "asc" ? " ▲" : " ▼") : "" })))));
    const sorted = items.slice().sort((a, b) => {
      const x = col.sort(a), y = col.sort(b);
      if (blank(x) || blank(y)) return blank(x) - blank(y);
      return (typeof x === "string" ? x.localeCompare(y, undefined, { sensitivity: "base" }) : x - y) * sign;
    });
    body.replaceChildren(...sorted.map(row));
  }
  return { table: el("div", { class: "scroll" }, el("table", {}, el("thead", {}, head), body)),
    set(list) { items = list; draw(); } };
}
function path(name, rest) {
  return name.split("/").concat(rest ? rest.split("/") : []).map(encodeURIComponent).join("/");
}
// A link to the git host, with "On <host>" as its text unless another is given. Only web
// addresses: the host's own answers name them, and they could hold anything.
function upstream(url, text) {
  let u;
  try { u = new URL(url); } catch (e) { return null; }
  if (u.protocol !== "https:" && u.protocol !== "http:") return null;
  return el("a", { href: u.href, rel: "noreferrer", text: text || "On " + (u.hostname === "github.com" ? "GitHub" : u.host) });
}
async function json(url, fallback) {
  try {
    const r = await fetch(url, { cache: "no-cache" });
    if (!r.ok) return fallback;
    return await r.json();
  } catch (e) { return fallback; }
}
function show(...kids) { main.replaceChildren(...kids); window.scrollTo(0, 0); }
// "Loading…" with a spinner, while the files are fetched
const loadingNote = () => el("p", { class: "note busy", text: "Loading…" });

// --- every repo ---------------------------------------------------------------

async function list() {
  document.title = "Repo archive";
  show(loadingNote());
  const idx = await json("index.json", null);
  if (!idx || !idx.repos.length) {
    show(el("p", { class: "note", text: "Nothing saved yet: the archive fills in over the first runs after each sync." }));
    return;
  }
  const repos = idx.repos;
  const total = repos.reduce((a, r) => ({ files: a.files + (r.files || 0), bytes: a.bytes + (r.bytes || 0),
    issues: a.issues + (r.issues || 0), pulls: a.pulls + (r.pulls || 0) }), { files: 0, bytes: 0, issues: 0, pulls: 0 });
  document.getElementById("status").textContent = "Updated " + day(idx.updated);
  const filter = el("input", { type: "search", placeholder: "Filter repos", "aria-label": "Filter repos" });
  // Nothing saved for it at all: no releases, issues, pull requests or forks
  const empty = (r) => !(r.releases || r.issues || r.pulls || r.forks);
  const [hideEmpty, hideBox] = toggle("hide-empty", "Hide empty", "Leaves out repos with nothing saved: no releases, issues, pull requests or forks", rows);
  const SHOW = { "": ["All repos", () => true], releases: ["With releases", (r) => r.releases], files: ["With release files", (r) => r.files],
    issues: ["With issues", (r) => r.issues], pulls: ["With pull requests", (r) => r.pulls], forks: ["With forks", (r) => r.forks],
    gone: ["Gone from its git host", (r) => r.gone] };
  const which = el("select", { "aria-label": "Show" }, ...Object.entries(SHOW).map(([v, [label]]) => el("option", { value: v, text: label })));
  which.value = SHOW[recall("show", "")] ? recall("show", "") : "";
  which.addEventListener("change", () => { remember("show", which.value); rows(); });
  const count = el("span", { class: "muted" });
  const table = sortable("repos", [
    { key: "name", label: "Repo", sort: (r) => r.name },
    { key: "releases", label: "Releases", n: true, sort: (r) => r.releases || 0 },
    { key: "bytes", label: "Release files", n: true, sort: (r) => r.bytes || 0 },
    { key: "issues", label: "Issues", n: true, sort: (r) => r.issues || 0 },
    { key: "pulls", label: "Pull requests", n: true, sort: (r) => r.pulls || 0 },
    { key: "forks", label: "Forks", n: true, sort: (r) => r.forks || 0 },
    { key: "stars", label: "Stars", n: true, sort: (r) => r.stars },
    { key: "pushed", label: "Last push", n: true, sort: (r) => r.pushed || "" },
  ], "name:asc", (r) => el("tr", {},
    el("td", {}, el("a", { href: "#" + r.name, text: r.name }), r.gone && el("span", { class: "badge warn", text: "gone from its git host" }),
      empty(r) && el("span", { class: "badge", text: "empty" }), r.description && el("div", { class: "muted", text: r.description })),
    el("td", { class: "n", text: r.releases ? num(r.releases) : "–" }),
    el("td", { class: "n", text: r.files ? `${num(r.files)} (${size(r.bytes || 0)})` : "–" }),
    el("td", { class: "n", text: num(r.issues) }),
    el("td", { class: "n", text: num(r.pulls) }),
    el("td", { class: "n", text: num(r.forks) }),
    el("td", { class: "n", text: r.stars == null ? "–" : num(r.stars) }),
    el("td", { class: "n", text: day(r.pushed) || "–" })));
  function rows() {
    const q = filter.value.trim().toLowerCase(), keep = SHOW[which.value][1];
    const shown = repos.filter((r) => (!q || r.name.toLowerCase().includes(q) || (r.description || "").toLowerCase().includes(q)) &&
      keep(r) && !(hideBox.checked && empty(r)));
    table.set(shown);
    count.textContent = shown.length === repos.length ? plural(repos.length, "repo") : `${num(shown.length)} of ${plural(repos.length, "repo")}`;
  }
  filter.addEventListener("input", rows);
  rows();
  show(
    el("p", { class: "note", text: `What git does not carry, saved from the git host: ${num(total.files)} release files (${size(total.bytes)}), ` +
      `${plural(total.issues, "issue")} and ${plural(total.pulls, "pull request")} across ${plural(repos.length, "repo")}, ` +
      "with their discussions. " +
      "Kept even after they are removed upstream." }),
    el("div", { class: "tools" }, filter, which, hideEmpty, count),
    table.table);
}

// --- one repo -------------------------------------------------------------------

async function repo(name) {
  document.title = name + " - Repo archive";
  document.getElementById("status").textContent = "";
  show(loadingNote());
  const [info, releases, forks, rescue, idx] = await Promise.all([
    json(path(name, "repo.json"), null), json(path(name, "releases.json"), []),
    json(path(name, "forks.json"), []), json(path(name, "rescue.json"), null), json("index.json", { repos: [] })]);
  let issues = null;  // loaded when its tab opens: it can be large
  const entry = idx.repos.find((r) => r.name === name) || {}, gone = entry.gone;
  const facts = info ? [
    info.language, info.license && "License " + info.license, `★ ${num(info.stargazers_count)}`,
    info.created_at && "Created " + day(info.created_at), info.pushed_at && "Last push " + day(info.pushed_at),
    info.parent && "Fork of " + info.parent, info.archived && "Archived on its git host"].filter(Boolean) : [];
  const pane = el("div");
  const tabs = el("div", { class: "tabs" });
  const views = {
    releases: ["Releases", releases.length, () => releaseList(name, releases)],
    issues: ["Issues", null, async () => threads(name, (issues = issues || await json(path(name, "issues.json"), [])), false)],
    pulls: ["Pull requests", null, async () => threads(name, (issues = issues || await json(path(name, "issues.json"), [])), true)],
    forks: ["Forks", forks.length, () => forkList(forks)],
  };
  if (rescue) views.rescue = ["Fork rescue", rescue.forks.length, () => rescueList(name, rescue)];
  async function open(key) {
    for (const b of tabs.children) b.setAttribute("aria-pressed", b.dataset.key === key);
    pane.replaceChildren(loadingNote());
    pane.replaceChildren(await views[key][2]());
  }
  for (const [key, [label, count]] of Object.entries(views)) {
    tabs.append(el("button", { class: "btn", type: "button", "data-key": key, text: label + (count != null ? ` (${num(count)})` : ""),
      onclick: () => open(key) }));
  }
  show(
    el("h2", {}, name, gone && el("span", { class: "badge warn", text: "gone from its git host" })),
    info && info.description && el("p", { class: "note", text: info.description }),
    el("div", { class: "facts" }, ...facts.map((f) => el("span", { text: f })),
      // This server's cgit, like the tree view's links; it is still there after the git host drops the repo
      el("a", { href: "/repos/" + path(name) + "/", title: name + " in the repository browser, to read the code or clone it",
        text: "In the mirror" }),
      upstream((info && info.html_url) || (entry.host || "https://github.com") + "/" + path(name)),
      info && info.homepage && /^https?:\/\//.test(info.homepage) && el("a", { href: info.homepage, rel: "noreferrer nofollow", text: "Homepage" }),
      el("a", { href: path(name) + "/", text: "All files" })),
    tabs, pane);
  open(gone && rescue ? "rescue" : releases.length ? "releases" : "issues");
}

function more(items, render, into) {
  let shown = 0;
  const btn = el("button", { class: "btn more", type: "button", text: "Show more" });
  function next() {
    into.append(...items.slice(shown, shown + PAGE).map(render));
    shown += PAGE;
    btn.hidden = shown >= items.length;
  }
  btn.addEventListener("click", next);
  next();
  return btn;
}

function releaseList(name, releases) {
  if (!releases.length) return el("p", { class: "note", text: "No releases saved." });
  const box = el("div"), foot = el("div"), count = el("span", { class: "muted" });
  const [hideBare, hideBox] = toggle("hide-bare-releases", "Hide releases without files",
    "Leaves out releases that have only notes: their source code is in the mirror anyway", update);
  function update() {
    const shown = releases.filter((r) => !(hideBox.checked && !r.assets.length));
    count.textContent = shown.length === releases.length ? plural(releases.length, "release") : `${num(shown.length)} of ${plural(releases.length, "release")}`;
    box.replaceChildren();
    foot.replaceChildren(shown.length ? more(shown, card, box) : el("p", { class: "note", text: "No releases with files." }));
  }
  const card = (r) => el("div", { class: "card" },
    el("h3", {}, r.name || r.tag, r.prerelease && el("span", { class: "badge", text: "pre-release" }),
      r.draft && el("span", { class: "badge", text: "draft" }),
      r.removed_upstream && el("span", { class: "badge warn", text: "removed upstream " + day(r.removed_upstream) })),
    el("div", { class: "who", text: [r.tag, day(r.published_at || r.created_at), r.author && "by " + r.author].filter(Boolean).join(" · ") }),
    r.body && el("details", {}, el("summary", { text: "Release notes" }), el("div", { class: "text", text: r.body })),
    r.assets.length ? el("ul", { class: "files" }, ...r.assets.map((a) => el("li", {},
      el("span", {}, a.file ? el("a", { href: path(name, a.file), download: a.name, text: a.name }) : el("span", { text: a.name }),
        a.removed_upstream && el("span", { class: "badge warn", text: "removed upstream" }),
        !a.file && el("span", { class: "badge", text: a.skipped ? "not saved: " + a.skipped : "not saved yet" })),
      el("span", { class: "muted", title: a.sha256 ? "SHA-256 " + a.sha256 : null, text: size(a.size) })))) :
      el("p", { class: "who", text: "No files (the source code is in the mirror)." }));
  update();
  return el("div", {}, el("div", { class: "tools" }, hideBare, count), box, foot);
}

function threads(name, all, pulls) {
  const items = all.filter((i) => !!i.pull === pulls && i.title);
  if (!items.length) return el("p", { class: "note", text: pulls ? "No pull requests saved." : "No issues saved." });
  const state = el("select", { "aria-label": "State" }, el("option", { value: "", text: "Open and closed" }),
    el("option", { value: "open", text: "Open" }), el("option", { value: "closed", text: "Closed" }));
  const q = el("input", { type: "search", placeholder: "Search titles and text", "aria-label": "Search" });
  const box = el("div"), foot = el("div");
  function render(i) {
    const body = el("div");
    const d = el("details", { class: "card" }, el("summary", {},
      el("b", { text: `#${i.number} ` }), i.title,
      el("span", { class: "badge", text: i.state || "?" }),
      i.comments.length && el("span", { class: "badge", text: `${i.comments.length} comment${i.comments.length === 1 ? "" : "s"}` })),
      el("div", { class: "who", text: [i.user && "by " + i.user, day(i.created_at), i.closed_at && "closed " + day(i.closed_at),
        (i.labels || []).join(", ")].filter(Boolean).join(" · ") }), body);
    d.addEventListener("toggle", () => {
      if (!d.open || body.childElementCount) return;
      body.append(...[el("div", { class: "text", text: i.body || "(no description)" }),
        ...i.comments.map((c) => el("div", { class: "thread" },
          el("div", { class: "who", text: `${c.user || "?"} · ${day(c.created_at)}` }), el("div", { class: "text", text: c.body }))),
        i.html_url && el("p", { class: "who" }, upstream(i.html_url)),
        pulls && el("p", { class: "who", text: `Its commits are in the mirror as refs/pull/${i.number}/head: ` +
          `git fetch <mirror URL> pull/${i.number}/head` })].filter(Boolean));
    });
    return d;
  }
  function update() {
    const s = state.value, t = q.value.trim().toLowerCase();
    const shown = items.filter((i) => (!s || i.state === s) && (!t || i.title.toLowerCase().includes(t) ||
      (i.body || "").toLowerCase().includes(t)));
    box.replaceChildren();
    foot.replaceChildren(el("p", { class: "note", text: `${num(shown.length)} shown` }), more(shown, render, box));
  }
  state.addEventListener("change", update);
  q.addEventListener("input", update);
  update();
  return el("div", {}, el("div", { class: "tools" }, state, q), box, foot);
}

// A fork never pushed to since it was made has nothing of its own: GitHub keeps the last push of the
// repo it forked, which is older than the fork itself.
const emptyFork = (f) => !!(f.pushed_at && f.created_at && f.pushed_at <= f.created_at);
function forkList(forks) {
  if (!forks.length) return el("p", { class: "note", text: "No forks recorded." });
  const q = el("input", { type: "search", placeholder: "Filter forks", "aria-label": "Filter forks" });
  const [hideEmpty, hideBox] = toggle("hide-empty-forks", "Hide empty forks",
    "Leaves out forks nobody has pushed to since they were made: they hold nothing of their own", update);
  const count = el("span", { class: "muted" });
  const table = sortable("forks", [
    { key: "name", label: "Fork", sort: (f) => f.full_name },
    { key: "created", label: "Forked", n: true, sort: (f) => f.created_at || "" },
    { key: "pushed", label: "Last push", n: true, sort: (f) => emptyFork(f) ? "" : f.pushed_at || "" },
    { key: "stars", label: "Stars", n: true, sort: (f) => f.stars || 0 },
  ], "pushed:desc", (f) => el("tr", {},
    el("td", {}, upstream(f.html_url || "https://github.com/" + path(f.full_name), f.full_name) || f.full_name,
      emptyFork(f) && el("span", { class: "badge", text: "empty", title: "No pushes since it was forked" })),
    el("td", { class: "n", text: day(f.created_at) || "–" }),
    el("td", { class: "n", text: emptyFork(f) ? "never" : day(f.pushed_at) || "–" }),
    el("td", { class: "n", text: num(f.stars) })));
  function update() {
    const t = q.value.trim().toLowerCase();
    const shown = forks.filter((f) => (!t || f.full_name.toLowerCase().includes(t)) && !(hideBox.checked && emptyFork(f)));
    table.set(shown);
    const n = forks.filter(emptyFork).length;
    count.textContent = (shown.length === forks.length ? plural(forks.length, "fork") : `${num(shown.length)} of ${plural(forks.length, "fork")}`) +
      (n ? `, ${num(n)} empty` : "");
  }
  q.addEventListener("input", update);
  update();
  return el("div", {}, el("div", { class: "tools" }, q, hideEmpty, count), table.table);
}

function rescueList(name, rescue) {
  return el("div", {},
    el("p", { class: "note", text: `${name} is gone from its git host. These forks still answer; their branches were saved in the mirror ` +
      `under refs/forks/<owner>/heads/. "Newer commits" counts what they have that the last backup lacks. Checked ${day(rescue.checked)}.` }),
    rescue.forks.length ? rescueTable(rescue.forks) : el("p", { class: "note", text: "None of its recorded forks answered." }));
}
function rescueTable(forks) {
  const table = sortable("rescue", [
    { key: "name", label: "Fork", sort: (f) => f.fork },
    { key: "ahead", label: "Newer commits", n: true, sort: (f) => f.ahead || 0 },
    { key: "branches", label: "Branches", n: true, sort: (f) => f.branches || 0 },
    { key: "pushed", label: "Last push", n: true, sort: (f) => f.pushed_at || "" },
  ], "ahead:desc", (f) => el("tr", {},
    el("td", {}, upstream(f.url, f.fork) || f.fork),
    el("td", { class: "n", text: num(f.ahead) }), el("td", { class: "n", text: num(f.branches) }),
    el("td", { class: "n", text: day(f.pushed_at) })));
  table.set(forks);
  return table.table;
}

function route() {
  const name = decodeURIComponent(location.hash.slice(1));
  if (/^[A-Za-z0-9._-]+\/[A-Za-z0-9._-]+$/.test(name)) repo(name); else list();
}
window.addEventListener("hashchange", route);
route();
