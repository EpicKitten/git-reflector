"use strict";
// The full-page tree: one canvas that draws only what is on screen. Helpers are in common.js.

const ROW = 34, STEP = 24, LEFT = 110, TOP = 34, PAGE = 500;
const params = new URLSearchParams(location.search);
const opts = { repos: (params.get("repos") || "").split(",").filter(Boolean), mode: params.get("mode") === "all" ? "all" : "default",
  branch: params.get("branch") || "", archived: params.get("archived") === "1", pulls: params.get("pulls") === "1" };

let links = [], deaths = [], events = [], crossAll = null, crossMode = "", crossAt = new Map(), eventRows, items, cols, edges, chunks, openEdges, active, layout, rowOf, total, lanes, gen = 0;
let zoom = 1, hover = -1, pinned = -1, mouse = null, queued = false;
const scroll = $("scroll"), canvas = $("canvas"), ctx = canvas.getContext("2d"), bubble = $("bubble");

// --- Loading and layout ----------------------------------------------------

// Replaced histories only make sense where the archived one is on screen too.
function shownLinks() { return opts.archived ? links.filter((l) => !opts.repos.length || opts.repos.includes(l.repo)) : []; }
function reset() {
  gen++;
  events = timeline(deaths, opts.repos); eventRows = []; items = []; cols = []; edges = []; chunks = []; active = []; openEdges = new Set(); rowOf = new Map();
  layout = new LaneLayout(opts.repos.length !== 1, shownLinks());
  total = 0; lanes = 1; hover = pinned = -1;
  showBubble(-1);
  scroll.scrollTo(0, 0);
}
const showLoading = loadingBar($("status"), "Loading the tree");
// Downloading the commits is the first part of the bar, laying them out the rest. Once they
// are here (another project picked), the layout is all of it.
const DOWNLOAD = 0.8;
let layoutFrom = 0;
followDownload((text, part) => {
  if (part !== undefined) layoutFrom = DOWNLOAD;
  showLoading(text, part);
}, ["commits.json"], DOWNLOAD);

async function load() {
  reset();
  const mine = gen;
  let fp = null;
  if (!layoutFrom) showLoading("Loading…");   // else the download is in, and the bar goes on from there
  let drawn = performance.now();
  try {
    do {
      const d = await api("log", { repos: opts.repos.join(","), mode: opts.mode, branch: opts.branch,
        archived: opts.archived ? 1 : 0, pulls: opts.pulls ? 1 : 0, skip: items.length, limit: PAGE });
      if (mine !== gen) return;
      // A backup finished part-way through: positions moved, so start again.
      if (fp && d.fp !== fp) return load();
      fp = d.fp;
      total = d.total;
      for (const c of d.items) place(c);
      resize();
      if (items.length >= total) $("status").textContent = `${total.toLocaleString()} commits`;
      else showLoading(`Loading ${items.length.toLocaleString()} of ${total.toLocaleString()} commits`,
        layoutFrom + (1 - layoutFrom) * items.length / total);
      if (!d.items.length) break;
      if (performance.now() - drawn > 50) {
        await breathe();
        if (mine !== gen) return;
        drawn = performance.now();
      }
    } while (items.length < total);
    // Events older than every commit go below the last one.
    while (items.length && eventRows.length < events.length) eventRows.push(items.length);
    layoutFrom = 0;
    await loadCross();
    redraw();
  } catch (e) {
    if (mine !== gen) return;
    layoutFrom = 0;
    $("status").textContent = `Could not load: ${e.message}`;
  }
}
// Turns lane positions into edges: child (r1, c1) -> down lane -> parent (r2, c2).
function place(c) {
  const row = items.push(c) - 1, g = layout.next(c);
  // Newest first, so the first commit older than an event marks where its line goes.
  while (eventRows.length < events.length && c.t < events[eventRows.length].t) eventRows.push(row);
  rowOf.set(c.h, row);
  cols.push({ col: g.col, color: g.color });
  lanes = Math.max(lanes, g.width);
  g.before.forEach((l, i) => {
    if (!l || l.oid !== c.h) return;
    const e = edges[active[i]];
    e.r2 = row; e.c2 = g.col;
    openEdges.delete(active[i]);
    index(active[i], e);
  });
  for (const o of g.out) {
    const e = { r1: row, c1: g.col, lane: o.lane, r2: Infinity, c2: o.lane, color: o.color, join: !o.fresh, dashed: o.dashed };
    const id = edges.push(e) - 1;
    if (o.fresh) { active[o.lane] = id; openEdges.add(id); }
    else { e.r2 = row + 1; index(id, e); } // joins a line that is already there
  }
}
function index(id, e) {
  for (let k = e.r1 >> 6; k <= e.r2 >> 6; k++) (chunks[k] ||= []).push(id);
}

// --- Cross-project moments -------------------------------------------------

const CROSS = {
  start: { icon: "▶", color: "--x-start", label: "Starts" }, fork: { icon: "↗", color: "--x-fork", label: "Forks" },
  copy: { icon: "≡", color: "--x-fork", label: "Copies" }, merge: { icon: "↙", color: "--x-merge", label: "Merges" },
  end: { icon: "■", color: "--event-dead", label: "Ends" },
};
// Short names, unless two projects share one, then owner/name.
function nameOf(r) {
  const n = short(r);
  return (crossAll || []).some((e) => e.repo !== r && short(e.repo) === n) ? r : n;
}
const names = (list, max = 2) => list.slice(0, max).map(nameOf).join(", ") + (list.length > max ? ` +${list.length - max}` : "");
// One label per kind at a commit, naming every project it's about.
function crossText(kind, list) {
  const repos = [...new Set(list.map((e) => e.repo))], from = [...new Set(list.flatMap((e) => e.from))].filter((r) => !repos.includes(r));
  const who = names(repos, 3), src = names(from);
  if (kind === "start") return `${who} ${repos.length > 1 ? "start" : "starts"}`;
  if (kind === "end") return `${who}: last commit before ${repos.length > 1 ? "they" : "it"} died`;
  if (kind === "copy") return `all of ${who} is also in ${src}`;
  if (kind === "merge") return `${who} ${repos.length > 1 ? "merge" : "merges"} work from ${src || "elsewhere"}`;
  return from.length ? `${who} ${repos.length > 1 ? "part" : "parts"} from ${src}` : `${who} part ways`;
}
async function loadCross() {
  crossAt = new Map();
  $("go-cross").hidden = true;
  if (!$("cross").checked || !items.length) return;
  const mine = gen;
  try {
    if (crossMode !== opts.mode) { crossAll = (await api("cross", { mode: opts.mode })).events; crossMode = opts.mode; }
  } catch (e) { if (mine === gen) $("status").textContent += ` · cross-project: ${e.message}`; return; }
  if (mine !== gen) return;
  // In one project's view, only moments that involve it.
  const one = opts.repos.length ? new Set(opts.repos) : null;
  for (const e of crossAll) {
    const row = rowOf.get(e.h);
    if (row === undefined || one && !one.has(e.repo) && !e.from.some((r) => one.has(r))) continue;
    if (!crossAt.has(row)) crossAt.set(row, new Map());
    const kinds = crossAt.get(row);
    if (!kinds.has(e.kind)) kinds.set(e.kind, []);
    kinds.get(e.kind).push(e);
  }
  const rows = [...crossAt.keys()].sort((a, b) => a - b), count = (k) => [...crossAt.values()].filter((m) => m.has(k)).length;
  $("go-cross").replaceChildren(el("option", { value: "" }, `Cross-project (${rows.length})`),
    ...Object.entries(CROSS).filter(([k]) => count(k)).map(([k, c]) => el("optgroup", { label: `${c.label} (${count(k)})` },
      ...rows.filter((r) => crossAt.get(r).has(k)).map((r) => el("option", { value: String(r) },
        `${c.icon} ${crossText(k, crossAt.get(r).get(k))} · ${new Date(items[r].t * 1000).toLocaleDateString(undefined, { day: "numeric", month: "short", timeZone })}`)))));
  $("go-cross").hidden = !rows.length;
}

// --- Drawing ---------------------------------------------------------------

// Zoomed out past 15%, rows keep shrinking until the whole history fits the window, while
// columns stop at whatever still fills its width.
const MIN_ZOOM = 0.15;
const fitWide = () => Math.min(1, (scroll.clientWidth - LEFT - 60) / Math.max(1, lanes * STEP));
const zoomX = () => (zoom >= MIN_ZOOM ? zoom : Math.max(zoom, Math.min(MIN_ZOOM * 4, fitWide())));
const fitZoom = () => Math.min(1, (scroll.clientHeight - 2 * TOP) / Math.max(1, total * ROW));
let zx = 1; // zoomX(), worked out again on every resize: X() runs far too often to read layout
// While drawing, the scroll position is read once instead of on every call.
let held = null;
const X = (col) => LEFT + col * STEP * zx - (held ? held.left : scroll.scrollLeft);
const Y = (row) => TOP + row * ROW * zoom - (held ? held.top : scroll.scrollTop);
const radius = () => Math.max(zoom < MIN_ZOOM ? 1.6 : 2.2, 8.5 * Math.sqrt(zoom));

function resize() {
  const w = scroll.clientWidth, h = scroll.clientHeight, dpr = window.devicePixelRatio || 1;
  zx = zoomX();
  if (canvas.width !== Math.round(w * dpr) || canvas.height !== Math.round(h * dpr)) {
    canvas.width = Math.round(w * dpr);
    canvas.height = Math.round(h * dpr);
    canvas.style.width = `${w}px`;
    canvas.style.height = `${h}px`;
  }
  $("space").style.width = `${Math.max(w, LEFT + lanes * STEP * zx + 240)}px`;
  $("space").style.height = `${Math.max(h, 2 * TOP + total * ROW * zoom)}px`;
  $("zoom-value").textContent = zoom >= 0.1 ? `${Math.round(zoom * 100)}%` : `${Number((zoom * 100).toPrecision(2))}%`;
  const whole = items.length > 0 && Math.abs(zoom - fitZoom()) < 1e-9;
  $("zoom-all").setAttribute("aria-pressed", String(whole));
  $("zoom-all").textContent = whole ? "Back to 100%" : "Whole tree";
  redraw();
}
function redraw() {
  if (queued) return;
  queued = true;
  requestAnimationFrame(() => { queued = false; draw(); });
}
function visibleRows() {
  const h = ROW * zoom;
  return [Math.max(0, Math.floor((scroll.scrollTop - TOP) / h) - 1),
    Math.min(items.length - 1, Math.ceil((scroll.scrollTop + scroll.clientHeight - TOP) / h) + 1)];
}
function visibleEdges(first, last) {
  const ids = new Set();
  for (let k = first >> 6; k <= last >> 6; k++) for (const id of chunks[k] || []) ids.add(id);
  for (const id of openEdges) if (edges[id].r1 <= last) ids.add(id);
  return ids;
}
function trace(e, h) {
  const x1 = X(e.c1), y1 = Y(e.r1), xl = X(e.lane), top = y1 + h / 2;
  if (top > -60) {
    ctx.moveTo(x1, y1);
    if (x1 === xl) ctx.lineTo(xl, top);
    else ctx.bezierCurveTo(x1, y1 + h / 4, xl, y1 + h / 4, xl, top);
  }
  if (e.join) return;
  const end = e.r2 === Infinity ? items.length : e.r2, y2 = Y(end), x2 = X(e.c2);
  // Start near the screen, a whole number of dashes down, so dashes hold still on scrolling.
  ctx.moveTo(xl, Math.min(y2 - h / 2, top > -60 ? top : top + Math.floor((-60 - top) / 84) * 84));
  // Keep coordinates near the screen: edges can be thousands of rows long.
  ctx.lineTo(xl, Math.min(y2 - h / 2, scroll.clientHeight + 4 * h));
  if (y2 - h / 2 > scroll.clientHeight + 3 * h) return;
  if (x2 === xl) ctx.lineTo(xl, y2);
  else ctx.bezierCurveTo(xl, y2 - h / 4, x2, y2 - h / 4, x2, y2);
}
function draw() {
  held = { left: scroll.scrollLeft, top: scroll.scrollTop };
  try { drawAll(); } finally { held = null; }
}
function drawAll() {
  const css = getComputedStyle(document.documentElement), v = (n) => css.getPropertyValue(n).trim();
  const w = scroll.clientWidth, height = scroll.clientHeight, dpr = window.devicePixelRatio || 1, h = ROW * zoom;
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.clearRect(0, 0, w, height);
  if (!items.length) return;
  const [first, last] = visibleRows(), focus = pinned >= 0 ? pinned : hover;
  const byColor = new Map(), strong = [], p = pen(ctx), thin = Math.max(0.6, Math.min(1.2, Math.sqrt(zoom)));
  for (const id of visibleEdges(first, last)) {
    const e = edges[id], lo = Math.min(e.c1, e.lane, e.c2), hi = Math.max(e.c1, e.lane, e.c2);
    if (X(hi) < -STEP || X(lo) > w + STEP) continue;
    // Far out, a line under 2 pixels long is hidden by its dots anyway.
    if (h < 3 && ((e.r2 === Infinity ? items.length : e.r2) - e.r1) * h < 2 && e.r1 !== focus) continue;
    if (focus >= 0 && (e.r1 === focus || e.r2 === focus && !e.join)) strong.push(e);
    const key = e.color + (e.dashed ? "|dash" : "");
    if (!byColor.has(key)) byColor.set(key, []);
    byColor.get(key).push(e);
  }
  for (const [key, list] of byColor) {
    const [color, dash] = key.split("|");
    ctx.beginPath();
    for (const e of list) trace(e, h);
    p.line(color, dash, thin);
  }
  for (const e of strong) { ctx.beginPath(); trace(e, h); p.line(e.color, e.dashed, thin, 2.5); }

  const r = radius();
  // Rows thinner than a few pixels: one dot per column per pixel row, enough to see the shape.
  if (h < 3) {
    const seen = new Set(), byInk = new Map(), inkOf = new Map(), d = Math.max(1.5, Math.min(3, r));
    for (let i = first; i <= last; i++) {
      const x = Math.round(X(cols[i].col)), y = Math.round(Y(i));
      if (x < -r || x > w + r || seen.has(x * 100000 + y)) continue;
      seen.add(x * 100000 + y);
      let ink = inkOf.get(cols[i].color);
      if (ink === undefined) inkOf.set(cols[i].color, ink = p.ink(cols[i].color));
      if (!byInk.has(ink)) byInk.set(ink, []);
      byInk.get(ink).push(x, y);
    }
    for (const [ink, xy] of byInk) {
      ctx.fillStyle = ink;
      for (let k = 0; k < xy.length; k += 2) ctx.fillRect(xy[k] - d / 2, xy[k + 1] - d / 2, d, d);
    }
    drawDates(first, last, height, v);
    drawEvents(w, height, v);
    return;
  }
  for (let i = first; i <= last; i++) {
    const x = X(cols[i].col), y = Y(i);
    if (x < -r || x > w + r) continue;
    p.marker(cols[i].color, x, y, items[i].p.length > 1 ? r * 0.7 : r);
    const cross = crossAt.get(i);
    if (cross) {
      ctx.strokeStyle = v(CROSS[cross.keys().next().value].color);
      ctx.lineWidth = 2.5;
      ctx.beginPath();
      ctx.arc(x, y, r + 3.5, 0, 7);
      ctx.stroke();
    }
    if (i === focus) {
      ctx.strokeStyle = v("--text");
      ctx.lineWidth = 2;
      ctx.beginPath();
      ctx.arc(x, y, r + 4, 0, 7);
      ctx.stroke();
    }
  }
  if (zoom >= 0.5) drawLabels(first, last, w, r, v, p);
  drawDates(first, last, height, v);
  drawEvents(w, height, v);
}
function shownRefs(c) { return c.refs.filter((x) => (x.k !== "archived" || opts.archived) && (x.k !== "pull" || opts.pulls)); }
const refText = (x) => (opts.repos.length === 1 ? "" : `${short(x.r)}/`) + (x.k === "pull" ? `PR ${x.n}` : x.n);
function linkText(h) {
  const l = shownLinks(), starts = l.some((x) => x.new === h), ends = l.some((x) => x.old === h);
  return starts && ends ? "history replaced, twice" : starts ? "history replaced" : ends ? "replaced history ends" : "";
}
function drawLabels(first, last, w, r, v, p) {
  ctx.font = '12px "Segoe UI", system-ui, sans-serif';
  ctx.textBaseline = "middle";
  for (let i = first; i <= last; i++) {
    const refs = shownRefs(items[i]), mark = linkText(items[i].h), cross = crossAt.get(i);
    let x = X(cols[i].col) + r + 8;
    if (!refs.length && !mark && !cross || x > w || x < -400) continue;
    // Cross-project moments first, in their own colour, then the usual labels.
    const texts = [...[...(cross || [])].map(([k, list]) => ({ t: `${CROSS[k].icon} ${crossText(k, list)}`, color: v(CROSS[k].color), max: 70 })),
      ...[...(mark ? [mark] : []), ...refs.slice(0, 2).map(refText), ...(refs.length > 2 ? [`+${refs.length - 2}`] : [])]
        .map((t) => ({ t, color: p.ink(cols[i].color), max: 38 }))];
    for (const { t: full, color, max } of texts) {
      const t = full.length > max ? `${full.slice(0, max - 1)}…` : full, tw = ctx.measureText(t).width, y = Y(i);
      ctx.beginPath();
      ctx.roundRect(x, y - 10, tw + 14, 20, 10);
      ctx.fillStyle = v("--panel");
      ctx.fill();
      ctx.strokeStyle = color;
      ctx.lineWidth = max === 70 ? 1.8 : 1.2;
      ctx.stroke();
      ctx.fillStyle = v("--text");
      ctx.fillText(t, x + 7, y + 0.5);
      x += tw + 20;
    }
  }
}
// Dates stay pinned to the left edge while the tree scrolls sideways.
function drawDates(first, last, height, v) {
  const day = (i) => new Date(items[i].t * 1000).toLocaleDateString(undefined, { day: "numeric", month: "short", year: "numeric", timeZone });
  ctx.fillStyle = v("--bg");
  ctx.globalAlpha = 0.88;
  ctx.fillRect(0, 0, LEFT - 22, height);
  ctx.globalAlpha = 1;
  ctx.font = '12px "Segoe UI", system-ui, sans-serif';
  ctx.textBaseline = "middle";
  ctx.fillStyle = v("--dim");
  // Dates jump around where projects interleave, so skip any label that would overlap the last one.
  let prev = first > 0 ? day(first - 1) : null, lastY = -99;
  const every = Math.max(1, Math.floor(18 / (ROW * zoom)));
  for (let i = first; i <= last; i += every) {
    const d = day(i), y = Y(i);
    if (d !== prev && y - lastY >= 18) { ctx.fillText(d, 8, y); lastY = y; prev = d; }
  }
}

// Lines right across the window, with labels pinned to the left, just after the dates.
function drawEvents(w, height, v) {
  ctx.font = '600 12px "Segoe UI", system-ui, sans-serif';
  ctx.textBaseline = "middle";
  let labelY = -99;
  eventRows.forEach((row, k) => {
    // Events with no commits between them share a gap, so spread them inside it.
    const same = eventRows.filter((r) => r === row).length, nth = eventRows.slice(0, k).filter((r) => r === row).length;
    const y = Y(row - 1) + ROW * zoom * (nth + 1) / (same + 1);
    if (y < -14 || y > height + 14) return;
    const color = v(`--event-${events[k].kind}`), text = eventText(events[k]), tw = ctx.measureText(text).width;
    ctx.strokeStyle = color;
    ctx.lineWidth = 2;
    // News is dashed, so milestones and deaths stand out from it.
    ctx.setLineDash(events[k].news ? [6, 4] : []);
    ctx.beginPath();
    ctx.moveTo(0, y);
    ctx.lineTo(w, y);
    ctx.stroke();
    ctx.setLineDash([]);
    // Far out, many milestones share a few pixels: draw every line, but only labels that fit.
    if (zoom < MIN_ZOOM && y < labelY + 26) return;
    const ly = Math.max(y, labelY + 26);
    labelY = ly;
    ctx.beginPath();
    ctx.roundRect(LEFT - 18, ly - 11, tw + 20, 22, 11);
    ctx.fillStyle = v("--panel");
    ctx.fill();
    ctx.stroke();
    ctx.fillStyle = color;
    ctx.fillText(text, LEFT - 8, ly + 0.5);
  });
}
async function goToEvent(id) {
  // A dead repo's line shows in All activity and in that project's own view.
  if (!events.some((e) => e.id === id)) { opts.repos = []; opts.branch = ""; $("project").value = ""; await apply(); }
  const k = events.findIndex((e) => e.id === id);
  if (eventRows[k] === undefined) return;
  unpin();
  scroll.scrollTop = TOP + (eventRows[k] - 0.5) * ROW * zoom - scroll.clientHeight / 2;
}

// --- Bubbles ---------------------------------------------------------------

const details = new Map();
let detailTimer;
function hit(mx, my) {
  const box = canvas.getBoundingClientRect(), x = mx - box.left, y = my - box.top, reach = Math.max(12, radius() + 6);
  if (x < 0 || y < 0 || x > box.width || y > box.height) return -1;
  const mid = Math.round((y + scroll.scrollTop - TOP) / (ROW * zoom)), span = Math.min(3000, Math.ceil(reach / (ROW * zoom)));
  let best = -1, bestD = reach;
  for (let i = Math.max(0, mid - span); i <= Math.min(items.length - 1, mid + span); i++) {
    const d = Math.hypot(X(cols[i].col) - x, Y(i) - y);
    if (d <= bestD) { best = i; bestD = d; }
  }
  return best;
}
let bubbleRow = -1;
function showBubble(i, pin = false) {
  clearTimeout(detailTimer);
  bubbleRow = i;
  if (i < 0) { bubble.hidden = true; return; }
  fillBubble(i, pin, details.get(items[i].h));
  bubble.hidden = false;
  moveBubble();
  if (details.has(items[i].h)) return;
  const oid = items[i].h, mine = gen;
  detailTimer = setTimeout(async () => {
    try {
      const d = await api("commit", { id: oid });
      if (details.size > 300) details.delete(details.keys().next().value);
      details.set(oid, d);
      if (mine === gen && bubbleRow >= 0 && items[bubbleRow].h === oid) { fillBubble(bubbleRow, bubbleRow === pinned, d); moveBubble(); }
    } catch { /* the bubble still shows the basics */ }
  }, 180);
}
function fillBubble(i, pin, d) {
  const c = items[i], refs = shownRefs(c);
  const body = d ? d.body.split("\n").slice(1).join("\n").trim() : "";
  const cut = pin ? body.slice(0, 4000) : body.slice(0, 260);
  bubble.className = pin ? "pinned" : "";
  const foot = el("p", { className: "foot" }, el("code", {}, c.h.slice(0, 10)), ` · ${when(c.t)} (${ago(c.t)})`);
  const stats = d && el("p", { className: "foot" }, `${d.count.toLocaleString()} files `,
    el("span", { className: "plus" }, `+${d.add.toLocaleString()}`), " ", el("span", { className: "minus" }, `-${d.del.toLocaleString()}`));
  let links = null;
  if (pin) {
    links = el("p", { className: "foot" }, el("a", { href: listUrl(c), target: "_blank", rel: "noopener" }, STATIC ? "Files" : "Files and diff"), " · ",
      el("a", { href: commitUrl(c.r, c.h), target: "_blank", rel: "noopener noreferrer" }, COMMIT_LINK));
    if (c.p.length) links.append(" · Parents: ");
    for (const p of c.p) links.append(el("button", { className: "link", type: "button", disabled: !rowOf.has(p),
      on: { click: () => goTo(rowOf.get(p)) } }, p.slice(0, 7)), " ");
  }
  bubble.replaceChildren(...[
    pin ? el("button", { className: "close", type: "button", "aria-label": "Close", on: { click: unpin } }, "×") : null,
    el("div", { className: "who" }, dot(c.r), `${short(c.r)} · ${c.a}`),
    el("strong", {}, c.s || "(no message)"),
    cut ? el("pre", {}, cut + (cut.length < body.length ? "…" : "")) : null,
    refs.length ? el("div", { className: "tags" }, ...refs.slice(0, 6).map((x) => chip(x, opts.repos.length !== 1))) : null,
    ...[...(crossAt.get(i) || [])].map(([k, list]) => el("p", { className: `cross ${k}` }, `${CROSS[k].icon} ${crossText(k, list).replace(/ \+\d+$/, "")}`,
      list.some((e) => e.from.length > 2) ? el("small", {}, ` (${[...new Set(list.flatMap((e) => e.from))].map(nameOf).join(", ")})`) : null)),
    stats, foot, links, pin ? null : el("p", { className: "foot" }, "Click to keep open"),
  ].filter(Boolean));
}
function listUrl(c) {
  return `${LIST_URL}?${new URLSearchParams({ repos: opts.repos.join(","), mode: opts.mode, archived: opts.archived ? "1" : "",
    pulls: opts.pulls ? "1" : "", commit: c.h, project: c.r })}`;
}
// Beside the dot, flipped to whichever side has room; hidden while the dot is off screen.
function moveBubble() {
  if (bubbleRow < 0) return;
  const box = canvas.getBoundingClientRect(), x = box.left + X(cols[bubbleRow].col), y = box.top + Y(bubbleRow);
  const off = x < box.left || x > box.right || y < box.top || y > box.bottom;
  bubble.style.visibility = off ? "hidden" : "visible";
  const w = bubble.offsetWidth, h = bubble.offsetHeight, gap = radius() + 14;
  let left = x + gap;
  if (left + w > innerWidth - 8) left = Math.max(8, x - gap - w);
  const top = Math.max(box.top + 6, Math.min(innerHeight - h - 8, y - 28));
  bubble.style.left = `${left}px`;
  bubble.style.top = `${top}px`;
}
function setHover(i) {
  canvas.classList.toggle("over", i >= 0);
  if (i === hover) return;
  hover = i;
  if (pinned < 0) showBubble(i);
  redraw();
}
function pin(i) { pinned = i; showBubble(i, true); redraw(); }
function unpin() { pinned = -1; showBubble(-1); hover = -1; redraw(); }
function goTo(i) {
  if (i === undefined || !items[i]) return;
  const x = X(cols[i].col), y = Y(i);
  if (x < LEFT || x > scroll.clientWidth - 60) scroll.scrollLeft += x - scroll.clientWidth / 3;
  if (y < 40 || y > scroll.clientHeight - 60) scroll.scrollTop += y - scroll.clientHeight / 2;
  pin(i);
}

// --- Moving around ---------------------------------------------------------

// Zooms around a screen point, which stays put.
function setZoom(next, cx = scroll.clientWidth / 2, cy = scroll.clientHeight / 2) {
  next = Math.min(2.5, Math.max(Math.min(MIN_ZOOM, fitZoom()), next));
  if (next === zoom) return;
  const wx = (cx + scroll.scrollLeft - LEFT) / zx, wy = (cy + scroll.scrollTop - TOP) / zoom;
  zoom = next;
  resize();
  scroll.scrollLeft = wx * zx + LEFT - cx;
  scroll.scrollTop = wy * zoom + TOP - cy;
  moveBubble();
}
// The whole history in the window, or back to 100%.
function toggleWhole() {
  if (Math.abs(zoom - fitZoom()) < 1e-9) { setZoom(1); return; }
  setZoom(fitZoom());
  scroll.scrollTo(0, 0);
}
scroll.addEventListener("scroll", () => {
  redraw();
  moveBubble();
  if (mouse && !pan) setHover(hit(mouse.x, mouse.y));
});
scroll.addEventListener("wheel", (e) => {
  if (e.ctrlKey || e.metaKey) {
    e.preventDefault();
    const box = canvas.getBoundingClientRect();
    setZoom(zoom * Math.exp(-Math.max(-60, Math.min(60, e.deltaY)) / 300), e.clientX - box.left, e.clientY - box.top);
  } else if (e.shiftKey && !e.deltaX) {
    e.preventDefault();
    scroll.scrollLeft += e.deltaY;
  }
}, { passive: false });
let pan = null;
canvas.addEventListener("pointerdown", (e) => {
  if (e.button !== 0) return;
  pan = { x: e.clientX, y: e.clientY, left: scroll.scrollLeft, top: scroll.scrollTop, moved: false };
  canvas.setPointerCapture(e.pointerId);
});
canvas.addEventListener("pointermove", (e) => {
  mouse = { x: e.clientX, y: e.clientY };
  if (!pan) return setHover(hit(e.clientX, e.clientY));
  if (!pan.moved && Math.hypot(e.clientX - pan.x, e.clientY - pan.y) < 5) return;
  pan.moved = true;
  canvas.classList.add("panning");
  setHover(-1);
  scroll.scrollTo(pan.left - (e.clientX - pan.x), pan.top - (e.clientY - pan.y));
});
canvas.addEventListener("pointerup", (e) => {
  const was = pan;
  pan = null;
  canvas.classList.remove("panning");
  if (!was || was.moved) return;
  const i = hit(e.clientX, e.clientY);
  if (i >= 0) pin(i); else unpin();
});
canvas.addEventListener("pointercancel", () => { pan = null; canvas.classList.remove("panning"); });
canvas.addEventListener("pointerleave", () => { mouse = null; if (!pan) setHover(-1); });
document.addEventListener("keydown", (e) => {
  if (/INPUT|SELECT/.test(document.activeElement.tagName) || e.ctrlKey || e.metaKey || e.altKey) return;
  if (e.key === "Escape") unpin();
  else if (e.key === "+" || e.key === "=") setZoom(zoom * 1.2);
  else if (e.key === "-") setZoom(zoom / 1.2);
  else if (e.key === "0") setZoom(1);
  else if (e.key === "\\") toggleWhole();
  else if (pinned >= 0 && (e.key === "ArrowDown" || e.key === "ArrowUp")) {
    e.preventDefault();
    goTo(pinned + (e.key === "ArrowDown" ? 1 : -1));
  }
});
new ResizeObserver(() => { if (items) { resize(); moveBubble(); } }).observe(scroll);
matchMedia("(prefers-color-scheme: dark)").addEventListener("change", redraw);

// --- Toolbar ---------------------------------------------------------------

function apply() {
  const q = Object.entries({ repos: opts.repos.join(","), mode: opts.mode === "all" ? "all" : "", branch: opts.branch,
    archived: opts.archived ? "1" : "", pulls: opts.pulls ? "1" : "" }).filter(([, v]) => v);
  history.replaceState(null, "", `${location.pathname}?${new URLSearchParams(q)}`);
  $("back").href = `${LIST_URL}?${new URLSearchParams(q.filter(([k]) => k !== "branch"))}`;
  $("mode-default").setAttribute("aria-pressed", String(opts.mode === "default"));
  $("mode-all").setAttribute("aria-pressed", String(opts.mode === "all"));
  return load();
}
$("go-event").addEventListener("change", (e) => { const id = e.target.value; e.target.value = ""; if (id) goToEvent(id); });
searchable($("go-dead"), { jump: true, hint: "Search dead repos" });
$("go-dead").addEventListener("change", (e) => { const id = e.target.value; e.target.value = ""; if (id) goToEvent(id); });
$("go-cross").addEventListener("change", (e) => { const row = e.target.value; e.target.value = ""; if (row !== "") goTo(Number(row)); });
$("cross").addEventListener("change", async (e) => { remember("cross", e.target.checked ? "1" : "0"); await loadCross(); redraw(); });
$("cross").checked = recall("cross", "0") === "1";
$("zoom-in").addEventListener("click", () => setZoom(zoom * 1.25));
$("zoom-out").addEventListener("click", () => setZoom(zoom / 1.25));
$("zoom-reset").addEventListener("click", () => setZoom(1));
$("zoom-all").addEventListener("click", toggleWhole);
for (const m of ["default", "all"]) $(`mode-${m}`).addEventListener("click", () => { opts.mode = m; opts.branch = ""; apply(); });
searchable($("project"));
$("project").addEventListener("change", (e) => {
  if (e.target.value === "*") return;
  opts.repos = e.target.value ? [e.target.value] : [];
  opts.branch = "";
  apply();
});
(async () => {
  try {
    const d = await api("repos");
    deaths = deathEvents(d.deaths);
    links = d.links || [];
    fillDeadMenu($("go-dead"), deaths);
    fillEventMenu($("go-event"));
    newsSwitch(() => { fillEventMenu($("go-event")); apply(); });
    const known = new Set(d.repos.filter((r) => r.backed_up).map((r) => r.name));
    opts.repos = opts.repos.filter((r) => known.has(r));
    const choices = [el("option", { value: "" }, "All activity")];
    if (opts.repos.length > 1) choices.push(el("option", { value: "*" }, opts.repos.map(short).join(" + ")));
    for (const r of known) choices.push(el("option", { value: r }, r));
    $("project").replaceChildren(...choices);
    $("project").value = opts.repos.length > 1 ? "*" : opts.repos[0] || "";
    apply();
  } catch (e) { $("status").textContent = `Could not load: ${e.message}`; }
})();
