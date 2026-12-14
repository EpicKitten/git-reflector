#!/usr/bin/env bash
# Prints /etc/nginx/gitreflector-crawlers.inc, which gitreflector-security.inc includes
# in every git-reflector server block:
#   tools/crawlers-inc.sh BLOCK_CRAWLERS BLOCK_AI_CRAWLERS     (each 1 or 0)
# tools/install-security.sh writes it on a server, docker/entrypoint.sh in the image.
#
# BLOCK_AI_CRAWLERS=1 turns away the crawlers that gather pages for AI companies.
# BLOCK_CRAWLERS=1 turns away those and every other crawler listed here: search engines,
# SEO tools and web archives. Both are off by default. A crawler is known by the name in
# its User-Agent; one that hides it isn't caught. Fetches that a person asks for (a
# chat assistant opening a link, a link preview) aren't crawling and aren't listed.
# A blocked crawler gets 403 for every page except /robots.txt, which already asks
# every crawler to stay out: one that reads it learns why.
# The lists are also written into the file as comments, for gitreflector-doctor.
set -euo pipefail

# Crawlers that gather pages for AI models and AI search. Names are matched anywhere in
# the User-Agent, ignoring case; they are regular expressions (dots escaped).
AI=(
    GPTBot OAI-SearchBot ClaudeBot Claude-SearchBot anthropic-ai CCBot
    meta-externalagent FacebookBot Bytespider TikTokSpider Amazonbot
    PerplexityBot cohere-ai cohere-training-data-crawler GoogleOther
    Google-CloudVertexBot DuckAssistBot Diffbot ImagesiftBot Omgili Timpibot
    YouBot AI2Bot PanguBot "Kangaroo Bot" Brightbot img2dataset ChatGLM-Spider
    iaskspider webzio-extended FriendlyCrawler QualifiedBot
    "Sidetrade indexer bot" SemrushBot-OCOB
)
# Every other crawler: search engines, SEO tools, web archives
OTHER=(
    Googlebot Storebot-Google Google-InspectionTool AdsBot-Google
    Mediapartners-Google bingbot BingPreview msnbot adidxbot Applebot
    YandexBot YandexImages YandexMobileBot Baiduspider DuckDuckBot Sogou
    360Spider SeznamBot Qwantbot MojeekBot Exabot coccocbot Yeti/ NaverBot
    PetalBot AhrefsBot SemrushBot MJ12bot DotBot DataForSeoBot BLEXBot
    serpstatbot Barkrowler SeekportBot ZoominfoBot MegaIndex rogerbot
    "Screaming Frog" Scrapy archive\\.org_bot ia_archiver heritrix
)

usage() { echo "usage: $0 BLOCK_CRAWLERS BLOCK_AI_CRAWLERS (each 1 or 0)" >&2; exit 2; }
[ $# -eq 2 ] || usage
on() { case "${1,,}" in 1|on|yes|true|enable|enabled) return 0 ;; *) return 1 ;; esac; }
join() { local IFS='|'; echo "$*"; }
ai=$(join "${AI[@]}") other=$(join "${OTHER[@]}")
all=0 aionly=0
on "$1" && all=1
on "$2" && aionly=1

echo "# /etc/nginx/gitreflector-crawlers.inc (written by tools/crawlers-inc.sh from"
echo "# BLOCK_CRAWLERS=$1 and BLOCK_AI_CRAWLERS=$2 in config.env; every update writes it again)."
echo "# Included by gitreflector-security.inc. Blocked crawlers get 403, except for /robots.txt."
echo "# ai: $ai"
echo "# other: $other"
if [ $all = 1 ]; then
    pattern="$ai|$other"
elif [ $aionly = 1 ]; then
    pattern=$ai
else
    echo "# No crawlers blocked."
    exit 0
fi
cat <<EOF
set \$gitreflector_crawler 0;
if (\$http_user_agent ~* "($pattern)") { set \$gitreflector_crawler 1; }
if (\$uri = /robots.txt) { set \$gitreflector_crawler 0; }
if (\$gitreflector_crawler) { return 403; }
EOF
