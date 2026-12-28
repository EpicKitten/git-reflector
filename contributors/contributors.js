"use strict";
// Contributors ranked by lines added and removed. Helpers, and the data, are the
// tree view's: tree/common.js and tree/static.js.

const BULK = 10000;
const COLUMNS = [
  { id: "rank", label: "#" },
  { id: "name", label: "Contributor", sort: (a, b) => a.name.localeCompare(b.name) },
  { id: "total", label: "Added + removed", num: true },
  { id: "add", label: "Added", num: true },
  { id: "del", label: "Removed", num: true },
  { id: "net", label: "Net", num: true },
  { id: "commits", label: "Commits", num: true },
  { id: "biggest", label: "Largest commit", num: true },
  { id: "last", label: "Last commit", num: true },
];
const params = new URLSearchParams(location.search);
const opts = { project: (params.get("repos") || "").split(",")[0], mode: params.get("mode") === "all" ? "all" : "default",
  since: params.get("since") || "", bulk: params.get("bulk") === "1",
  bots: ["only", "0"].includes(params.get("bots")) ? params.get("bots") : "", sort: COLUMNS.some((c) => c.id === params.get("sort") && c.id !== "rank") ? params.get("sort") : "total" };
let data = null, ranked = [], gen = 0, icons = {};
const fmt = (n) => n.toLocaleString();

const showLoading = loadingBar($("status"), "Loading the contributors");
let downloading = false;
followDownload((text, part) => { downloading = true; showLoading(text, part); }, ["commits.json", "stats.json"]);

async function load() {
  const mine = ++gen;
  syncUrl();
  if (!downloading) showLoading("Counting…");   // else the first file is in, and the bar goes on from there
  try {
    const d = await api("stats", { repos: opts.project, mode: opts.mode });
    if (mine !== gen) return;
    downloading = false;
    data = d;
    rank();
  } catch (e) {
    if (mine !== gen) return;
    downloading = false;
    data = null;
    $("table").replaceChildren();
    $("summary").textContent = "";
    $("status").textContent = `Could not load: ${e.message}`;
  }
}
function rank() {
  if (!data) return;
  const from = EVENTS.find((e) => e.id === opts.since)?.t ?? -Infinity, people = new Map();
  let commits = 0, add = 0, del = 0, skipped = 0, skippedLines = 0;
  for (const [who, a, d, t, repo, merge] of data.commits) {
    // A merge's lines belong to the commits it merges, so counting it would count them twice.
    if (merge || t < from || (data.people[who].bot ? opts.bots === "0" : opts.bots === "only")) continue;
    if (opts.bulk && a + d > BULK) { skipped++; skippedLines += a + d; continue; }
    let p = people.get(who);
    if (!p) people.set(who, p = { name: data.people[who].name, bot: data.people[who].bot, add: 0, del: 0, commits: 0, biggest: 0, last: 0, repos: new Map() });
    p.add += a;
    p.del += d;
    p.commits++;
    p.biggest = Math.max(p.biggest, a + d);
    p.last = Math.max(p.last, t);
    p.repos.set(repo, (p.repos.get(repo) || 0) + a + d);
    commits++;
    add += a;
    del += d;
  }
  ranked = [...people.values()];
  for (const p of ranked) { p.total = p.add + p.del; p.net = p.add - p.del; }
  const col = COLUMNS.find((c) => c.id === opts.sort);
  ranked.sort(col.sort || ((a, b) => b[col.id] - a[col.id] || b.total - a.total || a.name.localeCompare(b.name)));
  ranked.forEach((p, i) => { p.rank = i + 1; });
  const bots = ranked.filter((p) => p.bot).length, noun = opts.bots === "only" ? "bot" : "contributor";
  $("status").textContent = `${fmt(ranked.length)} ${noun}${ranked.length === 1 ? "" : "s"}`
    + (bots && !opts.bots ? ` (${fmt(bots)} ${bots === 1 ? "bot" : "bots"})` : "");
  $("summary").textContent = `${fmt(commits)} commits, +${fmt(add)} −${fmt(del)} lines. Merges aren't counted, and a commit shared by several projects counts once.`
    + (skipped ? ` Skipped ${fmt(skipped)} commits over ${fmt(BULK)} lines (${fmt(skippedLines)} lines).` : "");
  draw();
}
function draw() {
  $("heads").replaceChildren(...COLUMNS.map((c) => el("th", { className: c.num ? "num" : "", scope: "col",
    "aria-sort": c.id === opts.sort ? (c.num ? "descending" : "ascending") : "none" },
    c.id === "rank" ? "#" : el("button", { type: "button", on: { click: () => { opts.sort = c.id; syncUrl(); rank(); } } },
      c.label + (c.id === opts.sort ? (c.num ? " ▼" : " ▲") : "")))));
  const text = $("filter").value.trim().toLowerCase(), top = Math.max(1, ...ranked.map((p) => p.total));
  const list = text ? ranked.filter((p) => p.name.toLowerCase().includes(text)) : ranked;
  $("table").replaceChildren(...list.map((p) => personRow(p, top)));
  if (!list.length) $("table").append(el("tr", {}, el("td", { colSpan: COLUMNS.length, className: "note" }, "No contributors match.")));
}
// A bot's profile picture, saved by the hourly build, or a robot when there is none.
function botIcon(name) {
  const src = Object.hasOwn(icons, name) ? icons[name] : "";
  return typeof src === "string" && src.startsWith("data:image/") ? el("img", { className: "bot-icon", src, alt: "" })
    : el("span", { className: "bot-icon", "aria-hidden": "true" }, "🤖");
}
function personRow(p, top) {
  const repos = [...p.repos].sort((a, b) => b[1] - a[1]).map(([i]) => data.repos[i]);
  const bar = el("div", { className: "bar", "aria-hidden": "true" });
  for (const [cls, n] of [["plus", p.add], ["minus", p.del]]) {
    const part = el("span", { className: cls });
    part.style.width = `${100 * n / top}%`;
    bar.append(part);
  }
  const search = new URLSearchParams({ q: p.name, mode: opts.mode, ...(opts.project ? { repos: opts.project } : {}) });
  const projects = el("div", { className: "projects", title: repos.join("\n") },
    ...repos.slice(0, 4).map((r) => el("span", {}, dot(r), short(r))), repos.length > 4 ? `+${repos.length - 4}` : null);
  return el("tr", {}, el("td", { className: "num rank" }, fmt(p.rank)),
    el("td", {}, p.bot ? botIcon(p.name) : null, OFF.includes("tree") ? p.name
      : el("a", { href: `${LIST_URL}?${search}`, title: "Search for this name on the list page" }, p.name), p.bot ? " (bot)" : null, projects),
    el("td", { className: "num" }, fmt(p.total), bar),
    el("td", { className: "num plus" }, `+${fmt(p.add)}`), el("td", { className: "num minus" }, `−${fmt(p.del)}`),
    el("td", { className: "num" }, `${p.net < 0 ? "−" : "+"}${fmt(Math.abs(p.net))}`),
    el("td", { className: "num" }, fmt(p.commits)),
    el("td", { className: "num", title: "Lines added + removed by their largest single commit" }, fmt(p.biggest),
      p.biggest > BULK ? el("small", {}, ` ${Math.round(100 * p.biggest / p.total)}% of total`) : null),
    el("td", { className: "num", title: when(p.last) }, ago(p.last)));
}
function syncUrl() {
  const q = Object.entries({ repos: opts.project, mode: opts.mode === "all" ? "all" : "", since: opts.since,
    bulk: opts.bulk ? "1" : "", bots: opts.bots, sort: opts.sort === "total" ? "" : opts.sort }).filter(([, v]) => v);
  history.replaceState(null, "", location.pathname + (q.length ? `?${new URLSearchParams(q)}` : ""));
  if ($("back")) $("back").href = `${LIST_URL}?${new URLSearchParams(q.filter(([k]) => k === "repos" || k === "mode"))}`;
  $("mode-default").setAttribute("aria-pressed", String(opts.mode === "default"));
  $("mode-all").setAttribute("aria-pressed", String(opts.mode === "all"));
}

for (const m of ["default", "all"]) $(`mode-${m}`).addEventListener("click", () => { opts.mode = m; load(); });
searchable($("project"));
$("project").addEventListener("change", (e) => { opts.project = e.target.value; load(); });
$("since").addEventListener("change", (e) => { opts.since = e.target.value; syncUrl(); rank(); });
$("bulk").addEventListener("change", (e) => { opts.bulk = e.target.checked; syncUrl(); rank(); });
$("bots").addEventListener("change", (e) => { opts.bots = e.target.value; syncUrl(); rank(); });
$("filter").addEventListener("input", () => { if (data) draw(); });

(async () => {
  try {
    const d = await api("repos"), known = d.repos.filter((r) => r.backed_up).map((r) => r.name);
    showUpdated(d.checked);
    if (!known.includes(opts.project)) opts.project = "";
    $("project").replaceChildren(el("option", { value: "" }, "All projects"), ...known.map((r) => el("option", { value: r }, r)));
    $("project").value = opts.project;
    // "Since <milestone>" for each milestone in milestones.txt
    $("since").append(...EVENTS.map((e) => el("option", { value: e.id }, `Since ${e.name}`)));
    if (!EVENTS.some((e) => e.id === opts.since)) opts.since = "";
    $("since").hidden = !EVENTS.length;
    $("since").value = opts.since;
    $("bulk").checked = opts.bulk;
    $("bots").value = opts.bots;
    $("bulk").parentElement.title = `Leaves out single commits that change more than ${fmt(BULK)} lines, such as imported code`;
    load();
    // The table doesn't wait for the icons, and works without them
    api("icons").then((d) => { icons = d || {}; if (data) draw(); }).catch(() => {});
  } catch (e) { $("status").textContent = `Could not load: ${e.message}`; }
})();
