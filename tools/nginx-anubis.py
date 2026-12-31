#!/usr/bin/env python3
"""Put Anubis in front of cgit in a git-reflector nginx site file (ANUBIS=1):

    tools/nginx-anubis.py FILE...

Each top-level server { } with a cgit location (one that runs cgit through FastCGI) gets

    include /etc/nginx/gitreflector-anubis-server.inc;

after its gitreflector-security.inc (or its server_name), which adds the location Anubis
answers on, and each of those cgit locations gets

    include /etc/nginx/gitreflector-anubis.inc;

after its opening brace, which asks Anubis about every request first. Nothing else is
touched: clones (git-http-backend), downloads, the homepage and the tree view stay as
they are. tools/install-anubis.sh writes the two files; with ANUBIS=0 they hold only
comments, so the includes can stay. Prints the files it changed; changes nothing it
does not understand.
"""
import importlib.util
import os
import re
import sys

SERVER_INC = "/etc/nginx/gitreflector-anubis-server.inc"
LOCATION_INC = "/etc/nginx/gitreflector-anubis.inc"
CGIT = re.compile(r"^[ \t]*fastcgi_param[ \t]+SCRIPT_FILENAME[ \t]+\S*cgit[^;\s]*;", re.M | re.I)

# The brace parser that nginx-well-known.py uses, so all the helpers read the config the same way
_here = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("nginx_well_known", os.path.join(_here, "nginx-well-known.py"))
_mod = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_mod)
blocks = _mod.blocks


def indent_in(body, default="    "):
    first = re.search(r"\n([ \t]+)\S", body)
    return first.group(1) if first else default


def patch(text):
    found = blocks(text)
    edits = []  # (position, text to insert)
    for head, start, open_, close, depth in found:
        if head != "server" or depth != 0:
            continue
        # cgit's locations in this server (named ones, such as @gitreflector_rest, only
        # serve /.well-known/ paths and are left alone)
        cgit = [(h, o, c) for h, s, o, c, d in found
                if open_ < s and c < close and d >= 1
                and re.match(r"location\s+(?!@)", h) and CGIT.search(text[o + 1:c])]
        if not cgit:
            continue
        body = text[open_ + 1:close]
        if SERVER_INC not in body:
            m = (re.search(r"^([ \t]*)include[ \t]+\S*gitreflector-security\.inc;[^\n]*$", body, re.M)
                 or re.search(r"^([ \t]*)server_name\b[^;]*;[^\n]*$", body, re.M))
            if m:
                edits.append((open_ + 1 + m.end(), f"\n{m.group(1) or '    '}include {SERVER_INC};"))
            else:
                edits.append((open_ + 1, f"\n{indent_in(body)}include {SERVER_INC};"))
        for h, o, c in cgit:
            inner = text[o + 1:c]
            if LOCATION_INC in inner:
                continue
            edits.append((o + 1, f"\n{indent_in(inner, '        ')}include {LOCATION_INC};"))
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
