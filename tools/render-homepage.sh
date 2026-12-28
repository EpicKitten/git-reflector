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
#   tools/render-homepage.sh again
#       the same as the install has it (one site or several, from the nginx config),
#       into /srv/www/home: what gitreflector-admin config runs after a homepage setting
#
# The title, subtitle and donation addresses come from config.env (SITE_TITLE,
# SITE_SUBTITLE, DONATIONS and DONATE_*). What is turned off gets no card and no link:
# the tree view with TREE=0, the timeline with TIMELINE=0, the contributors with
# CONTRIBUTORS=0, the stats with STATS=0, the torrent and snapshots with TORRENT=0, and the repo archive with SAVE_RELEASES, SAVE_ISSUES and
# SAVE_FORKS all 0. Called by the setup scripts, split-domains.sh,
# install-tree.sh (update.sh) and gitreflector-admin config.
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG=${GITREFLECTOR_CONFIG:-/etc/gitreflector/config.env}
if [ -f "$CONFIG" ]; then
    set +u
    # shellcheck source=/dev/null
    . "$CONFIG" >/dev/null 2>&1 || true
    set -u
fi
usage() { echo "usage: $0 single|multi <scheme> <dir> <domain>...  |  $0 again"; exit 1; }

if [ "${1:-}" = again ]; then
    [ -n "${DOMAIN:-}" ] || { echo "ERROR: no DOMAIN in $CONFIG"; exit 1; }
    MULTI_CONF=/etc/nginx/conf.d/gitreflector.conf
    if [ -f /etc/nginx/gitreflector-common.inc ] && [ -f "$MULTI_CONF" ]; then
        # Several domains: the ones named in the nginx config (not git.<domain>)
        mapfile -t sites < <(sed -n 's/^[[:space:]]*server_name[[:space:]]\+\([^;]*\);.*/\1/p' "$MULTI_CONF" |
                             tr ' ' '\n' | grep -E '^[A-Za-z0-9.-]+$' | grep -v '^git\.' | awk '!seen[$0]++')
        set -- multi "${SCHEME:-https}" /srv/www/home "${sites[@]}"
    else
        set -- single "${SCHEME:-https}" /srv/www/home "$DOMAIN"
    fi
fi
mode=${1:-} scheme=${2:-} dir=${3:-}
[ -n "$scheme" ] && [ -d "$dir" ] || usage
shift 3
[[ "$scheme" =~ ^https?$ ]] || { echo "ERROR: scheme must be http or https, not $scheme"; exit 1; }

# Text from config.env, made safe for the page (esc) and then for sed (sedrep). The
# replacements are quoted so bash 5.2 doesn't read & in them as the matched text.
esc() { local s=$1; s=${s//'&'/'&amp;'}; s=${s//'<'/'&lt;'}; s=${s//'>'/'&gt;'}; s=${s//'"'/'&quot;'}; printf '%s' "$s"; }
sedrep() { local s=$1; s=${s//'\'/'\\'}; s=${s//'&'/'\&'}; s=${s//'|'/'\|'}; printf '%s' "$s"; }

custom=()   # sed expressions for this site's own title and subtitle; before @DOMAIN@ is filled in
if [ -n "${SITE_TITLE:-}" ]; then
    t=$(sedrep "$(esc "$SITE_TITLE")")
    custom+=(-e "s|<title>@DOMAIN@</title>|<title>$t</title>|" -e "s|<h1><span class=\"host\">@DOMAIN@</span></h1>|<h1>$t</h1>|")
fi
if [ -n "${SITE_SUBTITLE:-}" ]; then
    custom+=(-e "s|<p class=\"lede\">.*</p>|<p class=\"lede\">$(sedrep "$(esc "$SITE_SUBTITLE")")</p>|")
fi

# What is between the @TREE@ and @/TREE@ lines: left out with TREE=0, and the same for the
# other parts of the site. The marker lines themselves never reach the page.
part() {   # part <name> <0 = off>
    if [ "$2" = 0 ]; then custom+=(-e "/<!-- @$1@/,/<!-- @\\/$1@/d")
    else custom+=(-e "/<!-- @\\/\\{0,1\\}$1@/d"); fi
}
archive=1
[ "${SAVE_RELEASES:-1}${SAVE_ISSUES:-1}${SAVE_FORKS:-1}" != 000 ] || archive=0
part TREE "${TREE:-1}"
part TIMELINE "${TIMELINE:-1}"
part CONTRIBUTORS "${CONTRIBUTORS:-1}"
part STATS "${STATS:-1}"
part TORRENT "${TORRENT:-1}"
part ARCHIVE "$archive"
# The page's own subtitle names the torrent too
if [ "${TORRENT:-1}" = 0 ] && [ -z "${SITE_SUBTITLE:-}" ]; then
    custom+=(-e '/<p class="lede">/s/ and also published as a torrent//')
fi

# Donations: the ten biggest coins and Monero. DONATE_<COIN> is "address" or
# "address note" (the note is shown beside it: a network, a memo or tag to include).
donate=""
if [ "${DONATIONS:-0}" = 1 ]; then
    items=""
    for c in "BTC|Bitcoin" "ETH|Ethereum" "USDT|Tether" "XRP|XRP" "BNB|BNB" "SOL|Solana" "USDC|USD Coin" \
             "DOGE|Dogecoin" "TRX|TRON" "ADA|Cardano" "XMR|Monero"; do
        sym=${c%%|*} name=${c#*|} var=DONATE_${c%%|*}
        read -r addr note <<<"${!var-}" || true
        [ -n "${addr:-}" ] || continue
        items+="<li><span class=\"coin\">$(esc "$name") <small>$sym</small></span><code>$(esc "$addr")</code>"
        [ -z "${note:-}" ] || items+="<span class=\"note\">$(esc "$note")</span>"
        items+="</li>"
    done
    [ -z "$items" ] || donate="<details class=\"donate\"><summary>Donate</summary><ul>$items</ul></details>"
fi
custom+=(-e "s|<!-- @DONATE@ -->|$(sedrep "$donate")|")

# A Content-Security-Policy for the page, in a <meta> tag after its charset: only its own
# inline script and style may run (by their SHA-256, worked out from the finished page),
# it may fetch only from this site, and nothing else loads. The page stays one file, and
# a copy kept elsewhere (archive.org) keeps the same rules.
csp() {
    python3 -I - "$1" <<'PY'
import base64, hashlib, re, sys
p = sys.argv[1]
with open(p, encoding="utf-8", newline="") as f:
    page = f.read()
def hashes(tag):
    return " ".join("'sha256-%s'" % base64.b64encode(hashlib.sha256(m.encode("utf-8")).digest()).decode()
                    for m in re.findall(r"<%s(?:\s[^>]*)?>(.*?)</%s>" % (tag, tag), page, re.S))
policy = ("default-src 'none'; script-src %s; style-src %s; connect-src 'self'; img-src 'self' data:; "
          "base-uri 'none'; form-action 'none'" % (hashes("script") or "'none'", hashes("style") or "'none'"))
meta = '<meta http-equiv="Content-Security-Policy" content="%s">' % policy
# Which page this is, so gitreflector-doctor can tell a domain that still shows an old
# copy (kept by Cloudflare or a browser) from one that shows the page written here
version = '<meta name="gitreflector-page" content="%s">' % hashlib.sha256(page.encode("utf-8")).hexdigest()[:16]
if 'http-equiv="Content-Security-Policy"' not in page:
    page = page.replace('<meta charset="utf-8">', '<meta charset="utf-8">\n' + version + '\n' + meta, 1)
with open(p, "w", encoding="utf-8", newline="\n") as f:
    f.write(page)
PY
}

links=""   # several domains: a link to each, for the list at the top of the page
render() {   # render <template> <domain> <out>
    local tmp; tmp="$(dirname "$3")/.$(basename "$3").tmp"
    # Domains are letters, digits, dots and dashes: safe in these sed expressions
    [[ "$2" =~ ^[A-Za-z0-9.-]+$ ]] || { echo "ERROR: not a domain name: $2"; exit 1; }
    sed "${custom[@]}" -e "s|@SITES@|$links|" -e "s|@DOMAIN@|$2|g" -e "s|@SCHEME@|$scheme|g" \
        -e "s|<a href=\"$scheme://$2/\">|<a href=\"$scheme://$2/\" aria-current=\"page\">|" "$1" > "$tmp"
    csp "$tmp"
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
    *) usage ;;
esac
