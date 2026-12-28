"use strict";
// Shared by every tree view page: the list (app.js), the full-page tree (tree.js), the timeline and contributors.
// Every string from a repo is untrusted: it only ever reaches the page as text, never as HTML.

const $ = (id) => document.getElementById(id);

// Remembered per browser; the page works the same without it.
function recall(key, fallback) { try { return localStorage.getItem(`tree.${key}`) || fallback; } catch { return fallback; } }
function remember(key, value) { try { localStorage.setItem(`tree.${key}`, value); } catch { /* not available */ } }

// The pages gitreflector-tree writes have no server behind them: data comes from files, and diffs open in cgit.
const STATIC = document.documentElement.hasAttribute("data-static");
// There, the other pages are folders, so addresses work the same on any host, at any path.
const BASE = STATIC ? document.documentElement.dataset.base : "/";
// The tree view, the timeline and contributors are separate sites on the server
const LIST_URL = STATIC ? "/tree/" : "/", TREE_URL = STATIC ? "/tree/graph/" : "/tree",
  PEOPLE_URL = STATIC ? "/contributors/" : "/contributors", TIME_URL = STATIC ? "/timeline/" : "/timeline";
// The parts turned off in config.env (tree, timeline, contributors): pages don't link to them.
const OFF = (document.documentElement.dataset.off || "").split(" ");
// A commit's diff opens in this server's cgit (CGIT_URL in config.env), which keeps working
// after GitHub takes a repo down. With several domains it is a list, one address for each:
// the one on this domain's git. subdomain, or else the first.
const CGITS = (document.documentElement.dataset.cgit || "/repos/").split(" ");
const CGIT = CGITS.find((u) => u.includes(`//git.${location.hostname}/`)) || CGITS[0];
const COMMIT_LINK = STATIC ? "Mirror" : "GitHub";
const commitUrl = (repo, h) => STATIC ? `${CGIT}${repo}/commit/?id=${h}` : `https://github.com/${repo}/commit/${h}`;

function el(tag, props = {}, ...kids) {
  const n = document.createElement(tag);
  for (const [k, v] of Object.entries(props)) {
    if (k === "on") for (const [ev, fn] of Object.entries(v)) n.addEventListener(ev, fn);
    else if (k in n) n[k] = v;
    else n.setAttribute(k, v);
  }
  n.append(...kids.filter((x) => x != null));
  return n;
}
function svg(tag, attrs) {
  const n = document.createElementNS("http://www.w3.org/2000/svg", tag);
  for (const [k, v] of Object.entries(attrs)) n.setAttribute(k, v);
  return n;
}
async function api(path, params = {}) {
  let data;
  if (STATIC) data = await staticApi(path, params);
  else {
    const res = await fetch(`/api/${path}?${new URLSearchParams(params)}`);
    data = await res.json();
    if (!res.ok) throw new Error(data.error || res.statusText);
  }
  if (path === "repos") {
    if (Array.isArray(data.sections) && data.sections.length)
      SECTIONS = Object.fromEntries(data.sections.map((s) => [s.key, { label: s.label, icon: s.icon || "", hint: s.label }]));
    for (const r of data.repos) { sectionOf.set(r.name, r.section); if (r.style != null) styleOf.set(r.name, r.style); }
    EVENTS = milestoneEvents(data.milestones);
    NEWS = newsEvents(data.news);
  }
  return data;
}
// Times are in UTC or the browser's own time zone: one setting for the whole site, chosen on the
// homepage ("Times in"), kept in this browser. The timeline can also pick any other zone (timeZone).
function timePref() { try { return localStorage.getItem("gitreflector.time") === "local" ? "local" : "utc"; } catch { return "utc"; } }
function setTimePref(v) { try { localStorage.setItem("gitreflector.time", v); } catch { /* not available */ } }
let timeZone = timePref() === "local" ? undefined : "UTC";
// Days between two moments by the calendar times are shown in, so "1d ago" always means yesterday's date.
// Comparing dates through UTC keeps daylight-saving days (23 or 25 hours long) from shifting the count.
function localDays(from, to) {
  const day = (d) => timeZone === "UTC" ? Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate()) / 86400000
    : Date.UTC(d.getFullYear(), d.getMonth(), d.getDate()) / 86400000;
  return day(to) - day(from);
}
function ago(sec, now = new Date()) {
  const then = new Date(sec * 1000), d = Math.max(0, (now - then) / 1000);
  if (d < 60) return "now";
  if (d < 3600) return `${Math.floor(d / 60)}m ago`;
  // Under a day old, hours say more than "yesterday" would.
  if (d < 86400) return `${Math.floor(d / 3600)}h ago`;
  const days = Math.max(1, localDays(then, now));
  if (days >= 365) return `${Math.floor(days / 365)}y ago`;
  if (days >= 30) return `${Math.floor(days / 30)}mo ago`;
  return `${days}d ago`;
}
const when = (sec) => new Date(sec * 1000).toLocaleString(undefined, { year: "numeric", month: "numeric", day: "numeric",
  hour: "numeric", minute: "2-digit", second: "2-digit", timeZoneName: "short", timeZone });
// "Last updated 3h ago" on pages with an #updated element: when the hourly build last found
// something new. Checked again every minute while the page is open, so it never goes stale.
let updatedAt = 0, updatedTimer = 0;
// A spinner beside a status line while it says it is loading ("Loading…", "Loading 500 of
// 2,000 commits", "Counting…"), however the page got there. The pages start out saying so.
for (const id of ["status", "log-count"]) {
  const box = document.getElementById(id);
  if (!box) continue;
  const spin = () => box.classList.toggle("busy", /^(Loading|Counting)\b/.test(box.textContent));
  new MutationObserver(spin).observe(box, { childList: true, characterData: true, subtree: true });
  spin();
}
// A status line with a bar under it. Returns show(text, part): part is 0 to 1, and without one
// the bar only shows that something is happening. Plain text put in the line later takes the bar away.
function loadingBar(box, label) {
  const line = el("span"), bar = el("progress", { max: 1, "aria-label": label });
  return (text, part) => {
    line.textContent = text;
    if (part === undefined) bar.removeAttribute("value"); else bar.value = Math.min(1, part);
    if (bar.parentNode !== box) box.replaceChildren(line, bar);
  };
}
// On the published site, nearly all of the wait is downloading the data files. Calls
// show(text, part) as the named ones arrive; together they fill the bar up to share.
function followDownload(show, files, share = 1) {
  if (!STATIC) return;
  const arrived = {}, sum = (o) => files.reduce((n, f) => n + (o[f] || 0), 0);
  staticApi.onProgress = (name, got, sizes) => {
    arrived[name] = got;
    const all = sizes ? sum(sizes) : 0;
    if (!all) return show(`Loading… ${(sum(arrived) / 1e6).toFixed(1)} MB`);
    const part = share * Math.min(1, sum(arrived) / all);
    show(`Loading… ${Math.floor(part * 100)}%`, part);
  };
}
// Nothing waits for the network once the files are here, so long work calls this now and then
// to let the browser draw.
const breathe = () => new Promise((done) => setTimeout(done));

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

// A link to a repo that gitreflector-admin trim retired (folded into another copy of it)
// opens the copy that was kept instead: the build lists them in data/moved.json.
async function followMoved() {
  const params = new URLSearchParams(location.search);
  const repos = (params.get("repos") || "").split(",").filter(Boolean);
  if (!STATIC || !repos.length) return;
  try {
    const res = await fetch(`${BASE}data/moved.json`, { cache: "no-cache" });
    if (!res.ok) return;
    const moved = await res.json();
    if (!repos.some((r) => Object.hasOwn(moved, r))) return;
    params.set("repos", [...new Set(repos.map((r) => (Object.hasOwn(moved, r) ? moved[r] : r)))].join(","));
    const project = params.get("project") || "";
    if (Object.hasOwn(moved, project)) params.set("project", moved[project]);
    location.replace(`${location.pathname}?${params}${location.hash}`);
  } catch { /* no list: the link opens as it is */ }
}
followMoved();
function showUpdated(sec) {
  const box = document.getElementById("updated");
  if (!box) return;
  if (sec) updatedAt = sec;
  const draw = () => {
    box.textContent = updatedAt ? `Last updated ${ago(updatedAt)}` : "";
    box.title = updatedAt ? when(updatedAt) : "";
  };
  draw();
  if (!updatedTimer) updatedTimer = setInterval(async () => {
    try { const s = await api("state"); if (s.checked) updatedAt = s.checked; } catch { /* keep the last one */ }
    draw();
  }, 60000);
}
// --- Project styles --------------------------------------------------------

// Every project has a slot, assigned once by the backup so a project never changes its looks. The slot
// picks a colour (8, in style.css), a line pattern for the icon by its name (8) and a marker shape of
// its own (304: 16 outlines in 19 fillings), so no two projects share a marker. Lines in the graphs are plain.
const styleOf = new Map(); // filled in whenever the project list is loaded
function styleKey(name) {
  let slot = styleOf.get(name);
  if (slot == null) { slot = 0; for (const c of name) slot = (slot * 31 + c.charCodeAt(0)) >>> 0; }
  return `p${slot % 8}.${Math.floor(slot / 8) % 8}.${slot % SHAPES}`;
}
const isProject = (key) => key[0] === "p"; // otherwise a plain colour
const textureOf = (key) => (isProject(key) ? Number(key.split(".")[1]) : 0);
const shapeOf = (key) => (isProject(key) ? Number(key.split(".")[2] ?? 0) : 0);
const inkCss = (key) => (isProject(key) ? `var(--${key.split(".")[0]})` : key);
// Line patterns for the icons, drawn as one or two strokes.
const TEXTURES = [
  [{ w: 2 }], // solid
  [{ w: 1.2 }, { w: 7, dash: [1.5, 5.5] }], // slashes across a thin line
  [{ w: 2.4, dash: [9, 5] }], // dashes
  [{ w: 5 }, { w: 2.2, hollow: true }], // double line
  [{ w: 2.8, dash: [0.1, 6.9], round: true }], // dots
  [{ w: 1 }, { w: 6, dash: [0.1, 13.9], round: true }], // beads on a thin line
  [{ w: 2.2, dash: [14, 5, 4, 5] }], // dash-dot
  [{ w: 4.6 }], // thick
];
// Marker outlines, each a path for a centre and a size. Ordered so that outlines i and i + 8, which
// share a colour among the first 16 slots, look nothing alike.
const poly = (pts) => (x, y, r) => pts.map(([a, b], i) => `${i ? "L" : "M"}${(x + a * r).toFixed(2)} ${(y + b * r).toFixed(2)}`).join("") + "Z";
const ngon = (n, turn = 0, size = 1) => poly([...Array(n)].map((_, i) => {
  const a = (i / n + turn) * 2 * Math.PI; return [size * Math.sin(a), -size * Math.cos(a)]; }));
const star = (n, outer, inner) => poly([...Array(2 * n)].map((_, i) => {
  const a = (i / (2 * n)) * 2 * Math.PI, q = i % 2 ? inner : outer; return [q * Math.sin(a), -q * Math.cos(a)]; }));
const cross = (w, l) => poly([[-w, -l], [w, -l], [w, -w], [l, -w], [l, w], [w, w], [w, l], [-w, l], [-w, w], [-l, w], [-l, -w], [-w, -w]]);
const turned = (pts) => pts.map(([a, b]) => [(a - b) * Math.SQRT1_2, (a + b) * Math.SQRT1_2]);
const OUTLINES = [
  (x, y, r) => `M${x - r} ${y}a${r} ${r} 0 1 0 ${2 * r} 0a${r} ${r} 0 1 0 ${-2 * r} 0Z`, // circle
  poly([[-0.9, -0.9], [0.9, -0.9], [0.9, 0.9], [-0.9, 0.9]]), // square
  poly([[0, -1.25], [1.15, 0.8], [-1.15, 0.8]]), // triangle up
  poly([[0, -1.3], [1.15, 0], [0, 1.3], [-1.15, 0]]), // diamond
  star(5, 1.35, 0.58), // star
  cross(0.4, 1.15), // plus
  ngon(6, 1 / 12, 1.08), // hexagon
  poly([[0, 1.25], [1.15, -0.8], [-1.15, -0.8]]), // triangle down
  poly(turned([[-0.4, -1.2], [0.4, -1.2], [0.4, -0.4], [1.2, -0.4], [1.2, 0.4], [0.4, 0.4], [0.4, 1.2], [-0.4, 1.2], [-0.4, 0.4], [-1.2, 0.4], [-1.2, -0.4], [-0.4, -0.4]])), // cross
  (x, y, r) => `M${x - 0.6 * r} ${y - 0.7 * r}H${x + 0.6 * r}a${0.7 * r} ${0.7 * r} 0 0 1 0 ${1.4 * r}H${x - 0.6 * r}a${0.7 * r} ${0.7 * r} 0 0 1 0 ${-1.4 * r}Z`, // capsule
  star(4, 1.4, 0.5), // four-pointed star
  ngon(5, 0, 1.12), // pentagon
  poly([[1.3, 0], [-0.8, 1.15], [-0.8, -1.15]]), // triangle right
  poly([[-1, -1.05], [1, -1.05], [0.22, 0], [1, 1.05], [-1, 1.05], [-0.22, 0]]), // hourglass
  star(6, 1.3, 0.68), // six-pointed star
  poly([[-1.3, 0], [0.8, 1.15], [0.8, -1.15]]), // triangle left
];
// Fillings, as layers: ink or the background, filled or stroked, at a share of the size.
const FILLS = [
  [{ fill: "ink" }], // solid
  [{ fill: "bg", line: "ink", at: 0.86 }], // outline
  [{ fill: "bg", line: "ink", at: 0.86 }, { fill: "ink", at: 0.34, round: true }], // outline with a dot
  [{ fill: "ink" }, { fill: "bg", at: 0.36, round: true }], // solid with a hole
  [{ fill: "bg", line: "ink", at: 0.86 }, { fill: "ink", at: 0.42 }], // outline round a small copy
  [{ fill: "ink" }, { line: "bg", at: 0.5 }], // solid with an inner outline
  // Added later, so the first six keep the looks projects already had.
  [{ fill: "bg", line: "ink", at: 0.86 }, { line: "ink", at: 0.48 }], // outline round a small outline
  [{ fill: "ink" }, { fill: "bg", at: 0.45 }], // solid with a hole of its own shape
  ...["left", "top", "right", "bottom"].map((half) => // half filled
    [{ fill: "bg", at: 0.86 }, { fill: "ink", at: 0.86, clip: half }, { line: "ink", at: 0.86 }]),
  [{ fill: "bg", line: "ink", at: 0.86 }, { fill: "ink", bar: "h", clip: "shape", clipAt: 0.86 }], // outline with a bar across
  [{ fill: "bg", line: "ink", at: 0.86 }, { fill: "ink", bar: "v", clip: "shape", clipAt: 0.86 }], // outline with a bar down
  [{ fill: "ink" }, { fill: "bg", bar: "h", clip: "shape" }], // solid cut across
  [{ fill: "ink" }, { fill: "bg", bar: "v", clip: "shape" }], // solid cut down
  [{ fill: "bg", line: "ink", at: 0.86 }, { line: "ink", at: 0.4, round: true }], // outline round a ring
  [{ fill: "ink" }, { fill: "bg", bar: "h", clip: "shape" }, { fill: "bg", bar: "v", clip: "shape" }], // solid cut into quarters
  [{ fill: "bg", line: "ink", at: 0.86 }, { fill: "ink", bar: "h", clip: "shape", clipAt: 0.86 }, { fill: "ink", bar: "v", clip: "shape", clipAt: 0.86 }], // outline with a cross
];
const SHAPES = OUTLINES.length * FILLS.length;
// The layers of one marker: { d, fill, line, w, clip } with fill and line "ink", "bg" or undefined,
// and clip a path that the layer is cut to, if any.
const box = (x0, y0, x1, y1) => `M${x0} ${y0}H${x1}V${y1}H${x0}Z`;
function markerShapes(shape, x, y, r) {
  const outline = OUTLINES[shape % OUTLINES.length], w = Math.max(1.2, r * 0.3), R = 2 * r, t = 0.2 * r;
  const halves = { left: box(x - R, y - R, x, y + R), top: box(x - R, y - R, x + R, y), right: box(x, y - R, x + R, y + R), bottom: box(x - R, y, x + R, y + R) };
  return FILLS[Math.floor(shape / OUTLINES.length) % FILLS.length].map((l) => ({
    d: l.bar === "h" ? box(x - R, y - t, x + R, y + t) : l.bar === "v" ? box(x - t, y - R, x + t, y + R) : (l.round ? OUTLINES[0] : outline)(x, y, r * (l.at || 1)),
    clip: l.clip === "shape" ? outline(x, y, r * (l.clipAt || 1)) : halves[l.clip] || null, fill: l.fill, line: l.line, w }));
}
// SVG: a line in a graph. A replaced history's link is a grey dash.
function lineSvg(d, key, link) {
  return link ? svg("path", { d, stroke: "var(--dim)", "stroke-width": 1.8, fill: "none", "stroke-dasharray": "4 3" })
    : svg("path", { d, stroke: inkCss(key), "stroke-width": 2, fill: "none" });
}
// The textured line of a project's icon.
function textureSvg(d, key) {
  return TEXTURES[textureOf(key)].map((l) => svg("path", { d, fill: "none", stroke: l.hollow ? "var(--bg)" : inkCss(key), "stroke-width": l.w,
    ...(l.dash ? { "stroke-dasharray": l.dash.join(" ") } : {}), ...(l.round ? { "stroke-linecap": "round" } : {}) }));
}
let clipCount = 0;
function markerSvg(key, x, y, r) {
  const paint = (p) => (p === "ink" ? inkCss(key) : p === "bg" ? "var(--bg)" : "none");
  return markerShapes(shapeOf(key), x, y, r).flatMap((m) => {
    const path = svg("path", { d: m.d, fill: paint(m.fill), "stroke-linejoin": "round", ...(m.line ? { stroke: paint(m.line), "stroke-width": m.w } : {}) });
    if (!m.clip) return [path];
    const id = `mk${++clipCount}`, clip = svg("clipPath", { id });
    clip.append(svg("path", { d: m.clip }));
    path.setAttribute("clip-path", `url(#${id})`);
    return [clip, path];
  });
}
// Canvas: the same. pen() reads the theme's colours once per drawing.
function pen(ctx) {
  const css = getComputedStyle(document.documentElement), v = (n) => css.getPropertyValue(n).trim(), inks = {};
  const ink = (key) => (isProject(key) ? inks[key[1]] ||= v(`--p${key[1]}`) : key), bg = v("--bg"), grey = v("--dim");
  return {
    ink,
    // Strokes the current path. scale thins lines when zoomed out.
    line(key, link, scale = 1, extra = 0) {
      ctx.strokeStyle = link ? grey : ink(key);
      ctx.lineWidth = Math.max(0.8, 2 * scale) + extra;
      ctx.setLineDash(link ? [7, 5] : []);
      ctx.stroke();
      ctx.setLineDash([]);
    },
    marker(key, x, y, r) {
      if (r < 2) { ctx.fillStyle = ink(key); ctx.beginPath(); ctx.arc(x, y, r, 0, 7); ctx.fill(); return; }
      const paint = (p) => (p === "ink" ? ink(key) : bg);
      ctx.lineJoin = "round";
      for (const m of markerShapes(shapeOf(key), x, y, r)) {
        const p = new Path2D(m.d);
        if (m.clip) { ctx.save(); ctx.clip(new Path2D(m.clip)); }
        if (m.fill) { ctx.fillStyle = paint(m.fill); ctx.fill(p); }
        if (m.line) { ctx.strokeStyle = paint(m.line); ctx.lineWidth = m.w; ctx.stroke(p); }
        if (m.clip) ctx.restore();
      }
      ctx.lineJoin = "miter";
    },
  };
}
// What kind of project a repo is: the categories in categories.txt, sent with the project list.
// This stands in until that list arrives, or when there is no categories.txt.
let SECTIONS = { other: { label: "Other", icon: "📦", hint: "Other" } };
const sectionOf = new Map(); // filled in whenever the project list is loaded
function kindIcon(name) {
  const s = SECTIONS[sectionOf.get(name)] || SECTIONS.other || { icon: "\u{1f4e6}", hint: "Other" };
  return el("span", { className: "kind", title: s.hint, role: "img", "aria-label": s.hint }, s.icon);
}
// A project's key (its line and marker, as in the graphs) and type, for putting before its name.
function dot(name) {
  const key = styleKey(name), d = svg("svg", { class: "dot", viewBox: "0 0 28 16", "aria-hidden": "true" });
  d.append(...textureSvg("M0 8H28", key), ...markerSvg(key, 14, 8, 5.6));
  const both = document.createDocumentFragment();
  both.append(d, kindIcon(name));
  return both;
}
const short = (repo) => repo.split("/")[1] || repo;
function chip(ref, withRepo) {
  const text = ref.k === "pull" ? `PR ${ref.n}` : ref.n;
  return el("span", { className: `chip ${ref.k}`, title: `${ref.k}: ${ref.r}/${ref.n}` },
    withRepo ? `${short(ref.r)}/${text}` : text);
}

// How a project compares with the others (worked out by the build, counting copied commits as the
// same commit): the same as another, a copy of a bigger one, or a fork sharing part of its history.
function dupText(d, full = false) {
  if (!d?.of?.length) return "";
  const names = d.of.map((r) => full ? r : short(r)), first = names[0], more = names.length > 1 ? ` and ${names.length - 1} more` : "";
  if (d.kind === "same") return `same as ${first}${more}`;
  if (d.kind === "copy") return `copy of ${first}${more}`;
  return `fork of ${first}${more} (${d.shared}% shared)`;
}
function dupTitle(d) {
  if (!d?.of?.length) return "";
  if (d.kind === "same") return `Its main branch ends at the same commit as ${d.of.join(", ")}: the same history.`;
  if (d.kind === "copy") return `Everything on its main branch is also in ${d.of.join(", ")}, which ${d.of.length > 1 ? "have" : "has"} more.`;
  return `${d.shared}% of the commits on its main branch are also in ${d.of.join(", ")}; each has work of its own.`;
}

// --- Events ----------------------------------------------------------------

// Milestones from milestones.txt, drawn as lines across the list and the trees. Filled in with the
// project list. "by" marks a time that is only an upper bound. Colours alternate between two.
let EVENTS = [];
function milestoneEvents(list) {
  return (list || []).map((m, i) => ({ id: `m${i}`, kind: `m${i % 2}`, name: m.name, t: m.t, by: !!m.by, source: m.note || m.name }));
}
// News from news.txt: good, bad or neutral, drawn like milestones (dashed, in the colour of its
// tone). A post with a link opens it when clicked.
let NEWS = [];
const TONES = { good: { mark: "▲", label: "Good news" }, bad: { mark: "▼", label: "Bad news" }, neutral: { mark: "●", label: "News" } };
function newsEvents(news) {
  return (news || []).map((n) => {
    const tone = TONES[n.tone] ? n.tone : "neutral";
    return { id: `news:${n.id}`, kind: `news-${tone}`, news: true, tone, t: n.t, by: !!n.by, dayOnly: !!n.day,
      url: /^https?:\/\//.test(n.url || "") ? n.url : "", note: n.note || "", title: n.title,
      name: `${TONES[tone].mark} ${n.title}`, source: [`${TONES[tone].label}: ${n.title}`, n.note, n.url].filter(Boolean).join("\n") };
  });
}
// The News switch hides news on every page at once: the choice is saved in tree.news.
function newsShown() { return recall("news", "1") !== "0"; }
function shownNews() { return newsShown() ? NEWS : []; }
// Sets up the News switch on the list and the full-page tree: hidden when there is no news.
function newsSwitch(changed) {
  const box = $("news");
  box.checked = newsShown();
  box.parentElement.hidden = !NEWS.length;
  box.onchange = () => { remember("news", box.checked ? "1" : "0"); changed(); };
}
// A menu for jumping to a milestone or a news post. Hidden news is left out.
function fillEventMenu(select) {
  const news = shownNews(), list = [...EVENTS, ...news].sort((a, b) => b.t - a.t);
  const label = !news.length ? "Milestones" : !EVENTS.length ? "News" : "Milestones and news";
  select.replaceChildren(el("option", { value: "" }, `${label} (${list.length})`),
    ...list.map((e) => el("option", { value: e.id }, `${e.name} · ${e.by ? "by " : ""}${
      new Date(e.t * 1000).toLocaleString(undefined, { day: "numeric", month: "short", year: "numeric", timeZone: e.dayOnly ? "UTC" : timeZone })}`)));
  select.hidden = !list.length;
  select.setAttribute("aria-label", `Jump to a ${label === "News" ? "news post" : label === "Milestones" ? "milestone" : "milestone or news post"}`);
}
// Repos that vanished from GitHub and DMCA notices naming them, as the server lists them.
const CAUSES = { 404: "404", dmca: "DMCA takedown", disabled: "disabled by GitHub" };
function deathEvents(deaths) {
  return (deaths || []).map((d) => ({ id: `${d.kind}:${d.repo}:${d.t}`, kind: d.kind, repo: d.repo, t: d.t, url: d.url || "", cause: d.cause || "",
    by: d.how === "by", about: d.how === "about", source: `${d.repo}: ${d.note}`,
    name: d.kind === "dmca" ? `${short(d.repo)} named in a DMCA notice` : `${short(d.repo)} died (${CAUSES[d.cause] || d.cause})` }));
}
// Everything to draw for the chosen projects (all of them if none), newest first. News only if shown.
function timeline(deaths, repos) {
  return [...EVENTS, ...shownNews(), ...deaths.filter((d) => !repos.length || repos.includes(d.repo))].sort((a, b) => b.t - a.t);
}
// The "Dead repos" menu: one entry per repo, plus any notices.
function fillDeadMenu(select, deaths) {
  const label = (d) => d.kind === "dmca" ? `${d.repo} (DMCA notice)` : d.repo;
  select.replaceChildren(el("option", { value: "" }, `Dead repos (${deaths.filter((d) => d.kind === "dead").length})`),
    ...deaths.map((d) => el("option", { value: d.id }, `${label(d)} · ${d.by ? "by " : d.about ? "about " : ""}${
      new Date(d.t * 1000).toLocaleString(undefined, { day: "numeric", month: "short", hour: "numeric", minute: "2-digit", timeZoneName: "short", timeZone })}`)));
  select.hidden = !deaths.length;
}
function eventText(e) {
  // A post with only a date shows the date alone, in UTC as published.
  const d = new Date(e.t * 1000).toLocaleString(undefined, e.dayOnly ? { day: "numeric", month: "short", year: "numeric", timeZone: "UTC" }
    : { day: "numeric", month: "short", year: "numeric", hour: "numeric", minute: "2-digit", timeZoneName: "short", timeZone });
  return `${e.name} · ${e.by ? "by " : e.about ? "about " : ""}${d} (${ago(e.t)})`;
}

// --- Searchable menus ------------------------------------------------------

// Gives a <select> that lists repos a search box. The select stays on the page and keeps its
// value, look and "change" event, so the pages use it as before. An invisible button over it
// opens our own list instead of the browser's.
// jump: the menu goes somewhere rather than holding a choice, so its first option is only its label.
function searchable(select, { jump = false, hint = "Search repos" } = {}) {
  const name = select.getAttribute("aria-label"), listId = `${select.id}-list`;
  const button = el("button", { type: "button", "aria-haspopup": "listbox", "aria-expanded": "false" });
  const box = el("input", { type: "search", placeholder: hint, autocomplete: "off", spellcheck: false, role: "combobox",
    "aria-label": hint, "aria-expanded": "true", "aria-autocomplete": "list", "aria-controls": listId });
  const list = el("div", { id: listId, role: "listbox", "aria-label": name });
  const none = el("p", { role: "status" });
  const panel = el("div", { className: "pick-panel", hidden: true }, box, list, none);
  const wrap = el("span", { className: "pick" });
  select.replaceWith(wrap);
  wrap.append(button, select);
  document.body.append(panel);
  select.tabIndex = -1;
  select.setAttribute("aria-hidden", "true");
  let at = -1;

  // The button follows the select: hidden, disabled, and read out with the current choice.
  const sync = () => {
    wrap.hidden = select.hidden;
    button.disabled = select.disabled;
    button.title = select.title;
    const now = select.selectedOptions[0]?.text;
    button.setAttribute("aria-label", jump || !now ? name : `${name}: ${now}`);
    if (!panel.hidden && (select.hidden || select.disabled)) close();
  };
  // Below the button, or above it when there is more room there; always inside the window.
  const place = () => {
    const r = button.getBoundingClientRect(), gap = 4, edge = 8;
    const below = innerHeight - r.bottom - gap - edge, above = r.top - gap - edge, up = below < 200 && above > below;
    panel.style.maxHeight = `${Math.min(420, Math.max(120, up ? above : below))}px`;
    panel.style.left = `${Math.max(edge, Math.min(r.left, innerWidth - panel.offsetWidth - edge))}px`;
    panel.style.top = up ? "auto" : `${r.bottom + gap}px`;
    panel.style.bottom = up ? `${innerHeight - r.top + gap}px` : "auto";
  };
  const mark = (i) => {
    list.children[at]?.classList.remove("at");
    at = i;
    const n = list.children[at];
    if (!n) { box.removeAttribute("aria-activedescendant"); return; }
    n.classList.add("at");
    n.scrollIntoView({ block: "nearest" });
    box.setAttribute("aria-activedescendant", n.id);
  };
  // Every word typed has to be somewhere in the option. "All projects" and the like show only before a search.
  const fill = () => {
    const words = box.value.toLowerCase().split(/\s+/).filter(Boolean);
    const found = [...select.options].filter((o) => words.length
      ? o.value && o.value !== "*" && words.every((w) => o.text.toLowerCase().includes(w)) : o.value || !jump);
    list.replaceChildren(...found.map((o, i) => el("div", { id: `${listId}-${i}`, role: "option", title: o.title || o.text,
      "aria-selected": String(!jump && o.selected), on: { click: () => choose(o.value) } }, o.text)));
    none.textContent = found.length ? "" : "No repos match";
    none.hidden = found.length > 0;
    list.scrollTop = 0;
    mark(found.length ? Math.max(0, words.length || jump ? 0 : found.findIndex((o) => o.selected)) : -1);
  };
  const outside = (e) => { if (!panel.contains(e.target) && !wrap.contains(e.target)) close(); };
  const open = () => {
    if (!panel.hidden) return;
    panel.hidden = false;
    button.setAttribute("aria-expanded", "true");
    box.value = "";
    place();
    fill();
    box.focus({ preventScroll: true });
    document.addEventListener("pointerdown", outside, true);
    addEventListener("resize", place);
  };
  const close = (refocus = false) => {
    if (panel.hidden) return;
    if (refocus) button.focus({ preventScroll: true });
    panel.hidden = true;
    button.setAttribute("aria-expanded", "false");
    document.removeEventListener("pointerdown", outside, true);
    removeEventListener("resize", place);
  };
  const choose = (value) => {
    close(true);
    if (select.value === value) return;
    select.value = value;
    select.dispatchEvent(new Event("change", { bubbles: true }));
  };

  button.addEventListener("click", () => { if (panel.hidden) open(); else close(true); });
  // The pages have shortcuts of their own (arrows, Space, Escape); keys pressed in here are not for them.
  button.addEventListener("keydown", (e) => {
    e.stopPropagation();
    if (e.key === "ArrowDown" || e.key === "ArrowUp") { e.preventDefault(); open(); }
  });
  panel.addEventListener("keydown", (e) => {
    e.stopPropagation();
    if (e.isComposing) return;
    const n = list.children.length, page = 10;
    const to = { ArrowDown: (at + 1) % n, ArrowUp: (at - 1 + n) % n, PageDown: Math.min(n - 1, at + page), PageUp: Math.max(0, at - page) }[e.key];
    if (to !== undefined) { e.preventDefault(); if (n) mark(to); }
    else if (e.key === "Enter") { e.preventDefault(); list.children[at]?.click(); }
    else if (e.key === "Escape") { e.preventDefault(); close(true); }
    else if (e.key === "Tab") close(true); // and Tab then moves on from the button
  });
  // Clicking the list keeps the cursor in the search box
  list.addEventListener("mousedown", (e) => e.preventDefault());
  box.addEventListener("input", fill);
  panel.addEventListener("focusout", (e) => { if (e.relatedTarget && !panel.contains(e.relatedTarget) && !wrap.contains(e.relatedTarget)) close(); });
  // Pages also set the value themselves, which fires no event
  const native = Object.getOwnPropertyDescriptor(HTMLSelectElement.prototype, "value");
  Object.defineProperty(select, "value", { get: () => native.get.call(select), set: (v) => { native.set.call(select, v); sync(); } });
  new MutationObserver(() => { sync(); if (!panel.hidden) fill(); })
    .observe(select, { childList: true, attributes: true, attributeFilter: ["hidden", "disabled", "title"] });
  sync();
}

// --- Tree layout -----------------------------------------------------------

// Places commits in lanes, newest first. Each lane holds the commit its line is heading towards.
const LANE_COLORS = ["#3b82f6", "#e0533d", "#22a06b", "#b061e8", "#d98a04", "#0fa3b1", "#e0559f", "#7a8a1f", "#6b7cff", "#b5651d"];
class LaneLayout {
  // byProject: a line takes its project's style, for when several projects are on screen.
  // links: a new history's first commit -> the last commit of the history it replaced. Drawn as a
  // dashed line, in a lane like any parent, though git itself records no connection.
  constructor(byProject, links = []) {
    this.byProject = byProject;
    this.lanes = [];
    this.colors = 0;
    this.links = new Map();
    for (const l of links) this.links.set(l.new, [...(this.links.get(l.new) || []), l.old]);
    this.waiting = new Set(links.map((l) => l.old));
  }
  open(oid, repo) {
    return { oid, color: this.byProject ? styleKey(repo) : LANE_COLORS[this.colors++ % LANE_COLORS.length] };
  }
  free() { const i = this.lanes.indexOf(null); return i < 0 ? this.lanes.length : i; }
  // Returns where commit c sits, the lanes before it, and the lines leaving it.
  next(c) {
    const lanes = this.lanes, before = lanes.slice();
    let col = lanes.findIndex((l) => l && l.oid === c.h);
    if (col < 0) { col = this.free(); lanes[col] = this.open(c.h, c.r); }
    const color = lanes[col].color, out = [];
    before.forEach((l, i) => { if (l && l.oid === c.h) lanes[i] = null; });
    lanes[col] = null;
    this.waiting.delete(c.h);
    // A replaced commit that is already above (an odd date) can't be reached going down.
    const joined = (this.links.get(c.h) || []).filter((o) => this.waiting.has(o));
    [...c.p, ...joined].forEach((p, n) => {
      const dashed = n >= c.p.length;
      let lane = lanes.findIndex((l) => l && l.oid === p);
      const fresh = lane < 0;
      if (fresh) {
        lane = n === 0 ? col : this.free();
        lanes[lane] = n === 0 ? { oid: p, color } : this.open(p, c.r);
        lanes[lane].dashed = dashed;
      }
      out.push({ lane, fresh, dashed, color: n === 0 ? color : lanes[lane].color });
    });
    while (lanes.length && lanes[lanes.length - 1] === null) lanes.pop();
    return { col, color, before, out, width: Math.max(before.length, lanes.length, col + 1) };
  }
}

// --- Title -----------------------------------------------------------------

// Clicking the title puts the page back to how it first opens: no filters, selection or
// remembered settings. Ctrl+click and the like still open a fresh copy in a new tab.
(() => {
  const title = document.querySelector("header h1");
  title.replaceChildren(el("a", { href: location.pathname, title: "Reset this page", on: { click: (e) => {
    if (e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return;
    e.preventDefault();
    try { for (const k of Object.keys(localStorage)) if (k.startsWith("tree.")) localStorage.removeItem(k); } catch { /* not available */ }
    // Browsers may refill fields and the scroll position on the way back in.
    for (const i of document.querySelectorAll("input")) { i.value = i.defaultValue; i.checked = i.defaultChecked; }
    history.scrollRestoration = "manual";
    location.assign(location.pathname);
  } } }, title.textContent));
})();
