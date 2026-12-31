#!/usr/bin/env bash
# Anubis in front of cgit (ANUBIS=1 in config.env; off by default). Safe to run again at
# any time; tools/install-security.sh (setup, every update) and split-domains.sh run it.
#
# Anubis (https://anubis.techaro.lol) asks each new browser to solve a small
# proof-of-work in JavaScript before it gets cgit's pages, and turns away the AI
# crawlers it knows. It is cheap for a person and costly for a crawler fetching
# thousands of pages, and it catches bots that pretend to be browsers. Programs that
# don't claim to be a browser (git, curl) go straight through, and only cgit's pages
# are behind it: clones, downloads, the homepage and the tree view are not.
#
# git-reflector doesn't install Anubis: install its package first (see README), then
# set ANUBIS=1. This script then
#  - writes /etc/anubis/gitreflector.env and runs Anubis as anubis@gitreflector.service,
#    listening on 127.0.0.1:ANUBIS_PORT (8923) and asked by nginx about every request
#    to cgit (nginx's auth_request, Anubis's "subrequest authentication")
#  - copies Anubis's default bot policy to /etc/anubis/gitreflector.botPolicies.yaml
#    once (edit it as you like; it is kept), with DENY answered by 403, which this mode needs
#  - lets web archives' crawlers in (ANUBIS_ALLOW_ARCHIVES, on by default): its rules are
#    in /etc/anubis/gitreflector.archives.yaml, imported before Anubis's own rules in the
#    bot policy (after them with ANUBIS_ARCHIVES_FIRST=0)
#  - writes /etc/nginx/gitreflector-anubis-server.inc and gitreflector-anubis.inc, and
#    includes them in the server blocks and locations that serve cgit
#    (tools/nginx-anubis.py)
#  - with BEHIND_CLOUDFLARE=1, keeps the headers Cloudflare adds to every request from
#    Anubis, which would otherwise suspect every visitor and give them a harder challenge
#  - checks that a browser is sent to the challenge and git still gets cgit's pages;
#    if not, it says so
# When something is wrong it warns and exits with an error, and never turns Anubis off by
# itself: that would let the crawlers in without anyone noticing. Updates stop there too
# (update.sh --ignore-anubis goes on). Only ANUBIS=0 turns it off.
# With ANUBIS=0 the two nginx files hold only comments and anubis@gitreflector is stopped.
set -euo pipefail
cd "$(dirname "$0")/.."   # repo root
[ "$(id -u)" -eq 0 ] || { echo "run as root"; exit 1; }
CONFIG=/etc/gitreflector/config.env
set +u
# shellcheck source=/dev/null
[ -f "$CONFIG" ] && . "$CONFIG"
set -u
ANUBIS=${ANUBIS:-0} ANUBIS_PORT=${ANUBIS_PORT:-8923} SCHEME=${SCHEME:-https}
BEHIND_CLOUDFLARE=${BEHIND_CLOUDFLARE:-0}
ANUBIS_ALLOW_ARCHIVES=${ANUBIS_ALLOW_ARCHIVES:-1} ANUBIS_ARCHIVES_FIRST=${ANUBIS_ARCHIVES_FIRST:-1}

SRV_INC=/etc/nginx/gitreflector-anubis-server.inc
LOC_INC=/etc/nginx/gitreflector-anubis.inc
ENV_FILE=/etc/anubis/gitreflector.env
POLICY=/etc/anubis/gitreflector.botPolicies.yaml
ARCHIVES=/etc/anubis/gitreflector.archives.yaml
UNIT=anubis@gitreflector.service
SITES=(/etc/nginx/conf.d/gitreflector.conf /etc/nginx/sites-available/gitreflector)
stamp=$(date +%Y%m%d-%H%M%S)
on() { case "${1,,}" in 1|on|yes|true|enable|enabled) return 0 ;; *) return 1 ;; esac; }
selinux=0
if command -v selinuxenabled >/dev/null && selinuxenabled; then selinux=1; fi

# shellcheck source=tools/progress.sh
. tools/progress.sh
progress_start "Anubis"

write_off() {
    for f in "$SRV_INC" "$LOC_INC"; do
        printf '# %s (written by tools/install-anubis.sh): Anubis is off (ANUBIS=0).\n' "$f" > "$f"
        chmod 644 "$f"
        [ "$selinux" = 1 ] && restorecon "$f" 2>/dev/null || true
    done
}
# Off: nginx stops asking Anubis, then Anubis stops. Only does anything if it was on.
turn_off() {
    if [ -f "$SRV_INC" ] && grep -q '^location' "$SRV_INC"; then
        write_off
        nginx -t -q 2>/dev/null && systemctl reload nginx 2>/dev/null || true
        echo "    Anubis: off; cgit is served without it"
    elif [ ! -f "$SRV_INC" ]; then
        write_off
    fi
    if command -v systemctl >/dev/null && systemctl is-enabled -q "$UNIT" 2>/dev/null; then
        systemctl disable --now "$UNIT" 2>/dev/null || true
    fi
}

# Something is wrong: say what it means for cgit and stop, leaving Anubis as it is
fail() {
    if grep -qs '^location' "$SRV_INC" && grep -qsF "$LOC_INC" "${SITES[@]}"; then
        echo "    Anubis is still in front of cgit: its pages may give errors until this is fixed."
    else
        echo "    Anubis is not in front of cgit yet: its pages are open to every crawler until this is fixed."
    fi
    echo "    Fix it and run sudo tools/install-anubis.sh again, or turn Anubis off yourself:"
    echo "    sudo gitreflector-admin config ANUBIS off, then sudo tools/install-anubis.sh"
    exit 1
}

if ! on "$ANUBIS"; then
    turn_off
    exit 0
fi
echo "==> Anubis"
if ! command -v systemctl >/dev/null || [ ! -d /run/systemd/system ]; then
    echo "    no systemd running here; Anubis not set up"
    exit 0
fi
bin=$(command -v anubis 2>/dev/null || true)
if [ -z "$bin" ] || ! systemctl cat anubis@.service >/dev/null 2>&1; then
    echo "!!  ANUBIS=1, but Anubis isn't installed (no anubis command or anubis@.service)."
    echo "    Install its .deb or .rpm from https://github.com/TecharoHQ/anubis/releases, then"
    echo "    run this again (sudo tools/install-anubis.sh)."
    fail
fi
if ! nginx -V 2>&1 | grep -q -- '--with-http_auth_request_module'; then
    echo "!!  this nginx has no auth_request module, which Anubis needs here; Anubis not set up"
    fail
fi
if ! [[ "$ANUBIS_PORT" =~ ^[0-9]+$ ]] || [ "$ANUBIS_PORT" -lt 1024 ] || [ "$ANUBIS_PORT" -gt 65534 ]; then
    echo "!!  ANUBIS_PORT=$ANUBIS_PORT is not a port from 1024 to 65534; Anubis not set up"
    fail
fi

# --- Anubis itself ------------------------------------------------------------------
install -d -m 755 /etc/anubis
# Anubis reads its policy when it starts: note whether this run changes it
policy_was=$( { cat "$POLICY" "$ARCHIVES" 2>/dev/null || true; } | cksum)
if [ ! -f "$POLICY" ]; then
    src=""
    for f in /usr/share/doc/anubis/botPolicies.yaml /usr/share/doc/anubis/data/botPolicies.yaml; do
        [ -f "$f" ] && { src=$f; break; }
    done
    tmp=""
    if [ -z "$src" ]; then
        tmp=$(mktemp -d)
        "$bin" --extract-resources "$tmp/res" >/dev/null 2>&1 || true
        [ -f "$tmp/res/data/botPolicies.yaml" ] && src=$tmp/res/data/botPolicies.yaml
    fi
    if [ -z "$src" ]; then
        echo "!!  could not find Anubis's default bot policy (botPolicies.yaml); Anubis not set up"
        [ -n "$tmp" ] && rm -rf "$tmp"
        fail
    fi
    install -m 644 "$src" "$POLICY"
    [ -n "$tmp" ] && rm -rf "$tmp"
    echo "    bot policy: $POLICY (Anubis's default; yours to edit, it is kept)"
fi
# nginx takes any 200 from Anubis as "let it in", so a denied request must get 403
if grep -Eq '^[[:space:]]*DENY:[[:space:]]*200[[:space:]]*$' "$POLICY"; then
    sed -i -E 's/^([[:space:]]*DENY:[[:space:]]*)200[[:space:]]*$/\1403/' "$POLICY"
    echo "    bot policy: DENY answered with 403, which nginx's auth_request needs"
fi
# Web archives' crawlers (ANUBIS_ALLOW_ARCHIVES, on by default), so the site can still be
# saved in them. The Internet Archive and Arquivo.pt are known by their addresses, which
# can't be faked (the same ranges Anubis's own rules for them use); the others only by
# the name they give, which a bot could borrow. Anubis goes down the bot list and the
# first rule that allows or denies wins. Their rules are imported first, so no rule of
# Anubis's (headless browsers, say) turns them away (ANUBIS_ARCHIVES_FIRST, on by
# default); ANUBIS_ARCHIVES_FIRST=0 imports them last instead, so Anubis's deny rules
# still apply to them.
if on "$ANUBIS_ALLOW_ARCHIVES"; then
    cat > "$ARCHIVES.new" <<'EOF'
# /etc/anubis/gitreflector.archives.yaml (written by git-reflector's
# tools/install-anubis.sh: ANUBIS_ALLOW_ARCHIVES=1; every update writes it again).
# Imported in gitreflector.botPolicies.yaml (first, or last with ANUBIS_ARCHIVES_FIRST=0).
- name: gitreflector-internet-archive
  action: ALLOW
  # The Internet Archive's own network (AS7941): its crawler and Save Page Now
  remote_addresses: ["207.241.224.0/20", "208.70.24.0/21", "2620:0:9c0::/48"]
- name: gitreflector-arquivo-pt
  action: ALLOW
  remote_addresses: ["194.210.235.0/26", "2001:690:a00:1039::/64"]
- name: gitreflector-archive-crawlers
  action: ALLOW
  # The Internet Archive's crawlers from elsewhere, ArchiveTeam's ArchiveBot, the BnF,
  # and heritrix, which many national libraries run
  user_agent_regex: 'archive\.org_bot|special_archiver|ia_archiver|heritrix|ArchiveBot|bnf\.fr_bot'
EOF
    mv "$ARCHIVES.new" "$ARCHIVES"; chmod 644 "$ARCHIVES"
fi
# The one import line in the operator's policy: taken out, then put where it belongs
# (or left out with ANUBIS_ALLOW_ARCHIVES=0). Nothing else in the policy is touched.
line="  - import: $ARCHIVES  # git-reflector: ANUBIS_ALLOW_ARCHIVES"
where=none
if on "$ANUBIS_ALLOW_ARCHIVES"; then
    where=last; on "$ANUBIS_ARCHIVES_FIRST" && where=first
fi
if [ "$where" != none ] && ! grep -q '^bots:' "$POLICY"; then
    echo "!!  $POLICY has no bots: list, so web archives' crawlers couldn't be let in"
    where=none
fi
# first: right after "bots:". last: before the next top-level key after the list (or
# at the end of the file), after the list's last entry.
awk -v file="$ARCHIVES" -v line="$line" -v where="$where" '
    index($0, "import: " file) { next }
    inbots && /^[^ \t#-]/ { if (where == "last") print line; inbots = 0 }
    { print }
    !seen && /^bots:/ { seen = 1; inbots = 1; if (where == "first") print line }
    END { if (inbots && where == "last") print line }' "$POLICY" > "$POLICY.new"
if ! cmp -s "$POLICY.new" "$POLICY"; then
    cat "$POLICY.new" > "$POLICY"
    case $where in
        first) echo "    bot policy: web archives' crawlers let in before Anubis's own rules (ANUBIS_ARCHIVES_FIRST)" ;;
        last)  echo "    bot policy: web archives' crawlers let in after Anubis's own rules (ANUBIS_ARCHIVES_FIRST=0)" ;;
        none)  echo "    bot policy: web archives' crawlers no longer let in (ANUBIS_ALLOW_ARCHIVES=0)" ;;
    esac
fi
rm -f "$POLICY.new"
# The signing key stays the same across restarts, so visitors keep their pass
key=""
[ -f "$ENV_FILE" ] && key=$(sed -n 's/^ED25519_PRIVATE_KEY_HEX=//p' "$ENV_FILE" | tail -n 1)
[[ "$key" =~ ^[0-9a-f]{64}$ ]] || key=$(python3 -I -c 'import secrets; print(secrets.token_hex(32))')
secure=true; [ "$SCHEME" = http ] && secure=false
new_env=$(cat <<EOF
# $ENV_FILE (written by git-reflector's tools/install-anubis.sh from ANUBIS and
# ANUBIS_PORT in $CONFIG; every update writes it again, keeping the key)
BIND=127.0.0.1:$ANUBIS_PORT
BIND_NETWORK=tcp
METRICS_BIND=127.0.0.1:$((ANUBIS_PORT + 1))
METRICS_BIND_NETWORK=tcp
# nginx asks Anubis about each request (auth_request), so there is nothing to forward to
TARGET=" "
POLICY_FNAME=$POLICY
SERVE_ROBOTS_TXT=false
COOKIE_SECURE=$secure
ED25519_PRIVATE_KEY_HEX=$key
EOF
)
changed=0
[ "$( { cat "$POLICY" "$ARCHIVES" 2>/dev/null || true; } | cksum)" = "$policy_was" ] || changed=1
if [ ! -f "$ENV_FILE" ] || [ "$(cat "$ENV_FILE")" != "$new_env" ]; then
    (umask 077; printf '%s\n' "$new_env" > "$ENV_FILE")
    changed=1
fi
chmod 600 "$ENV_FILE"
systemctl daemon-reload
systemctl enable -q "$UNIT" 2>/dev/null || true
if [ "$changed" = 1 ] || ! systemctl is-active -q "$UNIT"; then systemctl restart "$UNIT" || true; fi   # (a failure shows below)
# It can take a while on a busy server: a minute, unless its service has failed
up=0 why="" until=$((SECONDS + 60))
while :; do
    if why=$(curl -sS -o /dev/null --max-time 5 "http://127.0.0.1:$ANUBIS_PORT/.within.website/x/cmd/anubis/api/check" 2>&1); then up=1; break; fi
    if [ "$SECONDS" -ge "$until" ] || systemctl is-failed -q "$UNIT"; then break; fi
    sleep 1
done
if [ "$up" = 0 ]; then
    echo "!!  Anubis doesn't answer on 127.0.0.1:$ANUBIS_PORT:"
    echo "    last try: $why"
    journalctl -u "$UNIT" -n 5 --no-pager 2>/dev/null | sed 's/^/    /' || true
    fail
fi

# --- nginx ----------------------------------------------------------------------------
# Anubis's own rules add suspicion to requests with Cloudflare's headers, to catch bots
# that run on Cloudflare. Behind Cloudflare every visitor has these three, and everyone
# would get a challenge that takes phones seconds. An empty value means nginx doesn't
# send the header. Cf-Worker and Cf-Ew-Via still go to Anubis: only programs running on
# Cloudflare have those.
cf_headers=""
if [ "$BEHIND_CLOUDFLARE" = 1 ]; then
    cf_headers='
    # BEHIND_CLOUDFLARE=1: Cloudflare adds these to every request, so they say nothing
    # about the visitor, but Anubis would give everyone a harder challenge for them
    proxy_set_header Cf-Ray "";
    proxy_set_header Cf-Visitor "";
    proxy_set_header Cdn-Loop "";'
fi
cat > "$SRV_INC.new" <<EOF
# $SRV_INC (written by tools/install-anubis.sh: ANUBIS=1). Included in each server block
# that serves cgit. Anubis answers here: its challenge page, its scripts, and the check
# nginx makes before each request to cgit (gitreflector-anubis.inc).
location ^~ /.within.website/ {
    auth_request off;
    proxy_pass http://127.0.0.1:$ANUBIS_PORT;
    proxy_set_header Host \$http_host;
    proxy_set_header X-Real-IP \$remote_addr;
    proxy_set_header X-Forwarded-For \$remote_addr;$cf_headers
    proxy_pass_request_body off;
    proxy_set_header Content-Length "";
    # The challenge page needs inline scripts and web workers, which the site's own
    # Content-Security-Policy forbids: these headers take the place of the site's here
    add_header X-Content-Type-Options nosniff always;
    add_header X-Frame-Options SAMEORIGIN always;
    add_header Referrer-Policy strict-origin-when-cross-origin always;
    add_header Content-Security-Policy "default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self'; font-src 'self' data:; connect-src 'self'; worker-src 'self' blob:; base-uri 'none'; form-action 'self'; frame-ancestors 'self'" always;
    include /etc/nginx/gitreflector-hsts.inc;
}
# A request Anubis hasn't let in goes to the challenge, and back to the page once solved
location @gitreflector_anubis {
    auth_request off;
    return 307 /.within.website/?redir=$SCHEME://\$host\$request_uri;
}
EOF
cat > "$LOC_INC.new" <<EOF
# $LOC_INC (written by tools/install-anubis.sh: ANUBIS=1). Included in each cgit
# location: Anubis is asked about every request first.
auth_request /.within.website/x/cmd/anubis/api/check;
error_page 401 = @gitreflector_anubis;
EOF
for f in "$SRV_INC" "$LOC_INC"; do
    [ -f "$f" ] && cp -p "$f" "$f.bak-$stamp"
    mv "$f.new" "$f"; chmod 644 "$f"
    [ "$selinux" = 1 ] && restorecon "$f" 2>/dev/null || true
done
patched=()
for f in "${SITES[@]}"; do
    [ -f "$f" ] || continue
    cp -p "$f" "$f.bak-anubis-$stamp"
    if [ -n "$(python3 -I tools/nginx-anubis.py "$f")" ]; then
        patched+=("$f")
    else
        rm -f "$f.bak-anubis-$stamp"
    fi
done
# nginx refused the new settings: back to the ones it had, so it can still start
put_back() {
    for f in "${patched[@]}"; do cp -p "$f.bak-anubis-$stamp" "$f"; rm -f "$f.bak-anubis-$stamp"; done
    patched=()
    [ -f "$SRV_INC.bak-$stamp" ] && [ -f "$LOC_INC.bak-$stamp" ] || write_off
    for f in "$SRV_INC" "$LOC_INC"; do
        if [ -f "$f.bak-$stamp" ]; then mv "$f.bak-$stamp" "$f"; fi
    done
}
# The backups are only for an nginx that refuses the settings
drop_backups() {
    for f in "${patched[@]}"; do rm -f "$f.bak-anubis-$stamp"; done
    rm -f "$SRV_INC.bak-$stamp" "$LOC_INC.bak-$stamp"
}
if ! grep -qsF "$LOC_INC" "${SITES[@]}"; then
    echo "!!  found no cgit location in ${SITES[*]}; Anubis not put in front of cgit"
    drop_backups
    fail
fi
if ! nginx -t -q 2>/dev/null; then
    echo "!!  nginx rejected the Anubis settings; putting the site back as it was:"
    nginx -t 2>&1 | sed 's/^/    /' | head -5 || true
    put_back
    fail
fi
drop_backups
systemctl reload nginx

# --- does it work? ------------------------------------------------------------------
# A browser should be sent to the challenge (307 to /.within.website/), and git, which
# doesn't claim to be a browser, should get cgit's page. Asked of nginx on this machine.
domain=${DOMAIN:-localhost} path=/repos/ port=443 web=$SCHEME
host=$domain
if [ -f /etc/nginx/gitreflector-common.inc ] && [ -f /etc/nginx/conf.d/gitreflector.conf ]; then
    g=$(sed -n 's/^[[:space:]]*server_name[[:space:]]\+\(git\.[^;[:space:]]*\).*/\1/p' /etc/nginx/conf.d/gitreflector.conf | head -n 1)
    [ -n "$g" ] && host=$g path=/
fi
[ "$web" = http ] && port=80
# Plain http only if https isn't served on this machine (a proxy in front does it). An
# answer that is only slow (curl's 28: a sync keeps the server busy) still means https: on
# port 80 there is just the redirect to it. Anubis answers this one, so cgit isn't waited for.
if [ "$web" = https ]; then
    rc=0
    curl -sk -o /dev/null --max-time 10 --resolve "$host:443:127.0.0.1" \
        "https://$host/.within.website/x/cmd/anubis/api/check" 2>/dev/null || rc=$?
    if [ "$rc" != 0 ] && [ "$rc" != 28 ]; then web=http port=80; fi
fi
# A busy server can be slow to answer, or still finishing the reload: three tries
works=0
for try in 1 2 3; do
    sleep "$try"
    browser=$(curl -sk -o /dev/null -w '%{http_code} %{redirect_url}' --max-time 20 \
        -A 'Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0' \
        --resolve "$host:$port:127.0.0.1" "$web://$host$path" 2>/dev/null || true)
    git=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 30 -A 'git/2.47.0' \
        --resolve "$host:$port:127.0.0.1" "$web://$host$path" 2>/dev/null || true)
    if [[ "$browser" == 307\ *"/.within.website/"* ]] && [[ "$git" == 2?? ]]; then works=1; break; fi
done
if [ "$works" = 1 ]; then
    echo "    Anubis: in front of cgit (browsers solve a challenge first; git and curl go straight through)"
else
    echo "!!  with Anubis, a browser got '${browser:-no answer}' and git got '${git:-no answer}' from $web://$host$path"
    if [ "$selinux" = 1 ]; then
        echo "    SELinux may be stopping nginx from reaching Anubis on port $ANUBIS_PORT:"
        echo "    sudo setsebool -P httpd_can_network_connect 1, then run this again"
    fi
    echo "    Anubis's log: journalctl -u $UNIT; nginx's: /var/log/nginx/error.log"
    fail
fi
