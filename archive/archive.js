// The repo archive page: every repo saved by gitreflector-github, and for one repo
// (#owner/repo) its releases with their files, issues, pull requests and forks.
// Everything from upstream is shown as plain text (textContent), never as HTML.
"use strict";
const main = document.getElementById("main");
const PAGE = 100;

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
function path(name, rest) {
  return name.split("/").concat(rest ? rest.split("/") : []).map(encodeURIComponent).join("/");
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
  const body = el("tbody");
  function rows() {
    const q = filter.value.trim().toLowerCase();
    body.replaceChildren(...repos.filter((r) => !q || r.name.toLowerCase().includes(q) ||
      (r.description || "").toLowerCase().includes(q)).map((r) => el("tr", {},
      el("td", {}, el("a", { href: "#" + r.name, text: r.name }), r.gone && el("span", { class: "badge warn", text: "gone from its git host" }),
        r.description && el("div", { class: "muted", text: r.description })),
      el("td", { class: "n", text: r.releases ? `${num(r.releases)} (${num(r.files)} files, ${size(r.bytes || 0)})` : "–" }),
      el("td", { class: "n", text: num(r.issues) }),
      el("td", { class: "n", text: num(r.pulls) }),
      el("td", { class: "n", text: num(r.forks) }))));
  }
  filter.addEventListener("input", rows);
  rows();
  show(
    el("p", { class: "note", text: `What git does not carry, saved from the git host: ${num(total.files)} release files (${size(total.bytes)}), ` +
      `${plural(total.issues, "issue")} and ${plural(total.pulls, "pull request")} across ${plural(repos.length, "repo")}, ` +
      "with their discussions. " +
      "Kept even after they are removed upstream." }),
    el("div", { class: "tools" }, filter),
    el("table", {}, el("thead", {}, el("tr", {}, el("th", { text: "Repo" }), el("th", { class: "n", text: "Releases" }),
      el("th", { class: "n", text: "Issues" }), el("th", { class: "n", text: "Pull requests" }), el("th", { class: "n", text: "Forks" }))), body));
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
  const gone = (idx.repos.find((r) => r.name === name) || {}).gone;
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
      el("a", { href: "https://github.com/" + path(name), rel: "noreferrer", text: "On GitHub" }),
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
  const box = el("div");
  const btn = more(releases, (r) => el("div", { class: "card" },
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
      el("p", { class: "who", text: "No files (the source code is in the mirror)." })), box);
  return el("div", {}, box, btn);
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
        i.html_url && el("p", { class: "who" }, el("a", { href: i.html_url, rel: "noreferrer", text: "On GitHub" })),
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

function forkList(forks) {
  if (!forks.length) return el("p", { class: "note", text: "No forks recorded." });
  return el("table", {}, el("thead", {}, el("tr", {}, el("th", { text: "Fork" }), el("th", { class: "n", text: "Last push" }),
    el("th", { class: "n", text: "Stars" }))), el("tbody", {}, ...forks.map((f) => el("tr", {},
    el("td", {}, el("a", { href: "https://github.com/" + path(f.full_name), rel: "noreferrer", text: f.full_name })),
    el("td", { class: "n", text: day(f.pushed_at) }), el("td", { class: "n", text: num(f.stars) })))));
}

function rescueList(name, rescue) {
  return el("div", {},
    el("p", { class: "note", text: `${name} is gone from its git host. These forks still answer; their branches were saved in the mirror ` +
      `under refs/forks/<owner>/heads/. "Newer commits" counts what they have that the last backup lacks. Checked ${day(rescue.checked)}.` }),
    rescue.forks.length ? el("table", {}, el("thead", {}, el("tr", {}, el("th", { text: "Fork" }), el("th", { class: "n", text: "Newer commits" }),
      el("th", { class: "n", text: "Branches" }), el("th", { class: "n", text: "Last push" }))),
      el("tbody", {}, ...rescue.forks.map((f) => el("tr", {},
        el("td", {}, el("a", { href: f.url, rel: "noreferrer", text: f.fork })),
        el("td", { class: "n", text: num(f.ahead) }), el("td", { class: "n", text: num(f.branches) }),
        el("td", { class: "n", text: day(f.pushed_at) }))))) :
      el("p", { class: "note", text: "None of its recorded forks answered." }));
}

function route() {
  const name = decodeURIComponent(location.hash.slice(1));
  if (/^[A-Za-z0-9-]+\/[A-Za-z0-9._-]+$/.test(name)) repo(name); else list();
}
window.addEventListener("hashchange", route);
route();
