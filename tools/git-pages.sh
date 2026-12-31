#!/usr/bin/env bash
# git.<domain> is cgit's alone: the site's own pages (tree view, timeline, contributors,
# stats, repo archive, and the torrent and snapshot listings) are on <domain>, and
# git.<domain> sends visitors there.
#   sudo tools/git-pages.sh example.com example.org           (main domains)
#   sudo tools/git-pages.sh --files example.com example.org   only the include files
#
# Run by split-domains.sh, and by update.sh (tools/install-tree.sh) on a server with
# several domains. Writes /etc/nginx/gitreflector-pages-<domain>.inc and includes it in
# git.<domain>'s server block. To leave it out on one, comment that include line out.
#
# Still answered on git.<domain>, because something there needs them: cgit's own look
# (/tree/cgit.css, cgit.js, cgit-sources.json), clones (/git/), torrent files, feeds and
# snapshot files (web seeds in torrents already out there), and /.well-known/.
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "run as root"; exit 1; }
files_only=0
if [ "${1:-}" = --files ]; then files_only=1; shift; fi
[ $# -ge 1 ] || { echo "usage: $0 [--files] <domain>... (main domains)"; exit 1; }
for d in "$@"; do
    [[ "$d" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] || { echo "ERROR: invalid domain: $d"; exit 1; }
    [[ "$d" != git.* ]] || { echo "ERROR: give main domains only ($d)"; exit 1; }
done
NGINX_DIR=${NGINX_DIR:-/etc/nginx}
CONF=$NGINX_DIR/conf.d/gitreflector.conf
# https, unless the whole site is plain HTTP, as in cgit-sites.sh
# (split-domains.sh, which runs this before it writes the config, passes SITE_SCHEME)
if [ -z "${SITE_SCHEME:-}" ]; then
    SITE_SCHEME=https
    if [ "$( . /etc/gitreflector/config.env 2>/dev/null; echo "${SCHEME:-https}")" = http ] &&
       ! grep -Eqs '^[[:space:]]*listen[[:space:]]+(\[::\]:)?443' "$CONF"; then
        SITE_SCHEME=http
    fi
fi

for d in "$@"; do
    inc=$NGINX_DIR/gitreflector-pages-$d.inc
    cat > "$inc.tmp" <<INC
# $inc (written by tools/git-pages.sh)
# Included in git.$d's server block: the site's own pages are on $d.
# cgit's look (/tree/cgit.css, cgit.js, cgit-sources.json) stays: its pages load it from here.
rewrite ^(/tree(?:/(?!cgit[.-]).*)?)\$ $SITE_SCHEME://$d\$1 permanent;
rewrite ^(/(?:timeline|contributors|stats|archive)(?:/.*)?)\$ $SITE_SCHEME://$d\$1 permanent;
# Only the listings: the files are web seeds and feeds, which go on working here
rewrite ^(/(?:torrents|snapshots)/(?:.*/)?)\$ $SITE_SCHEME://$d\$1 permanent;
INC
    chmod 644 "$inc.tmp"
    mv "$inc.tmp" "$inc"
done
[ "$files_only" = 0 ] || exit 0

[ -f "$CONF" ] || { echo "ERROR: $CONF not found"; exit 1; }
backup=$CONF.bak-pages-$(date +%Y%m%d-%H%M%S)
cp -p "$CONF" "$backup"
added=""
for d in "$@"; do
    # In the config already, or commented out by hand: left as it is
    ! grep -qF "gitreflector-pages-$d.inc" "$CONF" || continue
    # The server block of git.<domain> alone, not the one that sends every name to HTTPS
    sed -i -E "s|^([[:space:]]*)server_name[[:space:]]+git\.${d//./\\.}[[:space:]]*;.*|&\n\1include $NGINX_DIR/gitreflector-pages-$d.inc;|" "$CONF"
    if grep -qF "gitreflector-pages-$d.inc" "$CONF"; then added+=" git.$d"
    else echo "!!  no server block for git.$d alone in $CONF: its pages stay on both names"; fi
done
if ! nginx -t; then
    cp -p "$backup" "$CONF"
    echo "!!  nginx rejected the redirects from git.<domain> to the pages; $CONF is as it was"
    exit 1
fi
systemctl reload nginx
if [ -n "$added" ]; then echo "    nginx: the site's pages are on the main domain only; sent there from$added"
else rm -f "$backup"; fi
