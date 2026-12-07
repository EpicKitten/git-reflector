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

// --- The page ------------------------------------------------------------------------
var data = null;
function show() {
  var d = data, c = d.counts, s = d.size;
  if (typeof d.cgit === "string" && /^(https?:\/\/|\/)/.test(d.cgit)) CGIT = d.cgit.replace(/\/?$/, "/");
  document.getElementById("cgit-link").href = CGIT;
  var gen = date(d.generated);
  var up = document.getElementById("updated");
  up.textContent = "Updated " + ago(gen);
  up.title = "Made " + stamp(gen) + ", after each hourly sync";

  // Tiles
  var run = d.sync && d.sync.run;
  var tiles = [
    [num(c.repos), "repositories", c.listed != null && c.listed !== c.repos ? num(c.listed) + " listed to mirror" : null],
    [size(s.code != null ? s.code + (s.releases || 0) : null), s.releases ? "mirrored, code + releases" : "mirrored",
      s.code != null ? "Code " + size(s.code) + (s.releases ? ", release files " + size(s.releases) : "") +
        (s.attic ? "; " + size(s.attic) + " of retired copies waiting in the attic" : "") : null],
    [d.sync && d.sync.last ? ago(date(d.sync.last)) : "–", "last sync", d.sync && d.sync.last ? stamp(date(d.sync.last)) : null],
    [run ? num(run.failed) : "–", "failed in the last sync", "Repos the last sync could not update. Many git hosts are often down for a while; they are tried again every hour.", run && run.failed ? "bad" : null],
    [num(c.gone), "inaccessible on their git host", num(c.preserved) + " of them were backed up before that and are still here"],
    [num(c.owners), "owners"],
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

  var hosts = document.getElementById("hosts"), top = (d.hosts || []).reduce(function (m, h) { return Math.max(m, h.repos); }, 0);
  hosts.textContent = "";
  (d.hosts || []).forEach(function (h) {
    var fillBar = el("i");
    fillBar.style.width = (top ? 100 * h.repos / top : 0) + "%";   // CSSOM, allowed by the CSP
    hosts.append(el("li", null, el("div", { class: "row" }, el("span", { text: h.host }), el("span", { text: num(h.repos) })),
      el("div", { class: "bar" }, fillBar)));
  });
  if (!(d.hosts || []).length) hosts.append(el("li", { class: "muted", text: "Nothing listed yet." }));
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
    show();
    document.getElementById("page").hidden = false;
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
  if (data) show();
});
pressed();
pick.hidden = false;

siteBanner();
load();
