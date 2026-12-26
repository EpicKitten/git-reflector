#!/usr/bin/env bash
# Answer requests for names this server doesn't serve, such as scans of its bare IP
# address, with nothing:   sudo tools/install-default-server.sh
#
# Without this, nginx hands any request whose Host (or TLS SNI) matches no server_name to
# the first server block on that port: the git-reflector site, with its certificate. A
# scanner that tries every IP address can then tie this server's address to the domain,
# even when the domain is behind Cloudflare.
#
# Writes /etc/nginx/conf.d/gitreflector-default.conf: one server block, marked
# default_server on every address and port nginx already listens on, that closes the
# connection without an answer (444). On TLS ports it refuses the handshake before any
# certificate is sent (ssl_reject_handshake, nginx 1.19.4+); older nginx gets a
# self-signed certificate for the name "invalid" instead.
#
# Ports that already have a default_server somewhere else are left to it. Run again after
# certbot or split-domains.sh adds a port (both setup scripts, update.sh and
# split-domains.sh run it). If nginx rejects the result, the old file is put back.
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "run as root"; exit 1; }
command -v nginx >/dev/null || { echo "ERROR: nginx not found"; exit 1; }

CONF=/etc/nginx/conf.d/gitreflector-default.conf
CERT=/etc/gitreflector/default-server.crt
KEY=/etc/gitreflector/default-server.key

# Every address nginx listens on outside this file, minus those with a default_server
# elsewhere. Prints "addr ssl|plain" per line.
# Read the config without this file, so a default_server added elsewhere since the last
# run (which would clash with ours) doesn't stop us from stepping aside for it.
old=""
if [ -f "$CONF" ]; then
    old=$(cat "$CONF"); : > "$CONF"
    trap 'printf "%s\n" "$old" > "$CONF"' EXIT
fi
dump=$(nginx -T 2>/dev/null) || { echo "ERROR: nginx -T failed; fix the current config first (nginx -t)"; exit 1; }
if [ -f "$CONF" ] && [ -n "$old" ]; then printf '%s\n' "$old" > "$CONF"; fi
trap - EXIT
# shellcheck source=tools/progress.sh
. "$(dirname "$0")/progress.sh"
progress_start "Default server"
grep -Eq '^[[:space:]]*include[[:space:]]+/etc/nginx/conf\.d/\*\.conf;' <<<"$dump" ||
    { echo "ERROR: nginx doesn't read /etc/nginx/conf.d/*.conf; add the catch-all by hand"; exit 1; }
addrs=$(python3 -c '
import re, sys
ours = sys.argv[1]
cur, seen, ssl, dflt = None, [], set(), set()
for line in sys.stdin:
    m = re.match(r"# configuration file (.+):$", line.rstrip("\n"))
    if m:
        cur = m.group(1)
        continue
    if cur == ours:
        continue
    line = line.split("#", 1)[0]
    for m in re.finditer(r"(?:^|[;{}\s])listen\s+([^;]+);", line):
        addr, *opts = m.group(1).split()
        if addr.startswith("unix:") or "quic" in opts:
            continue
        if re.fullmatch(r"\d+", addr):
            addr = "*:" + addr
        elif not re.search(r":\d+$", addr):
            addr += ":80"        # an address with no port is port 80
        addr = re.sub(r"^0\.0\.0\.0:", "*:", addr)
        if addr not in seen:
            seen.append(addr)
        if "ssl" in opts:
            ssl.add(addr)
        if "default_server" in opts or "default" in opts:
            dflt.add(addr)
for a in seen:
    if a not in dflt:
        print(a[2:] if a.startswith("*:") else a, "ssl" if a in ssl else "plain")
' "$CONF" <<<"$dump")

if [ -z "$addrs" ]; then
    echo "    default server: every port already has one; nothing to do"
    if [ -f "$CONF" ]; then
        cp -p "$CONF" "$CONF.bak-$(date +%Y%m%d-%H%M%S)"; : > "$CONF"
        nginx -t -q && systemctl reload nginx
    fi
    exit 0
fi

# TLS: refuse the handshake where nginx can, otherwise a throwaway self-signed certificate
tls=""
if grep -q ' ssl$' <<<"$addrs"; then
    v=$(nginx -v 2>&1 | sed -n 's|.*nginx/\([0-9.]*\).*|\1|p')
    if [ -n "$v" ] && [ "$(printf '%s\n1.19.4\n' "$v" | sort -V | head -1)" = 1.19.4 ]; then
        tls="    ssl_reject_handshake on;"
    elif command -v openssl >/dev/null; then
        if [ ! -s "$CERT" ] || [ ! -s "$KEY" ]; then
            install -d -m 755 /etc/gitreflector
            (umask 077; openssl req -x509 -newkey rsa:2048 -nodes -days 36500 -subj "/CN=invalid" \
                -keyout "$KEY" -out "$CERT" 2>/dev/null)
            chmod 644 "$CERT"
            if command -v selinuxenabled >/dev/null && selinuxenabled; then restorecon "$CERT" "$KEY" 2>/dev/null || true; fi
        fi
        tls="    ssl_certificate     $CERT;
    ssl_certificate_key $KEY;"
    else
        echo "!!  nginx $v can't refuse TLS handshakes and openssl is missing: TLS ports left out"
        addrs=$(grep -v ' ssl$' <<<"$addrs" || true)
        [ -n "$addrs" ] || exit 0
    fi
fi

new=$(
    echo "# $CONF (written by git-reflector's tools/install-default-server.sh; it rewrites this file)"
    echo "# Requests for any name not served here, such as scans of the bare IP address, get"
    echo "# no answer, and TLS handshakes for them fail before a certificate is sent."
    echo "server {"
    while read -r a kind; do
        printf '    listen %s%s default_server;\n' "$a" "$([ "$kind" = ssl ] && echo ' ssl')"
    done <<<"$addrs"
    # A name no request uses: "_" would clash with the distro's own catch-all block
    echo "    server_name gitreflector-default.invalid;"
    [ -z "$tls" ] || echo "$tls"
    echo "    access_log off;"
    echo "    return 444;"
    echo "}"
)
if [ -f "$CONF" ] && [ "$(cat "$CONF")" = "$new" ]; then
    echo "    default server: up to date"
    exit 0
fi

had=0
if [ -f "$CONF" ]; then had=1; bak="$CONF.bak-$(date +%Y%m%d-%H%M%S)"; cp -p "$CONF" "$bak"; fi
printf '%s\n' "$new" > "$CONF"
if command -v selinuxenabled >/dev/null && selinuxenabled; then restorecon "$CONF" 2>/dev/null || true; fi
if ! nginx -t -q; then
    echo "!!  nginx rejected $CONF; putting back the old one"
    if [ "$had" = 1 ]; then cp -p "$bak" "$CONF"; else rm -f "$CONF"; fi
    exit 1
fi
systemctl reload nginx
echo "    default server: unknown names get no answer on $(awk '{print $1}' <<<"$addrs" | tr '\n' ' ')"
