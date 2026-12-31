#!/usr/bin/env bash
# For a site behind Cloudflare's proxy (BEHIND_CLOUDFLARE=1 in config.env):
#
#   sudo tools/cloudflare.sh refresh        get Cloudflare's current address list, and
#                                           use it for the two things below that are on
#   sudo tools/cloudflare.sh firewall on    let only Cloudflare reach ports 80 and 443
#   sudo tools/cloudflare.sh firewall off   let everyone reach them again
#   sudo tools/cloudflare.sh status         what is on, and how old the address list is
#
# Visitors' own addresses: behind Cloudflare, every request nginx sees comes from one of
# Cloudflare's addresses, so the logs and cgit's rate limit see Cloudflare, not the
# visitor (one busy visitor slows down everyone who shares that Cloudflare address). With
# BEHIND_CLOUDFLARE=1, /etc/nginx/conf.d/gitreflector-cloudflare.conf has nginx take the
# visitor's address from the CF-Connecting-IP header, only for requests that really come
# from Cloudflare's addresses (anyone else could write that header). If nginx's config
# already has a "real_ip_header CF-Connecting-IP" of the operator's own, that line is used
# and the file only adds the addresses: nginx takes the header line only once.
#
# The firewall: the catch-all default server already hides the site from scans of the IP
# address, but someone who guesses the address can still ask it for the domain by name.
# With the firewall on, only Cloudflare's addresses (and this machine) get through to
# ports 80 and 443. It is its own nftables table (inet gitreflector), loaded at boot by
# gitreflector-firewall.service: it touches nothing but ports 80 and 443, so SSH and any
# firewall already here (ufw, firewalld) stay as they were. "firewall on" refuses if the
# domain's DNS doesn't point at Cloudflare, since the site would then be unreachable.
#
# "firewall on" also starts a daily timer (gitreflector-cloudflare.timer) that runs
# "refresh", and update.sh runs it too, so the address list stays current.
set -euo pipefail
cd "$(dirname "$0")/.."   # repo root
[ "$(id -u)" -eq 0 ] || { echo "run as root"; exit 1; }
CONFIG=/etc/gitreflector/config.env
CACHE=/etc/gitreflector/cloudflare-ips.txt
NGINX_CONF=/etc/nginx/conf.d/gitreflector-cloudflare.conf
NFT_FILE=/etc/gitreflector/firewall.nft
UNIT=/etc/systemd/system/gitreflector-firewall.service
TIMER=/etc/systemd/system/gitreflector-cloudflare.timer
set +u
# shellcheck source=/dev/null
[ -f "$CONFIG" ] && . "$CONFIG"
set -u
BEHIND_CLOUDFLARE=${BEHIND_CLOUDFLARE:-0}
stamp=$(date +%Y%m%d-%H%M%S)

usage() { sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

# Cloudflare's address ranges, one per line, IPv4 first. Fetched fresh when possible and
# kept in $CACHE; the copy there is used when cloudflare.com can't be reached.
ranges() {
    local tmp v4 v6
    tmp=$(mktemp)
    if v4=$(curl -fs --max-time 20 https://www.cloudflare.com/ips-v4) &&
       v6=$(curl -fs --max-time 20 https://www.cloudflare.com/ips-v6) &&
       printf '%s\n%s\n' "$v4" "$v6" | python3 -I -c '
import ipaddress, sys
nets = []
for line in sys.stdin:
    line = line.strip()
    if line:
        nets.append(ipaddress.ip_network(line))   # anything else: an error, and the copy is kept
v4 = [n for n in nets if n.version == 4]
v6 = [n for n in nets if n.version == 6]
if len(v4) < 5 or len(v6) < 3:
    sys.exit("too few ranges")
print("\n".join(str(n) for n in v4 + v6))' > "$tmp" 2>/dev/null; then
        if ! cmp -s "$tmp" "$CACHE"; then
            install -d -m 755 /etc/gitreflector
            install -m 644 "$tmp" "$CACHE"
            echo "    Cloudflare's address list updated ($(grep -c . "$CACHE") ranges)" >&2
        fi
        touch "$CACHE"   # its age says when it was last checked
    elif [ -s "$CACHE" ]; then
        echo "!!  could not get Cloudflare's address list; using the copy from $(date -r "$CACHE" +%Y-%m-%d)" >&2
    else
        rm -f "$tmp"
        echo "!!  could not get Cloudflare's address list (https://www.cloudflare.com/ips-v4), and there is no copy" >&2
        return 1
    fi
    rm -f "$tmp"
    cat "$CACHE"
}

# Every real_ip_header in nginx's config, as "<file> <header>" lines. The config must be
# valid, or nginx prints nothing.
realip_headers() {
    nginx -T 2>/dev/null | awk '
        /^# configuration file / { file = $4; sub(/:$/, "", file) }
        /^[[:space:]]*real_ip_header[[:space:]]/ { h = $2; gsub(/[;"\047]/, "", h); print file, h }' || true
}

# nginx: visitors' own addresses from CF-Connecting-IP, for requests from Cloudflare
nginx_realip() {
    local list=$1 new err own="" short
    new=$(
        echo "# $NGINX_CONF (written by git-reflector's tools/cloudflare.sh refresh,"
        echo "# because BEHIND_CLOUDFLARE=1; update.sh rewrites it)"
        echo "# Requests from Cloudflare's addresses are logged and rate-limited by the visitor's"
        echo "# own address, which Cloudflare puts in CF-Connecting-IP."
        while read -r n; do [ -n "$n" ] && echo "set_real_ip_from $n;"; done <<<"$list"
        echo "real_ip_header CF-Connecting-IP;"
    )
    if [ -f "$NGINX_CONF" ] && [ "$(cat "$NGINX_CONF")" = "$new" ] && nginx -t -q 2>/dev/null; then
        echo "    nginx: visitors' own addresses (up to date)"
        return 0
    fi
    grep -Eq '^[[:space:]]*include[[:space:]]+(/etc/nginx/)?conf\.d/\*\.conf;' /etc/nginx/nginx.conf ||
        { echo "!!  nginx doesn't read /etc/nginx/conf.d/*.conf; visitors' addresses left as they are"; return 1; }
    local had=0
    if [ -f "$NGINX_CONF" ]; then had=1; cp -p "$NGINX_CONF" "$NGINX_CONF.bak-$stamp"; fi
    printf '%s\n' "$new" > "$NGINX_CONF"; chmod 644 "$NGINX_CONF"
    if command -v selinuxenabled >/dev/null && selinuxenabled; then restorecon "$NGINX_CONF" 2>/dev/null || true; fi
    if err=$(nginx -t 2>&1); then
        rm -f "$NGINX_CONF.bak-$stamp"
        systemctl reload nginx 2>/dev/null || true
        echo "    nginx: logs and rate limits see visitors' own addresses, not Cloudflare's"
        return 0
    fi
    # A real_ip_header of the operator's own: when it is the same one, only add the addresses
    if [[ "$err" == *'"real_ip_header" directive is duplicate'* ]]; then
        rm -f "$NGINX_CONF"
        own=$(realip_headers)
        if [ -n "$own" ] && ! grep -qiv ' CF-Connecting-IP$' <<<"$own"; then
            short=$(grep -v '^real_ip_header ' <<<"$new"
                    echo "# real_ip_header CF-Connecting-IP is already set in ${own%% *}")
            printf '%s\n' "$short" > "$NGINX_CONF"; chmod 644 "$NGINX_CONF"
            if command -v selinuxenabled >/dev/null && selinuxenabled; then restorecon "$NGINX_CONF" 2>/dev/null || true; fi
            if err=$(nginx -t 2>&1); then
                if [ "$had" = 1 ] && cmp -s "$NGINX_CONF" "$NGINX_CONF.bak-$stamp"; then
                    echo "    nginx: visitors' own addresses (up to date; real_ip_header is in ${own%% *})"
                else
                    systemctl reload nginx 2>/dev/null || true
                    echo "    nginx: logs and rate limits see visitors' own addresses, not Cloudflare's"
                    echo "    (with the real_ip_header already in ${own%% *})"
                fi
                rm -f "$NGINX_CONF.bak-$stamp"
                return 0
            fi
        fi
    fi
    echo "!!  nginx rejected $NGINX_CONF; put back as it was:"
    sed 's/^/    /' <<<"$err" | head -3
    if [ -n "$own" ]; then
        echo "    nginx's config already has a real_ip_header:"
        sed 's/^/      /' <<<"$own"
        echo "    Behind Cloudflare it should be CF-Connecting-IP. Change or remove it, then run"
        echo "    sudo tools/cloudflare.sh refresh"
    fi
    if [ "$had" = 1 ]; then mv "$NGINX_CONF.bak-$stamp" "$NGINX_CONF"; else rm -f "$NGINX_CONF"; fi
    return 1
}

nginx_realip_off() {
    [ -f "$NGINX_CONF" ] || return 0
    mv "$NGINX_CONF" "$NGINX_CONF.bak-$stamp"
    if nginx -t -q 2>/dev/null; then systemctl reload nginx 2>/dev/null || true; fi
    echo "    nginx: BEHIND_CLOUDFLARE isn't 1, so $NGINX_CONF was taken out (backup: $NGINX_CONF.bak-$stamp)"
}

# The nftables ruleset: one table of its own, replaced in one step (add, delete, define)
nft_rules() {
    local list=$1 v4 v6
    v4=$(grep -v ':' <<<"$list" | paste -sd, - | sed 's/,/, /g')
    v6=$(grep ':' <<<"$list" | paste -sd, - | sed 's/,/, /g')
    [ -n "$v4" ] && [ -n "$v6" ] || { echo "!!  Cloudflare's address list has no IPv4 or no IPv6 ranges" >&2; return 1; }
    cat <<NFT
#!/usr/sbin/nft -f
# $NFT_FILE (written by git-reflector's tools/cloudflare.sh; update.sh rewrites it)
# Only Cloudflare's addresses, and this machine, reach ports 80 and 443. Nothing else is
# touched: SSH and other ports are left to the system's own firewall, if any.
# Turn off with: sudo tools/cloudflare.sh firewall off
add table inet gitreflector
delete table inet gitreflector
table inet gitreflector {
    set cloudflare4 {
        type ipv4_addr; flags interval
        elements = { $v4 }
    }
    set cloudflare6 {
        type ipv6_addr; flags interval
        elements = { $v6 }
    }
    chain input {
        type filter hook input priority -10; policy accept;
        iif "lo" accept
        tcp dport { 80, 443 } ip saddr != @cloudflare4 drop
        udp dport 443 ip saddr != @cloudflare4 drop
        tcp dport { 80, 443 } ip6 saddr != @cloudflare6 drop
        udp dport 443 ip6 saddr != @cloudflare6 drop
    }
}
NFT
}

# Write the ruleset and load it (when it changed or isn't loaded)
firewall_load() {
    local list=$1 new nft
    nft=$(command -v nft) || { echo "!!  nft is not installed"; return 1; }
    new=$(nft_rules "$list") || return 1
    if [ -f "$NFT_FILE" ] && [ "$(cat "$NFT_FILE")" = "$new" ] && "$nft" list table inet gitreflector >/dev/null 2>&1; then
        echo "    firewall: only Cloudflare reaches ports 80 and 443 (up to date)"
        return 0
    fi
    printf '%s\n' "$new" > "$NFT_FILE.new"
    if ! "$nft" -c -f "$NFT_FILE.new"; then
        rm -f "$NFT_FILE.new"
        echo "!!  nft rejected the new rules; the firewall is left as it was"
        return 1
    fi
    mv "$NFT_FILE.new" "$NFT_FILE"; chmod 644 "$NFT_FILE"
    "$nft" -f "$NFT_FILE"
    echo "    firewall: only Cloudflare reaches ports 80 and 443"
}

# Does DOMAIN (and git.<domain> with several domains) point only at Cloudflare?
dns_on_cloudflare() {
    local list=$1 names=${DOMAIN:-} name addrs
    [ -n "$names" ] || { echo "!!  no DOMAIN in $CONFIG"; return 1; }
    if [ -f /etc/nginx/conf.d/gitreflector.conf ] && [ -f /etc/nginx/gitreflector-common.inc ]; then
        names=$(sed -n 's/^[[:space:]]*server_name[[:space:]]\+\([^;]*\);.*/\1/p' /etc/nginx/conf.d/gitreflector.conf |
                tr ' ' '\n' | grep -E '^[A-Za-z0-9.-]+$' | sort -u | tr '\n' ' ')
    fi
    for name in $names; do
        addrs=$(getent ahosts "$name" 2>/dev/null | awk '{print $1}' | sort -u)
        [ -n "$addrs" ] || { echo "!!  $name doesn't resolve"; return 1; }
        # shellcheck disable=SC2086
        if ! python3 -I -c '
import ipaddress, sys
nets = [ipaddress.ip_network(l) for l in open(sys.argv[1]).read().split()]
bad = [a for a in sys.argv[2:] if not any(ipaddress.ip_address(a) in n for n in nets)]
if bad:
    print(" ".join(bad)); sys.exit(1)' <(printf '%s\n' "$list") $addrs; then
            echo "!!  $name points at an address that isn't Cloudflare's (above): is its DNS record proxied (orange cloud)?"
            return 1
        fi
    done
}

set_behind() {   # BEHIND_CLOUDFLARE=1 in config.env
    [ -f "$CONFIG" ] || return 0
    if grep -q '^BEHIND_CLOUDFLARE=' "$CONFIG"; then sed -i 's/^BEHIND_CLOUDFLARE=.*/BEHIND_CLOUDFLARE=1/' "$CONFIG"
    else printf '\n# 1 = the site is behind Cloudflare (see config.env in the repo)\nBEHIND_CLOUDFLARE=1\n' >> "$CONFIG"; fi
    BEHIND_CLOUDFLARE=1
}

# shellcheck source=tools/progress.sh
. tools/progress.sh
cmd=${1:-}
case "$cmd" in refresh|firewall) progress_start "Cloudflare" ;; esac
case "$cmd" in
    refresh)
        if [ "$BEHIND_CLOUDFLARE" != 1 ] && [ ! -f "$NFT_FILE" ]; then
            nginx_realip_off
            exit 0
        fi
        list=$(ranges) || exit 1
        rc=0
        if [ "$BEHIND_CLOUDFLARE" = 1 ]; then nginx_realip "$list" || rc=1; else nginx_realip_off; fi
        if [ -f "$NFT_FILE" ]; then firewall_load "$list" || rc=1; fi
        exit $rc
        ;;
    firewall)
        case "${2:-}" in
            on)
                force=0; [ "${3:-}" = --force ] && force=1
                if ! command -v nft >/dev/null; then
                    echo "==> Installing nftables"
                    # shellcheck source=tools/distro.sh
                    . tools/distro.sh
                    pkg_install nftables
                fi
                list=$(ranges) || exit 1
                if ! dns_on_cloudflare "$list"; then
                    if [ "$force" = 1 ]; then echo "    going on anyway (--force)"
                    else echo "    Not turned on: the site would be unreachable. Fix DNS, or run again with --force."; exit 1; fi
                fi
                set_behind
                echo "==> Firewall"
                firewall_load "$list"
                sed -e "s|@NFT@|$(command -v nft)|g" -e "s|@CHECKOUT@|$(pwd)|g" systemd/gitreflector-firewall.service > "$UNIT"
                sed "s|@CHECKOUT@|$(pwd)|g" systemd/gitreflector-cloudflare.service > /etc/systemd/system/gitreflector-cloudflare.service
                install -m 644 systemd/gitreflector-cloudflare.timer "$TIMER"
                systemctl daemon-reload
                systemctl enable -q gitreflector-firewall.service
                systemctl start gitreflector-firewall.service
                systemctl enable -q --now gitreflector-cloudflare.timer
                echo "    loaded at every boot by gitreflector-firewall.service; Cloudflare's"
                echo "    addresses are checked daily (gitreflector-cloudflare.timer)"
                echo "==> nginx"
                nginx_realip "$list" || true
                # Anubis, if it is on, must no longer see the headers Cloudflare adds
                if grep -qs '^location' /etc/nginx/gitreflector-anubis-server.inc; then
                    tools/install-anubis.sh || true   # (it says what is wrong)
                fi
                ;;
            off)
                if [ -f "$UNIT" ] || [ -f "$TIMER" ]; then
                    systemctl disable -q --now gitreflector-cloudflare.timer 2>/dev/null || true
                    systemctl disable -q --now gitreflector-firewall.service 2>/dev/null || true
                    rm -f "$UNIT" "$TIMER" /etc/systemd/system/gitreflector-cloudflare.service
                    systemctl daemon-reload
                fi
                command -v nft >/dev/null && nft delete table inet gitreflector 2>/dev/null || true
                [ -f "$NFT_FILE" ] && mv "$NFT_FILE" "$NFT_FILE.off-$stamp"
                echo "    firewall off: everyone can reach ports 80 and 443 again"
                echo "    (BEHIND_CLOUDFLARE stays as it is in $CONFIG)"
                ;;
            *) usage ;;
        esac
        ;;
    status)
        echo "BEHIND_CLOUDFLARE=$BEHIND_CLOUDFLARE"
        if [ -f "$NGINX_CONF" ]; then echo "nginx: visitors' own addresses from CF-Connecting-IP ($NGINX_CONF)"
        else echo "nginx: sees the addresses requests come from"; fi
        if command -v nft >/dev/null && nft list table inet gitreflector >/dev/null 2>&1; then
            echo "firewall: on, only Cloudflare reaches ports 80 and 443"
        elif [ -f "$NFT_FILE" ]; then
            echo "firewall: on in $NFT_FILE, but not loaded (systemctl restart gitreflector-firewall)"
        else
            echo "firewall: off (sudo tools/cloudflare.sh firewall on)"
        fi
        [ -f "$CACHE" ] && echo "address list: $(grep -c . "$CACHE") ranges, checked $(date -r "$CACHE" '+%Y-%m-%d %H:%M')"
        ;;
    *) usage ;;
esac
