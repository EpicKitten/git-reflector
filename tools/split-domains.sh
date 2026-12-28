#!/usr/bin/env bash
# Homepage on each main domain, cgit on each domain's git. subdomain.
#   sudo tools/split-domains.sh example.com example.org      (the main domain first)
#
#   <domain>      -> homepage
#   git.<domain>  -> cgit repo browser (its own title, clone URLs, Home link)
# The tree view, stats, archive and other pages are on <domain>; git.<domain> sends
# visitors there (tools/git-pages.sh). Torrent and snapshot files, RSS and git clones work
# on every name. DOMAIN and CGIT_URL in config.env are set to match.
#
# Certificates (one Cloudflare origin certificate per domain, covering
# <domain> and git.<domain>; the default "*.domain, domain" one does):
#   /etc/pki/tls/certs/<domain>.pem  +  /etc/pki/tls/private/<domain>.key
# Without those files, certbot's certificate for the domain is used if it has one
# (/etc/letsencrypt/live/<domain>/), and for the FIRST domain the one already in your
# nginx config. The first of them that covers both names wins.
#
# Or let this script get them: --certbot asks Let's Encrypt (with certbot) for every
# domain that has no certificate covering both names. Cloudflare's DNS proves the domain
# is yours, so it works behind Cloudflare's proxy. It needs an API token with Zone:DNS:Edit
# on those zones, asked for once and kept in /etc/gitreflector/cloudflare.ini. These are
# not Cloudflare origin certificates: certbot can't make those.
#   sudo tools/split-domains.sh example.com example.org --certbot
#
# No certificate for a domain yet? --no-cert <domain> makes every other change, and
# serves that domain (and git.<domain>) over plain HTTP until you run this again
# without it. Set that zone's Cloudflare SSL/TLS mode to Flexible meanwhile:
#   sudo tools/split-domains.sh example.com example.org --no-cert example.org
# With SCHEME=http in config.env and no certificate for any domain, links are http:// too.
#
# onboard.sh runs this for a new install, unless you choose one name for everything.
# Backups are made first; if nginx rejects the new config, everything is restored.
set -euo pipefail
cd "$(dirname "$0")/.."   # repo root
[ "$(id -u)" -eq 0 ] || { echo "run as root"; exit 1; }
domains=() nocert=() certbot=0
while [ $# -gt 0 ]; do
    case $1 in
        --no-cert) [ $# -ge 2 ] || { echo "ERROR: --no-cert needs a domain"; exit 1; }; nocert+=("$2"); shift 2 ;;
        --certbot) certbot=1; shift ;;
        -*) echo "ERROR: unknown option $1"; exit 1 ;;
        *) domains+=("$1"); shift ;;
    esac
done
set -- "${domains[@]}"
[ $# -ge 1 ] || { echo "usage: $0 <domain>... [--certbot] [--no-cert <domain>]... (every domain, the main one first)"; exit 1; }
# no_cert <domain>: true if it was named with --no-cert
no_cert() { local n; for n in "${nocert[@]}"; do [ "$n" = "$1" ] && return 0; done; return 1; }
for n in "${nocert[@]}"; do
    [[ " $* " == *" $n "* ]] || { echo "ERROR: --no-cert $n: $n is not one of the domains given"; exit 1; }
done

for d in "$@"; do
    [[ "$d" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] || { echo "ERROR: invalid domain: $d"; exit 1; }
    [[ "$d" != git.* ]] || { echo "ERROR: give main domains only ($d); git.<domain> is added automatically"; exit 1; }
done
for f in nginx/gitreflector-common.inc nginx/tree.inc nginx/download.inc web/index-multi.html tools/render-homepage.sh tools/cgit-sites.sh tools/git-pages.sh tools/install-anubis.sh tools/nginx-anubis.py; do
    [ -f "$f" ] || { echo "ERROR: $f missing (run from the repo)"; exit 1; }
done

CONF=/etc/nginx/conf.d/gitreflector.conf
INC=/etc/nginx/gitreflector-common.inc
SITES=/etc/gitreflector/cgit-sites
CACHE=/var/cache/cgit
HOME_DIR=/srv/www/home
# Debian and Ubuntu: setup.sh put the one-site config in sites-available/. Its paths are
# read from there, and the new config in conf.d/ takes its place
OLD_SITE=/etc/nginx/sites-available/gitreflector
OLD_LINK=/etc/nginx/sites-enabled/gitreflector
FROM=$CONF
if [ ! -f "$CONF" ]; then
    [ -f "$OLD_SITE" ] || { echo "ERROR: $CONF not found (run setup.sh first)"; exit 1; }
    FROM=$OLD_SITE
fi
# http only when the whole site is: SCHEME=http, and no domain has a certificate
SITE_SCHEME=https
if [ "$( . /etc/gitreflector/config.env 2>/dev/null; echo "${SCHEME:-https}")" = http ]; then
    SITE_SCHEME=http
    for d in "$@"; do no_cert "$d" || SITE_SCHEME=https; done
fi
stamp=$(date +%Y%m%d-%H%M%S)

# shellcheck source=tools/progress.sh
. tools/progress.sh
progress_start
echo "==> Reading paths from current config"
# shellcheck disable=SC2046
eval $(python3 - "$FROM" "$INC" <<'PY'
import os, re, shlex, sys
# After a first run, the shared locations live in the include file
s = "".join(open(f).read() for f in sys.argv[1:] if os.path.exists(f))
def first(pat, name, need=True):
    m = re.search(pat, s)
    if not m and not need:
        print(f"{name}=;"); return
    if not m:
        print(f"echo 'ERROR: could not find {name} in {sys.argv[1]}' >&2; exit 1;"); sys.exit()
    print(f"{name}={shlex.quote(m.group(1))};")
first(r'ssl_certificate\s+([^;\s]+);', 'OLD_CERT', need=False)   # plain HTTP so far: none
first(r'ssl_certificate_key\s+([^;\s]+);', 'OLD_KEY', need=False)
first(r'SCRIPT_FILENAME\s+(\S*/cgit[^;\s]*);', 'CGIT_CGI')
first(r'SCRIPT_FILENAME\s+(\S*git-http-backend);', 'GIT_HTTP_BACKEND')
first(r'fastcgi_pass\s+([^;\s]+);', 'FCGI')
first(r'GIT_PROJECT_ROOT\s+([^;\s]+);', 'MIRROR_ROOT')
first(r'location \^~ /cgit-static/ \{[^}]*?\balias\s+([^;\s]+?)/?;', 'CGIT_STATIC')
first(r'location \^~ /torrents/ \{[^}]*?\balias\s+([^;\s]+?)/?;', 'TORRENT_ROOT')
first(r'location \^~ /snapshots/ \{[^}]*?\balias\s+([^;\s]+?)/?;', 'SNAPSHOT_ROOT')
PY
)
for v in CGIT_CGI GIT_HTTP_BACKEND FCGI MIRROR_ROOT CGIT_STATIC TORRENT_ROOT SNAPSHOT_ROOT; do
    [ -n "${!v:-}" ] || { echo "ERROR: could not determine $v"; exit 1; }
    printf '    %-17s %s\n' "$v" "${!v}"
done

echo "==> Certificates"
declare -A CERT KEY
missing=0
# covers <certificate> <domain>: true if it names both <domain> and git.<domain>
covers() {
    local sans name
    sans=$(openssl x509 -noout -ext subjectAltName -in "$1" 2>/dev/null | tail -1)
    sans="${sans//[[:space:]]/},"
    for name in "$2" "git.$2"; do
        [[ "$sans" == *"DNS:$name,"* || ( "$name" == git.* && "$sans" == *"DNS:*.$2,"* ) ]] || return 1
    done
}
CF_INI=/etc/gitreflector/cloudflare.ini
# find_cert <domain> <main domain>: sets use to "certificate|key", or to nothing. Of those
# found, in order (the domain's own files, the one nginx has now, certbot's), the first
# that covers both names, else the first
find_cert() {
    local d=$1 c found=()
    [ -f "/etc/pki/tls/certs/$d.pem" ] && [ -f "/etc/pki/tls/private/$d.key" ] &&
        found+=("/etc/pki/tls/certs/$d.pem|/etc/pki/tls/private/$d.key")
    [ "$d" = "$2" ] && [ -n "$OLD_CERT" ] && [ -n "$OLD_KEY" ] && found+=("$OLD_CERT|$OLD_KEY")
    [ -f "/etc/letsencrypt/live/$d/fullchain.pem" ] && [ -f "/etc/letsencrypt/live/$d/privkey.pem" ] &&
        found+=("/etc/letsencrypt/live/$d/fullchain.pem|/etc/letsencrypt/live/$d/privkey.pem")
    use=${found[0]:-}
    for c in "${found[@]}"; do covers "${c%%|*}" "$d" && { use=$c; break; }; done
}
# has_plugin: true if certbot is here, with its Cloudflare DNS plugin
has_plugin() { command -v certbot >/dev/null && certbot plugins 2>/dev/null | grep -q dns-cloudflare; }
# certbot_ready: install certbot and ask for the Cloudflare token, where either is missing
certbot_ready() {
    local token t
    if ! has_plugin; then
        echo "    Installing certbot and its Cloudflare plugin"
        # shellcheck source=tools/distro.sh
        . tools/distro.sh
        pkg_install certbot certbot-cloudflare || true
        has_plugin || { echo "ERROR: certbot's Cloudflare plugin is missing: $(pkg_hint certbot certbot-cloudflare)"; return 1; }
    fi
    if [ ! -s "$CF_INI" ]; then
        [ -t 0 ] || { echo "ERROR: put this line in $CF_INI: dns_cloudflare_api_token = <token>"; return 1; }
        progress_stop
        echo "    Cloudflare API token: dash.cloudflare.com > My Profile > API Tokens > Create Token,"
        echo "    template \"Edit zone DNS\", for every domain given here."
        read -rsp "    Token (not shown): " token; echo
        [[ "$token" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "ERROR: that doesn't look like an API token"; return 1; }
        (umask 077; echo "dns_cloudflare_api_token = $token" > "$CF_INI") || return 1
        progress_start
    fi
    chmod 600 "$CF_INI"
    # certbot renews on its own, once its timer is on (the name differs between systems)
    for t in certbot.timer certbot-renew.timer snap.certbot.renew.timer; do
        systemctl enable --now "$t" >/dev/null 2>&1 && break
    done
}
# get_cert <domain>: a certificate for <domain> and git.<domain>
get_cert() {
    local rc=0
    echo "    certbot  $1: asking for a certificate for $1 and git.$1"
    progress_stop   # certbot may ask questions (email, terms)
    certbot certonly --dns-cloudflare --dns-cloudflare-credentials "$CF_INI" \
        --dns-cloudflare-propagation-seconds 30 --cert-name "$1" -d "$1" -d "git.$1" \
        --deploy-hook "systemctl reload nginx" || rc=1
    progress_start
    [ "$rc" = 0 ] || echo "!!  certbot failed for $1 (above)"
    return $rc
}
ready=0
for d in "$@"; do
    if no_cert "$d"; then
        echo "    NO CERT  $d: served over plain HTTP for now (Cloudflare SSL/TLS: Flexible);"
        echo "             add the certificate, then run this again without --no-cert $d"
        continue
    fi
    find_cert "$d" "$1"
    if [ "$certbot" = 1 ] && { [ -z "$use" ] || ! covers "${use%%|*}" "$d"; }; then
        if [ "$ready" = 0 ]; then
            certbot_ready || { echo "Nothing was changed."; exit 1; }
            ready=1
        fi
        if get_cert "$d"; then find_cert "$d" "$1"; fi
    fi
    if [ -n "$use" ]; then
        CERT[$d]=${use%%|*}; KEY[$d]=${use#*|}
    else
        echo "    MISSING  $d: run this again with --certbot, or get one that covers $d and git.$d:"
        echo "               sudo certbot certonly --nginx --cert-name $d -d $d -d git.$d --deploy-hook 'systemctl reload nginx'"
        echo "             or a Cloudflare origin certificate from the $d zone, saved as"
        echo "             /etc/pki/tls/certs/$d.pem and /etc/pki/tls/private/$d.key"
        echo "             (or add --no-cert $d to make every other change now, and serve it over HTTP)"
        missing=1; continue
    fi
    sans=$(openssl x509 -noout -ext subjectAltName -in "${CERT[$d]}" 2>/dev/null | tail -1)
    ok=yes; covers "${CERT[$d]}" "$d" || ok=no
    printf '    %-8s %s  (%s)\n' "$([ $ok = yes ] && echo OK || echo WARNING)" "$d" "${CERT[$d]}"
    [ $ok = yes ] || echo "             certificate doesn't cover both $d and git.$d:${sans}"
done
[ "$missing" = 0 ] || { echo "Nothing was changed."; exit 1; }

echo "==> Backups"
if [ "$FROM" = "$CONF" ]; then cp -p "$CONF" "$CONF.bak-$stamp"; fi
cp -p /etc/cgitrc "/etc/cgitrc.bak-$stamp"
had_inc=0
if [ -f "$INC" ]; then had_inc=1; cp -p "$INC" "$INC.bak-$stamp"; fi
restore() {
    echo "!!  Restoring previous config"
    if [ "$FROM" = "$CONF" ]; then cp -p "$CONF.bak-$stamp" "$CONF"
    else rm -f "$CONF"; ln -sf "$OLD_SITE" "$OLD_LINK"; fi
    cp -p "/etc/cgitrc.bak-$stamp" /etc/cgitrc
    if [ "$had_inc" = 1 ]; then cp -p "$INC.bak-$stamp" "$INC"; else rm -f "$INC"; fi
}

echo "==> Homepage -> $HOME_DIR"
install -d -m 755 "$HOME_DIR"
# One copy per domain, each with its own address written in
tools/render-homepage.sh multi "$SITE_SCHEME" "$HOME_DIR" "$@"
if command -v selinuxenabled >/dev/null && selinuxenabled; then
    if ! matchpathcon -n "$HOME_DIR/index.html" 2>/dev/null | grep -q httpd_sys_content_t; then
        semanage fcontext -a -t httpd_sys_content_t "$HOME_DIR(/.*)?"
    fi
    restorecon -R "$HOME_DIR"
fi

echo "==> cgit: one look per git subdomain"
SITE_SCHEME=$SITE_SCHEME tools/cgit-sites.sh "$@"

echo "==> nginx config"
sed -e "s|@CGIT_STATIC@|$CGIT_STATIC|g" -e "s|@TORRENT_ROOT@|$TORRENT_ROOT|g" \
    -e "s|@SNAPSHOT_ROOT@|$SNAPSHOT_ROOT|g" -e "s|@GIT_HTTP_BACKEND@|$GIT_HTTP_BACKEND|g" \
    -e "s|@MIRROR_ROOT@|$MIRROR_ROOT|g" -e "s|@FCGI@|$FCGI|g" nginx/gitreflector-common.inc > "$INC"
# The shared locations include the tree view's and the repo archive's
TREE_ROOT=$( . /etc/gitreflector/config.env; echo "${TREE_ROOT:-/srv/www/tree}")
ARCHIVE_ROOT=$( . /etc/gitreflector/config.env; echo "${ARCHIVE_ROOT:-/srv/archive}")
[ -f /etc/nginx/gitreflector-tree.inc ] || sed -e "s|@TREE_ROOT@|$TREE_ROOT|g" -e "s|@ARCHIVE_ROOT@|$ARCHIVE_ROOT|g" \
    nginx/tree.inc > /etc/nginx/gitreflector-tree.inc
[ -f /etc/nginx/gitreflector-download.inc ] || install -m 644 nginx/download.inc /etc/nginx/gitreflector-download.inc
# Headers and HSTS for every server block (written by update.sh too)
tools/install-security.sh --files
SITE_SCHEME=$SITE_SCHEME tools/git-pages.sh --files "$@"
{
    echo "# /etc/nginx/conf.d/gitreflector.conf (generated by split-domains.sh)"
    echo "#   <domain> -> homepage and pages, git.<domain> -> cgit"
    echo "# Shared locations (torrents, snapshots, RSS, clones): $INC"
    # shellcheck disable=SC2016
    echo 'limit_req_zone $binary_remote_addr zone=cgit:10m rate=5r/s;'
    all_names=""
    for d in "$@"; do
        g=git.$d
        if no_cert "$d"; then
            # No certificate yet: plain HTTP, for Cloudflare's Flexible mode
            tls="    listen 80;
    listen [::]:80;"
        else
            all_names+=" $d $g"
            tls="    listen 443 ssl;
    listen [::]:443 ssl;
    ssl_certificate     ${CERT[$d]};
    ssl_certificate_key ${KEY[$d]};"
        fi
        cat <<EOF

# ---- $d: homepage ----
server {
$tls
    server_name $d;
    include /etc/nginx/gitreflector-security.inc;
    include $INC;

    location = / {
        root $HOME_DIR;
        include /etc/nginx/gitreflector-home.inc;
        try_files /index-\$host.html /index.html =404;
    }
    # The repo browser lives on $g; old links follow it there
    location = /repos { return 301 $SITE_SCHEME://$g/; }
    location ^~ /repos/ { rewrite ^/repos/(.*)\$ $SITE_SCHEME://$g/\$1 permanent; }
    location / { return 301 $SITE_SCHEME://$g\$request_uri; }
    # Paths in /.well-known/ with no file behind them go where everything else does
    location @gitreflector_rest { return 301 $SITE_SCHEME://$g\$request_uri; }
}

# ---- $g: cgit ----
server {
$tls
    server_name $g;
    include /etc/nginx/gitreflector-security.inc;
    include /etc/nginx/gitreflector-pages-$d.inc;
    include $INC;

    # Old /repos/ links from when cgit lived there
    location = /repos { return 301 /; }
    location ^~ /repos/ { rewrite ^/repos/(.*)\$ /\$1 permanent; }

    location / {
        limit_req zone=cgit burst=20 nodelay;
        include fastcgi_params;
        fastcgi_param SCRIPT_FILENAME $CGIT_CGI;
        fastcgi_param PATH_INFO \$uri;
        fastcgi_param QUERY_STRING \$args;
        fastcgi_param HTTP_HOST \$host;
        fastcgi_param GIT_CONFIG_GLOBAL /etc/gitreflector/www-gitconfig;
        fastcgi_pass $FCGI;
    }
    # Paths in /.well-known/ with no file behind them go where everything else does
    location @gitreflector_rest {
        limit_req zone=cgit burst=20 nodelay;
        include fastcgi_params;
        fastcgi_param SCRIPT_FILENAME $CGIT_CGI;
        fastcgi_param PATH_INFO \$uri;
        fastcgi_param QUERY_STRING \$args;
        fastcgi_param HTTP_HOST \$host;
        fastcgi_param GIT_CONFIG_GLOBAL /etc/gitreflector/www-gitconfig;
        fastcgi_pass $FCGI;
    }
}
EOF
    done
    [ -z "$all_names" ] || cat <<EOF

# ---- Plain HTTP: redirect every name with a certificate to HTTPS ----
server {
    listen 80;
    listen [::]:80;
    server_name${all_names};
    include /etc/nginx/gitreflector-security.inc;
    return 301 https://\$host\$request_uri;
}
EOF
} > "$CONF"
[ "$FROM" = "$CONF" ] || rm -f "$OLD_LINK"   # both at once would fight for the domain

if ! nginx -t; then
    restore; exit 1
fi
systemctl reload nginx
# Unknown names and the bare IP address get no answer, so scans can't find the site here
tools/install-default-server.sh || echo "!!  could not add the default server (above); the site still works"
# ANUBIS=1: Anubis in front of each git.<domain> again (this config was just written anew)
tools/install-anubis.sh || echo "!!  Anubis has a problem (above)"
find "$CACHE" -type f -delete 2>/dev/null || true   # cached pages had the old links

echo "==> Settings: DOMAIN and CGIT_URL"
# For the feeds, the torrent and the pages' links to cgit. In this checkout's config.env
# too, which setup.sh installs when it is run again, but only when it was filled in: an
# edit to an untouched one could stop updates. A CGIT_URL on another server stays.
config_baks=""
for f in /etc/gitreflector/config.env ./config.env; do
    [ -f "$f" ] || continue
    was_domain=$( . "$f" >/dev/null 2>&1; echo "${DOMAIN:-}")
    [ "$f" != ./config.env ] || [[ -n "$was_domain" && "$was_domain" != *example.com ]] || continue
    cp -p "$f" "$f.bak-$stamp"
    python3 -I - "$f" "$1" "$SITE_SCHEME://git.$1/" "$( . "$f" >/dev/null 2>&1; echo "${CGIT_URL:-}")" \
        "$was_domain" "$@" <<'PY'
import re, sys
from urllib.parse import urlsplit
path, domain, cgit, was, old, *sites = sys.argv[1:]
with open(path, encoding="utf-8", newline="") as f:
    s = before = f.read()
def put(key, value):
    global s
    s, n = re.subn(rf"(?m)^{key}=.*$", f"{key}={value}", s)
    if not n:
        s = s.rstrip("\n") + f"\n\n{key}={value}\n"
put("DOMAIN", domain)
host = urlsplit(was).hostname
if host is None or host in {old, "git." + old, *sites, *("git." + d for d in sites)}:
    put("CGIT_URL", cgit)
if s != before:
    with open(path, "w", encoding="utf-8", newline="") as f:
        f.write(s)
PY
    if cmp -s "$f" "$f.bak-$stamp"; then rm -f "$f.bak-$stamp"
    else
        echo "    $f: DOMAIN=$1, CGIT_URL=$( . "$f" >/dev/null 2>&1; echo "${CGIT_URL:-}")"
        config_baks+="  cp -p $(realpath "$f").bak-$stamp $(realpath "$f")"$'\n'
    fi
done
# The tree view's pages link to cgit's new address now; the stats and archive pages do
# after the next sync (until then their links are redirected)
if [ -x /usr/local/bin/gitreflector-tree ] && [ -f "$TREE_ROOT/data/meta.json" ]; then
    sudo -u gitreflector /usr/local/bin/gitreflector-tree --pages || true
fi

echo
echo "Done."
for d in "$@"; do
    echo "  $SITE_SCHEME://$d/  homepage    $SITE_SCHEME://git.$d/  repositories"
done
cat <<EOF
  Clone:  git clone $SITE_SCHEME://git.<domain>/git/<owner>/<repo>.git
  The tree view, stats and other pages are on <domain>; git.<domain> sends visitors there.
  Torrents, snapshots and RSS work on every name; old /repos/ links redirect.

For each domain that is in Cloudflare:
  - DNS: proxied (orange cloud) records for <domain> and git.<domain> -> this server
  - SSL/TLS: Full (strict), with the same origin connection settings that fixed the 525
$( [ ${#nocert[@]} -eq 0 ] || echo "  - except ${nocert[*]}, served over plain HTTP for now: set those to Flexible, then
    add their certificates and run this again without --no-cert" )

To undo:
  $( [ "$FROM" = "$CONF" ] && echo "cp -p $CONF.bak-$stamp $CONF" || echo "rm -f $CONF; ln -sf $OLD_SITE $OLD_LINK" )
  cp -p /etc/cgitrc.bak-$stamp /etc/cgitrc
  $( [ "$had_inc" = 1 ] && echo "cp -p $INC.bak-$stamp $INC" || echo "rm -f $INC" )
${config_baks}  systemctl reload nginx
EOF
