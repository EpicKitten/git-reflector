#!/usr/bin/env bash
# Move a server installed under the old name (gitmirror) to gitreflector, in place:
#   sudo tools/migrate-from-gitmirror.sh          # shows what it found, asks, then migrates
#   sudo tools/migrate-from-gitmirror.sh --yes    # no question
#
# Nothing is re-installed from scratch, so the nginx config keeps certbot's TLS lines
# and any edits of yours. Mirrors, snapshots and torrents stay where they are.
# - the gitmirror user and group are renamed (same uid/gid, so no file changes owner)
# - /etc/gitmirror and /var/lib/gitmirror are renamed, and paths in them updated
# - nginx files, /etc/cgitrc and the systemd unit are renamed and their paths updated
# - then tools/install-tree.sh adds the new scripts, the tree view and the homepage
# Everything replaced is copied to /root/gitmirror-migration-<time>/ first. If nginx
# rejects the renamed config, the nginx files are put back and nothing else is done.
# Safe to re-run: each step is skipped once done.
set -euo pipefail
cd "$(dirname "$0")/.."   # repo root
[ "$(id -u)" -eq 0 ] || { echo "run as root"; exit 1; }
for f in tools/install-tree.sh systemd/gitreflector.timer bin/gitreflector-sync; do
    [ -f "$f" ] || { echo "ERROR: $f missing (run from the repo)"; exit 1; }
done
YES=0; [ "${1:-}" = "--yes" ] && YES=1

OLD_ETC=/etc/gitmirror NEW_ETC=/etc/gitreflector
OLD_UNIT=/etc/systemd/system/gitmirror.service OLD_TIMER=/etc/systemd/system/gitmirror.timer
NEW_UNIT=/etc/systemd/system/gitreflector.service NEW_TIMER=/etc/systemd/system/gitreflector.timer
stamp=$(date +%Y%m%d-%H%M%S)
BACKUP=/root/gitmirror-migration-$stamp

# nginx files under their old name -> new name (whichever layout the server uses)
declare -A NGINX_RENAME=(
    [/etc/nginx/conf.d/gitmirror.conf]=/etc/nginx/conf.d/gitreflector.conf
    [/etc/nginx/sites-available/gitmirror]=/etc/nginx/sites-available/gitreflector
    [/etc/nginx/gitmirror-common.inc]=/etc/nginx/gitreflector-common.inc
)
# Only paths are rewritten, never a bare "gitmirror" (a domain could contain it)
fix_paths() {
    sed -i -e 's|/etc/gitmirror\b|/etc/gitreflector|g' -e 's|/var/lib/gitmirror\b|/var/lib/gitreflector|g' \
           -e 's|gitmirror-common\.inc|gitreflector-common.inc|g' \
           -e 's|/usr/local/bin/gitmirror-|/usr/local/bin/gitreflector-|g' \
           -e '1s|^\(# */etc/nginx/.*\)gitmirror|\1gitreflector|' "$@"
}
backup() { for f; do [ -e "$f" ] || continue; mkdir -p "$BACKUP$(dirname "$f")"; cp -a "$f" "$BACKUP$f"; done; }

# ---------------------------------------------------------------- what is there
echo "==> Looking for the gitmirror install"
found=()
[ -d "$OLD_ETC" ] && found+=("$OLD_ETC")
[ -f "$OLD_UNIT" ] && found+=("$OLD_UNIT")
id gitmirror >/dev/null 2>&1 && found+=("user gitmirror")
for f in "${!NGINX_RENAME[@]}"; do [ -e "$f" ] && found+=("$f"); done
[ -L /etc/nginx/sites-enabled/gitmirror ] && found+=(/etc/nginx/sites-enabled/gitmirror)
ls /usr/local/bin/gitmirror-* >/dev/null 2>&1 && found+=(/usr/local/bin/gitmirror-*)
if [ ${#found[@]} -eq 0 ]; then
    if [ -f "$NEW_ETC/config.env" ]; then
        echo "    nothing left under the old name; already migrated."
        echo "    To update the scripts and tree view: sudo tools/install-tree.sh"
        echo "    If the hourly job is off:            sudo systemctl enable --now gitreflector.timer"
        exit 0
    fi
    echo "ERROR: no gitmirror install found (no $OLD_ETC, $OLD_UNIT or gitmirror user)"; exit 1
fi
printf '    %s\n' "${found[@]}"

# The old config tells us where state lives (read it before anything moves)
CONF="$OLD_ETC/config.env"; [ -f "$CONF" ] || CONF="$NEW_ETC/config.env"
[ -f "$CONF" ] || { echo "ERROR: no config.env in $OLD_ETC or $NEW_ETC"; exit 1; }
OLD_STATE=$( . "$CONF"; echo "${STATE_DIR:-/var/lib/gitmirror}")
NEW_STATE=$OLD_STATE
[ "$OLD_STATE" = /var/lib/gitmirror ] && NEW_STATE=/var/lib/gitreflector

# Things that would make a rename clobber something
problems=()
[ -d "$OLD_ETC" ] && [ -e "$NEW_ETC" ] && problems+=("both $OLD_ETC and $NEW_ETC exist; move one aside")
[ "$OLD_STATE" != "$NEW_STATE" ] && [ -d "$OLD_STATE" ] && [ -e "$NEW_STATE" ] \
    && problems+=("both $OLD_STATE and $NEW_STATE exist; move one aside")
id gitmirror >/dev/null 2>&1 && id gitreflector >/dev/null 2>&1 \
    && problems+=("both users gitmirror and gitreflector exist (a setup script was run?); remove the unused one")
for f in "${!NGINX_RENAME[@]}"; do
    [ -e "$f" ] && [ -e "${NGINX_RENAME[$f]}" ] && problems+=("both $f and ${NGINX_RENAME[$f]} exist; keep only the one with your TLS lines")
done
[ -f "$OLD_UNIT" ] && [ -f "$NEW_UNIT" ] && problems+=("both $OLD_UNIT and $NEW_UNIT exist; remove the one not in use")
if [ ${#problems[@]} -gt 0 ]; then
    echo "ERROR: can't migrate safely:"; printf '    - %s\n' "${problems[@]}"; exit 1
fi

cat <<EOF

This will rename the gitmirror install to gitreflector:
    user/group   gitmirror -> gitreflector (same uid/gid)
    settings     $OLD_ETC -> $NEW_ETC
    state        $OLD_STATE -> $NEW_STATE
    nginx, /etc/cgitrc, systemd unit: renamed, paths updated (TLS lines untouched)
then run tools/install-tree.sh (new scripts, tree view, homepage, first tree build).
Backups go to $BACKUP. The hourly job is paused until the end.
EOF
if [ "$YES" = 0 ]; then
    read -r -p "Go ahead? [y/N] " a
    [[ "$a" == [yY]* ]] || { echo "Nothing changed."; exit 1; }
fi
mkdir -p "$BACKUP"

# ---------------------------------------------------------------- stop the old job
echo "==> Pausing the hourly job"
systemctl disable --now gitmirror.timer 2>/dev/null || true
while systemctl is-active -q gitmirror.service 2>/dev/null; do
    echo "    a sync is running; waiting for it to finish (Ctrl-C to stop here, nothing changed yet)"
    sleep 30
done

# ---------------------------------------------------------------- nginx (first: the only step that can be refused)
echo "==> nginx"
backup "${!NGINX_RENAME[@]}" /etc/nginx/sites-enabled/gitmirror
# Other nginx files (e.g. split-domain extras) that point at the old paths
mapfile -t others < <(grep -rlE '/etc/gitmirror\b|gitmirror-common\.inc' /etc/nginx 2>/dev/null \
                      | grep -vE '/gitmirror(\.conf|-common\.inc)?$|\.bak-' || true)
backup "${others[@]}"
renamed=()
for f in "${!NGINX_RENAME[@]}"; do
    [ -e "$f" ] || continue
    mv "$f" "${NGINX_RENAME[$f]}"; renamed+=("$f")
    fix_paths "${NGINX_RENAME[$f]}"
    echo "    $f -> ${NGINX_RENAME[$f]}"
done
if [ -L /etc/nginx/sites-enabled/gitmirror ]; then
    rm /etc/nginx/sites-enabled/gitmirror
    ln -sf /etc/nginx/sites-available/gitreflector /etc/nginx/sites-enabled/gitreflector
    echo "    sites-enabled link renamed"
fi
for f in "${others[@]}"; do fix_paths "$f"; echo "    $f: paths updated"; done
if ! nginx -t; then
    echo "!!  nginx rejected the renamed config; putting the old files back"
    for f in "${renamed[@]}"; do rm -f "${NGINX_RENAME[$f]}"; done
    rm -f /etc/nginx/sites-enabled/gitreflector
    [ -d "$BACKUP/etc/nginx" ] && cp -a "$BACKUP/etc/nginx/." /etc/nginx/
    systemctl enable --now gitmirror.timer 2>/dev/null || true
    echo "    Old setup restored and running. Nothing else was changed."
    exit 1
fi

# ---------------------------------------------------------------- user and folders
echo "==> User and folders"
if id gitmirror >/dev/null 2>&1; then
    usermod -l gitreflector gitmirror
    getent group gitmirror >/dev/null && groupmod -n gitreflector gitmirror
    echo "    user gitmirror -> gitreflector (uid $(id -u gitreflector))"
fi
if [ -d "$OLD_ETC" ]; then
    backup "$OLD_ETC"
    mv "$OLD_ETC" "$NEW_ETC"
    echo "    $OLD_ETC -> $NEW_ETC"
fi
if [ "$OLD_STATE" != "$NEW_STATE" ] && [ -d "$OLD_STATE" ]; then
    mv "$OLD_STATE" "$NEW_STATE"
    echo "    $OLD_STATE -> $NEW_STATE"
fi
[ "$(getent passwd gitreflector | cut -d: -f6)" = "$NEW_STATE" ] || usermod -d "$NEW_STATE" gitreflector
# Paths inside the settings folder: config.env, cgit headers, split-domain cgit files
mapfile -t etc_files < <(grep -rlE '/etc/gitmirror\b|/var/lib/gitmirror\b' "$NEW_ETC" 2>/dev/null || true)
for f in "${etc_files[@]}"; do fix_paths "$f"; echo "    $f: paths updated"; done
sed -i -E '/^[[:space:]]*#/s/\bgitmirror(-tree)?\b/gitreflector\1/g' "$NEW_ETC/config.env"   # comments only
if grep -vE '^[[:space:]]*#' "$NEW_ETC/config.env" | grep -q 'gitmirror'; then
    echo "    NOTE: these settings still mention gitmirror (left as is; check they're right):"
    grep -nE '^[^#]*gitmirror' "$NEW_ETC/config.env" | sed 's/^/        /'
fi

echo "==> cgit"
if grep -qE '/etc/gitmirror\b' /etc/cgitrc 2>/dev/null; then
    backup /etc/cgitrc
    fix_paths /etc/cgitrc
    echo "    /etc/cgitrc: paths updated"
fi
systemctl reload nginx   # now that the paths the new config names exist

echo "==> Old scripts"
for f in /usr/local/bin/gitmirror-*; do
    [ -e "$f" ] || continue
    backup "$f"; rm "$f"; echo "    removed $f"
done

echo "==> systemd unit"
if [ -f "$OLD_UNIT" ]; then
    backup "$OLD_UNIT" "$OLD_TIMER"
    # Rename in place so any edits of yours (timeouts, paths) carry over
    cp -p "$OLD_UNIT" "$NEW_UNIT"
    fix_paths "$NEW_UNIT"
    sed -i -E 's/^(User|Group)=gitmirror$/\1=gitreflector/' "$NEW_UNIT"
    rm -f "$OLD_UNIT" "$OLD_TIMER"
    echo "    $OLD_UNIT -> $NEW_UNIT"
fi
install -m 644 systemd/gitreflector.timer "$NEW_TIMER"
systemctl daemon-reload

if command -v selinuxenabled >/dev/null && selinuxenabled; then
    restorecon -R "$NEW_ETC" "$NEW_STATE" 2>/dev/null || true
fi

# ---------------------------------------------------------------- the rest is a normal upgrade
echo "==> Renamed. Now adding the new scripts and the tree view"
echo
if ! tools/install-tree.sh; then
    echo
    echo "!!  install-tree.sh stopped (see above). The rename is done; fix the problem, then run:"
    echo "        sudo tools/install-tree.sh && sudo systemctl enable --now gitreflector.timer"
    exit 1
fi

echo
echo "==> Starting the hourly job"
systemctl enable --now gitreflector.timer
systemctl list-timers gitreflector.timer --no-pager | head -2
cat <<EOF

Migrated. Logs from now on: journalctl -u gitreflector   (older ones: journalctl -u gitmirror)
Backups of everything replaced: $BACKUP
EOF
