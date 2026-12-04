# /etc/nginx/gitreflector-common.inc
# Shared by both gitreflector server blocks (included inside each server { }).

location = /robots.txt {
    default_type text/plain;
    return 200 "User-agent: *\nDisallow: /\n";
}

location ^~ /cgit-static/ {
    alias @CGIT_STATIC@/;
    expires 7d;
}

# Tree view at /tree/
include /etc/nginx/gitreflector-tree.inc;

# Torrent files, latest.torrent, latest.magnet, feed.xml
location ^~ /torrents/ {
    alias @TORRENT_ROOT@/;
    autoindex on;
    types { application/x-bittorrent torrent; application/rss+xml xml; text/plain magnet; }
}

# Snapshot payloads, also the HTTP web seed for the torrents
location ^~ /snapshots/ {
    include /etc/nginx/gitreflector-download.inc;
    alias @SNAPSHOT_ROOT@/;
    autoindex on;
    sendfile on;
    tcp_nopush on;
}

# Smart-HTTP clones:  git clone https://<host>/git/<owner>/<repo>.git
location ~ ^/git(/.+\.git/(?:HEAD|info/refs|objects/.+|git-upload-pack))$ {
    include fastcgi_params;
    fastcgi_param SCRIPT_FILENAME @GIT_HTTP_BACKEND@;
    fastcgi_param GIT_PROJECT_ROOT @MIRROR_ROOT@;
    fastcgi_param GIT_HTTP_EXPORT_ALL "";
    fastcgi_param PATH_INFO $1;
    fastcgi_param GIT_CONFIG_GLOBAL /etc/gitreflector/www-gitconfig;
    fastcgi_buffering off;
    client_max_body_size 0;
    fastcgi_read_timeout 600s;
    fastcgi_pass @FCGI@;
}

# Pushes are never allowed
location ~ /git-receive-pack$ { return 403; }
