#!/usr/bin/env bash
# Hardening for an installed server, safe to run again at any time:
#   sudo tools/install-security.sh           everything below
#   sudo tools/install-security.sh --files   only the nginx include files (for setup)
# setup.sh, update.sh (through install-tree.sh) and split-domains.sh run it.
#
#  - /etc/nginx/gitreflector-security.inc in every git-reflector server block: nginx's
#    version hidden, and nosniff, X-Frame-Options and Referrer-Policy on every page
#  - /etc/nginx/gitreflector-hsts.inc: Strict-Transport-Security when SCHEME=https and
#    HSTS_MAX_AGE is set (it is 0, off, by default)
#  - /etc/nginx/gitreflector-crawlers.inc: crawlers turned away when BLOCK_CRAWLERS or
#    BLOCK_AI_CRAWLERS is set (both off by default; tools/crawlers-inc.sh has the lists),
#    web archives' crawlers let in with ALLOW_ARCHIVE_CRAWLERS
#  - BEHIND_CLOUDFLARE=1: nginx sees visitors' own addresses (tools/cloudflare.sh refresh),
#    and the firewall's list of Cloudflare's addresses is kept up to date if it is on
#  - ANUBIS=1: Anubis in front of cgit's pages (tools/install-anubis.sh)
#  - FCGI_WORKERS: how many requests for cgit and clones are answered at once, and at most
#    half of them for one visitor's clones (/etc/nginx/conf.d/gitreflector-clones.conf and
#    /etc/nginx/gitreflector-clones.inc)
#  - more systemd sandboxing for gitreflector.service, and a sandbox for fcgiwrap (which
#    runs cgit and git-http-backend). If cgit or clones stop answering with it, it is
#    taken out again and the site goes on as before.
# Backups are made first; if nginx rejects a change, it is put back.
set -euo pipefail
cd "$(dirname "$0")/.."   # repo root
[ "$(id -u)" -eq 0 ] || { echo "run as root"; exit 1; }
files_only=0
case "${1:-}" in
    --files) files_only=1 ;;
    "") ;;
    *) echo "usage: $0 [--files]"; exit 2 ;;
esac
CONFIG=/etc/gitreflector/config.env
set +u
# shellcheck source=/dev/null
[ -f "$CONFIG" ] && . "$CONFIG"
set -u
SCHEME=${SCHEME:-https} HSTS_MAX_AGE=${HSTS_MAX_AGE:-0} BEHIND_CLOUDFLARE=${BEHIND_CLOUDFLARE:-0}
BLOCK_CRAWLERS=${BLOCK_CRAWLERS:-0} BLOCK_AI_CRAWLERS=${BLOCK_AI_CRAWLERS:-0} ALLOW_ARCHIVE_CRAWLERS=${ALLOW_ARCHIVE_CRAWLERS:-0}
stamp=$(date +%Y%m%d-%H%M%S)
selinux=0
if command -v selinuxenabled >/dev/null && selinuxenabled; then selinux=1; fi

# --- nginx include files ---------------------------------------------------------
HSTS_INC=/etc/nginx/gitreflector-hsts.inc
SEC_INC=/etc/nginx/gitreflector-security.inc
CRAWL_INC=/etc/nginx/gitreflector-crawlers.inc
[[ "$HSTS_MAX_AGE" =~ ^[0-9]+$ ]] || { echo "!!  HSTS_MAX_AGE=$HSTS_MAX_AGE is not a number of seconds; not sending HSTS"; HSTS_MAX_AGE=0; }
{
    echo "# $HSTS_INC (written by tools/install-security.sh from SCHEME and HSTS_MAX_AGE"
    echo "# in $CONFIG; update.sh rewrites it). Included by gitreflector-security.inc and by"
    echo "# every location that sets headers of its own."
    if [ "$SCHEME" = https ] && [ "$HSTS_MAX_AGE" -gt 0 ]; then
        echo "add_header Strict-Transport-Security \"max-age=$HSTS_MAX_AGE\" always;"
    else
        echo "# No HSTS: SCHEME=$SCHEME, HSTS_MAX_AGE=$HSTS_MAX_AGE"
    fi
} > "$HSTS_INC.new"
mv "$HSTS_INC.new" "$HSTS_INC"; chmod 644 "$HSTS_INC"
# Written before gitreflector-security.inc, which includes it
tools/crawlers-inc.sh "$BLOCK_CRAWLERS" "$BLOCK_AI_CRAWLERS" "$ALLOW_ARCHIVE_CRAWLERS" > "$CRAWL_INC.new"
mv "$CRAWL_INC.new" "$CRAWL_INC"; chmod 644 "$CRAWL_INC"
install -m 644 nginx/security.inc "$SEC_INC"
HOME_INC=/etc/nginx/gitreflector-home.inc   # the homepage's location: never cached
install -m 644 nginx/home.inc "$HOME_INC"
[ "$selinux" = 1 ] && restorecon "$HSTS_INC" "$CRAWL_INC" "$SEC_INC" "$HOME_INC" 2>/dev/null || true
[ "$files_only" = 1 ] && exit 0

reload_nginx() { systemctl reload nginx 2>/dev/null || true; }

workers=$(tools/fcgiwrap-workers.sh --count "${FCGI_WORKERS:-0}")
# shellcheck source=tools/progress.sh
. tools/progress.sh
progress_start
echo "==> Security headers"
changed=()
for f in /etc/nginx/conf.d/gitreflector.conf /etc/nginx/sites-available/gitreflector; do
    [ -f "$f" ] || continue
    grep -q 'gitreflector-\(tree\|common\)\.inc' "$f" || continue
    cp -p "$f" "$f.bak-sec-$stamp"
    if [ -n "$(python3 -I tools/nginx-security.py "$f")" ]; then
        changed+=("$f")
        echo "    $f: headers and HSTS added to every server block"
    else
        rm -f "$f.bak-sec-$stamp"
    fi
done
if ! nginx -t -q 2>/dev/null; then
    echo "!!  nginx rejected the security headers; putting the site back as it was:"
    { nginx -t 2>&1 || true; } | sed 's/^/    /' | head -5   # (its failure must not end the script here)
    echo "    (a server_tokens or add_header line of your own in the same server block can clash)"
    for f in "${changed[@]}"; do cp -p "$f.bak-sec-$stamp" "$f"; done
    changed=()
fi
for f in "${changed[@]}"; do rm -f "$f.bak-sec-$stamp"; done
if [ "$SCHEME" = https ] && [ "$HSTS_MAX_AGE" -gt 0 ]; then
    echo "    HSTS: browsers use only HTTPS here for $((HSTS_MAX_AGE / 86400)) days after a visit (HSTS_MAX_AGE)"
fi
case "${BLOCK_CRAWLERS,,}/${BLOCK_AI_CRAWLERS,,}" in
    1/*|on/*|yes/*|true/*|enable/*|enabled/*)
        if grep -q heritrix <(grep '^if (\$http_user_agent' "$CRAWL_INC"); then
            echo "    crawlers: every crawler on the list gets 403 (BLOCK_CRAWLERS)"
        else
            echo "    crawlers: every crawler on the list gets 403 (BLOCK_CRAWLERS), but web archives' (ALLOW_ARCHIVE_CRAWLERS)"
        fi ;;
    */1|*/on|*/yes|*/true|*/enable|*/enabled) echo "    crawlers: AI crawlers get 403 (BLOCK_AI_CRAWLERS)" ;;
esac

# One visitor's clones get at most half of fcgiwrap's processes, so they can't keep everyone
# else waiting. In files of their own (gitreflector-security.inc includes the second one if
# it is there), so that both can go again when nginx doesn't accept them.
CLONES_CONF=/etc/nginx/conf.d/gitreflector-clones.conf CLONES_INC=/etc/nginx/gitreflector-clones.inc
per_visitor=$((workers / 2)); [ "$per_visitor" -ge 1 ] || per_visitor=1
if [ -d /etc/nginx/conf.d ] && nginx -t -q 2>/dev/null; then
    for f in "$CLONES_CONF" "$CLONES_INC"; do rm -f "$f.old"; [ ! -f "$f" ] || cp -p "$f" "$f.old"; done
    cat > "$CLONES_CONF" <<'EOF'
# Written by git-reflector (tools/install-security.sh, which update.sh runs). Who is
# cloning: the visitor's address for a clone or fetch, and nothing (not counted) for any
# other request. The limit is in /etc/nginx/gitreflector-clones.inc.
map $uri $gitreflector_cloner {
    default "";
    ~/git-upload-pack$ $binary_remote_addr;
}
limit_conn_zone $gitreflector_cloner zone=gitreflector_clones:10m;
EOF
    cat > "$CLONES_INC" <<EOF
# Written by git-reflector (tools/install-security.sh, which update.sh runs), from
# FCGI_WORKERS in $CONFIG: how many clones and fetches one visitor can run at once.
# One more is answered with 429 (too many requests).
limit_conn gitreflector_clones $per_visitor;
limit_conn_status 429;
EOF
    chmod 644 "$CLONES_CONF" "$CLONES_INC"
    [ "$selinux" = 1 ] && restorecon "$CLONES_CONF" "$CLONES_INC" 2>/dev/null || true
    if nginx -t -q 2>/dev/null; then
        echo "    clones: at most $per_visitor at once for one visitor"
    else
        echo "!!  nginx rejected the limit on clones; putting it back as it was:"
        { nginx -t 2>&1 || true; } | sed 's/^/    /' | head -5
        for f in "$CLONES_CONF" "$CLONES_INC"; do
            if [ -f "$f.old" ]; then cp -p "$f.old" "$f"; else rm -f "$f"; fi
        done
    fi
    rm -f "$CLONES_CONF.old" "$CLONES_INC.old"
fi
reload_nginx

# --- Cloudflare ---------------------------------------------------------------------
if [ "$BEHIND_CLOUDFLARE" = 1 ] || [ -f /etc/nginx/conf.d/gitreflector-cloudflare.conf ] || [ -f /etc/gitreflector/firewall.nft ]; then
    echo "==> Cloudflare"
    tools/cloudflare.sh refresh || echo "!!  could not refresh the Cloudflare settings (above); the site still works"
fi

# --- Anubis (ANUBIS=1; off by default) ----------------------------------------------
# When it doesn't work, ANUBIS_ERRORS says what to do: stop (exit code 3, the default),
# ignore (go on), or later (do the rest, then exit code 3)
if ! tools/install-anubis.sh; then
    case "${ANUBIS_ERRORS:-stop}" in
        ignore) echo "!!  Anubis has a problem (above); going on anyway" ;;
        later)
            echo "!!  Anubis has a problem (above); doing the rest first"
            trap 'rc=$?; progress_stop; [ "$rc" -ne 0 ] || exit 3' EXIT ;;
        *)
            echo "!!  Anubis has a problem (above); stopping here"
            exit 3 ;;
    esac
fi

# --- systemd sandboxing -------------------------------------------------------------
echo "==> Sandboxing"
if ! command -v systemctl >/dev/null || [ ! -d /run/systemd/system ]; then
    echo "    no systemd running here; skipped"
    exit 0
fi
# The same drop-in for the sync and for the steps that run after it
for svc in gitreflector gitreflector-publish gitreflector-torrent; do
    [ -f "/etc/systemd/system/$svc.service" ] || continue
    install -d "/etc/systemd/system/$svc.service.d"
    if ! cmp -s systemd/gitreflector-sandbox.conf "/etc/systemd/system/$svc.service.d/sandbox.conf"; then
        install -m 644 systemd/gitreflector-sandbox.conf "/etc/systemd/system/$svc.service.d/sandbox.conf"
        echo "    $svc.service: more sandboxing ($svc.service.d/sandbox.conf)"
    fi
done

# fcgiwrap: fcgiwrap.service (Debian, Ubuntu) or one fcgiwrap@<user>.service per user (Fedora)
if systemctl cat fcgiwrap@.service >/dev/null 2>&1; then
    tmpl=fcgiwrap@.service
    unit=$(systemctl list-units --plain --no-legend 'fcgiwrap@*.socket' 2>/dev/null | awk '{print $1; exit}')
    unit=${unit%.socket}
elif systemctl cat fcgiwrap.service >/dev/null 2>&1; then
    tmpl=fcgiwrap.service unit=fcgiwrap
else
    tmpl="" unit=""
fi
if [ -z "$tmpl" ]; then
    echo "    fcgiwrap: no systemd unit found; not sandboxed"
    systemctl daemon-reload
    exit 0
fi
# Does cgit still answer, and git-http-backend? Asked of nginx on this machine. A 502 or
# no answer means fcgiwrap can't run them any more: what was changed is taken out again.
works() {
    local domain=${DOMAIN:-localhost} scheme=$SCHEME port code1 code2 cgit_host cgit_path=/repos/
    cgit_host=$domain
    # Several domains (split-domains.sh): cgit is the whole of git.<domain>
    if [ -f /etc/nginx/gitreflector-common.inc ] && [ -f /etc/nginx/conf.d/gitreflector.conf ]; then
        cgit_host=$(sed -n 's/^[[:space:]]*server_name[[:space:]]\+\(git\.[^;[:space:]]*\).*/\1/p' /etc/nginx/conf.d/gitreflector.conf | head -n 1)
        cgit_host=${cgit_host:-$domain} cgit_path=/
    fi
    port=443; [ "$scheme" = http ] && port=80
    # No TLS yet (before certbot): try plain HTTP. Not when https is only slow to answer
    # (curl's 28: a sync keeps the server busy): port 80 then has just the redirect to it.
    if [ "$scheme" = https ]; then
        local rc=0
        curl -sk -o /dev/null --max-time 5 --resolve "$domain:443:127.0.0.1" "https://$domain/" 2>/dev/null || rc=$?
        if [ "$rc" != 0 ] && [ "$rc" != 28 ]; then scheme=http port=80; fi
    fi
    code1=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 20 --resolve "$cgit_host:$port:127.0.0.1" "$scheme://$cgit_host$cgit_path" 2>/dev/null)
    # A real mirror's refs (git-http-backend runs git upload-pack), else one that isn't there
    local root=${MIRROR_ROOT:-/srv/git/mirrors} repo path=gitreflector-check/none.git want="200 404"
    repo=$(find "$root" -mindepth 2 -maxdepth 2 -type d -name '*.git' 2>/dev/null | head -n 1)
    if [ -n "$repo" ]; then path=${repo#"$root"/} want=200; fi
    code2=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 30 --resolve "$domain:$port:127.0.0.1" "$scheme://$domain/git/$path/info/refs?service=git-upload-pack" 2>/dev/null)
    echo "cgit $code1, git-http-backend $code2"
    case "$code1" in 2??) ;; *) return 1 ;; esac
    [[ " $want " == *" $code2 "* ]]
}

# How many requests fcgiwrap answers at once (FCGI_WORKERS). Its default is one, so a
# single slow clone held up all of cgit.
wdrop=/etc/systemd/system/$tmpl.d/gitreflector-workers.conf
rc=0; new=$(systemctl cat "$tmpl" 2>/dev/null | tools/fcgiwrap-workers.sh --dropin "$workers") || rc=$?
if [ "$rc" = 3 ]; then
    echo "    fcgiwrap: its unit sets a number of processes itself (-c); FCGI_WORKERS is not used"
elif [ "$rc" != 0 ]; then
    echo "!!  fcgiwrap: could not tell how it is started (above); it keeps the number of processes it has"
elif [ -f "$wdrop" ] && [ "$(cat "$wdrop")" = "$new" ]; then
    echo "    fcgiwrap: answers $workers requests at once (up to date)"
else
    old=""; [ ! -f "$wdrop" ] || old=$(cat "$wdrop")
    install -d "$(dirname "$wdrop")"
    printf '%s\n' "$new" > "$wdrop"
    chmod 644 "$wdrop"
    systemctl daemon-reload
    [ -n "$unit" ] && systemctl try-restart "$unit.service" 2>/dev/null || true
    if ! systemctl is-active -q nginx 2>/dev/null; then
        echo "    fcgiwrap: answers $workers requests at once ($wdrop; nginx isn't running, so not checked)"
    elif result=$(works); then
        echo "    fcgiwrap: answers $workers requests at once, FCGI_WORKERS ($wdrop)"
    else
        echo "!!  with $workers fcgiwrap processes, $result: putting it back as it was"
        if [ -n "$old" ]; then printf '%s\n' "$old" > "$wdrop"; else rm -f "$wdrop"; fi
        systemctl daemon-reload
        [ -n "$unit" ] && systemctl try-restart "$unit.service" 2>/dev/null || true
    fi
fi

dropin=/etc/systemd/system/$tmpl.d/gitreflector-sandbox.conf
# cgit's page cache is the only place it writes. With several domains the cache is split
# per host (cache-root=<dir>/$HTTP_HOST): the folder above. "-": fine if it's missing.
cache=$(sed -n 's/^cache-root=//p' /etc/cgitrc 2>/dev/null | tail -1); cache=${cache%/\$HTTP_HOST}
cache=${cache:-/var/cache/cgit}
# Repos under /home or /root must stay readable
protect_home=yes
for d in "${MIRROR_ROOT:-}" "${SNAPSHOT_ROOT:-}" "${TORRENT_ROOT:-}" "${TREE_ROOT:-}" "${ARCHIVE_ROOT:-}" "$cache"; do
    case "$d" in /home|/home/*|/root|/root/*|/run/user/*) protect_home=read-only ;; esac
done
new=$(sed -e "s|@UNIT@|$tmpl|g" -e "s|@CGIT_CACHE@|-$cache|" -e "s|@PROTECT_HOME@|$protect_home|" systemd/fcgiwrap-sandbox.conf)
if [ -f "$dropin" ] && [ "$(cat "$dropin")" = "$new" ]; then
    systemctl daemon-reload
    echo "    fcgiwrap: sandboxed (up to date)"
    exit 0
fi
had=0
if [ -f "$dropin" ]; then had=1; cp -p "$dropin" "$dropin.bak-$stamp"; fi
install -d "$(dirname "$dropin")"
printf '%s\n' "$new" > "$dropin"
chmod 644 "$dropin"
systemctl daemon-reload
# Socket-activated: stopping the service is enough, the next request starts it sandboxed
[ -n "$unit" ] && systemctl try-restart "$unit.service" 2>/dev/null || true

if ! systemctl is-active -q nginx 2>/dev/null; then
    echo "    fcgiwrap: sandboxed ($dropin; nginx isn't running, so not checked)"
elif result=$(works); then
    echo "    fcgiwrap: sandboxed, cgit and clones still answer ($dropin)"
else
    echo "!!  with the sandbox, $result: taking it out again"
    if [ "$had" = 1 ]; then cp -p "$dropin.bak-$stamp" "$dropin"; else rm -f "$dropin"; fi
    systemctl daemon-reload
    [ -n "$unit" ] && systemctl try-restart "$unit.service" 2>/dev/null || true
    echo "    fcgiwrap runs as before. Its journal may say what was refused: journalctl -u ${unit:-fcgiwrap}"
fi
rm -f "$dropin.bak-$stamp"
