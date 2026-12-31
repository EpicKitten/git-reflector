# /etc/nginx/gitreflector-security.inc
# Included near the top of every git-reflector server block. Hides nginx's version, and
# sends headers that keep browsers safe on pages that don't set their own:
#   nosniff          a file is only ever shown as the type nginx says it is
#   X-Frame-Options  other sites can't show these pages in a frame (clickjacking)
#   Referrer-Policy  links to other sites carry only this site's name, not the page
#   HSTS             only when HSTS_MAX_AGE is set (off by default), with SCHEME=https
#   CSP              scripts, styles, images and forms only from this site, so nothing in a
#                    mirrored repo can run as a script on cgit's pages. cgit, its filters
#                    and the header file use inline styles, so those stay allowed; cgit's
#                    inline scripts (menus that apply themselves) are done by tree/cgit.js. A
#                    logo= or header in /etc/cgitrc that loads from another site won't show.
#   crawlers         turned away with 403 when BLOCK_CRAWLERS or BLOCK_AI_CRAWLERS is set
#                    (both off by default), in gitreflector-crawlers.inc
# A location with add_header lines of its own gets none of these (that's how nginx
# works), so those locations (gitreflector-tree.inc, gitreflector-download.inc) set
# their own and include gitreflector-hsts.inc themselves.
server_tokens off;
add_header X-Content-Type-Options nosniff always;
add_header X-Frame-Options SAMEORIGIN always;
add_header Referrer-Policy strict-origin-when-cross-origin always;
add_header Content-Security-Policy "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'self'" always;
include /etc/nginx/gitreflector-hsts.inc;
include /etc/nginx/gitreflector-crawlers.inc;
# How many clones one visitor can run at once. Written by tools/install-security.sh; the *
# lets nginx start when it isn't there.
include /etc/nginx/gitreflector-clones*.inc;
