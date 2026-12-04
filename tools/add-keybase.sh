#!/usr/bin/env bash
# Publish a Keybase proof for one of this server's domains (run on the server):
#
#   sudo tools/add-keybase.sh example.com keybase.txt     # the file Keybase gave you
#   sudo tools/add-keybase.sh example.com -               # or paste it, then Ctrl-D
#   sudo tools/add-keybase.sh -r example.com              # take it down again
#
# Each domain (and git.<domain>) has its own proof, served at
# https://<domain>/.well-known/keybase.txt and https://<domain>/keybase.txt.
set -euo pipefail
dir=${KEYBASE_DIR:-/srv/www/home/keybase}
[ "$(id -u)" -eq 0 ] || { echo "run as root"; exit 1; }
remove=0; [ "${1:-}" = -r ] && { remove=1; shift; }
domain=$(printf '%s' "${1:-}" | tr 'A-Z' 'a-z')
[[ "$domain" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]] ||
    { echo "usage: tools/add-keybase.sh [-r] <domain> [<proof file> | -]"; exit 1; }
if [ "$remove" = 1 ]; then
    rm -f "$dir/$domain.txt"; echo "removed the Keybase proof for $domain"; exit 0
fi
src=${2:?"give the proof file Keybase gave you, or - to paste it"}
tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT
if [ "$src" = - ]; then cat > "$tmp"; else cat -- "$src" > "$tmp"; fi
grep -qi 'keybase\.io' "$tmp" ||
    { echo "that does not look like a Keybase proof (it never mentions keybase.io)"; exit 1; }
grep -qiF -- "$domain" "$tmp" || echo "warning: the proof does not mention $domain"
install -d -m 755 "$dir"
install -m 644 "$tmp" "$dir/$domain.txt"
command -v restorecon >/dev/null && restorecon -R "$dir" 2>/dev/null || true
echo "published: https://$domain/.well-known/keybase.txt (and /keybase.txt)"
echo "now press the verify button on keybase.io"
