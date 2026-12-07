#!/usr/bin/env bash
# Guided first install: asks a few questions, then runs the steps a new server needs.
#   sudo ./onboard.sh
#
#  1. checks the system (tools/check-os.sh)
#  2. asks for the domain, the site's title and the main settings, and writes them
#     into this checkout's config.env
#  3. runs setup.sh, which installs what this system needs
#  4. adds the repos you give it (gitreflector-add) and an optional GitHub token
#  5. TLS: a Let's Encrypt certificate with certbot, or leaves it to you
#  6. makes nginx ignore requests for other names and the bare IP address
#     (tools/install-default-server.sh), once every port is set up
#  7. runs gitreflector-doctor, and starts the first sync if you want
#
# Every question shows its default in [brackets]; Enter keeps it. Run again to change
# answers: setup is safe to re-run, and repos already listed are kept.
set -euo pipefail
cd "$(dirname "$0")"
[ "$(id -u)" -eq 0 ] || { echo "run as root:  sudo ./onboard.sh"; exit 1; }
[ -r /dev/tty ] || { echo "ERROR: onboard.sh asks questions; run it in a terminal (or use setup.sh)"; exit 1; }
for f in config.env setup.sh tools/distro.sh tools/check-os.sh tools/install-default-server.sh bin/gitreflector-add; do
    [ -f "$f" ] || { echo "ERROR: $f missing (run from the repo)"; exit 1; }
done

# ask <prompt> <default>: the answer, or the default on Enter
ask() {
    local a
    read -r -p "  $1 [$2]: " a </dev/tty || true
    printf '%s' "${a:-$2}"
}
# confirm <prompt> <y|n>: true for yes
confirm() {
    local a
    while :; do
        a=$(ask "$1 (y/n)" "$2")
        case ${a,,} in y|yes) return 0 ;; n|no) return 1 ;; esac
    done
}
# set_conf KEY VALUE: set KEY in this checkout's config.env, quoted as the shell reads it
set_conf() {
    local v=$2
    [[ "$v" =~ ^[A-Za-z0-9._:/@+-]*$ ]] || v="'${v//\'/\'\\\'\'}'"
    python3 - "$1" "$v" <<'PY'
import re, sys
key, val = sys.argv[1], sys.argv[2]
s = open("config.env").read()
line = f"{key}={val}"
s, n = re.subn(rf"(?m)^{re.escape(key)}=.*$", lambda m: line, s, count=1)
if not n:
    s = s.rstrip("\n") + "\n" + line + "\n"
open("config.env", "w", newline="\n").write(s)
PY
}
# Current value of a setting: the installed config, else this checkout's
current() {
    local f=config.env
    [ -f /etc/gitreflector/config.env ] && f=/etc/gitreflector/config.env
    ( set +u; . "$f"; eval "printf '%s' \"\${$1:-}\"" )
}

echo "git-reflector: guided install"
echo
echo "==> Checking this system"
tools/check-os.sh
# shellcheck source=tools/distro.sh
. tools/distro.sh
name=$( . /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-this system}")
if [ -z "$PKG" ] && [ "${GITREFLECTOR_SKIP_PACKAGES:-0}" != 1 ]; then
    echo "ERROR: no package manager setup knows on $name (apt, dnf, yum, pacman, zypper)."
    echo "       Install git, nginx, fcgiwrap, cgit, mktorrent, python3 and curl yourself, then"
    echo "       run again with GITREFLECTOR_SKIP_PACKAGES=1."
    exit 1
fi
command -v systemctl >/dev/null || { echo "ERROR: git-reflector needs systemd (no systemctl here). Docker: see README."; exit 1; }
setup=./setup.sh
echo "    $name: packages from ${PKG:-(installed by hand)}"

if [ -f /etc/gitreflector/config.env ]; then
    echo
    echo "    git-reflector is already installed here. Setup rewrites the nginx config, which"
    echo "    drops certbot's TLS lines (this script can run certbot again). To only update,"
    echo "    use: sudo ./update.sh"
    confirm "Go on anyway?" n || exit 0
fi

echo
echo "==> Settings (written into config.env)"
while :; do
    DOMAIN=$(ask "Domain the site is served on (e.g. git.example.com)" "$(current DOMAIN)")
    [[ "$DOMAIN" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ && "$DOMAIN" == *.* && "$DOMAIN" != *example.com ]] && break
    echo "    give the real host name, lowercase, without http:// (it must point at this server)"
done
TITLE=$(ask "Homepage title (Enter: the domain)" "$(current SITE_TITLE)")

echo
echo "    Behind Cloudflare's proxy (orange cloud), nginx is told to log and rate-limit"
echo "    visitors by their own address, and only Cloudflare can be let in to ports 80 and"
echo "    443 at the end, so the server can't be found by its address."
CF=0; confirm "Is the site behind Cloudflare's proxy?" "$([ "$(current BEHIND_CLOUDFLARE)" = 1 ] && echo y || echo n)" && CF=1

TLS=n
if [ "$CF" = 0 ]; then
    echo
    echo "    TLS: certbot can get a free Let's Encrypt certificate now. It needs the domain's"
    echo "    DNS to point at this server, and port 80 open."
    confirm "Get a certificate with certbot after setup?" y && TLS=y
else
    echo "    TLS: add a Cloudflare origin certificate to the nginx config yourself later (README)."
fi
SCHEME=http; [ "$TLS" = y ] && SCHEME=https
[ "$TLS" = y ] || SCHEME=$(ask "Address scheme the public will use (https if a proxy in front does TLS)" "$( [ "$CF" = 1 ] && echo https || current SCHEME)")
[[ "$SCHEME" == http || "$SCHEME" == https ]] || SCHEME=https

AUTO=0; confirm "Update git-reflector automatically from its repository before every sync?" "$([ "$(current AUTO_UPDATE)" = 0 ] && echo n || echo y)" && AUTO=1

echo
echo "    Seeding the torrents yourself (transmission) shares this server's real IP address"
echo "    with every peer and tracker. Without it, the torrents are seeded over HTTP from"
echo "    $DOMAIN (the web seed)."
SEED=0; confirm "Seed with transmission?" "$([ "$(current SEED_WITH_TRANSMISSION)" = 1 ] && echo y || echo n)" && SEED=1

set_conf DOMAIN "$DOMAIN"
set_conf SCHEME "$SCHEME"
set_conf SITE_TITLE "$TITLE"
set_conf AUTO_UPDATE "$AUTO"
set_conf SEED_WITH_TRANSMISSION "$SEED"
set_conf BEHIND_CLOUDFLARE "$CF"
echo "    saved in $(pwd)/config.env (other settings: see the comments in that file)"

echo
echo "==> Installing ($setup)"
"$setup"
# shellcheck source=config.env
. ./config.env

echo
echo "==> Repos to mirror"
listed=$(grep -cvE '^[[:space:]]*(#|$)' "$REPO_LIST" 2>/dev/null || true)
echo "    $REPO_LIST lists ${listed:-0}. Add more now: one address per line"
echo "    (https://<host>/<owner>/<repo>), an empty line to finish."
urls=()
while :; do
    read -r -p "  repo: " u </dev/tty || break
    [ -n "$u" ] || break
    urls+=("$u")
done
[ ${#urls[@]} -eq 0 ] || /usr/local/bin/gitreflector-add "${urls[@]}" || echo "!!  some repos weren't added (above)"

echo
echo "    A GitHub token raises GitHub's API limit from 60 to 5000 requests an hour, which"
echo "    the repo archive (issues, releases, wikis) needs. A fine-grained token with no"
echo "    permissions added is enough. Enter to skip."
if [ ! -s "$GITHUB_TOKEN_FILE" ]; then
    read -r -s -p "  GitHub token: " tok </dev/tty || tok=""
    echo
    if [ -n "$tok" ]; then
        (umask 027; printf '%s\n' "$tok" > "$GITHUB_TOKEN_FILE")
        chown root:gitreflector "$GITHUB_TOKEN_FILE"; chmod 640 "$GITHUB_TOKEN_FILE"
        echo "    saved in $GITHUB_TOKEN_FILE"
    fi
    unset tok
else
    echo "    $GITHUB_TOKEN_FILE already has one; kept"
fi

if [ "$TLS" = y ]; then
    echo
    echo "==> TLS certificate (certbot)"
    if ! command -v certbot >/dev/null; then
        pkg_install certbot || true
    fi
    # --redirect: plain HTTP sends visitors on to HTTPS
    if certbot --nginx --redirect -d "$DOMAIN"; then
        echo "    $SCHEME://$DOMAIN/ now has a certificate (certbot renews it on its own)"
    else
        echo "!!  certbot failed (above). The site is up over plain HTTP; fix DNS or the firewall,"
        echo "    then run: sudo certbot --nginx --redirect -d $DOMAIN && sudo tools/install-default-server.sh"
    fi
fi

echo
echo "==> Hiding the server from scans of its address"
tools/install-default-server.sh || echo "!!  could not add the default server (above); the site still works"

if [ "$CF" = 1 ]; then
    echo
    echo "==> Only Cloudflare in to ports 80 and 443 (tools/cloudflare.sh firewall on)"
    echo "    Needs the DNS record to be proxied through Cloudflare already; SSH isn't touched."
    if confirm "Turn the firewall on now?" y; then
        tools/cloudflare.sh firewall on || echo "!!  not turned on (above); run it later: sudo tools/cloudflare.sh firewall on"
    fi
fi

echo
echo "==> Checking the install (gitreflector-doctor)"
/usr/local/bin/gitreflector-doctor || true

echo
if confirm "Start the first sync now? (big repos take a while)" y; then
    systemctl start --no-block gitreflector.service
    echo "    started; follow it with: journalctl -fu gitreflector"
fi

cat <<EOF

Done.
  Browse:   $SCHEME://$DOMAIN/
  Clone:    git clone $SCHEME://$DOMAIN/git/<owner>/<repo>.git
  Add repos later:     sudo gitreflector-add <url>...
  Change settings:     sudo gitreflector-admin config
  Check the server:    gitreflector-doctor
$( [ "$SEED" = 1 ] && echo "  Seeding: open port 51413 TCP and UDP." )
  Behind Cloudflare: sudo tools/cloudflare.sh firewall on  lets only Cloudflare reach
  ports 80 and 443, so the server can't be found by asking it for $DOMAIN directly.
EOF
