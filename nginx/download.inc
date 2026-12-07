# /etc/nginx/gitreflector-download.inc
# Files that come from upstream (release files, snapshot payloads) are served as
# downloads, never as pages: an uploaded .html or .svg must not run on this site.
# Included inside a location block.
types { }
default_type application/octet-stream;
add_header X-Content-Type-Options nosniff always;
include /etc/nginx/gitreflector-hsts.inc;
add_header Content-Security-Policy "sandbox; default-src 'none'" always;
