# /etc/nginx/gitreflector-tree.inc
# The tree view (/tree/), built hourly by gitreflector-tree, the stats page (/stats/), the repo archive
# (/archive/, saved by gitreflector-github), /.well-known/ and the warrant canary in it,
# and the public repo list (/repos.txt), the pages it comes from (/repo_sources.txt), blocklist (/blocklist.txt) and list of trimmed
# repos (/moved.txt).
# Included in each gitreflector server block, next to the /torrents/ location.

location = /tree { return 301 /tree/; }

# Repos retired by gitreflector-admin trim: their cgit and clone addresses go to the copy
# kept. Written by that command; the * lets nginx start when there is none yet.
include /etc/nginx/gitreflector-moved*.inc;

# Pages: /tree/ (list), /tree/graph/ (full tree)
location /tree/ {
    alias @TREE_ROOT@/;
    index index.html;
    charset utf-8;
    add_header Content-Security-Policy "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'" always;
    add_header X-Content-Type-Options nosniff always;
    include /etc/nginx/gitreflector-hsts.inc;
    add_header Referrer-Policy no-referrer always;
}

# Timeline and contributors: sites of their own, built with the tree view and
# reading its data (/tree/data/)
location = /timeline { return 301 /timeline/$is_args$args; }
location = /contributors { return 301 /contributors/$is_args$args; }
location ^~ /timeline/ {
    alias @TREE_ROOT@/timeline/;
    index index.html;
    charset utf-8;
    gzip on;
    gzip_types application/javascript text/css;
    add_header Content-Security-Policy "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'" always;
    add_header X-Content-Type-Options nosniff always;
    include /etc/nginx/gitreflector-hsts.inc;
    add_header Referrer-Policy no-referrer always;
}
location ^~ /contributors/ {
    alias @TREE_ROOT@/contributors/;
    index index.html;
    charset utf-8;
    gzip on;
    gzip_types application/javascript text/css;
    add_header Content-Security-Policy "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'" always;
    add_header X-Content-Type-Options nosniff always;
    include /etc/nginx/gitreflector-hsts.inc;
    add_header Referrer-Policy no-referrer always;
}
# Stats page: its page and the data.json gitreflector-stats writes after each sync.
# Never cached for long, so a new sync's numbers and an updated page show at once.
location = /stats { return 301 /stats/; }
location ^~ /stats/ {
    alias @TREE_ROOT@/stats/;
    index index.html;
    charset utf-8;
    types { text/html html; application/javascript js; text/css css; application/json json; }
    default_type application/octet-stream;
    gzip on;
    gzip_types application/json application/javascript text/css;
    add_header Cache-Control "no-cache" always;
    add_header Content-Security-Policy "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'" always;
    add_header X-Content-Type-Options nosniff always;
    include /etc/nginx/gitreflector-hsts.inc;
    add_header Referrer-Policy no-referrer always;
}
# Their old addresses inside the tree view (links shared before they moved)
location = /tree/timeline { return 301 /timeline/$is_args$args; }
location = /tree/timeline/ { return 301 /timeline/$is_args$args; }
location = /tree/contributors { return 301 /contributors/$is_args$args; }
location = /tree/contributors/ { return 301 /contributors/$is_args$args; }

# Data changes with every hourly build.
location ^~ /tree/data/ {
    alias @TREE_ROOT@/data/;
    expires 10m;
    gzip on;
    gzip_types application/json;
    gzip_min_length 1024;
    add_header X-Content-Type-Options nosniff always;
    include /etc/nginx/gitreflector-hsts.inc;
}

# Scripts and styles are linked with ?v=<hash>, so they can be cached for long.
location ~ ^/tree/([a-z]+\.(?:js|css))$ {
    alias @TREE_ROOT@/$1;
    expires 30d;
    gzip on;
    gzip_types application/javascript text/css;
    add_header Content-Security-Policy "default-src 'none'" always;
    add_header X-Content-Type-Options nosniff always;
    include /etc/nginx/gitreflector-hsts.inc;
}

# Repo archive: the archive page, its JSON files and a plain listing of every folder
location = /archive { return 301 /archive/; }
location /archive/ {
    alias @ARCHIVE_ROOT@/;
    index index.html;
    autoindex on;
    charset utf-8;
    types { text/html html; application/javascript js; application/json json; }
    default_type application/octet-stream;
    gzip on;
    gzip_types application/json;
    add_header Cache-Control "no-cache" always;
    add_header Content-Security-Policy "default-src 'none'; script-src 'self'; style-src 'unsafe-inline'; connect-src 'self'; img-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'" always;
    add_header X-Content-Type-Options nosniff always;
    include /etc/nginx/gitreflector-hsts.inc;
    add_header Referrer-Policy no-referrer always;
}
# Release files are whatever upstream uploaded: always downloads, never pages
location ~ ^/archive/([^/]+/[^/]+/releases/.*)$ {
    alias @ARCHIVE_ROOT@/$1;
    autoindex on;
    include /etc/nginx/gitreflector-download.inc;
}

# /.well-known/ (RFC 8615) on every host: a file in /srv/www/home/.well-known/ is
# served, and cgit never answers for it. A path with no file behind it goes where the
# rest of the site sends it, as before: @gitreflector_rest, which every server block
# that includes this file has (tools/nginx-well-known.py adds it): a copy of its
# "location /", i.e. cgit or the redirect to it. No folder listings.
location ^~ /.well-known/ {
    root /srv/www/home;
    try_files $uri @gitreflector_rest;
    charset utf-8;
    add_header Content-Security-Policy "sandbox; default-src 'none'" always;
    add_header X-Content-Type-Options nosniff always;
    include /etc/nginx/gitreflector-hsts.inc;
    add_header Referrer-Policy no-referrer always;
}
# Warrant canary: signed on the operator's own computer with tools/sign-canary.sh and
# uploaded to /srv/www/home/.well-known/. Never cached, so a lapsed canary shows at once.
location = /.well-known/canary.txt {
    root /srv/www/home;
    try_files $uri @gitreflector_rest;
    types { }
    default_type text/plain;
    charset utf-8;
    add_header Cache-Control "no-cache" always;
    add_header X-Content-Type-Options nosniff always;
    include /etc/nginx/gitreflector-hsts.inc;
}
location = /.well-known/canary-key.asc {
    root /srv/www/home;
    try_files $uri @gitreflector_rest;
    types { }
    default_type text/plain;
    charset utf-8;
    add_header X-Content-Type-Options nosniff always;
    include /etc/nginx/gitreflector-hsts.inc;
}
# Keybase proofs, one per domain: /srv/www/home/keybase/<host>.txt (git.<domain> can have
# its own), else one shared /srv/www/home/.well-known/keybase.txt. Keybase reads either
# address. No file: on to cgit, like any other missing path.
location = /.well-known/keybase.txt {
    root /srv/www/home;
    try_files /keybase/$host.txt /.well-known/keybase.txt @gitreflector_rest;
    types { }
    default_type text/plain;
    charset utf-8;
    add_header Cache-Control "no-cache" always;
    add_header X-Content-Type-Options nosniff always;
    include /etc/nginx/gitreflector-hsts.inc;
}
location = /keybase.txt {
    root /srv/www/home;
    try_files /keybase/$host.txt /.well-known/keybase.txt @gitreflector_rest;
    types { }
    default_type text/plain;
    charset utf-8;
    add_header Cache-Control "no-cache" always;
    add_header X-Content-Type-Options nosniff always;
    include /etc/nginx/gitreflector-hsts.inc;
}
# Every repo this mirror follows: the addresses in REPO_LIST (/etc/gitreflector/repos.txt),
# written by gitreflector-admin every hour. Plain text, never cached.
location = /repos.txt {
    root /srv/www/home;
    try_files $uri @gitreflector_rest;
    types { }
    default_type text/plain;
    charset utf-8;
    add_header Cache-Control "no-cache" always;
    add_header X-Content-Type-Options nosniff always;
    include /etc/nginx/gitreflector-hsts.inc;
}
# The pages repos come from (REPO_SOURCES, and pages repos were added from by hand),
# written with /repos.txt. Plain text, never cached.
location = /repo_sources.txt {
    root /srv/www/home;
    try_files $uri @gitreflector_rest;
    types { }
    default_type text/plain;
    charset utf-8;
    add_header Cache-Control "no-cache" always;
    add_header X-Content-Type-Options nosniff always;
    include /etc/nginx/gitreflector-hsts.inc;
}
# What this mirror refuses to mirror, and why: a copy of /etc/gitreflector/blocklist.txt
# that gitreflector-admin block writes after every change. Plain text, never cached.
location = /blocklist.txt {
    root /srv/www/home;
    try_files $uri @gitreflector_rest;
    types { }
    default_type text/plain;
    charset utf-8;
    add_header Cache-Control "no-cache" always;
    add_header X-Content-Type-Options nosniff always;
    include /etc/nginx/gitreflector-hsts.inc;
}
# Repos folded into another copy by gitreflector-admin trim: a copy of the entries of
# /etc/gitreflector/moved.txt, written whenever the redirects are. Plain text, never cached.
location = /moved.txt {
    root /srv/www/home;
    try_files $uri @gitreflector_rest;
    types { }
    default_type text/plain;
    charset utf-8;
    add_header Cache-Control "no-cache" always;
    add_header X-Content-Type-Options nosniff always;
    include /etc/nginx/gitreflector-hsts.inc;
}
# Where the canary was before
location = /canary.txt { return 301 /.well-known/canary.txt; }
location = /canary-key.asc { return 301 /.well-known/canary-key.asc; }
