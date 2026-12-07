#!/usr/bin/env bash
# One-shot installer for Fedora (also RHEL/Alma/Rocky 9+ with EPEL). Run as root:
#   sudo ./setup-fedora.sh
# Safe to re-run after editing config.env (repos.txt in /etc is never overwritten).
# Paths that differ between releases (cgit binary, fcgiwrap socket, transmission
# settings) are detected at install time rather than hard-coded.
set -euo pipefail
cd "$(dirname "$0")"
[ "$(id -u)" -eq 0 ] || { echo "run as root"; exit 1; }
# shellcheck source=config.env
. ./config.env

# A release too old for git-reflector stops here, before anything is installed
tools/check-os.sh
echo "==> Installing packages"
pkgs=(git-core nginx fcgiwrap cgit mktorrent python3 policycoreutils-python-utils)
[ "$SEED_WITH_TRANSMISSION" = 1 ] && pkgs+=(transmission-daemon transmission-cli)
dnf install -y --setopt=install_weak_deps=False "${pkgs[@]}"
tools/check-os.sh --tools

echo "==> Detecting paths"
CGIT_CGI=""
while IFS= read -r f; do
    if [ -f "$f" ] && [ -x "$f" ]; then CGIT_CGI=$f; break; fi
done < <(rpm -ql cgit | grep -E '/cgit(\.cgi)?$')
CGIT_STATIC=$(dirname "$(rpm -ql cgit | grep -E '/cgit\.css$' | head -n1)")
GIT_HTTP_BACKEND="$(git --exec-path)/git-http-backend"
for f in "$CGIT_CGI" "$CGIT_STATIC/cgit.css" "$GIT_HTTP_BACKEND"; do
    [ -e "$f" ] || { echo "ERROR: expected file not found: $f"; exit 1; }
done
echo "    cgit:             $CGIT_CGI"
echo "    cgit assets:      $CGIT_STATIC"
echo "    git-http-backend: $GIT_HTTP_BACKEND"

echo "==> fcgiwrap (runs CGIs as the nginx user)"
systemctl enable --now fcgiwrap@nginx.socket
FCGI_SOCKET=$(systemctl show -P Listen fcgiwrap@nginx.socket | awk '{print $1; exit}')
[ -n "$FCGI_SOCKET" ] || { echo "ERROR: could not find fcgiwrap socket path"; exit 1; }
echo "    socket:           $FCGI_SOCKET"

echo "==> User and directories"
id gitreflector >/dev/null 2>&1 || useradd --system --home-dir "$STATE_DIR" --shell /usr/sbin/nologin gitreflector
install -d -o gitreflector -g gitreflector -m 2775 "$MIRROR_ROOT" "$SNAPSHOT_ROOT" "$TORRENT_ROOT" "$STATE_DIR" "$TREE_ROOT" "$ARCHIVE_ROOT"
install -d -o nginx -g nginx /var/cache/cgit

echo "==> Config and scripts"
install -d /etc/gitreflector
install -m 644 config.env /etc/gitreflector/config.env
[ -e "$REPO_LIST" ] || install -m 644 repos.txt "$REPO_LIST"
# Lets the nginx user (cgit/git-http-backend) read repos owned by gitreflector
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
        -e "s|@TORRENT_ROOT@|$TORRENT_ROOT|g" -e "s|@TREE_ROOT@|$TREE_ROOT|g" -e "s|@ARCHIVE_ROOT@|$ARCHIVE_ROOT|g" -e "s|@STATE_DIR@|$STATE_DIR|g" -e "s|@RW_PATHS@|$RW_PATHS|g" \
        -e "s|@CGIT_CGI@|$CGIT_CGI|g" -e "s|@CGIT_STATIC@|$CGIT_STATIC|g" \
        -e "s|@GIT_HTTP_BACKEND@|$GIT_HTTP_BACKEND|g" -e "s|@FCGI_SOCKET@|$FCGI_SOCKET|g" "$1"
}

echo "==> Homepage"
install -d -m 755 /srv/www/home /srv/www/home/.well-known /srv/www/home/keybase
tools/render-homepage.sh single "$SCHEME" /srv/www/home "$DOMAIN"
install -d /etc/gitreflector
install -m 644 cgit/header.html /etc/gitreflector/cgit-header.html

echo "==> cgit + nginx"
[ -f /etc/cgitrc ] && [ ! -f /etc/cgitrc.rpm-orig ] && cp /etc/cgitrc /etc/cgitrc.rpm-orig
subst cgit/cgitrc > /etc/cgitrc
subst nginx/tree.inc > /etc/nginx/gitreflector-tree.inc
install -m 644 nginx/download.inc /etc/nginx/gitreflector-download.inc
subst nginx/fedora.conf > /etc/nginx/conf.d/gitreflector.conf

if command -v selinuxenabled >/dev/null && selinuxenabled; then
    echo "==> SELinux labels and booleans"
    setsebool -P httpd_enable_cgi 1
    for d in "$MIRROR_ROOT" "$SNAPSHOT_ROOT" "$TORRENT_ROOT" "$TREE_ROOT" "$ARCHIVE_ROOT" /srv/www/home; do
        if ! matchpathcon -n "$d" 2>/dev/null | grep -q httpd_sys_content_t; then
            semanage fcontext -a -t httpd_sys_content_t "$d(/.*)?" \
              || semanage fcontext -m -t httpd_sys_content_t "$d(/.*)?"
        fi
        restorecon -R "$d"
    done
    restorecon -R /var/cache/cgit /etc/gitreflector
fi

nginx -t
systemctl enable nginx
systemctl reload nginx 2>/dev/null || systemctl restart nginx
# Unknown names and the bare IP address get no answer, so scans can't find the site here
tools/install-default-server.sh || echo "!!  could not add the default server (above); the site still works"

if [ "$SEED_WITH_TRANSMISSION" = 1 ]; then
    echo "==> transmission-daemon (RPC on localhost only)"
    # First start creates settings.json; it is rewritten on exit, so edit while stopped
    systemctl start transmission-daemon; sleep 3; systemctl stop transmission-daemon
    s=$(find /var/lib/transmission -name settings.json -path '*transmission-daemon*' 2>/dev/null | head -n1)
    if [ -n "$s" ]; then
        sed -i -e 's/"rpc-authentication-required": *true/"rpc-authentication-required": false/' \
               -e 's/"rpc-bind-address": *"[^"]*"/"rpc-bind-address": "127.0.0.1"/' \
               -e 's/"rpc-whitelist": *"[^"]*"/"rpc-whitelist": "127.0.0.1,::1"/' "$s"
        echo "    settings:         $s"
    else
        echo "    WARN: transmission settings.json not found; check RPC is bound to localhost"
    fi
    usermod -aG gitreflector transmission
    systemctl enable --now transmission-daemon
fi

if systemctl is-active -q firewalld; then
    echo "==> firewalld"
    firewall-cmd -q --permanent --add-service=http --add-service=https
    if [ "$SEED_WITH_TRANSMISSION" = 1 ]; then
        firewall-cmd -q --permanent --add-port=51413/tcp --add-port=51413/udp
    fi
    firewall-cmd -q --reload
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
    echo "    cgit responded 200 OK"
else
    echo "    WARN: cgit returned HTTP $code. Check: journalctl -u nginx; tail /var/log/nginx/error.log"
    if command -v selinuxenabled >/dev/null && selinuxenabled; then
        echo "    If it's SELinux, run: sudo tools/selinux-fix.sh"
    fi
fi

cat <<EOF

Done. Next steps:
  1. Edit $REPO_LIST
  2. First run (big repos take a while):  systemctl start --no-block gitreflector.service; journalctl -fu gitreflector
     Follow it with:                      journalctl -fu gitreflector
     Check the install any time with:     gitreflector-doctor
  3. TLS:  dnf install certbot python3-certbot-nginx && certbot --nginx -d $DOMAIN
        then: sudo tools/install-default-server.sh   (so port 443 also ignores unknown names)
  4. After the first sync, check SELinux is happy:  sudo tools/selinux-fix.sh --check

  Browse:   $SCHEME://$DOMAIN/
  Clone:    git clone $SCHEME://$DOMAIN/git/<owner>/<repo>.git
  Torrent:  $SCHEME://$DOMAIN/torrents/latest.torrent   (RSS: /torrents/feed.xml)
EOF
