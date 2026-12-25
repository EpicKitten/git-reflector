#!/usr/bin/env bash
# cgit for several domains: each git.<domain> gets its own title, Home link, logo link and
# header (links to <domain>'s homepage, repo archive and stats), its own page cache, and
# clone URLs on its own name.
#   sudo tools/cgit-sites.sh example.com example.org      (main domains, the main one first)
#
# Run by split-domains.sh, and by update.sh (tools/install-tree.sh) and setup.sh on a
# server with several domains, so /etc/cgitrc keeps these settings when something writes
# it again (setup.sh writes the one-site /etc/cgitrc, whose Home link and logo go to "/",
# which on git.<domain> is cgit itself). Only changes what is out of step; says so.
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "run as root"; exit 1; }
[ $# -ge 1 ] || { echo "usage: $0 <domain>... (main domains, the main one first)"; exit 1; }
for d in "$@"; do
    [[ "$d" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] || { echo "ERROR: invalid domain: $d"; exit 1; }
    [[ "$d" != git.* ]] || { echo "ERROR: give main domains only ($d); git.<domain> is added automatically"; exit 1; }
done
CGITRC=${CGITRC:-/etc/cgitrc}
SITES=/etc/gitreflector/cgit-sites
CACHE=$(sed -n 's/^cache-root=//p' "$CGITRC" 2>/dev/null | tail -1); CACHE=${CACHE%/\$HTTP_HOST}
CACHE=${CACHE:-/var/cache/cgit}
# Links are https, unless the whole site is plain HTTP: SCHEME=http and no server block
# with TLS (split-domains.sh, which runs this before it writes them, passes SITE_SCHEME)
if [ -z "${SITE_SCHEME:-}" ]; then
    SITE_SCHEME=https
    if [ "$( . /etc/gitreflector/config.env 2>/dev/null; echo "${SCHEME:-https}")" = http ] &&
       ! grep -Eqs '^[[:space:]]*listen[[:space:]]+(\[::\]:)?443' /etc/nginx/conf.d/gitreflector.conf; then
        SITE_SCHEME=http
    fi
fi
[ -f "$CGITRC" ] || { echo "ERROR: $CGITRC not found"; exit 1; }
# What cgit's pages are made from here: its settings, and each domain's header
state() {
    local d
    cat "$CGITRC"
    for d in "$@"; do cat "/etc/gitreflector/cgit-header-$d.html" 2>/dev/null || true; done
}
# shellcheck source=tools/progress.sh
. "$(dirname "${BASH_SOURCE[0]}")/progress.sh"
progress_start "cgit's sites"
before=$(state "$@" | sha1sum)

WEB_USER=$(stat -c %U "$CACHE" 2>/dev/null || echo nginx)
install -d -m 755 "$SITES"
for d in "$@"; do
    g=git.$d
    cat > "/etc/gitreflector/cgit-header-$d.html.tmp" <<EOF
<div style="margin:6px 0 12px;font-size:0.95em">
  <a href="$SITE_SCHEME://$d/">&larr; Home</a> &middot;
  <a href="$SITE_SCHEME://$d/archive/">Repo archive</a> &middot;
  <a href="$SITE_SCHEME://$d/stats/">Stats</a>
</div>
EOF
    chmod 644 "/etc/gitreflector/cgit-header-$d.html.tmp"
    mv "/etc/gitreflector/cgit-header-$d.html.tmp" "/etc/gitreflector/cgit-header-$d.html"
    # cgit can't use variables in these options, so each host gets an include file
    printf 'root-title=%s\nlogo-link=%s://%s/\nheader=/etc/gitreflector/cgit-header-%s.html\n' "$g" "$SITE_SCHEME" "$d" "$d" > "$SITES/$g.conf"
    chmod 644 "$SITES/$g.conf"
    install -d -o "$WEB_USER" -g "$WEB_USER" -m 755 "$CACHE/$g"
done

set_opt() {   # set_opt key value: replace the line, or add it after root-title
    if grep -q "^$1=" "$CGITRC"; then
        grep -qxF "$1=$2" "$CGITRC" || sed -i "s|^$1=.*|$1=$2|" "$CGITRC"
    elif grep -q '^root-title=' "$CGITRC"; then
        sed -i "/^root-title=/a $1=$2" "$CGITRC"
    else
        sed -i "1i $1=$2" "$CGITRC"
    fi
}
set_opt root-title "Git mirrors"
grep -q '^root-desc=' "$CGITRC" || set_opt root-desc "Read-only mirrors of public repositories from git hosts"
set_opt virtual-root "/"
sed -i '/^logo-link=/d; /^header=/d' "$CGITRC"   # set per host
# shellcheck disable=SC2016  # $HTTP_HOST / $CGIT_REPO_URL are expanded by cgit, not the shell
{
    set_opt cache-root "$CACHE/\$HTTP_HOST"      # cgit's cache doesn't separate hosts
    set_opt clone-url "$SITE_SCHEME://\$HTTP_HOST/git/\$CGIT_REPO_URL.git"
    # The per-host file comes after root-title, so its title, logo link and header win
    if ! grep -qxF "include=$SITES/\$HTTP_HOST.conf" "$CGITRC"; then
        sed -i "\\|^include=$SITES/|d" "$CGITRC"
        sed -i "/^root-desc=/a include=$SITES/\$HTTP_HOST.conf" "$CGITRC"
    fi
}
if command -v selinuxenabled >/dev/null && selinuxenabled; then
    restorecon -R /etc/gitreflector "$CACHE" 2>/dev/null || true
fi

if [ "$(state "$@" | sha1sum)" != "$before" ]; then
    # Cached pages have the old links
    find "$CACHE" -type f -delete 2>/dev/null || true
    echo "    cgit: each git.<domain> has its own title, header links and logo link ($*)"
else
    echo "    cgit: one look per git subdomain ($*)"
fi
