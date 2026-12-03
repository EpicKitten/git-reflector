#!/usr/bin/env bash
# Add the homepage at / and move cgit to /repos/ on an existing single-site server.
#   sudo tools/install-homepage.sh
# - copies index.html to /srv/www/home
# - edits /etc/cgitrc (virtual-root=/repos/, logo links back to /)
# - rewrites the cgit "location /" block in the nginx config, keeping everything
#   else (TLS, Certbot, Cloudflare lines) untouched
# Backups are made first; if nginx rejects the new config, everything is restored.
set -euo pipefail
cd "$(dirname "$0")/.."   # repo root
[ "$(id -u)" -eq 0 ] || { echo "run as root"; exit 1; }

NGINX_CONF=${NGINX_CONF:-}
if [ -z "$NGINX_CONF" ]; then
    for f in /etc/nginx/conf.d/gitreflector.conf /etc/nginx/sites-available/gitreflector; do
        [ -f "$f" ] && NGINX_CONF=$f && break
    done
fi
[ -n "$NGINX_CONF" ] || { echo "ERROR: gitreflector nginx config not found (set NGINX_CONF=...)"; exit 1; }
HOME_DIR=/srv/www/home
stamp=$(date +%Y%m%d-%H%M%S)

echo "==> Homepage -> $HOME_DIR"
install -d -m 755 "$HOME_DIR"
install -m 644 web/index.html "$HOME_DIR/index.html"
[ -f cgit/header.html ] || { echo "ERROR: cgit/header.html missing (run from the repo)"; exit 1; }
if command -v selinuxenabled >/dev/null && selinuxenabled; then
    # Fedora's policy usually labels /srv/*/www already; only add a rule if not
    if ! matchpathcon -n "$HOME_DIR/index.html" 2>/dev/null | grep -q httpd_sys_content_t; then
        semanage fcontext -a -t httpd_sys_content_t "$HOME_DIR(/.*)?"
    fi
    restorecon -R "$HOME_DIR"
    echo "    SELinux label: $(stat -c %C "$HOME_DIR/index.html")"
fi

echo "==> Backups"
[ -e "$NGINX_CONF.bak-$stamp" ] || cp -p "$NGINX_CONF" "$NGINX_CONF.bak-$stamp"
[ -e "/etc/cgitrc.bak-$stamp" ] || cp -p /etc/cgitrc "/etc/cgitrc.bak-$stamp"
echo "    $NGINX_CONF.bak-$stamp"
echo "    /etc/cgitrc.bak-$stamp"

restore() {
    echo "!!  Restoring previous config"
    cp -p "$NGINX_CONF.bak-$stamp" "$NGINX_CONF"
    cp -p "/etc/cgitrc.bak-$stamp" /etc/cgitrc
}

echo "==> cgit: serve under /repos/"
if grep -q '^virtual-root=' /etc/cgitrc; then
    sed -i 's|^virtual-root=.*|virtual-root=/repos/|' /etc/cgitrc
else
    sed -i '1i virtual-root=/repos/' /etc/cgitrc
fi
grep -q '^logo-link=' /etc/cgitrc || sed -i '/^virtual-root=/a logo-link=/' /etc/cgitrc
# cgit shows root-desc as plain text, so links go in a header snippet instead
sed -i 's|^root-desc=.*|root-desc=Read-only mirrors of public GitHub repositories|' /etc/cgitrc
install -m 644 cgit/header.html /etc/gitreflector/cgit-header.html
grep -q '^header=' /etc/cgitrc || sed -i '/^root-desc=/a header=/etc/gitreflector/cgit-header.html' /etc/cgitrc

echo "==> nginx: homepage at /, cgit at /repos/"
if ! python3 - "$NGINX_CONF" "$HOME_DIR" <<'PY'
import re, sys
path, home = sys.argv[1], sys.argv[2]
src = open(path).read()

if "location ~ ^/repos(" in src:
    print("    already converted, nothing to change"); sys.exit(0)

# Find the cgit block: "location / {" whose body runs the cgit CGI
m = None
for cand in re.finditer(r'(?m)^([ \t]*)(# cgit web UI[^\n]*\n[ \t]*)?location / \{\n', src):
    indent = cand.group(1)
    end = re.compile(r'(?m)^' + re.escape(indent) + r'\}[ \t]*\n').search(src, cand.end())
    if end and 'cgit' in src[cand.end():end.start()]:
        m = (cand.start(), end.end(), indent, src[cand.end():end.start()])
        break
if not m:
    sys.exit("ERROR: could not find the cgit 'location / { ... }' block")
start, stop, ind, body = m

def grab(pattern):
    r = re.search(pattern, body)
    if not r: sys.exit("ERROR: could not read '%s' from the cgit block" % pattern)
    return r.group(1)
cgit = grab(r'SCRIPT_FILENAME\s+(\S+);')
sock = grab(r'fastcgi_pass\s+(\S+);')
gcfg = re.search(r'GIT_CONFIG_GLOBAL\s+(\S+);', body)
gcfg_line = f"{ind}    fastcgi_param GIT_CONFIG_GLOBAL {gcfg.group(1)};\n" if gcfg else ""
limit = re.search(r'(limit_req [^;]+;)', body)
limit_line = f"{ind}    {limit.group(1)}\n" if limit else ""

new = (
f"{ind}# Homepage\n"
f"{ind}location = / {{\n"
f"{ind}    root {home};\n"
f"{ind}    try_files /index.html =404;\n"
f"{ind}}}\n"
f"\n"
f"{ind}# cgit web UI at /repos/\n"
f"{ind}location = /repos {{ return 301 /repos/; }}\n"
f"{ind}location ~ ^/repos(/.*)$ {{\n"
f"{limit_line}"
f"{ind}    include fastcgi_params;\n"
f"{ind}    fastcgi_param SCRIPT_FILENAME {cgit};\n"
f"{ind}    fastcgi_param PATH_INFO $1;\n"
f"{ind}    fastcgi_param QUERY_STRING $args;\n"
f"{ind}    fastcgi_param HTTP_HOST $server_name;\n"
f"{gcfg_line}"
f"{ind}    fastcgi_pass {sock};\n"
f"{ind}}}\n"
f"\n"
f"{ind}# Old cgit links (before the homepage existed) -> /repos/...\n"
f"{ind}location / {{ return 301 /repos$request_uri; }}\n"
)
open(path, "w").write(src[:start] + new + src[stop:])
print("    cgit block replaced (cgit: %s, socket: %s)" % (cgit, sock))
PY
then
    restore; exit 1
fi

if ! nginx -t; then
    restore; exit 1
fi
systemctl reload nginx

cat <<EOF

Done.
  Homepage:      /            ($HOME_DIR/index.html)
  Repositories:  /repos/      (old links redirect automatically)
  Clone URLs, torrents and RSS are unchanged.

To undo:
  cp -p $NGINX_CONF.bak-$stamp $NGINX_CONF
  cp -p /etc/cgitrc.bak-$stamp /etc/cgitrc
  systemctl reload nginx
EOF
