# /etc/nginx/gitreflector-security.inc
# Included near the top of every git-reflector server block. Hides nginx's version, and
# sends headers that keep browsers safe on pages that don't set their own:
#   nosniff          a file is only ever shown as the type nginx says it is
#   X-Frame-Options  other sites can't show these pages in a frame (clickjacking)
#   Referrer-Policy  links to other sites carry only this site's name, not the page
#   HSTS             with SCHEME=https, browsers come back over HTTPS only (HSTS_MAX_AGE)
# A location with add_header lines of its own gets none of these (that's how nginx
# works), so those locations (gitreflector-tree.inc, gitreflector-download.inc) set
# their own and include gitreflector-hsts.inc themselves.
server_tokens off;
add_header X-Content-Type-Options nosniff always;
add_header X-Frame-Options SAMEORIGIN always;
add_header Referrer-Policy strict-origin-when-cross-origin always;
include /etc/nginx/gitreflector-hsts.inc;
