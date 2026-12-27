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
// This server's cgit, from index.json. With several domains it is a list, one address for
// each: the one on this domain's git. subdomain, or else the first.
function cgit(idx) {
  const all = (typeof idx.cgit === "string" ? idx.cgit : "").split(" ");
  const u = all.find((a) => a.includes("//git." + location.hostname + "/")) || all[0];
  return /^(https?:\/\/|\/)/.test(u) ? u.replace(/\/?$/, "/") : "/repos/";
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
function show(...kids) { main.replaceChildren(...kids.filter(Boolean)); window.scrollTo(0, 0); }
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
  let saved = null;   // the list of issues, loaded when its tab opens: it can be large
  const issues = () => (saved = saved || savedIssues(name));
  const entry = idx.repos.find((r) => r.name === name) || {}, gone = entry.gone;
  if (!info && !entry.name && !releases.length && !forks.length && !rescue) {
    // cgit's archive tab links here for every repo, also those on hosts the archive does not read
    show(el("h2", {}, name),
      el("div", { class: "facts" }, el("a", { href: cgit(idx) + path(name) + "/", text: "In the mirror" })),
      el("p", { class: "note", text: "Nothing is saved for this repo. It may not have been its turn yet, or its git host is not one the archive can read." }));
    return;
  }
  const facts = info ? [
    info.language, info.license && "License " + info.license, `★ ${num(info.stargazers_count)}`,
    info.created_at && "Created " + day(info.created_at), info.pushed_at && "Last push " + day(info.pushed_at),
    info.parent && "Fork of " + info.parent, info.archived && "Archived on its git host"].filter(Boolean) : [];
  const pane = el("div");
  const tabs = el("div", { class: "tabs" });
  const views = {
    releases: ["Releases", releases.length, () => releaseList(name, releases)],
    issues: ["Issues", null, async () => threads(name, await issues(), false)],
    pulls: ["Pull requests", null, async () => threads(name, await issues(), true)],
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
      el("a", { href: cgit(idx) + path(name) + "/", title: name + " in the repository browser, to read the code or clone it",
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

// --- all files of a release as one zip -----------------------------------------------

// The zip is put together here, in the browser, when it is asked for: the files are fetched
// one after another and written into it as they are (release files are packed already). So
// the server keeps no zips and spends nothing on making them.
const ZIP32 = 0xffffffff;          // sizes and places from here on need zip's 64-bit fields
const ZIP_PIECE = 8 << 20;         // handed on in pieces of this size
const ZIP_ASK = 512 << 20;         // from this size on, written straight to disk where the browser can

const CRC = new Uint32Array(256).map((_, n) => { for (let k = 0; k < 8; k++) n = n & 1 ? 0xedb88320 ^ (n >>> 1) : n >>> 1; return n; });
function crc32(crc, data) {
  for (let i = 0; i < data.length; i++) crc = CRC[(crc ^ data[i]) & 255] ^ (crc >>> 8);
  return crc;
}
// Numbers as zip stores them, lowest byte first: [bytes, value], ... (text is added as it is)
function packed(...fields) {
  const out = new Uint8Array(fields.reduce((n, f) => n + (f instanceof Uint8Array ? f.length : f[0]), 0)), view = new DataView(out.buffer);
  let at = 0;
  for (const f of fields) {
    if (f instanceof Uint8Array) { out.set(f, at); at += f.length; continue; }
    const [bytes, value] = f;
    if (bytes === 2) view.setUint16(at, value, true);
    else if (bytes === 4) view.setUint32(at, value, true);
    else view.setBigUint64(at, BigInt(value), true);
    at += bytes;
  }
  return out;
}
// What a file's header and its line in the zip's list share. e: { name, time, crc, size, wide }
function zipFields(e) {
  const t = e.time, year = Math.max(t.getFullYear(), 1980), size = e.wide ? ZIP32 : e.size;
  return [[2, e.wide ? 45 : 20], [2, 0x800], [2, 0],   // version needed; names are UTF-8; stored as they are
    [2, t.getHours() << 11 | t.getMinutes() << 5 | t.getSeconds() >> 1], [2, (year - 1980) << 9 | (t.getMonth() + 1) << 5 | t.getDate()],
    [4, e.crc], [4, size], [4, size], [2, e.name.length]];
}
function zipHeader(e) {
  const extra = e.wide ? packed([2, 1], [2, 16], [8, e.size], [8, e.size]) : new Uint8Array();
  return packed([4, 0x04034b50], ...zipFields(e), [2, extra.length], e.name, extra);
}
// The list at the end of the zip: every file and where it starts
function zipList(entries, at) {
  const lines = entries.map((e) => {
    const far = e.at >= ZIP32, more = [...(e.wide ? [[8, e.size], [8, e.size]] : []), ...(far ? [[8, e.at]] : [])];
    const extra = more.length ? packed([2, 1], [2, more.length * 8], ...more) : new Uint8Array();
    return packed([4, 0x02014b50], [2, 45], ...zipFields(e), [2, extra.length], [2, 0], [2, 0], [2, 0], [4, 0], [4, far ? ZIP32 : e.at], e.name, extra);
  });
  const n = entries.length, size = lines.reduce((a, l) => a + l.length, 0);
  if (at >= ZIP32 || size >= ZIP32 || n >= 0xffff) {
    lines.push(packed([4, 0x06064b50], [8, 44], [2, 45], [2, 45], [4, 0], [4, 0], [8, n], [8, n], [8, size], [8, at]),
      packed([4, 0x07064b50], [4, 0], [8, at + size], [4, 1]));
  }
  const short = Math.min(n, 0xffff);
  lines.push(packed([4, 0x06054b50], [2, 0], [2, 0], [2, short], [2, short], [4, Math.min(size, ZIP32)], [4, Math.min(at, ZIP32)], [2, 0]));
  return lines;
}

// Where the zip goes. add() takes the next pieces; hold() leaves room for a file's header,
// which is only known once the whole file has been read, and returns what fills it in.
function zipInBrowser(name) {   // kept by the browser, then saved like any download
  const parts = [];
  return {
    async add(pieces) { parts.push(new Blob(pieces)); },
    async hold() { const i = parts.push("") - 1; return async (header) => { parts[i] = header; }; },
    async close() {
      const url = URL.createObjectURL(new Blob(parts, { type: "application/zip" }));
      const a = el("a", { href: url, download: name });
      document.body.append(a);
      a.click();
      a.remove();
      setTimeout(() => URL.revokeObjectURL(url), 60000);
    },
    async drop() { parts.length = 0; },
  };
}
async function zipOnDisk(handle) {   // straight into the file the visitor picked
  const file = await handle.createWritable();
  let end = 0;
  const add = async (pieces) => { const b = new Blob(pieces); await file.write(b); end += b.size; };
  return {
    add,
    async hold(bytes) {
      const at = end;
      await add([new Uint8Array(bytes)]);
      return async (header) => { await file.write({ type: "write", position: at, data: header }); await file.seek(end); };
    },
    close: () => file.close(),
    async drop() {
      await file.abort();
      // The browser made an empty file when it was picked
      if (handle.remove && !(await handle.getFile()).size) await handle.remove();
    },
  };
}

// files: { name, url, size, time }. got(bytes) is called as they arrive.
async function makeZip(files, out, signal, got) {
  const entries = [];
  let at = 0;
  for (const f of files) {
    const r = await fetch(f.url, { cache: "no-store", signal });
    if (!r.ok) throw new Error(`${f.name}: the server answered HTTP ${r.status}`);
    const e = { name: new TextEncoder().encode(f.name), time: f.time, crc: 0, size: 0, at, wide: !f.size || f.size >= ZIP32 };
    const room = zipHeader(e).length, fill = await out.hold(room), reader = r.body.getReader();
    let crc = -1, pieces = [], waiting = 0;
    for (;;) {
      const { done, value } = await reader.read();
      if (value) {
        crc = crc32(crc, value);
        e.size += value.length;
        waiting += value.length;
        pieces.push(value);
        got(value.length);
      }
      if (pieces.length && (done || waiting >= ZIP_PIECE)) { await out.add(pieces); pieces = []; waiting = 0; }
      if (done) break;
    }
    if (f.size && e.size !== f.size) throw new Error(`${f.name} did not arrive whole`);
    e.crc = (crc ^ -1) >>> 0;
    await fill(zipHeader(e));
    entries.push(e);
    at += room + e.size;
  }
  signal.throwIfAborted();
  await out.add(zipList(entries, at));
  await out.close();
}

// Zips being made, in a corner of the page: they carry on while the visitor looks around
const zips = el("div", { class: "zips" }), making = new Set();
document.body.append(zips);
window.addEventListener("beforeunload", (e) => { if (making.size) e.preventDefault(); });

async function downloadZip(name, files) {
  const key = files[0].url;   // forks can have the same repo name and tag
  if (making.has(key)) return;
  making.add(key);
  const total = files.reduce((n, f) => n + f.size, 0), stop = new AbortController();
  let out = null, have = 0, shown = 0;
  const bar = el("progress", { max: total || 1, value: 0, "aria-label": "Progress of " + name });
  const count = el("span", { class: "muted" }), label = el("div", { role: "status" });
  const btn = el("button", { class: "btn", type: "button", text: "Cancel", onclick: () => stop.abort() });
  const row = el("div", { class: "card" }, label, bar, el("div", { class: "total" }, count, btn));
  const progress = () => { bar.value = have; count.textContent = `${size(have)} of ${size(total)}`; };
  const end = (text) => { label.textContent = text; bar.remove(); btn.textContent = "Close"; btn.onclick = () => row.remove(); };
  try {
    if (total >= ZIP_ASK && window.showSaveFilePicker) {
      let handle = null;
      try {
        handle = await showSaveFilePicker({ suggestedName: name, types: [{ description: "Zip file", accept: { "application/zip": [".zip"] } }] });
      } catch (e) {
        if (e.name === "AbortError") return;   // closed without picking a place
      }
      if (handle) out = await zipOnDisk(handle);
    }
    const kept = !out && total >= ZIP_ASK;
    out = out || zipInBrowser(name);
    label.textContent = "Making " + name;
    if (kept) row.insertBefore(el("div", { class: "who", text: "This browser holds the whole zip until it is done. If that fails, download the files one by one." }), bar);
    progress();
    zips.append(row);
    await makeZip(files, out, stop.signal, (bytes) => {
      have += bytes;
      if (Date.now() - shown >= 200) { shown = Date.now(); progress(); }
    });
    progress();
    end(name + " is ready");
    setTimeout(() => row.remove(), 10000);
  } catch (e) {
    const cancelled = stop.signal.aborted;
    stop.abort();
    if (out) await out.drop().catch(() => {});
    if (cancelled) { row.remove(); return; }
    zips.append(row);
    end(`Could not make ${name}: ${e.message}`);
    count.textContent = "The files can still be downloaded one by one.";
  } finally { making.delete(key); }
}

// How many files a release has and their size together, and the button for all of them
function releaseFiles(name, r) {
  const saved = r.assets.filter((a) => a.file), bytes = saved.reduce((n, a) => n + (a.size || 0), 0);
  const text = saved.length === r.assets.length ? plural(saved.length, "file") : `${num(saved.length)} of ${plural(r.assets.length, "file")} saved`;
  // The saved names: no two in a release are the same, and they are safe as file names
  const part = (a, i) => a.file.split("/").at(i);
  const when = (a) => { const t = new Date(a.created_at || r.published_at || r.created_at || NaN); return isNaN(t) ? new Date() : t; };
  return el("div", { class: "total" },
    el("span", { class: "muted", text: text + (saved.length ? " · " + size(bytes) : "") }),
    saved.length > 1 && el("button", { class: "btn", type: "button", text: "Download all (.zip)",
      title: `All ${num(saved.length)} files in one zip, made in your browser`,
      onclick: () => downloadZip(`${name.split("/")[1]}-${part(saved[0], -2)}.zip`,
        saved.map((a) => ({ name: part(a, -1), url: path(name, a.file), size: a.size || 0, time: when(a) }))) }));
}

function releaseList(name, releases) {
  if (!releases.length) return el("p", { class: "note", text: "No releases saved." });
  const box = el("div"), foot = el("div"), count = el("span", { class: "muted" });
  const saved = releases.flatMap((r) => r.assets.filter((a) => a.file));
  const all = saved.length ? `, ${plural(saved.length, "file")} · ${size(saved.reduce((n, a) => n + (a.size || 0), 0))}` : "";
  const [hideBare, hideBox] = toggle("hide-bare-releases", "Hide releases without files",
    "Leaves out releases that have only notes: their source code is in the mirror anyway", update);
  function update() {
    const shown = releases.filter((r) => !(hideBox.checked && !r.assets.length));
    count.textContent = (shown.length === releases.length ? plural(releases.length, "release") : `${num(shown.length)} of ${plural(releases.length, "release")}`) + all;
    box.replaceChildren();
    foot.replaceChildren(shown.length ? more(shown, card, box) : el("p", { class: "note", text: "No releases with files." }));
  }
  const card = (r) => el("div", { class: "card" },
    el("h3", {}, r.name || r.tag, r.prerelease && el("span", { class: "badge", text: "pre-release" }),
      r.draft && el("span", { class: "badge", text: "draft" }),
      r.removed_upstream && el("span", { class: "badge warn", text: "removed upstream " + day(r.removed_upstream) })),
    el("div", { class: "who", text: [r.tag, day(r.published_at || r.created_at), r.author && "by " + r.author].filter(Boolean).join(" · ") }),
    r.body && el("details", {}, el("summary", { text: "Release notes" }), el("div", { class: "text", text: r.body })),
    r.assets.length > 0 && releaseFiles(name, r),
    r.assets.length ? el("ul", { class: "files" }, ...r.assets.map((a) => el("li", {},
      el("span", {}, a.file ? el("a", { href: path(name, a.file), download: a.name, text: a.name }) : el("span", { text: a.name }),
        a.removed_upstream && el("span", { class: "badge warn", text: "removed upstream" }),
        !a.file && el("span", { class: "badge", text: a.skipped ? "not saved: " + a.skipped : "not saved yet" })),
      el("span", { class: "muted", title: a.sha256 ? "SHA-256 " + a.sha256 : null, text: size(a.size) })))) :
      el("p", { class: "who", text: "No files (the source code is in the mirror)." }));
  update();
  return el("div", {}, el("div", { class: "tools" }, hideBare, count), box, foot);
}

// A repo's issues and pull requests: a list without their text, and the text in pieces (numbers
// n to n + per - 1 in issues/<n>.json), read when it is needed. Gives { items, bytes (of all
// the text), start(i) (the piece an item is in), piece(start) }.
const SMALL = 20 << 20;   // up to this much text is searched, and kept, without asking
async function savedIssues(name) {
  const list = await json(path(name, "issues/list.json"), null);
  if (!list) {   // saved before they were in pieces: one file with everything
    const all = await json(path(name, "issues.json"), []);
    return { items: all.map((i) => ({ ...i, comments: i.comments.length })), bytes: 0, start: () => 0, piece: async () => all };
  }
  const kept = new Map();
  return {
    items: list.issues, bytes: list.bytes, start: (i) => Math.floor(i.number / list.per) * list.per,
    piece(start) {
      if (!kept.has(start)) {
        if (list.bytes > SMALL && kept.size >= 4) kept.delete(kept.keys().next().value);
        const p = json(path(name, `issues/${start}.json`), null);
        kept.set(start, p);
        p.then((got) => { if (!got) kept.delete(start); });   // failed: asked for again next time
      }
      return kept.get(start);
    },
  };
}

function threads(name, saved, pulls) {
  const items = saved.items.filter((i) => !!i.pull === pulls && i.title);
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
      i.comments > 0 && el("span", { class: "badge", text: plural(i.comments, "comment") })),
      el("div", { class: "who", text: [i.user && "by " + i.user, day(i.created_at), i.closed_at && "closed " + day(i.closed_at),
        (i.labels || []).join(", ")].filter(Boolean).join(" · ") }), body);
    d.addEventListener("toggle", async () => {
      if (!d.open || body.childElementCount) return;
      body.append(el("div", { class: "who", role: "status", text: "Loading…" }));
      const whole = (await saved.piece(saved.start(i)) || []).find((x) => x.number === i.number);
      body.replaceChildren();
      if (!whole) {
        if (d.open) body.append(el("p", { class: "who", text: "Could not load the text." }));
        d.addEventListener("toggle", () => body.replaceChildren(), { once: true });   // closed: try again when it opens
        return;
      }
      body.append(...[el("div", { class: "text", text: whole.body || "(no description)" }),
        ...whole.comments.map((c) => el("div", { class: "thread" },
          el("div", { class: "who", text: `${c.user || "?"} · ${day(c.created_at)}` }), el("div", { class: "text", text: c.body }))),
        whole.html_url && el("p", { class: "who" }, upstream(whole.html_url)),
        pulls && el("p", { class: "who", text: `Its commits are in the mirror as refs/pull/${i.number}/head: ` +
          `git fetch <mirror URL> pull/${i.number}/head` })].filter(Boolean));
    });
    return d;
  }
  let turn = 0, timer = 0;   // a newer search ends the one still going
  function draw(shown, note) {
    box.replaceChildren();
    foot.replaceChildren(el("p", { class: "note" }, `${num(shown.length)} shown`, note || null), more(shown, render, box));
  }
  function update() {
    const mine = ++turn, s = state.value, t = q.value.trim().toLowerCase();
    clearTimeout(timer);
    const some = items.filter((i) => !s || i.state === s), found = new Set(some.filter((i) => i.title.toLowerCase().includes(t)));
    const rest = some.filter((i) => !found.has(i));
    if (!t || !rest.length) { draw([...found]); return; }
    // The titles are here; the text is read a piece at a time
    async function text() {
      const by = Map.groupBy ? Map.groupBy(rest, saved.start) : rest.reduce((m, i) => m.set(saved.start(i), [...(m.get(saved.start(i)) || []), i]), new Map());
      const status = el("span", { role: "status" });
      draw([...found], status);
      let done = 0, failed = 0;
      for (const [start, wanted] of by) {
        status.textContent = ` so far, searching the text: ${Math.floor(100 * done++ / by.size)}%`;
        const got = await saved.piece(start);
        if (mine !== turn) return;
        if (!got) { failed++; continue; }
        const hits = new Set(got.filter((x) => (x.body || "").toLowerCase().includes(t)).map((x) => x.number));
        for (const i of wanted) if (hits.has(i.number)) found.add(i);
      }
      draw(some.filter((i) => found.has(i)), failed ? " (some of the text could not be loaded)" : null);
    }
    if (saved.bytes <= SMALL) { draw([...found]); timer = setTimeout(text, 250); return; }
    draw([...found], [" by title. ", el("button", { class: "btn", type: "button", text: `Search the text too (reads ${size(saved.bytes)})`, onclick: text })]);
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
