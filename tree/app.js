"use strict";
// The list page. Shared helpers and the tree layout are in common.js.

const ROW = 28, STEP = 15, PAGE = 500;

const state = {
  repos: [], links: [], deaths: [], timeline: [], fp: "", selected: new Set(), mode: "default", archived: false, pulls: false,
  view: recall("view", "tree"), branch: "", q: "", items: [], total: 0, layout: null, graphWidth: 0, entries: [], entryOf: [], listRows: [], listPos: [], folded: 0, mounted: new Map(), events: 0, loading: false, done: false, pending: null, gen: 0, sel: -1,
};

// --- Sidebar ---------------------------------------------------------------

async function loadRepos() {
  const d = await api("repos");
  state.repos = d.repos;
  state.fp = d.fp;
  state.deaths = deathEvents(d.deaths);
  state.links = d.links || [];
  fillDeadMenu($("go-dead"), state.deaths);
  fillEventMenu($("go-event"));
  newsSwitch(() => { fillEventMenu($("go-event")); reload(); });
  for (const name of [...state.selected]) if (!d.repos.some((r) => r.name === name && r.backed_up)) state.selected.delete(name);
  $("archived-wrap").hidden = STATIC && !d.repos.some((r) => r.archived);
  $("pulls-wrap").hidden = !d.repos.some((r) => r.pulls);
  showChecked(d.checked);
  const refs = [];
  for (const r of d.repos) for (const b of r.branches) refs.push(el("option", { value: `${r.name}/${b.name}` }));
  $("ref-list").replaceChildren(...refs);
  drawRepos();
}
function showChecked(sec) {
  $("status").textContent = sec ? `Last backup ${ago(sec)}` : "";
  $("status").title = sec ? when(sec) : "";
}
function drawRepos() {
  const filter = $("repo-filter").value.trim().toLowerCase();
  const out = [el("button", { className: "repo", type: "button", "aria-pressed": String(!state.selected.size),
    on: { click: () => { state.selected.clear(); state.branch = ""; changed(); } } },
    el("span", { className: "n" }, "All activity"))];
  for (const [key, { label, icon }] of Object.entries(SECTIONS)) {
    const list = state.repos.filter((r) => (r.section in SECTIONS ? r.section : "other") === key && r.name.toLowerCase().includes(filter))
      .sort((a, b) => b.latest - a.latest || a.name.localeCompare(b.name));
    if (!list.length) continue;
    out.push(el("h2", {}, `${icon} ${label}`));
    for (const r of list) out.push(repoButton(r));
  }
  $("repos").replaceChildren(...out);
}
// GitHub's DMCA log for the month of a unix time.
const logMonth = (t) => { const d = new Date(t * 1000); return `https://github.com/github/dmca/tree/master/${d.getUTCFullYear()}/${String(d.getUTCMonth() + 1).padStart(2, "0")}`; };
function repoButton(r) {
  const offline = r.status === "unavailable", problem = r.status === "error";
  const right = el("span", { className: "w" });
  if (r.backed_up) right.append(ago(r.latest), el("br"), `${r.branches.length} br`);
  const owner = el("small", {}, r.name.split("/")[0]);
  if (offline || problem) owner.append(" ", el("span", { className: "off" },
    problem ? "last backup failed" : r.backed_up ? "offline, backup kept" : "offline, no backup"));
  if (r.dup) owner.append(el("span", { className: `dup ${r.dup.kind}`, title: dupTitle(r.dup) }, dupText(r.dup)));
  const notices = state.deaths.filter((d) => d.kind === "dmca" && d.repo === r.name && d.url.startsWith("https://github.com/github/dmca/"));
  const takedown = !notices.length && state.deaths.find((d) => d.kind === "dead" && d.repo === r.name && (d.cause === "dmca" || d.cause === "disabled"));
  const button = el("button", { className: "repo", type: "button", disabled: !r.backed_up, "aria-describedby": r.dup ? "repo-card repo-dup" : "repo-card",
    "aria-pressed": String(state.selected.has(r.name)), on: { click: (e) => pick(r.name, e.ctrlKey || e.metaKey) } },
    dot(r.name), el("span", { className: "n" }, short(r.name), owner), right);
  // Beside the button, not inside it, so it works even when the project cannot be opened.
  const mirror = el("a", { className: "mirror", href: `${CGIT}${r.name}/`, title: `${r.name} in the repository browser, to read the code or clone it`,
    "aria-label": `${r.name} in the repository browser` }, "Code");
  const item = el("div", { className: "repo-item", on: { mouseenter: () => cardSoon(r.name, item), mouseleave: cardLater } }, button, mirror, ...notices.map((d) => el("a", { className: "dmca", href: d.url, target: "_blank",
    rel: "noopener noreferrer", title: `DMCA notice naming ${r.name}, published ${when(d.t)}. Opens GitHub's DMCA log.`,
    "aria-label": `DMCA notice naming ${r.name}` }, "DMCA")), takedown ? el("a", { className: "dmca maybe", href: logMonth(takedown.t), target: "_blank",
    rel: "noopener noreferrer", title: `GitHub took ${r.name} down (${takedown.cause === "dmca" ? "DMCA" : "disabled"}), but no notice names it yet. Opens that month of GitHub's DMCA log.`,
    "aria-label": `GitHub's DMCA log for the month ${r.name} was taken down` }, "404") : null);
  button.addEventListener("focus", () => cardSoon(r.name, item, 0));
  button.addEventListener("blur", cardLater);
  return item;
}

// --- Project card ----------------------------------------------------------

// Shown when hovering a project in the list: owner, GitHub link, description, first and last commit.
const abouts = new Map();
let cardTimer = 0, cardFor = "";
function cardSoon(name, item, wait = 350) {
  clearTimeout(cardTimer);
  cardTimer = setTimeout(() => showCard(name, item), $("repo-card").hidden ? wait : 60);
}
function cardLater() {
  clearTimeout(cardTimer);
  cardTimer = setTimeout(hideCard, 200);
}
function hideCard() { $("repo-card").hidden = $("repo-dup").hidden = true; cardFor = ""; }
// Under the card: how the project compares with others (the blue line in the list), in full,
// with a link to each of them.
function dupPanel(name) {
  const d = state.repos.find((r) => r.name === name)?.dup, box = $("repo-dup");
  if (!d?.of?.length) { box.hidden = true; return; }
  box.className = d.kind;
  box.replaceChildren(el("strong", {}, dupText(d, true)), el("p", {}, dupTitle(d)),
    el("ul", {}, ...d.of.map((r) => el("li", {}, dot(r), el("a", { href: `${LIST_URL}?${new URLSearchParams({ repos: r })}`, title: `Show ${r}` }, r)))));
  box.hidden = false;
}
async function showCard(name, item) {
  const card = $("repo-card");
  cardFor = name;
  if (!abouts.has(name)) abouts.set(name, api("about", { repo: name }).catch((e) => { abouts.delete(name); return { error: e.message }; }));
  const a = await abouts.get(name);
  if (cardFor !== name) return;
  const commit = (label, c) => c ? el("div", { className: "commit" }, el("span", { className: "k" }, label),
    el("a", { href: `${LIST_URL}?${new URLSearchParams({ repos: name, commit: c.h })}`, title: "Show this commit" }, c.s || "(no message)"),
    el("span", { className: "when", title: when(c.t) }, `${new Date(c.t * 1000).toLocaleDateString(undefined, { day: "numeric", month: "short", year: "numeric", timeZone })} · ${ago(c.t)}`)) : null;
  card.replaceChildren(...(a.error ? [el("p", { className: "note" }, `Could not load: ${a.error}`)] : [
    el("div", { className: "head" }, dot(name), el("strong", {}, short(name))),
    el("div", { className: "owner" }, "by ", el("a", { href: `https://github.com/${a.owner}`, target: "_blank", rel: "noopener noreferrer" }, a.owner)),
    a.description ? el("p", { className: "desc", title: a.source ? `Description from ${a.source}` : "" }, a.description) : el("p", { className: "desc none" }, "No description."),
    commit("First", a.first), commit("Last", a.last),
    el("div", { className: "foot" }, el("a", { href: a.url, target: "_blank", rel: "noopener noreferrer" }, "Open the original ↗"),
      a.status === "unavailable" ? el("span", { className: "off" }, " · gone from its git host, backup kept") : null,
      a.branch ? el("span", {}, ` · ${a.branch}${a.branches > 1 ? ` + ${a.branches - 1} more` : ""}`) : null),
    el("div", { className: "hint" }, "Ctrl+click to select several"),
  ]));
  card.hidden = false;
  dupPanel(name);
  // Beside the list, level with the project, kept on screen, with the duplicate panel under it.
  const dup = $("repo-dup"), box = item.getBoundingClientRect(), extra = dup.hidden ? 0 : dup.offsetHeight + 6, h = card.offsetHeight + extra;
  const top = Math.round(Math.max(8, Math.min(box.top - 6, innerHeight - h - 8)));
  card.style.left = dup.style.left = `${Math.round(box.right + 8)}px`;
  card.style.top = `${top}px`;
  dup.style.top = `${top + card.offsetHeight + 6}px`;
}
for (const id of ["repo-card", "repo-dup"]) {
  $(id).addEventListener("mouseenter", () => clearTimeout(cardTimer));
  $(id).addEventListener("mouseleave", cardLater);
}
$("repos").addEventListener("scroll", hideCard);
document.addEventListener("keydown", (e) => { if (e.key === "Escape") hideCard(); });
function pick(name, multi) {
  if (!multi) { const only = state.selected.size === 1 && state.selected.has(name); state.selected.clear(); if (!only) state.selected.add(name); }
  else if (!state.selected.delete(name)) state.selected.add(name);
  state.branch = "";
  changed();
}

// --- Commit list -----------------------------------------------------------

function changed() {
  drawRepos();
  const names = [...state.selected];
  $("log-title").textContent = names.length ? names.join(" + ") : "All activity";
  $("mode-default").setAttribute("aria-pressed", String(state.mode === "default"));
  $("mode-all").setAttribute("aria-pressed", String(state.mode === "all"));
  drawView();
  const one = names.length === 1 && state.repos.find((r) => r.name === names[0]);
  $("branch").hidden = !one;
  if (one) {
    $("branch").replaceChildren(
      el("option", { value: "" }, state.mode === "all" ? `All ${one.branches.length} branches` : "Main branch"),
      ...one.branches.map((b) => el("option", { value: b.name }, b.name)));
    $("branch").value = state.branch;
  }
  reload();
}
// Search results are not connected to each other, so they are always a list.
const treeShown = () => state.view === "tree" && !state.q;
function drawView() {
  $("view-list").setAttribute("aria-pressed", String(state.view !== "tree"));
  $("view-tree").setAttribute("aria-pressed", String(state.view === "tree"));
  $("graph-size").hidden = $("graph-scroll").hidden = !treeShown();
  const only = [...state.selected];
  if ($("contributors")) $("contributors").href = `${PEOPLE_URL}?${new URLSearchParams({ ...(only.length === 1 ? { repos: only[0] } : {}),
    ...(state.mode === "all" ? { mode: "all" } : {}) })}`;
  if ($("timeline")) $("timeline").href = `${TIME_URL}?${new URLSearchParams({ ...(only.length ? { repos: only.join(",") } : {}),
    ...(state.mode === "all" ? { mode: "all" } : {}) })}`;
  $("full-tree").href = `${TREE_URL}?${new URLSearchParams(Object.entries({ repos: [...state.selected].join(","),
    mode: state.mode === "all" ? "all" : "", branch: state.branch, archived: state.archived ? "1" : "",
    pulls: state.pulls ? "1" : "" }).filter(([, v]) => v))}`;
}
function setView(view) {
  if (view === state.view) return;
  // Both views share the same rows, so the place and the selected commit carry over. The list folds
  // copies away, so the row at the top is found again by what it is, not by where it was.
  const rows = $("rows"), top = Math.floor(rows.scrollTop / ROW), offset = rows.scrollTop - top * ROW;
  const entry = treeShown() ? top : state.listRows[top];
  state.view = view;
  remember("view", view);
  drawView();
  if (entry !== undefined) rows.scrollTop = nearestPos(entry) * ROW + offset;
  drawRows(true);
  revealLane();
  if (state.total) showCount();
}
function showCount() {
  const folded = treeShown() ? 0 : state.folded;
  const shown = state.total - folded;
  $("log-count").textContent = `${shown.toLocaleString()} commit${shown === 1 ? "" : "s"}`
    + (folded ? ` (${folded.toLocaleString()} ${folded === 1 ? "copy" : "copies"} in other repos folded in)` : "")
    + (state.q && state.view === "tree" ? " (search results have no tree lines)" : "");
  $("log-count").title = folded ? "The same change copied into other repos under another hash is shown once, marked with the other repos. Tree view shows every copy." : "";
}
// Rows on screen: every entry in Tree view; the list leaves out copies folded into another row.
const shownRows = () => treeShown() ? null : state.listRows;
function rowCount() { const r = shownRows(); return r ? r.length : state.entries.length; }
function entryAt(k) { const r = shownRows(); return state.entries[r ? r[k] : k]; }
// An entry's row on screen, or undefined if the list folds it away.
function posOf(entry) { return entry === undefined || treeShown() ? entry : state.listPos[entry]; }
// The row of an entry, or of the nearest shown one above it.
function nearestPos(entry) {
  if (treeShown()) return entry;
  let lo = 0, hi = state.listRows.length - 1, best = 0;
  while (lo <= hi) { const mid = (lo + hi) >> 1; if (state.listRows[mid] <= entry) { best = mid; lo = mid + 1; } else hi = mid - 1; }
  return best;
}
// Replaced histories only make sense where the archived one is on screen too.
function shownLinks() {
  return state.archived ? state.links.filter((l) => !state.selected.size || state.selected.has(l.repo)) : [];
}
const showLoading = loadingBar($("log-count"), "Loading commits");
followDownload(showLoading, ["commits.json"]);
function resetTree() {
  state.layout = new LaneLayout(state.selected.size !== 1, shownLinks());
  state.graphWidth = 0;
  Object.assign(state, { entries: [], entryOf: [], listRows: [], listPos: [], events: 0 });
  $("graph-scroll").scrollLeft = 0;
}
function setGraphSize(px) { $("log").style.setProperty("--col", `${px}px`); }
function reload() {
  state.gen++;
  drawView();
  state.timeline = timeline(state.deaths, [...state.selected]);
  Object.assign(state, { items: [], total: 0, done: false, loading: false, sel: -1 });
  resetTree();
  $("rows").replaceChildren($("rows-space"));
  $("rows").scrollTop = 0;
  drawRows(true);
  showLoading("Loading…");
  more();
}
// Loads the next page. Resolves to false if there was nothing to load or it failed.
function more() {
  if (state.loading) return state.pending;
  return state.pending = loadPage();
}
async function loadPage() {
  if (state.done) return false;
  state.loading = true;
  const gen = state.gen;
  try {
    const d = await api("log", { repos: [...state.selected].join(","), mode: state.mode, branch: state.branch,
      archived: state.archived ? 1 : 0, pulls: state.pulls ? 1 : 0, q: state.q, skip: state.items.length, limit: PAGE });
    if (gen !== state.gen) return false;
    if (d.fp !== state.fp) {
      // A backup finished while we were paging: the positions moved, so start over.
      await loadRepos();
      $("refresh").hidden = true;
      state.timeline = timeline(state.deaths, [...state.selected]);
      if (state.items.length) { state.loading = false; changed(); return false; }
    }
    state.total = d.total;
    state.folded = d.folded || 0;
    state.done = !d.items.length || state.items.length + d.items.length >= d.total;
    for (const c of d.items) place(c);
    // Events older than every commit go at the very end, once everything is loaded.
    if (state.items.length && state.items.length >= state.total) while (state.events < state.timeline.length) placeEvent();
    drawRows();
    showCount();
    if (!d.total) $("rows").append(el("div", { className: "note" }, "No commits match."));
    return d.items.length > 0;
  } catch (e) {
    if (gen === state.gen) { $("log-count").textContent = ""; $("rows").append(el("div", { className: "note" }, `Could not load commits: ${e.message}`)); }
    return false;
  } finally {
    if (gen === state.gen) { state.loading = false; fill(); }
  }
}
function fill() {
  const r = $("rows");
  if (state.items.length && r.scrollHeight - r.scrollTop - r.clientHeight < 800) more();
}
// Adds a commit to the rows, preceded by any event that happened just after it.
// Commits come newest first, so the first one older than an event marks its place.
function place(c) {
  while (state.events < state.timeline.length && c.t < state.timeline[state.events].t) placeEvent();
  const i = state.items.push(c) - 1;
  // Search results have no tree; otherwise both views are ready to switch between.
  const g = state.q ? null : state.layout.next(c);
  const entry = state.entryOf[i] = state.entries.push({ c, i, g }) - 1;
  if (!c.fold) state.listPos[entry] = state.listRows.push(entry) - 1;
  if (!g) return;
  // One shared width, so messages line up whatever each row's graph needs.
  const width = g.width * STEP + 12;
  if (width <= state.graphWidth) return;
  state.graphWidth = width;
  $("log").style.setProperty("--graph", `${width}px`);
  $("graph-scroll").firstElementChild.style.width = `${width}px`;
  $("graph-range").max = Math.max(240, Math.ceil(width / 10) * 10);
}
function placeEvent() {
  const entry = state.entries.push({ event: state.timeline[state.events++], lanes: state.layout.lanes.slice() }) - 1;
  state.listPos[entry] = state.listRows.push(entry) - 1;
}
// Only rows near the screen exist on the page, so a long history stays fast.
function drawRows(fresh = false) {
  const rows = $("rows"), space = $("rows-space"), n = rowCount();
  if (fresh) { state.mounted.clear(); space.replaceChildren(); }
  space.style.height = `${n * ROW}px`;
  const first = Math.max(0, Math.floor(rows.scrollTop / ROW) - 12);
  const last = Math.min(n - 1, Math.ceil((rows.scrollTop + rows.clientHeight) / ROW) + 12);
  for (const [k, node] of state.mounted) if (k < first || k > last) { node.remove(); state.mounted.delete(k); }
  const graph = treeShown();
  for (let k = first; k <= last; k++) {
    if (state.mounted.has(k)) continue;
    const e = entryAt(k), node = e.event ? eventRow(e, graph) : row(e, graph);
    node.style.top = `${k * ROW}px`;
    if (!e.event && e.i === state.sel) node.classList.add("sel");
    state.mounted.set(k, node);
    space.append(node);
  }
}
// A dead repo's line shows in All activity and in that project's own view.
function jumpToDead(id) {
  if (!state.timeline.some((e) => e.id === id)) { state.selected.clear(); state.branch = ""; changed(); }
  return jumpTo(id);
}
// Scrolls to an event's line, loading as much history as that takes.
async function jumpTo(id) {
  const gen = state.gen, buttons = [$("go-event"), $("go-dead")];
  for (const b of buttons) b.disabled = true;
  try {
    let at, drawn = performance.now();
    const find = () => { const k = state.entries.findIndex((e) => e.event?.id === id); return k < 0 ? -1 : posOf(k); };
    while ((at = find()) < 0) {
      showLoading(`Loading ${state.items.length.toLocaleString()} of ${state.total.toLocaleString()}…`,
        state.total ? state.items.length / state.total : undefined);
      if (performance.now() - drawn > 50) {
        await breathe();
        if (gen !== state.gen) return;
        drawn = performance.now();
      }
      const ok = await more();
      if (gen !== state.gen) return;
      if (!ok && state.entries.findIndex((e) => e.event?.id === id) < 0) return;
    }
    $("rows").scrollTop = (at + 0.5) * ROW - $("rows").clientHeight / 2;
    drawRows();
    const node = state.mounted.get(at);
    node?.classList.add("flash");
    setTimeout(() => node?.classList.remove("flash"), 1600);
  } finally {
    for (const b of buttons) b.disabled = false;
    if (gen === state.gen && (state.done || state.items.length)) showCount();
  }
}
function eventRow({ event: e, lanes }, graph) {
  // News with a link opens the article.
  const name = e.news && e.url ? el("a", { className: "event-name", href: e.url, target: "_blank", rel: "noopener noreferrer" }, eventText(e))
    : el("span", { className: "event-name" }, eventText(e));
  if (!graph) return el("div", { className: `row event ${e.kind}${e.news ? " news" : ""}`, title: e.source }, name);
  const s = svg("svg", { height: ROW, "aria-hidden": "true" }), group = svg("g", {});
  lanes.forEach((l, i) => {
    if (l) group.append(lineSvg(`M${i * STEP + 12} 0V${ROW}`, l.color, l.dashed));
  });
  s.append(group);
  return el("div", { className: `row event ${e.kind}${e.news ? " news" : ""}`, title: e.source }, s, name);
}
function row({ c, i, g }, graph) {
  const multi = state.selected.size !== 1;
  const refs = c.refs.filter((r) => (r.k !== "archived" || state.archived) && (r.k !== "pull" || state.pulls));
  const marks = shownLinks().flatMap((l) => l.new === c.h ? [["history replaced", `Start of a new history of ${l.branch}. The one it replaced is archived below.`]]
    : l.old === c.h ? [["replaced history ends", `Last archived commit of ${l.branch} before its history was replaced.`]] : []);
  const chips = refs.length || marks.length ? el("span", { className: "chips" }, ...marks.map(([t, title]) => el("span", { className: "chip replaced", title }, t)),
    ...refs.slice(0, 5).map((r) => chip(r, multi))) : null;
  const copies = c.also?.length ? el("span", { className: "chip copies",
    title: `The same change is also in ${c.also.join(", ")}, copied under another hash (same author, time and message)` },
    `also in ${c.also.length === 1 ? short(c.also[0]) : `${c.also.length} repos`}`) : null;
  return el("div", { className: "row", on: { click: () => select(i) } },
    graph && g ? drawGraph(c, g) : null,
    graph && !multi ? kindIcon(c.r) : el("span", { className: "proj", title: c.r }, dot(c.r), short(c.r)),
    chips, copies, el("span", { className: "s", title: c.s }, c.s || "(no message)"),
    el("span", { className: "a", title: c.a }, c.a), el("span", { className: "h" }, c.h.slice(0, 7)),
    el("span", { className: "t", title: when(c.t) }, ago(c.t)));
}

function drawGraph(c, g) {
  const paths = new Map();
  const x = (i) => i * STEP + 12, mid = ROW / 2;
  // Lines of one colour share a path element, which keeps long pages light.
  const line = (x1, y1, x2, y2, color, dashed) => paths.set(color + (dashed ? "|dash" : ""), (paths.get(color + (dashed ? "|dash" : "")) || "") + (x1 === x2 ? `M${x1} ${y1}V${y2}`
    : `M${x1} ${y1}C${x1} ${(y1 + y2) / 2} ${x2} ${(y1 + y2) / 2} ${x2} ${y2}`));
  g.before.forEach((l, i) => {
    if (!l) return;
    if (l.oid === c.h) line(x(i), 0, x(g.col), mid, l.color, l.dashed);
    else line(x(i), 0, x(i), ROW, l.color, l.dashed);
  });
  for (const o of g.out) line(x(g.col), mid, x(o.lane), ROW, o.color, o.dashed);
  const s = svg("svg", { height: ROW, "aria-hidden": "true" }), group = svg("g", {});
  for (const [key, d] of paths) {
    const [color, dash] = key.split("|");
    group.append(lineSvg(d, color, dash));
  }
  group.append(...markerSvg(g.color, x(g.col), mid, c.p.length > 1 ? 4.6 : 6.2));
  s.append(group);
  return s;
}

// --- Details ---------------------------------------------------------------

let detailGen = 0;
function openDetail(...nodes) {
  $("detail").hidden = false;
  $("detail-body").replaceChildren(...nodes.filter((n) => n != null));
  $("detail-body").scrollTop = 0;
}
function closeDetail() { detailGen++; $("detail").hidden = true; mark(-1); }
function mark(i) {
  state.mounted.get(posOf(state.entryOf[state.sel]))?.classList.remove("sel");
  state.sel = i;
  const at = posOf(state.entryOf[i]);
  if (at === undefined) return;
  const rows = $("rows"), y = at * ROW;
  if (y < rows.scrollTop) rows.scrollTop = y;
  else if (y + ROW > rows.scrollTop + rows.clientHeight) rows.scrollTop = y + ROW - rows.clientHeight;
  drawRows();
  state.mounted.get(at)?.classList.add("sel");
  revealLane();
}
// Scrolls the tree sideways so the selected commit's own lane is in view.
function revealLane() {
  const bar = $("graph-scroll"), g = state.entries[state.entryOf[state.sel]]?.g;
  if (!treeShown() || !g) return;
  const x = g.col * STEP + 12;
  if (x < bar.scrollLeft + 8 || x > bar.scrollLeft + bar.clientWidth - 8) bar.scrollLeft = x - bar.clientWidth / 2;
}
function select(i) {
  if (!state.items[i]) return;
  mark(i);
  showCommit(state.items[i].h, state.items[i].r);
}
async function showCommit(oid, repo) {
  const gen = ++detailGen;
  try {
    const c = await api("commit", { id: oid });
    if (gen !== detailGen) return;
    const [first, ...rest] = c.body.split("\n");
    const parents = el("p", { className: "kv" }, c.p.length ? "Parents: " : "First commit of its history");
    for (const p of c.p) parents.append(el("button", { className: "link", type: "button",
      on: { click: () => { const i = state.items.findIndex((x) => x.h === p); if (i >= 0) select(i); else { mark(-1); showCommit(p, repo); } } } }, p.slice(0, 10)), " ");
    for (const l of state.links) {
      if (l.new !== c.h && l.old !== c.h) continue;
      const other = l.new === c.h ? l.old : l.new;
      parents.append(el("br"), l.new === c.h ? "Replaced an older history, which ended at " : "This history was replaced by one starting at ",
        el("button", { className: "link", type: "button", on: { click: () => { const i = state.items.findIndex((x) => x.h === other); if (i >= 0) select(i); else { mark(-1); showCommit(other, l.repo); } } } }, other.slice(0, 10)));
    }
    const id = el("p", { className: "kv" }, el("code", {}, c.h));
    if (repo) id.append(" ", el("a", { href: commitUrl(repo, c.h), target: "_blank", rel: "noopener noreferrer" }, STATIC ? "See the diff on the mirror" : "on GitHub"));
    openDetail(el("h2", {}, first || "(no message)"),
      c.refs.length ? el("p", {}, ...c.refs.slice(0, 12).flatMap((r) => [chip(r, true), " "])) : null,
      rest.join("\n").trim() ? el("pre", { className: "body" }, rest.join("\n").trim()) : null,
      el("p", { className: "kv" }, `${c.an}, ${when(c.at)}${c.cn !== c.an ? ` (committed by ${c.cn})` : ""}`),
      id, parents, ...fileList(c, c.base, c.h, c.p.length > 1 ? " compared with the first parent" : ""));
  } catch (e) {
    if (gen === detailGen) openDetail(el("p", { className: "note" }, `Could not load this commit: ${e.message}`));
  }
}
function fileList(d, a, b, suffix) {
  const head = el("p", {}, `${d.count.toLocaleString()} files, `, el("span", { className: "plus" }, `+${d.add.toLocaleString()}`), " ",
    el("span", { className: "minus" }, `-${d.del.toLocaleString()}`), suffix);
  const out = [head, ...d.files.map((f) => fileBox(f, a, b))];
  if (d.count > d.files.length) out.push(el("p", { className: "note" }, `Showing the first ${d.files.length.toLocaleString()} files.`));
  return out;
}
function fileBox(f, a, b) {
  const box = el("div", { className: "file" });
  const counts = f.add === null ? "binary" : el("span", {}, el("span", { className: "plus" }, `+${f.add}`), " ", el("span", { className: "minus" }, `-${f.del}`));
  if (STATIC) { box.append(el("div", { className: "name" }, el("span", { className: "p" }, f.path), counts)); return box; }
  let body = null;
  const btn = el("button", { type: "button", "aria-expanded": "false", on: { click: async () => {
    if (body) { body.hidden = !body.hidden; btn.setAttribute("aria-expanded", String(!body.hidden)); return; }
    body = el("div", { className: "diff" }, el("div", { className: "meta busy" }, "Loading…"));
    box.append(body);
    btn.setAttribute("aria-expanded", "true");
    try {
      const d = await api("patch", { a, b, path: f.path });
      body.replaceChildren(...diffLines(d));
    } catch (e) { body.replaceChildren(el("div", { className: "meta" }, `Could not load: ${e.message}`)); }
  } } }, el("span", { className: "p" }, f.path), counts);
  box.append(btn);
  return box;
}
function diffLines(d) {
  const out = [];
  let inHunk = false;
  for (const l of d.patch.replace(/\n$/, "").split("\n")) {
    if (l.startsWith("@@")) inHunk = true;
    const cls = !inHunk ? "meta" : l.startsWith("@@") ? "hunk" : l[0] === "+" ? "add" : l[0] === "-" ? "del" : "";
    out.push(el("div", { className: cls }, l.length > 2000 ? `${l.slice(0, 2000)} … (line cut)` : l));
    if (out.length >= 6000) break;
  }
  if (d.truncated || out.length >= 6000) out.push(el("div", { className: "meta" }, "… diff cut here because it is very large"));
  return out;
}

// --- Compare ---------------------------------------------------------------

function showCompare() {
  detailGen++;
  mark(-1);
  const names = [...state.selected];
  const guess = (n) => { const r = state.repos.find((x) => x.name === n); return r && r.default ? `${n}/${r.default}` : ""; };
  const a = el("input", { id: "cmp-a", type: "text", value: guess(names[0]), placeholder: "owner/repo/branch or full commit id" });
  const b = el("input", { id: "cmp-b", type: "text", value: guess(names[1]), placeholder: "owner/repo/branch or full commit id" });
  a.setAttribute("list", "ref-list");
  b.setAttribute("list", "ref-list");
  const result = el("div");
  const run = async () => {
    const gen = ++detailGen;
    result.replaceChildren(el("p", { className: "note" }, "Comparing…"));
    try {
      const d = await api("compare", { a: a.value.trim(), b: b.value.trim() });
      if (gen !== detailGen) return;
      let text = d.base
        ? `Right has ${d.only_b.toLocaleString()} commits the left doesn't; left has ${d.only_a.toLocaleString()} the right doesn't.`
        : "These two share no history" + (d.noFiles ? "." : ", so this compares their current files only.");
      if (d.noFiles) text += " File differences are only available on the local page.";
      result.replaceChildren(el("p", {}, text), ...(d.noFiles ? [] : fileList(d, d.a, d.b, " going from left to right")));
    } catch (e) { if (gen === detailGen) result.replaceChildren(el("p", { className: "note" }, e.message)); }
  };
  for (const i of [a, b]) i.addEventListener("keydown", (e) => { if (e.key === "Enter") run(); });
  openDetail(el("h2", {}, "Compare two branches"),
    el("div", { className: "cmp" }, el("label", { htmlFor: "cmp-a" }, "Left"), a, el("label", { htmlFor: "cmp-b" }, "Right"), b),
    el("button", { type: "button", className: "accent", on: { click: run } }, "Compare"), result);
  if (a.value && b.value) run(); else (a.value ? b : a).focus();
}

// --- Wiring ----------------------------------------------------------------

let searchTimer;
$("search").addEventListener("input", () => { clearTimeout(searchTimer); searchTimer = setTimeout(() => { state.q = $("search").value.trim(); reload(); }, 250); });
$("repo-filter").addEventListener("input", drawRepos);
$("mode-default").addEventListener("click", () => { state.mode = "default"; state.branch = ""; changed(); });
$("mode-all").addEventListener("click", () => { state.mode = "all"; state.branch = ""; changed(); });
$("view-list").addEventListener("click", () => setView("list"));
$("view-tree").addEventListener("click", () => setView("tree"));
$("graph-range").addEventListener("input", (e) => { setGraphSize(e.target.value); remember("size", e.target.value); });
$("archived").addEventListener("change", (e) => { state.archived = e.target.checked; reload(); });
$("pulls").addEventListener("change", (e) => { state.pulls = e.target.checked; reload(); });
$("branch").addEventListener("change", (e) => { state.branch = e.target.value; reload(); });
$("compare-open").addEventListener("click", showCompare);
$("detail-close").addEventListener("click", closeDetail);
$("refresh").addEventListener("click", async () => {
  $("refresh").hidden = true;
  try { await loadRepos(); changed(); } catch { showCount(); $("refresh").hidden = false; }   // what was loaded still works
});
// Opening the details narrows the tree column, so check again whenever its size changes.
new ResizeObserver(revealLane).observe($("graph-scroll"));
$("rows").addEventListener("scroll", () => { drawRows(); fill(); });
searchable($("go-dead"), { jump: true, hint: "Search dead repos" });
$("go-dead").addEventListener("change", (e) => { const id = e.target.value; e.target.value = ""; if (id) jumpToDead(id); });
$("go-event").addEventListener("change", (e) => { const id = e.target.value; e.target.value = ""; if (id) jumpTo(id); });
$("graph-scroll").addEventListener("scroll", (e) => $("log").style.setProperty("--gx", `${e.target.scrollLeft}px`));
$("rows").addEventListener("wheel", (e) => {
  if (!e.target.closest(".row > svg") || !(e.shiftKey || Math.abs(e.deltaX) > Math.abs(e.deltaY))) return;
  e.preventDefault();
  $("graph-scroll").scrollLeft += e.deltaX || e.deltaY;
}, { passive: false });
// Drag the tree sideways; a drag must not also count as a click on the commit.
let drag = null, dragged = false;
$("rows").addEventListener("pointerdown", (e) => {
  dragged = false;
  if (e.button === 0 && e.target.closest(".row > svg")) drag = { x: e.clientX, left: $("graph-scroll").scrollLeft };
});
window.addEventListener("pointermove", (e) => {
  if (!drag) return;
  if (Math.abs(e.clientX - drag.x) > 4) dragged = true;
  if (dragged) $("graph-scroll").scrollLeft = drag.left - (e.clientX - drag.x);
});
for (const ev of ["pointerup", "pointercancel"]) window.addEventListener(ev, () => { drag = null; });
$("rows").addEventListener("click", (e) => { if (dragged) { e.stopPropagation(); dragged = false; } }, true);
new ResizeObserver(() => { drawRows(); fill(); }).observe($("rows"));
document.addEventListener("keydown", (e) => {
  const typing = /INPUT|SELECT|TEXTAREA/.test(document.activeElement.tagName);
  if (e.key === "/" && !typing) { e.preventDefault(); $("search").focus(); }
  else if (e.key === "Escape") { if (typing) document.activeElement.blur(); else closeDetail(); }
  else if (!typing && (e.key === "ArrowDown" || e.key === "ArrowUp")) {
    const step = e.key === "ArrowDown" ? 1 : -1;
    let next = state.sel + step;
    while (!treeShown() && state.items[next]?.fold) next += step;
    if (state.items[next]) { e.preventDefault(); select(next); }
  }
});
setInterval(async () => {
  try {
    const s = await api("state");
    showChecked(s.checked);
    $("refresh").hidden = s.fp === state.fp;
  } catch { $("status").textContent = "Server stopped"; }
}, 60000);

(async () => {
  const size = Number(recall("size", "240")) || 240;
  $("graph-range").max = Math.max(240, size);
  $("graph-range").value = size;
  setGraphSize(size);
  // Links from the full-page tree: /?repos=owner/name&mode=all&commit=<id>
  const link = new URLSearchParams(location.search);
  if (link.get("mode") === "all") state.mode = "all";
  state.archived = $("archived").checked = link.get("archived") === "1";
  state.pulls = $("pulls").checked = link.get("pulls") === "1";
  for (const r of (link.get("repos") || "").split(",")) if (r) state.selected.add(r);
  state.q = $("search").value = (link.get("q") || "").trim();
  if (link.get("commit")) showCommit(link.get("commit"), link.get("project") || "");
  showLoading("Loading…");
  try { await loadRepos(); changed(); } catch (e) { $("log-count").textContent = ""; $("rows").append(el("div", { className: "note" }, `Could not load: ${e.message}`)); }
})();
