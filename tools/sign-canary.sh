#!/usr/bin/env bash
# Sign the warrant canary. Run it on YOUR OWN computer, never on the server: the
# canary only means something while the signing key is out of the server's reach.
#
#   tools/sign-canary.sh example.com              # sign with your default gpg key
#   tools/sign-canary.sh -k KEYID -d 31 example.com
#   tools/sign-canary.sh example.com example.org  # several domains: one canary names
#                                                 # them all and is served on each
#
#   -k KEY       gpg key to sign with (default: gpg's default key)
#   -d DAYS      days until the next update is due (default 31)
#   -s FILE      statement to sign (default: canary-statement.txt in the repo)
#   -o DIR       where to write canary.txt and canary-key.asc (default: ./canary)
#   --no-block   leave out the latest Bitcoin block hash. The hash proves the file
#                was not signed in advance; fetching it contacts mempool.space.
#
# Works in Git Bash on Windows (it ships gpg), on Linux and on macOS. No key yet?
#   gpg --quick-generate-key "example.com canary" ed25519 sign 3y
# Then upload the two files it writes; it prints the commands.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
key="" days=31 statement="$here/canary-statement.txt" out=canary block=1 sites=()
while [ $# -gt 0 ]; do
    case $1 in
        -k) key=$2; shift 2 ;;
        -d) days=$2; shift 2 ;;
        -s) statement=$2; shift 2 ;;
        -o) out=$2; shift 2 ;;
        --no-block) block=0; shift ;;
        -h|--help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
        -*) echo "unknown option $1 (see --help)"; exit 1 ;;
        *) sites+=("$1"); shift ;;
    esac
done
[ ${#sites[@]} -gt 0 ] || { echo "usage: tools/sign-canary.sh [options] <site name>...   (see --help)"; exit 1; }
site=${sites[0]}
names=$(printf '%s, ' "${sites[@]}"); names=${names%, }
[[ "$days" =~ ^[0-9]+$ ]] && [ "$days" -ge 1 ] || { echo "-d needs a number of days"; exit 1; }
[ -f "$statement" ] || { echo "no statement at $statement"; exit 1; }
command -v gpg >/dev/null || { echo "gpg is not installed"; exit 1; }

# The key: its full fingerprint goes into the text, so a swapped key is easy to spot
fpr=$(gpg --batch --with-colons --list-secret-keys ${key:+"$key"} 2>/dev/null | awk -F: '/^fpr/ { print $10; exit }')
[ -n "$fpr" ] || { echo "no secret gpg key${key:+ matching $key}; create one with:"
                   echo "  gpg --quick-generate-key \"$site canary\" ed25519 sign 3y"; exit 1; }

today=$(date -u +%Y-%m-%d)
next=$(date -u -d "+$days days" +%Y-%m-%d 2>/dev/null || date -u -v+"${days}"d +%Y-%m-%d)

proof=""
if [ "$block" = 1 ]; then
    # shellcheck source=tools/progress.sh
    . "$(dirname "$0")/progress.sh"
    progress_start "Fetching the latest Bitcoin block"
    for api in https://mempool.space/api https://blockstream.info/api; do
        hash=$(curl -fsS --max-time 15 "$api/blocks/tip/hash" 2>/dev/null) || continue
        height=$(curl -fsS --max-time 15 "$api/blocks/tip/height" 2>/dev/null) || continue
        [[ "$hash" =~ ^[0-9a-f]{64}$ && "$height" =~ ^[0-9]+$ ]] || continue
        proof="Latest Bitcoin block at signing: $height $hash"
        break
    done
    progress_stop   # gpg may ask for a passphrase
    [ -n "$proof" ] || { echo "could not fetch the latest Bitcoin block (use --no-block to sign without it)"; exit 1; }
fi

mkdir -p "$out"
{
    echo "Warrant canary for $names"
    echo
    echo "Signed: $today"
    echo "Next update by: $next"
    echo
    tr -d '\r' < "$statement"
    echo
    [ -z "$proof" ] || echo "$proof"
    echo "Signing key: $fpr"
} | gpg --batch --yes --clearsign --digest-algo SHA512 --local-user "$fpr" --output "$out/canary.txt"
gpg --batch --yes --armor --export --output "$out/canary-key.asc" "$fpr"
gpg --batch --verify "$out/canary.txt" 2>/dev/null || { echo "the signature does not verify; not publishing this"; exit 1; }

cat <<EOF
Signed $out/canary.txt (next update by $next) and exported $out/canary-key.asc.
Upload both to the site's /.well-known/ folder (with several domains, once covers
them all), e.g.:

  scp $out/canary.txt $out/canary-key.asc you@$site:/tmp/
  ssh -t you@$site 'sudo install -D -m 644 -t /srv/www/home/.well-known/ /tmp/canary.txt /tmp/canary-key.asc'

They are then at https://$site/.well-known/canary.txt and .../canary-key.asc.

Put a reminder in your calendar for before $next.
EOF
