// The strings tab on a repo's cgit pages, loaded by cgit.js when that tab is opened: the
// readable text in the repo's programs, its other binary files, or every file, to search.
// The browser does the work: it gets the files from cgit's own /plain/ pages, slowly enough
// for the server, and a thread of its own (cgit-strings-worker.js) finds and filters the
// text. Nothing in a file is run, and what is searched for never leaves the browser.
"use strict";
window.gitreflectorStrings = async ({ content, repo, base, here, version, el, copyText }) => {
  const FILE_MAX = 64 << 20;    // a file over this is left out
  const READ_MAX = 256 << 20, FILES_MAX = 2000;   // and one reading takes at most this much
  const PAUSE = 260;            // ms between two files: nginx allows a visitor 5 pages a second
  const AT_ONCE = 3, PAGE = 500, TOO_LONG = 20_000;
  const PROGRAM = /\.(exe|dll|asi|sys|scr|ocx|drv|efi|so(\.\d+)*|dylib|a|lib|o|obj|node|pyd|elf|bin|msi|jar|class|dex|apk|wasm|appimage|luac|pyc)$|(^|\/)[^./]+$/i;
  const num = (n) => n.toLocaleString("en-US");
  const size = (b) => b < 1024 ? `${b} bytes` : b < 1 << 20 ? `${(b / 1024).toFixed(0)} KB` : `${(b / (1 << 20)).toFixed(1)} MB`;
  const files = (n) => `${num(n)} ${n === 1 ? "file" : "files"}`;

  const box = el("section", "gr-strings");
  content.append(box);
  let data = null, missing = false;
  try {
    const r = await fetch(new URL(`cgit-files/${repo}.json`, here));
    if (r.ok) data = await r.json(); else missing = r.status === 404;
  } catch { /* no answer: said on the page */ }
  if (!data) {
    box.append(el("p", "", missing ? "The files in this repo have not been listed yet. That happens after an hourly sync; a repo with no files has none."
      : "The list of files could not be loaded. Reload the page to try again."));
    return;
  }
  const commit = el("a", "", data.at.slice(0, 10));
  commit.href = `${base}commit/?id=${data.at}`;
  box.append(el("p", "", "The readable text inside this repo's files, as of commit ", commit, " on its default branch. ",
    "Your browser reads the files; nothing in them is run."),
    el("p", "", "Finding nothing doesn't mean a program is safe: packed or encrypted ones hide their text. Don't visit addresses you find here unless you know them."));

  // --- What to read -----------------------------------------------------------------
  const bin = data.bin.map(([name, bytes]) => ({ name, bytes, program: true }));
  const all = [...bin, ...data.text.map(([name, bytes]) => ({ name, bytes, program: false }))];
  const scopes = {
    programs: ["Programs", bin.filter((f) => PROGRAM.test(f.name))],
    bin: ["All binary files", bin],
    all: ["Every file in the repo", all],
  };
  const option = (value, text) => new Option(text, value);
  const label = (text, field) => el("label", "", `${text} `, field);
  const check = (text, on, help) => {
    const field = el("input");
    field.type = "checkbox";
    field.checked = on;
    const l = el("label", "", field, ` ${text}`);
    l.title = help;
    return [l, field];
  };
  const button = (text, press) => {
    const b = el("button", "", text);
    b.type = "button";
    b.addEventListener("click", press);
    return b;
  };
  const scope = el("select"), one = el("select");
  for (const [key, [name, list]] of Object.entries(scopes)) {
    const o = option(key, `${name} (${num(list.length)}, ${size(list.reduce((n, f) => n + f.bytes, 0))})`);
    o.disabled = !list.length;
    scope.append(o);
  }
  scope.value = Object.keys(scopes).find((k) => scopes[k][1].length) || "all";
  const start = button("Read", () => read()), stop = button("Stop", () => halt?.abort());
  stop.hidden = true;
  const plan = el("p", "gr-plan");
  box.append(el("div", "gr-row", label("Look in", scope), label("File", one), start, stop), plan);

  let wanted = [], next = 0, halt = null;   // the files to read, and how many have been
  let cut = [];                             // the ones Stop broke off, read first the next time
  let source = [];                          // the files the text shown is from
  const batch = () => {   // the next files that fit in one reading
    let bytes = 0, n = next;
    while (n < wanted.length && n - next < FILES_MAX && (n === next || bytes + wanted[n].bytes <= READ_MAX)) bytes += wanted[n++].bytes;
    return { to: n, bytes };
  };
  const lasts = (n) => {
    const s = Math.ceil(n * PAUSE / 1000);
    return s < 10 ? "" : s < 90 ? `, about ${s} seconds` : `, about ${Math.round(s / 60)} minutes`;
  };
  function choose() {
    const list = scopes[scope.value][1];
    const picked = one.value === "" ? list : [list[+one.value]];
    wanted = picked.filter((f) => f.bytes <= FILE_MAX);
    next = 0;
    cut = [];
    const { to, bytes } = batch(), big = picked.length - wanted.length;
    const listed = data.bin.length + data.text.length, have = data.n[0] + data.n[1];
    plan.textContent = !picked.length ? "There are no files here."
      : `${to < wanted.length ? `The first ${num(to)} of ${files(wanted.length)}` : files(wanted.length)}, ${size(bytes)} to download${lasts(to)}.`
        + (big ? ` ${files(big)} over ${size(FILE_MAX)} ${big === 1 ? "is" : "are"} left out.` : "")
        + (have > listed ? ` This repo has ${num(have)} files; ${num(listed)} are listed.` : "");
    start.textContent = "Read";
    start.disabled = !wanted.length;
  }
  function fillFiles() {
    const list = scopes[scope.value][1];
    one.replaceChildren(option("", "all of them"), ...list.slice(0, 1000).map((f, i) => option(String(i), `${f.name} (${size(f.bytes)})`)));
    choose();
  }
  scope.addEventListener("change", fillFiles);
  one.addEventListener("change", choose);

  // --- What to show -----------------------------------------------------------------
  const show = el("select");
  show.append(option("all", "All text"), option("both", "Host names and IP addresses"), option("hosts", "Host names"),
    option("ips", "IP addresses"), option("urls", "Web addresses"), option("own", "My own pattern (regex)"));
  const pattern = el("input", "gr-pattern");
  pattern.type = "text";
  pattern.spellcheck = false;
  pattern.autocomplete = "off";
  pattern.placeholder = "for example: discord|webhook|\\.onion";
  pattern.setAttribute("aria-label", "Pattern (regular expression)");
  const min = el("input", "gr-min");
  min.type = "number";
  min.min = 4;
  min.max = 1000;
  min.value = 4;
  const [uniqueLabel, unique] = check("Only unique", true, "Show each text once, with how often it is there");
  const [partLabel, part] = check("Only the part that matches", true, "Off: show the whole piece of text around it");
  const [caseLabel, nocase] = check("Ignore case", true, "Capital and small letters count as the same");
  const own = el("div", "gr-row", pattern, caseLabel);
  const hint = el("p", "", "Version numbers and codes inside certificates, such as 2.5.4.3, look just like IP addresses.");
  box.append(el("div", "gr-row", label("Show", show), label("At least", min), "letters", uniqueLabel, partLabel), own, hint);
  const status = el("p", "gr-status"), rows = el("ol"), more = button("Show more", () => { limit += PAGE; filter(); });
  const copyAll = button("copy", () => copyText(shown.map((r) => r[0]).join("\n"), copyAll));
  copyAll.className = "gr-copy";
  copyAll.setAttribute("aria-label", "Copy the text listed here");
  status.setAttribute("role", "status");
  const found = el("p", "gr-status", el("span"), copyAll);
  more.hidden = found.hidden = true;
  box.append(status, found, rows, more);

  // --- The thread that looks ----------------------------------------------------------
  let worker = null, got = [], waiting = new Map(), turn = 0, limit = PAGE, shown = [], clock = null, busy = false, again = false;
  function begin() {
    worker?.terminate();
    clearTimeout(clock);
    for (const done of waiting.values()) done();
    waiting = new Map();
    busy = again = false;
    worker = new Worker(new URL(`cgit-strings-worker.js?v=${version}`, here));
    worker.onmessage = ({ data: m }) => {
      if (m.added) { waiting.get(m.added)?.(); waiting.delete(m.added); return; }
      clearTimeout(clock);
      busy = false;
      if (again) filter(); else if (m.found === turn) draw(m);
    };
    worker.onerror = (e) => { e.preventDefault(); status.textContent = "Your browser could not start the search. Reload the page to try again."; };
  }
  // Gives the thread a file, and waits until it has found the text in it
  const give = (id, f, bytes) => new Promise((done) => {
    waiting.set(id, done);
    worker.postMessage({ add: id, program: f.program, bytes }, [bytes]);
  });
  function filter() {
    again = false;
    own.hidden = show.value !== "own";
    hint.hidden = show.value !== "ips" && show.value !== "both";
    partLabel.hidden = show.value === "all";
    if (!worker || !got.length) return;
    if (show.value === "own") {
      if (!pattern.value) { rows.replaceChildren(); found.hidden = more.hidden = true; return; }
      try { new RegExp(pattern.value); pattern.setCustomValidity(""); } catch (e) {
        pattern.setCustomValidity(e.message);
        say(`This pattern doesn't work: ${e.message}`);
        rows.replaceChildren();
        more.hidden = true;
        return;
      }
    }
    if (busy) { again = true; return; }   // it answers one question at a time; the last one counts
    busy = true;
    turn++;
    worker.postMessage({ find: { turn, show: show.value, pattern: pattern.value, nocase: nocase.checked, part: part.checked,
      unique: unique.checked, min: Math.max(4, +min.value || 4), limit } });
    clock = setTimeout(async () => {
      // Some patterns take forever on some text. Only stopping the thread stops one, so a new
      // one gets the files again, kept for this
      say("This pattern takes too long, so the search was stopped. Try a simpler one.");
      rows.replaceChildren();
      more.hidden = true;
      begin();
      const mine = worker;
      for (const [id, f, blob] of got) {
        const bytes = await blob.arrayBuffer();
        if (worker !== mine) return;
        await give(id, f, bytes);
      }
    }, TOO_LONG);
  }
  const say = (text) => { found.hidden = false; copyAll.hidden = true; found.firstChild.textContent = `${text} `; };
  function draw(m) {
    if (m.error) { say(`The search failed: ${m.error}`); return; }
    shown = m.rows;
    say(!m.total ? "Nothing like that was found."
      : `${num(m.total)} ${unique.checked ? "different " : ""}found${m.total > m.rows.length ? `; the first ${num(m.rows.length)} are shown` : ""}.`);
    copyAll.hidden = !m.total;
    more.hidden = m.total <= m.rows.length;
    rows.replaceChildren(...m.rows.map(([text, file, at, times, inFiles]) => {
      const f = source[file];
      // Plain text on purpose, not a link: it can come from a harmful program
      const code = el("code", "", text.length > 600 ? `${text.slice(0, 600)} …` : text);
      const where = el("a", "", f.program ? `${f.name} at 0x${at.toString(16)}` : `${f.name}:${at}`);
      where.href = `${base}tree/${f.name.split("/").map(encodeURIComponent).join("/")}?id=${data.at}${f.program ? "" : `#n${at}`}`;
      const note = el("span", "gr-where", where);
      if (times > 1) note.append(`, ${num(times)} times${inFiles > 1 ? ` in ${files(inFiles)}` : ""}`);
      return el("li", "", code, " ", note);
    }));
  }

  // --- Reading the files ------------------------------------------------------------
  const wait = (ms, signal) => new Promise((done) => {
    const t = setTimeout(done, ms);
    signal.addEventListener("abort", () => { clearTimeout(t); done(); }, { once: true });
  });
  async function load(f, signal) {
    const url = `${base}plain/${f.name.split("/").map(encodeURIComponent).join("/")}?id=${data.at}`;
    for (let go = 0; go < 4; go++) {
      const r = await fetch(url, { signal });
      if (r.status === 503 || r.status === 429) { await wait(2000 * (go + 1), signal); continue; }   // too fast for the server
      const bytes = r.ok ? await r.arrayBuffer() : null;
      // Another size is another page: an error, or a check for bots
      return bytes && bytes.byteLength === f.bytes ? bytes : null;
    }
    return null;
  }
  async function read() {
    if (halt) return;
    if (next === 0) {
      begin();
      cut = [];
      got = [];
      source = wanted;
      limit = PAGE;
      rows.replaceChildren();
      found.hidden = more.hidden = true;
    }
    halt = new AbortController();
    const { signal } = halt, { to } = batch(), total = to - next + cut.length;
    start.hidden = true;
    stop.hidden = false;
    scope.disabled = one.disabled = true;
    let failed = 0, done = 0, slot = 0, drawn = Date.now();
    const readers = Array.from({ length: AT_ONCE }, async () => {
      while ((cut.length || next < to) && !signal.aborted) {
        const id = cut.length ? cut.shift() : next++, f = wanted[id];
        slot = Math.max(Date.now(), slot + PAUSE);
        await wait(slot - Date.now(), signal);
        if (signal.aborted) { cut.push(id); break; }
        try {
          const bytes = await load(f, signal);
          if (!bytes && signal.aborted) { cut.push(id); break; }
          if (bytes) {
            got.push([id + 1, f, new Blob([bytes])]);
            await give(id + 1, f, bytes);
          } else failed++;
        } catch {
          if (signal.aborted) { cut.push(id); break; }
          failed++;
        }
        done++;
        status.textContent = `Reading: ${num(done)} of ${files(total)}.`;
        if (Date.now() - drawn > 3000) { drawn = Date.now(); filter(); }   // what there is so far
      }
    });
    await Promise.all(readers);
    const stopped = signal.aborted;
    halt = null;
    stop.hidden = true;
    start.hidden = false;
    scope.disabled = one.disabled = false;
    const rest = wanted.length - next + cut.length;
    status.textContent = `Read ${files(got.length)}${stopped ? ", then stopped" : ""}.`
      + (failed ? ` ${files(failed)} could not be read: the server didn't send ${failed === 1 ? "it" : "them"}.` : "")
      + (rest > 0 ? ` ${files(rest)} not read yet.` : "");
    if (rest > 0) {
      start.textContent = "Read more";
    } else {
      start.textContent = "Read again";
      next = 0;
    }
    filter();
  }

  let typing = null;
  const changed = () => { limit = PAGE; clearTimeout(typing); typing = setTimeout(filter, 250); };
  for (const field of [show, unique, part, nocase]) field.addEventListener("change", changed);
  for (const field of [pattern, min]) field.addEventListener("input", changed);
  show.addEventListener("change", () => { if (show.value === "own") { own.hidden = false; pattern.focus(); } });
  fillFiles();
  filter();
};
