// Finds the readable text in files, and filters it: the strings tab's own thread
// (tree/cgit-strings.js starts it). Apart from the page, so that a big program doesn't freeze
// it, and a pattern that never ends can be stopped with it. Files come in as bytes and are
// only ever looked at: nothing in them is run.
"use strict";
const SHORTEST = 4;       // as the strings command: shorter runs are mostly chance
const LONGEST = 20_000;   // a longer piece is cut up, so one huge line can't fill the page
const files = [];         // {name, program, text: [piece, ...], at: [byte or line of each]}

const readable = (c) => (c >= 32 && c < 127) || c === 9;

// The text in a binary file: runs of plain letters, and of the 16-bit ones Windows programs
// use (each followed by a zero byte)
function inProgram(bytes) {
  const found = [], plain = new TextDecoder("latin1"), wide = new TextDecoder("utf-16le");
  const n = bytes.length;
  for (let i = 0; i < n;) {
    if (!readable(bytes[i])) { i++; continue; }
    let end = i + 1;
    while (end < n && readable(bytes[end])) end++;
    if (end - i >= SHORTEST) {
      for (let a = i; a < end; a += LONGEST) found.push([a, plain.decode(bytes.subarray(a, Math.min(end, a + LONGEST)))]);
    }
    i = end + 1;
  }
  for (let i = 0; i + 1 < n;) {
    if (bytes[i + 1] !== 0 || !readable(bytes[i])) { i++; continue; }
    // The last letter of plain text, which ends in a zero byte too, isn't the first of this
    if (i > 0 && readable(bytes[i - 1])) { i += 2; continue; }
    let end = i + 2;
    while (end + 1 < n && bytes[end + 1] === 0 && readable(bytes[end])) end += 2;
    if ((end - i) / 2 >= SHORTEST) {
      for (let a = i; a < end; a += LONGEST * 2) found.push([a, wide.decode(bytes.subarray(a, Math.min(end, a + LONGEST * 2)))]);
    }
    i = end;
  }
  found.sort((a, b) => a[0] - b[0]);
  return { text: found.map((f) => f[1]), at: found.map((f) => f[0]) };
}

// The text in a text file: its lines, without the space around them
function inText(bytes) {
  const text = [], at = [];
  new TextDecoder("utf-8").decode(bytes).split("\n").forEach((line, i) => {
    line = line.trim();
    for (let a = 0; a < line.length; a += LONGEST) { text.push(line.slice(a, a + LONGEST)); at.push(i + 1); }
  });
  return { text, at };
}

// --- What to look for ---------------------------------------------------------------
// A name such as example.com. After :// any ending will do, and a digit may follow it (in
// programs, what comes next often runs on from the text). Elsewhere only endings that are
// rarely something else: code is full of names like log.info, main.rs and this.app.
const LABEL = "[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?";
const ENDINGS = "com|net|org|io|gg|me|dev|xyz|biz|co|ru|cn|de|fr|uk|nl|eu|ca|au|jp|kr|br|tv|cc|ai|pk|cloud|online|site|club|onion|i2p|gov|edu|"
  + "mil|wtf|lol|moe|su|ua|pl|st|ly|pw|tk|icu|ws|wiki|tech|nexus";
const BYTE = "(?:25[0-5]|2[0-4]\\d|1\\d\\d|[1-9]?\\d)";
// Each: a pattern whose groups hold what was found, and a last check on it
const HOSTS = {
  re: new RegExp(`://(?:[^\\s/@]{0,200}@)?((?:${LABEL}\\.)+[A-Za-z]{2,24})(?![A-Za-z_-]|\\.\\w)`.replaceAll("a-z0-9", "A-Za-z0-9")
    + `|(?:^|[^\\w.@-])((?:${LABEL}\\.)+(?:${ENDINGS}))(?![\\w-]|\\.\\w)`, "g"),
  tidy: (s) => s.toLowerCase(),
};
const IPS = {
  re: new RegExp(`(?:^|[^\\w.])((?:${BYTE}\\.){3}${BYTE}(?::\\d{1,5})?)(?!\\w|\\.\\d)`
    + "|(?:^|[^\\w:.])((?:[0-9a-f]{0,4}:){2,7}[0-9a-f]{0,4})(?![\\w:])", "gi"),
  tidy(s) {
    if (s.includes(".")) return s;
    // IPv6: eight groups, or fewer with one "::". With three or more filled in and a digit
    // somewhere, so that times (12:30:00) and names in code (ab::cd) don't count
    const groups = s.split(":"), filled = groups.filter(Boolean).length;
    const short = s.split("::").length - 1;
    if (!/\d/.test(s) || filled < 3 || (short === 0 && filled !== 8) || short > 1 || (short === 1 && filled > 7)) return null;
    if ((s.startsWith(":") && !s.startsWith("::")) || (s.endsWith(":") && !s.endsWith("::"))) return null;
    return s.toLowerCase();
  },
};
const URLS = {
  re: /(?:^|[^a-z])((?:https?|ftps?|wss?|ircs?|tcp|udp):\/\/[^\s"'<>`\\^{}|]{3,})/gi,
  // Without the end of the sentence or the Markdown link it is in: [text](address)
  tidy(s) {
    let open = 0;
    for (let i = 0; i < s.length; i++) {
      if (s[i] === "(") open++;
      else if (s[i] === ")" && --open < 0) { s = s.slice(0, i); break; }
    }
    return s.replace(/[.,;:!?*]+$/, "");
  },
};
const PRESETS = { hosts: [HOSTS], ips: [IPS], both: [HOSTS, IPS], urls: [URLS] };

// {show: "all", a PRESETS name or "own", pattern, nocase, part, unique, min, limit} ->
// rows: [text, which file, where in it, how often, in how many files]
function find(q) {
  const own = q.show === "own" ? [{ re: new RegExp(q.pattern, q.nocase ? "gi" : "g"), whole: true }] : null;
  const finders = own || PRESETS[q.show] || null;
  const rows = [], seen = new Map();
  let total = 0;
  const add = (text, file, at) => {
    if (q.unique) {
      const had = seen.get(text);
      if (had) {
        had[3]++;
        if (had[5] !== file) { had[4]++; had[5] = file; }
        return;
      }
      const row = [text, file, at, 1, 1, file];
      seen.set(text, row);
      total++;
      if (rows.length < q.limit) rows.push(row);
    } else {
      total++;
      if (rows.length < q.limit) rows.push([text, file, at, 1, 1]);
    }
  };
  files.forEach((f, file) => {
    f.text.forEach((s, i) => {
      if (s.length < q.min && !finders) return;
      if (!finders) { add(s, file, f.at[i]); return; }
      for (const { re, tidy, whole } of finders) {
        let hit = false;
        for (const m of s.matchAll(re)) {
          const raw = whole ? m[0] : m[1] ?? m[2];
          const text = raw && tidy ? tidy(raw) : raw;
          if (!text) continue;
          hit = true;
          if (!q.part) break;
          if (text.length >= q.min) add(text, file, f.at[i]);
        }
        if (hit && !q.part) {
          if (s.length >= q.min) add(s, file, f.at[i]);
          break;
        }
      }
    });
  });
  return { rows: rows.map((r) => r.slice(0, 5)), total };
}

onmessage = ({ data: m }) => {
  if (m.add) {
    const bytes = new Uint8Array(m.bytes);
    const found = m.program ? inProgram(bytes) : inText(bytes);
    files[m.add - 1] = found;   // numbered from 1
    postMessage({ added: m.add, count: found.text.length });
  } else if (m.find) {
    try {
      postMessage({ found: m.find.turn, ...find(m.find) });
    } catch (e) {
      postMessage({ found: m.find.turn, error: String(e.message || e) });
    }
  }
};
