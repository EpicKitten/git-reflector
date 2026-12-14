#!/usr/bin/env bash
# Prints /etc/nginx/gitreflector-crawlers.inc, which gitreflector-security.inc includes
# in every git-reflector server block:
#   tools/crawlers-inc.sh BLOCK_CRAWLERS BLOCK_AI_CRAWLERS [ALLOW_ARCHIVE_CRAWLERS]   (each 1 or 0)
# tools/install-security.sh writes it on a server, docker/entrypoint.sh in the image.
#
# BLOCK_AI_CRAWLERS=1 turns away the crawlers that gather pages for AI companies.
# BLOCK_CRAWLERS=1 turns away those and every other crawler listed here: search engines,
# SEO tools and web archives. Both are off by default. ALLOW_ARCHIVE_CRAWLERS=1 lets the
# web archives' crawlers (the Internet Archive's Wayback Machine and others) in even
# then, so the site can still be saved there. A crawler is known by the name in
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
# Web archives' crawlers, let in with ALLOW_ARCHIVE_CRAWLERS=1: the Internet Archive
# (archive.org_bot, special_archiver, ia_archiver, and heritrix, the crawler it and many
# national libraries run), ArchiveTeam's ArchiveBot, Arquivo.pt and the BnF
ARCHIVE=(
    archive\\.org_bot special_archiver ia_archiver heritrix ArchiveBot
    Arquivo-web-crawler bnf\\.fr_bot
)
# Every other crawler: search engines and SEO tools
OTHER=(
    Googlebot Storebot-Google Google-InspectionTool AdsBot-Google
    Mediapartners-Google bingbot BingPreview msnbot adidxbot Applebot
    YandexBot YandexImages YandexMobileBot Baiduspider DuckDuckBot Sogou
    360Spider SeznamBot Qwantbot MojeekBot Exabot coccocbot Yeti/ NaverBot
    PetalBot AhrefsBot SemrushBot MJ12bot DotBot DataForSeoBot BLEXBot
    serpstatbot Barkrowler SeekportBot ZoominfoBot MegaIndex rogerbot
    "Screaming Frog" Scrapy
)

usage() { echo "usage: $0 BLOCK_CRAWLERS BLOCK_AI_CRAWLERS [ALLOW_ARCHIVE_CRAWLERS] (each 1 or 0)" >&2; exit 2; }
[ $# -eq 2 ] || [ $# -eq 3 ] || usage
keep=${3:-0}
on() { case "${1,,}" in 1|on|yes|true|enable|enabled) return 0 ;; *) return 1 ;; esac; }
join() { local IFS='|'; echo "$*"; }
ai=$(join "${AI[@]}") other=$(join "${OTHER[@]}") archive=$(join "${ARCHIVE[@]}")
all=0 aionly=0 archives=0
on "$1" && all=1
on "$2" && aionly=1
on "$keep" && archives=1

echo "# /etc/nginx/gitreflector-crawlers.inc (written by tools/crawlers-inc.sh from"
echo "# BLOCK_CRAWLERS=$1, BLOCK_AI_CRAWLERS=$2 and ALLOW_ARCHIVE_CRAWLERS=$keep in config.env;"
echo "# every update writes it again)."
echo "# Included by gitreflector-security.inc. Blocked crawlers get 403, except for /robots.txt."
echo "# ai: $ai"
echo "# other: $other"
echo "# archive: $archive"
if [ $all = 1 ] && [ $archives = 1 ]; then
    pattern="$ai|$other"
elif [ $all = 1 ]; then
    pattern="$ai|$other|$archive"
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
