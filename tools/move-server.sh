#!/usr/bin/env bash
# Move git-reflector, every mirror and all its data, to a new computer.
#
# First, on the NEW computer: copy this server's /etc/gitreflector/config.env into a
# checkout of git-reflector and run setup there (sudo ./setup.sh),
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
# A smaller move: with --skip-fetchable after copy and final, repos whose git host still
# has everything this server has are left out, and the new computer's first sync fetches
# them. Repos that are gone, or hold work upstream rewrote or deleted, are still copied.
# The torrent snapshots are left out too, as they hold every repo; a new one is made there.
#   sudo tools/move-server.sh copy  --skip-fetchable [user@]newhost
#   sudo tools/move-server.sh final --skip-fetchable [user@]newhost
#   sudo tools/move-server.sh missing                on the NEW computer: the left-out repos
#                                                    it doesn't have yet. Keep the old server
#                                                    until there are none.
#
# It copies /etc/gitreflector, the mirrors (the .attic too), the snapshots, the repo
# archive, the homepage, torrents and tree view, the state folder (with the private
# author emails) and the certificates nginx uses, to the same paths, over SSH. The
# snapshots stay hard-linked to the mirrors, so they take no extra space there either.
#
# SSH runs as the user who ran sudo, with their keys. The new computer must accept that
# login as root@newhost, or as a user who may run rsync with sudo without a password
# for the move, e.g. in /etc/sudoers.d/move:  youruser ALL=(root) NOPASSWD: /usr/bin/rsync
# To log in with a key file, such as the .pem a cloud host gives you, add -i to copy and
# final. The user who ran sudo must own the file, and nobody else may read it (chmod 600):
#   sudo tools/move-server.sh copy -i ~/newhost.pem [user@]newhost
#
# To end up with two running servers instead of moving, use tools/clone-server.sh. It runs
# this script, with two more options for copy: --exact also deletes there what is gone
# here, and --no-certs leaves the certificates out.
#
# Nothing on this server is changed or deleted, apart from turning its timer off in
# "final". It keeps serving the site until you point DNS at the new computer.
set -euo pipefail
started_in=$PWD
cd "$(dirname "$0")/.."
[ "$(id -u)" -eq 0 ] || { echo "run as root: sudo $0 ${*:-copy|final|finish|missing}"; exit 1; }
CONFIG=${GITREFLECTOR_CONFIG:-/etc/gitreflector/config.env}
[ -f "$CONFIG" ] || { echo "no $CONFIG: is git-reflector installed here?"; exit 1; }
# shellcheck source=/dev/null
. "$CONFIG"
# In a terminal, a line under the output shows that a quiet step is still going
# shellcheck source=tools/progress.sh
. tools/progress.sh
# Written by --skip-fetchable: the repos left out. It is copied with /etc/gitreflector.
SKIPPED=$(dirname "$CONFIG")/move-skipped.txt
skip_fetchable=0 exact=0 certs=1 key="" args=()
cloning=${GITREFLECTOR_CLONING:-0}   # 1: clone-server.sh runs this, and says itself what comes next
usage() { sed -n '2,/^set /p' "$0" | grep '^#' | sed 's/^# \{0,1\}//'; exit 2; }
while [ $# -gt 0 ]; do
    case "$1" in
        --skip-fetchable) skip_fetchable=1 ;;
        --exact) exact=1 ;;
        --no-certs) certs=0 ;;
        -i) key=${2:-}; [ -n "$key" ] || usage; shift ;;
        *) args+=("$1") ;;
    esac
    shift
done
cmd=${args[0]:-} host=${args[1]:-}
# The key's path is from the folder the command was run in, not from the checkout
case "$key" in ""|/*) ;; *) key=$started_in/$key ;; esac

[ "${#args[@]}" -le 2 ] && [[ $host != -* ]] || usage
{ [ "$skip_fetchable" = 0 ] && [ -z "$key" ]; } || [ "$cmd" = copy ] || [ "$cmd" = final ] || usage
{ [ "$exact" = 0 ] && [ "$certs" = 1 ]; } || [ "$cmd" = copy ] || usage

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
        [ "$certs" = 1 ] || break
        case "$p" in /etc/letsencrypt/*) list+=(/etc/letsencrypt) ;; *) list+=("$p") ;; esac
    done
    printf '%s\n' "${list[@]}" | sed 's:/*$::' | sort -u | awk '
        { for (i = 1; i <= n; i++) if (index($0, kept[i] "/") == 1) next; kept[++n] = $0; print }' |
        while IFS= read -r p; do [ -e "$p" ] && printf '%s\n' "$p"; done
}

# SSH as the user who ran sudo (their keys, or the one given with -i); remote rsync as root
as_user=()
if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then as_user=(runuser -u "$SUDO_USER" --); fi
# IdentitiesOnly: don't offer an agent's keys first, as a server gives up after a few
ssh_opts=()
[ -z "$key" ] || ssh_opts=(-o IdentitiesOnly=yes -i "$key")
remote() { ${as_user[@]+"${as_user[@]}"} ssh ${ssh_opts[@]+"${ssh_opts[@]}"} "$host" "$@"; }
# The same command as one line, for rsync -e. It reads '...' as one word, and '' in it as '
ssh_line() {
    local w line=""
    for w in ${as_user[@]+"${as_user[@]}"} ssh ${ssh_opts[@]+"${ssh_opts[@]}"}; do line+=" '${w//\'/\'\'}'"; done
    echo "${line# }"
}

check_key() {
    [ -n "$key" ] || return 0
    [ -f "$key" ] || { echo "ERROR: no key file $key"; exit 1; }
    ${as_user[@]+"${as_user[@]}"} test -r "$key" || {
        echo "ERROR: ${SUDO_USER:-root} can't read $key, and SSH runs as that user."
        echo "Put the key in their home folder, owned by them, with chmod 600."
        exit 1; }
}

check_host() {
    [ -n "$host" ] || usage
    check_key
    progress_start
    echo "==> Checking $host"
    local here there
    # SSH may ask for a password, or about a new host key, and the progress line would draw
    # over the question. So it stays on only when a login that may not ask gets in.
    ssh_opts+=(-o BatchMode=yes -o ConnectTimeout=10)
    if remote true 2>/dev/null; then ssh_asks=0; else ssh_asks=1; progress_stop; fi
    ssh_opts=("${ssh_opts[@]:0:${#ssh_opts[@]}-4}")
    [ "$ssh_asks" = 0 ] || remote true || { echo "ERROR: cannot log in to $host with SSH"; exit 1; }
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
    progress_stop
}

# Fills $excludes with what --skip-fetchable leaves out, as rsync patterns from /
excludes=()
leave_out() {
    local mirrors=${MIRROR_ROOT:-/srv/git/mirrors} snapshots=${SNAPSHOT_ROOT:-/srv/snapshots}
    local torrents=${TORRENT_ROOT:-/srv/www/torrents} state=${STATE_DIR:-/var/lib/gitreflector} name
    rm -f "$SKIPPED"   # a list from an earlier copy no longer holds
    [ "$skip_fetchable" = 1 ] || return 0
    python3 -B tools/move-fetchable.py "$SKIPPED.new"
    mv "$SKIPPED.new" "$SKIPPED"
    while IFS= read -r name; do excludes+=("--exclude=${mirrors%/}/$name.git/"); done < "$SKIPPED"
    # Snapshots hold every repo's files, and their torrents need them. Without the time of
    # the last one, the new computer makes its own after its first sync.
    excludes+=("--exclude=${snapshots%/}/git-mirrors-*" "--exclude=${snapshots%/}/.git-mirrors-*"
        "--exclude=${snapshots%/}/latest" "--exclude=${torrents%/}/*.torrent"
        "--exclude=${torrents%/}/latest.magnet" "--exclude=${state%/}/last-snapshot")
}

copy() {
    local list
    leave_out
    mapfile -t list < <(paths)
    # rsync says nothing until it finds something to copy; its own figures take over then
    [ "$ssh_asks" = 1 ] || progress_start
    echo "==> Copying to $host:"
    printf '    %s\n' "${list[@]}"
    # -a everything as it is, -H hard links (snapshots share the mirrors' pack files),
    # -R the same paths there. Owners go by name: setup made the same users there.
    # --outbuf=N: its figures come at once, also through the progress line's pipe.
    rsync -aHR --info=progress2 --outbuf=N --human-readable -e "$(ssh_line)" --rsync-path="$RSYNC_PATH" \
        ${excludes[@]+"${excludes[@]}"} "$@" "${list[@]}" "$host:/"
    progress_stop
}

case "$cmd" in
copy)
    check_host
    if [ "$exact" = 1 ]; then copy --delete; else copy; fi
    [ "$cloning" = 0 ] || exit 0
    echo
    echo "Copied. Run it again any time to catch up; when you are ready to switch, run:"
    echo "    sudo $0 final$([ "$skip_fetchable" = 0 ] || echo ' --skip-fetchable')$([ -z "$key" ] || printf ' -i %q' "$key") $host"
    ;;
final)
    check_host
    echo "==> Turning off the hourly runs here"
    systemctl disable --now gitreflector.timer
    if sync_running; then
        progress_start
        echo "==> Waiting for this hour's run to finish"
        echo "    journalctl -fu gitreflector shows it"
        while sync_running; do sleep 10; done
        progress_stop
    fi
    # What changed since the last copy; files gone here since then go there too
    copy --delete
    echo
    echo "Done here. This server keeps serving the site, without syncing, until DNS moves."
    echo "On $host, from its git-reflector checkout:"
    echo "    sudo tools/move-server.sh finish"
    if [ -s "$SKIPPED" ]; then
        echo "Keep this server: $(wc -l < "$SKIPPED") repos were left out, and $host has yet to fetch them."
    fi
    ;;
finish)
    [ -z "$host" ] || usage
    sync_running && { echo "ERROR: a sync is running here already"; exit 1; }
    mirrors=${MIRROR_ROOT:-/srv/git/mirrors}
    progress_start
    n=$(find "$mirrors" -mindepth 2 -maxdepth 2 -type d -name '*.git' ! -name '.*' 2>/dev/null | wc -l)
    [ "$n" -gt 0 ] || [ -s "$SKIPPED" ] || { echo "ERROR: no mirrors in $mirrors: run copy and final on the old server first"; exit 1; }
    echo "==> $n mirrors in $mirrors"
    user=$(systemctl show -p User --value gitreflector.service 2>/dev/null); user=${user:-gitreflector}
    if [ -n "$(find "$mirrors" -mindepth 1 -maxdepth 2 ! -user "$user" -print -quit)" ]; then
        echo "    some mirror folders aren't owned by $user; giving them back"
        chown -R "$user:" "$mirrors" "${STATE_DIR:-/var/lib/gitreflector}"
    fi

    progress_stop   # update.sh shows its own
    echo "==> Installing this checkout's scripts and pages over the copied ones"
    DOCTOR_BEFORE_UPDATE=0 ./update.sh || echo "    update.sh failed; run it again once this computer can reach the git host"

    progress_start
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
        echo "    sudo certbot --nginx --redirect -d $DOMAIN"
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
    progress_stop   # so does the doctor
    echo
    gitreflector-doctor || true
    echo
    echo "Follow the first run with: journalctl -fu gitreflector"
    [ "$cloning" = 1 ] || echo "Then point DNS at this computer. Keep the old one until it has moved over."
    if [ -s "$SKIPPED" ]; then
        echo
        echo "$(wc -l < "$SKIPPED") repos were left out of the move, and the first run fetches them. Keep the old"
        echo "computer, and its mirrors, until this says that none are missing:"
        echo "    sudo tools/move-server.sh missing"
    fi
    ;;
missing)
    [ -z "$host" ] || usage
    [ -f "$SKIPPED" ] || { echo "No repos were left out of a move to this computer (no $SKIPPED)."; exit 0; }
    n=0
    while IFS= read -r name; do
        # The sync moves a new repo to this name only once all of it is in
        [ -f "${MIRROR_ROOT:-/srv/git/mirrors}/$name.git/HEAD" ] || { echo "$name"; n=$((n + 1)); }
    done < "$SKIPPED"
    if [ "$n" -gt 0 ]; then
        echo "$n of $(wc -l < "$SKIPPED") repos left out of the move are missing here. The hourly sync fetches them;"
        echo "for one that keeps failing, copy its folder from the old computer."
        exit 1
    fi
    echo "None missing: all $(wc -l < "$SKIPPED") repos left out of the move are here."
    ;;
*) usage ;;
esac
