#!/usr/bin/env bash
# Write the homepage with this site's address in it, so the title, heading, links and
# clone commands are the same wherever the page is shown: a copy kept by archive.org
# (served from its own address) still names this site.
#
#   tools/render-homepage.sh single <scheme> <dir> <domain>
#       web/index.html -> <dir>/index.html
#   tools/render-homepage.sh multi <scheme> <dir> <domain>...
#       web/index-multi.html -> <dir>/index-<domain>.html for each domain, plus
#       <dir>/index.html (the first) for other names. Each page links to every domain.
#       nginx serves each domain its own: try_files /index-$host.html /index.html
#
# Called by the setup scripts, split-domains.sh and install-tree.sh (update.sh).
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:-} scheme=${2:-} dir=${3:-}
[ -n "$scheme" ] && [ -d "$dir" ] || { echo "usage: $0 single|multi <scheme> <dir> <domain>..."; exit 1; }
shift 3
[[ "$scheme" =~ ^https?$ ]] || { echo "ERROR: scheme must be http or https, not $scheme"; exit 1; }

links=""   # several domains: a link to each, for the list at the top of the page
render() {   # render <template> <domain> <out>
    local tmp; tmp="$(dirname "$3")/.$(basename "$3").tmp"
    # Domains are letters, digits, dots and dashes: safe in these sed expressions
    [[ "$2" =~ ^[A-Za-z0-9.-]+$ ]] || { echo "ERROR: not a domain name: $2"; exit 1; }
    sed -e "s|@SITES@|$links|" -e "s|@DOMAIN@|$2|g" -e "s|@SCHEME@|$scheme|g" \
        -e "s|<a href=\"$scheme://$2/\">|<a href=\"$scheme://$2/\" aria-current=\"page\">|" "$1" > "$tmp"
    chmod 644 "$tmp"
    mv "$tmp" "$3"
}

case $mode in
    single)
        [ $# -eq 1 ] || { echo "single needs one domain"; exit 1; }
        render web/index.html "$1" "$dir/index.html"
        echo "    homepage for $1 -> $dir/index.html"
        ;;
    multi)
        sites=("$@")
        [ ${#sites[@]} -gt 0 ] || { echo "ERROR: give the domains, the main one first"; exit 1; }
        for d in "${sites[@]}"; do
            [[ "$d" =~ ^[A-Za-z0-9.-]+$ ]] || { echo "ERROR: not a domain name: $d"; exit 1; }
            links+="<a href=\"$scheme://$d/\">$d</a> "
        done
        links=${links% }
        for d in "${sites[@]}"; do
            render web/index-multi.html "$d" "$dir/index-$d.html"
            echo "    homepage for $d -> $dir/index-$d.html"
        done
        render web/index-multi.html "${sites[0]}" "$dir/index.html"
        ;;
    *) echo "usage: $0 single|multi <scheme> <dir> <domain>..."; exit 1 ;;
esac
