#!/usr/bin/env bash
# Move git-reflector, every mirror and all its data, to a new computer.
#
# First, on the NEW computer: copy this server's /etc/gitreflector/config.env into a
# checkout of git-reflector and run setup there (setup-debian.sh or setup-fedora.sh),
# then turn its timer off so nothing runs before the data is in:
#     sudo systemctl disable --now gitreflector.timer
#
# Then, from a checkout on THIS (old) server:
#   sudo tools/move-server.sh copy  [user@]newhost   copy everything while this server keeps
#                                                    running; the long part, safe to repeat
#   sudo tools/move-server.sh final [user@]newhost   stop the hourly runs here, wait for one
#                                                    that is going, and copy what changed
# And last, from the checkout on the NEW computer:
#   sudo tools/move-server.sh finish                 put the site together and start syncing
#
# It copies /etc/gitreflector, the mirrors (the .attic too), the snapshots, the repo
# archive, the homepage, torrents and tree view, the state folder (with the private
# author emails) and the certificates nginx uses, to the same paths, over SSH. The
# snapshots stay hard-linked to the mirrors, so they take no extra space there either.
#
# SSH runs as the user who ran sudo, with their keys. The new computer must accept that
# login as root@newhost, or as a user who may run rsync with sudo without a password
# for the move, e.g. in /etc/sudoers.d/move:  youruser ALL=(root) NOPASSWD: /usr/bin/rsync
#
# Nothing on this server is changed or deleted, apart from turning its timer off in
# "final". It keeps serving the site until you point DNS at the new computer.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "$(id -u)" -eq 0 ] || { echo "run as root: sudo $0 ${*:-copy|final|finish}"; exit 1; }
CONFIG=${GITREFLECTOR_CONFIG:-/etc/gitreflector/config.env}
[ -f "$CONFIG" ] || { echo "no $CONFIG: is git-reflector installed here?"; exit 1; }
# shellcheck source=/dev/null
. "$CONFIG"
cmd=${1:-} host=${2:-}
usage() { sed -n '2,/^set /p' "$0" | grep '^#' | sed 's/^# \{0,1\}//'; exit 2; }

sync_running() {
    case "$(systemctl show -p ActiveState --value gitreflector.service 2>/dev/null)" in
        activating|active|reloading) return 0 ;;
    esac
    return 1
}

# What to copy: the data folders, and the certificate files the nginx config names.
# Certbot's are links into /etc/letsencrypt, so all of that goes. Folders inside another
# one on the list are left to it.
paths() {
    local p list=(/etc/gitreflector "${MIRROR_ROOT:-/srv/git/mirrors}" "${SNAPSHOT_ROOT:-/srv/snapshots}"
        "${TORRENT_ROOT:-/srv/www/torrents}" "${TREE_ROOT:-/srv/www/tree}" "${ARCHIVE_ROOT:-/srv/archive}"
        "${STATE_DIR:-/var/lib/gitreflector}" /srv/www/home)
    for p in $(grep -hoE '^\s*ssl_certificate(_key)?\s+[^;[:space:]]+' \
            /etc/nginx/conf.d/gitreflector.conf /etc/nginx/sites-available/gitreflector \
            /etc/nginx/gitreflector-common.inc 2>/dev/null | awk '{print $2}' | sort -u); do
        case "$p" in /etc/letsencrypt/*) list+=(/etc/letsencrypt) ;; *) list+=("$p") ;; esac
    done
    printf '%s\n' "${list[@]}" | sed 's:/*$::' | sort -u | awk '
        { for (i = 1; i <= n; i++) if (index($0, kept[i] "/") == 1) next; kept[++n] = $0; print }' |
        while IFS= read -r p; do [ -e "$p" ] && printf '%s\n' "$p"; done
}

# SSH as the user who ran sudo (their keys); remote rsync as root
ssh_cmd() {
    if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then echo "runuser -u $SUDO_USER -- ssh"; else echo ssh; fi
}
remote() { $(ssh_cmd) "$host" "$@"; }

check_host() {
    [ -n "$host" ] || usage
    echo "==> Checking $host"
    local here there
    remote true || { echo "ERROR: cannot log in to $host with SSH"; exit 1; }
    here=$(cat /etc/machine-id 2>/dev/null || hostname)
    there=$(remote 'cat /etc/machine-id 2>/dev/null || hostname')
    [ "$here" != "$there" ] || { echo "ERROR: $host is this computer"; exit 1; }
    remote 'test -f /etc/gitreflector/config.env' ||
        { echo "ERROR: git-reflector isn't set up on $host yet: copy $CONFIG there and run setup first"; exit 1; }
    if remote 'systemctl is-active --quiet gitreflector.timer || systemctl is-active --quiet gitreflector.service'; then
        echo "ERROR: git-reflector's hourly run is on at $host. Turn it off there first:"
        echo "    sudo systemctl disable --now gitreflector.timer"
        exit 1
    fi
    case "$host" in
        root@*) RSYNC_PATH=rsync ;;
        *) RSYNC_PATH="sudo rsync"
           remote 'sudo -n rsync --version' >/dev/null 2>&1 || {
               echo "ERROR: rsync can't run as root on $host without a password. Log in as root@..., or"
               echo "allow it for the move there (sudo visudo -f /etc/sudoers.d/move):"
               echo "    ${host%@*} ALL=(root) NOPASSWD: /usr/bin/rsync"
               exit 1; } ;;
    esac
}

copy() {
    local list
    mapfile -t list < <(paths)
    echo "==> Copying to $host:"
    printf '    %s\n' "${list[@]}"
    # -a everything as it is, -H hard links (snapshots share the mirrors' pack files),
    # -R the same paths there. Owners go by name: setup made the same users there.
    rsync -aHR --info=progress2 --human-readable -e "$(ssh_cmd)" --rsync-path="$RSYNC_PATH" "$@" "${list[@]}" "$host:/"
}

case "$cmd" in
copy)
    check_host
    copy
    echo
    echo "Copied. Run it again any time to catch up; when you are ready to switch, run:"
    echo "    sudo $0 final $host"
    ;;
final)
    check_host
    echo "==> Turning off the hourly runs here"
    systemctl disable --now gitreflector.timer
    if sync_running; then
        echo "    a run is going; waiting for it to finish (journalctl -fu gitreflector shows it)"
        while sync_running; do sleep 10; done
    fi
    # What changed since the last copy; files gone here since then go there too
    copy --delete
    echo
    echo "Done here. This server keeps serving the site, without syncing, until DNS moves."
    echo "On $host, from its git-reflector checkout:"
    echo "    sudo tools/move-server.sh finish"
    ;;
finish)
    [ -z "$host" ] || usage
    sync_running && { echo "ERROR: a sync is running here already"; exit 1; }
    mirrors=${MIRROR_ROOT:-/srv/git/mirrors}
    n=$(find "$mirrors" -mindepth 2 -maxdepth 2 -type d -name '*.git' ! -name '.*' 2>/dev/null | wc -l)
    [ "$n" -gt 0 ] || { echo "ERROR: no mirrors in $mirrors: run copy and final on the old server first"; exit 1; }
    echo "==> $n mirrors in $mirrors"
    user=$(systemctl show -p User --value gitreflector.service 2>/dev/null); user=${user:-gitreflector}
    if [ -n "$(find "$mirrors" -mindepth 1 -maxdepth 2 ! -user "$user" -print -quit)" ]; then
        echo "    some mirror folders aren't owned by $user; giving them back"
        chown -R "$user:" "$mirrors" "${STATE_DIR:-/var/lib/gitreflector}"
    fi

    echo "==> Installing this checkout's scripts and pages over the copied ones"
    DOCTOR_BEFORE_UPDATE=0 ./update.sh || echo "    update.sh failed; run it again once this computer can reach the git host"

    if command -v selinuxenabled >/dev/null && selinuxenabled; then
        echo "==> SELinux: labelling the copied files"
        mapfile -t list < <(paths)
        restorecon -R "${list[@]}"
    fi

    if [ -s /etc/gitreflector/moved.txt ]; then
        echo "==> Redirects for retired copies"
        gitreflector-admin trim --redirects || true
    fi

    # Several domains: their nginx and cgit setup is made by split-domains.sh, with the
    # certificates that came over
    if compgen -G "/etc/gitreflector/cgit-sites/git.*.conf" >/dev/null && [ ! -f /etc/nginx/gitreflector-common.inc ]; then
        others=$(for f in /etc/gitreflector/cgit-sites/git.*.conf; do f=${f##*/git.}; f=${f%.conf}; [ "$f" = "$DOMAIN" ] || echo "$f"; done | sort | tr '\n' ' ')
        echo
        echo "This site served several domains. Set them up again (the main domain first; check the order):"
        echo "    sudo tools/split-domains.sh $DOMAIN $others"
    elif [ -d /etc/letsencrypt/live/"$DOMAIN" ]; then
        echo
        echo "Your certificate came over. Once DNS points here, put it back in nginx with:"
        echo "    sudo certbot --nginx -d $DOMAIN"
    fi

    if [ "${SEED_WITH_TRANSMISSION:-0}" = 1 ] && [ -L "${TORRENT_ROOT:-/srv/www/torrents}/latest.torrent" ] &&
            command -v transmission-remote >/dev/null; then
        echo "==> Seeding the latest snapshot"
        t=$(readlink -f "${TORRENT_ROOT:-/srv/www/torrents}/latest.torrent"); name=$(basename "$t" .torrent)
        transmission-remote "${TRANSMISSION_RPC:-localhost:9091}" -a "$t" -w "${SNAPSHOT_ROOT:-/srv/snapshots}/$name" >/dev/null ||
            echo "    could not add it to transmission; the next snapshot is added as usual"
    fi

    echo "==> Starting the hourly runs, and one now"
    systemctl enable --now gitreflector.timer
    systemctl start --no-block gitreflector.service
    echo
    gitreflector-doctor || true
    echo
    echo "Follow the first run with: journalctl -fu gitreflector"
    echo "Then point DNS at this computer. Keep the old one until it has moved over."
    ;;
*) usage ;;
esac
