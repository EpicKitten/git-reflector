#!/usr/bin/env python3
"""Give every server block in a git-reflector nginx site file the shared security
include (headers, HSTS and server_tokens off):

    tools/nginx-security.py FILE...

For each top-level server { } with no gitreflector-security.inc yet, adds

    include /etc/nginx/gitreflector-security.inc;

on the line after its server_name (or after the opening brace when it has none). That
covers blocks certbot added too, such as its port 80 redirect. Prints the files it
changed; changes nothing it does not understand.
"""
import importlib.util
import os
import re
import sys

INC = "/etc/nginx/gitreflector-security.inc"

# The brace parser that nginx-well-known.py uses, so both read the config the same way
_here = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("nginx_well_known", os.path.join(_here, "nginx-well-known.py"))
_mod = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_mod)
blocks = _mod.blocks


def patch(text):
    edits = []
    for head, start, open_, close, depth in blocks(text):
        if head != "server" or depth != 0:
            continue
        body = text[open_ + 1:close]
        if "gitreflector-security.inc" in body:
            continue
        m = re.search(r"^([ \t]*)server_name\b[^;]*;[^\n]*$", body, re.M)
        if m:
            indent = m.group(1) or "    "
            where = open_ + 1 + m.end()
            edits.append((where, f"\n{indent}include {INC};"))
        else:
            first = re.search(r"\n([ \t]+)\S", body)
            indent = first.group(1) if first else "    "
            edits.append((open_ + 1, f"\n{indent}include {INC};"))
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
