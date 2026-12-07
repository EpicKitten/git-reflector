#!/usr/bin/env bash
# One-shot installer for Debian 12+/Ubuntu 22.04+. Run as root from this folder:
#   sudo ./setup-debian.sh
# Safe to re-run after editing config.env (repos.txt in /etc is never overwritten).
set -euo pipefail
cd "$(dirname "$0")"
[ "$(id -u)" -eq 0 ] || { echo "run as root"; exit 1; }
# shellcheck source=config.env
. ./config.env

# A release too old for git-reflector stops here, before anything is installed
tools/check-os.sh
echo "==> Installing packages"
apt-get update -q
apt-get install -y -q --no-install-recommends git nginx fcgiwrap cgit mktorrent ca-certificates curl python3
tools/check-os.sh --tools
if [ "$SEED_WITH_TRANSMISSION" = 1 ]; then
    apt-get install -y -q --no-install-recommends transmission-daemon transmission-cli
fi

echo "==> User and directories"
id gitreflector >/dev/null 2>&1 || useradd --system --home-dir "$STATE_DIR" --shell /usr/sbin/nologin gitreflector
install -d -o gitreflector -g gitreflector -m 2775 "$MIRROR_ROOT" "$SNAPSHOT_ROOT" "$TORRENT_ROOT" "$STATE_DIR" "$TREE_ROOT" "$ARCHIVE_ROOT"
install -d -o www-data -g www-data /var/cache/cgit

echo "==> Config and scripts"
install -d /etc/gitreflector
install -m 644 config.env /etc/gitreflector/config.env
[ -e "$REPO_LIST" ] || install -m 644 repos.txt "$REPO_LIST"
# Lets www-data (cgit/git-http-backend) read repos owned by the gitreflector user
printf '[safe]\n\tdirectory = *\n' > /etc/gitreflector/www-gitconfig
install -m 755 bin/gitreflector-sync bin/gitreflector-github bin/gitreflector-torrent bin/gitreflector-tree bin/gitreflector-doctor bin/gitreflector-add bin/gitreflector-admin /usr/local/bin/
# The repo archive's page; gitreflector-github writes the data next to it
install -m 644 archive/index.html archive/archive.js "$ARCHIVE_ROOT/"
# Tree view pages; gitreflector-tree copies them into $TREE_ROOT with the data
install -d /usr/local/share/gitreflector/tree
install -m 644 tree/* /usr/local/share/gitreflector/tree/
# The repository's settings, with their comments: gitreflector-admin config reads them
install -m 644 config.env /usr/local/share/gitreflector/config.env
# The homepage and its renderer, for gitreflector-admin config to put a new page up
install -d /usr/local/share/gitreflector/tools /usr/local/share/gitreflector/web
install -m 755 tools/render-homepage.sh /usr/local/share/gitreflector/tools/
install -m 644 web/index.html web/index-multi.html /usr/local/share/gitreflector/web/
for f in categories.txt milestones.txt news.txt; do [ -e "/etc/gitreflector/$f" ] || install -m 644 "$f" /etc/gitreflector/; done
# Until the first build finishes, every page shows "being built" instead of a 403/404
for d in "" graph timeline contributors; do
    [ -e "$TREE_ROOT/$d/index.html" ] && continue
    install -d -o gitreflector -g gitreflector -m 2775 "$TREE_ROOT/$d"
    install -m 644 -o gitreflector -g gitreflector tree/building.html "$TREE_ROOT/$d/index.html"
done

# Folders the service may write. Hard links can't cross separate mounts, so use
# one common parent when the mirror/snapshot/torrent folders share one.
if [[ "$MIRROR_ROOT" == /srv/* && "$SNAPSHOT_ROOT" == /srv/* && "$TORRENT_ROOT" == /srv/* ]]; then
    RW_PATHS=/srv
else
    RW_PATHS="$MIRROR_ROOT $SNAPSHOT_ROOT $TORRENT_ROOT"
fi
[[ "$RW_PATHS" == /srv && "$TREE_ROOT" == /srv/* ]] || RW_PATHS+=" $TREE_ROOT"
[[ "$RW_PATHS" == /srv && "$ARCHIVE_ROOT" == /srv/* ]] || RW_PATHS+=" $ARCHIVE_ROOT"

subst() {
    sed -e "s|@DOMAIN@|$DOMAIN|g" -e "s|@SCHEME@|$SCHEME|g" \
        -e "s|@MIRROR_ROOT@|$MIRROR_ROOT|g" -e "s|@SNAPSHOT_ROOT@|$SNAPSHOT_ROOT|g" \
        -e "s|@TORRENT_ROOT@|$TORRENT_ROOT|g" -e "s|@TREE_ROOT@|$TREE_ROOT|g" -e "s|@ARCHIVE_ROOT@|$ARCHIVE_ROOT|g" -e "s|@STATE_DIR@|$STATE_DIR|g" -e "s|@RW_PATHS@|$RW_PATHS|g" "$1"
}

echo "==> Homepage"
install -d -m 755 /srv/www/home /srv/www/home/.well-known /srv/www/home/keybase
tools/render-homepage.sh single "$SCHEME" /srv/www/home "$DOMAIN"
install -d /etc/gitreflector
install -m 644 cgit/header.html /etc/gitreflector/cgit-header.html

echo "==> cgit + nginx"
subst cgit/cgitrc > /etc/cgitrc
subst nginx/tree.inc > /etc/nginx/gitreflector-tree.inc
install -m 644 nginx/download.inc /etc/nginx/gitreflector-download.inc
subst nginx/debian.conf > /etc/nginx/sites-available/gitreflector
ln -sf /etc/nginx/sites-available/gitreflector /etc/nginx/sites-enabled/gitreflector
rm -f /etc/nginx/sites-enabled/default
systemctl enable --now fcgiwrap.socket
nginx -t
systemctl reload nginx || systemctl restart nginx
# Unknown names and the bare IP address get no answer, so scans can't find the site here
tools/install-default-server.sh || echo "!!  could not add the default server (above); the site still works"

if [ "$SEED_WITH_TRANSMISSION" = 1 ]; then
    echo "==> transmission-daemon (RPC on localhost only, no auth)"
    s=/etc/transmission-daemon/settings.json
    systemctl stop transmission-daemon   # it overwrites settings.json on exit
    sed -i -e 's/"rpc-authentication-required": *true/"rpc-authentication-required": false/' \
           -e 's/"rpc-bind-address": *"[^"]*"/"rpc-bind-address": "127.0.0.1"/' \
           -e 's/"rpc-whitelist": *"[^"]*"/"rpc-whitelist": "127.0.0.1,::1"/' "$s"
    usermod -aG gitreflector debian-transmission
    systemctl enable --now transmission-daemon
fi

echo "==> systemd timer"
subst systemd/gitreflector.service > /etc/systemd/system/gitreflector.service
# Runs before every sync and updates git-reflector from this checkout's repository
sed "s|@CHECKOUT@|$(pwd)|g" systemd/gitreflector-update.service > /etc/systemd/system/gitreflector-update.service
install -m 644 systemd/gitreflector.timer /etc/systemd/system/gitreflector.timer
systemctl daemon-reload
systemctl enable --now gitreflector.timer

echo "==> Smoke test"
code=$(curl -s -o /dev/null -w '%{http_code}' -H "Host: $DOMAIN" http://127.0.0.1/ || true)
if [ "$code" = 200 ]; then
    echo "    the homepage responded 200 OK"
else
    echo "    WARN: the homepage returned HTTP $code. Check: journalctl -u nginx; tail /var/log/nginx/error.log"
fi

cat <<EOF

Done. Next steps:
  1. Edit $REPO_LIST
  2. First run (big repos take a while):  systemctl start --no-block gitreflector.service; journalctl -fu gitreflector
     Follow it with:                      journalctl -fu gitreflector
     Check the install any time with:     gitreflector-doctor
  3. TLS:  apt install certbot python3-certbot-nginx && certbot --nginx -d $DOMAIN
        then: sudo tools/install-default-server.sh   (so port 443 also ignores unknown names)
  4. If seeding, open port 51413 TCP+UDP.

  Browse:   $SCHEME://$DOMAIN/
  Clone:    git clone $SCHEME://$DOMAIN/git/<owner>/<repo>.git
  Torrent:  $SCHEME://$DOMAIN/torrents/latest.torrent   (RSS: /torrents/feed.xml)
EOF
