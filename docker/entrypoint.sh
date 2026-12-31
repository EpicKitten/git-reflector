#!/usr/bin/env bash
# Starts git-reflector in its Docker container: does at every start what the installers
# do once (settings, example lists, homepage, cgit and nginx files filled in from
# config.env), then runs fcgiwrap, nginx, transmission (SEED_WITH_TRANSMISSION=1) and
# the hourly timer. If one of them stops, the container stops, so Docker can restart it.
#
# Settings: /etc/gitreflector/config.env (made on the first start), and environment
# variables with the same names, which win over the file. Not settings, but for the
# container itself:
#   GITREFLECTOR_RUN_AT_START=1   a full run as soon as the container starts (0: wait
#                                 for the next hour)
set -euo pipefail
umask 0002

SHARE=/opt/gitreflector           # this repository, as copied into the image
ETC=/etc/gitreflector
CONFIG=$ETC/config.env
RUN=/run/gitreflector
MOVED_DIR=$(dirname "${GITREFLECTOR_NGINX_MOVED:-/var/lib/gitreflector/nginx/gitreflector-moved.inc}")
log() { printf '%s gitreflector: %s\n' "$(date -u +%FT%TZ)" "$*"; }
die() { log "ERROR: $*"; exit 1; }

[ "$(id -u)" != 0 ] || die "this image runs as the gitreflector user; start it without --user root"
for d in "$ETC" /srv /var/lib/gitreflector; do
    [ -w "$d" ] || die "$d is not writable by $(id -un) (uid $(id -u)). For a bind mount: chown -R $(id -u):$(id -g) <host folder>"
done
[ -w /run ] && [ -w /tmp ] || die "/run and /tmp must be writable: give them a tmpfs (--tmpfs /run --tmpfs /tmp)"
mkdir -p "$RUN/nginx/tmp" "$MOVED_DIR"
rm -f "$RUN/run-now" "$RUN/run.result" "$RUN/run.started" "$RUN/publish.result"

# --- Settings ---------------------------------------------------------------------
# Names that config.env knows (commented-out ones too) can be given as environment variables
mapfile -t keys < <(sed -n 's/^#\{0,1\}\([A-Z][A-Z0-9_]*\)=.*/\1/p' "$SHARE/config.env" | sort -u)
if [ ! -e "$CONFIG" ]; then
    # The repository's config.env, with what fits a container: no self-update (a new
    # image is the update) and the address given to the container, if any
    sed -e "s|^DOMAIN=.*|DOMAIN=${DOMAIN:-localhost}|" -e "s|^SCHEME=.*|SCHEME=${SCHEME:-http}|" \
        -e 's|^AUTO_UPDATE=.*|AUTO_UPDATE=0|' "$SHARE/config.env" > "$CONFIG"
    log "made $CONFIG (edit it, or set the settings as environment variables)"
fi
if ! grep -q '/run/gitreflector/env.conf' "$CONFIG"; then
    cat >> "$CONFIG" <<'EOF'

# Docker: settings given to the container as environment variables win over the lines
# above. The container writes them to this file at every start.
if [ -r /run/gitreflector/env.conf ]; then . /run/gitreflector/env.conf; fi
EOF
fi
{
    echo "# Written at every start from the container's environment; don't edit."
    from_env=" "
    for k in "${keys[@]}"; do
        [ -n "${!k+x}" ] || continue
        printf '%s=%q\n' "$k" "${!k}"
        from_env+="$k "
    done
    # CGIT_URL is made from DOMAIN and SCHEME when config.env is read: make it again
    # after a new address, unless it was set to something of its own
    if [[ "$from_env" != *" CGIT_URL "* && ( "$from_env" == *" DOMAIN "* || "$from_env" == *" SCHEME "* ) ]] &&
       grep -qxF 'CGIT_URL=$SCHEME://$DOMAIN/repos/' "$CONFIG"; then
        echo 'CGIT_URL=$SCHEME://$DOMAIN/repos/'
    fi
    echo "# A new image is how the container is updated: update.sh does not run here"
    echo "AUTO_UPDATE=0"
} > "$RUN/env.conf"

set +u
# shellcheck source=/dev/null
. "$CONFIG"
set -u
# TREE=0 used to turn off the timeline and contributors too: a config.env from then, with no
# lines for them, keeps them off
if [ "${TREE:-1}" = 0 ]; then
    for k in TIMELINE CONTRIBUTORS; do
        [ -n "${!k+x}" ] || { printf -v "$k" 0; echo "$k=0" >> "$RUN/env.conf"; }
    done
fi
DOMAIN=${DOMAIN:-localhost} SCHEME=${SCHEME:-http}
MIRROR_ROOT=${MIRROR_ROOT:-/srv/git/mirrors} SNAPSHOT_ROOT=${SNAPSHOT_ROOT:-/srv/snapshots}
TORRENT_ROOT=${TORRENT_ROOT:-/srv/www/torrents} TREE_ROOT=${TREE_ROOT:-/srv/www/tree}
ARCHIVE_ROOT=${ARCHIVE_ROOT:-/srv/archive} STATE_DIR=${STATE_DIR:-/var/lib/gitreflector}
REPO_LIST=${REPO_LIST:-$ETC/repos.txt}
[[ "$DOMAIN" =~ ^[A-Za-z0-9.-]+$ ]] || die "DOMAIN must be a host name, not '$DOMAIN'"
[[ "$SCHEME" =~ ^https?$ ]] || die "SCHEME must be http or https, not '$SCHEME'"
# Only the volumes keep what is written; the rest of the filesystem is read-only
for v in MIRROR_ROOT SNAPSHOT_ROOT TORRENT_ROOT TREE_ROOT ARCHIVE_ROOT; do
    [[ "${!v}" == /srv/* ]] || die "$v=${!v} is not in the /srv volume"
done
[[ "$STATE_DIR" == /var/lib/gitreflector || "$STATE_DIR" == /var/lib/gitreflector/* ]] ||
    die "STATE_DIR=$STATE_DIR is not in the /var/lib/gitreflector volume"
[[ "$REPO_LIST" == "$ETC"/* || "$REPO_LIST" == /srv/* ]] || die "REPO_LIST=$REPO_LIST is not in a volume"

# --- Folders, lists and pages (as setup.sh and update.sh do) ------------------------
install -d -m 2775 "$MIRROR_ROOT" "$SNAPSHOT_ROOT" "$TORRENT_ROOT" "$STATE_DIR" "$TREE_ROOT" "$ARCHIVE_ROOT" \
    "$STATE_DIR/cgit-cache"
# The example lists only when there is none yet: yours are never replaced
[ -e "$REPO_LIST" ] || { install -m 664 "$SHARE/repos.txt" "$REPO_LIST"; log "made $REPO_LIST from the example: edit it"; }
for f in categories.txt milestones.txt news.txt; do
    [ -e "$ETC/$f" ] || install -m 664 "$SHARE/$f" "$ETC/"
done
# The links above cgit's pages: a header an earlier version installed (known by its
# checksum, as in tools/install-tree.sh) is replaced; one edited by hand stays
case "$(sha1sum 2>/dev/null < "$ETC/cgit-header.html" | cut -d' ' -f1)" in
    14f9af553f4da6c4bb86ec0b9119ed180b8e4df3|084357e71e7852ac670274682450c2dde3857f83)
        install -m 664 "$SHARE/cgit/header.html" "$ETC/cgit-header.html" ;;
esac
[ -e "$ETC/cgit-header.html" ] || install -m 664 "$SHARE/cgit/header.html" "$ETC/cgit-header.html"
# Lets cgit and git-http-backend read the repos whoever owns them (copied-in mirrors),
# and allows partial clones (--filter=blob:none only)
bash "$SHARE/tools/www-gitconfig.sh" "$ETC/www-gitconfig"
bash "$SHARE/tools/install-page.sh" 664 "$ARCHIVE_ROOT" "$SHARE/archive/index.html" "$SHARE/archive/archive.js"
# The stats page; gitreflector-stats writes its data.json next to it
install -d -m 2775 "$TREE_ROOT/stats"
bash "$SHARE/tools/install-page.sh" 664 "$TREE_ROOT/stats" "$SHARE/stats/index.html" "$SHARE/stats/stats.js" "$SHARE/stats/stats.css"
for d in "" graph timeline contributors; do
    [ -e "$TREE_ROOT/$d/index.html" ] && continue
    case $d in timeline) on=${TIMELINE:-1} ;; contributors) on=${CONTRIBUTORS:-1} ;; *) on=${TREE:-1} ;; esac
    [ "$on" != 0 ] || continue
    install -d -m 2775 "$TREE_ROOT/$d"
    install -m 664 "$SHARE/tree/building.html" "$TREE_ROOT/$d/index.html"
done
# A tree view built by an older image gets this image's pages (its data is kept)
if [ -f "$TREE_ROOT/data/meta.json" ]; then
    /usr/local/bin/gitreflector-tree --pages >/dev/null 2>&1 || log "WARN could not refresh the tree view's pages"
fi
install -d -m 2775 /srv/www/home /srv/www/home/.well-known /srv/www/home/keybase
"$SHARE/tools/render-homepage.sh" single "$SCHEME" /srv/www/home "$DOMAIN" >/dev/null
# The blocklist: older lines get all the fields, and its public copy is written for /blocklist.txt
# (and the list of trimmed repos for /moved.txt, and the repo list for /repos.txt and /repo_sources.txt)
/usr/local/bin/gitreflector-admin block --migrate >/dev/null 2>&1 || log "WARN could not update the blocklist (gitreflector-admin block --migrate)"

# --- cgit and nginx, filled in from the settings ------------------------------------
subst() {
    sed -e "s|@DOMAIN@|$DOMAIN|g" -e "s|@SCHEME@|$SCHEME|g" \
        -e "s|@MIRROR_ROOT@|$MIRROR_ROOT|g" -e "s|@SNAPSHOT_ROOT@|$SNAPSHOT_ROOT|g" \
        -e "s|@TORRENT_ROOT@|$TORRENT_ROOT|g" -e "s|@TREE_ROOT@|$TREE_ROOT|g" \
        -e "s|@ARCHIVE_ROOT@|$ARCHIVE_ROOT|g" -e "s|@STATE_DIR@|$STATE_DIR|g" "$1"
}
subst "$SHARE/cgit/cgitrc" | sed "s|^cache-root=.*|cache-root=$STATE_DIR/cgit-cache|" > "$RUN/cgitrc"
# Redirects for repos retired by gitreflector-admin trim live in the state volume
subst "$SHARE/nginx/tree.inc" |
    sed "s|include /etc/nginx/gitreflector-moved\*\.inc;|include $MOVED_DIR/gitreflector-moved*.inc;|" \
    > "$RUN/nginx/gitreflector-tree.inc"
# HSTS (SCHEME=https and HSTS_MAX_AGE), for the proxy in front to pass on
hsts=${HSTS_MAX_AGE:-0}
if [ "$SCHEME" = https ] && [[ "$hsts" =~ ^[0-9]+$ ]] && [ "$hsts" -gt 0 ]; then
    echo "add_header Strict-Transport-Security \"max-age=$hsts\" always;" > "$RUN/nginx/gitreflector-hsts.inc"
else
    echo "# no HSTS (SCHEME=$SCHEME, HSTS_MAX_AGE=$hsts)" > "$RUN/nginx/gitreflector-hsts.inc"
fi
# Crawlers turned away (BLOCK_CRAWLERS, BLOCK_AI_CRAWLERS; both off by default), and web
# archives' let in anyway (ALLOW_ARCHIVE_CRAWLERS)
"$SHARE/tools/crawlers-inc.sh" "${BLOCK_CRAWLERS:-0}" "${BLOCK_AI_CRAWLERS:-0}" "${ALLOW_ARCHIVE_CRAWLERS:-0}" > "$RUN/nginx/gitreflector-crawlers.inc"
# The image is Debian: its paths for cgit and git-http-backend. Port 80 without root
# (Docker allows it in the container's own network); no IPv6 listener, which fails where
# the container has no IPv6; fcgiwrap's socket in /run/gitreflector
subst "$SHARE/nginx/gitreflector.conf" | sed -e "s|@CGIT_CGI@|/usr/lib/cgit/cgit.cgi|g" \
    -e "s|@CGIT_STATIC@|/usr/share/cgit|g" -e "s|@GIT_HTTP_BACKEND@|/usr/lib/git-core/git-http-backend|g" \
    -e 's|^\([[:space:]]*\)listen 80;|\1listen 80 default_server;|' \
    -e '/listen \[::\]:80;/d' -e "s|@FCGI_SOCKET@|$RUN/fcgiwrap.socket|g" \
    > "$RUN/nginx/site.conf"
nginx -t -q || die "nginx does not accept the configuration (above)"

# --- Run ---------------------------------------------------------------------------
pids=()
stop() {
    # Everything this script started, a running sync's git processes too, is in its
    # process group: stop them all, and wait for them (Docker allows 10s, compose 30s)
    trap '' TERM INT
    log "stopping"
    kill -TERM 0 2>/dev/null || true
    wait || true
    exit "${1:-0}"
}
trap stop TERM INT

rm -f "$RUN/fcgiwrap.socket"
fcgiwrap -c "$("$SHARE/tools/fcgiwrap-workers.sh" --count "${FCGI_WORKERS:-0}")" -s "unix:$RUN/fcgiwrap.socket" &
pids+=($!)
nginx -g 'daemon off;' &
pids+=($!)
rm -f "$RUN/transmission.pid"

if [ "${SEED_WITH_TRANSMISSION:-0}" = 1 ]; then
    # RPC on localhost only, without a password, as setup.sh sets it up
    rpc_port=${TRANSMISSION_RPC:-localhost:9091}; rpc_port=${rpc_port##*:}
    install -d -m 2775 "$STATE_DIR/transmission"
    transmission-daemon -f -g "$STATE_DIR/transmission" -T --rpc-bind-address 127.0.0.1 \
        -a '127.0.0.1,::1' -p "$rpc_port" -P 51413 --no-portmap --log-level=error &
    pids+=($!)
    echo "$!" > "$RUN/transmission.pid"
    log "seeding with transmission (open port 51413 TCP and UDP)"
fi

# The hourly timer: a few minutes past every hour (like RandomizedDelaySec=5min), and at
# once when asked (gitreflector-run --now, or systemctl start gitreflector.service).
# Runs never overlap: gitreflector-run takes a lock.
(
    trap 'exit 0' TERM
    [ "${GITREFLECTOR_RUN_AT_START:-1}" = 1 ] && touch "$RUN/run-now"
    while :; do
        now=$(date +%s)
        next=$(( (now / 3600 + 1) * 3600 + RANDOM % 300 ))
        date -u -d "@$next" '+%a %Y-%m-%d %H:%M:%S UTC' > "$RUN/next-run"
        while [ "$(date +%s)" -lt "$next" ] && [ ! -e "$RUN/run-now" ]; do sleep 10 & wait $!; done
        rm -f "$RUN/run-now"
        /usr/local/bin/gitreflector-run || true
    done
) &
pids+=($!)
echo "${pids[-1]}" > "$RUN/timer.pid"

log "serving $SCHEME://$DOMAIN/ on port 80; the hourly runs log here"
wait -n "${pids[@]}" || true
log "ERROR: a service stopped; stopping the container"
stop 1
