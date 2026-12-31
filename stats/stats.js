// The stats page (/stats/): reads data.json, which gitreflector-stats writes after every
// hourly sync, and shows it. Repo names, commit messages and author names come from the
// mirrors, so they are only ever shown as text (textContent), never as HTML.
"use strict";

// --- Times: UTC (the default) or the visitor's own zone, always labelled. One setting
// for the whole site, chosen on the homepage (localStorage "gitreflector.time").
var LOCAL = false;
try { LOCAL = localStorage.getItem("gitreflector.time") === "local"; } catch (e) {}
function pad(n) { return (n < 10 ? "0" : "") + n; }
function day(d) {
  return LOCAL ? d.getFullYear() + "-" + pad(d.getMonth() + 1) + "-" + pad(d.getDate())
    : d.getUTCFullYear() + "-" + pad(d.getUTCMonth() + 1) + "-" + pad(d.getUTCDate());
}
function hm(d) { return LOCAL ? pad(d.getHours()) + ":" + pad(d.getMinutes()) : pad(d.getUTCHours()) + ":" + pad(d.getUTCMinutes()); }
function zone(d) {
  if (!LOCAL) return "UTC";
  try {
    return new Intl.DateTimeFormat(undefined, { timeZoneName: "short" }).formatToParts(d)
      .filter(function (p) { return p.type === "timeZoneName"; })[0].value;
  } catch (e) { return "local time"; }
}
function stamp(d) { return day(d) + " " + hm(d) + " " + zone(d); }
function ago(d) {
  var s = Math.round((Date.now() - d.getTime()) / 1000);
  if (s < 90) return "just now";
  var m = Math.round(s / 60); if (m < 90) return m + " min ago";
  var h = Math.round(m / 60); if (h < 36) return h + " h ago";
  var days = Math.round(h / 24); if (days < 60) return days + " days ago";
  var mo = Math.round(days / 30.4); if (mo < 24) return mo + " months ago";
  return Math.round(days / 365) + " years ago";
}
function soon(d) {
  var s = Math.round((d.getTime() - Date.now()) / 1000);
  if (s < -600) return "was due " + stamp(d);
  if (s < 90) return "any minute";
  var m = Math.round(s / 60); if (m < 90) return "in " + m + " min";
  return "in " + Math.round(m / 60) + " h";
}
function took(s) {
  if (s < 60) return s + " s";
  var m = Math.round(s / 60); if (m < 90) return m + " min";
  return Math.floor(m / 60) + " h " + (m % 60) + " min";
}
function date(v) { return typeof v === "number" ? new Date(v * 1000) : v ? new Date(v) : null; }

// --- Small helpers -----------------------------------------------------------------
function el(tag, attrs) {
  var e = document.createElement(tag), kids = Array.prototype.slice.call(arguments, 2);
  Object.keys(attrs || {}).forEach(function (k) {
    var v = attrs[k];
    if (v == null || v === false) return;
    if (k === "text") e.textContent = v;
    else if (k === "class") e.className = v;
    else e.setAttribute(k, v);
  });
  kids.forEach(function (k) { if (k != null && k !== false) e.append(k); });
  return e;
}
function num(n) { return n == null ? "–" : Number(n).toLocaleString(); }
function count(n, one, many) { return num(n) + " " + (n === 1 ? one : many); }
function size(b) {
  if (b == null) return "–";
  var u = ["B", "KB", "MB", "GB", "TB"], i = 0;
  while (b >= 1024 && i < u.length - 1) { b /= 1024; i++; }
  return (i ? b.toFixed(b < 10 ? 1 : 0) : b) + " " + u[i];
}
// Sizes on a chart's axis, all in one unit and with the decimals that tell the lines apart
function sizeAxis(yTicks) {
  var u = ["B", "KB", "MB", "GB", "TB"], i = 0, top = yTicks[yTicks.length - 1];
  while (top >= 1024 && i < u.length - 1) { top /= 1024; i++; }
  var unit = Math.pow(1024, i), step = (yTicks[1] - yTicks[0]) / unit;
  var dec = step >= 1 || !i ? 0 : Math.min(3, Math.ceil(-Math.log10(step) - 1e-9));
  return function (v) { return (v / unit).toFixed(dec) + " " + u[i]; };
}
// A time as "3 h ago", with the exact time on hover
function when(v) {
  var d = date(v);
  return d ? el("span", { text: ago(d), title: stamp(d) }) : "–";
}

var CGIT = "/repos/";
function repoHref(repo, path) { return CGIT + repo.split("/").map(encodeURIComponent).join("/") + "/" + (path || ""); }
function repoLink(repo, path) { return el("a", { href: repoHref(repo, path), text: repo }); }
function fill(id, items, row, empty) {
  var box = document.getElementById(id);
  box.textContent = "";
  if (!items || !items.length) { box.append(el("li", { class: "empty", text: empty || "Nothing yet." })); return; }
  items.forEach(function (it) { box.append(row(it)); });
}
function item(name, sub, val) {
  return el("li", null, el("span", { class: "name" }, name, sub ? el("span", { class: "sub" }, sub) : null),
    el("span", { class: "val" }, val));
}
function kv(id, rows) {
  var box = document.getElementById(id);
  box.textContent = "";
  rows.forEach(function (r) {
    if (!r) return;
    box.append(el("dt", { text: r[0] }), el("dd", { class: r[2] || null }, r[1]));
  });
}

// --- Charts ---------------------------------------------------------------------------
// Drawn as SVG from data.json, sized to their box and drawn again when it changes size.
// Every chart can be read without a mouse: it takes focus, the arrow keys step through it,
// and its numbers are in a table under it.
var SVG = "http://www.w3.org/2000/svg";
function svg(tag, attrs) {
  var e = document.createElementNS(SVG, tag);
  Object.keys(attrs || {}).forEach(function (k) { if (attrs[k] != null) e.setAttribute(k, attrs[k]); });
  return e;
}
// Round numbers for an axis: 0 (or a round number below lo) up to at least hi, in 3 or 4 steps
function ticks(lo, hi, bytes) {
  if (hi <= lo) hi = lo + 1;
  var span = hi - lo, raw = span / 3, base = bytes ? Math.pow(1024, Math.floor(Math.log(raw) / Math.log(1024))) : 1;
  var mag = Math.pow(10, Math.floor(Math.log10(raw / base))) * base;
  if (!bytes) mag = Math.max(1, mag);   // no fractions of a repo or a commit
  var step = mag;
  [1, 2, 5, 10].some(function (m) { step = m * mag; return span / step <= 4; });
  var out = [];
  for (var v = Math.floor(lo / step) * step; v < hi + step; v += step) { out.push(v); if (v >= hi) break; }
  return out;
}
function compact(n) {
  if (n >= 1e6) return (n / 1e6).toFixed(n < 1e7 && n % 1e6 ? 1 : 0) + "M";
  if (n >= 1e4) return Math.round(n / 1e3) + "K";
  return num(n);
}
function short(d) { return day(d).slice(5); }   // 12-14

// The one tooltip, shown beside a chart's mark
var tip = document.getElementById("tip");
function showTip(anchor, value, label) {
  tip.textContent = "";
  tip.append(el("b", { text: value }), el("span", { text: label }));
  tip.hidden = false;
  var r = anchor.getBoundingClientRect(), w = tip.offsetWidth, h = tip.offsetHeight;
  var x = Math.min(Math.max(8, r.left + r.width / 2 - w / 2), window.innerWidth - w - 8);
  var y = r.top - h - 8 < 8 ? r.bottom + 8 : r.top - h - 8;
  tip.style.left = x + "px";   // CSSOM, allowed by the CSP
  tip.style.top = y + "px";
}
function hideTip() { tip.hidden = true; }

// Hover, touch and the arrow keys, for a chart of n points. at(x) is the point nearest a
// position across the chart; pick(i) highlights point i and returns what to show for it.
function interact(root, n, at, pick, clear) {
  var cur = -1;
  function go(i) {
    if (i < 0 || i >= n) return;
    cur = i;
    var t = pick(i);
    showTip(t[0], t[1], t[2]);
  }
  function off() { cur = -1; clear(); hideTip(); }
  root.addEventListener("pointermove", function (e) {
    var r = root.getBoundingClientRect();
    go(at(e.clientX - r.left));
  });
  root.addEventListener("pointerleave", off);
  root.addEventListener("blur", off);
  root.addEventListener("keydown", function (e) {
    var k = { ArrowLeft: -1, ArrowRight: 1, Home: -n, End: n }[e.key];
    if (k == null) return;
    e.preventDefault();
    go(Math.max(0, Math.min(n - 1, cur < 0 ? (k > 0 ? 0 : n - 1) : cur + k)));
  });
}

// The numbers under a chart, as a table
function table(box, head, rows) {
  function row(tag, cells) {
    var tr = el("tr");
    cells.forEach(function (c) { tr.append(el(tag, { text: c })); });
    return tr;
  }
  var t = el("table", null, el("thead", null, row("th", head)));
  var body = el("tbody");
  rows.slice().reverse().forEach(function (r) { body.append(row("td", r)); });
  t.append(body);
  box.append(el("details", { class: "numbers" }, el("summary", { text: "Show the numbers" }), el("div", { class: "scroll" }, t)));
}

var PAD = { top: 8, right: 4, bottom: 22, left: 44 }, HEIGHT = 170;
function frame(box, name, yTicks, fmt, xLabels) {
  var w = Math.max(240, box.clientWidth), h = HEIGHT;
  var root = svg("svg", { viewBox: "0 0 " + w + " " + h, role: "img", tabindex: "0", "aria-label": name + ". Use the arrow keys to read each value." });
  var lo = yTicks[0], hi = yTicks[yTicks.length - 1], ph = h - PAD.top - PAD.bottom;
  var y = function (v) { return PAD.top + ph - (hi > lo ? (v - lo) / (hi - lo) : 0) * ph; };
  yTicks.forEach(function (v) {
    root.append(svg("line", { class: "grid-line", x1: PAD.left, x2: w - PAD.right, y1: y(v), y2: y(v) }));
    var t = svg("text", { class: "axis-text", x: PAD.left - 6, y: y(v) + 4, "text-anchor": "end" });
    t.textContent = fmt(v);
    root.append(t);
  });
  (xLabels || []).forEach(function (l) {
    var t = svg("text", { class: "axis-text", x: l[0], y: h - 4, "text-anchor": l[2] || "middle" });
    t.textContent = l[1];
    root.append(t);
  });
  return { root: root, w: w, y: y, left: PAD.left, right: w - PAD.right, base: PAD.top + ph };
}
function noChart(box, text) { box.textContent = ""; box.append(el("p", { class: "empty", text: text })); }

// Columns: points are [label, value, tooltip label]; bad marks them in the warning colour
function columns(box, name, points, opts) {
  box.textContent = "";
  var max = points.reduce(function (m, p) { return Math.max(m, p[1]); }, 0);
  var n = points.length, w0 = Math.max(240, box.clientWidth), band = (w0 - PAD.left - PAD.right) / n;
  var f = frame(box, name, ticks(0, Math.max(max, opts.min || 1)), compact, [
    [PAD.left + band / 2, opts.first, "start"], [w0 - PAD.right - band / 2, opts.last, "end"]]);
  var bw = Math.max(1, Math.min(24, band - 2)), marks = [];
  points.forEach(function (p, i) {
    var cx = f.left + band * i + band / 2, x = cx - bw / 2, top = f.y(p[1]), r = Math.min(4, bw / 2, f.base - top);
    var d = p[1] > 0
      ? "M" + x + "," + f.base + "V" + (top + r) + "Q" + x + "," + top + " " + (x + r) + "," + top +
        "H" + (x + bw - r) + "Q" + (x + bw) + "," + top + " " + (x + bw) + "," + (top + r) + "V" + f.base + "Z"
      : "M" + x + "," + (f.base - 2) + "h" + bw + "v2h" + -bw + "Z";   // a zero still shows where it is
    var m = svg("path", { class: "mark" + (p[1] > 0 ? (opts.bad ? " bad" : "") : " zero"), d: d });
    f.root.append(m);
    marks.push(m);
  });
  interact(f.root, n, function (x) { return Math.floor((x / box.clientWidth * f.w - f.left) / band); }, function (i) {
    marks.forEach(function (m, j) { m.classList.toggle("on", j === i); });
    return [marks[i], opts.value(points[i]), points[i][2]];
  }, function () { marks.forEach(function (m) { m.classList.remove("on"); }); });
  box.append(f.root);
  table(box, opts.head, points.map(function (p) { return [p[2], opts.value(p)]; }));
}

// A line over time: points are [Date, value], or [Date, value, value] for two lines on one
// scale. opts.lines then names them, and opts.value(value, n) is told which line it is for.
function trend(box, name, points, opts) {
  box.textContent = "";
  if (points.length < 2) { noChart(box, "Not enough history yet: a point is added after every hourly sync."); return; }
  var lo = Infinity, hi = -Infinity;
  points.forEach(function (p) { p.slice(1).forEach(function (v) { lo = Math.min(lo, v); hi = Math.max(hi, v); }); });
  var pad = (hi - lo) * 0.1 || Math.max(1, hi * 0.05), w0 = Math.max(240, box.clientWidth);
  var t0 = points[0][0].getTime(), t1 = points[points.length - 1][0].getTime();
  var xs = function (t) { return PAD.left + (t - t0) / (t1 - t0) * (w0 - PAD.left - PAD.right); };
  // A point shares its day with another (the recent hourly ones): show its time as well
  var seen = {};
  points.forEach(function (p) { var k = day(p[0]); seen[k] = (seen[k] || 0) + 1; });
  var at = function (d) { return seen[day(d)] > 1 ? day(d) + " " + hm(d) : day(d); };
  var yt = ticks(Math.max(0, lo - pad), hi + pad, opts.bytes);
  var f = frame(box, name, yt, opts.bytes ? sizeAxis(yt) : opts.axis,
    [[PAD.left, at(points[0][0]), "start"], [w0 - PAD.right, at(points[points.length - 1][0]), "end"]]);
  var lines = points[0].slice(1).map(function (_, n) {
    return points.map(function (p) { return [xs(p[0].getTime()), f.y(p[n + 1])]; });
  });
  var xy = lines[0], newest = points[points.length - 1];
  var paths = lines.map(function (l) {
    return l.map(function (q, i) { return (i ? "L" : "M") + q[0].toFixed(1) + "," + q[1].toFixed(1); }).join("");
  });
  if (lines.length === 1)
    f.root.append(svg("path", { class: "wash", d: paths[0] + "L" + xy[xy.length - 1][0] + "," + f.base + "L" + xy[0][0] + "," + f.base + "Z" }));
  var cross = svg("line", { class: "cross", y1: PAD.top, y2: f.base, visibility: "hidden" });
  f.root.append(cross);
  var second = function (n) { return n ? " second" : ""; };
  paths.forEach(function (d, n) { f.root.append(svg("path", { class: "trend" + second(n), d: d })); });
  lines.forEach(function (l, n) {
    f.root.append(svg("circle", { class: "dot" + second(n), r: 4, cx: l[l.length - 1][0], cy: l[l.length - 1][1] }));
  });
  var dots = lines.map(function (l, n) { return svg("circle", { class: "dot" + second(n), r: 4, visibility: "hidden" }); });
  dots.forEach(function (d) { f.root.append(d); });
  if (opts.lines) {
    var legend = el("p", { class: "legend" });
    opts.lines.forEach(function (l, n) { legend.append(el("span", { class: second(n).trim() || null, text: l + ": " + num(newest[n + 1]) })); });
    box.append(legend);
  }
  interact(f.root, points.length, function (x) {
    var px = x / box.clientWidth * f.w, best = 0;
    xy.forEach(function (q, i) { if (Math.abs(q[0] - px) < Math.abs(xy[best][0] - px)) best = i; });
    return best;
  }, function (i) {
    cross.setAttribute("x1", xy[i][0]); cross.setAttribute("x2", xy[i][0]); cross.setAttribute("visibility", "visible");
    dots.forEach(function (d, n) {
      d.setAttribute("cx", lines[n][i][0]); d.setAttribute("cy", lines[n][i][1]); d.setAttribute("visibility", "visible");
    });
    return [dots[0], points[i].slice(1).map(opts.value).join(" · "), at(points[i][0]) + " " + zone(points[i][0])];
  }, function () { cross.setAttribute("visibility", "hidden"); dots.forEach(function (d) { d.setAttribute("visibility", "hidden"); }); });
  box.append(f.root);
  table(box, ["Day"].concat(opts.lines || opts.head), points.map(function (p) {
    return [at(p[0])].concat(p.slice(1).map(opts.lines ? num : opts.value));
  }));
}

// Bars like the git hosts list: a label, a number and a bar for each
function bars(id, items, label, value, empty) {
  var box = document.getElementById(id), top = (items || []).reduce(function (m, h) { return Math.max(m, value(h)); }, 0);
  box.textContent = "";
  (items || []).forEach(function (h) {
    var fillBar = el("i");
    fillBar.style.width = (top ? 100 * value(h) / top : 0) + "%";   // CSSOM, allowed by the CSP
    box.append(el("li", null, el("div", { class: "row" }, el("span", { text: label(h) }), el("span", { text: num(value(h)) })),
      el("div", { class: "bar" }, fillBar)));
  });
  if (!top) box.append(el("li", { class: "muted", text: empty }));
}

// How many days the charts show: STATS_CHART_DAYS (7 unless set), no more than the site
// keeps (STATS_HISTORY_DAYS). data.json's history.days says, and holds nothing older.
var DAYS = 7;
function lastDays() { return DAYS === 1 ? "the last 24 hours" : "the last " + DAYS + " days"; }

function charts() {
  var h = data.history || {}, now = new Date(date(data.generated).getTime());
  var from = now.getTime() - DAYS * 86400000;
  ["repos-hint", "size-hint", "blocked-hint"].forEach(function (id) {
    var p = document.getElementById(id);
    p.textContent = p.textContent.replace(/, over .*$/, ", over " + lastDays() + ".");
  });

  // New commits: by the hour for a day or two, else in whole days of the chosen time zone.
  // No column goes back before the oldest line of the history.
  var start = Math.max(h.since || 0, h.first || 0, Math.floor((from - 86400000) / 1000)) * 1000;
  var hourly = DAYS <= 2, keys = [], seen = {}, per = {}, label = {};
  var key = function (t) { return hourly ? String(Math.floor(t / 3600000)) : day(new Date(t)); };
  for (var t = Math.floor(start / 3600000) * 3600000; t <= now.getTime(); t += 3600000) {
    var k = key(t);
    if (!seen[k]) { seen[k] = 1; keys.push(k); label[k] = hourly ? day(new Date(t)) + " " + hm(new Date(t)) : k; }
  }
  keys = keys.slice(hourly ? -DAYS * 24 : -DAYS);
  (h.commits || []).forEach(function (c) { var k = key(c[0] * 1000); per[k] = (per[k] || 0) + c[1]; });
  var box = document.getElementById("commits-chart");
  document.getElementById("commits-hint").textContent =
    (hourly ? "Each hour" : "Each day") + " (in " + zone(now) + "), over " + lastDays() + ".";
  if (keys.length) {
    var ends = function (k) { return hourly ? label[k].slice(5) : k.slice(5); };
    columns(box, "New commits backed up each " + (hourly ? "hour" : "day"), keys.map(function (k) { return [k, per[k] || 0, label[k]]; }), {
      first: ends(keys[0]), last: ends(keys[keys.length - 1]), head: [hourly ? "Hour" : "Day", "New commits"],
      value: function (p) { return count(p[1], "commit", "commits"); }
    });
  } else noChart(box, "Nothing yet.");

  // Failed repos: every sync for up to a week, else the most that failed in one sync each
  // day (a column for each hourly sync would be too thin to see)
  box = document.getElementById("runs-chart");
  var runs = (h.runs || []).filter(function (r) { return r[0] * 1000 >= from; }), each = DAYS <= 7;
  document.getElementById("runs-hint").textContent = (each ? "Repos a sync could not update" :
    "The most repos one sync could not update, each day") + ", over " + lastDays() + ". Most often their git host was down for a while.";
  if (runs.length) {
    var points, tick = function (r) { var d = date(r[0]); return DAYS <= 2 ? short(d) + " " + hm(d) : short(d); };
    var first = tick(runs[0]), last = tick(runs[runs.length - 1]);
    if (each) {
      points = runs.map(function (r) { var d = date(r[0]); return [d, r[2], stamp(d) + ", " + num(r[1]) + " checked"]; });
    } else {
      var days = {}, order = [];
      runs.forEach(function (r) {
        var k = day(date(r[0]));
        if (!days[k]) { days[k] = [k, 0, 0]; order.push(k); }
        days[k][1] = Math.max(days[k][1], r[2]);
        days[k][2]++;
      });
      // Whole days, as the commits chart: the first day is cut off part way through
      points = order.slice(-DAYS).map(function (k) { var x = days[k]; return [k, x[1], k + ", " + count(x[2], "sync", "syncs")]; });
      first = points[0][0].slice(5);
      last = points[points.length - 1][0].slice(5);
    }
    columns(box, "Failed repos in each " + (each ? "sync" : "day"), points, {
      bad: true, first: first, last: last, head: [each ? "Sync" : "Day", each ? "Failed" : "Most failed in one sync"],
      value: function (p) { return count(p[1], "failed", "failed"); }
    });
  } else noChart(box, "No sync recorded in " + lastDays() + ": one is added after every hourly sync.");

  var growth = (h.growth || []).filter(function (g) { return g[0] * 1000 >= from; })
    .map(function (g) { return [date(g[0]), g[1], g[2]]; });
  trend(document.getElementById("repos-chart"), "Repositories backed up", growth.map(function (g) { return [g[0], g[1]]; }), {
    axis: compact, head: "Repositories", value: function (v) { return count(v, "repository", "repositories"); }
  });
  trend(document.getElementById("size-chart"), "Size mirrored", growth.filter(function (g) { return g[2] != null; })
    .map(function (g) { return [g[0], g[2]]; }), { bytes: true, axis: size, head: "Size", value: size });

  trend(document.getElementById("blocked-chart"), "Blocked repos and owners", (h.blocked || [])
    .filter(function (b) { return b[0] * 1000 >= from; }).map(function (b) { return [date(b[0]), b[1], b[2]]; }), {
    axis: compact, lines: ["Blocked repos", "Blocked owners"],
    value: function (v, n) { return n ? count(v, "owner", "owners") : count(v, "repo", "repos"); }
  });

  bars("ages", data.ages, function (a) { return a.label; }, function (a) { return a.repos; }, "Nothing yet.");
  bars("sizes", data.sizes, function (a) { return a.label; }, function (a) { return a.repos; }, "No sizes yet: the sync measures each repo.");
}
var resized = null, lastWidth = 0;
window.addEventListener("resize", function () {
  clearTimeout(resized);
  resized = setTimeout(function () {
    if (data && document.body.clientWidth !== lastWidth) { lastWidth = document.body.clientWidth; charts(); }
  }, 150);
});

// --- The page ------------------------------------------------------------------------
var data = null;
function show() {
  var d = data, c = d.counts, s = d.size;
  // With several domains, one address for each: the one on this domain's git. subdomain, or else the first
  var cgits = typeof d.cgit === "string" ? d.cgit.split(" ") : [];
  var cgit = cgits.filter(function (u) { return u.indexOf("//git." + location.hostname + "/") > 0; })[0] || cgits[0] || "";
  if (/^(https?:\/\/|\/)/.test(cgit)) CGIT = cgit.replace(/\/?$/, "/");
  document.getElementById("cgit-link").href = CGIT;
  var gen = date(d.generated);
  var up = document.getElementById("updated");
  up.textContent = "Updated " + ago(gen);
  up.title = "Made " + stamp(gen) + ", after each hourly sync";

  // Tiles
  var run = d.sync && d.sync.run, why = " (the list and the reasons are at /blocklist.txt)";
  var tiles = [
    [num(c.repos), "repositories", c.listed != null && c.listed !== c.repos ? num(c.listed) + " listed to mirror" : null],
    [size(s.code != null ? s.code + (s.releases || 0) : null), s.releases ? "mirrored, code + releases" : "mirrored",
      s.code != null ? "Code " + size(s.code) + (s.releases ? ", release files " + size(s.releases) : "") +
        (s.attic ? "; " + size(s.attic) + " of retired copies waiting in the attic" : "") : null],
    [d.sync && d.sync.last ? ago(date(d.sync.last)) : "–", "last sync", d.sync && d.sync.last ? stamp(date(d.sync.last)) : null],
    [run ? num(run.failed) : "–", "failed in the last sync", "Repos the last sync could not update. Many git hosts are often down for a while; they are tried again every hour.", run && run.failed ? "bad" : null],
    [num(c.gone), "inaccessible on their git host", num(c.preserved) + " of them were backed up before that and are still here"],
    // Not in data.json written before these were counted: shown after the next hourly run
    c.blocked_repos != null ? [num(c.blocked_repos), "blocked repos", "Repos blocked by name, never mirrored here" + why] : null,
    c.blocked_owners != null ? [num(c.blocked_owners), "blocked owners", "Users and organizations whose repos are all blocked" + why] : null,
    c.blocked_hosts != null ? [num(c.blocked_hosts), "blocked git hosts", "Git hosts whose repos are all blocked" + why] : null,
    [num(c.owners), "owners"],
    [num(c.hosts != null ? c.hosts : (d.hosts || []).length), "git hosts watched", "Hosts the listed repos come from"],
    [num(c.branches), "branches"],
    [num(c.tags), "tags"],
    [num(c.pulls), "pull requests"],
    [num(c.wikis), "wikis"],
    [num(c.kept), "rewritten versions kept", "Branches and tags upstream force-pushed over or deleted, kept here"],
  ];
  if (s.release_files) tiles.push([num(s.release_files), "release files", size(s.releases)]);
  var box = document.getElementById("tiles");
  box.textContent = "";
  tiles.forEach(function (t) {
    if (!t) return;
    box.append(el("div", { title: t[2] || null, class: t[3] || null }, el("b", { text: t[0] }), el("span", { text: t[1] })));
  });

  // Latest commit
  var l = d.latest;
  document.getElementById("latest").hidden = !l;
  if (l) {
    document.getElementById("latest-subject").textContent = l.subject || "(no message)";
    var f = document.getElementById("latest-facts");
    f.textContent = "";
    f.append(el("span", null, "in ", repoLink(l.repo)),
      el("span", null, "on ", el("b", { text: l.branch })),
      l.author ? el("span", null, "by ", el("b", { text: l.author })) : null,
      el("span", null, when(l.t)),
      el("span", null, el("a", { href: repoHref(l.repo, "commit/?id=" + encodeURIComponent(l.oid)) }, el("code", { text: l.oid.slice(0, 10) }))));
  }

  // Last sync
  var states = { ok: ["All synced", "good"], problems: ["Synced", "good"], running: ["Running now", "good"],
                 stopped: ["Stopped early: the disk is nearly full", "bad"], interrupted: ["Interrupted", "caution"] };
  var rows = [];
  if (run) {
    var st = states[run.state] || [run.state || "–"];
    if (run.state === "problems" && !run.ok) st = ["Failed: no repository could be updated", "bad"];
    rows.push(["Result", st[0], st[1]]);
    var a = date(run.started), b = date(run.finished);
    rows.push(["Started", when(run.started)]);
    if (b) rows.push(["Took", took(Math.max(0, Math.round((b - a) / 1000)))]);
    rows.push(["Checked", num(run.total)]);
    rows.push(["Up to date", num(run.ok)]);
    rows.push(["Failed", num(run.failed), run.failed ? "bad" : null]);
    if (run.waiting) rows.push(["Waiting: host didn't answer", num(run.waiting), "caution"]);
    if (run.skipped) rows.push(["Not checked", num(run.skipped), "caution"]);
  }
  if (d.sync && d.sync.next) rows.push(["Next sync", el("span", { text: soon(date(d.sync.next)), title: stamp(date(d.sync.next)) })]);
  if (d.torrent && d.torrent.last) rows.push(["Latest torrent", when(d.torrent.last)]);
  if (!rows.length) rows.push(["", "No sync has finished yet"]);
  kv("sync", rows);

  // Activity
  var ac = d.active || {}, fe = d.fetched || {};
  kv("activity", [
    ["New commits backed up, 24 h", num(fe.day)],
    ["New commits backed up, 7 days", num(fe.week)],
    ["Repos with commits in the last 24 h", num(ac.day)],
    ["… in the last 7 days", num(ac.week)],
    ["… in the last 30 days", num(ac.month)],
    ["… in the last year", num(ac.year)],
  ]);

  fill("added", d.added, function (r) { return item(repoLink(r.repo), null, when(r.t)); });
  fill("removed", d.removed, function (r) {
    var name = r.kept ? repoLink(r.repo) : el("span", { text: r.repo });
    var sub = r.into ? el("span", null, "folded into ", repoLink(r.into)) : r.kept ? "last backup kept" : null;
    return item(name, sub, when(r.t));
  });
  fill("recent", d.recent, function (r) {
    return item(repoLink(r.repo), (r.subject || "") + " · " + r.branch, when(r.t));
  });
  fill("busiest", d.busiest, function (r) { return item(repoLink(r.repo, "log/"), null, count(r.commits, "commit", "commits")); },
    "No new commits this week.");
  fill("largest", d.largest, function (r) { return item(repoLink(r.repo), null, size(r.bytes)); });
  fill("lost", d.lost, function (r) {
    var name = r.kept ? repoLink(r.repo) : el("span", { text: r.repo });
    return item(name, r.cause + (r.kept ? " · backup kept" : " · never backed up"), when(r.t));
  }, "None.");

  bars("hosts", d.hosts, function (h) { return h.host; }, function (h) { return h.repos; }, "Nothing listed yet.");
}

function load() {
  fetch("data.json", { cache: "no-cache" }).then(function (r) {
    if (r.status === 404) return null;
    if (!r.ok) throw new Error(r.status);
    return r.json();
  }).then(function (d) {
    document.getElementById("loading").hidden = true;
    if (!d || !d.counts) { document.getElementById("none").hidden = false; return; }
    data = d;
    var sent = Math.round(Number((d.history || {}).days));
    DAYS = sent >= 1 ? sent : 7;
    show();
    document.getElementById("page").hidden = false;
    lastWidth = document.body.clientWidth;
    charts();   // once the page is shown, so the charts can measure their boxes
  }).catch(function (e) {
    var p = document.getElementById("loading");
    p.classList.remove("busy");
    p.textContent = "Could not load the stats (" + e.message + "). Try again in a moment.";
  });
}

// The site's banner (gitreflector-admin banner): a note across the top of every page.
// Its × hides it in this browser until a new one is put up.
function siteBanner() {
  fetch("/torrents/banner.json", { cache: "no-store" }).then(function (r) { return r.ok ? r.json() : null; }).then(function (b) {
    if (!b || !b.text) return;
    var key = "gitreflector.banner-hidden";
    try { if (localStorage.getItem(key) === String(b.set)) return; } catch (e) {}
    var box = el("div", { class: "site-banner" + (b.tone === "warning" ? " warning" : ""), role: "note" }, el("span", { text: b.text }));
    var link = b.link || "";
    if (link.indexOf("https://") === 0 || link.indexOf("http://") === 0 || link.charAt(0) === "/") box.append(el("a", { href: link, text: "More" }));
    var x = el("button", { type: "button", text: "×", title: "Hide this note", "aria-label": "Hide this note" });
    x.addEventListener("click", function () {
      box.remove();
      try { localStorage.setItem(key, String(b.set)); } catch (e) {}
    });
    box.append(x);
    document.body.insertBefore(box, document.body.firstChild);
  }).catch(function () {});
}

// The toggle: UTC or local time, for this page and every other page of the site
var pick = document.getElementById("timepick");
function pressed() {
  pick.querySelectorAll("button").forEach(function (b) {
    b.setAttribute("aria-pressed", String((b.dataset.time === "local") === LOCAL));
  });
}
pick.addEventListener("click", function (e) {
  var b = e.target.closest("button");
  if (!b) return;
  LOCAL = b.dataset.time === "local";
  try {
    localStorage.setItem("gitreflector.time", LOCAL ? "local" : "utc");
    localStorage.removeItem("tree.zone");
  } catch (e) {}
  pressed();
  if (data) { show(); charts(); }
});
pressed();
pick.hidden = false;

// The range picker is gone: forget the choice it kept
try { localStorage.removeItem("gitreflector.stats-days"); } catch (e) {}

siteBanner();
load();
