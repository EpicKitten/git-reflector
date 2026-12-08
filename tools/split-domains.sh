#!/usr/bin/env bash
# Homepage on each main domain, cgit on each domain's git. subdomain.
#   sudo tools/split-domains.sh example.com example.org      (the main domain first)
#
#   <domain>      -> homepage
#   git.<domain>  -> cgit repo browser (its own title, clone URLs, Home link)
# Torrents, snapshots, RSS and git clones work on every name.
#
# Certificates (one Cloudflare origin certificate per domain, covering
# <domain> and git.<domain>; the default "*.domain, domain" one does):
#   /etc/pki/tls/certs/<domain>.pem  +  /etc/pki/tls/private/<domain>.key
# For the FIRST domain, the certificate already in your nginx config is used if
# those files don't exist.
#
# No certificate for a domain yet? --no-cert <domain> makes every other change, and
# serves that domain (and git.<domain>) over plain HTTP until you run this again
# without it. Set that zone's Cloudflare SSL/TLS mode to Flexible meanwhile:
#   sudo tools/split-domains.sh example.com example.org --no-cert example.org
#
# Backups are made first; if nginx rejects the new config, everything is restored.
set -euo pipefail
cd "$(dirname "$0")/.."   # repo root
[ "$(id -u)" -eq 0 ] || { echo "run as root"; exit 1; }
domains=() nocert=()
while [ $# -gt 0 ]; do
    case $1 in
        --no-cert) [ $# -ge 2 ] || { echo "ERROR: --no-cert needs a domain"; exit 1; }; nocert+=("$2"); shift 2 ;;
        -*) echo "ERROR: unknown option $1"; exit 1 ;;
        *) domains+=("$1"); shift ;;
    esac
done
set -- "${domains[@]}"
[ $# -ge 1 ] || { echo "usage: $0 <domain>... [--no-cert <domain>]... (every domain, the main one first)"; exit 1; }
# no_cert <domain>: true if it was named with --no-cert
no_cert() { local n; for n in "${nocert[@]}"; do [ "$n" = "$1" ] && return 0; done; return 1; }
for n in "${nocert[@]}"; do
    [[ " $* " == *" $n "* ]] || { echo "ERROR: --no-cert $n: $n is not one of the domains given"; exit 1; }
done

for d in "$@"; do
    [[ "$d" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] || { echo "ERROR: invalid domain: $d"; exit 1; }
    [[ "$d" != git.* ]] || { echo "ERROR: give main domains only ($d); git.<domain> is added automatically"; exit 1; }
done
for f in nginx/gitreflector-common.inc nginx/tree.inc nginx/download.inc web/index-multi.html tools/render-homepage.sh; do
    [ -f "$f" ] || { echo "ERROR: $f missing (run from the repo)"; exit 1; }
done

CONF=/etc/nginx/conf.d/gitreflector.conf
INC=/etc/nginx/gitreflector-common.inc
SITES=/etc/gitreflector/cgit-sites
CACHE=/var/cache/cgit
HOME_DIR=/srv/www/home
[ -f "$CONF" ] || { echo "ERROR: $CONF not found"; exit 1; }
stamp=$(date +%Y%m%d-%H%M%S)

echo "==> Reading paths from current config"
# shellcheck disable=SC2046
eval $(python3 - "$CONF" "$INC" <<'PY'
import os, re, shlex, sys
# After a first run, the shared locations live in the include file
s = "".join(open(f).read() for f in sys.argv[1:] if os.path.exists(f))
def first(pat, name):
    m = re.search(pat, s)
    if not m:
        print(f"echo 'ERROR: could not find {name} in {sys.argv[1]}' >&2; exit 1;"); sys.exit()
    print(f"{name}={shlex.quote(m.group(1))};")
first(r'ssl_certificate\s+([^;\s]+);', 'OLD_CERT')
first(r'ssl_certificate_key\s+([^;\s]+);', 'OLD_KEY')
first(r'SCRIPT_FILENAME\s+(\S*/cgit[^;\s]*);', 'CGIT_CGI')
first(r'SCRIPT_FILENAME\s+(\S*git-http-backend);', 'GIT_HTTP_BACKEND')
first(r'fastcgi_pass\s+([^;\s]+);', 'FCGI')
first(r'GIT_PROJECT_ROOT\s+([^;\s]+);', 'MIRROR_ROOT')
first(r'location \^~ /cgit-static/ \{[^}]*?\balias\s+([^;\s]+?)/?;', 'CGIT_STATIC')
first(r'location \^~ /torrents/ \{[^}]*?\balias\s+([^;\s]+?)/?;', 'TORRENT_ROOT')
first(r'location \^~ /snapshots/ \{[^}]*?\balias\s+([^;\s]+?)/?;', 'SNAPSHOT_ROOT')
PY
)
for v in OLD_CERT OLD_KEY CGIT_CGI GIT_HTTP_BACKEND FCGI MIRROR_ROOT CGIT_STATIC TORRENT_ROOT SNAPSHOT_ROOT; do
    [ -n "${!v:-}" ] || { echo "ERROR: could not determine $v"; exit 1; }
    printf '    %-17s %s\n' "$v" "${!v}"
done

echo "==> Certificates"
declare -A CERT KEY
missing=0
for d in "$@"; do
    if no_cert "$d"; then
        echo "    NO CERT  $d: served over plain HTTP for now (Cloudflare SSL/TLS: Flexible);"
        echo "             add the certificate, then run this again without --no-cert $d"
        continue
    elif [ -f "/etc/pki/tls/certs/$d.pem" ] && [ -f "/etc/pki/tls/private/$d.key" ]; then
        CERT[$d]=/etc/pki/tls/certs/$d.pem; KEY[$d]=/etc/pki/tls/private/$d.key
    elif [ "$d" = "$1" ]; then
        CERT[$d]=$OLD_CERT; KEY[$d]=$OLD_KEY
    else
        echo "    MISSING  $d: create a Cloudflare origin certificate in the $d zone and save it as"
        echo "             /etc/pki/tls/certs/$d.pem and /etc/pki/tls/private/$d.key"
        echo "             (or add --no-cert $d to make every other change now, and serve it over HTTP)"
        missing=1; continue
    fi
    sans=$(openssl x509 -noout -ext subjectAltName -in "${CERT[$d]}" 2>/dev/null | tail -1)
    ok=yes
    for name in "$d" "git.$d"; do
        [[ "$sans" == *"DNS:$name"* || "$sans" == *"DNS:*.$d"* && "$name" == git.* ]] || ok=no
    done
    printf '    %-8s %s  (%s)\n' "$([ $ok = yes ] && echo OK || echo WARNING)" "$d" "${CERT[$d]}"
    [ $ok = yes ] || echo "             certificate doesn't cover both $d and git.$d:${sans}"
done
[ "$missing" = 0 ] || { echo "Nothing was changed."; exit 1; }

echo "==> Backups"
cp -p "$CONF" "$CONF.bak-$stamp"
cp -p /etc/cgitrc "/etc/cgitrc.bak-$stamp"
had_inc=0
if [ -f "$INC" ]; then had_inc=1; cp -p "$INC" "$INC.bak-$stamp"; fi
restore() {
    echo "!!  Restoring previous config"
    cp -p "$CONF.bak-$stamp" "$CONF"
    cp -p "/etc/cgitrc.bak-$stamp" /etc/cgitrc
    if [ "$had_inc" = 1 ]; then cp -p "$INC.bak-$stamp" "$INC"; else rm -f "$INC"; fi
}

echo "==> Homepage -> $HOME_DIR"
install -d -m 755 "$HOME_DIR"
# One copy per domain, each with its own address written in
tools/render-homepage.sh multi https "$HOME_DIR" "$@"
if command -v selinuxenabled >/dev/null && selinuxenabled; then
    if ! matchpathcon -n "$HOME_DIR/index.html" 2>/dev/null | grep -q httpd_sys_content_t; then
        semanage fcontext -a -t httpd_sys_content_t "$HOME_DIR(/.*)?"
    fi
    restorecon -R "$HOME_DIR"
fi

echo "==> cgit: one look per git subdomain"
WEB_USER=$(stat -c %U "$CACHE" 2>/dev/null || echo nginx)
install -d -m 755 "$SITES"
for d in "$@"; do
    g=git.$d
    sites=""
    for o in "$@"; do
        if [ "$o" = "$d" ]; then sites+="<b>git.$o</b> &middot; "
        else sites+="<a href=\"https://git.$o/\">git.$o</a> &middot; "; fi
    done
    cat > "/etc/gitreflector/cgit-header-$d.html" <<EOF
<div style="margin:6px 0 12px;font-size:0.95em">
  <a href="https://$d/">&larr; Home</a> &middot;
  <a href="https://$d/torrents/latest.torrent">Latest torrent</a> &middot;
  <a href="https://$d/torrents/">All torrents</a> &middot;
  <a href="https://$d/torrents/updates.xml">Updates RSS</a> &middot;
  <a href="https://$d/torrents/feed.xml">Torrent RSS</a>
  <span style="float:right">${sites% &middot; }</span>
</div>
EOF
    # cgit can't use variables in these options, so each host gets an include file
    printf 'root-title=%s\nlogo-link=https://%s/\nheader=/etc/gitreflector/cgit-header-%s.html\n' "$g" "$d" "$d" > "$SITES/$g.conf"
    install -d -o "$WEB_USER" -g "$WEB_USER" -m 755 "$CACHE/$g"
done
set_opt() {   # set_opt key value: replace the line, or add it after root-title
    if grep -q "^$1=" /etc/cgitrc; then
        sed -i "s|^$1=.*|$1=$2|" /etc/cgitrc
    else
        sed -i "/^root-title=/a $1=$2" /etc/cgitrc
    fi
}
set_opt root-title "Git mirrors"
set_opt root-desc "Read-only mirrors of public repositories from git hosts"
set_opt virtual-root "/"
sed -i '/^logo-link=/d; /^header=/d' /etc/cgitrc   # now set per host
# shellcheck disable=SC2016  # $HTTP_HOST / $CGIT_REPO_URL are expanded by cgit, not the shell
{
    set_opt cache-root "$CACHE/\$HTTP_HOST"      # cgit's cache doesn't separate hosts
    set_opt clone-url "https://\$HTTP_HOST/git/\$CGIT_REPO_URL.git"
    grep -q "^include=$SITES/" /etc/cgitrc || sed -i "/^root-desc=/a include=$SITES/\$HTTP_HOST.conf" /etc/cgitrc
}
if command -v selinuxenabled >/dev/null && selinuxenabled; then
    restorecon -R /etc/gitreflector "$CACHE" 2>/dev/null || true
fi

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
{
    echo "# /etc/nginx/conf.d/gitreflector.conf (generated by split-domains.sh)"
    echo "#   <domain> -> homepage, git.<domain> -> cgit"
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
    location = /repos { return 301 https://$g/; }
    location ^~ /repos/ { rewrite ^/repos/(.*)\$ https://$g/\$1 permanent; }
    location / { return 301 https://$g\$request_uri; }
    # Paths in /.well-known/ with no file behind them go where everything else does
    location @gitreflector_rest { return 301 https://$g\$request_uri; }
}

# ---- $g: cgit ----
server {
$tls
    server_name $g;
    include /etc/nginx/gitreflector-security.inc;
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

if ! nginx -t; then
    restore; exit 1
fi
systemctl reload nginx
# Unknown names and the bare IP address get no answer, so scans can't find the site here
tools/install-default-server.sh || echo "!!  could not add the default server (above); the site still works"
find "$CACHE" -type f -delete 2>/dev/null || true   # cached pages had the old links

echo
echo "Done."
for d in "$@"; do
    echo "  https://$d/  homepage    https://git.$d/  repositories"
done
cat <<EOF
  Clone:  git clone https://git.<domain>/git/<owner>/<repo>.git
  Torrents, snapshots and RSS work on every name; old /repos/ links redirect.

For each domain in Cloudflare:
  - DNS: proxied (orange cloud) records for <domain> and git.<domain> -> this server
  - SSL/TLS: Full (strict), with the same origin connection settings that fixed the 525
$( [ ${#nocert[@]} -eq 0 ] || echo "  - except ${nocert[*]}, served over plain HTTP for now: set those to Flexible, then
    add their certificates and run this again without --no-cert" )

To undo:
  cp -p $CONF.bak-$stamp $CONF
  cp -p /etc/cgitrc.bak-$stamp /etc/cgitrc
  $( [ "$had_inc" = 1 ] && echo "cp -p $INC.bak-$stamp $INC" || echo "rm -f $INC" )
  systemctl reload nginx
EOF
