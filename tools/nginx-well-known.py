#!/usr/bin/env python3
"""Give every gitreflector server block in an nginx config the fallback that
/.well-known/ needs (gitreflector-tree.inc): a file in /srv/www/home/.well-known/ is
served, and any other path there goes on to where the rest of the site would send it.

    tools/nginx-well-known.py FILE...

For each server { } that includes gitreflector-tree.inc or gitreflector-common.inc
and has no @gitreflector_rest yet, adds

    location @gitreflector_rest { <a copy of that block's "location / { }"> }

just after its "location / { }", so a missing file reaches cgit (or its redirect) exactly
as before. A block with no "location /" gets one that answers 404. Prints the files it
changed; changes nothing it does not understand.
"""
import re
import sys

NAME = "@gitreflector_rest"


def blocks(text):
    """(keyword, start, open_brace, close_brace) for every { } block, nested ones too.
    Skips braces inside comments and quoted strings."""
    out, stack, i, n = [], [], 0, len(text)
    stmt = 0  # where the current statement starts
    while i < n:
        c = text[i]
        if c == "#":
            i = text.find("\n", i)
            if i < 0:
                break
            stmt = i + 1
        elif c in "\"'":
            j = i + 1
            while j < n and text[j] != c:
                j += 2 if text[j] == "\\" else 1
            i = j
        elif c == "{":
            head = text[stmt:i].strip()
            start = stmt + (len(text[stmt:i]) - len(text[stmt:i].lstrip()))
            stack.append((head, start, i))
            stmt = i + 1
        elif c == "}":
            if not stack:
                raise ValueError("unbalanced }")
            head, start, open_ = stack.pop()
            out.append((head, start, open_, i, len(stack)))
            stmt = i + 1
        elif c == ";":
            stmt = i + 1
        i += 1
    if stack:
        raise ValueError("unbalanced {")
    return out


def patch(text):
    found = blocks(text)
    edits = []  # (position, text to insert)
    for head, start, open_, close, depth in found:
        if head != "server":
            continue
        body = text[open_ + 1:close]
        if NAME in body or not re.search(r"gitreflector-(?:tree|common)\.inc", body):
            continue
        inner = [b for b in found if open_ < b[1] and b[3] < close and b[4] == depth + 1]
        root = [b for b in inner if re.fullmatch(r"location\s+/", b[0])]
        line_start = text.rfind("\n", 0, (root[0][1] if root else close)) + 1
        indent = re.match(r"[ \t]*", text[line_start:]).group(0) or "    "
        if root:
            _, lstart, lopen, lclose, _ = root[0]
            copy = f"location {NAME} {{{text[lopen + 1:lclose]}}}"
            where = lclose + 1
            new = (f"\n{indent}# Paths in /.well-known/ with no file behind them go where everything else does\n"
                   f"{indent}{copy}")
        else:
            # Before the server's closing brace, on a line of its own
            alone = text[line_start:close].strip() == ""
            indent = re.match(r"[ \t]*", text[open_ + 1:].lstrip("\n")).group(0) or "    "
            where = line_start if alone else close
            new = (("" if alone else "\n") + f"{indent}# Paths in /.well-known/ with no file behind them\n"
                   f"{indent}location {NAME} {{ return 404; }}\n")
        edits.append((where, new))
    for where, new in sorted(edits, reverse=True):
        text = text[:where] + new + text[where:]
    return text, len(edits)


def main(paths):
    for p in paths:
        with open(p, encoding="utf-8", newline="") as f:
            old = f.read()
        try:
            new, count = patch(old)
        except ValueError as e:
            print(f"!!  {p}: not changed ({e})", file=sys.stderr)
            continue
        if count:
            with open(p, "w", encoding="utf-8", newline="") as f:
                f.write(new)
            print(p)


if __name__ == "__main__":
    main(sys.argv[1:])
