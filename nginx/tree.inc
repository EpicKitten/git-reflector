# /etc/nginx/gitreflector-tree.inc
# The tree view (/tree/), built hourly by gitreflector-tree, the GitHub archive
# (/archive/, saved by gitreflector-github) and the warrant canary.
# Included in each gitreflector server block, next to the /torrents/ location.

location = /tree { return 301 /tree/; }

# Pages: /tree/, /tree/graph/, /tree/timeline/, /tree/contributors/
location /tree/ {
    alias @TREE_ROOT@/;
    index index.html;
    charset utf-8;
    add_header Content-Security-Policy "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'" always;
    add_header X-Content-Type-Options nosniff always;
    add_header Referrer-Policy no-referrer always;
}

# Data changes with every hourly build.
location ^~ /tree/data/ {
    alias @TREE_ROOT@/data/;
    expires 10m;
    gzip on;
    gzip_types application/json;
    gzip_min_length 1024;
    add_header X-Content-Type-Options nosniff always;
}

# Scripts and styles are linked with ?v=<hash>, so they can be cached for long.
location ~ ^/tree/([a-z]+\.(?:js|css))$ {
    alias @TREE_ROOT@/$1;
    expires 30d;
    gzip on;
    gzip_types application/javascript text/css;
    add_header Content-Security-Policy "default-src 'none'" always;
    add_header X-Content-Type-Options nosniff always;
}

# GitHub archive: the archive page, its JSON files and a plain listing of every folder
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
    add_header Referrer-Policy no-referrer always;
}
# Release files are whatever upstream uploaded: always downloads, never pages
location ~ ^/archive/([^/]+/[^/]+/releases/.*)$ {
    alias @ARCHIVE_ROOT@/$1;
    autoindex on;
    include /etc/nginx/gitreflector-download.inc;
}

# Warrant canary: signed on the operator's own computer with tools/sign-canary.sh and
# uploaded next to the homepage. Never cached, so a lapsed canary shows at once.
location = /canary.txt {
    root /srv/www/home;
    default_type text/plain;
    charset utf-8;
    add_header Cache-Control "no-cache" always;
    add_header X-Content-Type-Options nosniff always;
}
location = /canary-key.asc {
    root /srv/www/home;
    default_type text/plain;
    charset utf-8;
    add_header X-Content-Type-Options nosniff always;
}
