"use strict";
// Stands in for the local server on the exported site: answers the same requests from data files.
// Only loaded by the pages gitreflector-tree writes.

const staticApi = (() => {
  let snap = null, loading = null;
  const logs = new Map(), shards = new Map();

  async function read(path, options, onBytes) {
    const res = await fetch(`${BASE}data/${path}`, options);
    if (!res.ok) throw new Error(`could not read ${path} (${res.status}); try reloading the page`);
    if (!onBytes || !res.body) return res.json();
    const reader = res.body.getReader(), parts = [];
    let got = 0;
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      parts.push(value);
      onBytes(got += value.length);
    }
    return new Response(new Blob(parts)).json();
  }
  // The two big files. A page can set staticApi.onProgress to hear how much of one has arrived.
  // Their full sizes come from meta.json (compressed downloads don't say); builds from before
  // it had them give none.
  const readBig = (name, fp, meta) => read(`${name}?v=${fp}`, undefined,
    (got) => call.onProgress?.(name, got, meta.sizes || null));
  // Everything shown comes from one snapshot, so a new export never mixes with an old one.
  async function snapshot(fresh) {
    if (snap && !fresh) return snap;
    return loading ||= (async () => {
      try {
        const meta = await read("meta.json", { cache: "no-cache" });
        if (snap && snap.metaFp === meta.fp) { snap.meta = meta; return snap; }
        const d = await readBig("commits.json", meta.fp, meta);
        const commits = d.commits.map(([h, p, a, t, s]) => ({ h, p, a: d.authors[a], t, s }));
        const refsAt = new Map(), byRepo = new Map(d.repos.map((r) => [r, []])), byName = new Map(), at = new Map();
        commits.forEach((c, i) => at.set(c.h, i));
        // The same change under other hashes (cherry-picked or rebased into another repo): a group number per commit
        const group = new Map();
        (d.copies || []).forEach((g, n) => { for (const i of g) group.set(i, n); });
        for (const [k, r, n, i] of d.refs) {
          const ref = { k, r: d.repos[r], n, i };
          if (!refsAt.has(i)) refsAt.set(i, []);
          refsAt.get(i).push(ref);
          byRepo.get(ref.r).push(ref);
          if (k !== "archived" && (k === "branch" || !byName.has(`${ref.r}/${n}`))) byName.set(`${ref.r}/${n}`, i);
        }
        logs.clear();
        shards.clear();
        return snap = { fp: d.fp, metaFp: meta.fp, meta, commits, refsAt, byRepo, byName, at, group };
      } finally { loading = null; }
    })();
  }

  function tips(s, q) {
    const wanted = (q.repos || "").split(",").filter(Boolean), out = [];
    const defaults = new Map(s.meta.repos.map((r) => [r.name, r.default]));
    for (const r of wanted.length ? wanted : s.byRepo.keys()) {
      if (!s.byRepo.has(r)) throw new Error("unknown project");
      const refs = s.byRepo.get(r).filter((x) => x.k === "branch" || x.k === "archived" && Number(q.archived)), main = defaults.get(r);
      const hasMain = refs.some((x) => x.k === "branch" && x.n === main);
      for (const x of refs) {
        if (x.k === "archived") { out.push(x); continue; }
        if (q.branch && wanted.length === 1) { if (x.n !== q.branch) continue; }
        else if (q.mode !== "all" && hasMain && x.n !== main) continue;
        out.push(x);
      }
    }
    return out;
  }
  function reach(s, starts) {
    const seen = new Set(starts), stack = [...seen];
    while (stack.length) for (const p of s.commits[stack.pop()].p) if (!seen.has(p)) { seen.add(p); stack.push(p); }
    return seen;
  }
  // Newest first, but never a parent before its child: the order git calls date-order.
  function ordered(s, refs) {
    const set = reach(s, refs.map((x) => x.i)), waiting = new Map(), src = new Map();
    for (const i of set) for (const p of s.commits[i].p) waiting.set(p, (waiting.get(p) || 0) + 1);
    for (const x of refs) if (!src.has(x.i)) src.set(x.i, x.r);
    const heap = [], before = (a, b) => s.commits[a].t > s.commits[b].t || s.commits[a].t === s.commits[b].t && a < b;
    const push = (v) => {
      let i = heap.push(v) - 1;
      for (let up; i > 0 && before(heap[i], heap[up = (i - 1) >> 1]); i = up) [heap[i], heap[up]] = [heap[up], heap[i]];
    };
    const pop = () => {
      const top = heap[0], end = heap.pop();
      if (heap.length) {
        heap[0] = end;
        for (let i = 0; ;) {
          let k = 2 * i + 1;
          if (k + 1 < heap.length && before(heap[k + 1], heap[k])) k++;
          if (k >= heap.length || !before(heap[k], heap[i])) break;
          [heap[i], heap[k]] = [heap[k], heap[i]];
          i = k;
        }
      }
      return top;
    };
    for (const i of set) if (!waiting.get(i)) push(i);
    const out = [];
    while (heap.length) {
      const i = pop();
      out.push({ i, r: src.get(i) || "" });
      for (const p of s.commits[i].p) {
        if (!src.has(p)) src.set(p, src.get(i));
        const left = waiting.get(p) - 1;
        waiting.set(p, left);
        if (!left) push(p);
      }
    }
    return out;
  }
  // Marks the copies in a list: each gets the other repos it is in ("also"), and every copy after the
  // first, in another repo than the first, is "folded" (the list view hides it under the first).
  function markCopies(s, list) {
    const repos = new Map(), first = new Map();
    for (const e of list) {
      const g = s.group.get(e.i);
      if (g === undefined) continue;
      e.x = g;
      if (!repos.has(g)) repos.set(g, new Set());
      repos.get(g).add(e.r);
    }
    let folded = 0;
    for (const e of list) {
      if (e.x === undefined) continue;
      e.also = [...repos.get(e.x)].filter((r) => r !== e.r);
      if (!first.has(e.x)) first.set(e.x, e.r);
      else if (first.get(e.x) !== e.r) { e.fold = 1; folded++; }
    }
    list.folded = folded;
    return list;
  }
  const refsOf = (s, i, max) => (s.refsAt.get(i) || []).slice(0, max).map(({ k, r, n }) => ({ k, r, n }));
  function resolve(s, value) {
    const i = s.at.has(value) ? s.at.get(value) : s.byName.get(value);
    if (i === undefined) throw new Error(`unknown branch or commit: ${String(value).slice(0, 100)}`);
    return i;
  }

  const calls = {
    async repos() { const s = await snapshot(true); return { fp: s.fp, checked: s.meta.checked, repos: s.meta.repos, sections: s.meta.sections, deaths: s.meta.deaths, links: s.meta.links,
      milestones: s.meta.milestones, news: s.meta.news }; },
    async state() {
      const m = await read("meta.json", { cache: "no-cache" });
      return { fp: snap && m.fp === snap.metaFp ? snap.fp : m.fp, checked: m.checked };
    },
    async log(q) {
      const s = await snapshot(), refs = tips(s, q), key = refs.map((x) => `${x.k} ${x.r}/${x.n}`).join("\n");
      if (!logs.has(key)) {
        if (logs.size >= 8) logs.delete(logs.keys().next().value);
        logs.set(key, markCopies(s, ordered(s, refs)));
      }
      let list = logs.get(key), folded = list.folded;
      const text = (q.q || "").trim().toLowerCase();
      if (text) {
        list = list.filter(({ i }) => { const c = s.commits[i];
          return c.s.toLowerCase().includes(text) || c.a.toLowerCase().includes(text) || c.h.startsWith(text); });
        folded = list.filter((e) => e.fold).length;
      }
      const skip = Number(q.skip) || 0;
      return { fp: s.fp, total: list.length, folded, items: list.slice(skip, skip + (Number(q.limit) || 200)).map(({ i, r, x, also, fold }) => {
        const c = s.commits[i];
        return { h: c.h, p: c.p.map((p) => s.commits[p].h), a: c.a, t: c.t, r, s: c.s, refs: refsOf(s, i, 12),
          ...(x !== undefined ? { x, also, ...(fold ? { fold } : {}) } : {}) };
      }) };
    },
    async commit(q) {
      const s = await snapshot(), i = resolve(s, q.id), c = s.commits[i], k = c.h.slice(0, 2);
      if (!shards.has(k)) shards.set(k, read(`d/${k}.json?v=${s.fp}`).catch((e) => { shards.delete(k); throw e; }));
      const d = (await shards.get(k))[c.h];
      if (!d) throw new Error("the site was updated; reload the page");
      const [at, cn, ct, body, count, add, del, files] = d;
      return { h: c.h, p: c.p.map((p) => s.commits[p].h), an: c.a, at, cn, ct, body, count, add, del, base: null,
        refs: refsOf(s, i, 40), files: files.map(([path, a, b]) => ({ path, add: a, del: b })) };
    },
    async stats(q) {
      const s = await snapshot(), refs = tips(s, q);
      // Kept as a promise, so asking again while it downloads doesn't download it twice
      const lines = await (s.lines ||= readBig("stats.json", s.fp, s.meta).catch((e) => { s.lines = null; throw e; }));
      if (lines.fp !== s.fp) { s.lines = null; throw new Error("the site was updated; reload the page"); }
      const repos = new Map();
      return { fp: s.fp, people: lines.people, commits: ordered(s, refs).map(({ i, r }) => {
        if (!repos.has(r)) repos.set(r, repos.size);
        return [...lines.commits[i], s.commits[i].t, repos.get(r), s.commits[i].p.length > 1 ? 1 : 0];
      }), repos: [...repos.keys()] };
    },
    // Bots' profile pictures by name. No file until the first build that fetched them.
    async icons() { return read("icons.json", { cache: "no-cache" }); },
    async about(q) {
      const s = await snapshot(), r = s.meta.repos.find((x) => x.name === q.repo);
      if (!r) throw new Error("unknown project");
      return r.about || { repo: r.name, owner: r.name.split("/")[0], url: `https://github.com/${r.name}`, description: "", first: null, last: null };
    },
    async cross(q) {
      const s = await snapshot(), mode = q.mode === "all" ? "all" : "default";
      const d = await read(`cross-${mode}.json?v=${s.fp}`);
      if (d.fp !== s.fp) throw new Error("the site was updated; reload the page");
      return d;
    },
    async compare(q) {
      const s = await snapshot(), a = resolve(s, q.a), b = resolve(s, q.b), left = reach(s, [a]), right = reach(s, [b]);
      let shared = 0;
      for (const i of left) if (right.has(i)) shared++;
      return { only_a: left.size - shared, only_b: right.size - shared, base: shared > 0, noFiles: true };
    },
  };
  const call = (path, params) => {
    if (!calls[path]) throw new Error("not available on the published site");
    return calls[path](params);
  };
  return call;
})();
