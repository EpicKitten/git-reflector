# git-reflector

A minimal, read-only mirror of public repositories from git hosts:

- **Hourly sync** of every repo in `repos.txt`: branches, tags, every pull request's commits, and the wiki
- **cgit** web viewer and read-only **`git clone`** over HTTPS, served by **nginx**
- **Homepage** with live stats, plus **RSS feeds** for repository updates and torrent snapshots
- **Torrent snapshot** of all repos **every 12 hours**, served by an HTTP **web seed**, that clients can **update in place**
- Repos deleted or taken down upstream are detected, kept if a copy exists, and rechecked daily
- Branches **force-pushed over or deleted** upstream keep their old version (`refs/archive/`)
- **Tree view** at `/tree/`: every project's history side by side as a list, a zoomable
  tree, a timeline and a contributors table, with forks and merges between projects
- **Repo archive** at `/archive/`: release files, issues and pull request discussions,
  repo details and forks, kept after the host loses them; when a repo disappears, its
  forks are searched for newer work (GitHub repos for now; see [Git hosts](#git-hosts))
- **Stats page** at `/stats/`: how many repos, the latest commit across every mirror, the
  repos added and removed most recently, sizes, the last sync and the busiest repos

No database. Only nginx runs all the time; everything else is an hourly systemd job:
the sync (`gitreflector.service`, about 1000 repos in minutes when few have changed),
then the repo archive, tree view, stats and torrent (`gitreflector-publish.service`),
which run beside the next sync instead of holding it up.

> **100% vibecoded.** Every line of git-reflector, its code, pages and docs, was written
> by an AI (Claude) from plain-language requests. Read it before you trust it with
> anything that matters.

The project is called git-reflector. Its commands, service, system user and paths keep
the short form `gitreflector` (`gitreflector-sync`, `gitreflector.service`,
`/etc/gitreflector/`), so existing installs carry on unchanged.

## Layout

```
setup.sh               installer for Linux: Debian, Ubuntu, Fedora, RHEL and its rebuilds,
                       openSUSE, Arch (finds the package manager and paths itself)
setup-debian.sh, setup-fedora.sh  the old installer names; both run setup.sh
config.env             settings, installed to /etc/gitreflector/config.env (and, as the list of
                       settings for gitreflector-admin config, to /usr/local/share/gitreflector/)
repos.txt              example repo list, installed to /etc/gitreflector/repos.txt
bin/gitreflector-sync     hourly: check every repo (SYNC_JOBS at once) and fetch what changed, record events, write stats + updates feed
bin/gitreflector-torrent  every 12h: hard-linked snapshot, torrent, magnet link, torrent RSS feed
bin/gitreflector-tree     hourly: the tree view's pages and data, from the mirrors
bin/gitreflector-stats    hourly: the stats page's data (TREE_ROOT/stats/data.json)
bin/gitreflector-github   hourly: the repo archive: release files, issues, forks from the GitHub API (time-limited)
bin/gitreflector-doctor   checks the install and says what is wrong, with a fix for each problem
bin/gitreflector-add      adds repos to the list (one, several, or from a file), and can fetch them now
bin/gitreflector-admin    site admin: categories, a check of the repo list, the site banner, trimming copies, the blocklist, settings
archive/               the repo archive's page, installed to ARCHIVE_ROOT
stats/                 the stats page, installed to TREE_ROOT/stats/
tree/                  tree view pages and scripts, installed to /usr/local/share/gitreflector/tree
categories.txt         example tree view categories, installed to /etc/gitreflector/
milestones.txt         example tree view milestones, installed to /etc/gitreflector/
news.txt               example tree view news, installed to /etc/gitreflector/
                       (/etc/gitreflector/blocklist.txt, repos never to mirror and why, is
                       made by gitreflector-admin block; there is no example of it here. A
                       copy is published at /blocklist.txt)
systemd/               gitreflector.service + .timer (the sync), gitreflector-publish.service
                       (archive, tree view, stats and torrent, started after each sync),
                       gitreflector-update.service (templates),
                       the sandbox drop-ins for both services and fcgiwrap, and the
                       Cloudflare firewall's units (gitreflector-firewall.service,
                       gitreflector-cloudflare.service + .timer)
nginx/                 the single-site config (gitreflector.conf), the shared
                       include used by the multi-domain setup (gitreflector-common.inc),
                       the tree view's locations (tree.inc), the security headers
                       every server block includes (security.inc) and the homepage's
                       headers (home.inc: never cached, so every domain shows a new page)
cgit/                  cgitrc template and the header bar snippet
web/index.html         homepage for a single site
web/index-multi.html   homepage for several domains (links to every domain are filled in)
tools/render-homepage.sh  writes the homepage with the site's address, title and donations in it (one per domain)
tools/split-domains.sh homepage on <domain>, cgit on git.<domain>, for one or more domains
tools/cgit-sites.sh    each git.<domain>'s own cgit title, Home link and logo link (split-domains.sh,
                       update.sh and setup.sh run it on a server with several domains)
onboard.sh             guided first install: asks the questions, then runs setup, certbot and the rest
update.sh              update a running server from this checkout (no rebuild);
                       --auto: what the self-update runs before every sync
canary-statement.txt   the warrant canary's wording, signed by tools/sign-canary.sh
tools/sign-canary.sh   sign the warrant canary (on your own computer, not the server)
tools/add-keybase.sh   publish a Keybase proof (keybase.txt) for one of the domains
tools/install-tree.sh  add the tree view to an existing install
tools/nginx-well-known.py  gives each server block the fallback /.well-known/ needs
tools/install-default-server.sh  makes nginx ignore requests for names it doesn't serve,
                       such as the bare IP address (setup, update.sh and split-domains.sh run it)
tools/install-security.sh  security headers, HSTS and systemd sandboxing (setup and update.sh run it)
tools/nginx-security.py    gives each server block the security headers include
tools/cloudflare.sh    behind Cloudflare: visitors' own addresses in nginx, and a firewall
                       that lets only Cloudflare reach ports 80 and 443
tools/import-mirrors.sh   import bare mirrors made elsewhere into the mirror tree
tools/move-server.sh   move the install, with every mirror, to a new computer
tools/check-os.sh      setup: stops early on a release too old for git-reflector
tools/distro.sh        package manager helpers for setup and the tools (apt, dnf, pacman, zypper)
tools/selinux-fix.sh   SELinux systems (Fedora, RHEL): show (and optionally allow) SELinux denials
docker/                the Docker image (Dockerfile), its start script (entrypoint.sh),
                       hourly run (gitreflector-run), systemctl stand-in, nginx.conf,
                       health check and an example docker-compose.yml
.dockerignore          what the image build leaves out (history, secrets)
```

## Install

```sh
nano config.env    # set DOMAIN at minimum
nano repos.txt     # your upstream URLs
sudo ./setup.sh
sudo systemctl start --no-block gitreflector.service; journalctl -fu gitreflector
```

Or let `sudo ./onboard.sh` walk you through it: it asks for the domain, title and main
settings, writes them into `config.env`, runs setup, adds the repos
you give it and a GitHub token, gets a Let's Encrypt certificate with certbot if you
want one (and sends plain HTTP on to HTTPS), makes nginx ignore requests for other names,
behind Cloudflare offers to let only Cloudflare in, runs the doctor and starts the
first sync.

`setup.sh` is the one installer for every Linux system. It installs the packages with
the system's own package manager (apt, dnf or yum, pacman, zypper), finds where they put
cgit, its CSS, git-http-backend and fcgiwrap's socket, writes the nginx site where that
system's nginx reads sites from (`sites-enabled/` on Debian and Ubuntu, `conf.d/`
elsewhere), labels the folders for SELinux when it is on, and opens ports 80 and 443 in
firewalld or ufw when one is running. The old names, `setup-debian.sh` and
`setup-fedora.sh`, still work: they run `setup.sh`.

It runs on Debian 12+, Ubuntu 22.04+, Fedora 38+, and RHEL, Alma, Rocky or CentOS Stream
9+ (with EPEL), and is made to work on openSUSE (Leap 16+, Tumbleweed) and Arch as well.
It needs systemd. Setup checks the release first and stops, before installing anything,
on an older one: those lack packages it needs (fcgiwrap, cgit) or have a git or Python
too old for it (it needs git 2.32+ and Python 3.9+). Another distribution gets a warning
and setup carries on; if it has none of those package managers, install git, nginx,
fcgiwrap, cgit, mktorrent, Python 3 and curl yourself and run
`sudo GITREFLECTOR_SKIP_PACKAGES=1 ./setup.sh`.

Run the scripts from the repo folder. The repo list on the server is
`/etc/gitreflector/repos.txt`; re-running setup never overwrites it.

### Requests for other names

nginx answers a request for a name it doesn't serve with the first site on that port.
Scanners that try every IP address would then get git-reflector's pages and
certificate, and could tie the server's address to the domain even behind Cloudflare.
So `tools/install-default-server.sh` adds `/etc/nginx/conf.d/gitreflector-default.conf`:
on every port nginx listens on, a request for any other name (or none, as with the bare
IP address) gets no answer, and a TLS handshake for one fails before any certificate is
sent. Setup, `update.sh` and `split-domains.sh` run it; run it yourself after certbot
adds port 443. A port that already has a `default_server` elsewhere is left alone.

- A name that isn't in a `server_name`, such as `www.<domain>`, stops working: add it
  to the site's `server_name` first.
- Someone who already suspects the address can still ask it for the domain by name.
  Only a firewall that lets in nothing but your proxy closes that: behind Cloudflare,
  `sudo tools/cloudflare.sh firewall on` (see [Security](#security)).
- The Docker image serves every name on port 80 on purpose, and doesn't use this.

### Security

Setup and every update run `tools/install-security.sh`, which adds this to a server
without touching anything you set yourself (and puts back whatever nginx rejects):

- **Headers on every page** (`/etc/nginx/gitreflector-security.inc`, included in every
  git-reflector server block): nginx doesn't say its version, files are only shown as the
  type nginx gives them (`nosniff`), other sites can't put the pages in a frame
  (`X-Frame-Options`), and links out carry only the site's name (`Referrer-Policy`). The
  tree view, archive and downloads keep their own, stricter headers.
- **The homepage is never kept** (`/etc/nginx/gitreflector-home.inc`, in the homepage's
  location): it is sent with `Cache-Control: no-cache`, so browsers and Cloudflare ask
  again each time (a quick 304 when nothing changed) and every domain shows the page the
  last update wrote. Without it, a zone's Browser Cache TTL or a cache rule could keep an
  old homepage on one domain for hours. It also says `no-transform`, and the page's
  script has `data-cfasync="false"`, so Cloudflare's Rocket Loader leaves the script
  alone: rewritten, it is blocked by the page's Content-Security-Policy and the sync
  panel never shows. Turn Rocket Loader off in every zone (Speed, Optimization).
- **HSTS** (off unless you turn it on): with `SCHEME=https` and `HSTS_MAX_AGE` set to a
  number of seconds (`31536000` is a year), browsers are told to come back over HTTPS only
  for that long. Turn it on only once HTTPS is there to stay.
- **HTTP to HTTPS:** `certbot --nginx --redirect` (which `onboard.sh` uses) makes port 80
  send visitors on; the doctor warns when it doesn't. Behind Cloudflare, turn on Always
  Use HTTPS there instead.
- **The homepage's Content-Security-Policy:** only its own script and style run (by
  their SHA-256, worked out when the page is written) and it fetches only from this site.
- **Sandboxing:** fcgiwrap, which runs cgit and git-http-backend (the programs that read
  what visitors send), gets a systemd drop-in that makes the whole system read-only to it
  except cgit's cache, with no network and no way to gain privileges. If cgit or a clone
  stops answering with it, it is taken out again on the spot. The hourly job gets more
  sandboxing too (`gitreflector.service.d/sandbox.conf`).
- **TLS 1.0 and 1.1:** the OpenSSL that Debian, Ubuntu, Fedora and RHEL ship refuses them
  already, whatever nginx's config says. The doctor checks it.

**Behind Cloudflare,** set `BEHIND_CLOUDFLARE=1` (or answer yes in `onboard.sh`), then:

```sh
sudo tools/cloudflare.sh firewall on    # only Cloudflare reaches ports 80 and 443
sudo tools/cloudflare.sh status
sudo tools/cloudflare.sh firewall off   # everyone again
```

- nginx logs and rate-limits visitors by their own address (`CF-Connecting-IP`) instead of
  Cloudflare's, for requests that come from Cloudflare's addresses
  (`/etc/nginx/conf.d/gitreflector-cloudflare.conf`). Without it, cgit's rate limit
  counts everyone behind one Cloudflare address as one visitor.
- The firewall is an nftables table of its own (`inet gitreflector`) that drops anything
  on ports 80 and 443 not from Cloudflare (or this machine). It touches no other port, so
  SSH and ufw or firewalld stay as they were. `gitreflector-firewall.service` loads it at
  boot, and `gitreflector-cloudflare.timer` fetches Cloudflare's address list daily. It
  won't turn on while the domain's DNS points anywhere but Cloudflare (`--force` to
  override), since the site would then be unreachable. If something clears nftables
  (`nft flush ruleset`, a restart of `nftables.service`), run
  `systemctl restart gitreflector-firewall`; the doctor notices.

### Updating a server

```sh
sudo gitreflector/update.sh
```

It pulls, reinstalls the scripts, pages and settings, and swaps in the new tree view
pages over the data already built. Nothing is rebuilt (with hundreds of repos the
first build takes about an hour); the next hourly sync updates the data as usual.
If an update ever needs the data rebuilt, run
`sudo -u gitreflector gitreflector-tree --force` when it suits you.

**Full site refresh.** `sudo gitreflector/update.sh --refresh` updates as above, then
remakes everything the site shows: cgit's page cache is emptied and a full run starts in
the background, as the hourly timer would start it, but with the tree view, timeline and
contributors rebuilt from scratch. The torrent is still only made when something changed
(`sudo -u gitreflector FORCE_TORRENT=1 gitreflector-torrent` makes one anyway). Follow it
with `journalctl -fu gitreflector`.

**Automatic updates.** With `AUTO_UPDATE=1` (the default) the server updates itself:
`gitreflector-update.service` runs `update.sh --auto` as root before every hourly sync.
It fetches from the repository the checkout was cloned from and, only when there are
new commits, fast-forwards and reinstalls; the sync then runs with the new version.
Your `repos.txt`, `categories.txt`, `milestones.txt` and `news.txt` are never overwritten: the
server uses its own copies in `/etc/gitreflector/` (installed once, never replaced), and
any you edited in the checkout are put aside during an update and put back as they were.
It never overwrites local commits or edits in the checkout, never asks for anything,
and if it fails the sync runs anyway with what is installed:

```sh
journalctl -u gitreflector-update      # what it did
systemctl --failed                     # shows it if the last update failed
```

The checkout's owner must be able to fetch without typing anything: a public
repository needs nothing; a private one needs a read-only deploy key (SSH, without a
passphrase) or a stored token for that user. Anyone who can push to the repository
can change what runs on the server as root, so keep push access to people you trust,
or set `AUTO_UPDATE=0` and run `update.sh` yourself.

### Several domains

One server can show the same mirrors on several domains. Each domain gets its own
homepage, and cgit moves to that domain's `git.` subdomain:

| Address | What |
|---|---|
| `<domain>/` | homepage, with that domain's name and clone commands, and links to the other domains |
| `git.<domain>/` | cgit, titled `git.<domain>`, with links back to that domain's homepage, torrents and feeds |
| `/tree/`, `/timeline/`, `/archive/`, `/torrents/`, `/snapshots/`, `/git/`, `/.well-known/` | the same on every name |
| `<domain>/repos/...` | old cgit links: redirect to `git.<domain>/...` |

**Before you run it**, for each domain:

1. **DNS:** records for `<domain>` and `git.<domain>` pointing at this server
   (proxied, if you use Cloudflare).
2. **Certificate:** one that covers both `<domain>` and `git.<domain>` (a
   `*.<domain>, <domain>` certificate does), saved as `/etc/pki/tls/certs/<domain>.pem`
   and `/etc/pki/tls/private/<domain>.key`. A Cloudflare origin certificate works; set
   the zone's SSL/TLS mode to Full (strict). The first domain may skip this and keep
   the certificate already in the nginx config. The script checks each certificate and
   changes nothing if one is missing.

   No certificate for a domain yet? Add `--no-cert <domain>`: the script makes every
   other change, and serves that domain and its `git.` name over plain HTTP. Set that
   zone's SSL/TLS mode to Flexible meanwhile. Once you have the certificate, run the
   script again without `--no-cert`, and set the zone back to Full (strict).

**Run it** with every domain, the main one first:

```sh
sudo tools/split-domains.sh example.com example.org
```

It backs up the nginx config and `/etc/cgitrc` first, and puts them back if `nginx -t`
rejects the new config. At the end it prints the commands to undo it.

**Afterwards:**

- In `/etc/gitreflector/config.env`, set `DOMAIN` to the main domain and
  `CGIT_URL=https://git.<main domain>/`, so feeds and the torrent's own address point at
  the right place. Every domain is a web seed in the torrents, and the tree view's and
  stats page's links to cgit stay on the domain the visitor is on.
- Each homepage links to all the domains at the top, with its own marked. The list
  comes from the domains you gave, so there is nothing to edit.
- **Adding or removing a domain later:** run the script again with the whole new list.
  It writes the nginx config from scratch each time, so a domain you leave out is
  dropped.
- **Updates** keep the layout: `update.sh` sees it, writes one homepage per domain
  named in the nginx config, and puts back each `git.<domain>`'s cgit settings
  (`tools/cgit-sites.sh`) if `/etc/cgitrc` was written for one site again. Running
  `setup.sh` again keeps the layout too: it leaves the nginx config as it is.
- cgit's page cache is kept per name (`cache-root=/var/cache/cgit/$HTTP_HOST`), and
  each `git.<domain>` has its own title and header in `/etc/gitreflector/cgit-sites/`
  and `/etc/gitreflector/cgit-header-<domain>.html`. Running the script again rewrites
  those, so make lasting changes to the header in the script.

### Moving to a new computer

`tools/move-server.sh` copies the whole install over SSH, to the same paths:
`/etc/gitreflector`, the mirrors (the `.attic` too), the snapshots, the repo archive,
the homepage, torrents and tree view, the state folder, and the certificate files
nginx uses. The snapshots stay hard-linked to the mirrors, so they take no extra space
on the new computer either. The old server keeps serving the site until DNS moves.

1. **New computer:** copy the old `/etc/gitreflector/config.env` into a checkout,
   run setup with it (setup installs the checkout's copy), and turn its timer off:

   ```sh
   sudo ./setup.sh
   sudo systemctl disable --now gitreflector.timer
   ```

2. **Old server**, from its checkout. `copy` takes the long time and can be run again
   to catch up. `final` turns the hourly runs off here, waits for one that is going,
   and copies what changed since (files deleted here are deleted there too):

   ```sh
   sudo tools/move-server.sh copy newhost
   sudo tools/move-server.sh final newhost
   ```

3. **New computer:** `finish` installs the checkout's scripts and pages over the copied
   ones, labels the files for SELinux where it is on, writes the redirects for retired
   copies, adds the latest snapshot to transmission (`SEED_WITH_TRANSMISSION=1`),
   turns the hourly runs on, starts one and runs the doctor:

   ```sh
   sudo tools/move-server.sh finish
   ```

4. Point DNS at the new computer. With several domains, `finish` prints the
   `tools/split-domains.sh` command to run again; their certificates came over. With
   certbot, run `sudo certbot --nginx --redirect -d <domain>` once DNS has moved. Keep the old
   computer until DNS has caught up everywhere.

- **SSH** runs as the user who ran `sudo`, with their keys. The new computer has to
  accept that login as `root@newhost`, or as a user allowed to run rsync with sudo
  without a password for the move (`youruser ALL=(root) NOPASSWD: /usr/bin/rsync` in
  `/etc/sudoers.d/move`; delete it afterwards).
- **Checks:** the script refuses to copy to the computer it runs on, to one without
  git-reflector set up, or to one whose hourly runs are on.
- **A different disk:** if it is mounted elsewhere, change the paths in `config.env`
  before setup and copy the folders yourself. If it is a different size, check
  `MIN_FREE_PERCENT` and `DISK_ALERT_PERCENT`.

### Bringing in mirrors made elsewhere

Bare mirrors from another backup tool, rewritten work in `refs/archive/` included,
can join the mirror tree:

```sh
rsync -a backups/mirrors/ server:/srv/git/incoming/
sudo tools/import-mirrors.sh /srv/git/incoming
```

Repos are moved into `/srv/git/mirrors`, never pruned, and added to `repos.txt` so
the hourly sync keeps them current. An optional `manifest.tsv` in the folder
(`<owner>/<repo>.git`, `live` or `gone`, upstream URL, tab-separated) keeps repos
that are gone upstream frozen instead of fetched, and marks them gone.

The first tree view build reads every commit's diff once, which takes a while for
large histories. If the other tool already counted them in the same format (a
`linestats.json` cache and an exported site's `data/d/*.json`), copy those to
`/var/lib/gitreflector/tree/linestats.json` and `$TREE_ROOT/data/d/` first (owned by
`gitreflector`); the build reuses them and only reads what they lack.

### Docker

`docker/` builds one image that runs everything a server has: nginx, cgit and clones
through fcgiwrap, the hourly runs (the same steps as `gitreflector.service`) and,
with `SEED_WITH_TRANSMISSION=1`, transmission. There is no systemd inside: a small
timer in the start script runs `gitreflector-run` a few minutes past every hour, and
once when the container starts.

```sh
nano docker/docker-compose.yml          # DOMAIN, SCHEME, ports
docker compose -f docker/docker-compose.yml up -d --build
docker compose -f docker/docker-compose.yml logs -f      # the hourly runs log here
```

Or without compose (the same hardening as the example):

```sh
docker build -f docker/Dockerfile -t gitreflector .
docker run -d --name gitreflector --restart unless-stopped -p 80:80 \
  -e DOMAIN=git.example.com -e SCHEME=https \
  -v gitreflector_config:/etc/gitreflector -v gitreflector_data:/srv \
  -v gitreflector_state:/var/lib/gitreflector \
  --read-only --tmpfs /run:mode=1777,size=16m --tmpfs /tmp:mode=1777,size=512m \
  --cap-drop ALL --security-opt no-new-privileges:true \
  --sysctl net.ipv4.ip_unprivileged_port_start=0 gitreflector
```

- **Settings:** the first start writes `config.env` into the config volume, with
  `AUTO_UPDATE=0`. Any setting from it can also be given as an environment variable
  (`-e`, or `environment:` in compose); those win over the file. The example lists
  (`repos.txt`, `categories.txt`, ...) are copied in from the image only when missing,
  so a list you edited is never replaced. A locally built image carries the checkout's
  lists, the same as setup does. Changes to `DOMAIN` or `SCHEME` take effect on restart.
- **Volumes:** `/etc/gitreflector` (settings and lists), `/srv` (mirrors, snapshots,
  homepage, torrents, tree view, archive) and `/var/lib/gitreflector` (state, cgit's
  cache). Keep the paths in `config.env` inside them: the container refuses to start
  otherwise. Everything else is read-only.
- **Commands:** `docker exec gitreflector gitreflector-add <url>` (or `-admin`,
  `-doctor`, as on a server, without `sudo`). `docker exec gitreflector gitreflector-run`
  runs the hourly steps now; `--now` asks the timer to (it logs to `docker logs`).
- **GitHub token:** put it in `github-token` in the config volume, or pass it as a
  Docker secret and set `GITHUB_TOKEN_FILE=/run/secrets/github_token` (see the compose
  file). Nothing secret is in the image.
- **TLS:** the container serves plain HTTP on port 80. Put a TLS proxy (Caddy, Traefik,
  nginx) in front and set `SCHEME=https`. The doctor's web checks look at port 443 then,
  which the container doesn't serve.
- **Seeding:** `SEED_WITH_TRANSMISSION=1`, and publish port 51413 TCP and UDP.
- **Hardening:** everything runs as the `gitreflector` user (uid 10001; change it with
  `--build-arg GITREFLECTOR_UID=`), with no capabilities, `no-new-privileges` and a
  read-only root filesystem. The base image is a pinned Debian 13 slim. A health check
  asks nginx for the homepage and cgit for `/repos/`.
- **Not in the image:** self-update (`update.sh`), several domains
  (`tools/split-domains.sh`) and certbot. `systemctl` inside is a stand-in that only
  answers git-reflector's own commands.

**Upgrading:** pull this repository and build again; the volumes are kept, and the
tree view gets the new pages at start. `config.env` is never rewritten: new settings
work with their defaults, or can be set as environment variables.

```sh
git pull && docker compose -f docker/docker-compose.yml up -d --build
```

**Backups:** stop the container (or wait for a run to end), then copy each volume with
a throwaway container. One tar of `/srv` keeps the snapshots hard-linked to the mirrors.

```sh
docker compose -f docker/docker-compose.yml stop
for v in config data state; do
  docker run --rm -v gitreflector_$v:/v:ro -v "$PWD":/backup debian:trixie-slim \
    tar -C /v -czf /backup/gitreflector-$v.tar.gz .
done
docker compose -f docker/docker-compose.yml start
```

To restore, or to move a server's install into Docker, unpack into new volumes and give
the files to uid 10001 (the paths in `config.env` must be the defaults):

```sh
docker run --rm -v gitreflector_data:/v -v "$PWD":/backup debian:trixie-slim \
  sh -c 'tar -C /v -xzf /backup/gitreflector-data.tar.gz && chown -R 10001:10001 /v'
```

## What you get

| URL | What |
|---|---|
| `/` | homepage: live stats, sync status, links to everything, clone commands, feeds |
| `/tree/` | tree view: list, and `graph/` for the full tree |
| `/timeline/` | timeline (built with the tree view) |
| `/contributors/` | contributors (built with the tree view) |
| `/archive/` | Repo archive: releases with their files, issues, pull requests, forks |
| `/stats/` | stats: repo counts, sizes, the latest commit, repos added and removed most recently, the last sync (how many failed, not which), busiest and largest repos, git hosts; made after each sync by `gitreflector-stats` |
| `/.well-known/` | files you put in `/srv/www/home/.well-known/`, the warrant canary among them |
| `/blocklist.txt` | what this mirror refuses to mirror, and why: a copy of `/etc/gitreflector/blocklist.txt` (site, owner, repo, address, category, time, comment), written by `gitreflector-admin block` after every change |
| `/.well-known/keybase.txt`, `/keybase.txt` | this domain's Keybase proof (`tools/add-keybase.sh`) |
| cgit (`/repos/`, or `git.<domain>/` with split domains) | web viewer: 100 repos a page (`max-repo-count` in `/etc/cgitrc`), the total in the subtitle; each repo's size ends its description; grouped by the categories in `categories.txt` (Other for the rest); Idle is each repo's last commit |
| `/git/<owner>/<repo>.git` | `git clone` endpoint (read-only) |
| `/torrents/latest.torrent`, `latest.magnet` | newest snapshot torrent |
| `/torrents/feed.xml` | RSS of snapshot torrents (for torrent clients) |
| `/torrents/updates.xml` | RSS of repository updates (new backups, commits, removals) |
| `/torrents/stats.json` | stats shown on the homepage, with the last and next sync |
| `/torrents/status.json` | the sync status panel's data: rewritten before every repo while a sync runs, then its result as counts (which repos failed, and why, stays in the journal) |
| `/torrents/schedule.json` | when the last snapshot was built and when the next is due |
| `/snapshots/latest/<owner>/<repo>.git` | clone the latest snapshot over plain HTTP |

The homepage's **sync status** panel says whether a sync is running (with its
progress), finished (listing any repos that failed, which is normal for hosts that are
often down), failed outright (no repo could be updated), stopped early for disk space,
was interrupted, or is overdue. Its **Times in UTC / Local time** toggle sets the time zone for every page of the site, kept in the visitor's browser
(UTC by default). The site's address is written into the page at install, so copies
on archive.org still name this site.

## Git hosts

Any public git host that serves `https://<host>/<owner>/<repo>(.git)` works: GitHub,
GitLab, Codeberg, Gitea, Forgejo, sourcehut, self-hosted servers, and so on. One URL per
line in `repos.txt`; hosts can be mixed.

| | GitHub | Gitea / Forgejo / Codeberg | GitLab | Other hosts |
|---|---|---|---|---|
| Mirror: branches, tags, cgit, clone, torrent, tree view | yes | yes | yes | yes |
| Old versions of force-pushed branches (`refs/archive/`) | yes | yes | yes | yes |
| Pull request commits (`refs/pull/<n>/head`) | yes | yes | no (merge requests use other refs) | no |
| Wiki (`<repo>.wiki.git`) | yes | yes | yes | if served there |
| Gone detection (deleted, private, taken down) | yes | yes | yes | from git errors and HTTP 404/410/451 |
| Repo archive (releases, issues, forks) | yes | not yet | not yet | no |
| DMCA notices in the tree view | yes | no | no | no |

A repo is named by the last two parts of its URL, `<owner>/<repo>`, whatever the host.
Two repos with the same owner and name on different hosts would share one mirror, so
keep those apart; a GitLab project in a subgroup (`group/sub/repo`) is named `sub/repo`.

## How it works

**Sync** (`bin/gitreflector-sync`) fetches each repo into a bare mirror under
`/srv/git/mirrors/<owner>/<repo>.git`. New repos are built in a hidden folder and
only moved into place once complete; damaged ones are set aside and re-created.
Small packs are merged geometrically so the big main pack is never rewritten.
A repo that now needs a login (deleted or private) or shows a takedown is logged
as `GONE` once, kept if you have a copy, and rechecked every 24 hours.
When upstream force-pushes over a branch, deletes it or moves a tag, the old tip is
kept as `refs/archive/<UTC time>/heads/<branch>` (or `tags/...`) before anything is
repacked, so that work stays in the mirror, the snapshots and the tree view.

Every pull request's commits are fetched as `refs/pull/<n>/head` (`FETCH_PULLS`),
including pull requests from forks that were later deleted, on hosts that publish them
(GitHub, Gitea, Forgejo); GitHub's ever-changing `refs/pull/<n>/merge` are not. A
repo's wiki, if it has one, is mirrored next to it as `<repo>.wiki.git` (`SAVE_WIKIS`):
it shows in cgit and goes in the torrent. Each repo's cgit description names its
address and size: `Mirror of https://<host>/<owner>/<repo> · 312 MB`, or `Archived copy
of ... (upstream gone)` once its host has lost it.

**Snapshots** (`bin/gitreflector-torrent`, in `gitreflector-publish.service`) run after the
sync, beside the next one if they take long (each repo is locked while it is linked, so
a snapshot never catches a fetch half done), but are built once every
`TORRENT_EVERY_HOURS` (12: after 00:00 and 12:00 UTC), and only if something changed;
`sudo -u gitreflector FORCE_TORRENT=1 gitreflector-torrent` builds one now. They are
folders of bare repos whose object files are **hard links** to the mirrors, so a
snapshot costs a few MB, not a second copy.
Mirrors and snapshots must be on the same filesystem and mount; the service grants
write access to `/srv` as a whole for that reason.

**Torrents** contain a folder with the same name every time (`git-mirrors`). A
client that saves each new snapshot (from the RSS feed) to the same folder rechecks
what it has and downloads only what changed. Each torrent's web seed points at its
own snapshot, so nginx alone can serve it; transmission seeding is optional. With
several domains every domain is a web seed (`DOMAIN` first), so the torrent still
downloads when one of them stops answering.

## Repo archive

Git keeps the code; the rest of a project (releases, issues, forks) lives only on its
host. For now the archive covers GitHub repos; repos on other hosts are mirrored but
not archived. `bin/gitreflector-github` runs after each sync and saves, per repo, under
`/srv/archive/<owner>/<repo>/`:

- **Release files** (`releases/<tag>/`), newest release first, checked against
  GitHub's SHA-256 where it gives one. Files over `RELEASE_MAX_MB` are listed, not saved.
- **Issues and pull requests** with every comment (`issues.json`)
- **Repo details**: description, topics, homepage, license, stars, dates (`repo.json`)
- **Forks**, most recently pushed first (`forks.json`)

Nothing is deleted: releases, files and comments removed upstream stay, marked with
when they went. The page at `/archive/` shows it all; the folders can also be browsed
as plain listings, and it all goes in the torrent under `archive/` (`TORRENT_ARCHIVE`).
New releases are announced in the updates feed.

**When a repo disappears**, the forks it had are fetched into its mirror under
`refs/forks/<owner>/heads/` (up to `FORK_RESCUE`), and the archive page and feed say
which fork has the most commits your last backup lacks, so you can add it to
`repos.txt`.

**A GitHub token is strongly recommended.** Without one GitHub allows 60 API requests
an hour, so a first pass over hundreds of repos takes days. With one it allows 5000,
and answers that did not change since the last check do not count. Create a
fine-grained token on GitHub (Settings → Developer settings → Personal access
tokens) with public-repository read access and nothing else, then on the server:

```sh
sudo install -m 640 -o root -g gitreflector /dev/null /etc/gitreflector/github-token
sudo nano /etc/gitreflector/github-token     # paste the token, save
```

Each run stops after `GITHUB_MAX_MINUTES` (30) and carries on after the next sync, so
the first pass, which downloads every release file, never holds up the sync or the
torrent. After that each repo is checked once every `GITHUB_EVERY_HOURS` (24).
`sudo -u gitreflector gitreflector-github owner/repo` checks one repo now, without a
time limit.

Release files are whatever their uploaders made, so nginx serves them, and every
file under `/snapshots/`, as downloads only: an uploaded `.html` or `.svg` can never
run as a page on your site.

## Tree view

`/tree/` shows every project's history together, rebuilt after each sync by
`bin/gitreflector-tree`:

- **List** (`/tree/`): every commit of every project, newest first, with branch lines,
  a project sidebar sorted into categories, search, and a hover card per project
- **Full-page tree** (`/tree/graph/`): the whole history as one zoomable tree, with
  where projects start, fork from each other, merge each other's work, and end
- **Timeline** (`/timeline/`, its own site): commits played back over time, per project
- **Contributors** (`/contributors/`, its own site): lines added and removed per person

Commit links open in cgit (`CGIT_URL`). When that is this server's own cgit, the
pages link it by path, so they stay on whichever domain the visitor is on. Projects gone upstream are marked with when
they went; work that upstream force-pushed over or deleted shows as archived (tick
**Archived**), and a branch whose whole history was replaced is joined to its old
version by a dashed line. Author emails are left out of everything published.

Repos that carry the same work are spotted at each build, even when it was copied under
new hashes (cherry-picked or rebased: same author, author time and message). Each project
is labelled in the sidebar and the timeline's project menu: **same as** another (the
same newest commit), a **copy of** another that has more, or a **fork** sharing at least
5% of its history. The list and the timeline's Latest commits show a copied change
once, marked "also in" the other repos; Tree view still shows every copy, since its
lines need them. `gitreflector-doctor` lists the repos that are the same as, or a copy
of, another, in case you want to drop some from `repos.txt`.

Three optional files next to `config.env` are read at every build:

- `categories.txt`: `[key] Label | icon` starts a category, `owner/repo` lines under it
  belong to it; the rest go under Other. A repo in no category (or listed under `[other]`)
  is shown in the category of the repos it's tied to: the repo it's a fork of on GitHub
  (from the repo archive), else the repos it's the same as, a copy of, or shares most of
  its history with, when they're all or mostly in one category. The file isn't changed:
  `gitreflector-admin categories auto` writes them in.
- `milestones.txt`: `<time> | <name> | <note>` per line, drawn across every view and
  offered as "Since ..." on the contributors page; `by <time>` for an upper bound
- `news.txt`: `<time> | good, bad or neutral | <title> | <link or note>` per line,
  drawn across every view as a dashed line in green (good), red (bad) or teal
  (neutral), and listed in the timeline's News panel; the link and note are optional.
  A News switch on the list, full-page tree and timeline hides it on all three.

**cgit groups repos the same way.** The build writes a `cgitrc` file in each mirror,
setting its section to the category's icon and label (Other for the rest) and its name
to `owner/repo`. Headings come in the same order as in `categories.txt`: cgit sorts them
by their text, so each one starts with its place in the order, written in characters
that browsers don't draw. Without `categories.txt`, cgit lists repos under their owner.
A mirror's `cgitrc` that you wrote yourself is left alone. Each repo's wiki
(`owner/repo.wiki` in cgit) goes in its repo's category, or in another one if
`categories.txt` lists it as `owner/repo.wiki` (a `[wikis]` category, say). The tree view
leaves wikis out, as before.

The build reads the mirrors only: it gathers their refs in a ref-only repo
(`/var/lib/gitreflector/tree/hub.git`) that borrows their objects, caches line counts
there, and writes static pages and JSON to `TREE_ROOT`. A run with nothing new
does nothing; otherwise only new commits are read.

**Existing install:** `sudo tools/install-tree.sh` adds all of this (scripts, nginx
locations, service step, homepage) without re-running setup, then builds once.

## Warrant canary

A signed statement (`canary-statement.txt`, edit it to suit) that the site has had
no secret legal demands, served at `/.well-known/canary.txt` with its key at
`/.well-known/canary-key.asc` (the old `/canary.txt` and `/canary-key.asc` redirect there).
The homepage always has a canary panel: until one is signed it says none has been
published; after that it shows the dates and links to the statement and key, and
turns red when the next update is overdue.

Sign it on **your own computer**, never on the server: a canary the server can renew
by itself keeps saying "all clear" for whoever controls the server. In Git Bash on
Windows, or on Linux or macOS:

```sh
gpg --quick-generate-key "example.com canary" ed25519 sign 3y   # once
tools/sign-canary.sh example.com      # -d DAYS until the next one is due (31)
```

With several domains, name them all (`tools/sign-canary.sh example.com example.org`):
they share the homepage folder, so one upload serves the canary on every domain and
its `git.` subdomain.

It adds the latest Bitcoin block hash (fetched from mempool.space; `--no-block` to skip)
to show the file was not signed in advance, then prints the commands to upload both
files to `/srv/www/home/.well-known/`. Renew it before the date it states. Visitors check it with
`gpg --import canary-key.asc` and `gpg --verify canary.txt`; the homepage only
reads the dates. Whether a canary protects you legally depends on where you live.

## `/.well-known/`

Any file put in `/srv/www/home/.well-known/` is served at `/.well-known/<name>` on
every domain and `git.` subdomain: the canary, and anything else that belongs there
(`security.txt`, a certbot `--webroot -w /srv/www/home` challenge, and so on). cgit
never answers for a file that is there. A path with no file behind it goes where it
always did, to cgit (or the redirect to it): each server block has a
`location @gitreflector_rest` that copies its own `location /`, which
`tools/install-tree.sh` adds to an existing config. Folders are never listed, and
files are served with a sandboxing Content-Security-Policy, so nothing there runs as
a page of the site.

### Keybase proofs

Keybase proves you own a website by reading a `keybase.txt` it gives you from
`https://<domain>/.well-known/keybase.txt` (or `/keybase.txt`). Every domain has its
own, kept as `/srv/www/home/keybase/<domain>.txt`; `git.<domain>` can have one too.
On the server:

```sh
sudo tools/add-keybase.sh example.com keybase.txt   # or - to paste it in
sudo tools/add-keybase.sh -r example.com            # take it down
```

then press verify on keybase.io. A single `/srv/www/home/.well-known/keybase.txt`
is served for any domain without its own file.

## Settings (`/etc/gitreflector/config.env`)

Edit the file, or change one setting from the command line:

```sh
gitreflector-admin config                        # every setting and its value
gitreflector-admin config AUTO_TRIM              # what it does, and its value
sudo gitreflector-admin config AUTO_TRIM on      # on or off (also: off, toggle)
sudo gitreflector-admin config KEEP_SNAPSHOTS 3  # any other value
sudo gitreflector-admin config AUTO_TRIM --default   # comment it out again
```

It only takes names git-reflector has, so a typo is caught, and a setting missing from an
older `config.env` is added with its comment. Changes apply at the next hourly run.
The homepage settings (`SITE_TITLE`, `SITE_SUBTITLE`, `DONATIONS`, `DONATE_*`) are written
into the page, so `config` puts a new homepage up at once. After editing them by hand, run
`sudo /usr/local/share/gitreflector/tools/render-homepage.sh again`. `HSTS_MAX_AGE` and
`BEHIND_CLOUDFLARE` take effect when `sudo tools/install-security.sh` runs (in your
checkout; every update runs it). `DOMAIN`, `SCHEME`,
the folders, `REPO_LIST` and `SEED_WITH_TRANSMISSION` are also written into nginx, cgit
and the service at setup: change those in your checkout's `config.env` and run setup
again.

| Setting | Default | Meaning |
|---|---|---|
| **Site and paths** | | |
| `DOMAIN`, `SCHEME` | | public address, used in clone URLs, web seeds, feeds |
| `CGIT_URL` | | cgit base URL for links in the updates feed and tree view |
| `REPO_LIST` | `/etc/gitreflector/repos.txt` | the repo list |
| `MIRROR_ROOT` | `/srv/git/mirrors` | the mirrors, one `<owner>/<repo>.git` each |
| `SNAPSHOT_ROOT` | `/srv/snapshots` | the snapshots (same filesystem as the mirrors) |
| `TORRENT_ROOT` | `/srv/www/torrents` | torrents, feeds, `stats.json` and `status.json` |
| `TREE_ROOT` | `/srv/www/tree` | the tree view |
| `ARCHIVE_ROOT` | `/srv/archive` | the repo archive |
| `STATE_DIR` | `/var/lib/gitreflector` | events, gone markers, tree caches, author emails (never published) |
| **Security** | | |
| `HSTS_MAX_AGE` | `0` | with `SCHEME=https`, seconds browsers come back over HTTPS only (`0` = no HSTS; `31536000` is a year) |
| `BEHIND_CLOUDFLARE` | `0` | `1` = nginx takes visitors' own addresses from Cloudflare; see [Security](#security) for the firewall |
| **Homepage** | | |
| `SITE_TITLE` | the domain | the homepage's title and heading |
| `SITE_SUBTITLE` | a line saying what the site is | the line under the heading |
| `DONATIONS` | `0` | `1` = list donation addresses in the homepage's bottom-left corner |
| `DONATE_BTC`, `DONATE_ETH`, `DONATE_USDT`, `DONATE_XRP`, `DONATE_BNB`, `DONATE_SOL`, `DONATE_USDC`, `DONATE_DOGE`, `DONATE_TRX`, `DONATE_ADA`, `DONATE_XMR` | | an address for each coin to list (empty = not listed); `"address note"` shows a note beside it, such as the network or a memo or tag |
| **Repos** | | |
| `REPO_SOURCES` | | pages or JSON files (space-separated) whose repos are added to `repos.txt` before each sync; `URL#key,key` takes only those lists of a JSON file |
| `SOURCE_MAX_NEW` | `50` | most new repos `REPO_SOURCES` adds in one run |
| `AUTO_TRIM` | `0` | `1` = `REPO_SOURCES` doesn't clone copies of repos already here, and after each build, repos added with `gitreflector-add` that turn out to be copies are retired |
| **Sync** | | |
| `FETCH_PULLS` | `1` | also fetch every pull request's commits (`refs/pull/<n>/head`) |
| `SAVE_WIKIS` | `1` | mirror each repo's wiki as `<repo>.wiki.git` |
| `KEEP_REWRITTEN` | `1` | keep force-pushed and deleted work under `refs/archive/` |
| `FETCH_TIMEOUT` | `1800` | seconds before a single fetch is abandoned (a transfer under 1 KB/s for a minute ends sooner) |
| `SYNC_JOBS` | `8` | repos checked and fetched at once |
| `SKIP_EMPTY` | `1` | don't mirror a new repo that has no branches or tags upstream; it is asked again every `GONE_RECHECK_HOURS` and mirrored once something is pushed (existing mirrors are never affected) |
| `CHECK_FIRST` | `1` | ask the git host for a repo's refs first (`git ls-remote`) and fetch only when they differ; `0` = fetch every repo every time |
| `GONE_RECHECK_HOURS` | `24` | how often to recheck repos gone upstream |
| `PROGRESS_EVERY` | `5` | log a progress line every N repos |
| **Disk** | | |
| `MIN_FREE_PERCENT` | `5` | stop fetching (checked before every repo) and saving release files when less than this percentage of the disk is free; `0` = off |
| `DISK_ALERT_PERCENT` | `10` | warn (in the sync's log each run, and in `gitreflector-doctor`) when less than this percentage of the disk is free; `0` = off |
| `MIN_FREE_MB` | `2048` | skip new repos and release files when free space is below this |
| **Torrents** | | |
| `TORRENT_EVERY_HOURS` | `12` | hours between torrent snapshots, from midnight UTC |
| `KEEP_SNAPSHOTS` | `1` | snapshots to keep |
| `TORRENT_NAME` | `git-mirrors` | folder name inside every torrent |
| `TORRENT_ARCHIVE` | `1` | put the repo archive in the torrent |
| `WEBSEED` | `1` | add the HTTP web seed to torrents |
| `TRACKERS` | three public trackers | trackers named in each torrent (space-separated); DHT and the web seed work without them |
| `SEED_WITH_TRANSMISSION` | `0` | also seed with transmission-daemon (port 51413) |
| `TRANSMISSION_RPC` | `localhost:9091` | where transmission-daemon listens |
| **Repo archive** | | |
| `SAVE_RELEASES`, `SAVE_ISSUES`, `SAVE_FORKS` | `1` | what the repo archive saves |
| `RELEASE_MAX_MB` | `2048` | release files bigger than this are listed, not saved |
| `GITHUB_TOKEN_FILE` | `/etc/gitreflector/github-token` | file holding a GitHub token (recommended) |
| `GITHUB_EVERY_HOURS` | `24` | how often each repo's GitHub data is checked |
| `GITHUB_MAX_MINUTES` | `30` | longest a repo archive run may take |
| `FORK_RESCUE` | `5` | forks fetched when a repo disappears (`0` = off) |
| **Updates** | | |
| `AUTO_UPDATE` | `1` | update git-reflector from its repository before every sync |
| `DOCTOR_BEFORE_UPDATE` | `1` | run `gitreflector-doctor` before each update and show what it finds (never stops the update) |

## Operations

```sh
systemctl enable --now gitreflector.timer          # the timer, not the service
systemctl list-timers gitreflector.timer           # next run
journalctl -u gitreflector                         # logs (progress, NEW, GONE, FAIL)
ls /var/lib/gitreflector/gone                      # repos gone upstream
sudo du -sh /srv/git/mirrors /srv/snapshots        # real disk use (one du counts hard links once)
sudo gitreflector-doctor                           # health check: what is wrong, and how to fix it
sudo gitreflector-add --all                        # sync every repo now, in the background
sudo gitreflector-add -n --from https://example.com/data/tracker.json   # the repos a page names
sudo gitreflector-add --trim --from https://example.com/data/tracker.json   # ... without cloning copies
sudo gitreflector-admin check                      # problems in repos.txt and categories.txt
```

**Disk:** about 1x the size of the mirrors, plus the release files
(`sudo du -sh /srv/archive`). Pull request refs make some mirrors bigger.

**A dead repo you have a copy of:** remove it from `repos.txt` to freeze it; it stays
in cgit and in the torrent.

### Running a sync now

The same run the hourly timer starts:

```sh
sudo systemctl start --no-block gitreflector.service; journalctl -f -u gitreflector -u gitreflector-publish
```

In order: the self-update (only does anything when the repository has new commits),
the sync of every repo (`SYNC_JOBS` at once; a repo whose refs upstream are the same as
here is not fetched), and `AUTO_TRIM`. When the sync ends it starts
`gitreflector-publish.service`, which runs on its own: the repo archive (only the repos
that are due, each once a day by default), the tree view, the stats page and the torrent
(only when a new 12-hour window has begun and something changed). If the last publish
run is still going then, the next sync skips starting another. `--no-block` hands the run to systemd and gives your
shell back at once; without it, `systemctl start` waits until the whole run is done
(an hour or more with hundreds of repos). Ctrl+C stops following the log, not the
run; `systemctl status gitreflector` says `activating` while it is still going. If a
run is already going, no second one starts. The homepage's "last sync" and
"next sync" change when the sync step finishes.

To make the parts that usually skip run anyway:

```sh
sudo -u gitreflector FORCE_TORRENT=1 gitreflector-torrent       # a torrent snapshot now
sudo -u gitreflector gitreflector-github owner/repo other/repo   # archive these repos now, no time limit
sudo -u gitreflector gitreflector-tree --force                  # rebuild the whole tree view
```

Only the self-update (to reinstall when there are no new commits, run `sudo ./update.sh`
from the checkout):

```sh
sudo systemctl start gitreflector-update.service && journalctl -u gitreflector-update -n 30
```

### Adding repos

`gitreflector-add` puts repos in `/etc/gitreflector/repos.txt` for you (editing the
file by hand works too):

```sh
sudo gitreflector-add https://github.com/owner/repo        # one
sudo gitreflector-add URL URL URL                          # several
sudo gitreflector-add -f new-repos.txt                     # from a file, one per line
sudo gitreflector-add -c tools URL                         # and put it in category [tools]
sudo gitreflector-add --now URL                            # and fetch it right away
```

It takes links copied from the browser (`.../tree/main`), addresses without `https://`
and SSH addresses, and skips repos already in the list, including ones commented out
because they went away upstream, and repos that `gitreflector-admin trim` retired into
another copy (it says which, and how to mirror one on its own again).

- `--check` asks the host first and skips addresses it doesn't know.
- `-n` shows what would happen, without changing anything.
- `--now` fetches only the repos given; the tree view and the homepage's numbers catch
  up at the next hourly run.
- `--all` starts a sync of every repo.

**Repos from a tracker:** `gitreflector-add --from URL` fetches a web page or JSON file
and adds the repos it names: in JSON, `owner/repo` in a `repo`, `repository` or
`full_name` field (a GitHub repo), and anywhere, links to a repo's front page on
GitHub, GitLab, Codeberg or Bitbucket (not to a file, release or user page). Lists the
page keeps of repos it rejects or warns about (`ignored`, `flagged`, `blocked`, `spam`,
`malware` and the like) are never taken, and `URL#efforts,tools` takes repos only from
those top-level lists. On a self-hosted Gitea or Forgejo site, give its front page or
`/explore/repos` (a `?q=` search there counts) to take every public repo on the site, or
`/<owner>` for one user's or organization's: these are read from the site's API, so
every page of the list counts. Each one is checked with the host first, so deleted repos are
skipped. Put the address in `REPO_SOURCES` to do this before every hourly sync: that
step runs as root (`ExecStartPre=+` in the service, since `repos.txt` is root's), adds
at most `SOURCE_MAX_NEW` a run, logs only what's new, and notes the source above the
lines it adds. A repo you comment out in `repos.txt` stays out; one you delete comes
back while the page names it. To keep a repo, an owner or a whole site out for good,
block it (`gitreflector-admin block`, see Admin). The page decides what you mirror, so only list sources
you trust, and try `gitreflector-add -n --from URL` first.

**Trim as you go (`--trim`), when space is short:** before cloning a new repo,
`gitreflector-add` asks its host for its branches. If its default branch's newest
commit is already in a mirror here that is still fetched (looked up in the tree
build's hub, which sees every mirror), the repo is a copy: its branches and tags are
fetched into that mirror under `refs/forks/<owner>/<repo>/`, which downloads only the
commits it doesn't have, and no folder is made for it. It's put on record as if
`trim` had retired it: commented out in `repos.txt` and in `moved.txt`, and its
addresses here lead to the copy kept. Repos with work of their own are added and
cloned as usual. Copies whose commits were rebased (other hashes) can't be told apart
before cloning; `AUTO_TRIM=1` retires those after the next build. With `AUTO_TRIM=1`,
`REPO_SOURCES` trims as it goes too.

### Admin

`gitreflector-admin` does the jobs that would otherwise mean editing files by hand:

```sh
sudo gitreflector-admin categories                       # each category and how many repos it has
sudo gitreflector-admin categories add tools "Asset & file tools" 🧰   # a new category
sudo gitreflector-admin categories up tools 2             # move a category 2 places up the pages
sudo gitreflector-admin categories down tools             # ... or 1 place down
sudo gitreflector-admin categories top tools              # ... or to the top (or bottom)
sudo gitreflector-admin categories auto                  # a category for each repo in none, and why
sudo gitreflector-admin categories auto --apply          # ... write them into categories.txt (or --pick)
sudo gitreflector-admin categories import -n ~/categories.txt   # what a new categories.txt would change
sudo gitreflector-admin categories import ~/categories.txt      # ... put it in place (- reads stdin)
sudo gitreflector-admin move tools owner/repo owner/other   # put repos in a category
sudo gitreflector-admin unsorted                         # repos in no category (they show under Other)
sudo gitreflector-admin check                            # problems in the lists
sudo gitreflector-admin check --online                   # ... and ask each host for each repo
sudo gitreflector-admin banner "Maintenance tonight at 22:00 UTC" --warning --link https://example.com/status
sudo gitreflector-admin banner --clear
sudo gitreflector-admin trim                             # repos that are copies of another
sudo gitreflector-admin trim --apply                     # ... fold them into one and retire the rest
sudo gitreflector-admin trim --pick                      # ... choosing yourself which copy to keep
sudo gitreflector-admin block                            # what is blocked, when and why
sudo gitreflector-admin block -c malware                 # ... only one category
sudo gitreflector-admin block owner/repo https://example.com/someone -c spam -m "SEO pages"   # never mirror these
sudo gitreflector-admin block --remove -n owner/repo -c empty   # ... and delete it from disk: what would go
sudo gitreflector-admin block --remove owner/repo -c empty      # ... delete it for good (asks first)
sudo gitreflector-admin block --remove -n -f ~/bad-repos.txt    # every repo in a file (- reads stdin)
sudo gitreflector-admin unblock owner/repo               # ... allow it again
sudo gitreflector-admin config AUTO_TRIM on              # change a setting (see Settings)
```

- **Categories:** edits `categories.txt` in place, keeping its comments. `categories` lists
  them numbered in page order. `up`, `down`, `top` and `bottom` move a whole category, with
  its repos and the comment lines right above its heading. A repo listed in two categories
  belongs to the first one, so moving a category can change where it shows (`check` lists
  those). The tree view and cgit show the change after the next hourly build.
- **Auto:** `categories auto` suggests a category for each repo in none (or under
  `[other]`), with the reason. It offers the ones the hourly build already shows in a
  category because of their forks and copies, so they stay there for good, and also
  name matches: a repo whose name has a category's key, or the name of a repo in it, as
  a word (`xcl-layer` for `[xcl]`). Name matches are only suggested, never placed on
  their own, and a name that fits two categories isn't suggested. `--apply` writes them
  all in; `--pick` asks for each (y, n, or another category's key).
- **Import:** `categories import FILE` replaces `categories.txt` with a file you wrote
  elsewhere. It checks the file first and changes nothing if a line would be ignored, a
  repo comes before the first category, a key is used twice or there is no category at all.
  Repo addresses are written as `owner/repo`, and Windows line endings and a BOM are
  dropped. It shows what changes (categories added, dropped or relabelled, repos moved),
  keeps the old file as `categories.txt.<date>.bak`, then regroups cgit at once
  (`gitreflector-tree --sections`) and empties its page cache. The tree view follows at the
  next hourly build. `-n` only shows what would change; `--no-regroup` leaves cgit to that
  build too.
- **Check** finds what would make the sync or the build go wrong: addresses it can't
  read, a repo listed twice or from two hosts (they would share one mirror folder),
  category lines it ignores, repos in two categories, and repos in a category but not in
  the list. It also notes repos gone upstream and mirrors no longer in the list. It exits
  1 when it finds a problem, so it can run from a monitoring job.
- **Block:** keeps repos out for good, in `/etc/gitreflector/blocklist.txt`.
  `gitreflector-add` refuses a blocked repo however it comes: typed, from a file, `--from`
  or `REPO_SOURCES`, and the sync skips one that is still in `repos.txt`. An entry is
  `owner/repo` (that repo on any git host), `owner/*`, or an address:
  `https://host/owner/repo`, `https://host/owner` (all of that owner's repos there) or
  `https://host` (everything on that host); `*` matches anything. Repos already in
  `repos.txt` that an entry covers are commented out (`# blocked <date>`), so they stop
  being fetched; their mirrors stay as they are, nothing is deleted. `-n` shows what it
  would do. `unblock` takes the entry out again; a repo it froze stays commented out
  until you remove the `#`. `check` reports blocked repos that are still listed.
  - Each line records the site, owner, repo, full address (`-` where it isn't known),
    category, time (UTC) and a comment:
    `* | ArcherEsteem | * | - | malware | 2026-12-08T05:10Z | GTA 6 "PC port" lure`.
    `-c` sets the category: `malware` (lures, fake downloads), `empty`, `placeholder`,
    `spam`, `duplicate`, `off-topic`, `legal` (DMCA and the like) or `other`, the default
    (`block --categories` lists them). `-m` is the comment. The time is filled in for you.
    You can edit the file by hand; `check` names lines it can't read.
  - `-f FILE` blocks every repo in a file (`-` for stdin), with `-n` and `--remove` as
    usual. Each line has one or more entries, then optionally a category word and
    `# why`, which win over `-c` and `-m`: `ArcherEsteem/* malware # GTA 6 lure`. Lines
    starting with `#` and blank lines are skipped, and a line split by `|` is read like a
    line of `blocklist.txt`, so another server's list can be read in. A line it can't read
    stops it before anything changes.
  - The list is public: every change copies it to `/blocklist.txt` on the site, so anyone
    can see what is left out and why. Don't put in a comment what shouldn't be seen.
  - Older lines that are only an entry still work. `update.sh` runs `block --migrate`,
    which rewrites them with all the fields (category `other`, the date from their
    `# blocked` note; the old file is kept as `blocklist.txt.bak`) and publishes the list.
- **Block and delete (`block --remove`):** for what must not stay on the server at all.
  Besides blocking, it deletes each repo the entries cover, for good:
  - its mirror and wiki, folders a failed fetch left, and copies in `.attic/`;
  - its repo archive (releases, issues, forks);
  - branches of it that `trim` kept in another mirror (`refs/forks/<owner>/<repo>/`), and
    then the objects only they used, so the data is really gone from that mirror too;
  - its lines in `categories.txt` and `moved.txt` (redirects are written again), its log
    lines and state, and cgit's page cache.

  It lists every folder with its size first and asks you to type `yes` (`--yes` skips the
  question, `-n` only shows the list), and won't run during the hourly sync. A repo that
  was retired into one being deleted goes with it. The tree view drops it at its next
  hourly build. The torrent snapshot keeps it until a new one is made
  (`sudo -u gitreflector FORCE_TORRENT=1 gitreflector-torrent`), since its files are hard
  links to the mirror's; torrents already published can't be changed.
- **Banner:** a note across the top of the homepage, tree view, timeline, contributors
  and archive, shown at once (`/torrents/banner.json`). `--warning` shows it in red. A
  visitor can hide it; a new banner shows again. It isn't shown in cgit.
- **Trim:** finds repos the tree view marks as the same as another, or a copy of one
  (everything on their main line is in a bigger one), and keeps one copy of each: the
  one still fetched with the most commits, then the most branches. Without `--apply` it
  only shows what it would do. With it, for each other copy it:
  1. fetches all its branches and tags into the kept mirror, under
     `refs/forks/<owner>/<repo>/`, and checks that every one arrived (it stops for that
     repo if not), so no commit is lost;
  2. comments its line out in `repos.txt` (with a note) and takes it out of `categories.txt`;
  3. moves its folder to `<MIRROR_ROOT>/.attic/`, which cgit, the tree view and the torrent
     skip. Delete that folder yourself to free the space;
  4. records it in `/etc/gitreflector/moved.txt`, from which it writes
     `/etc/nginx/gitreflector-moved.inc`, runs `nginx -t` and reloads nginx. The retired
     repo's cgit pages and clone address then redirect to the kept copy, and tree view
     links to it open the kept copy.

  With `--pick` you choose the copy to keep in each group yourself (or skip the group).
  Each copy lists what speaks for it and against it, where that sets it apart from the
  others:
  - for: it's the original (the others are forks of it on GitHub), it has the newest
    commit, the oldest first commit, the most commits, branches or stars, it was made or
    pushed to first or last on its git host, it was mirrored here first, it's in a
    category, it has a description, it's still fetched;
  - against: it's a fork, it's archived or gone from its git host, it's no longer in
    `repos.txt`, it has fewer commits than another copy.

  What the git host says (fork, stars, dates) comes from the repo archive, so it's there
  only for GitHub repos that `gitreflector-github` has saved. Nothing changes until you
  answer yes at the end. If you keep a copy with fewer commits than another, those
  commits are still kept in it under `refs/forks/`, but cgit and the tree view show only
  its own branches.

  Forks with work of their own are left alone. It won't run while the hourly sync does.

  With `AUTO_TRIM=1` in `config.env`, the hourly service runs `trim --auto` after the
  tree build. It looks only at repos `gitreflector-add` added since (by hand or from
  `REPO_SOURCES`, noted in `STATE_DIR/trim-pending`): a new repo that is the same as, or a
  copy of, a repo that was already here and is still fetched is retired into it, the same
  way as above. It never retires a repo that was here before. Where a new repo is the
  bigger copy, or only copies of other new repos or of frozen mirrors hold it, it leaves
  both and says so in the log: choose with `trim --pick`. A new repo not in a build after
  a week is no longer watched.

  To undo one, move its folder back from the attic, uncomment its line, delete its line
  in `moved.txt` and run `sudo gitreflector-admin trim --redirects`.

### Doctor

`sudo gitreflector-doctor` checks the whole install and prints a line per check, with a
hint under each warning or problem; `-q` shows only those. It only reads, never changes
anything, and exits 1 when something is wrong (so it can run from a monitoring job).
It looks at:

- **Settings:** `config.env`, `DOMAIN`, the repo list, settings newer than your
  `config.env` (at their defaults), and whether the homepage shows `SITE_TITLE`,
  `SITE_SUBTITLE` and the donation addresses as `config.env` has them
- **Programs:** git (2.32+), Python (3.9+), the OS release (as `tools/check-os.sh`), curl,
  nginx, mktorrent, cgit, git-reflector's own commands and the templates
  `gitreflector-admin config` uses
- **User and folders:** the `gitreflector` user can write every folder, mirrors and
  snapshots share a filesystem (and one mount in the service's `ReadWritePaths=`), and
  every mirror file belongs to the service, so snapshots can hard-link it
- **Disk:** free space against `DISK_ALERT_PERCENT`, `MIN_FREE_PERCENT` and
  `MIN_FREE_MB`, half-built or set-aside repos, stray copies such as `mirrors.partial`,
  copies `trim` retired to `.attic/` (folder sizes show their progress in a terminal and give up after 2 minutes there, 10 seconds elsewhere; `DOCTOR_DU_SECONDS` sets the limit)
- **Service:** the units have every step `update.sh` adds (`REPO_SOURCES`, the repo
  archive, the tree view, `AUTO_TRIM`, the self-update, `gitreflector-publish.service`),
  the timer is on, how the last sync, publish run and self-update went, a run stuck for hours, error lines in the last day's log
- **Last sync:** how long ago it finished and how many repos failed, the homepage's sync
  panel (`status.json`), the tree view and the latest torrent
- **Lists:** `gitreflector-admin check` (bad lines, repos listed twice, blocked repos
  still fetched, `categories.txt` mistakes), the blocklist by category (older lines with no
  category, and whether `/blocklist.txt` is published and current), redirects for retired repos, mirrors not yet
  grouped by category in cgit, wikis still hidden from cgit, the site banner
- **Repo archive:** the GitHub token
- **Web:** nginx is running and its config is valid, cgit reads the mirrors, the main
  pages answer, `/archive/` and the canary among them (asked of this machine, so DNS
  doesn't matter; port 80 in the Docker image), the TLS certificate's expiry, and that a
  request for an unknown name or the bare IP address gets no answer and no certificate
  naming the site (the catch-all from `tools/install-default-server.sh`). With several
  domains, every `<domain>` and `git.<domain>` answers, and each has a TLS certificate
  that names it and is in date (a `--no-cert` domain is asked over plain HTTP)
- **Homepage:** every domain has its own page, written since the last update; nginx
  serves it with `Cache-Control: no-cache`; and what visitors get through DNS and
  Cloudflare is that same page (each page names its version in a
  `<meta name="gitreflector-page">` tag), with a hint to purge Cloudflare's cache if not;
  and that Cloudflare's Rocket Loader isn't rewriting the page's script
- **Security:** nginx's version hidden, the security headers and HSTS (on every name,
  with several domains), every homepage's Content-Security-Policy, plain HTTP sending
  visitors on to HTTPS (on every name with a certificate), TLS 1.0 and 1.1
  refused; behind Cloudflare, visitors' own addresses, the firewall loaded and how old
  Cloudflare's address list is; the sandboxes for the hourly job and fcgiwrap
- **Warrant canary:** signed, due within a week or overdue, its key beside it, copies
  left in its old place
- **SELinux** (Fedora, RHEL): today's denials for nginx, cgit and git
