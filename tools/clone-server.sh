#!/usr/bin/env bash
# Clone this server, like a cell dividing: one git-reflector becomes two, and both go on
# living. The twin has the same mirrors, archive, lists, settings and history, and syncs
# with the git hosts by itself from then on. Nothing connects the two afterwards.
#
# Run it from a checkout on THIS server. The new computer only needs a fresh Linux with
# SSH: this installs git-reflector there too.
#
#   sudo tools/clone-server.sh [user@]newhost                        a twin of the same site
#   sudo tools/clone-server.sh --domain git2.example.com [user@]newhost
#                                                                    ... with its own address
# Options:
#   --domain NAME      the address the twin is served on. Without it the twin has this
#                      server's address and certificates, to stand in for it or share its
#                      visitors. With it, this server's certificates are left out.
#   -i KEYFILE         log in with this key, such as the .pem a cloud host gives you
#   --skip-fetchable   leave out repos whose git host still has all of them; the twin's
#                      first sync fetches those (see tools/move-server.sh)
#
# What happens:
#   1. checks the new computer, and copies this checkout to /opt/git-reflector there
#   2. runs setup.sh there, with this server's settings
#   3. copies everything (tools/move-server.sh), while this server keeps running: the
#      long part
#   4. pauses this server's hourly runs, copies what changed meanwhile so that the twin
#      gets whole repos, and turns them back on. The site here stays up all along.
#   5. starts the twin
# If it stops halfway, run the same command again: it goes on from what is there.
#
# SSH runs as the user who ran sudo, and must get in with a key, without a password: as
# root@newhost, or as a user who may use sudo there without a password.
#
# The twin gets this server's private files too: its tokens and author emails. Only clone
# to a computer you trust as much as this one. Backups are off there (BACKUP=0), so two
# servers don't write to one backup.
#
# To move to a new computer and retire this one, use tools/move-server.sh instead.
set -euo pipefail
started_in=$PWD
cd "$(dirname "$0")/.."
usage() { sed -n '2,/^set /p' "$0" | grep '^#' | sed 's/^# \{0,1\}//'; exit "${1:-2}"; }
domain="" key="" host="" move_opts=()
while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help) usage 0 ;;
        --domain) domain=${2:-}; [ -n "$domain" ] || usage; shift ;;
        -i) key=${2:-}; [ -n "$key" ] || usage; shift ;;
        --skip-fetchable) move_opts+=(--skip-fetchable) ;;
        -*) usage ;;
        *) [ -z "$host" ] || usage; host=$1 ;;
    esac
    shift
done
[ -n "$host" ] || usage
[ "$(id -u)" -eq 0 ] || { echo "run as root: sudo $0 ..."; exit 1; }
CONFIG=${GITREFLECTOR_CONFIG:-/etc/gitreflector/config.env}
[ -f "$CONFIG" ] || { echo "no $CONFIG: is git-reflector installed here?"; exit 1; }
# shellcheck source=/dev/null
. "$CONFIG"
MIRROR_ROOT=${MIRROR_ROOT:-/srv/git/mirrors}
if [ -n "$domain" ]; then
    [[ "$domain" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ && "$domain" == *.* ]] ||
        { echo "ERROR: --domain takes a host name, lowercase, without http://"; exit 1; }
    [ "$domain" != "$DOMAIN" ] || domain=""   # the same address: as without --domain
fi
[ -z "$domain" ] || move_opts+=(--no-certs)
# The key's path is from the folder the command was run in, not from the checkout
case "$key" in ""|/*) ;; *) key=$started_in/$key ;; esac

# Where the checkout goes on the twin, and a file that is there only while it is being
# made. It is how a second try knows the half-made install is ours to overwrite.
TWIN_DIR=/opt/git-reflector
UNFINISHED=/etc/gitreflector-clone-unfinished

# --- Talking to the twin --------------------------------------------------------
as_user=()
if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then as_user=(runuser -u "$SUDO_USER" --); fi
ssh_opts=(-o ConnectTimeout=20)
if [ -n "$key" ]; then
    [ -f "$key" ] || { echo "ERROR: no key file $key"; exit 1; }
    ssh_opts+=(-o IdentitiesOnly=yes -i "$key")
    move_opts+=(-i "$key")
fi
remote() { ${as_user[@]+"${as_user[@]}"} ssh "${ssh_opts[@]}" "$host" "$@"; }
# ask <command>: the same for a short command that reads nothing
ask() { remote "$@" </dev/null; }
# move-server.sh takes root@ as root too, and uses sudo for every other login
case "$host" in root@*) SUDO="" ;; *) SUDO="sudo -n " ;; esac
# on_twin <script>: run it there as root. It is sent on stdin, so nothing in it shows up in
# the process list, and wrapped so that the commands in it can't read the rest of it.
on_twin() { printf 'set -euo pipefail\nrun() {\n%s\n}\nrun </dev/null\n' "$1" | remote "${SUDO}bash -s"; }

echo "==> Checking $host"
# The first login may ask to trust a new host key; the ones after it may ask nothing
ask true || { echo "ERROR: cannot log in to $host with SSH"; exit 1; }
ssh_opts+=(-o BatchMode=yes)
ask true 2>/dev/null ||
    { echo "ERROR: $host asks for a password. Set up a login with a key first (ssh-copy-id $host)"; exit 1; }
ask "${SUDO}true" 2>/dev/null ||
    { echo "ERROR: ${host%@*} can't use sudo on $host without a password. Log in as root@..., or allow it for now."; exit 1; }
# From here on SSH can't ask anything (BatchMode), so a progress line can't hide a question
# shellcheck source=tools/progress.sh
. tools/progress.sh
progress_start "Checking $host"
here=$(cat /etc/machine-id 2>/dev/null || hostname)
there=$(ask 'cat /etc/machine-id 2>/dev/null || hostname')
[ "$here" != "$there" ] || { echo "ERROR: $host is this computer"; exit 1; }
# A server that is already in use there is never written over
on_twin "
    command -v systemctl >/dev/null || { echo 'ERROR: git-reflector needs systemd, and it is not there'; exit 1; }
    [ ! -e $UNFINISHED ] || { echo '    going on with the clone that was started there'; exit 0; }
    for p in /etc/gitreflector/config.env $TWIN_DIR; do
        [ ! -e \$p ] || { echo \"ERROR: \$p is already there: clone to a computer without git-reflector\"; exit 1; }
    done" || exit 1
# Room for the mirrors, which are nearly always the most of it. What an earlier try copied counts.
if [[ " ${move_opts[*]-} " != *" --skip-fetchable "* ]]; then
    need=$(du -sk "$MIRROR_ROOT" | cut -f1)
    read -r have free < <(on_twin "
        d=$(printf %q "$MIRROR_ROOT") have=0
        [ ! -d \"\$d\" ] || have=\$(du -sk \"\$d\" | cut -f1)
        while [ ! -d \"\$d\" ]; do d=\$(dirname \"\$d\"); done
        echo \"\$have \$(df -k --output=avail \"\$d\" | tail -n 1)\"")
    [[ "$have $free" =~ ^[0-9]+\ [0-9]+$ ]] || { echo "ERROR: could not tell how much room $host has"; exit 1; }
    if [ $((need - have)) -gt "$free" ]; then
        echo "ERROR: the mirrors take $((need / 1048576)) GB, and $host has $(((free + have) / 1048576)) GB for them"
        exit 1
    fi
fi

# --- The twin's settings --------------------------------------------------------
# This server's config.env, with BACKUP=0 and the twin's own address
twin_config() {
    python3 -I - "$CONFIG" "$DOMAIN" "$domain" <<'PY'
import re, sys
path, old, new = sys.argv[1:]
with open(path, encoding="utf-8") as f:
    s = f.read()
def put(key, value):
    global s
    s, n = re.subn(rf"(?m)^{key}=.*$", f"{key}={value}", s)
    if not n:
        s = s.rstrip("\n") + f"\n\n{key}={value}\n"
put("BACKUP", 0)
if new:
    put("DOMAIN", new)
    # https://git.<domain>/ with several domains; most name $DOMAIN and need no change
    s = re.sub(r"(?m)^CGIT_URL=.*$",
               lambda m: re.sub(rf"(?<![A-Za-z0-9-]){re.escape(old)}(?![A-Za-z0-9.-])", new, m[0]), s)
sys.stdout.write(s)
PY
}

# --- This checkout, there -------------------------------------------------------
# As a git bundle, so it works for a private repository too. The twin gets the version
# that runs here, and updates itself from the same repository.
owner=$(stat -c %U .)
as_owner() { if [ "$owner" = root ]; then "$@"; else runuser -u "$owner" -- "$@"; fi; }
branch=$(as_owner git symbolic-ref --quiet --short HEAD) ||
    { echo "ERROR: $(pwd) is not on a branch; the twin couldn't update itself. Run: git checkout main"; exit 1; }
origin=$(as_owner git remote get-url origin)
echo "==> Copying git-reflector itself to $TWIN_DIR on $host"
on_twin "
    touch $UNFINISHED
    $(cat tools/distro.sh)
    command -v git >/dev/null && command -v rsync >/dev/null || pkg_install git rsync"
as_owner git bundle create --quiet - HEAD "refs/heads/$branch" | remote "${SUDO}tee $TWIN_DIR.bundle >/dev/null"
on_twin "
    cd /
    rm -rf $TWIN_DIR
    git clone --quiet --branch $(printf %q "$branch") $TWIN_DIR.bundle $TWIN_DIR
    rm -f $TWIN_DIR.bundle
    cd $TWIN_DIR
    git remote set-url origin $(printf %q "$origin")
    GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND='ssh -o BatchMode=yes' git fetch --quiet origin 2>/dev/null ||
        echo '!!  it cannot read the git-reflector repository from there, so it will not update itself.
    For a private one, give root there a key or token for it.'"

# setup.sh starts the hourly runs, which have to wait until all the data is in
setup_twin() {
    twin_config | remote "${SUDO}tee $TWIN_DIR/config.env >/dev/null"
    on_twin "
        cd $TWIN_DIR
        ./setup.sh
        systemctl disable --now gitreflector.timer
        systemctl stop gitreflector.service gitreflector-publish.service gitreflector-torrent.service"
}
echo "==> Setting it up on $host"
setup_twin

# --- The data -------------------------------------------------------------------
export GITREFLECTOR_CLONING=1
progress_stop   # move-server.sh shows its own
echo
echo "==> First copy, while this server keeps running"
tools/move-server.sh copy ${move_opts[@]+"${move_opts[@]}"} "$host"

# A repo that is fetched while it is copied can arrive with branches whose commits aren't
# there. So the hourly runs stop here for the second copy, which has only little to do.
busy() {
    local u
    for u in gitreflector gitreflector-publish gitreflector-torrent; do
        case "$(systemctl show -p ActiveState --value "$u.service" 2>/dev/null)" in
            activating|active|reloading|deactivating) return 0 ;;
        esac
    done
    return 1
}
paused=0
resume() {
    [ "$paused" = 1 ] || return 0
    paused=0
    systemctl start gitreflector.timer && echo "==> The hourly runs here are back on"
}
# However this ends (an error, Ctrl-C, a lost connection), they come back on. The timer is
# only stopped, not disabled, so a reboot brings it back too.
trap 'resume; progress_stop' EXIT
trap 'exit 130' INT TERM HUP
echo
if systemctl is-active --quiet gitreflector.timer; then
    echo "==> Pausing the hourly runs here (the site stays up)"
    paused=1
    systemctl stop gitreflector.timer
fi
if busy; then
    progress_start
    echo "==> Waiting for this hour's run to finish"
    echo "    gitreflector-admin log shows it"
    # Twice in a row: a sync that ends starts the next step a moment later
    quiet=0
    while [ "$quiet" -lt 2 ]; do
        sleep 5
        if busy; then quiet=0; else quiet=$((quiet + 1)); fi
    done
    progress_stop
fi
echo "==> Second copy: what changed since the first"
tools/move-server.sh copy --exact ${move_opts[@]+"${move_opts[@]}"} "$host"
resume

# --- Two servers ----------------------------------------------------------------
echo
progress_start
echo "==> Bringing the twin to life"
if [ -n "$domain" ]; then
    # Pages and cgit settings made for this server's domains
    on_twin "rm -rf /etc/gitreflector/cgit-sites /etc/gitreflector/cgit-header-*.html /srv/www/home/index-*.html"
fi
# The copy brought this server's settings and homepage: setup puts the twin's own back
setup_twin
on_twin "
    cd $TWIN_DIR
    GITREFLECTOR_CLONING=1 tools/move-server.sh finish
    rm -f $UNFINISHED"

name=${domain:-$DOMAIN}
echo
echo "Done: there are two of them now. This server goes on as before, and the twin on $host"
echo "syncs by itself. What is left for you, on the twin (in $TWIN_DIR):"
if [ -n "$domain" ]; then
    echo "  - Point DNS for $name at it."
    if [ -f /etc/nginx/gitreflector-common.inc ]; then
        echo "  - This site has cgit on its own name. For the same there, with DNS for git.$name too:"
        echo "      sudo tools/split-domains.sh $name     (its header says where certificates go)"
    elif [ "${SCHEME:-https}" = https ]; then
        echo "  - Get its own certificate:  sudo certbot --nginx --redirect -d $name"
        echo "      then: sudo tools/install-default-server.sh"
    fi
    if compgen -G "/srv/www/home/.well-known/canary*" >/dev/null || [ -f /srv/www/home/.well-known/keybase.txt ]; then
        echo "  - The warrant canary and Keybase proof came along as they are, and may name $DOMAIN."
        echo "      Look in /srv/www/home/.well-known/"
    fi
else
    echo "  - Both are $name. Visitors reach the twin once DNS (or a load balancer) points at it."
    echo "  - The certificates are copies. certbot can renew them only on the one DNS points at."
fi
[ "${ANUBIS:-0}" != 1 ] || echo "  - ANUBIS=1: install Anubis's package there, then run sudo ./update.sh"
if systemctl is-enabled --quiet gitreflector-firewall.service 2>/dev/null; then
    echo "  - Let only Cloudflare in there too:  sudo tools/cloudflare.sh firewall on"
fi
[ "${BACKUP:-0}" != 1 ] ||
    echo "  - Backups are off there. Give it a place of its own in /etc/gitreflector/restic.env, then BACKUP=1."
[ ! -s "${GITHUB_TOKEN_FILE:-/etc/gitreflector/github-token}" ] ||
    echo "  - Both use the same GitHub token, so they share its limit of requests an hour."
