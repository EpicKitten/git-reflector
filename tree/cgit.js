// git-reflector's additions to cgit's pages, loaded on every one (head-include in
// /etc/cgitrc, written by gitreflector-tree). cgit's pages work without it; this adds:
//   - times in UTC or local time, the site-wide choice made on the homepage
//     (localStorage gitreflector.time), each labelled with its zone
//   - menus that apply themselves again (the branch menu, the diff options): cgit does that
//     with inline scripts, which the site's Content-Security-Policy blocks
//   - lines picked from a file's line numbers: click one, shift-click another for a range;
//     the address (#n10-n20) can be shared
//   - copy buttons beside clone addresses and a commit's hash
//   - a sources tab on every repo: where it is mirrored from, and what its extra sources
//     have (refs/sources/), as cgit lists only the repo's own branches and tags
//   - a links tab on every repo: the web addresses in its files, by kind
//   - a strings tab on every repo: the readable text in its programs or in every file, to
//     search (cgit-strings.js, loaded when the tab is opened)
//   - an archive tab on every repo: its page in the repo archive (/archive/). Left out
//     when the archive is off (data-no-archive on this script)
//   - a line on each of a repo's tabs that says what is there, shown on hover
"use strict";
(() => {
  const here = document.currentScript?.src;   // cgit may have a cgit.js of its own on the page
  const stringsVersion = document.currentScript?.dataset.strings || "";
  const archiveOff = document.currentScript?.hasAttribute("data-no-archive");
  const root = document.getElementById("cgit");
  if (!root) return;

  // --- Times ----------------------------------------------------------------------
  // cgit writes times as "2026-12-12 10:00:00 +0100" (in the author's zone on commit pages,
  // in UTC elsewhere), in a span's title beside a relative age ("3 hours"), or as text.
  const ISO = /(\d{4})-(\d\d)-(\d\d) (\d\d):(\d\d):(\d\d) ([+-])(\d\d)(\d\d)/;
  const ISO_ALL = new RegExp(ISO.source, "g");
  const DAY = /^\d{4}-\d\d-\d\d$/;
  const timePref = () => { try { return localStorage.getItem("gitreflector.time") === "local" ? "local" : "utc"; } catch { return "utc"; } };
  function parse(m) {
    const off = (m[7] === "-" ? -1 : 1) * (+m[8] * 60 + +m[9]);
    return new Date(Date.UTC(+m[1], m[2] - 1, +m[3], +m[4], +m[5], +m[6]) - off * 60000);
  }
  function parts(date, local) {
    const f = new Intl.DateTimeFormat("en-CA", { timeZone: local ? undefined : "UTC", year: "numeric", month: "2-digit",
      day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit", hourCycle: "h23" });
    const p = Object.fromEntries(f.formatToParts(date).map((x) => [x.type, x.value]));
    let zone = "UTC";
    if (local) {
      const z = new Intl.DateTimeFormat(undefined, { timeZoneName: "short" }).formatToParts(date).find((x) => x.type === "timeZoneName");
      zone = z ? z.value : "local time";
    }
    return { day: `${p.year}-${p.month}-${p.day}`, time: `${p.hour}:${p.minute}:${p.second}`, zone };
  }
  const full = (date, local) => { const p = parts(date, local); return `${p.day} ${p.time} ${p.zone}`; };

  // Each place keeps what cgit wrote (data-gr-*), so the times can be shown again when the
  // choice changes on another page
  function showTimes() {
    const local = timePref() === "local";
    for (const el of root.querySelectorAll("span[title]")) {
      const orig = el.dataset.grTitle ?? el.title;
      const m = ISO.exec(orig);
      if (!m || m[0] !== orig.trim()) continue;
      el.dataset.grTitle = orig;
      const date = parse(m);
      el.title = full(date, local);
      // Older ones show the date itself, in the zone cgit used: the day can differ
      const text = el.dataset.grText ?? el.textContent;
      if (DAY.test(text.trim())) {
        el.dataset.grText = text;
        el.textContent = parts(date, local).day;
      }
    }
    // The sources tab's own times
    for (const el of root.querySelectorAll(".gr-sources time")) el.textContent = full(new Date(el.dateTime), local);
    // Commit, tag and footer times written as text
    for (const box of root.querySelectorAll("table.commit-info td, div.footer")) {
      const walker = document.createTreeWalker(box, NodeFilter.SHOW_TEXT);
      const nodes = [];
      while (walker.nextNode()) nodes.push(walker.currentNode);
      for (const node of nodes) {
        const host = node.parentElement;
        if (host.classList.contains("gr-time")) {
          node.textContent = full(new Date(+host.dataset.grUt), local);
          continue;
        }
        if (!ISO.test(node.textContent)) continue;
        const frag = document.createDocumentFragment();
        let at = 0;
        for (const m of node.textContent.matchAll(ISO_ALL)) {
          frag.append(node.textContent.slice(at, m.index));
          const span = document.createElement("span");
          span.className = "gr-time";
          span.dataset.grUt = String(parse(m).getTime());
          span.title = `As written: ${m[0]}`;
          span.textContent = full(parse(m), local);
          frag.append(span);
          at = m.index + m[0].length;
        }
        frag.append(node.textContent.slice(at));
        node.replaceWith(frag);
      }
    }
  }
  showTimes();
  addEventListener("storage", (e) => { if (e.key === "gitreflector.time") showTimes(); });

  // --- Menus that submit their form --------------------------------------------------
  for (const el of root.querySelectorAll("[onchange]")) {
    if (el.getAttribute("onchange").replace(/\s/g, "") !== "this.form.submit();" || !el.form) continue;
    el.removeAttribute("onchange");
    el.addEventListener("change", () => el.form.submit());
  }

  // --- Lines picked in a file -------------------------------------------------------
  const blob = root.querySelector("table.blob");
  const numbers = blob && blob.querySelector("td.linenumbers");
  const lines = blob && blob.querySelector("td.lines");
  if (numbers && lines) {
    numbers.title = "Click a line number to link to it; shift-click another to pick the lines between";
    const band = document.createElement("div");
    band.className = "gr-pick";
    band.hidden = true;
    lines.prepend(band);
    const anchor = (n) => document.getElementById(`n${n}`);
    const picked = () => {
      const m = /^#n(\d+)(?:-n?(\d+))?$/.exec(location.hash);
      if (!m) return null;
      const a = +m[1], b = m[2] ? +m[2] : a;
      return [Math.min(a, b), Math.max(a, b)];
    };
    let last = null;
    function draw(scroll) {
      const range = picked();
      const first = range && anchor(range[0]), end = range && anchor(range[1]);
      if (!first || !end) { band.hidden = true; return; }
      last = range[0] === range[1] ? range[0] : last ?? range[0];
      const box = lines.getBoundingClientRect();
      const top = first.getBoundingClientRect().top - box.top;
      band.style.top = `${top}px`;
      band.style.height = `${end.getBoundingClientRect().bottom - box.top - top}px`;
      band.hidden = false;
      // The browser scrolls to #n10 itself, but not to a range: there is no element n10-n20
      if (scroll && range[0] !== range[1]) first.scrollIntoView({ block: "center" });
    }
    numbers.addEventListener("click", (e) => {
      const a = e.target.closest("a[id^='n']");
      if (!a) return;
      const n = +a.id.slice(1);
      if (e.shiftKey && last != null && last !== n) {
        e.preventDefault();
        history.replaceState(null, "", `#n${Math.min(last, n)}-n${Math.max(last, n)}`);
        draw(false);
      } else {
        last = n;
      }
    });
    addEventListener("hashchange", () => draw(true));
    addEventListener("resize", () => draw(false));
    draw(true);
  }

  // --- Copy buttons -----------------------------------------------------------------
  async function copyText(text, button) {
    let ok = false;
    try {
      await navigator.clipboard.writeText(text);
      ok = true;
    } catch {
      // No clipboard access (plain http, an old browser): copy from a hidden text box
      const box = document.createElement("textarea");
      box.value = text;
      box.setAttribute("readonly", "");
      box.style.position = "fixed";
      box.style.opacity = "0";
      document.body.append(box);
      box.select();
      try { ok = document.execCommand("copy"); } catch { ok = false; }
      box.remove();
    }
    button.textContent = ok ? "copied" : "could not copy";
    setTimeout(() => { button.textContent = "copy"; }, 1500);
  }
  function addCopy(after, text, label) {
    const button = document.createElement("button");
    button.type = "button";
    button.className = "gr-copy";
    button.textContent = "copy";
    button.setAttribute("aria-label", label);
    button.addEventListener("click", () => copyText(text, button));
    after.after(button);
  }
  for (const a of root.querySelectorAll("a[rel='vcs-git']")) addCopy(a, a.textContent.trim(), "Copy the clone address");
  const sha = root.querySelector("table.commit-info td.sha1 a, table.commit-info td.oid a");  // oid: cgit 1.3
  if (sha && /^[0-9a-f]{40,64}$/.test(sha.textContent.trim())) addCopy(sha, sha.textContent.trim(), "Copy the commit hash");

  // --- Sources ----------------------------------------------------------------------
  // A repo can be fetched from more addresses than its main one. Their branches and tags are
  // in the mirror under refs/sources/, and gitreflector-tree lists them every hour in a file
  // beside this script. cgit opens any ref that is named in full.
  const SOURCES = "refs/sources/";
  const now = new URLSearchParams(location.search).get("h") || "";
  if (now.startsWith(SOURCES)) {
    // The branch menu has no line for it, and would show another branch as picked
    const menu = root.querySelector("table#header select[name='h']");
    if (menu) menu.prepend(new Option(now.slice(SOURCES.length), now, true, true));
  }
  // The sources, links and strings tabs, on every page of every repo. cgit has no page for
  // them: each is the refs page with ?view=sources (or links, or strings), which cgit ignores,
  // and this puts the tab's own contents in place of the refs.
  const tabs = [...root.querySelectorAll("table.tabs a")];
  const refs = tabs.find((a) => a.textContent === "refs");
  const content = root.querySelector("div.content");
  if (refs && content) {
    const home = tabs.find((a) => a.textContent === "homepage");   // where the repo is mirrored from
    const to = new URL(refs.href);
    const base = to.pathname.replace(/refs\/.*$/, "");   // .../owner/repo/
    to.pathname = `${base}refs/`;
    const viewTab = (name) => {
      const a = document.createElement("a");
      to.searchParams.set("view", name);
      a.setAttribute("href", to.pathname + to.search);   // cgit.css marks a full address as another site's
      a.textContent = name;
      return a;
    };
    const tab = viewTab("sources"), links = viewTab("links"), strings = viewTab("strings");
    if (home) home.before(tab); else tabs.at(-1).after(tab);
    tab.after(links, strings);
    // The archive tab: the repo's releases, issues and pull requests in the repo archive.
    // A wiki has no page there: its tab opens its repo's. On git.<domain>, nginx sends
    // /archive/ to <domain>, and the browser keeps the #owner/repo.
    const repo = decodeURIComponent(base).split("/").slice(-3, -1).join("/");
    const archive = document.createElement("a");
    archive.setAttribute("href", `/archive/#${repo.replace(/\.wiki$/, "")}`);
    archive.textContent = "archive";
    if (!archiveOff) strings.after(archive);
    const shown = refs.classList.contains("active") ? new URLSearchParams(location.search).get("view") : null;
    const views = { sources: tab, links, strings };
    if (shown && Object.hasOwn(views, shown)) {
      refs.classList.remove("active");
      views[shown].classList.add("active");
      // Picking a branch in the menu stays on this tab
      const form = root.querySelector("table#header select[name='h']")?.form;
      if (form) {
        const view = document.createElement("input");
        view.type = "hidden";
        view.name = "view";
        view.value = shown;
        form.append(view);
      }
      if (shown === "links") showLinks(repo, base);
      else if (shown === "strings") showStrings(repo, base);
      else showSources(repo, base, home?.href);
    }
  }
  // What each tab shows, as its hover text. Blame and stats are only there when cgitrc
  // turns them on; the list of repos has no tab named here.
  const TAB_HELP = {
    about: "The repo's README: what the project is, in its authors' words",
    summary: "An overview: branches, tags, the newest commits and the address to clone",
    refs: "Every branch and tag, with its newest commit",
    log: "The history: every commit on this branch, newest first",
    tree: "The files and folders on this branch",
    commit: "One commit: its message, author, date and the files it changed",
    diff: "The lines a commit added and removed",
    blame: "Who last changed each line of this file, and in which commit",
    stats: "How many commits each author made over time",
    sources: "Where this mirror gets the repo from, and when it last checked",
    links: "The web addresses in this repo's files: chats, social media, code, downloads and more",
    strings: "The readable text inside this repo's programs and other files, to search",
    archive: "Releases, issues and pull requests saved from the git host",
    homepage: "The original repo on its git host (another site)",
  };
  for (const a of root.querySelectorAll("table.tabs a")) {
    const name = a.textContent.trim();
    if (!a.title && Object.hasOwn(TAB_HELP, name)) a.title = TAB_HELP[name];
  }
  function el(tag, cls, ...inside) {
    const e = document.createElement(tag);
    if (cls) e.className = cls;
    e.append(...inside);
    return e;
  }
  async function showSources(repo, base, home) {
    content.replaceChildren();
    let list = null, times = null;
    try {
      const r = await fetch(new URL("cgit-sources.json", here));
      // No file yet (404): no repo has extra sources that are known of
      const all = r.ok ? await r.json() : r.status === 404 ? {} : null;
      if (all) {
        list = Object.hasOwn(all, repo) ? all[repo] : [];
        if (all.main && Object.hasOwn(all.main, repo)) times = all.main[repo];
      }
    } catch { /* no answer: said on the page */ }
    content.append(sourceList(list, times, base, home));
    showTimes();
  }
  // list: the repo's extra sources, or null when they could not be read. times: when its main
  // one was last checked and updated, or null when that is not known
  function sourceList(list, times, base, home) {
    // [checked, updated (0: not known), "gone" or "failed" when the last check didn't work]
    const timesOf = (t) => {
      const at = (sec) => {
        if (!sec) return "not known yet";
        const e = el("time");
        e.dateTime = new Date(sec * 1000).toISOString();   // showTimes writes the text
        return e;
      };
      const checked = el("span", "", "Last checked: ", at(t[0]));
      if (t[2] === "gone") checked.append(" (it was gone: deleted, made private or taken down)");
      if (t[2] === "failed") checked.append(" (it could not be fetched)");
      const updated = el("span", "", "Last updated: ", at(t[1]));
      updated.title = "When this mirror last found something new there";
      return el("p", "gr-times", checked, updated);
    };
    const box = el("section", "gr-sources", el("h3", "", "Main source"));
    if (home) {
      const a = el("a", "", home);
      a.href = home;
      box.append(el("p", "gr-from", a), el("p", "", "This repo's own branches and tags come from here."));
    } else {
      box.append(el("p", "", "No web address is listed for this repo."));
    }
    if (times) box.append(timesOf(times));
    box.append(el("h3", "", "Other sources"), el("p", "", !list ? "The list of other sources could not be loaded. Reload the page to try again."
      : list.length ? "This repo is, or was, also fetched from these addresses. Their work is kept apart from the repo's own branches, and may be older or different."
        : "None: nothing has been fetched for this repo from another address."));
    for (const s of list || []) {
      box.append(el("h4", "", s.from));
      if (s.t) box.append(timesOf(s.t));   // none: not followed any more
      for (const [kind, label, count] of [["heads", "Branches", s.n[0]], ["tags", "Tags", s.n[1]]]) {
        if (!count) continue;
        const row = el("p", "gr-refs", el("span", "", `${label}: `));
        for (const name of s[kind]) {
          const a = el("a", kind === "heads" ? "branch-deco" : "tag-deco", name);
          a.href = `${base}log/?h=${encodeURIComponent(`${SOURCES}${s.from}/${kind}/${name}`).replaceAll("%2F", "/")}`;
          row.append(a, " ");
        }
        if (count > s[kind].length) row.append(el("span", "", `and ${count - s[kind].length} older`));
        box.append(row);
      }
    }
    return box;
  }

  // --- Strings ----------------------------------------------------------------------
  function showStrings(repo, base) {
    content.replaceChildren();
    const script = document.createElement("script");
    script.src = new URL(`cgit-strings.js?v=${stringsVersion}`, here);
    script.addEventListener("load", () => window.gitreflectorStrings({ content, repo, base, here, version: stringsVersion, el, copyText }));
    script.addEventListener("error", () => content.append(el("p", "", "This tab could not be loaded. Reload the page to try again.")));
    document.head.append(script);
  }

  // --- Links ------------------------------------------------------------------------
  // The web addresses in the repo's files, which gitreflector-tree lists after each sync in a
  // file per repo beside this script. In the order they are shown:
  const LINK_KINDS = {
    chat: "Chat and communities",
    social: "Social media and video",
    donate: "Donations",
    web: "Websites",
    code: "Code and git hosts",
    download: "Downloads and packages",
    image: "Images and badges",
  };
  const OPEN_UP_TO = 100;   // a longer list starts closed
  async function showLinks(repo, base) {
    content.replaceChildren();
    let data = null, missing = false;
    try {
      const r = await fetch(new URL(`cgit-links/${repo}.json`, here));
      if (r.ok) data = await r.json(); else missing = r.status === 404;
    } catch { /* no answer: said on the page */ }
    content.append(linkList(data, missing, base));
  }
  // data: {at: the commit that was read, cut: whether that stopped before the end, links:
  // {kind: {n: how many, list: [[address, file, line, in how many files]]}}}, or null
  function linkList(data, missing, base) {
    const box = el("section", "gr-links");
    if (!data) {
      box.append(el("p", "", missing ? "The links in this repo have not been listed yet. That happens after an hourly sync; a repo with no files has none."
        : "The list of links could not be loaded. Reload the page to try again."));
      return box;
    }
    const kinds = Object.keys(LINK_KINDS).filter((k) => data.links[k]?.list.length);
    const commit = el("a", "", data.at.slice(0, 10));
    commit.href = `${base}commit/?id=${data.at}`;
    if (!kinds.length) {
      box.append(el("p", "", "No links were found in the files of this repo's default branch, as of commit ", commit, "."));
      return box;
    }
    box.append(el("p", "", "The web addresses in the files of this repo's default branch, as of commit ", commit,
      ". They are the repo's own, not this site's, and nobody has checked them: some may be dead, out of date or harmful. Email addresses, links with passwords or keys in them and package managers' lock files are left out."));
    if (data.cut) box.append(el("p", "", "This repo is very large, so only part of it was read. There may be more links."));
    const jump = el("p", "gr-kinds");
    box.append(jump);
    for (const kind of kinds) {
      const { n, list } = data.links[kind];
      const part = el("details", "", el("summary", "", LINK_KINDS[kind], " ", el("span", "", n.toLocaleString("en-US"))));
      part.id = `links-${kind}`;
      part.open = list.length <= OPEN_UP_TO;
      const to = el("a", "", LINK_KINDS[kind]);
      to.href = `#${part.id}`;
      to.addEventListener("click", () => { part.open = true; });
      jump.append(el("span", "", to, ` ${n.toLocaleString("en-US")}`), " ");
      if (n > list.length) part.append(el("p", "", `${list.length.toLocaleString("en-US")} of them are listed here, those in the repo's README and other documents first.`));
      const items = el("ul");
      for (const [url, file, line, files] of list) {
        // Only kinds of address that open a page or a chat program; anything else stays text
        const a = el(/^(https?|ircs?):\/\//.test(url) ? "a" : "span", "", url.replace(/^https?:\/\//, ""));
        if (a.tagName === "A") { a.href = url; a.rel = "nofollow noopener noreferrer"; }
        const at = el("a", "", `${file}:${line}`);
        at.href = `${base}tree/${file.split("/").map(encodeURIComponent).join("/")}?id=${data.at}#n${line}`;
        const where = el("span", "gr-where", "in ", at);
        if (files > 1) where.append(` and ${(files - 1).toLocaleString("en-US")} more ${files === 2 ? "file" : "files"}`);
        items.append(el("li", "", a, " ", where));
      }
      part.append(items);
      box.append(part);
    }
    return box;
  }
})();
