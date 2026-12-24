"use strict";
// Plays the history from the first commit to the last. Helpers are in common.js.
//
// "v" is playback time: seconds of history, with quiet gaps shortened if asked. Every commit and
// milestone has a v, the playhead is at "pos", and speed only changes how fast pos moves.

const GAP = 15 * 60, PAGE = 500, HEAD = 0.72, LABELS = 132, NEWS_ROWS = 4;
const params = new URLSearchParams(location.search);
const opts = { repos: (params.get("repos") || "").split(",").filter(Boolean), mode: params.get("mode") === "all" ? "all" : "default" };
const calm = matchMedia("(prefers-reduced-motion: reduce)");
let pop = !calm.matches;   // see setPop
const strip = $("strip"), sctx = strip.getContext("2d"), dens = $("density"), dctx = dens.getContext("2d");

let commits = [], people = [], lanes = [], marks = [], laneOf = new Map(), deaths = [], copiesOf = new Map();
let byPerson = new Map();
let V = [], PV = [], PT = [], cumAdd = [], cumDel = [], cumPeople = [], total = 0, baseRate = 1;
let pos = 0, playing = false, speed = 1, gen = 0, lastFrame = 0, lastPanel = 0, shown = -1, bannerUntil = 0, dotsDrawn = [];

// --- Loading ---------------------------------------------------------------

// The status line with a bar under it. part is 0 to 1; without one the bar only shows that
// something is happening. Any plain text put in the status line later takes the bar away.
const loadText = el("span"), loadBar = el("progress", { max: 1, "aria-label": "Loading the timeline" });
function showLoading(text, part) {
  loadText.textContent = text;
  if (part === undefined) loadBar.removeAttribute("value"); else loadBar.value = Math.min(1, part);
  if (loadBar.parentNode !== $("status")) $("status").replaceChildren(loadText, loadBar);
}
// Downloading the two data files is the first part of the bar, going through the commits the
// rest. Once the files are here (another project picked), the commits are all of it.
const DOWNLOAD = 0.8, arrived = {};
let commitsFrom = 0;
if (STATIC) staticApi.onProgress = (name, got, sizes) => {
  arrived[name] = got;
  const sum = (o) => (o["commits.json"] || 0) + (o["stats.json"] || 0), all = sizes ? sum(sizes) : 0;
  if (!all) return showLoading(`Loading… ${(sum(arrived) / 1e6).toFixed(1)} MB`);
  commitsFrom = DOWNLOAD;
  const part = DOWNLOAD * Math.min(1, sum(arrived) / all);
  showLoading(`Loading… ${Math.floor(part * 100)}%`, part);
};
const breathe = () => new Promise((done) => setTimeout(done));

async function load() {
  const mine = ++gen;
  setPlaying(false);
  commits = [];
  syncUrl();
  if (!commitsFrom) showLoading("Loading…");   // else the first file is in, and the bar goes on from there
  try {
    for (let attempt = 0; ; attempt++) {
      const got = await fetchAll(mine);
      if (mine !== gen) return;
      if (got) { prepare(got.stats, got.items); break; }
      // A backup finished while loading, so the two halves didn't match.
      if (attempt === 2) throw new Error("the data kept changing; reload the page");
    }
    $("status").textContent = `${commits.length.toLocaleString()} commit${commits.length === 1 ? "" : "s"}`;
    commitsFrom = 0;
    seek(0);
    if (commits.length && !calm.matches) setPlaying(true);
  } catch (e) {
    if (mine !== gen) return;
    commitsFrom = 0;
    delete arrived["stats.json"];   // it is downloaded again on the next try
    $("status").textContent = `Could not load: ${e.message}`;
  }
}
async function fetchAll(mine) {
  const q = { repos: opts.repos.join(","), mode: opts.mode }, stats = await api("stats", q), items = [];
  let drawn = performance.now();
  do {
    const d = await api("log", { ...q, branch: "", archived: 0, pulls: 0, q: "", skip: items.length, limit: PAGE });
    if (mine !== gen) return null;
    if (d.fp !== stats.fp || d.total !== stats.commits.length) return null;
    if (!d.items.length) break;
    items.push(...d.items);
    showLoading(`Loading ${items.length.toLocaleString()} of ${d.total.toLocaleString()} commits`,
      commitsFrom + (1 - commitsFrom) * items.length / d.total);
    // On the published site nothing here waits for the network, so let the browser draw now and then.
    if (performance.now() - drawn > 50) {
      await breathe();
      if (mine !== gen) return null;
      drawn = performance.now();
    }
  } while (items.length < stats.commits.length);
  return items.length === stats.commits.length ? { stats, items } : null;
}
function prepare(stats, items) {
  people = stats.people;
  // Oldest first; commits with the same time keep history order (the lists are newest first).
  commits = items.map((c, k) => {
    const [who, add, del, t, , merge] = stats.commits[k];
    return { h: c.h, s: c.s, a: c.a, r: c.r, t, k, who, add: merge ? 0 : add, del: merge ? 0 : del, merge, x: c.x };
  }).sort((x, y) => x.t - y.t || y.k - x.k);
  // Copies of one change in several repos (cherry-picked or rebased, so other hashes), oldest first
  copiesOf = new Map();
  commits.forEach((c, i) => { if (c.x !== undefined) { if (!copiesOf.has(c.x)) copiesOf.set(c.x, []); copiesOf.get(c.x).push(i); } });
  laneOf = new Map();
  lanes = [];
  let add = 0, del = 0;
  const seen = new Set();
  cumAdd = []; cumDel = []; cumPeople = [];
  // Each person's commits, oldest first, overall and per project; merges and bots don't count.
  byPerson = new Map();
  commits.forEach((c, i) => {
    let lane = laneOf.get(c.r);
    if (lane === undefined) { laneOf.set(c.r, lane = lanes.length); lanes.push({ repo: c.r, color: styleKey(c.r), at: [], dead: null }); }
    c.lane = lane;
    lanes[lane].at.push(i);
    cumAdd.push(add += c.add);
    cumDel.push(del += c.del);
    if (!people[c.who].bot) seen.add(c.who);
    if (!people[c.who].bot && !c.merge) {
      let p = byPerson.get(c.who);
      if (!p) byPerson.set(c.who, p = { who: c.who, at: [], repos: new Map() });
      p.at.push(i);
      if (!p.repos.has(c.lane)) p.repos.set(c.lane, []);
      p.repos.get(c.lane).push(i);
    }
    cumPeople.push(seen.size);
    c.size = 2 + Math.min(5, Math.log10(1 + c.add + c.del) * 0.9);
  });
  // Milestones before the first commit have nothing to walk past, so they're left out.
  const start = commits.length ? commits[0].t : 0;
  setMarks(start);
  for (const l of lanes) {
    l.dead = marks.find((m) => m.kind === "dead" && m.repo === l.repo) || null;
    // Dead or named in a DMCA notice, whichever came first: its last commit gets a skull.
    l.gone = marks.find((m) => (m.kind === "dead" || m.kind === "dmca") && m.repo === l.repo) || null;
  }
  lastLayout = 0;
  buildTime();
  sizeStrip();
  drawDensity();
}
// Milestones and news if shown, and deaths, oldest first.
function setMarks(start = commits.length ? commits[0].t : 0) {
  marks = timeline(deaths, opts.repos).filter((e) => ($("milestones").checked || !EVENTS.includes(e)) && ($("news").checked || !e.news))
    .filter((e) => e.t >= start)
    .sort((a, b) => a.t - b.t).map((e) => ({ ...e }));
  labelMarks();
}
// Milestone texts include their time, so they change with the timezone.
function labelMarks() {
  for (const m of marks) m.text = eventText(m).replace(/ \([^()]*\)$/, "");
  $("jump").replaceChildren(el("option", { value: "" }, `Jump to a milestone (${marks.length})`),
    ...marks.map((m, i) => el("option", { value: String(i) }, m.text)));
  $("jump").hidden = !marks.length;
}
// Maps history to playback time, shortening quiet stretches if asked.
function buildTime() {
  const points = [...commits.map((c, i) => ({ t: c.t, i })), ...marks.map((m) => ({ t: m.t, m }))].sort((a, b) => a.t - b.t);
  V = new Array(commits.length);
  PV = []; PT = [];
  const skip = $("skip").checked;
  let v = 0, last = null;
  for (const p of points) {
    if (last !== null) v += skip ? Math.min(GAP, p.t - last) : p.t - last;
    last = p.t;
    if (p.m) p.m.v = v; else V[p.i] = v;
    PV.push(v);
    PT.push(p.t);
  }
  total = v;
  // 1x plays everything in 20 seconds to two and a half minutes, depending on how much there is.
  baseRate = Math.max(1, total / (20 + 130 * Math.min(1, commits.length / 5000)));
  $("scrub").max = Math.max(1, total);
  showPace();
}
// How many entries of a sorted array are <= x.
function upTo(list, x) {
  let lo = 0, hi = list.length;
  while (lo < hi) { const mid = (lo + hi) >> 1; if (list[mid] <= x) lo = mid + 1; else hi = mid; }
  return lo;
}
function timeAt(v) {
  const k = upTo(PV, v);
  if (!k) return PT[0] || 0;
  if (k >= PV.length) return PT[PV.length - 1];
  const span = PV[k] - PV[k - 1];
  return span ? PT[k - 1] + (PT[k] - PT[k - 1]) * (v - PV[k - 1]) / span : PT[k - 1];
}

// --- Playback --------------------------------------------------------------

function setPlaying(on) {
  if (on && pos >= total) seek(0);
  playing = on && commits.length > 0;
  $("play").textContent = playing ? "⏸ Pause" : pos >= total && commits.length ? "↻ Replay" : "▶ Play";
  if (playing) { lastFrame = 0; requestAnimationFrame(frame); }
}
function frame(now) {
  if (!playing) return;
  // A long pause, such as a hidden tab, must not skip ahead.
  const dt = lastFrame ? Math.min(0.5, (now - lastFrame) / 1000) : 0;
  lastFrame = now;
  advance(dt);
  if (playing) requestAnimationFrame(frame);
}
function advance(dt) {
  const before = pos;
  pos = Math.min(total, pos + dt * baseRate * speed);
  for (const m of marks) if (m.v > before && m.v <= pos) announce(m.text, m.kind);
  if (banners.length && performance.now() > Math.min(...banners.map((n) => n.until))) expireBanners(performance.now());
  draw();
  if (performance.now() - lastPanel > 110) drawPanels();
  if (pos >= total) { setPlaying(false); drawPanels(); }
}
function seek(v) {
  pos = Math.max(0, Math.min(total, v));
  hideBanner();
  draw();
  drawPanels();
  if (!playing) setPlaying(false);
}
function step(dir) {
  if (!commits.length) return;
  setPlaying(false);
  const i = upTo(V, pos) - 1;
  let j = i + dir;
  // Commits sharing a moment count as one step, or stepping would appear stuck.
  while (dir < 0 && j > 0 && V[j] >= pos) j--;
  while (dir > 0 && j < V.length - 1 && V[j] <= pos) j++;
  seek(V[Math.max(0, Math.min(V.length - 1, j))]);
}
// The hours-per-second slider is the same speed on an absolute scale: log2 of hours of
// history per second, from 1/64 (about a minute) to 8192 (almost a year). The speed slider
// (×, relative to a pace that fits the whole history in a few minutes) covers less, so
// it rests at its end when the hours slider goes past it.
const H_MIN = -6, H_MAX = 13;
const hourShift = () => Math.log2(3600 / baseRate);   // power = log2(hours/s) + hourShift()
function setSpeed(power) {
  power = Math.max(Math.min(-5, H_MIN + hourShift()), Math.min(Math.max(5, H_MAX + hourShift()), power));
  $("speed").value = Math.max(-5, Math.min(5, power));
  speed = 2 ** power;
  showPace();
  // Faster playback zooms out too, which can put more projects on screen at once.
  if (zoom === ZOOM_ALL || !commits.length) { if (!playing) draw(); }
  else setZoom(zoom);
}
function showPace() {
  const x = speed >= 10 ? Math.round(speed) : Number(speed.toPrecision(2)), s = baseRate * speed;
  $("pace").textContent = `${x}× · about ${historySpan(s, true)} of history per second`;
  $("hours").value = Math.log2(s / 3600);
  $("hours-value").textContent = historySpan(s);
}
// Seconds of history as "56 s", "12 min", "1.5 h" or "2.7 days" ("hours" in full if asked)
function historySpan(s, long) {
  const h = Number((s / 3600).toPrecision(6));   // 2 ** x can land a hair under a whole hour
  if (h >= 48) return `${Number((h / 24).toPrecision(2)).toLocaleString()} days`;
  if (h >= 1) return `${Number(h.toPrecision(2))} ${long ? (h === 1 ? "hour" : "hours") : "h"}`;
  return s >= 59.5 ? `${Math.round(s / 60)} min` : `${Math.max(1, Math.round(s))} s`;
}
// Events that land close together stack up in the middle, newest at the bottom; each one
// leaves on its own after a few seconds, and only the latest few are kept.
const BANNER_MS = 2600, BANNER_MAX = 5;
let banners = [];
function announce(text, kind) {
  const b = $("banner"), now = performance.now();
  const item = el("div", { className: `note ${kind || ""}` }, text);
  b.append(item);
  banners.push({ item, until: now + BANNER_MS });
  b.hidden = false;
  // Drop the oldest once there are too many, or the stack would run off the bottom of the window.
  const room = window.innerHeight - b.getBoundingClientRect().top - 90;
  while (banners.length > BANNER_MAX || (banners.length > 1 && b.offsetHeight > room)) banners.shift().item.remove();
  bannerUntil = now + BANNER_MS;
}
function expireBanners(now) {
  banners = banners.filter((n) => n.until > now || (n.item.remove(), false));
  if (!banners.length) hideBanner();
  else bannerUntil = Math.max(...banners.map((n) => n.until));
}
function holdBanners() { bannerUntil = Infinity; for (const n of banners) n.until = Infinity; }
function hideBanner() { bannerUntil = 0; banners = []; $("banner").replaceChildren(); $("banner").hidden = true; }

// --- Moving strip ----------------------------------------------------------

// The strip keeps the height it is given and its rows share it: fewer projects on screen get
// taller rows, more get thinner ones, so it never runs past the window.
const laneFor = (h, rows) => Math.max(4, Math.min(26, (h - 50) / Math.max(3, rows)));
// Its height: what was dragged (remembered in this browser), else half the room, always
// leaving the panels below enough to show something.
const STRIP_MIN = 90, PANELS_MIN = 110, narrow = matchMedia("(max-width: 800px)");
let stripWant = Number(recall("strip", "0")) || 0;
function stripTarget() {
  // A phone scrolls instead: the strip is as tall as its rows want, unless dragged
  if (narrow.matches) return Math.round(Math.max(STRIP_MIN, stripWant || Math.min(320, 16 * Math.max(3, strip.rows || 1) + 50)));
  const room = $("strip-wrap").offsetHeight - 2 + $("panels").offsetHeight;
  return Math.round(Math.max(STRIP_MIN, Math.min(room - PANELS_MIN, stripWant || room * 0.5)));
}
// A project has a row only while it has commits on screen. This is the most rows that ever
// need to be there at once at this speed: each project's busy stretches, widened by the window.
function laneTimes(l) {
  if (l.vFor !== V) { l.v = l.at.map((i) => V[i]); l.vFor = V; }
  return l.v;
}
function peakRows(w) {
  const vw = view(w);
  if (vw.whole) return Math.max(1, lanes.length);
  const { back, ahead } = vw, ev = [];
  for (const l of lanes) {
    let start = null, end = null;
    for (const t of laneTimes(l)) {
      if (start !== null && t - ahead <= end) { end = t + back; continue; }
      if (start !== null) ev.push([start, 1], [end, -1]);
      start = t - ahead; end = t + back;
    }
    if (start !== null) ev.push([start, 1], [end, -1]);
  }
  ev.sort((x, y) => x[0] - y[0] || y[1] - x[1]);
  let n = 0, most = 0;
  for (const [, d] of ev) most = Math.max(most, n += d);
  return Math.max(1, most);
}
const life = (l) => [V[l.at[0]], l.dead ? Math.max(l.dead.v, V[l.at[l.at.length - 1]]) : V[l.at[l.at.length - 1]]];
function sizeStrip() {
  const w = $("strip-wrap").clientWidth, dpr = window.devicePixelRatio || 1, rows = peakRows(w);
  strip.rows = rows;
  const h = stripTarget(), lane = laneFor(h, rows);
  strip.width = Math.round(w * dpr);
  strip.height = Math.round(h * dpr);
  strip.style.width = `${w}px`;
  strip.style.height = `${h}px`;
  Object.assign(strip, { w, h, lane });
  draw();
  // The panels below gained or lost room: show as many rows as now fit
  shown = -1;
  if (commits.length) drawPanels();
}
const rate = () => baseRate * speed;
let cellPick = new Int32Array(0), cellSize = new Float32Array(0);
// Each project's marker, drawn once per size into a small image and then copied, which is
// many times quicker than tracing its shape for every dot.
const sprites = new Map();
// Small pictures for special commits: a baby for a project's first commit, a skull for the
// last one of a dead or DMCA'd project.
const BABY = "\u{1F476}", SKULL = "\u{1F480}";
function emoji(ch, x, y, size) {
  const dpr = window.devicePixelRatio || 1, q = Math.round(size), id = `${ch}|${q}|${dpr}`;
  let s = sprites.get(id);
  if (!s) {
    const half = Math.ceil(q * 0.75) + 1, c = document.createElement("canvas");
    c.width = c.height = Math.ceil(half * 2 * dpr);
    const g = c.getContext("2d");
    g.setTransform(dpr, 0, 0, dpr, 0, 0);
    g.font = `${q}px "Segoe UI Emoji", "Apple Color Emoji", "Noto Color Emoji", sans-serif`;
    g.textAlign = "center";
    g.textBaseline = "middle";
    g.fillText(ch, half, half + q * 0.06);
    sprites.set(id, s = { c, half });
  }
  sctx.drawImage(s.c, x - s.half, y - s.half, s.half * 2, s.half * 2);
}
function stamp(p, key, x, y, r) {
  const dpr = window.devicePixelRatio || 1, q = Math.round(r * 4) / 4, id = `${key}|${q}|${dpr}`;
  let s = sprites.get(id);
  if (!s) {
    const half = Math.ceil(q + 2), c = document.createElement("canvas");
    c.width = c.height = Math.ceil(half * 2 * dpr);
    const g = c.getContext("2d");
    g.setTransform(dpr, 0, 0, dpr, 0, 0);
    pen(g).marker(key, half, half, q);
    sprites.set(id, s = { c, half });
  }
  sctx.drawImage(s.c, x - s.half, y - s.half, s.half * 2, s.half * 2);
}
// Faster playback also zooms out, so the strip never turns into a blur.
const span = () => baseRate * 8 * speed ** 0.6;
// Zoom: 1 is the normal window, higher shows more history at once. ZOOM_ALL shows all of it,
// with the playhead walking across instead of the commits walking past it.
const ZOOM_IN = 1 / 16, ZOOM_ALL = Infinity;
let zoom = 1;
function view(w) {
  const head = Math.round(LABELS + (w - LABELS) * HEAD), back = span() * Math.min(zoom, 1e12);
  const ahead = back * (w - head) / Math.max(1, head - LABELS);
  if (zoom === ZOOM_ALL || back + ahead >= total) {
    const scale = (w - LABELS - 8) / Math.max(1, total);
    return { whole: true, head: LABELS + pos * scale, scale, from: 0, to: total, back: pos, ahead: total - pos };
  }
  return { whole: false, head, scale: (head - LABELS) / back, from: pos - back, to: pos + ahead, back, ahead };
}
// Zoomed out as far as it goes before the whole timeline fits.
function zoomFits(w) {
  const head = Math.round(LABELS + (w - LABELS) * HEAD);
  return total / (span() * (1 + (w - head) / Math.max(1, head - LABELS)));
}
function setZoom(z) {
  const w = strip.w || $("strip-wrap").clientWidth;
  zoom = z === ZOOM_ALL || z >= zoomFits(w) ? ZOOM_ALL : Math.max(ZOOM_IN, z);
  $("zoom-in").disabled = zoom <= ZOOM_IN;
  $("zoom-out").disabled = zoom === ZOOM_ALL;
  $("zoom-all").setAttribute("aria-pressed", String(zoom === ZOOM_ALL));
  $("zoom-all").textContent = zoom === ZOOM_ALL ? "Back to normal" : "Whole timeline";
  lastLayout = 0;
  if (commits.length && peakRows(w) !== strip.rows) sizeStrip();
  else draw();
}
const zoomBy = (f) => setZoom(zoom === ZOOM_ALL ? zoomFits(strip.w) * f : zoom * f);
let lastLayout = 0, lastLayoutPos = 0, settling = 0;
// Projects with commits on screen get rows in the order they first appeared; the rest have none. When one
// comes or goes, its row fades in or out and those below slide to their new places.
function layoutRows(from, to) {
  const now = performance.now(), dt = lastLayout ? Math.min(0.25, (now - lastLayout) / 1000) : 1;
  // A jump (scrubbing, a milestone, a restart) shows the new place at once.
  const snap = calm.matches || Math.abs(pos - lastLayoutPos) > (to - from) * 0.5 || !lastLayout;
  lastLayout = now; lastLayoutPos = pos;
  const k = snap ? 1 : 1 - Math.exp(-dt * 9);
  let row = 0, moving = false;
  for (const l of lanes) {
    const t = laneTimes(l), on = upTo(t, to) > upTo(t, from - 1e-9); // any commit from..to
    if (on) {
      if (!(l.vis > 0)) l.row = row; // a new arrival appears in place rather than sliding in
      l.target = row++;
    }
    l.vis = (l.vis || 0) + ((on ? 1 : 0) - (l.vis || 0)) * k;
    if (l.vis < 0.02 && !on) l.vis = 0;
    if (l.vis > 0.98 && on) l.vis = 1;
    if (l.target !== undefined) {
      l.row += (l.target - l.row) * k;
      if (Math.abs(l.target - l.row) < 0.01) l.row = l.target;
    }
    if (l.row !== l.target || (l.vis > 0 && l.vis < 1)) moving = true;
  }
  // Paused mid-move: keep drawing until everything has settled.
  if (moving && !playing && !settling) settling = requestAnimationFrame(() => { settling = 0; draw(); });
}
function draw() {
  const { w, h } = strip;
  if (!w) return;
  const css = getComputedStyle(document.documentElement), v = (n) => css.getPropertyValue(n).trim(), dpr = window.devicePixelRatio || 1;
  sctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  sctx.clearRect(0, 0, w, h);
  dotsDrawn = [];
  if (!commits.length) return;
  const { head, scale, from, to } = view(w);
  layoutRows(from, to);
  // The strip is as tall as the rows in use, including any still sliding or fading out.
  let inUse = 0;
  for (const l of lanes) if (l.vis > 0) inUse = Math.max(inUse, Math.ceil(l.row + 0.5));
  // Resizing the canvas is slow, so it grows with a few rows to spare and shrinks only once
  // plenty are free.
  const lane = strip.lane = laneFor(h, Math.max(strip.rows || 1, inUse));
  const X = (t) => head + (t - pos) * scale, Y = (i) => 34 + lane * (lanes[i].row + 0.5);

  const p = pen(sctx);
  // Lanes run from a project's first commit to its last, or to its death.
  lanes.forEach((l, i) => {
    if (!l.vis) return;
    const [a, b] = life(l);
    const x1 = Math.max(LABELS, X(a)), x2 = Math.min(w, X(b));
    if (x2 > x1) {
      sctx.globalAlpha = 0.32 * l.vis;
      sctx.beginPath();
      sctx.moveTo(x1, Y(i));
      sctx.lineTo(x2, Y(i));
      p.line(l.color, false, 0.5);
      sctx.globalAlpha = 1;
    }
  });
  // Milestones, with labels on as many rows as it takes not to overlap.
  sctx.font = '600 11px "Segoe UI", system-ui, sans-serif';
  sctx.textBaseline = "middle";
  const rows = [-1e9, -1e9];
  for (const m of marks) {
    m.x = null;
    if (m.v < from || m.v > to) continue;
    const x = m.x = X(m.v), color = v(`--event-${m.kind}`), tw = sctx.measureText(m.name).width;
    sctx.globalAlpha = m.v > pos ? 0.35 : 1;
    sctx.strokeStyle = sctx.fillStyle = color;
    sctx.lineWidth = 1.5;
    // News is dashed, so leaks and deaths stand out from it.
    sctx.setLineDash(m.news ? [4, 4] : []);
    sctx.beginPath();
    sctx.moveTo(x, 4);
    sctx.lineTo(x, h);
    sctx.stroke();
    sctx.setLineDash([]);
    const r = x + 5 > rows[0] ? 0 : x + 5 > rows[1] ? 1 : -1;
    if (r >= 0) { sctx.fillText(m.name, x + 5, 9 + r * 14); rows[r] = x + 13 + tw; }
    sctx.globalAlpha = 1;
  }
  // Commits. Those still to come are faint; new ones ring briefly as they cross the playhead.
  // Busy stretches put tens of thousands on screen, mostly on top of each other, so each lane
  // draws one dot per pixel: the latest commit already played there, as big as the biggest.
  const first = upTo(V, from), last = upTo(V, to) - 1, now = upTo(V, pos) - 1;
  const cols = Math.ceil(w) + 1, cells = lanes.length * cols;
  if (cellPick.length < cells) { cellPick = new Int32Array(cells); cellSize = new Float32Array(cells); }
  cellPick.fill(-1, 0, cells);
  const used = [];
  for (let i = first; i <= last; i++) {
    const x = X(V[i]);
    if (x < LABELS) continue;
    const c = commits[i];
    if (!lanes[c.lane].vis) continue;
    const cell = c.lane * cols + Math.round(x), had = cellPick[cell];
    if (had < 0) { used.push(cell); cellSize[cell] = c.size; } else cellSize[cell] = Math.max(cellSize[cell], c.size);
    if (had < 0 || i <= now || had > now) cellPick[cell] = i;
  }
  for (const cell of used) {
    const i = cellPick[cell], c = commits[i], x = X(V[i]), y = Y(c.lane);
    const r = Math.min(cellSize[cell] * 1.4, Math.max(3, lane * 0.62));
    const fade = lanes[c.lane].vis;
    sctx.globalAlpha = (i > now ? 0.2 : 0.9) * fade;
    stamp(p, lanes[c.lane].color, x, y, r);
    dotsDrawn.push([x, y, i]);
    const age = (pos - V[i]) / rate();
    if (playing && i <= now && age < 0.5 && pop) {
      sctx.globalAlpha = 0.7 * (1 - age / 0.5) * fade;
      sctx.strokeStyle = p.ink(lanes[c.lane].color);
      sctx.lineWidth = 1.5;
      sctx.beginPath();
      sctx.arc(x, y, r + age * 24, 0, 7);
      sctx.stroke();
    }
  }
  // Babies and skulls go on top of whatever else shares their pixel. The skull shows once the
  // project has died; one with a single commit then gets just the skull.
  const icon = Math.max(11, Math.min(18, lane * 0.95));
  lanes.forEach((l, li) => {
    if (!l.vis || !l.at.length) return;
    const one = l.at[0], end = l.at[l.at.length - 1], died = l.gone && l.gone.v <= pos;
    const put = (i, ch) => {
      const x = X(V[i]);
      if (i < first || i > last || x < LABELS) return;
      sctx.globalAlpha = (i > now ? 0.35 : 1) * l.vis;
      emoji(ch, x, Y(li), icon);
    };
    if (!(died && end === one)) put(one, BABY);
    if (died) put(end, SKULL);
  });
  sctx.globalAlpha = 1;
  // Project names; those not started yet or already dead are dimmed.
  sctx.font = `${Math.min(12, Math.max(8, lane - 1))}px "Segoe UI", system-ui, sans-serif`;
  lanes.forEach((l, i) => {
    if (!l.vis) return;
    const started = V[l.at[0]] <= pos, dead = l.dead && l.dead.v <= pos;
    sctx.globalAlpha = (!started ? 0.22 : dead ? 0.5 : 1) * l.vis;
    stamp(p, l.color, 10, Y(i), Math.min(6, lane * 0.42));
    sctx.fillStyle = v("--text");
    const name = short(l.repo), text = name.length > 18 ? `${name.slice(0, 17)}…` : name;
    sctx.fillText(text, 21, Y(i));
    if (dead) { sctx.fillStyle = v("--event-dead"); sctx.fillRect(21, Y(i) - 0.5, sctx.measureText(text).width, 1.2); }
  });
  sctx.globalAlpha = 1;
  sctx.strokeStyle = v("--text");
  sctx.lineWidth = 1.5;
  sctx.beginPath();
  sctx.moveTo(head, 22);
  sctx.lineTo(head, h);
  sctx.stroke();
  sctx.fillStyle = v("--text");
  sctx.beginPath();
  sctx.moveTo(head - 6, 18);
  sctx.lineTo(head + 6, 18);
  sctx.lineTo(head, 27);
  sctx.fill();
}
function dotAt(e) {
  const box = strip.getBoundingClientRect(), x = e.clientX - box.left, y = e.clientY - box.top;
  let best = -1, near = 9;
  for (const [dx, dy, i] of dotsDrawn) { const d = Math.hypot(dx - x, dy - y); if (d < near) { near = d; best = i; } }
  return best;
}
function markAt(e) {
  const box = strip.getBoundingClientRect(), x = e.clientX - box.left;
  let best = null, near = 5;
  for (const m of marks) {
    const d = Math.abs(m.x - x);
    if (m.x != null && d < near) { near = d; best = m; }
  }
  return best;
}
function listUrl(c) {
  return `${LIST_URL}?${new URLSearchParams({ repos: opts.repos.join(","), mode: opts.mode, commit: c.h, project: c.r })}`;
}
strip.addEventListener("pointermove", (e) => {
  const i = dotAt(e), m = i < 0 ? markAt(e) : null, tip = $("tip");
  strip.style.cursor = i >= 0 || m?.url ? "pointer" : "";
  tip.hidden = i < 0 && !m;
  if (tip.hidden) return;
  const box = $("strip-wrap").getBoundingClientRect();
  if (m) {
    tip.replaceChildren(el("div", { className: "who" }, m.news ? TONES[m.tone].label : "Milestone"),
      el("strong", {}, m.news ? m.title : m.name), el("div", { className: "who" }, m.text.slice(m.text.lastIndexOf(" · ") + 3)),
      m.note ? el("div", {}, m.note) : null,
      m.url ? el("div", { className: "who" }, m.news ? "Click to read" : "Click to open the notice") : null);
  } else {
    const c = commits[i];
    tip.replaceChildren(el("div", { className: "who" }, dot(c.r), `${short(c.r)} · ${c.a}`), el("strong", {}, c.s || "(no message)"),
      el("div", { className: "who" }, `${when(c.t)} · +${c.add.toLocaleString()} −${c.del.toLocaleString()}`));
  }
  const left = Math.min(e.clientX - box.left + 14, box.width - tip.offsetWidth - 8);
  tip.style.left = `${Math.max(4, left)}px`;
  tip.style.top = `${Math.min(e.clientY - box.top + 14, Math.max(4, box.height - tip.offsetHeight - 4))}px`;
});
strip.addEventListener("pointerleave", () => { $("tip").hidden = true; });
// Ctrl + scroll (and a trackpad pinch, which arrives the same way) zooms; plain scrolling
// still scrolls the page.
strip.addEventListener("wheel", (e) => {
  if (!e.ctrlKey && !e.metaKey) return;
  e.preventDefault();
  zoomBy(2 ** (Math.max(-1, Math.min(1, e.deltaY / 100)) * 0.5));
}, { passive: false });
$("zoom-out").addEventListener("click", () => zoomBy(2));
$("zoom-in").addEventListener("click", () => zoomBy(0.5));
$("zoom-all").addEventListener("click", () => setZoom(zoom === ZOOM_ALL ? 1 : ZOOM_ALL));
strip.addEventListener("click", (e) => {
  const i = dotAt(e), m = i < 0 ? markAt(e) : null;
  if (i >= 0) window.open(listUrl(commits[i]), "_blank", "noopener");
  else if (m?.url) window.open(m.url, "_blank", "noopener,noreferrer");
});

// --- Panels ----------------------------------------------------------------

function drawPanels() {
  lastPanel = performance.now();
  if (!commits.length) {
    for (const id of ["commits", "people", "repos", "add", "del"]) $(`n-${id}`).textContent = "0";
    $("clock").textContent = " ";
    $("feed").replaceChildren();
    $("race").replaceChildren();
    $("updates").replaceChildren();
    return;
  }
  const n = upTo(V, pos), d = new Date(timeAt(pos) * 1000);
  $("clock").textContent = d.toLocaleString(undefined, { weekday: "short", day: "numeric", month: "short", year: "numeric", hour: "numeric", minute: "2-digit", timeZone });
  $("zone").textContent = new Intl.DateTimeFormat(undefined, { timeZoneName: "long", timeZone }).formatToParts(d).find((p) => p.type === "timeZoneName")?.value || "";
  $("scrub").value = pos;
  $("scrub").setAttribute("aria-valuetext", $("clock").textContent);
  const at = (list) => (n ? list[n - 1] : 0);
  $("n-commits").textContent = n.toLocaleString();
  $("n-people").textContent = at(cumPeople).toLocaleString();
  $("n-add").textContent = `+${at(cumAdd).toLocaleString()}`;
  $("n-del").textContent = `−${at(cumDel).toLocaleString()}`;
  const counts = lanes.map((l) => ({ l, n: upTo(l.at, n - 1) })).filter((x) => x.n);
  $("n-repos").textContent = counts.length.toLocaleString();
  const seen = marks.filter((m) => m.news && m.v <= pos);
  // As many rows as fit in each list (cards are 29px tall with 4px between, race lines 22px with 5px)
  const fit = (id, row, gap) => narrow.matches ? (id === "feed" ? 5 : 6) : Math.max(1, Math.floor(($(id).clientHeight + gap) / (row + gap)));
  const FEED = fit("feed", 29, 4), RACE = fit("race", 22, 5), RACE_P = fit("race-people", 22, 5);
  const key = `${n}:${seen.length}:${FEED}:${RACE}:${RACE_P}`;
  if (shown === key && $("feed").children.length) return;
  shown = key;
  $("updates-wrap").hidden = !$("news").checked || !NEWS.length;
  $("updates").replaceChildren(...seen.slice(-NEWS_ROWS).reverse().map((m, i) =>
    el(m.url ? "a" : "div", { className: `card news ${m.kind}${i ? "" : " first"}`, title: m.source,
      ...(m.url ? { href: m.url, target: "_blank", rel: "noopener noreferrer" } : {}) },
      el("span", { className: "who" }, `${TONES[m.tone].mark} ${TONES[m.tone].label}`), el("span", { className: "msg" }, m.title),
      el("span", { className: "lines", title: when(m.t) }, ago(m.t)))));
  if (!seen.length) $("updates").append(el("div", { className: "note" }, "No news yet at this point in time."));
  // A change copied into several repos is one card, naming every repo that has it by now.
  const latest = [], folded = new Set();
  for (let k = n - 1; k >= 0 && latest.length < FEED; k--) {
    const c = commits[k];
    if (c.x !== undefined) { if (folded.has(c.x)) continue; folded.add(c.x); }
    const repos = c.x === undefined ? [c.r] : [...new Set(copiesOf.get(c.x).filter((i) => i < n).map((i) => commits[i].r))];
    latest.push({ c, repos });
  }
  $("feed").replaceChildren(...latest.map(({ c, repos }, i) =>
    el("a", { className: `card${i ? "" : " first"}`, href: listUrl(c), target: "_blank", rel: "noopener",
      title: repos.length > 1 ? `The same change in ${repos.length} repos (copied under other hashes):\n${repos.join("\n")}` : "" },
      el("span", { className: "who" }, dot(repos[0]),
        `${short(repos[0])}${repos.length > 1 ? ` + ${repos.length - 1} more` : ""} · ${c.a}`),
      el("span", { className: "msg" }, c.s || "(no message)"),
      el("span", { className: "lines" }, c.merge ? "merge" : el("span", { className: "plus" }, `+${c.add.toLocaleString()}`),
        c.merge ? null : el("span", { className: "minus" }, ` −${c.del.toLocaleString()}`)))));
  counts.sort((a, b) => b.n - a.n || a.l.repo.localeCompare(b.l.repo));
  const top = counts.length ? counts[0].n : 1;
  $("race").replaceChildren(...counts.slice(0, RACE).map(({ l, n: k }) => {
    const bar = el("span", { className: "fill" });
    bar.style.width = `${100 * k / top}%`;
    bar.style.background = inkCss(l.color);
    const gone = l.dead && l.dead.v <= pos;
    return el("div", { className: "lane", title: l.repo }, el("span", { className: "name" }, dot(l.repo), el("span", {}, short(l.repo) + (gone ? " (dead)" : ""))),
      el("span", { className: "track" }, bar), el("span", { className: "count" }, k.toLocaleString()));
  }));
  // People with the most commits so far; the bar takes the colour of the project they've
  // committed to most up to now.
  const ranked = [];
  for (const p of byPerson.values()) { const k = upTo(p.at, n - 1); if (k) ranked.push({ p, k }); }
  ranked.sort((a, b) => b.k - a.k || people[a.p.who].name.localeCompare(people[b.p.who].name));
  const best = ranked.length ? ranked[0].k : 1;
  $("race-people").replaceChildren(...ranked.slice(0, RACE_P).map(({ p, k }) => {
    let main = -1, most = 0;
    for (const [li, at] of p.repos) { const m = upTo(at, n - 1); if (m > most) { most = m; main = li; } }
    const l = lanes[main], name = people[p.who].name;
    const bar = el("span", { className: "fill" });
    bar.style.width = `${100 * k / best}%`;
    bar.style.background = inkCss(l.color);
    return el("div", { className: "lane", title: `${name}: mostly ${l.repo}` },
      el("span", { className: "name" }, dot(l.repo), el("span", {}, name)),
      el("span", { className: "track" }, bar), el("span", { className: "count" }, k.toLocaleString()));
  }));
  if (!ranked.length) $("race-people").append(el("div", { className: "note" }, "No commits yet."));
}
function drawDensity() {
  const w = $("scrub-wrap").clientWidth, h = 34, dpr = window.devicePixelRatio || 1;
  dens.width = Math.round(w * dpr);
  dens.height = Math.round(h * dpr);
  dens.style.width = `${w}px`;
  dens.style.height = `${h}px`;
  dctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  dctx.clearRect(0, 0, w, h);
  if (!commits.length || w < 20) return;
  const css = getComputedStyle(document.documentElement), inner = w - 16, bins = new Array(Math.ceil(inner / 3)).fill(0);
  for (const v of V) bins[Math.min(bins.length - 1, Math.floor(bins.length * v / Math.max(1, total)))]++;
  const top = Math.max(...bins);
  dctx.fillStyle = css.getPropertyValue("--accent");
  dctx.globalAlpha = 0.45;
  bins.forEach((n, i) => { if (n) { const b = Math.max(1, Math.sqrt(n / top) * h); dctx.fillRect(8 + i * 3, h - b, 2, b); } });
  dctx.globalAlpha = 1;
  for (const m of marks) {
    dctx.fillStyle = css.getPropertyValue(`--event-${m.kind}`);
    if (m.news) dctx.fillRect(8 + inner * m.v / Math.max(1, total) - 0.5, 0, 1, h * 0.4);
    else dctx.fillRect(8 + inner * m.v / Math.max(1, total) - 1, 0, 2, h);
  }
}

// --- Timezone ---------------------------------------------------------------

const OWN_ZONE = Intl.DateTimeFormat().resolvedOptions().timeZone;
const COMMON_ZONES = ["UTC", "America/Los_Angeles", "America/Denver", "America/Chicago", "America/New_York", "America/Sao_Paulo", "Europe/London",
  "Europe/Berlin", "Europe/Moscow", "Asia/Dubai", "Asia/Kolkata", "Asia/Shanghai", "Asia/Tokyo", "Australia/Sydney", "Pacific/Auckland"];
function validZone(z) { try { new Intl.DateTimeFormat(undefined, { timeZone: z }); return true; } catch { return false; } }
function fillZones() {
  // Offsets are today's; the clock itself follows daylight saving for the date it shows.
  const now = new Date();
  const offset = (z) => new Intl.DateTimeFormat("en-US", { timeZone: z, timeZoneName: "shortOffset" }).formatToParts(now)
    .find((p) => p.type === "timeZoneName").value.replace("GMT", "UTC");
  const option = (z) => el("option", { value: z }, z === "UTC" ? "UTC" : `${z.replace(/_/g, " ")} (${offset(z)})`);
  const regions = new Map();
  for (const z of Intl.supportedValuesOf ? Intl.supportedValuesOf("timeZone") : []) {
    const region = z.includes("/") ? z.split("/")[0] : "Other";
    if (!regions.has(region)) regions.set(region, []);
    regions.get(region).push(z);
  }
  $("zone-pick").replaceChildren(el("option", { value: "" }, `Local time: ${OWN_ZONE.replace(/_/g, " ")} (${offset(OWN_ZONE)})`),
    el("optgroup", { label: "Common" }, ...COMMON_ZONES.filter(validZone).map(option)),
    ...[...regions].map(([label, zones]) => el("optgroup", { label }, ...zones.map(option))));
}
function setZone(z) {
  timeZone = z && validZone(z) ? z : undefined;
  $("zone-pick").value = timeZone || "";
  // A saved zone this browser lists under another name still works; just show it.
  if (timeZone && $("zone-pick").value !== timeZone) { $("zone-pick").append(el("option", { value: timeZone }, timeZone)); $("zone-pick").value = timeZone; }
  labelMarks();
  hideBanner();
  if (updatedAt) showUpdated();
  if (commits.length) drawPanels();
}
$("zone-pick").addEventListener("change", (e) => {
  const z = e.target.value;
  if (z === "" || z === "UTC") { setTimePref(z === "UTC" ? "utc" : "local"); remember("zone", ""); }
  else remember("zone", z);
  setZone(z);
});

// --- Controls --------------------------------------------------------------

function syncUrl() {
  const q = Object.entries({ repos: opts.repos.join(","), mode: opts.mode === "all" ? "all" : "" }).filter(([, v]) => v);
  history.replaceState(null, "", location.pathname + (q.length ? `?${new URLSearchParams(q)}` : ""));
  if ($("back")) $("back").href = `${LIST_URL}?${new URLSearchParams(q)}`;
  $("mode-default").setAttribute("aria-pressed", String(opts.mode === "default"));
  $("mode-all").setAttribute("aria-pressed", String(opts.mode === "all"));
}
$("play").addEventListener("click", () => setPlaying(!playing));
$("restart").addEventListener("click", () => seek(0));
$("end").addEventListener("click", () => { setPlaying(false); seek(total); });
$("prev").addEventListener("click", () => step(-1));
$("next").addEventListener("click", () => step(1));
$("scrub").addEventListener("input", (e) => seek(Number(e.target.value)));
$("speed").addEventListener("input", (e) => setSpeed(Number(e.target.value)));
$("hours").addEventListener("input", (e) => setSpeed(Number(e.target.value) + hourShift()));
$("slower").addEventListener("click", () => setSpeed(Math.log2(speed) - 0.5));
$("faster").addEventListener("click", () => setSpeed(Math.log2(speed) + 0.5));
$("speed-reset").addEventListener("click", () => setSpeed(0));
$("skip").addEventListener("change", () => {
  // Keep the same moment on screen while the pacing around it changes.
  const n = upTo(V, pos), t = timeAt(pos);
  buildTime();
  drawDensity();
  lastLayout = 0;
  sizeStrip();
  seek(n ? V[n - 1] + Math.min($("skip").checked ? GAP : Infinity, Math.max(0, t - commits[n - 1].t)) : 0);
});
// The ring that pops out of each commit as it is reached (and the milestone banners'
// pop-in): on unless switched off here or the system asks for reduced motion.
function setPop(on) {
  pop = on;
  $("pop").checked = on;
  document.body.classList.toggle("no-pop", !on);
}
$("pop").addEventListener("change", (e) => { remember("pop", e.target.checked ? "1" : "0"); setPop(e.target.checked); });
setPop(recall("pop", calm.matches ? "0" : "1") === "1");
// Showing or hiding news or milestones changes the marks, and the pacing around them.
function marksChanged() {
  if (!commits.length) return;
  // Keep the same moment on screen while the pacing around it changes (as "Shorten quiet gaps" does)
  const n = upTo(V, pos), t = timeAt(pos);
  setMarks();
  buildTime();
  drawDensity();
  shown = -1;
  seek(n ? V[n - 1] + Math.min($("skip").checked ? GAP : Infinity, Math.max(0, t - commits[n - 1].t)) : 0);
}
$("news").addEventListener("change", (e) => { remember("news", e.target.checked ? "1" : "0"); marksChanged(); });
$("milestones").addEventListener("change", (e) => { remember("milestones", e.target.checked ? "1" : "0"); hideBanner(); marksChanged(); });
$("jump").addEventListener("change", (e) => {
  const m = e.target.value !== "" && marks[Number(e.target.value)];
  e.target.value = "";
  if (m) { seek(m.v); announce(m.text, m.kind); if (!playing) holdBanners(); }
});
for (const m of ["default", "all"]) $(`mode-${m}`).addEventListener("click", () => { opts.mode = m; load(); });
searchable($("project"));
$("project").addEventListener("change", (e) => { if (e.target.value !== "*") { opts.repos = e.target.value ? [e.target.value] : []; load(); } });
document.addEventListener("keydown", (e) => {
  if (e.ctrlKey || e.metaKey || e.altKey || /SELECT|TEXTAREA/.test(document.activeElement.tagName)) return;
  const button = document.activeElement.tagName === "BUTTON" || document.activeElement.tagName === "A", range = document.activeElement.type === "range";
  if (e.key === " " && !button && document.activeElement.type !== "checkbox") { e.preventDefault(); setPlaying(!playing); }
  else if (range && e.key.startsWith("Arrow")) return; // the slider handles its own arrows
  else if (e.key === "ArrowLeft" || e.key === "ArrowRight") { e.preventDefault(); step(e.key === "ArrowRight" ? 1 : -1); }
  else if (e.key === "+" || e.key === "=") setSpeed(Math.log2(speed) + 0.5);
  else if (e.key === "-") setSpeed(Math.log2(speed) - 0.5);
  else if (e.key === "0") setSpeed(0);
  else if (e.key === "[") zoomBy(2);
  else if (e.key === "]") zoomBy(0.5);
  else if (e.key === "\\") setZoom(zoom === ZOOM_ALL ? 1 : ZOOM_ALL);
  else if (e.key === "Home" && !range) { e.preventDefault(); seek(0); }
  else if (e.key === "End" && !range) { e.preventDefault(); setPlaying(false); seek(total); }
});
// A new window size: the strip and the panels share the new room.
let stageSize = "";
new ResizeObserver(() => {
  const size = `${$("stage").clientWidth}x${$("stage").clientHeight}`;
  if (size === stageSize) return;
  stageSize = size;
  if (commits.length) { sizeStrip(); drawDensity(); }
}).observe($("stage"));

// Drag handles: the bar under the strip sets its height, the one between the latest commits
// and the most active lists sets their widths. Both are remembered in this browser.
function dragSplit(handle, move, done) {
  handle.addEventListener("pointerdown", (e) => {
    if (e.button !== 0) return;
    e.preventDefault();
    handle.setPointerCapture(e.pointerId);
    handle.classList.add("dragging");
    const end = () => {
      handle.classList.remove("dragging");
      handle.removeEventListener("pointermove", move);
      handle.removeEventListener("pointerup", end);
      handle.removeEventListener("pointercancel", end);
      done();
    };
    handle.addEventListener("pointermove", move);
    handle.addEventListener("pointerup", end);
    handle.addEventListener("pointercancel", end);
  });
}
function setStrip(px) {
  stripWant = Math.round(px);
  if (commits.length) sizeStrip();
  stripWant = strip.h || stripWant;   // what it could actually be given
}
dragSplit($("split-h"), (e) => setStrip(e.clientY - $("strip-wrap").getBoundingClientRect().top - 6),
  () => remember("strip", String(stripWant)));
let feedShare = Number(recall("feed", "0.6")) || 0.6;
function setFeed(f) {
  feedShare = Math.max(0.2, Math.min(0.8, f));
  $("panels").style.gridTemplateColumns = `minmax(0, ${feedShare}fr) 10px minmax(0, ${1 - feedShare}fr)`;
}
dragSplit($("split-v"), (e) => { const r = $("panels").getBoundingClientRect(); setFeed((e.clientX - r.left) / r.width); },
  () => remember("feed", String(feedShare)));
setFeed(feedShare);
// The keyboard does the same, and keeps the arrow keys from stepping through commits meanwhile
$("split-h").addEventListener("keydown", (e) => {
  const d = { ArrowUp: -20, ArrowDown: 20 }[e.key];
  if (!d) return;
  e.preventDefault(); e.stopPropagation();
  setStrip((strip.h || 200) + d);
  remember("strip", String(stripWant));
});
$("split-v").addEventListener("keydown", (e) => {
  const d = { ArrowLeft: -0.04, ArrowRight: 0.04 }[e.key];
  if (!d) return;
  e.preventDefault(); e.stopPropagation();
  setFeed(feedShare + d);
  remember("feed", String(feedShare));
});
// A double-click puts a handle back where it started
$("split-h").addEventListener("dblclick", () => { setStrip(0); stripWant = 0; remember("strip", "0"); if (commits.length) sizeStrip(); });
$("split-v").addEventListener("dblclick", () => { setFeed(0.6); remember("feed", "0.6"); });
matchMedia("(prefers-color-scheme: dark)").addEventListener("change", () => { sprites.clear(); draw(); drawDensity(); });

fillZones();
setZone(recall("zone", "") || (timePref() === "utc" ? "UTC" : ""));
(async () => {
  try {
    const d = await api("repos"), known = d.repos.filter((r) => r.backed_up).map((r) => r.name);
    showUpdated(d.checked);
    deaths = deathEvents(d.deaths);
    $("news").checked = recall("news", "1") !== "0";
    $("news").parentElement.hidden = !NEWS.length;
    $("milestones").checked = recall("milestones", "1") !== "0";
    $("milestones").parentElement.hidden = !EVENTS.length;
    opts.repos = opts.repos.filter((r) => known.includes(r));
    $("project").replaceChildren(el("option", { value: "" }, "All projects"),
      ...(opts.repos.length > 1 ? [el("option", { value: "*" }, opts.repos.map(short).join(" + "))] : []),
      ...d.repos.filter((r) => r.backed_up).map((r) => el("option", { value: r.name, title: dupTitle(r.dup) },
        r.dup ? `${r.name} · ${dupText(r.dup)}` : r.name)));
    $("project").value = opts.repos.length > 1 ? "*" : opts.repos[0] || "";
    load();
  } catch (e) { $("status").textContent = `Could not load: ${e.message}`; }
})();
