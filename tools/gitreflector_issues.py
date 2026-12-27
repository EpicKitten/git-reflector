"""The issues and pull requests of one repo in the repo archive, in pieces, so that a repo
with a very long history can be updated without reading all of it into memory:

  <owner>/<repo>/issues/list.json    {"per": 50, "bytes": <size of all pieces>, "issues": [...]}:
                                     every issue and pull request, newest first, without its
                                     text; "comments" is how many it has
  <owner>/<repo>/issues/<n>.json     the whole issues n to n+49, newest first, with their comments

    import gitreflector_issues

    store = gitreflector_issues.Store(folder)      the repo's folder in the archive
    store.issue({"number": 1, "title": ...})       kept in memory, and written a batch at a time
    store.comment(1, {"id": 2, "body": ...})
    store.close()                                  writes the rest, and the list

Until 2026 all of it was in one file, <owner>/<repo>/issues.json. Opening a Store moves what
is in such a file into pieces, reading it bit by bit, and removes it once everything in it
was found in the pieces.

Used by gitreflector-github and gitreflector-admin. Installed to /usr/local/lib/gitreflector/.
Standard library only.
"""
import json
import os
import re
from pathlib import Path

PER = 50                 # issue numbers in one piece. The pieces on disk depend on it: don't change it
BATCH = 16 << 20         # characters of new text held before they are written
READ = 1 << 20           # characters of an old issues.json read at a time
LISTED = ("number", "title", "state", "user", "labels", "created_at", "closed_at")
GAP = re.compile(r"[\s,]*")


def write_json(path, data):
    """New file, then rename: a snapshot's hard link keeps the old version untouched. A file
    that would stay the same is left as it is."""
    body = json.dumps(data, ensure_ascii=False, separators=(",", ":")).encode("utf-8", "replace")
    try:
        if path.read_bytes() == body:
            return
    except OSError:
        pass
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.part")
    tmp.write_bytes(body)
    os.chmod(tmp, 0o644)
    os.replace(tmp, path)


def items_in(path):
    """The items of a JSON file that holds one long list, one after another, without reading
    the whole file at once. ValueError when it is not such a list, or is cut off."""
    decode = json.JSONDecoder().raw_decode
    with open(path, encoding="utf-8") as f:
        text, at, ask = f.read(READ), 0, READ
        at = GAP.match(text).end()
        if text[at:at + 1] != "[":
            raise ValueError("not a list")
        at += 1
        while True:
            at = GAP.match(text, at).end()
            if text[at:at + 1] == "]":
                return
            try:
                item, at = decode(text, at)
            except json.JSONDecodeError:   # most likely it goes on in what wasn't read yet
                more = f.read(ask)
                if not more:
                    raise ValueError("the file is cut off or damaged") from None
                text, at, ask = text[at:] + more, 0, ask * 2
                continue
            ask = READ
            yield item


class Store:
    def __init__(self, folder):
        self.old = Path(folder) / "issues.json"
        self.dir = Path(folder) / "issues"
        self.waiting, self.size = {}, 0   # {piece: [(what, number, data, only if new)]}
        self.touched = False
        self.new_issues = self.new_comments = 0
        self.damaged = False              # the old issues.json could not be read to its end
        saved = self.read("list.json")
        self.listed = {i["number"]: i for i in saved["issues"]} if saved else {}
        if self.old.is_file():
            self.convert()

    # --- adding -----------------------------------------------------------------

    def issue(self, data, only_new=False):
        """An issue's details, over the ones saved; its saved comments stay. only_new: left
        alone when the issue is already there."""
        self.add("issue", data["number"], data, only_new, len(data.get("body") or ""))

    def comment(self, number, data, only_new=False):
        self.add("comment", number, data, only_new, len(data.get("body") or ""))

    def add(self, what, number, data, only_new, size):
        self.waiting.setdefault(number // PER * PER, []).append((what, number, data, only_new))
        self.size += size + 500
        if self.size >= BATCH:
            self.flush()

    # --- the files --------------------------------------------------------------

    def read(self, name):
        """What a file holds, or None when there is none. A damaged one is an error: taking it
        for empty would write over it."""
        try:
            return json.loads((self.dir / name).read_bytes())
        except FileNotFoundError:
            return None
        except ValueError as e:
            raise RuntimeError(f"{self.dir / name} is damaged ({e}); its issues are left as they are") from None

    def flush(self):
        """Writes what is waiting, one piece at a time. A piece that fails goes on waiting."""
        for start in list(self.waiting):
            have = {i["number"]: i for i in self.read(f"{start}.json") or []}
            issues = comments = 0
            sets = {}   # comments by id, of the issues that get some
            for what, number, data, only_new in self.waiting[start]:
                known = number in have
                if what == "issue":
                    if known and only_new:
                        continue
                    issues += not known
                    have[number] = {"comments": [], **have.get(number, {}), **data}
                    continue
                i = have.setdefault(number, {"number": number, "title": "", "comments": []})
                if number not in sets:
                    sets[number] = {c["id"]: c for c in i["comments"]}
                if data["id"] in sets[number] and only_new:
                    continue
                comments += data["id"] not in sets[number]
                sets[number][data["id"]] = data
            for number, by_id in sets.items():
                have[number]["comments"] = sorted(by_id.values(), key=lambda c: c.get("created_at") or "")
            write_json(self.dir / f"{start}.json", sorted(have.values(), key=lambda i: -i["number"]))
            for i in have.values():
                self.listed[i["number"]] = {**{k: i.get(k) for k in LISTED}, "pull": bool(i.get("pull")),
                                            "comments": len(i["comments"])}
            self.new_issues += issues
            self.new_comments += comments
            self.touched = True
            del self.waiting[start]
        self.size = 0

    def close(self):
        """Writes the rest, and the list. Only then is everything added so far saved."""
        self.flush()
        if not self.touched and (self.dir / "list.json").is_file():
            return
        size = sum(p.stat().st_size for p in self.dir.glob("[0-9]*.json")) if self.dir.is_dir() else 0
        write_json(self.dir / "list.json", {"per": PER, "bytes": size, "issues":
                                            sorted(self.listed.values(), key=lambda i: -i["number"])})
        self.touched = False

    def counts(self):
        """(issues, pull requests)"""
        pulls = sum(i["pull"] for i in self.listed.values())
        return len(self.listed) - pulls, pulls

    # --- from one file to pieces --------------------------------------------------

    def convert(self):
        """Moves an old issues.json into the pieces. What the pieces already have (a run that
        was cut off here) stays as it is. list.json comes last: until it is there, the archive
        page goes on reading the old file."""
        try:
            for i in items_in(self.old):
                self.issue({**{k: v for k, v in i.items() if k != "comments"}, "number": int(i["number"])}, only_new=True)
                for c in i.get("comments") or []:
                    self.comment(int(i["number"]), c, only_new=True)
        except (ValueError, KeyError, TypeError, AttributeError):
            self.damaged = True
        self.close()
        self.new_issues = self.new_comments = 0
        if self.damaged:   # kept, under another name, so it isn't read again every time
            os.replace(self.old, self.old.with_name("issues.json.damaged"))
            return
        # Nothing is removed before every issue and comment was found where it is now
        start, piece = None, {}
        for i in items_in(self.old):
            number = int(i["number"])
            if number // PER * PER != start:
                start = number // PER * PER
                piece = {x["number"]: x for x in self.read(f"{start}.json") or []}
            now = piece.get(number)
            if now is None or {c["id"] for c in i.get("comments") or []} - {c["id"] for c in now["comments"]}:
                raise RuntimeError(f"{self.old}: #{number} did not arrive in the new files; the old one is kept")
        os.unlink(self.old)
