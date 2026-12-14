#!/usr/bin/env bash
# Installs a page's index.html and its scripts and styles into a folder, with each
# script and style linked as name?v=<hash of the file>.
# Cloudflare sends .js and .css with its own Browser Cache TTL (4 hours by default),
# whatever nginx says, so a browser could pair an updated page with an old script or
# style. A new hash is a new address, so an update reaches every visitor at once.
# Usage: tools/install-page.sh MODE DEST_DIR SRC_DIR/index.html SRC_DIR/asset...
set -euo pipefail
[ $# -ge 3 ] || { echo "usage: $0 MODE DEST_DIR INDEX_HTML [ASSET...]" >&2; exit 2; }
mode=$1 dest=$2 page=$3
shift 3
install -m "$mode" "$@" "$dest/"
html=$(cat "$page")
for f in "$@"; do
    name=$(basename "$f")
    v=$(sha1sum "$f" | cut -c1-8)
    html=${html//\"$name\"/\"$name?v=$v\"}
done
tmp="$dest/.index.html.tmp"
printf '%s\n' "$html" > "$tmp"
chmod "$mode" "$tmp"
mv -f "$tmp" "$dest/index.html"
