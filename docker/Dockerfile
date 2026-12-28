# git-reflector in one container: nginx, cgit and git-http-backend (through fcgiwrap),
# the hourly jobs and, if turned on, transmission seeding.
#
#   docker build -f docker/Dockerfile -t gitreflector .      (from the repo's top folder)
#
# Everything runs as the gitreflector user; the container needs no capabilities.
# Run it with a read-only root filesystem: the only places it writes are the three
# volumes below, and /run and /tmp (tmpfs). See docker/docker-compose.yml and README.md.

# Debian 13 (trixie) slim, pinned to one build. To move to a newer one, change both the
# tag and the digest (docker pull debian:trixie-slim; docker image inspect).
FROM debian:trixie-20261123-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0

# The user's number. Files in a bind-mounted folder must belong to it.
ARG GITREFLECTOR_UID=10001

RUN set -eux; \
    groupadd --system --gid "$GITREFLECTOR_UID" gitreflector; \
    useradd --system --uid "$GITREFLECTOR_UID" --gid gitreflector \
        --home-dir /var/lib/gitreflector --no-create-home --shell /usr/sbin/nologin gitreflector; \
    apt-get update -q; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
        ca-certificates curl git nginx fcgiwrap cgit mktorrent python3 python3-pygments python3-markdown tini \
        transmission-daemon transmission-cli; \
    rm -rf /var/lib/apt/lists/*; \
    rm -f /etc/nginx/sites-enabled/default

COPY . /opt/gitreflector

RUN set -eux; \
    cd /opt/gitreflector; \
    find . -name __pycache__ -prune -exec rm -rf {} +; \
    chmod -R a+rX,go-w .; \
    install -m 755 bin/gitreflector-sync bin/gitreflector-github bin/gitreflector-torrent \
        bin/gitreflector-tree bin/gitreflector-stats bin/gitreflector-publish bin/gitreflector-doctor bin/gitreflector-add bin/gitreflector-admin bin/gitreflector-links /usr/local/bin/; \
    install -d /usr/local/share/gitreflector/tree /usr/local/share/gitreflector/timeline /usr/local/share/gitreflector/contributors /usr/local/lib/gitreflector; \
    install -m 644 tree/* /usr/local/share/gitreflector/tree/; \
    install -m 644 timeline/* /usr/local/share/gitreflector/timeline/; \
    install -m 644 contributors/* /usr/local/share/gitreflector/contributors/; \
    install -m 644 tools/progress.sh tools/gitreflector_progress.py tools/gitreflector_issues.py /usr/local/lib/gitreflector/; \
    install -m 755 docker/entrypoint.sh /usr/local/lib/gitreflector/entrypoint; \
    install -m 755 docker/healthcheck.sh /usr/local/lib/gitreflector/healthcheck; \
    install -m 755 cgit/gitreflector-highlight cgit/gitreflector-about cgit/gitreflector-commit /usr/local/lib/gitreflector/; \
    install -m 755 docker/gitreflector-run /usr/local/bin/gitreflector-run; \
    install -m 755 docker/systemctl /usr/local/bin/systemctl; \
    install -m 644 docker/nginx.conf /etc/nginx/nginx.conf; \
    install -m 644 nginx/download.inc /etc/nginx/gitreflector-download.inc; \
    install -m 644 nginx/security.inc /etc/nginx/gitreflector-security.inc; \
    install -m 644 nginx/home.inc /etc/nginx/gitreflector-home.inc; \
    # Files filled in from config.env at every start live in /run/gitreflector (tmpfs);
    # these links keep them where the scripts and the doctor look for them.
    ln -sf /run/gitreflector/cgitrc /etc/cgitrc; \
    ln -sf /run/gitreflector/nginx/gitreflector-tree.inc /etc/nginx/gitreflector-tree.inc; \
    ln -sf /run/gitreflector/nginx/gitreflector-hsts.inc /etc/nginx/gitreflector-hsts.inc; \
    ln -sf /run/gitreflector/nginx/gitreflector-crawlers.inc /etc/nginx/gitreflector-crawlers.inc; \
    ln -sf /run/gitreflector/nginx/site.conf /etc/nginx/sites-available/gitreflector; \
    ln -sf /etc/nginx/sites-available/gitreflector /etc/nginx/sites-enabled/gitreflector; \
    # nginx opens its built-in log path before it reads the config
    ln -sf /dev/stderr /var/log/nginx/error.log; \
    ln -sf /dev/stdout /var/log/nginx/access.log; \
    # The volumes. A new named volume starts as a copy of these, owner included.
    install -d -o gitreflector -g gitreflector -m 2775 /etc/gitreflector /var/lib/gitreflector \
        /srv /srv/git /srv/git/mirrors /srv/snapshots /srv/www /srv/www/home /srv/www/torrents \
        /srv/www/tree /srv/archive

ENV PYTHONDONTWRITEBYTECODE=1 \
    GITREFLECTOR_NGINX_MOVED=/var/lib/gitreflector/nginx/gitreflector-moved.inc

VOLUME ["/etc/gitreflector", "/srv", "/var/lib/gitreflector"]
USER gitreflector
# 80: the site. 51413: transmission's peer port, only with SEED_WITH_TRANSMISSION=1.
EXPOSE 80 51413 51413/udp
HEALTHCHECK --interval=1m --timeout=20s --start-period=2m --retries=3 \
    CMD ["/usr/local/lib/gitreflector/healthcheck"]
# tini -g passes signals to the whole process group, so a running sync stops too
ENTRYPOINT ["/usr/bin/tini", "-g", "--", "/usr/local/lib/gitreflector/entrypoint"]
