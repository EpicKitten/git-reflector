#!/usr/bin/env bash
# Add the tree view (/tree/) to a server that is already set up, without re-running
# setup (which would rewrite the nginx config and drop certbot's TLS lines).
#   sudo tools/install-tree.sh
# - installs gitreflector-tree and the updated gitreflector-sync (keeps rewritten work)
# - adds every setting config.env lacks, at its default (gitreflector-admin config --fill)
# - adds the /tree/ locations to nginx next to /torrents/, in whichever layout is used
# - adds the tree build to gitreflector.service, and the new homepage with its button
# - lists every repo on one cgit page (unless max-repo-count was set by hand)
# - installs gitreflector-update.service, which updates from this checkout's
#   repository before every sync (AUTO_UPDATE)
# - warns when the system is older than git-reflector supports (tools/check-os.sh)
# - lists wikis in cgit again where a short-lived version hid them (ignore=1)
# - allows partial clones (git clone --filter=blob:none, no other filter) in
#   /etc/gitreflector/www-gitconfig, adding only the settings it lacks (tools/www-gitconfig.sh)
# - adds the stats page (/stats/): its page in TREE_ROOT/stats/, its nginx location and
#   gitreflector-stats in the hourly run, after the tree build
# - adds the repo archive (/archive/): gitreflector-github after the sync, its page,
#   settings and folder, and serves upstream files (releases, snapshots) as downloads only
# - tells browsers and Cloudflare never to keep the homepage (gitreflector-home.inc), so
#   every domain shows the page this update writes
# - one ReadWritePaths=/srv for the service when the mirrors and snapshots share /srv,
#   so torrent snapshots are hard links, not full copies
# - with several domains, sends the pages on git.<domain> to <domain> (tools/git-pages.sh)
# - serves /.well-known/ from /srv/www/home/.well-known/ (missing files still go to
#   cgit) and moves the warrant canary there
# - builds the tree view once (NO_BUILD=1: leave it to the next sync); if it is
#   already built, only refreshes its pages
# - answers requests for names it doesn't serve (such as the bare IP address) with
#   nothing, and keeps that up to date with the ports nginx listens on
#   (tools/install-default-server.sh)
# - installs gitreflector-backup and its service: the restic backup, off unless BACKUP=1
# - security headers and HSTS on every page, Cloudflare's addresses (BEHIND_CLOUDFLARE),
#   and systemd sandboxing for the hourly job and fcgiwrap (tools/install-security.sh)
# - git-reflector's look for cgit (phone layout, dark mode, times, line links, copy
#   buttons), links in commit messages, the commit graph, names without email addresses,
#   and real types for images on /plain/ pages: the settings /etc/cgitrc lacks
# - cgit's header links: Home, Repo archive and Stats (a header edited by hand stays)
# Backups are made first; if nginx rejects the new config, it is restored.
set -euo pipefail
cd "$(dirname "$0")/.."   # repo root
[ "$(id -u)" -eq 0 ] || { echo "run as root"; exit 1; }
for f in systemd/gitreflector-update.service tools/install-security.sh tools/fcgiwrap-workers.sh tools/crawlers-inc.sh tools/install-anubis.sh tools/nginx-anubis.py nginx/security.inc bin/gitreflector-tree bin/gitreflector-github nginx/tree.inc nginx/download.inc tools/nginx-well-known.py tools/install-default-server.sh tools/cgit-sites.sh tools/git-pages.sh cgit/header.html nginx/home.inc archive/index.html stats/index.html stats/stats.js stats/stats.css contributors/index.html contributors/contributors.js contributors/contributors.css timeline/index.html timeline/timeline.js tools/install-page.sh tools/progress.sh tools/gitreflector_progress.py tools/gitreflector_issues.py bin/gitreflector-stats bin/gitreflector-publish web/index.html tools/render-homepage.sh; do
    [ -f "$f" ] || { echo "ERROR: $f missing (run from the repo)"; exit 1; }
done
for f in systemd/gitreflector-publish.service systemd/gitreflector-torrent.service systemd/gitreflector-backup.service bin/gitreflector-backup; do
    [ -f "$f" ] || { echo "ERROR: $f missing (run from the repo)"; exit 1; }
done
CONFIG=/etc/gitreflector/config.env
UNIT=/etc/systemd/system/gitreflector.service
[ -f "$CONFIG" ] && [ -f "$UNIT" ] || { echo "ERROR: no git-reflector install found ($CONFIG, $UNIT)"; exit 1; }
stamp=$(date +%Y%m%d-%H%M%S)
# What to do when Anubis doesn't work (see tools/install-security.sh). Usually from
# update.sh; an older one doesn't say, and unattended the update must not stop halfway.
if [ -z "${ANUBIS_ERRORS:-}" ]; then
    if [ -t 0 ]; then ANUBIS_ERRORS=stop; else ANUBIS_ERRORS=later; fi
fi
export ANUBIS_ERRORS
# In a terminal, a line under the output says what is running and for how long
# shellcheck source=tools/progress.sh
. tools/progress.sh
progress_start

echo "==> Settings"
cp -p "$CONFIG" "$CONFIG.bak-$stamp"
# The tree view builder is Python 3 (standard library only)
if ! command -v python3 >/dev/null; then
    echo "    installing python3"
    # shellcheck source=tools/distro.sh
    . tools/distro.sh
    pkg_install python3
fi
# cgit's filters colour file pages (Pygments) and format READMEs (Python-Markdown).
# Without them both are plain text, so a failed install doesn't stop the update.
if ! python3 -c 'import pygments, markdown' 2>/dev/null; then
    echo "    installing Pygments and Python-Markdown (cgit's file pages and READMEs)"
    # shellcheck source=tools/distro.sh
    . tools/distro.sh
    pkg_install pygments markdown ||
        echo "!!  could not install them (above); cgit shows files and READMEs as plain text until they are: $(pkg_hint pygments markdown)"
fi
# TREE=0 used to turn off the timeline and contributors too. They have switches of their
# own now: an install that had them off keeps them off.
if [ "$( (. "$CONFIG" >/dev/null 2>&1; printf '%s' "${TREE:-1}") )" = 0 ]; then
    for k in TIMELINE CONTRIBUTORS; do
        grep -q "^#\{0,1\}$k=" "$CONFIG" || printf '\n%s=0\n' "$k" >> "$CONFIG"
    done
fi
# Every setting the repository's config.env has and this one lacks (new since it was
# written), with its comment and default value; values already there, even empty or
# commented out, are never changed. Settings new to config.env reach every server this way.
# It also lays the file out in the repository's order, under the current comments (the
# file as it was is kept as config.env.old-<UTC time>; the 5 newest are kept).
if ! GITREFLECTOR_CONFIG="$CONFIG" GITREFLECTOR_CONFIG_EXAMPLE="$PWD/config.env" \
        python3 bin/gitreflector-admin config --fill 2>&1 | sed 's/^/    /'; then
    echo "!!  could not add the new settings to $CONFIG; updating anyway (gitreflector-admin config lists them)"
fi
# shellcheck source=/dev/null
. "$CONFIG"
# Partial clones (--filter=blob:none) for cgit's git-http-backend: only settings the file
# lacks are added, so any changed by hand stay as they are
if ! bash tools/www-gitconfig.sh /etc/gitreflector/www-gitconfig; then
    echo "!!  could not update /etc/gitreflector/www-gitconfig; clones work, but not partial ones"
fi

echo "==> Scripts and pages"
# Too old a system (or its git and Python) only gets a warning here: the server is running
# already, and stopping the update would leave it on the old version
for mode in "" --tools; do
    if ! os_out=$(tools/check-os.sh $mode 2>&1); then
        echo "!!  $(printf '%s\n' "$os_out" | sed -n 's/^ERROR: //p' | head -n 1)"
        echo "    git-reflector may not work here; updating anyway (sudo gitreflector-doctor checks it)"
        break
    fi
done
# What the commands load (the progress lines they show in a terminal, and the saved issues'
# files): first, so they are there for the new commands
install -d /usr/local/lib/gitreflector
install -m 644 tools/progress.sh tools/gitreflector_progress.py tools/gitreflector_issues.py /usr/local/lib/gitreflector/
install -m 755 bin/gitreflector-sync bin/gitreflector-github bin/gitreflector-torrent bin/gitreflector-tree bin/gitreflector-stats bin/gitreflector-publish bin/gitreflector-backup bin/gitreflector-doctor bin/gitreflector-add bin/gitreflector-admin bin/gitreflector-links /usr/local/bin/
# Tab completion for the commands above, with help text. Nothing needs it to work, so a
# failure doesn't stop the update.
tools/install-completion.sh || echo "!!  could not install tab completion (above); updating anyway"
# cgit's filters: file pages in colour, READMEs on the about page, links in commit
# messages (/etc/cgitrc names them)
install -m 755 cgit/gitreflector-highlight cgit/gitreflector-about cgit/gitreflector-commit /usr/local/lib/gitreflector/
install -d /usr/local/share/gitreflector/{tree,timeline,contributors}
install -m 644 tree/* /usr/local/share/gitreflector/tree/
install -m 644 timeline/* /usr/local/share/gitreflector/timeline/
# The timeline's files were in tree/ before
rm -f /usr/local/share/gitreflector/tree/timeline.{html,js}
install -m 644 contributors/* /usr/local/share/gitreflector/contributors/
# The repository's settings, with their comments: gitreflector-admin config reads them
install -m 644 config.env /usr/local/share/gitreflector/config.env
# The homepage and its renderer, for gitreflector-admin config to put a new page up
install -d /usr/local/share/gitreflector/tools /usr/local/share/gitreflector/web
install -m 755 tools/render-homepage.sh /usr/local/share/gitreflector/tools/
install -m 644 web/index.html web/index-multi.html /usr/local/share/gitreflector/web/
for f in categories.txt milestones.txt news.txt; do [ -e "/etc/gitreflector/$f" ] || install -m 644 "$f" /etc/gitreflector/; done
install -d -o gitreflector -g gitreflector -m 2775 "$TREE_ROOT" "$ARCHIVE_ROOT"
bash tools/install-page.sh 644 "$ARCHIVE_ROOT" archive/index.html archive/archive.js
# The stats page; gitreflector-stats writes its data.json next to it after each sync
install -d -o gitreflector -g gitreflector -m 2775 "$TREE_ROOT/stats"
bash tools/install-page.sh 644 "$TREE_ROOT/stats" stats/index.html stats/stats.js stats/stats.css
# Until the first build finishes, every page shows "being built" instead of a 403/404
for d in "" graph timeline contributors; do
    [ -e "$TREE_ROOT/$d/index.html" ] && continue
    case $d in timeline) on=${TIMELINE:-1} ;; contributors) on=${CONTRIBUTORS:-1} ;; *) on=${TREE:-1} ;; esac
    [ "$on" != 0 ] || continue
    install -d -o gitreflector -g gitreflector -m 2775 "$TREE_ROOT/$d"
    install -m 644 -o gitreflector -g gitreflector tree/building.html "$TREE_ROOT/$d/index.html"
done
if command -v selinuxenabled >/dev/null && selinuxenabled; then
    for d in "$TREE_ROOT" "$ARCHIVE_ROOT"; do
        if ! matchpathcon -n "$d" 2>/dev/null | grep -q httpd_sys_content_t; then
            semanage fcontext -a -t httpd_sys_content_t "$d(/.*)?" \
              || semanage fcontext -m -t httpd_sys_content_t "$d(/.*)?"
        fi
        restorecon -R "$d"
    done
fi

echo "==> nginx"
# The include files the new tree view config refers to come first
tools/install-security.sh --files
TREE_INC=/etc/nginx/gitreflector-tree.inc
[ -f "$TREE_INC" ] && cp -p "$TREE_INC" "$TREE_INC.bak-$stamp"
sed -e "s|@TREE_ROOT@|$TREE_ROOT|g" -e "s|@ARCHIVE_ROOT@|$ARCHIVE_ROOT|g" nginx/tree.inc > "$TREE_INC"
DL_INC=/etc/nginx/gitreflector-download.inc
install -m 644 nginx/download.inc "$DL_INC"
changed=()
for f in /etc/nginx/gitreflector-common.inc /etc/nginx/conf.d/gitreflector.conf /etc/nginx/sites-available/gitreflector; do
    [ -f "$f" ] || continue
    grep -q 'location \^~ /torrents/' "$f" || continue
    if ! grep -q 'gitreflector-tree.inc' "$f"; then
        [ -e "$f.bak-$stamp" ] || cp -p "$f" "$f.bak-$stamp"
        # One include per /torrents/ location (one per server block), with its indentation
        sed -i -E "s|^([[:space:]]*)location \^~ /torrents/|\1include $TREE_INC;\n\n\1location ^~ /torrents/|" "$f"
        changed+=("$f")
        echo "    $f: tree view added"
    fi
    # Snapshot files come from upstream too: downloads only, never pages
    if grep -q 'location \^~ /snapshots/ {' "$f" && ! grep -q 'gitreflector-download.inc' "$f"; then
        [ -e "$f.bak-$stamp" ] || cp -p "$f" "$f.bak-$stamp"
        sed -i -E "s|^([[:space:]]*)location \^~ /snapshots/ \{|&\n\1    include $DL_INC;|" "$f"
        changed+=("$f")
        echo "    $f: snapshot files served as downloads"
    fi
done
# /.well-known/ sends paths with no file behind them to @gitreflector_rest: each server
# block gets one, a copy of its own "location /" (cgit, or the redirect to it)
install -d -m 755 /srv/www/home/.well-known /srv/www/home/keybase
for f in /etc/nginx/conf.d/gitreflector.conf /etc/nginx/sites-available/gitreflector; do
    [ -f "$f" ] || continue
    grep -q 'gitreflector-\(tree\|common\)\.inc' "$f" || continue
    grep -q '@gitreflector_rest' "$f" && continue
    [ -e "$f.bak-$stamp" ] || cp -p "$f" "$f.bak-$stamp"
    if [ -n "$(python3 tools/nginx-well-known.py "$f")" ]; then
        changed+=("$f")
        echo "    $f: /.well-known/ added"
    else
        echo "!!  $f: could not add @gitreflector_rest; missing files in /.well-known/ will"
        echo "    give errors until a 'location @gitreflector_rest { ... }' is added by hand"
    fi
done
# The homepage is never cached (gitreflector-home.inc, written by install-security.sh
# --files above): without it Cloudflare and browsers could keep an old page for hours
for f in /etc/nginx/conf.d/gitreflector.conf /etc/nginx/sites-available/gitreflector; do
    [ -f "$f" ] || continue
    grep -q 'gitreflector-\(tree\|common\)\.inc' "$f" || continue
    grep -q 'gitreflector-home.inc' "$f" && continue
    grep -Eq '^[[:space:]]*location = / \{' "$f" || continue
    [ -e "$f.bak-$stamp" ] || cp -p "$f" "$f.bak-$stamp"
    sed -i -E "s|^([[:space:]]*)location = / \{|&\n\1    include /etc/nginx/gitreflector-home.inc;|" "$f"
    changed+=("$f")
    echo "    $f: the homepage is never cached (every domain shows a new page at once)"
done
if ! nginx -t; then
    echo "!!  nginx rejected the config; restoring"
    for f in "${changed[@]}"; do cp -p "$f.bak-$stamp" "$f"; done
    [ -f "$TREE_INC.bak-$stamp" ] && cp -p "$TREE_INC.bak-$stamp" "$TREE_INC"
    exit 1
fi
# The canary now lives in /.well-known/; its old addresses redirect there
for f in canary.txt canary-key.asc; do
    if [ -f "/srv/www/home/$f" ] && [ ! -e "/srv/www/home/.well-known/$f" ]; then
        mv "/srv/www/home/$f" "/srv/www/home/.well-known/$f"
        echo "    moved $f to /srv/www/home/.well-known/"
    fi
done
systemctl reload nginx
# The blocklist: older lines (only an entry) get all the fields (site, owner, repo, address,
# category, time, comment; the old file is kept as blocklist.txt.bak), and its public copy
# is written for /blocklist.txt, with the list of trimmed repos for /moved.txt and the
# repo list for /repos.txt
if out=$(/usr/local/bin/gitreflector-admin block --migrate 2>&1); then
    [ -n "$out" ] && printf '    %s\n' "$out"
else
    echo "!!  could not update the blocklist: $(tail -n 1 <<<"$out")"
fi
# Unknown names and the bare IP address get no answer, so scans can't find the site here
tools/install-default-server.sh || echo "!!  could not add the default server (above); the site still works"

echo "==> Homepage"
# The site's address is written into the page (archive.org copies keep naming this site)
cp -p /srv/www/home/index.html "/srv/www/home/index.html.bak-$stamp" 2>/dev/null || true
MULTI_CONF=/etc/nginx/conf.d/gitreflector.conf
sites=()   # several domains: the main ones, from the nginx config (cgit uses them too)
if [ -f /etc/nginx/gitreflector-common.inc ] && [ -f "$MULTI_CONF" ]; then
    # Several domains: one page per domain named in the nginx config (not git.<domain>)
    mapfile -t sites < <(sed -n 's/^[[:space:]]*server_name[[:space:]]\+\([^;]*\);.*/\1/p' "$MULTI_CONF" |
                         tr ' ' '\n' | grep -E '^[A-Za-z0-9.-]+$' | grep -v '^git\.' | awk '!seen[$0]++')
    tools/render-homepage.sh multi "${SCHEME:-https}" /srv/www/home "${sites[@]}"
    # git.<domain> is cgit's alone: the tree view, stats and other pages are on <domain>
    [ ${#sites[@]} -eq 0 ] || tools/git-pages.sh "${sites[@]}" || echo "!!  the pages stay on git.<domain> too (above); the site still works"
    if grep -q 'try_files /index.html =404;' "$MULTI_CONF"; then
        cp -p "$MULTI_CONF" "$MULTI_CONF.bak-home-$stamp"
        sed -i 's|try_files /index.html =404;|try_files /index-$host.html /index.html =404;|' "$MULTI_CONF"
        if nginx -t 2>/dev/null; then
            systemctl reload nginx
            echo "    nginx: each domain gets its own homepage"
        else
            cp -p "$MULTI_CONF.bak-home-$stamp" "$MULTI_CONF"
            echo "!!  nginx rejected the per-domain homepage; every domain shows ${sites[0]}'s"
        fi
    fi
else
    tools/render-homepage.sh single "$SCHEME" /srv/www/home "$DOMAIN"
fi

echo "==> cgit"
# 100 repos per index page. Only values gitreflector set itself (none, or 10000 for
# "every repo on one page") are replaced, so a value set by hand stays.
# The subtitle gets the number of repos: an include, after root-desc, of the line the
# hourly sync writes (cgit skips it while the file is missing).
CGITRC=/etc/cgitrc
if [ -f "$CGITRC" ]; then
    changed=0
    cp -p "$CGITRC" "$CGITRC.bak-$stamp"
    old=$(grep -E '^max-repo-count=' "$CGITRC" | tail -1 | cut -d= -f2 | tr -d '[:space:]')
    if [ -z "$old" ] || [ "$old" = 10000 ]; then
        if [ -z "$old" ]; then sed -i '1i max-repo-count=100' "$CGITRC"
        else sed -i -E 's/^max-repo-count=.*/max-repo-count=100/' "$CGITRC"; fi
        changed=1; echo "    repo list: 100 repos a page"
    else
        echo "    repo list: keeping max-repo-count=$old"
    fi
    # A short-lived Size column script: take it out again, so each repo's size is back
    # in its description. A head-include set to anything else is left alone.
    if grep -qx 'head-include=/etc/gitreflector/cgit-head.html' "$CGITRC"; then
        sed -i '/^head-include=\/etc\/gitreflector\/cgit-head\.html$/d' "$CGITRC"
        changed=1; echo "    repo list: size back in the description (Size column removed)"
    fi
    rm -f /etc/gitreflector/cgit-head.html
    # Room for the size at the end of long descriptions, which cgit would cut off
    if ! grep -q '^max-repodesc-length=' "$CGITRC"; then
        sed -i '1i max-repodesc-length=200' "$CGITRC"; changed=1
    fi
    # The old default subtitle named GitHub only; a subtitle set by hand stays
    if grep -qx 'root-desc=Read-only mirrors of public GitHub repositories' "$CGITRC"; then
        sed -i 's/^root-desc=Read-only mirrors of public GitHub repositories$/root-desc=Read-only mirrors of public repositories from git hosts/' "$CGITRC"
        changed=1; echo "    subtitle: mirrors from git hosts, not GitHub only (after the next sync)"
    fi
    # A short-lived version kept wikis out of cgit with ignore=1 in their own cgitrc
    # (only it wrote that line there); they are listed again
    wikis=0
    for f in "${MIRROR_ROOT:-/srv/git/mirrors}"/*/*.wiki.git/cgitrc; do
        [ -f "$f" ] && grep -qx 'ignore=1' "$f" || continue
        if grep -qvx 'ignore=1' "$f"; then sed -i '/^ignore=1$/d' "$f"; else rm -f "$f"; fi
        wikis=$((wikis + 1))
    done
    if [ "$wikis" -gt 0 ]; then changed=1; echo "    wikis: $wikis listed in cgit again"; fi
    # File pages in colour and READMEs on the about page. Settings the operator made stay;
    # each missing one goes before scan-path, which only sees what comes before it.
    add=()
    grep -q '^source-filter=' "$CGITRC" || add+=("source-filter=/usr/local/lib/gitreflector/gitreflector-highlight")
    grep -q '^about-filter=' "$CGITRC" || add+=("about-filter=/usr/local/lib/gitreflector/gitreflector-about")
    grep -q '^readme=' "$CGITRC" ||
        add+=(readme=:README.md readme=:readme.md readme=:Readme.md readme=:README.markdown readme=:README readme=:README.txt readme=:README.rst)
    [ ${#add[@]} -eq 0 ] || echo "    file pages in colour, READMEs on each repo's about page"
    # Links in commit messages, the commit graph in the log, names without email addresses,
    # real types for images and PDFs on /plain/ pages, and git-reflector's look (a file
    # gitreflector-tree writes into the tree view's folder). Each only when /etc/cgitrc
    # has no such line: one the operator set, or commented out, stays as it is.
    more=()
    grep -q '^#\{0,1\}commit-filter=' "$CGITRC" || more+=("commit-filter=/usr/local/lib/gitreflector/gitreflector-commit")
    grep -q '^#\{0,1\}enable-commit-graph=' "$CGITRC" || more+=("enable-commit-graph=1")
    grep -q '^#\{0,1\}noplainemail=' "$CGITRC" || more+=("noplainemail=1")
    grep -q '^#\{0,1\}mimetype-file=' "$CGITRC" || more+=("mimetype-file=/etc/mime.types")
    grep -q '^#\{0,1\}head-include=' "$CGITRC" || more+=("head-include=${TREE_ROOT:-/srv/www/tree}/.cgit-head.html")
    if [ ${#more[@]} -gt 0 ]; then
        add+=("${more[@]}")
        echo "    cgit: $(printf '%s ' "${more[@]%%=*}")added (git-reflector's look shows after the tree view's pages are written)"
    fi
    if grep -q '^head-include=' "$CGITRC" && ! grep -qxF "head-include=${TREE_ROOT:-/srv/www/tree}/.cgit-head.html" "$CGITRC"; then
        echo "    cgit: keeping your own head-include; git-reflector's look for cgit is in ${TREE_ROOT:-/srv/www/tree}/.cgit-head.html"
    fi
    if [ ${#add[@]} -gt 0 ]; then
        printf '%s\n' "${add[@]}" > "$CGITRC.add-$stamp"
        awk -v f="$CGITRC.add-$stamp" '
            !done && /^scan-path=/ { while ((getline l < f) > 0) print l; done = 1 }
            { print }
            END { if (!done) while ((getline l < f) > 0) print l }' "$CGITRC" > "$CGITRC.new-$stamp" &&
            cat "$CGITRC.new-$stamp" > "$CGITRC"
        rm -f "$CGITRC.add-$stamp" "$CGITRC.new-$stamp"
        changed=1
    fi
    count_inc="include=${TORRENT_ROOT:-/srv/www/torrents}/.cgit-count.conf"
    if ! grep -qxF "$count_inc" "$CGITRC"; then
        if grep -q '^root-desc=' "$CGITRC"; then sed -i "/^root-desc=/a $count_inc" "$CGITRC"
        else sed -i "1i $count_inc" "$CGITRC"; fi
        changed=1; echo "    subtitle: number of repos added (after the next sync)"
    fi
    # The links above cgit's pages: the header an earlier version installed (known by its
    # checksum) is replaced; one edited by hand stays
    header=/etc/gitreflector/cgit-header.html
    if [ -f "$header" ]; then
        case "$(sha1sum < "$header" | cut -d' ' -f1)" in
            14f9af553f4da6c4bb86ec0b9119ed180b8e4df3|084357e71e7852ac670274682450c2dde3857f83)
                install -m 644 cgit/header.html "$header"
                changed=1; echo "    header links: Home, Repo archive and Stats" ;;
        esac
    fi
    # Several domains: each git.<domain> keeps its own title, Home link and logo link
    # (tools/cgit-sites.sh, as split-domains.sh set it up), also when something wrote the
    # one-site /etc/cgitrc again, whose Home link and logo go to cgit itself
    if [ -f /etc/nginx/gitreflector-common.inc ] && [ -f "$MULTI_CONF" ] && [ ${#sites[@]} -gt 0 ]; then
        tools/cgit-sites.sh "${sites[@]}" || echo "!!  could not set up cgit for each domain (above)"
    fi
    if [ "$changed" = 1 ]; then
        # Pages cached before the change would linger until they expire. With several
        # domains the cache is split per host (cache-root=<dir>/$HTTP_HOST).
        cache=$(sed -n 's/^cache-root=//p' "$CGITRC" | tail -1); cache=${cache%/\$HTTP_HOST}
        if [ -n "$cache" ] && [ -d "$cache" ]; then find "$cache" -mindepth 1 -type f -delete; fi
    else
        rm -f "$CGITRC.bak-$stamp"
    fi
fi

echo "==> Service"
cp -p "$UNIT" "$UNIT.bak-$stamp"
# Updates git-reflector from this checkout's repository before every sync
sed "s|@CHECKOUT@|$(pwd)|g" systemd/gitreflector-update.service > /etc/systemd/system/gitreflector-update.service
if ! grep -q 'gitreflector-update.service' "$UNIT"; then
    sed -i -E 's/^(Wants|After)=(.*network-online\.target.*)$/\1=\2 gitreflector-update.service/' "$UNIT"
    if [ "$(grep -c 'gitreflector-update.service' "$UNIT")" -ge 2 ]; then
        echo "    self-update added: runs before every sync (AUTO_UPDATE=${AUTO_UPDATE:-1})"
    else
        echo "!!  could not add the self-update to $UNIT (no Wants=/After=network-online.target lines)"
    fi
fi
if ! grep -q 'gitreflector-add --sources' "$UNIT"; then
    sed -i 's|^ExecStart=-/usr/local/bin/gitreflector-sync$|ExecStartPre=+-/usr/local/bin/gitreflector-add --sources\n&|' "$UNIT"
    if grep -q 'gitreflector-add --sources' "$UNIT"; then
        echo "    Repo sources (REPO_SOURCES) are read before each sync"
    else
        echo "!!  could not add the REPO_SOURCES step to $UNIT (no ExecStart=-/usr/local/bin/gitreflector-sync line)"
    fi
fi
# Older units ran every step in the one service. Bring them up to the full list first,
# then move the slower steps to gitreflector-publish.service (installed below).
if ! grep -q 'gitreflector-publish' "$UNIT"; then
    if ! grep -q 'gitreflector-tree' "$UNIT"; then
        sed -i 's|^ExecStart=-/usr/local/bin/gitreflector-sync$|&\nExecStart=-/usr/local/bin/gitreflector-tree|' "$UNIT"
        grep -q 'gitreflector-tree' "$UNIT" || { echo "ERROR: could not add the tree build to $UNIT"; exit 1; }
        echo "    tree build added after the sync"
    fi
    if ! grep -q 'gitreflector-github' "$UNIT"; then
        sed -i 's|^ExecStart=-/usr/local/bin/gitreflector-sync$|&\nExecStart=-/usr/local/bin/gitreflector-github|' "$UNIT"
        grep -q 'gitreflector-github' "$UNIT" || { echo "ERROR: could not add the repo archive to $UNIT"; exit 1; }
        echo "    Repo archive added after the sync"
    fi
    if ! grep -q 'gitreflector-admin trim --auto' "$UNIT"; then
        sed -i 's|^ExecStart=-/usr/local/bin/gitreflector-tree$|&\nExecStart=+-/usr/local/bin/gitreflector-admin trim --auto|' "$UNIT"
        if grep -q 'gitreflector-admin trim --auto' "$UNIT"; then
            echo "    Auto-trim (AUTO_TRIM) runs after the tree build"
        else
            echo "!!  could not add the AUTO_TRIM step to $UNIT (no ExecStart=-/usr/local/bin/gitreflector-tree line)"
        fi
    fi
    if ! grep -q 'gitreflector-stats' "$UNIT"; then
        # Just before the torrent, the last step, so it sees what the steps before it left
        sed -i 's|^ExecStart=\(-\{0,1\}\)/usr/local/bin/gitreflector-torrent$|ExecStart=-/usr/local/bin/gitreflector-stats\n&|' "$UNIT"
        if grep -q 'gitreflector-stats' "$UNIT"; then
            echo "    Stats page (/stats/) made after each sync"
        else
            echo "!!  could not add the stats step to $UNIT (no ExecStart=/usr/local/bin/gitreflector-torrent line)"
        fi
    fi
    sed -i -E -e '/^ExecStart=[-+]*\/usr\/local\/bin\/gitreflector-(github|tree|stats|torrent)$/d' \
        -e "/^# The stats page's data \(\/stats\/\), from what the steps above left$/d" \
        -e 's/^(# Leading "-": go on even if a few repos failed to fetch), or the tree view failed$/\1/' "$UNIT"
    post="# The slower steps run in gitreflector-publish.service, so they never hold up the next sync\nExecStartPost=+-/usr/local/bin/gitreflector-publish --start"
    if grep -q '^ExecStart=+-/usr/local/bin/gitreflector-admin trim --auto$' "$UNIT"; then
        sed -i "s|^ExecStart=+-/usr/local/bin/gitreflector-admin trim --auto\$|&\n$post|" "$UNIT"
    else
        sed -i "s|^ExecStart=-/usr/local/bin/gitreflector-sync\$|&\n$post|" "$UNIT"
    fi
    if grep -q 'gitreflector-publish' "$UNIT"; then
        echo "    the archive, tree view, stats and torrent now run in gitreflector-publish.service,"
        echo "    started after each sync, so a slow torrent no longer holds up the next sync"
    else
        echo "!!  could not add gitreflector-publish.service to $UNIT (no ExecStart=-/usr/local/bin/gitreflector-sync line)"
    fi
fi
# Older units started the publish run with systemctl directly, which logs nothing.
# gitreflector-publish --start does the same and says in the sync's log whether it started
# it or the last run was still going. And a short Description, like the publish unit's.
if grep -qE '^ExecStartPost=\+-[^ ]*systemctl start --no-block gitreflector-publish\.service$' "$UNIT"; then
    sed -i -E 's#^ExecStartPost=\+-[^ ]*systemctl start --no-block gitreflector-publish\.service$#ExecStartPost=+-/usr/local/bin/gitreflector-publish --start#' "$UNIT"
    echo "    the sync's log now ends with a line saying whether the publish run was started"
fi
sed -i -E 's/^Description=Sync Git mirrors( \(|, ).*/Description=git-reflector sync: fetch the mirrors, then start the publish run/' "$UNIT"
# cgit's groups and Idle dates right after each sync (gitreflector-tree --cgit), instead of
# only when the tree view is built in the publish run, hours later on a big site
if ! grep -q 'gitreflector-tree --cgit' "$UNIT"; then
    cgit_step='# cgit reads the mirrors directly, so what the sync fetched shows there now. Its groups\n# (categories.txt) and Idle dates are written here too, in seconds, rather than waiting\n# for the tree view in the publish run, which can take hours on a big site.\nExecStart=-/usr/local/bin/gitreflector-tree --cgit'
    if grep -q '^ExecStart=+-/usr/local/bin/gitreflector-admin trim --auto$' "$UNIT"; then
        sed -i "s|^ExecStart=+-/usr/local/bin/gitreflector-admin trim --auto\$|&\n$cgit_step|" "$UNIT"
    else
        sed -i "s|^ExecStart=-/usr/local/bin/gitreflector-sync\$|&\n$cgit_step|" "$UNIT"
    fi
    if grep -q 'gitreflector-tree --cgit' "$UNIT"; then
        echo "    cgit's groups and Idle dates are now brought up to date right after each sync"
    else
        echo "!!  could not add gitreflector-tree --cgit to $UNIT (no ExecStart=-/usr/local/bin/gitreflector-sync line)"
    fi
fi
# Disk and network use in systemd's "Consumed ..." line at the end of each run. Added
# once, before the sandboxing lines; a setting the operator already has is left alone.
if ! grep -qE '^(IOAccounting|IPAccounting)=' "$UNIT"; then
    sed -i 's|^NoNewPrivileges=yes$|# Count disk and network use too, so systemd'"'"'s "Consumed ..." line at the end of each run\n# says how much was read from and written to disk, and received and sent\nIOAccounting=yes\nIPAccounting=yes\n\n&|' "$UNIT"
    if grep -q '^IOAccounting=yes$' "$UNIT"; then
        echo "    systemd's last line for each sync now also shows disk and network use"
    else
        echo "!!  could not add disk and network accounting to $UNIT (no NoNewPrivileges=yes line)"
    fi
fi
# The service may only write where ReadWritePaths says; add each folder unless it's inside one
for need in "$TREE_ROOT" "$ARCHIVE_ROOT"; do
    covered=0
    for p in $(sed -n 's/^ReadWritePaths=//p' "$UNIT"); do [[ "$need" == "$p" || "$need" == "$p"/* ]] && covered=1; done
    if [ "$covered" = 0 ]; then
        sed -i "s|^ReadWritePaths=.*|& $need|" "$UNIT"
        echo "    $need added to ReadWritePaths"
    fi
done
# Each folder in ReadWritePaths= is its own mount inside the service, and hard links
# can't cross mounts: mirrors and snapshots listed apart make every torrent snapshot a
# full copy. When both are under /srv on one filesystem (as setup.sh does it), list
# /srv once instead of the folders under it.
if [[ "${MIRROR_ROOT:-}" == /srv/* && "${SNAPSHOT_ROOT:-}" == /srv/* ]] &&
   [ -d "$MIRROR_ROOT" ] && [ -d "$SNAPSHOT_ROOT" ] &&
   [ "$(stat -c %d "$MIRROR_ROOT")" = "$(stat -c %d "$SNAPSHOT_ROOT")" ] &&
   [ "$(stat -c %d /srv)" = "$(stat -c %d "$MIRROR_ROOT")" ]; then
    rw=$(sed -n 's/^ReadWritePaths=//p' "$UNIT" | head -n 1)
    if [ -n "$rw" ] && [[ " $rw " != *" /srv "* ]]; then
        rw_new="/srv"
        for p in $rw; do [[ "$p" == /srv/* ]] || rw_new+=" $p"; done
        cp -p "$UNIT" "$UNIT.bak-$stamp"
        sed -i "s|^ReadWritePaths=.*|ReadWritePaths=$rw_new|" "$UNIT"
        echo "    ReadWritePaths: $rw_new (was: $rw), so torrent snapshots hard-link the mirrors instead of copying them"
    fi
fi
systemctl daemon-reload
# The publish and torrent services get the same ReadWritePaths= as the sync (one mount for
# mirrors and snapshots, so hard links work), whatever they are here. Rewritten on every
# update, after every change to the sync unit above. The torrent's own service is new:
# the publish run no longer makes the torrent once it exists, and the sync starts it.
rw=$(sed -n 's/^ReadWritePaths=//p' "$UNIT" | head -n 1)
sed "s|^ReadWritePaths=.*|ReadWritePaths=$rw|" systemd/gitreflector-publish.service > /etc/systemd/system/gitreflector-publish.service
[ -f /etc/systemd/system/gitreflector-torrent.service ] ||
    echo "    the torrent now has a service of its own (gitreflector-torrent.service): the tree view and stats no longer wait for it"
sed "s|^ReadWritePaths=.*|ReadWritePaths=$rw|" systemd/gitreflector-torrent.service > /etc/systemd/system/gitreflector-torrent.service
# The restic backup, which the sync starts only with BACKUP=1 (off by default)
install -m 644 systemd/gitreflector-backup.service /etc/systemd/system/gitreflector-backup.service
systemctl daemon-reload

# Headers on every page, HSTS, Cloudflare's addresses, and systemd sandboxing
anubis_failed=0 rc=0
tools/install-security.sh || rc=$?
if [ "$rc" = 3 ]; then   # Anubis (ANUBIS=1) has a problem; ANUBIS_ERRORS, from update.sh
    if [ "$ANUBIS_ERRORS" != later ]; then
        echo
        echo "The update stopped before its last steps. Fix Anubis and run it again, or go on without"
        echo "fixing it: sudo ./update.sh --ignore-anubis (with --refresh too, if you used it)"
        exit 1
    fi
    anubis_failed=1
elif [ "$rc" != 0 ]; then
    echo "!!  some hardening steps failed (above); the site still works"
fi

if [ "${REFRESH:-0}" = 1 ]; then
    # update.sh --refresh: everything shown is made again, now
    echo "==> Full refresh"
    cache=$(sed -n 's/^cache-root=//p' /etc/cgitrc 2>/dev/null | tail -1); cache=${cache%/\$HTTP_HOST}
    if [ -n "$cache" ] && [ -d "$cache" ]; then
        find "$cache" -mindepth 1 -type f -delete
        echo "    cgit's page cache emptied"
    fi
    STATE_DIR=$( . "$CONFIG"; echo "${STATE_DIR:-/var/lib/gitreflector}")
    install -d -o gitreflector -g gitreflector "$STATE_DIR/tree"
    # The tree build runs as gitreflector and needs to get into $STATE_DIR and write in
    # its tree folder (and delete the flag below once it is done). Files root left there
    # (gitreflector-admin runs as root), a state folder copied in with another owner, or
    # a flag root made, would stop it with "Permission denied": give them back first.
    if ! sudo -u gitreflector test -x "$STATE_DIR" -a -w "$STATE_DIR/tree" ||
       [ -n "$(find "$STATE_DIR/tree" ! -user gitreflector -print -quit 2>/dev/null)" ]; then
        chown gitreflector:gitreflector "$STATE_DIR" && chmod u+rwx "$STATE_DIR" &&
            chown -R gitreflector:gitreflector "$STATE_DIR/tree" &&
            echo "    $STATE_DIR/tree given back to gitreflector"
    fi
    # Made as root, so a folder the service user still can't write in doesn't stop the refresh
    touch "$STATE_DIR/tree/force" && chown gitreflector:gitreflector "$STATE_DIR/tree/force"
    sudo -u gitreflector test -w "$STATE_DIR/tree" ||
        echo "!!  gitreflector can't write in $STATE_DIR/tree, so the tree build will fail: check it with  namei -l $STATE_DIR/tree/force  and  lsattr -d $STATE_DIR/tree"
    sudo -u gitreflector /usr/local/bin/gitreflector-tree --pages >/dev/null 2>&1 || true
    # A oneshot service is "activating" while it runs
    if [ "$(systemctl show -p ActiveState --value gitreflector.service)" = activating ]; then
        echo "    a run is going already: it (or else the next one) rebuilds the tree view from scratch"
    else
        systemctl start --no-block gitreflector.service
        echo "    a full run has started in the background: sync, repo archive, and the tree view,"
        echo "    timeline and contributors rebuilt from scratch (the torrent only if something changed)"
    fi
    echo
    echo "Done. Follow it with: journalctl -fu gitreflector"
elif [ -f "$TREE_ROOT/data/meta.json" ]; then
    echo "==> Tree view pages (the data is kept; the next sync updates it)"
    sudo -u gitreflector /usr/local/bin/gitreflector-tree --pages || true
    echo
    echo "Done."
elif [ "${TREE:-1}" = 0 ] && [ "${TIMELINE:-1}" = 0 ] && [ "${CONTRIBUTORS:-1}" = 0 ]; then
    echo
    echo "Done. The tree view, timeline and contributors are off in config.env."
elif [ "${NO_BUILD:-0}" = 1 ]; then
    echo
    echo "Done. The tree view is built after the next sync (the pages say so until then)."
else
echo "==> First build (later builds run after every sync and only redo what changed)"
if sudo -u gitreflector /usr/local/bin/gitreflector-tree; then
    echo
    echo "Done: open /tree/ on your site. The homepage has a Tree view card."
else
    echo
    echo "The tree view build failed (see above). It will be retried after the next sync;"
    echo "run it by hand with: sudo -u gitreflector /usr/local/bin/gitreflector-tree"
fi
fi
cat <<EOF
Optional: sort projects into categories in /etc/gitreflector/categories.txt, add
dates to /etc/gitreflector/milestones.txt and news to /etc/gitreflector/news.txt;
all are picked up at the next build.
EOF
if [ "$anubis_failed" = 1 ]; then
    echo
    echo "!!  everything else is updated, but Anubis has a problem (above)"
    exit 1
fi
