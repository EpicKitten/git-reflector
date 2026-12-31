#!/usr/bin/env python3
"""Which mirrors a new computer can fetch again by itself, so a move can leave them out:

    tools/move-fetchable.py OUT

tools/move-server.sh runs it for copy and final with --skip-fetchable. It writes the
folders to leave out to OUT, one owner/repo (or owner/repo.wiki) per line, and prints how
many are copied and why. It changes no mirror.

A mirror is left out only when its git host still has all of it: every branch, tag and
pull request here, and those of its extra sources, has to be there now, at the same commit
or a later one. So these are copied:

  - repos that are gone, don't answer, are blocked, or are not followed in repos.txt
  - repos with work that upstream rewrote or deleted (refs/archive/), or with folded
    copies (refs/forks/): nobody else may have that
  - repos that changed upstream in a way that can't be compared without fetching
  - anything that can't be checked. When in doubt, it is copied.
"""
import importlib.machinery
import importlib.util
import os
import re
import subprocess
import sys
from collections import Counter
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

sys.dont_write_bytecode = True
import gitreflector_progress as spin  # noqa: E402  (next to this file)


def load_admin():
    """bin/gitreflector-admin as a module: it reads the settings, repos.txt and the blocklist."""
    path = Path(__file__).resolve().parent.parent / "bin" / "gitreflector-admin"
    loader = importlib.machinery.SourceFileLoader("gitreflector_admin", str(path))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader("gitreflector_admin", loader))
    loader.exec_module(module)
    return module


admin = load_admin()
add = admin.load_add()


class Copy(Exception):
    """This mirror has to be copied; the text says why."""


def settings():
    """The settings the sync reads that gitreflector-admin's config() doesn't."""
    path = os.environ.get("GITREFLECTOR_CONFIG", "/etc/gitreflector/config.env")
    names = ("FETCH_PULLS", "SAVE_WIKIS", "CHECK_TIMEOUT")
    out = subprocess.run(["bash", "-c", '. "$1" >/dev/null; printf "%s\\n" "${FETCH_PULLS:-1}" "${SAVE_WIKIS:-1}" "${CHECK_TIMEOUT:-60}"',
                          "settings", path], capture_output=True, check=True, text=True).stdout.splitlines()
    c = dict(zip(names, out))
    return {"pulls": c["FETCH_PULLS"] == "1", "wikis": c["SAVE_WIKIS"] == "1",
            "timeout": int(c["CHECK_TIMEOUT"]) if c["CHECK_TIMEOUT"].isdigit() else 60}


def source_ns(url):
    """Where the sync puts an extra source's refs (source_ns in bin/gitreflector-sync)."""
    if m := add.RADICLE_URL.fullmatch(url):   # a Radicle id keeps its letter case
        seed = m[1].lower().split("://", 1)[-1].rsplit("@", 1)[-1]
        return f"refs/sources/{re.sub(r'[^a-z0-9.-]', '_', seed)}/rad/{m[2]}"
    s = url.lower().removesuffix("/").removesuffix(".git")
    s = s.split("://", 1)[-1].rsplit("@", 1)[-1]
    for pattern, new in ((r"[^a-z0-9._/-]", "_"), (r"\.\.+", "_"), (r"/+", "/"), (r"^/", ""),
                         (r"(^|/)\.", r"\1_"), (r"\.(/|$)", r"_\1"), (r"\.lock(/|$)", r"_lock\1")):
        s = re.sub(pattern, new, s)
    return "refs/sources/" + s


def offered(folder, url, timeout):
    """{ref: commit} that a git host has now. Asked as the mirrors' owner, like the sync does."""
    env = dict(os.environ, GIT_TERMINAL_PROMPT="0")
    try:
        p = subprocess.run([*admin.as_owner(folder), "git", "ls-remote", "--", add.fetch_url(url)], capture_output=True,
                           env=env, cwd="/", stdin=subprocess.DEVNULL, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise Copy("gone, or its git host didn't answer") from None
    if p.returncode:
        raise Copy("gone, or its git host didn't answer")
    refs = {}
    for line in p.stdout.decode("utf-8", "replace").splitlines():
        oid, _, ref = line.partition("\t")
        refs[ref] = oid
    return refs


def fetched(refs, pulls):
    """The refs of a git host that the sync takes: branches, tags and pull requests."""
    want = r"refs/heads/.+|refs/tags/[^^]+" + (r"|refs/pull/[0-9]+/head" if pulls else "")
    return {r: oid for r, oid in refs.items() if re.fullmatch(want, r)}


def check(folder, there):
    """Raises Copy unless every ref in this mirror comes back with a fetch of there, {ref: commit}."""
    here = [line.split(" ", 1) for line in
            admin.git_out(folder, "for-each-ref", "--format=%(objectname) %(refname)").splitlines()]
    if not here:
        raise Copy("empty")
    if any(r.startswith(("refs/archive/", "refs/forks/")) or (r.startswith("refs/sources/") and "/archive/" in r)
           for _, r in here if r not in there):
        raise Copy("has work that upstream rewrote or deleted, or folded copies")
    if any(r not in there for _, r in here):
        raise Copy("has branches, tags or pull requests that upstream doesn't have now")
    for oid, ref in here:
        if there[ref] == oid:
            continue
        # A branch that only moved forward still has everything that is here. That can be
        # seen only when the newer commit is here too, under another name.
        if re.search(r"(^refs|/)/tags/", ref) or subprocess.run(
                [*admin.as_owner(folder), "git", "--git-dir", str(folder), "merge-base", "--is-ancestor", oid, there[ref]],
                capture_output=True).returncode:
            raise Copy("changed upstream since the last sync")


def main(argv):
    if len(argv) != 1 or argv[0].startswith("-"):
        print(__doc__.strip())
        return 0 if argv and argv[0] in ("-h", "--help") else 2
    cfg, opts = admin.config(), settings()
    rules = [b.rule for b in admin.read_blocks(cfg["blocklist"])]
    blocked = lambda url: any(admin.covers(rule, url) for rule in rules)
    retired = {old.lower() for old in admin.read_moved(cfg["moved"])}
    extras = {}
    for n, url in admin.extra_sources(cfg["repos"]):
        extras.setdefault(n, []).append(url)
    # Two lines for one mirror: the first counts, as in the sync
    follows = {}
    for n, url, name, active in admin.read_repos(cfg["repos"]):
        if active and name and not blocked(url) and name.lower() not in retired:
            follows.setdefault(name, (url, [u for u in extras.get(n, []) if not blocked(u)]))

    folders = sorted(p for p in cfg["mirrors"].glob("*/*.git") if p.is_dir() and not p.name.startswith("."))
    # Mirrors that borrow another one's objects need that one to come along
    lent = set()
    for f in folders:
        borrowed = f / "objects" / "info" / "alternates"
        if borrowed.is_file():
            lent.update((f / "objects" / line).resolve() for line in borrowed.read_text("utf-8").splitlines() if line)

    def look(folder):
        """Why this mirror has to be copied, or None when it can be fetched again."""
        name = f"{folder.parent.name}/{folder.name[:-4]}"
        try:
            if not admin.REPO.fullmatch(name):
                raise Copy("has an unusual name")
            if (folder / "objects" / "info" / "alternates").exists() or (folder / "objects").resolve() in lent:
                raise Copy("shares objects with another mirror")
            if name not in follows and name.endswith(".wiki"):
                repo = name[:-5]
                if repo not in follows or not opts["wikis"]:
                    raise Copy("not followed in repos.txt, blocked or trimmed")
                url = follows[repo][0].removesuffix("/").removesuffix(".git") + ".wiki.git"
                check(folder, fetched(offered(folder, url, opts["timeout"]), pulls=False))
                return None
            if name not in follows:
                raise Copy("not followed in repos.txt, blocked or trimmed")
            # The new computer gets these notes too, and would wait before it asks again
            note = name.replace("/", "@", 1)
            if (cfg["gone"] / note).exists() or (cfg["state"] / "no-answer" / note).exists():
                raise Copy("gone, or its git host didn't answer")
            url, more = follows[name]
            there = fetched(offered(folder, url, opts["timeout"]), opts["pulls"])
            for extra in more:
                ns = source_ns(extra)
                try:
                    theirs = fetched(offered(folder, extra, opts["timeout"]), opts["pulls"])
                except Copy:
                    continue   # what came from it isn't in there, so the check finds it
                there.update({ns + ref[4:]: oid for ref, oid in theirs.items()})
            check(folder, there)
            return None
        except Copy as e:
            return str(e)
        except (OSError, RuntimeError, subprocess.SubprocessError):
            return "could not be checked"

    skip, why, sizes = [], Counter(), Counter()
    print(f"==> Asking the git hosts about {admin.plural(len(folders), 'mirror', 'mirrors')}", flush=True)
    with spin.spinner("Asking the git hosts"), ThreadPoolExecutor(cfg["jobs"]) as pool:
        jobs = {pool.submit(look, f): f for f in folders}
        for done, job in enumerate(spin.track(as_completed(jobs), len(folders), "Asking the git hosts"), 1):
            folder, reason = jobs[job], job.result()
            size = sum(p.stat().st_size for p in (folder / "objects").glob("*/*") if p.is_file())
            sizes[reason is None] += size
            if reason is None:
                skip.append(f"{folder.parent.name}/{folder.name[:-4]}")
            else:
                why[reason] += 1
            if done % 100 == 0 and not spin.active():   # a log or a pipe
                print(f"    {done} of {len(folders)} checked", flush=True)
    with open(argv[0], "w", encoding="utf-8", newline="\n") as f:
        f.writelines(name + "\n" for name in sorted(skip))
    print(f"    left out, the new computer fetches them: {len(skip)} ({admin.human(sizes[True])})")
    print(f"    copied: {sum(why.values())} ({admin.human(sizes[False])})")
    for reason, n in why.most_common():
        print(f"      {n:5} {reason}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
