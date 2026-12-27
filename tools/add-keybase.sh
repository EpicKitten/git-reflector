#!/usr/bin/env bash
# Publish a Keybase proof for one of this server's domains (run on the server):
#
#   sudo tools/add-keybase.sh example.com                 # paste it in an editor, save and quit
#   sudo tools/add-keybase.sh example.com keybase.txt     # or give the file Keybase gave you
#   sudo tools/add-keybase.sh example.com -               # or read it from a pipe
#   sudo tools/add-keybase.sh -r example.com              # take it down again
#
# Each domain (and git.<domain>) has its own proof, served at
# https://<domain>/.well-known/keybase.txt and https://<domain>/keybase.txt.
# The editor is $SUDO_EDITOR, $VISUAL or $EDITOR, else the first one found. It starts with
# the proof published now, if there is one. Quitting without saving changes nothing.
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
src=${2:-}
# A folder, so backup files an editor leaves beside the proof go too.
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
tmp=$work/keybase.txt
if [ "$src" = - ]; then
    cat > "$tmp"
elif [ -n "$src" ]; then
    cat -- "$src" > "$tmp"
else
    [ -t 0 ] && [ -t 1 ] ||
        { echo "no terminal to open an editor in: give the proof file, or - to read it from a pipe"; exit 1; }
    editor=${SUDO_EDITOR:-${VISUAL:-${EDITOR:-}}}
    if [ -z "$editor" ]; then
        for e in sensible-editor nano vim vi; do
            command -v "$e" >/dev/null && { editor=$e; break; }
        done
    fi
    [ -n "$editor" ] ||
        { echo "no text editor found: set EDITOR, or give the proof file"; exit 1; }
    old=$work/before
    if [ -f "$dir/$domain.txt" ]; then cat "$dir/$domain.txt" > "$old"; else : > "$old"; fi
    cat "$old" > "$tmp"
    # Not quoted: the setting may have options, like "code --wait".
    $editor "$tmp" || { echo "the editor failed ($editor): nothing changed"; exit 1; }
    if cmp -s "$old" "$tmp"; then echo "nothing saved: nothing changed"; exit 0; fi
fi
grep -qi 'keybase\.io' "$tmp" ||
    { echo "that does not look like a Keybase proof (it never mentions keybase.io)"; exit 1; }
grep -qiF -- "$domain" "$tmp" || echo "warning: the proof does not mention $domain"
install -d -m 755 "$dir"
install -m 644 "$tmp" "$dir/$domain.txt"
command -v restorecon >/dev/null && restorecon -R "$dir" 2>/dev/null || true
echo "published: https://$domain/.well-known/keybase.txt (and /keybase.txt)"
echo "now press the verify button on keybase.io"
