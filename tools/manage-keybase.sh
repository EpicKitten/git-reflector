#!/usr/bin/env bash
# Publish, change or delete the Keybase proof of one of this server's domains (run on
# the server):
#
#   sudo tools/manage-keybase.sh example.com                 # paste it in an editor, save and quit
#   sudo tools/manage-keybase.sh example.com keybase.txt     # or give the file Keybase gave you
#   sudo tools/manage-keybase.sh example.com -               # or read it from a pipe
#   sudo tools/manage-keybase.sh --overwrite example.com     # replace the proof there is (-o)
#   sudo tools/manage-keybase.sh --delete example.com        # take it down again (-d, -r)
#
# Each domain (and git.<domain>) has its own proof, served at
# https://<domain>/.well-known/keybase.txt and https://<domain>/keybase.txt.
# If the domain has a proof already, this asks whether to edit, overwrite or delete it.
# The editor is $SUDO_EDITOR, $VISUAL or $EDITOR, else the first one found. Quitting
# without saving changes nothing.
set -euo pipefail
dir=${KEYBASE_DIR:-/srv/www/home/keybase}
usage() { echo "usage: tools/manage-keybase.sh [--overwrite | --delete] <domain> [<proof file> | -]"; }
action=
case "${1:-}" in
    -o|--overwrite) action=overwrite; shift ;;
    -d|--delete|-r) action=delete; shift ;;
    -h|--help) usage; exit 0 ;;
esac
[ "$(id -u)" -eq 0 ] || { echo "run as root"; exit 1; }
domain=$(printf '%s' "${1:-}" | tr 'A-Z' 'a-z')
[[ "$domain" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]] && [ $# -le 2 ] ||
    { usage; exit 1; }
src=${2:-}
[ "$action" != delete ] || [ -z "$src" ] || { usage; exit 1; }
proof=$dir/$domain.txt

if [ -f "$proof" ] && [ -z "$action" ]; then
    [ -t 0 ] && [ -t 1 ] ||
        { echo "$domain has a Keybase proof already: use --overwrite to replace it"; exit 1; }
    echo "$domain has a Keybase proof already."
    if [ -z "$src" ]; then ask="[e]dit, [o]verwrite, [d]elete or [q]uit? "
    else ask="[o]verwrite, [d]elete or [q]uit? "; fi
    read -r -p "$ask" answer || answer=
    case "$answer" in
        [eE]|edit) [ -z "$src" ] || { echo "nothing changed"; exit 0; }; action=edit ;;
        [oO]|overwrite) action=overwrite ;;
        [dD]|delete) action=delete ;;
        *) echo "nothing changed"; exit 0 ;;
    esac
fi

if [ "$action" = delete ]; then
    [ -f "$proof" ] || { echo "$domain has no Keybase proof"; exit 0; }
    rm -f "$proof"; echo "deleted the Keybase proof for $domain"; exit 0
fi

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
    # Editing starts with the proof there is; a new one, or overwriting, with an empty file.
    old=$work/before
    if [ "$action" = edit ]; then cat "$proof" > "$old"; else : > "$old"; fi
    cat "$old" > "$tmp"
    # Not quoted: the setting may have options, like "code --wait".
    $editor "$tmp" || { echo "the editor failed ($editor): nothing changed"; exit 1; }
    if cmp -s "$old" "$tmp"; then echo "nothing saved: nothing changed"; exit 0; fi
fi
grep -qi 'keybase\.io' "$tmp" ||
    { echo "that does not look like a Keybase proof (it never mentions keybase.io)"; exit 1; }
grep -qiF -- "$domain" "$tmp" || echo "warning: the proof does not mention $domain"
install -d -m 755 "$dir"
install -m 644 "$tmp" "$proof"
command -v restorecon >/dev/null && restorecon -R "$dir" 2>/dev/null || true
echo "published: https://$domain/.well-known/keybase.txt (and /keybase.txt)"
echo "now press the verify button on keybase.io"
