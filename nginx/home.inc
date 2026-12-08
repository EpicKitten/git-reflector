# /etc/nginx/gitreflector-home.inc
# Included in the homepage's "location = /" in every git-reflector server block.
# The homepage is written again by every update (tools/render-homepage.sh), so it must
# never be kept: browsers and Cloudflare check back each time (a 304 when nothing
# changed). Without a Cache-Control header, Cloudflare's Browser Cache TTL and browsers'
# own guesses could keep an old page for hours, on one domain and not another.
# A location with add_header lines of its own gets none of the server's, so the
# security headers (gitreflector-security.inc) are repeated here.
# no-transform: Cloudflare must send the page as it is. Its Rocket Loader rewrites the
# page's script so that its own loader runs it, and the page's Content-Security-Policy
# (rightly) blocks that loader: the sync panel and everything else the script does
# would never show. The script tag has data-cfasync="false" for the same reason.
add_header Cache-Control "no-cache, no-transform" always;
add_header X-Content-Type-Options nosniff always;
add_header X-Frame-Options SAMEORIGIN always;
add_header Referrer-Policy strict-origin-when-cross-origin always;
include /etc/nginx/gitreflector-hsts.inc;
