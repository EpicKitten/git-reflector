#!/usr/bin/env bash
# One-shot installer for Linux. Run as root from this folder:
#   sudo ./setup.sh
# Safe to re-run after editing config.env (repos.txt in /etc is never overwritten).
#
# Tested on Debian 12+, Ubuntu 22.04+, Fedora 38+ and RHEL/Alma/Rocky 9+ (with EPEL);
# also made for Arch and openSUSE. Needs systemd, and nginx, fcgiwrap and cgit from the
# system's packages. What differs between systems is found here, not hard-coded:
#   - the package manager: apt, dnf/yum, pacman or zypper (tools/distro.sh)
#   - the cgit program and its CSS, git-http-backend, and fcgiwrap's socket and user
#   - where nginx reads sites from: sites-enabled/ (Debian, Ubuntu) or conf.d/
#   - SELinux labels when SELinux is on, and the firewall (firewalld or ufw) when one runs
#   - security headers, HSTS and systemd sandboxing (tools/install-security.sh)
#   - transmission's service, user and settings file, when seeding
# GITREFLECTOR_SKIP_PACKAGES=1 skips installing packages, for a system where you put
# them there yourself (the check after it still runs).
set -euo pipefail
cd "$(dirname "$0")"
[ "$(id -u)" -eq 0 ] || { echo "run as root"; exit 1; }
# shellcheck source=config.env
. ./config.env
# shellcheck source=tools/distro.sh
. tools/distro.sh
command -v systemctl >/dev/null || { echo "ERROR: git-reflector needs systemd (no systemctl here). Docker: see README."; exit 1; }
selinux=0
if command -v selinuxenabled >/dev/null && selinuxenabled; then selinux=1; fi

# A release too old for git-reflector stops here, before anything is installed
tools/check-os.sh
# In a terminal, a line under the output says what is running and for how long
# shellcheck source=tools/progress.sh
. tools/progress.sh
progress_start
echo "==> Installing packages${PKG:+ ($PKG)}"
# pygments and markdown: cgit's file pages in colour, READMEs formatted on the about page;
# bash-completion: Tab completes the commands' options (completions/gitreflector)
want=(git nginx fcgiwrap cgit mktorrent python3 pygments markdown curl ca-certificates bash-completion)
[ "$SEED_WITH_TRANSMISSION" = 1 ] && want+=(transmission)
[ "$selinux" = 1 ] && want+=(semanage)
if [ "${GITREFLECTOR_SKIP_PACKAGES:-0}" = 1 ]; then
    echo "    skipped (GITREFLECTOR_SKIP_PACKAGES=1)"
elif ! pkg_install "${want[@]}"; then
    echo "ERROR: installing packages failed (above). Nothing else was changed."
    case "$PKG" in
        dnf|yum) echo "       On RHEL, Alma, Rocky or CentOS Stream, cgit, fcgiwrap and mktorrent come from EPEL:"
                 echo "       dnf install epel-release (RHEL: see https://docs.fedoraproject.org/en-US/epel/)" ;;
    esac
    exit 1
fi
tools/check-os.sh --tools
for p in git nginx fcgiwrap mktorrent python3 curl; do
    command -v "$p" >/dev/null || { echo "ERROR: $p is not installed"; exit 1; }
done

echo "==> Detecting paths"
# pkg_files <package>: the files a package installed, where the package manager can say
pkg_files() {
    case "$PKG" in
        apt-get) dpkg -L "$1" 2>/dev/null || true ;;
        dnf|yum|zypper) rpm -q "$1" >/dev/null 2>&1 && rpm -ql "$1" || true ;;
        pacman) pacman -Qlq "$1" 2>/dev/null || true ;;
    esac
}
CGIT_CGI=""
while IFS= read -r f; do
    if [ -f "$f" ] && [ -x "$f" ]; then CGIT_CGI=$f; break; fi
done < <(pkg_files cgit | grep -E '/cgit(\.cgi)?$'
         printf '%s\n' /usr/lib/cgit/cgit.cgi /usr/libexec/cgit/cgit.cgi /var/www/cgi-bin/cgit \
             /srv/www/cgi-bin/cgit/cgit.cgi /usr/share/webapps/cgit/cgit.cgi)
CGIT_STATIC=""
for f in $(pkg_files cgit | grep -E '/cgit\.css$') /usr/share/cgit/cgit.css /usr/share/webapps/cgit/cgit.css \
         /srv/www/htdocs/cgit/cgit.css /var/www/cgit/cgit.css; do
    if [ -f "$f" ]; then CGIT_STATIC=$(dirname "$f"); break; fi
done
GIT_HTTP_BACKEND="$(git --exec-path)/git-http-backend"
[ -n "$CGIT_CGI" ] || { echo "ERROR: the cgit program was not found; is cgit installed?"; exit 1; }
[ -n "$CGIT_STATIC" ] || { echo "ERROR: cgit's cgit.css was not found; is cgit installed?"; exit 1; }
[ -x "$GIT_HTTP_BACKEND" ] || { echo "ERROR: expected file not found: $GIT_HTTP_BACKEND"; exit 1; }
echo "    cgit:             $CGIT_CGI"
echo "    cgit assets:      $CGIT_STATIC"
echo "    git-http-backend: $GIT_HTTP_BACKEND"

# The user nginx runs as: its config's "user" line, else the usual name for this system
WEB_USER=$(sed -n 's/^[[:space:]]*user[[:space:]]\{1,\}\([^[:space:];]\{1,\}\).*/\1/p' /etc/nginx/nginx.conf 2>/dev/null | head -n1)
if [ -z "$WEB_USER" ]; then
    for u in www-data nginx http wwwrun; do id "$u" >/dev/null 2>&1 && { WEB_USER=$u; break; }; done
fi
id "${WEB_USER:-}" >/dev/null 2>&1 || { echo "ERROR: could not tell which user nginx runs as"; exit 1; }
echo "    nginx user:       $WEB_USER"

echo "==> fcgiwrap (runs cgit and git-http-backend)"
if systemctl cat fcgiwrap@.socket >/dev/null 2>&1; then
    # One instance per user (Fedora, RHEL): run it as nginx's user
    FCGI_UNIT=fcgiwrap@$WEB_USER
    CGI_USER=$WEB_USER
elif systemctl cat fcgiwrap.socket >/dev/null 2>&1; then
    FCGI_UNIT=fcgiwrap
    CGI_USER=$(systemctl show -P User fcgiwrap.service 2>/dev/null || true)
    if [ -z "$CGI_USER" ] || [ "$CGI_USER" = root ]; then
        # cgit must not run as root: run it as nginx's user, with a socket nginx can open
        CGI_USER=$WEB_USER
        web_group=$(id -gn "$WEB_USER")
        install -d /etc/systemd/system/fcgiwrap.service.d /etc/systemd/system/fcgiwrap.socket.d
        printf '[Service]\nUser=%s\nGroup=%s\n' "$WEB_USER" "$web_group" \
            > /etc/systemd/system/fcgiwrap.service.d/gitreflector.conf
        printf '[Socket]\nSocketUser=%s\nSocketGroup=%s\nSocketMode=0660\n' "$WEB_USER" "$web_group" \
            > /etc/systemd/system/fcgiwrap.socket.d/gitreflector.conf
        systemctl daemon-reload
        systemctl stop fcgiwrap.service fcgiwrap.socket 2>/dev/null || true
        echo "    runs as $WEB_USER (systemd drop-ins in /etc/systemd/system/fcgiwrap.*.d/)"
    fi
else
    echo "ERROR: fcgiwrap has no systemd socket unit here (fcgiwrap.socket or fcgiwrap@.socket)"
    exit 1
fi
systemctl enable --now "$FCGI_UNIT.socket"
FCGI_SOCKET=$(systemctl show -P Listen "$FCGI_UNIT.socket" | awk '{print $1; exit}')
[ -n "$FCGI_SOCKET" ] || { echo "ERROR: could not find fcgiwrap's socket path"; exit 1; }
echo "    socket:           $FCGI_SOCKET ($FCGI_UNIT.socket, as $CGI_USER)"

echo "==> User and directories"
id gitreflector >/dev/null 2>&1 || useradd --system --home-dir "$STATE_DIR" --shell /usr/sbin/nologin gitreflector
install -d -o gitreflector -g gitreflector -m 2775 "$MIRROR_ROOT" "$SNAPSHOT_ROOT" "$TORRENT_ROOT" "$STATE_DIR" "$TREE_ROOT" "$ARCHIVE_ROOT"
install -d -o "$CGI_USER" -g "$(id -gn "$CGI_USER")" /var/cache/cgit

echo "==> Config and scripts"
install -d /etc/gitreflector
install -m 644 config.env /etc/gitreflector/config.env
[ -e "$REPO_LIST" ] || install -m 644 repos.txt "$REPO_LIST"
# Lets the web user (cgit/git-http-backend) read repos owned by the gitreflector user,
# and allows partial clones (--filter=blob:none only)
bash tools/www-gitconfig.sh /etc/gitreflector/www-gitconfig
# What the commands load: the progress lines they show in a terminal, and the saved issues' files
install -d /usr/local/lib/gitreflector
install -m 644 tools/progress.sh tools/gitreflector_progress.py tools/gitreflector_issues.py /usr/local/lib/gitreflector/
install -m 755 bin/gitreflector-sync bin/gitreflector-github bin/gitreflector-torrent bin/gitreflector-tree bin/gitreflector-stats bin/gitreflector-publish bin/gitreflector-backup bin/gitreflector-doctor bin/gitreflector-add bin/gitreflector-admin bin/gitreflector-links /usr/local/bin/
# Tab completion for the commands above, with help text
tools/install-completion.sh
# cgit's filters: file pages in colour, READMEs on the about page (/etc/cgitrc names them)
install -m 755 cgit/gitreflector-highlight cgit/gitreflector-about cgit/gitreflector-commit /usr/local/lib/gitreflector/
# The repo archive's page; gitreflector-github writes the data next to it
bash tools/install-page.sh 644 "$ARCHIVE_ROOT" archive/index.html archive/archive.js
# The stats page (/stats/); gitreflector-stats writes its data next to it after each sync
install -d -o gitreflector -g gitreflector -m 2775 "$TREE_ROOT/stats"
bash tools/install-page.sh 644 "$TREE_ROOT/stats" stats/index.html stats/stats.js stats/stats.css
# Tree view, timeline and contributors pages; gitreflector-tree copies them into $TREE_ROOT with the data
install -d /usr/local/share/gitreflector/{tree,timeline,contributors}
install -m 644 tree/* /usr/local/share/gitreflector/tree/
install -m 644 timeline/* /usr/local/share/gitreflector/timeline/
install -m 644 contributors/* /usr/local/share/gitreflector/contributors/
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
    case $d in timeline) on=${TIMELINE:-1} ;; contributors) on=${CONTRIBUTORS:-1} ;; *) on=${TREE:-1} ;; esac
    [ "$on" != 0 ] || continue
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

# Several domains (tools/split-domains.sh wrote the nginx config): setup run again keeps
# that layout. The nginx site is left as it is, the homepage is written for every domain,
# and cgit gets each git.<domain>'s own title, Home link and logo link back after the
# one-site /etc/cgitrc below.
multi_sites=()
if [ -f /etc/nginx/gitreflector-common.inc ] && grep -q 'generated by split-domains.sh' /etc/nginx/conf.d/gitreflector.conf 2>/dev/null; then
    mapfile -t multi_sites < <(sed -n 's/^[[:space:]]*server_name[[:space:]]\+\([^;]*\);.*/\1/p' /etc/nginx/conf.d/gitreflector.conf |
                               tr ' ' '\n' | grep -E '^[A-Za-z0-9.-]+$' | grep -v '^git\.' | awk '!seen[$0]++')
fi

echo "==> Homepage"
install -d -m 755 /srv/www/home /srv/www/home/.well-known /srv/www/home/keybase
if [ ${#multi_sites[@]} -gt 0 ]; then
    tools/render-homepage.sh multi "$SCHEME" /srv/www/home "${multi_sites[@]}"
else
    tools/render-homepage.sh single "$SCHEME" /srv/www/home "$DOMAIN"
fi
install -d /etc/gitreflector
# The public copies of the blocklist, moved.txt and the repo list, at /blocklist.txt,
# /moved.txt and /repos.txt (gitreflector-admin block and trim keep them current)
/usr/local/bin/gitreflector-admin block --migrate >/dev/null 2>&1 || true
install -m 644 cgit/header.html /etc/gitreflector/cgit-header.html

echo "==> cgit + nginx"
# The packaged /etc/cgitrc is kept once, before it is first replaced
if [ -f /etc/cgitrc ] && ! head -n1 /etc/cgitrc | grep -q 'read-only mirror browser' &&
   [ ! -f /etc/cgitrc.orig ] && [ ! -f /etc/cgitrc.rpm-orig ]; then
    cp /etc/cgitrc /etc/cgitrc.orig
fi
subst cgit/cgitrc > /etc/cgitrc
[ ${#multi_sites[@]} -eq 0 ] || tools/cgit-sites.sh "${multi_sites[@]}"
subst nginx/tree.inc > /etc/nginx/gitreflector-tree.inc
install -m 644 nginx/download.inc /etc/nginx/gitreflector-download.inc
# Headers and HSTS that every server block includes (gitreflector-security.inc)
tools/install-security.sh --files
NGINX_CONF=/etc/nginx/nginx.conf
if [ ${#multi_sites[@]} -gt 0 ]; then
    # The split-domains layout stays; a one-site config beside it would fight it for the names
    echo "    site:             /etc/nginx/conf.d/gitreflector.conf (several domains: kept as it is)"
elif [ -d /etc/nginx/sites-enabled ] && grep -Eq '^[[:space:]]*include[[:space:]]+[^;]*sites-enabled' "$NGINX_CONF"; then
    # Debian, Ubuntu: a site in sites-available/, turned on by a link in sites-enabled/
    install -d /etc/nginx/sites-available
    subst nginx/gitreflector.conf > /etc/nginx/sites-available/gitreflector
    ln -sf /etc/nginx/sites-available/gitreflector /etc/nginx/sites-enabled/gitreflector
    rm -f /etc/nginx/sites-enabled/default
    echo "    site:             /etc/nginx/sites-available/gitreflector"
else
    # Everywhere else: conf.d/. Arch's nginx.conf doesn't read conf.d/ at all, so the
    # line that does is added at the top of its http block (a backup is kept)
    install -d /etc/nginx/conf.d
    if ! grep -Eq '^[[:space:]]*include[[:space:]]+(/etc/nginx/)?conf\.d/\*\.conf;' "$NGINX_CONF"; then
        cp -p "$NGINX_CONF" "$NGINX_CONF.bak-$(date +%Y%m%d-%H%M%S)"
        sed -i -E '0,/^[[:space:]]*http[[:space:]]*\{/s||&\n    include /etc/nginx/conf.d/*.conf;|' "$NGINX_CONF"
        grep -q 'include /etc/nginx/conf.d/\*.conf;' "$NGINX_CONF" ||
            { echo "ERROR: could not make $NGINX_CONF read /etc/nginx/conf.d/*.conf; add it to its http block"; exit 1; }
        echo "    $NGINX_CONF: now reads /etc/nginx/conf.d/*.conf"
    fi
    subst nginx/gitreflector.conf > /etc/nginx/conf.d/gitreflector.conf
    echo "    site:             /etc/nginx/conf.d/gitreflector.conf"
fi

if [ "$selinux" = 1 ]; then
    echo "==> SELinux labels and booleans"
    if command -v semanage >/dev/null; then
        setsebool -P httpd_enable_cgi 1
        for d in "$MIRROR_ROOT" "$SNAPSHOT_ROOT" "$TORRENT_ROOT" "$TREE_ROOT" "$ARCHIVE_ROOT" /srv/www/home; do
            if ! matchpathcon -n "$d" 2>/dev/null | grep -q httpd_sys_content_t; then
                semanage fcontext -a -t httpd_sys_content_t "$d(/.*)?" \
                  || semanage fcontext -m -t httpd_sys_content_t "$d(/.*)?"
            fi
            restorecon -R "$d"
        done
        restorecon -R /var/cache/cgit /etc/gitreflector
    else
        echo "    WARN: SELinux is on but semanage is missing; nginx may be refused the files."
        echo "          Install it ($(pkg_hint semanage)) and run setup again."
    fi
fi

nginx -t
systemctl enable nginx
systemctl reload nginx 2>/dev/null || systemctl restart nginx
# Unknown names and the bare IP address get no answer, so scans can't find the site here
tools/install-default-server.sh || echo "!!  could not add the default server (above); the site still works"

if [ "$SEED_WITH_TRANSMISSION" = 1 ]; then
    echo "==> transmission-daemon (RPC on localhost only, no auth)"
    tr_unit=""
    for u in transmission-daemon transmission; do
        systemctl cat "$u.service" >/dev/null 2>&1 && { tr_unit=$u; break; }
    done
    if [ -z "$tr_unit" ]; then
        echo "    WARN: no transmission service found; seeding is left to you"
    else
        tr_user=$(systemctl show -P User "$tr_unit.service"); tr_user=${tr_user:-transmission}
        # settings.json is rewritten on exit, so edit it while stopped. Debian keeps it in
        # /etc; elsewhere it is in the user's home, made by the first start.
        s=/etc/transmission-daemon/settings.json
        if [ ! -f "$s" ]; then
            home=$(getent passwd "$tr_user" | cut -d: -f6)
            s=$(find "${home:-/var/lib/transmission}" -name settings.json -path '*transmission-daemon*' 2>/dev/null | head -n1)
            if [ -z "$s" ]; then
                systemctl start "$tr_unit"; sleep 3
                s=$(find "${home:-/var/lib/transmission}" -name settings.json -path '*transmission-daemon*' 2>/dev/null | head -n1)
            fi
        fi
        systemctl stop "$tr_unit"
        if [ -n "$s" ] && [ -f "$s" ]; then
            sed -i -e 's/"rpc-authentication-required": *true/"rpc-authentication-required": false/' \
                   -e 's/"rpc-bind-address": *"[^"]*"/"rpc-bind-address": "127.0.0.1"/' \
                   -e 's/"rpc-whitelist": *"[^"]*"/"rpc-whitelist": "127.0.0.1,::1"/' "$s"
            echo "    settings:         $s"
        else
            echo "    WARN: transmission's settings.json not found; check RPC is bound to localhost"
        fi
        id "$tr_user" >/dev/null 2>&1 && usermod -aG gitreflector "$tr_user"
        systemctl enable --now "$tr_unit"
    fi
fi

if systemctl is-active -q firewalld 2>/dev/null; then
    echo "==> firewalld"
    firewall-cmd -q --permanent --add-service=http --add-service=https
    if [ "$SEED_WITH_TRANSMISSION" = 1 ]; then
        firewall-cmd -q --permanent --add-port=51413/tcp --add-port=51413/udp
    fi
    firewall-cmd -q --reload
elif command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q '^Status: active'; then
    echo "==> ufw"
    ufw allow 80/tcp >/dev/null; ufw allow 443/tcp >/dev/null
    [ "$SEED_WITH_TRANSMISSION" = 1 ] && { ufw allow 51413/tcp >/dev/null; ufw allow 51413/udp >/dev/null; }
    echo "    ports 80 and 443 open$([ "$SEED_WITH_TRANSMISSION" = 1 ] && echo ", and 51413 for seeding")"
fi

echo "==> systemd timer"
SYSTEMCTL=$(command -v systemctl)
subst systemd/gitreflector.service | sed "s|@SYSTEMCTL@|$SYSTEMCTL|g" > /etc/systemd/system/gitreflector.service
# The slower steps after each sync (archive, tree view, stats), and the torrent once per
# TORRENT_EVERY_HOURS, each started by it
subst systemd/gitreflector-publish.service > /etc/systemd/system/gitreflector-publish.service
subst systemd/gitreflector-torrent.service > /etc/systemd/system/gitreflector-torrent.service
# The restic backup, which the sync starts only with BACKUP=1 (off by default)
install -m 644 systemd/gitreflector-backup.service /etc/systemd/system/gitreflector-backup.service
# Runs before every sync and updates git-reflector from this checkout's repository
sed "s|@CHECKOUT@|$(pwd)|g" systemd/gitreflector-update.service > /etc/systemd/system/gitreflector-update.service
install -m 644 systemd/gitreflector.timer /etc/systemd/system/gitreflector.timer
systemctl daemon-reload
systemctl enable --now gitreflector.timer

# Headers, Cloudflare (BEHIND_CLOUDFLARE), and systemd sandboxing for the hourly job and
# for fcgiwrap (taken out again if cgit stops answering with it)
ANUBIS_ERRORS=ignore tools/install-security.sh || echo "!!  some hardening steps failed (above); the site still works"

echo "==> Smoke test"
code=$(curl -s -o /dev/null -w '%{http_code}' -H "Host: $DOMAIN" http://127.0.0.1/ || true)
if [ "$code" = 200 ]; then
    echo "    the homepage responded 200 OK"
else
    echo "    WARN: the homepage returned HTTP $code. Check: journalctl -u nginx; tail /var/log/nginx/error.log"
    [ "$selinux" = 1 ] && echo "    If it's SELinux, run: sudo tools/selinux-fix.sh"
fi

extra="" split_step=""
n=4
if [ "$SEED_WITH_TRANSMISSION" = 1 ]; then
    extra+=$'\n'"  $n. Seeding: open port 51413 TCP+UDP (in any firewall in front of this server)."; n=$((n + 1))
fi
if [ ${#multi_sites[@]} -eq 0 ] && [[ "$DOMAIN" != git.* ]]; then
    extra+=$'\n'"  $n. cgit on git.$DOMAIN (what onboard.sh sets up): point its DNS here too, then"
    extra+=$'\n'"        certbot certonly --nginx --cert-name $DOMAIN -d $DOMAIN -d git.$DOMAIN --deploy-hook 'systemctl reload nginx'"
    extra+=$'\n'"        sudo tools/split-domains.sh $DOMAIN"
    split_step=$'\n'"        For cgit on git.$DOMAIN, do step $n instead of these."; n=$((n + 1))
fi
if [ "$selinux" = 1 ]; then
    extra+=$'\n'"  $n. After the first sync, check SELinux is happy:  sudo tools/selinux-fix.sh --check"
fi
cat <<EOF

Done. Next steps:
  1. Edit $REPO_LIST
  2. First run (big repos take a while):  systemctl start --no-block gitreflector.service; gitreflector-admin log
     Follow it with:                      journalctl -fu gitreflector
     Check the install any time with:     gitreflector-doctor
  3. TLS:  $(pkg_hint certbot) && certbot --nginx --redirect -d $DOMAIN
        then: sudo tools/install-default-server.sh   (so port 443 also ignores unknown names)$split_step
     Behind Cloudflare instead: sudo tools/cloudflare.sh firewall on
        (only Cloudflare reaches ports 80 and 443, and nginx sees visitors' own addresses)$extra

  Browse:   $SCHEME://$DOMAIN/
  Clone:    git clone $SCHEME://$DOMAIN/git/<owner>/<repo>.git
  Torrent:  $SCHEME://$DOMAIN/torrents/latest.torrent   (RSS: /torrents/feed.xml)
EOF
