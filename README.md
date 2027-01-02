# git-reflector

A minimal, read-only mirror of public repositories from any git host.

- **Hourly sync** of every repo in `repos.txt`: branches, tags, every pull request's
  commits and the wiki, many repos at once, fetching only the ones that changed
- **Nothing is lost:** branches force-pushed over or deleted upstream keep their old
  version (`refs/archive/`), and repos deleted or taken down upstream are kept and
  rechecked daily
- **cgit** web viewer and read-only **`git clone`** over HTTPS, served by **nginx**
- **Homepage** with live stats and a sync panel, plus **RSS feeds** of repo updates and
  torrent snapshots
- **Torrent snapshot** of every repo every 24 hours, hard-linked to the mirrors, with an
  HTTP **web seed**, that clients can **update in place**
- **Tree view** (`/tree/`): every project's history side by side as a list, a zoomable
  tree, a timeline and a contributors table, with forks and merges between projects
- **Repo archive** (`/archive/`): release files, issues, pull request discussions and
  forks, kept after the host loses them (from GitHub, Forgejo and Gitea, Codeberg included)
- **Backups** (optional, off by default): the mirrors, repo archive and settings to a
  [restic](https://restic.net/) repository every few hours
- **Stats page** (`/stats/`): repo counts, sizes, blocked repos, owners and git hosts, the latest commit, repos added and
  removed most recently, the last sync and the busiest repos, with charts of new commits
  per day, failed repos per sync, repo count, size, and blocked repos and owners over the last 7 days (`STATS_CHART_DAYS`), how recent each
  repo's newest commit is and how big the repos are

There is no database and no build step. Only nginx runs all the time; everything else
is systemd oneshots: the hourly sync (`gitreflector.service`), then the repo archive,
tree view and stats (`gitreflector-publish.service`), and once a day the torrent
(`gitreflector-torrent.service`). The last two run beside the next sync instead of
holding it up, and so does the optional backup (`gitreflector-backup.service`).

> **100% vibecoded.** Every line of git-reflector, its code, pages and docs, was written
> by an AI (Claude) from plain-language requests. Read it before you trust it with
> anything that matters.

The project is called git-reflector. Its commands, service, system user and paths keep
the short form `gitreflector` (`gitreflector-sync`, `gitreflector.service`,
`/etc/gitreflector/`), so existing installs carry on unchanged.

**Contents:** [Install](#install) · [What you get](#what-you-get) ·
[Settings](#settings) · [Admin commands](#admin-commands) · [How it works](#how-it-works) ·
[Warrant canary and `/.well-known/`](#warrant-canary-and-well-known) · [Layout](#layout) ·
[Changelog](CHANGELOG.md)

## Install

### Requirements

Linux with systemd: Debian 12+, Ubuntu 22.04+, Fedora 38+, or RHEL, Alma, Rocky or
CentOS Stream 9+ (with EPEL). openSUSE (Leap 16+, Tumbleweed) and Arch are meant to work
too. Setup checks the release first and stops, before installing anything, on one too
old (it needs fcgiwrap and cgit packages, git 2.32+ and Python 3.9+). Another
distribution gets a warning and setup carries on. Or use [Docker](#docker).

### Quick start

```sh
git clone https://github.com/EpicKitten/git-reflector && cd git-reflector
sudo ./onboard.sh
```

`onboard.sh` puts the homepage on your main domain (`example.com`) and the repo browser,
cgit, on its `git.` subdomain (`git.example.com`), so point the DNS of both at the server
first. Answer no when it asks about cgit to keep everything on one name, with cgit at
`/repos/`; an existing one-name install stays that way unless you say yes.

It asks for the domain, title and main settings, writes them into
`config.env`, runs setup, adds the repos and GitHub token you give it, gets a Let's
Encrypt certificate with certbot if you want one (sending plain HTTP on to HTTPS),
behind Cloudflare offers to let only Cloudflare in, runs the doctor and starts the first
sync.

Or by hand:

```sh
nano config.env    # set DOMAIN at minimum
nano repos.txt     # your upstream URLs
sudo ./setup.sh
sudo systemctl start --no-block gitreflector.service; journalctl -fu gitreflector
```

By hand, everything starts on one name, with cgit at `/repos/`. To move cgit to
`git.<domain>`, run `sudo tools/split-domains.sh <domain>` afterwards (see
[Several domains](#several-domains), which works for one domain too).

`setup.sh` is the one installer for every Linux system (`setup-debian.sh` and
`setup-fedora.sh` still work and run it). It installs packages with the system's own
package manager (apt, dnf or yum, pacman, zypper), finds where they put cgit,
git-http-backend and fcgiwrap's socket, writes the nginx site where that system reads
sites from, labels folders for SELinux when it is on, and opens ports 80 and 443 in
firewalld or ufw when one is running. With no supported package manager, install git,
nginx, fcgiwrap, cgit, mktorrent, Python 3 (with Pygments and Python-Markdown) and curl yourself and run
`sudo GITREFLECTOR_SKIP_PACKAGES=1 ./setup.sh`.

Run the scripts from the checkout. The server's own lists live in `/etc/gitreflector/`
(`repos.txt`, `categories.txt`, `milestones.txt`, `news.txt`); setup and updates never
overwrite them.

### GitHub token (recommended)

The [repo archive](#repo-archive) uses GitHub's API, which allows 60 requests an hour
without a token (a first pass over hundreds of repos takes days) and 5000 with one.
Create a fine-grained token (GitHub Settings → Developer settings → Personal access
tokens) with public-repository read access and nothing else, then:

```sh
sudo install -m 640 -o root -g gitreflector /dev/null /etc/gitreflector/github-token
sudo nano /etc/gitreflector/github-token     # paste the token, save
```

### Forgejo and Gitea tokens (optional)

Forgejo and Gitea sites need no token, but some limit how much can be read without one and
answer 429 (too many requests). Make a token on the site (Settings → Applications) with
`read:repository` and `read:issue`, limited to public repositories: whatever a token can
read is mirrored in public. Then:

```sh
sudo gitreflector-admin token git.example.org            # add its token, or replace it (asks for it)
sudo gitreflector-admin token git.example.org --add      # one more token for it
sudo gitreflector-admin token --sources                  # each site in REPO_SOURCES without one
sudo gitreflector-admin token                            # which sites have one
sudo gitreflector-admin token git.example.org --remove   # all of them; --remove 2 for only the second
```

It tries a token before saving it. Scripts can send one on standard input. The tokens are in
`/etc/gitreflector/forge-tokens`, a line per token, which can be edited by hand too:

```
# host            token
git.example.org   0123456789abcdef
codeberg.org      fedcba9876543210
```

When one token isn't enough and a site still answers 429, give it more with `--add`: a line
each, with the same host. Requests are spread over them. One that is answered 429 is left
alone for a while (as long as the site says, or five minutes) and the request is made again
with the next. This helps only where the site counts requests per token or per account; for
the latter the tokens must be from different accounts. Check that the site's rules allow it.

A `FAIL` line in the log ends with the token that was used, by its number and its line in the
file, never the token itself: `[token 2 of 3 for git.example.org, line 7 of
/etc/gitreflector/forge-tokens]`. With several tokens and a 429, that is the last one tried:
the others were limited too. A 429 without any token says `[sent without a token]`.

The sync, the repo archive and `gitreflector-add` (`REPO_SOURCES` too) send each token to its own site only, over
HTTPS (write `http://host` for a site without it). Each is tried first: when a site refuses
one, the log says so and the run goes on without it. `gitreflector-doctor` tries them too.
Release files and renamed repos (whose old
address redirects) are fetched without a token. A site that limits by address rather than by
account answers 429 all the same; a lower `SYNC_JOBS` helps there. Fetching with a token
needs git 2.31 or newer.

### Security

Setup and every update run `tools/install-security.sh`, which adds this without touching
anything you set yourself (and takes back whatever nginx rejects):

- **Security headers** on every page (`/etc/nginx/gitreflector-security.inc`): nginx's
  version hidden, `nosniff`, `X-Frame-Options` and a `Referrer-Policy`, and a
  Content-Security-Policy that lets cgit's pages load scripts, styles and images only
  from this site, so nothing in a mirrored repo can run there (a `logo=` or header in
  `/etc/cgitrc` that loads from another site won't show). The tree view,
  stats, archive and downloads have their own, stricter Content-Security-Policy, and
  the homepage's allows only its own script and style (by their SHA-256).
- **The homepage is never cached** (`/etc/nginx/gitreflector-home.inc`,
  `Cache-Control: no-cache, no-transform`), so every domain shows the page the last
  update wrote. Its script is marked so Cloudflare's Rocket Loader leaves it alone;
  turn Rocket Loader off in every zone anyway.
- **HSTS is off by default.** Set `HSTS_MAX_AGE` (`31536000` is a year) with
  `SCHEME=https` only once HTTPS is there to stay.
- **Crawlers:** `/robots.txt` asks every crawler to stay out, but not all of them
  listen, and AI crawlers can send so many requests that cgit stops answering.
  `BLOCK_AI_CRAWLERS=1` turns away the crawlers that gather pages for AI companies
  (Meta's, OpenAI's, Anthropic's, ByteDance's, Amazon's, Common Crawl and others) with
  403; search engines still get in. `BLOCK_CRAWLERS=1` turns away every crawler on the
  list, search engines, SEO tools and web archives included, so the site drops out of
  search results; add `ALLOW_ARCHIVE_CRAWLERS=1` to still let in web archives' crawlers
  (the Internet Archive's Wayback Machine, ArchiveTeam, Arquivo.pt, the BnF), so the
  site can still be saved there. All three are off by default. Crawlers are known by the name in their
  User-Agent (the lists are in `tools/crawlers-inc.sh`); `/robots.txt` stays open to
  them, and fetches a person asks for, such as link previews, aren't blocked.
  `gitreflector-doctor` warns when AI crawlers make a quarter or more of the traffic.
- **Anubis (optional, off by default):** crawlers that pretend to be a browser get past
  the lists above. [Anubis](https://anubis.techaro.lol) stops most of them: each new
  browser solves a small proof-of-work in JavaScript before it gets cgit's pages, cheap
  for a person and costly for a crawler fetching thousands of pages, and the AI crawlers
  it knows are turned away. Programs that don't claim to be a browser (git, curl) go
  straight through, and only cgit's pages are behind it: clones, downloads, the
  homepage, the tree view and the stats are not. Visitors with JavaScript off can't get
  past the challenge to cgit's pages. To turn it on, install Anubis's package from
  [its releases](https://github.com/TecharoHQ/anubis/releases) (`sudo apt install
  ./anubis_<version>_amd64.deb` or `sudo dnf install ./anubis-<version>-1.x86_64.rpm`),
  then:

  ```sh
  sudo gitreflector-admin config ANUBIS on
  sudo tools/install-anubis.sh       # or wait for the next update
  ```

  It runs as `anubis@gitreflector.service` on `127.0.0.1:8923` (`ANUBIS_PORT`), and
  nginx asks it about each request to cgit (`/etc/nginx/gitreflector-anubis*.inc`). Its
  bot policy is `/etc/anubis/gitreflector.botPolicies.yaml`, Anubis's default, which
  you can edit; it is kept. Web archives' crawlers skip the challenge, so the site can
  still be saved there (`ANUBIS_ALLOW_ARCHIVES=1`, the default): the Internet Archive
  and Arquivo.pt by their addresses, ArchiveTeam, the BnF and other heritrix crawlers by
  name. Their rules are in `/etc/anubis/gitreflector.archives.yaml`, imported before
  Anubis's own rules, so none of them turns the archives away; `ANUBIS_ARCHIVES_FIRST=0`
  imports them last instead, so Anubis's deny rules still apply to them. If Anubis doesn't
  answer, a browser isn't sent to the challenge or git stops getting cgit's pages,
  `install-anubis.sh` says so and stops, and so does an update by hand
  (`sudo ./update.sh --ignore-anubis` goes on). An automatic update does the rest and
  then fails. Anubis is never turned off for you, so cgit's pages may give errors until it
  is fixed; `ANUBIS=0` turns it off. Behind Cloudflare, set `BEHIND_CLOUDFLARE=1`:
  Anubis is suspicious of the headers Cloudflare adds to every request, and would give
  every visitor a much harder challenge, which takes phones seconds. With the setting on,
  nginx doesn't pass those headers to Anubis. On SELinux, nginx
  may need `setsebool -P httpd_can_network_connect 1` to reach it. The Docker image
  doesn't include it.
- **HTTP to HTTPS:** `certbot --nginx --redirect` (what `onboard.sh` uses). Behind
  Cloudflare, turn on Always Use HTTPS there instead.
- **Sandboxing:** fcgiwrap, which runs cgit and git-http-backend, gets a systemd drop-in
  that leaves the system read-only to it except cgit's cache, with no network and no new
  privileges (taken out again at once if cgit or clones stop answering). The sync, publish
  and torrent services are sandboxed too.
- **Requests for other names:** `tools/install-default-server.sh` makes nginx refuse any
  name it doesn't serve, the bare IP address included, before sending a certificate, so
  scanners can't tie the server's address to the domain. A name not in a `server_name`
  (say `www.<domain>`) stops working until you add it. Run it again after certbot adds
  port 443. The Docker image doesn't use this.
- **TLS 1.0 and 1.1** are already refused by the OpenSSL the supported systems ship.

**Behind Cloudflare,** set `BEHIND_CLOUDFLARE=1` (or answer yes in `onboard.sh`). nginx
then logs and rate-limits visitors by their own address (`CF-Connecting-IP`) instead of
Cloudflare's. To let only Cloudflare reach ports 80 and 443:

```sh
sudo tools/cloudflare.sh firewall on    # only Cloudflare reaches ports 80 and 443
sudo tools/cloudflare.sh status
sudo tools/cloudflare.sh firewall off   # everyone again
```

The firewall is its own nftables table (`inet gitreflector`) and touches no other port,
so SSH and ufw or firewalld are untouched. `gitreflector-firewall.service` loads it at
boot and `gitreflector-cloudflare.timer` refreshes Cloudflare's address list daily. It
won't turn on while the domain's DNS points anywhere but Cloudflare (`--force`
overrides). If something flushes nftables, run `systemctl restart gitreflector-firewall`;
the doctor notices.

### Updating

```sh
sudo ./update.sh             # from the checkout
sudo ./update.sh --refresh   # ... then empty cgit's cache and rebuild the site in the background
sudo ./update.sh --ignore-anubis   # go on when Anubis has a problem, instead of stopping there
```

An update pulls, reinstalls scripts, pages and settings, and swaps in new tree view pages
over the data already built; nothing is rebuilt, and the next hourly run updates the data.
`--refresh` also starts a full run with the tree view, timeline and contributors rebuilt
from scratch. What each update brings is in [CHANGELOG.md](CHANGELOG.md).

In a terminal, a line under the output shows the step, how long it has taken and the
command it is waiting for, so a slow step can be told from a stuck one.

**Automatic updates** (`AUTO_UPDATE=1`, the default): `gitreflector-update.service` runs
`update.sh --auto` as root before every hourly sync. Only when the repository has new
commits does it fast-forward and reinstall. It never overwrites local commits or edits
in the checkout, waits for the next hour if a sync from an earlier one is still running,
and if it fails the sync runs anyway with what is installed. See what it did with
`journalctl -u gitreflector-update`.

The checkout's owner must be able to fetch without a password (nothing for a public
repository; a read-only deploy key or stored token for a private one). Anyone who can
push to that repository can change what runs on the server as root: keep push access to
people you trust, or set `AUTO_UPDATE=0`.

An install older than the tree view or stats page: `sudo tools/install-tree.sh` brings
it up to date (config, nginx locations, service steps, homepage) without re-running
setup, which would drop certbot's lines from the nginx config.

### Docker

`docker/` builds one image that runs everything a server has: nginx, cgit and clones
through fcgiwrap, the hourly steps (from a small timer in the start script, a few minutes
past every hour and once at start) and, with `SEED_WITH_TRANSMISSION=1`, transmission.

```sh
nano docker/docker-compose.yml          # DOMAIN, SCHEME, ports
docker compose -f docker/docker-compose.yml up -d --build
docker compose -f docker/docker-compose.yml logs -f      # the hourly runs log here
```

Without compose (the same hardening as the example):

```sh
docker build -f docker/Dockerfile -t gitreflector .
docker run -d --name gitreflector --restart unless-stopped -p 80:80 \
  -e DOMAIN=example.com -e SCHEME=https \
  -v gitreflector_config:/etc/gitreflector -v gitreflector_data:/srv \
  -v gitreflector_state:/var/lib/gitreflector \
  --read-only --tmpfs /run:mode=1777,size=16m --tmpfs /tmp:mode=1777,size=512m \
  --cap-drop ALL --security-opt no-new-privileges:true \
  --sysctl net.ipv4.ip_unprivileged_port_start=0 gitreflector
```

- **Settings:** the first start writes `config.env` into the config volume, with
  `AUTO_UPDATE=0`. Any setting can also be an environment variable, which wins over the
  file. The example lists are copied in only when missing.
- **Volumes:** `/etc/gitreflector` (settings, lists), `/srv` (mirrors, snapshots, web
  files, archive) and `/var/lib/gitreflector` (state, cgit's cache). The paths in
  `config.env` must stay inside them; everything else is read-only.
- **Commands:** `docker exec gitreflector gitreflector-add <url>` (or `-admin`,
  `-doctor`), without `sudo`. `docker exec gitreflector gitreflector-run` runs the hourly
  steps now; `--now` asks the timer to.
- **GitHub token:** `github-token` in the config volume, or a Docker secret with
  `GITHUB_TOKEN_FILE=/run/secrets/github_token` (see the compose file). Forgejo and Gitea
  tokens work the same way: `forge-tokens`, or `FORGE_TOKEN_FILE`.
- **TLS:** the container serves plain HTTP on port 80. Put a TLS proxy in front and set
  `SCHEME=https`.
- **Seeding:** `SEED_WITH_TRANSMISSION=1`, and publish port 51413 TCP and UDP.
- **Hardening:** runs as `gitreflector` (uid 10001, `--build-arg GITREFLECTOR_UID=`),
  no capabilities, `no-new-privileges`, read-only root, pinned Debian 13 slim base, and
  a health check of the homepage and cgit.
- **Not in the image:** self-update, several domains and certbot.

**Upgrading:** `git pull && docker compose -f docker/docker-compose.yml up -d --build`.
Volumes are kept and `config.env` is never rewritten; new settings use their defaults.

**Backups:** stop the container, then tar each volume (one tar of `/srv` keeps the
snapshots hard-linked):

```sh
docker compose -f docker/docker-compose.yml stop
for v in config data state; do
  docker run --rm -v gitreflector_$v:/v:ro -v "$PWD":/backup debian:trixie-slim \
    tar -C /v -czf /backup/gitreflector-$v.tar.gz .
done
docker compose -f docker/docker-compose.yml start
```

To restore, or to move a server's install into Docker (with the default paths), unpack
into new volumes and give the files to uid 10001:

```sh
docker run --rm -v gitreflector_data:/v -v "$PWD":/backup debian:trixie-slim \
  sh -c 'tar -C /v -xzf /backup/gitreflector-data.tar.gz && chown -R 10001:10001 /v'
```

### Several domains

One server can show the same mirrors on several domains: each gets its own homepage,
and cgit moves to its `git.` subdomain (old `<domain>/repos/...` links redirect there).
The site's other pages (`/tree/`, `/timeline/`, `/contributors/`, `/stats/`, `/archive/`,
and the `/torrents/` and `/snapshots/` listings) are on `<domain>` too, and
`git.<domain>` sends visitors there. Clones (`/git/`), torrent and snapshot files, the
feeds and the text lists work on every name.

For each domain, first:

1. **DNS** for `<domain>` and `git.<domain>` pointing at this server.
2. **A certificate** covering both (`*.<domain>, <domain>`), at
   `/etc/pki/tls/certs/<domain>.pem` and `/etc/pki/tls/private/<domain>.key`. A
   Cloudflare origin certificate works (SSL/TLS mode Full (strict)). One from certbot is
   found where certbot keeps it: `sudo certbot certonly --nginx --cert-name <domain> -d
   <domain> -d git.<domain> --deploy-hook "systemctl reload nginx"`. The first domain
   can keep the certificate already in the nginx config. Without one yet,
   `--no-cert <domain>` serves that domain over plain HTTP (Cloudflare mode Flexible)
   until you run the script again. With `SCHEME=http` and no certificate for any domain,
   the links are plain HTTP too.

   Or add `--certbot` and the script gets the missing ones: Let's Encrypt certificates,
   verified through Cloudflare's DNS, so they work behind Cloudflare's proxy. It installs
   certbot and its Cloudflare plugin if needed, and asks once for an API token with
   Zone:DNS:Edit on those zones, kept in `/etc/gitreflector/cloudflare.ini` (root only).
   certbot renews them with it. (certbot can't make Cloudflare origin certificates.)

Then, main domain first:

```sh
sudo tools/split-domains.sh example.com example.org
```

It backs up the nginx config and `/etc/cgitrc`, restores them if `nginx -t` fails, and
prints the commands to undo it. It also sets `DOMAIN` to the main domain and `CGIT_URL`
to `https://git.<main domain>/` in `/etc/gitreflector/config.env`, for the feeds, the
torrent's own address and the pages' links to cgit. Every domain is a web seed in the
torrents, and the links to cgit on the tree view, stats and archive pages go to the
`git.` subdomain of the domain the visitor is on.

To add a domain later, name only the new one. The others stay as they are, including
any still on plain HTTP:

```sh
sudo tools/split-domains.sh --add example.net
```

`--certbot` and `--no-cert` work with it. To drop a domain or change the main one, run the
script again with the whole new list.

Updates and re-running `setup.sh` keep the layout: they write one homepage per domain,
leave the nginx config alone (`update.sh` only adds the redirects from `git.<domain>` to
the pages, `tools/git-pages.sh`, where they are missing), and put back each `git.<domain>`'s cgit title, Home link
and logo link (`tools/cgit-sites.sh`) if `/etc/cgitrc` was written for one site.

### Moving to a new computer

`tools/move-server.sh` copies the whole install over SSH, to the same paths, keeping the
snapshots hard-linked. The old server keeps serving until DNS moves.

```sh
# New computer: with the old config.env in the checkout
sudo ./setup.sh && sudo systemctl disable --now gitreflector.timer
# Old server: copy (slow, can be re-run), then final (stops the hourly runs, copies the rest)
sudo tools/move-server.sh copy newhost
sudo tools/move-server.sh final newhost
# New computer: install the checkout over the copy, turn the hourly runs on, run the doctor
sudo tools/move-server.sh finish
```

Then point DNS at the new computer (and run certbot again, or the `split-domains.sh`
command `finish` prints). SSH runs as the user who ran `sudo`; the new computer must
accept them as root, or let them run rsync with sudo without a password. The script
refuses to copy to itself, to a computer without git-reflector, or to one whose hourly
runs are on.

To log in with a key file, such as the `.pem` a cloud host gives you, add `-i` to `copy` and
`final`. The file must belong to the user who ran `sudo`, with `chmod 600`:

```sh
sudo tools/move-server.sh copy -i ~/newhost.pem ubuntu@newhost
```

**A smaller move:** add `--skip-fetchable` to leave out the repos the new computer can fetch
again by itself:

```sh
sudo tools/move-server.sh copy --skip-fetchable newhost
sudo tools/move-server.sh final --skip-fetchable newhost
# New computer, after finish and the first sync: which repos it doesn't have yet
sudo tools/move-server.sh missing
```

It asks every git host first. A repo is left out only when everything in the mirror is still
there. Repos that are gone, blocked or no longer in `repos.txt`, and repos with branches or
tags that upstream rewrote or deleted, are copied whole, as is anything that can't be checked.
The repo archive (issues, release files) and the tree view are copied as usual. The torrent
snapshots are not, since they hold every repo: the new computer makes a new one, and old
torrents lose their web seed.

Keep the old server until `missing` lists nothing, as a repo can disappear from its host before
the new computer has fetched it. The updates feed lists each repo fetched again as newly
backed up.

### Cloning the server

`tools/clone-server.sh` makes one server into two, like a cell dividing: a twin with the same
mirrors, repo archive, lists, settings and history, and both keep running. The new computer
only needs a fresh Linux with SSH; git-reflector is installed there too.

```sh
# On this server: a twin of the same site, or one with an address of its own
sudo tools/clone-server.sh root@newhost
sudo tools/clone-server.sh --domain git2.example.com root@newhost
```

The site here stays up. Its hourly runs pause only for the second copy, which takes what
changed during the first, so the twin gets whole repos; they come back on however the script
ends. If it stops halfway, run it again. It refuses a computer that already has git-reflector.

- **Login:** SSH runs as the user who ran `sudo`, with a key (`-i KEYFILE` for a `.pem`), as
  root or as a user with passwordless `sudo` there.
- **Address:** without `--domain`, the twin has this server's address and certificates. With
  it, the certificates are left out, and the script says at the end how to get new ones.
- **Private files:** tokens and author emails are copied too, so only clone to a computer you
  trust as much as this one.
- **Backups** are off on the twin (`BACKUP=0`), so two servers don't write to one backup.
- **Not copied:** your own changes to nginx or systemd files, Anubis, and the Cloudflare firewall.
- `--skip-fetchable` makes a smaller copy, as for a move (above).

Afterwards nothing connects the two: each syncs by itself, and a repo added to one isn't
added to the other.

### Bringing in mirrors made elsewhere

```sh
rsync -a backups/mirrors/ server:/srv/git/incoming/
sudo tools/import-mirrors.sh /srv/git/incoming
```

Bare mirrors (with `refs/archive/`) are moved into the mirror tree and added to
`repos.txt`. An optional `manifest.tsv` (`<owner>/<repo>.git`, `live` or `gone`,
upstream URL; tab-separated) keeps gone repos frozen. To skip re-reading every diff in
the first tree build, copy another tool's `linestats.json` to
`/var/lib/gitreflector/tree/` and its `data/d/*.json` to `$TREE_ROOT/data/d/` first.

## What you get

| URL | What |
|---|---|
| `/` | homepage: live stats, sync panel, links, clone commands, feeds |
| `/tree/`, `/tree/graph/` | tree view: the list, and the full zoomable tree |
| `/timeline/`, `/contributors/` | timeline and contributors (built from the same data as the tree view) |
| `/archive/` | repo archive: releases and their files (one by one, or a release's files as one zip), issues, pull requests, forks |
| `/stats/` | stats page: counts, sizes, latest commit, recent additions and removals, last sync, busiest and largest repos, git hosts, and charts of activity and growth |
| cgit: `/repos/` (or `git.<domain>/`) | web viewer, grouped by `categories.txt`, 100 repos a page; each description ends with the repo's size; files in colour, each repo's README on its about page, a link to where it is mirrored from, and the site's look: phone layout, dark mode and its time setting |
| `/git/<owner>/<repo>.git` | read-only `git clone`; `--filter=blob:none` gets the history first and each file only when needed (other filters are refused) |
| `/snapshots/latest/<owner>/<repo>.git` | clone the latest snapshot over plain HTTP |
| `/torrents/latest.torrent`, `latest.magnet` | newest snapshot torrent |
| `/torrents/feed.xml` | RSS of snapshot torrents |
| `/torrents/updates.xml` | RSS of repo updates (new backups, commits, removals, releases) |
| `/torrents/stats.json`, `status.json`, `schedule.json` | homepage data: stats with last and next sync, the live sync panel, the snapshot schedule |
| `/repos.txt` | the address of every repo this mirror follows (from `repos.txt`, updated every hour), with the day it was added and the page that named it, where known; other comments, names and passwords in addresses, and pages on private addresses are left out |
| `/repo_sources.txt` | the pages this mirror takes repos from: those in `REPO_SOURCES`, read before every sync, then pages repos were added from by hand, each with how many repos it named and when (updated every hour); pages on private addresses, and what follows `?` or `#` in an address, are left out |
| `/blocklist.txt` | what this mirror refuses to mirror, and why (a public copy of the blocklist) |
| `/moved.txt` | repos trimmed into another copy of the same work, which copy was kept, and when |
| `/.well-known/` | files in `/srv/www/home/.well-known/`, the warrant canary among them |

The homepage's **sync panel** shows a running sync's progress, or how the last one ended
(finished, with how many repos failed; failed outright; stopped for disk space;
interrupted; overdue). Which repos failed, and why, stays in the journal. Its **UTC /
Local time** toggle sets the time zone for every page of the site.

## Settings

Settings live in `/etc/gitreflector/config.env`. Edit the file, or:

```sh
gitreflector-admin config                        # every setting and its value
gitreflector-admin config AUTO_TRIM              # what it does, and its value
sudo gitreflector-admin config AUTO_TRIM on      # on, off or toggle
sudo gitreflector-admin config KEEP_SNAPSHOTS 3  # any other value
sudo gitreflector-admin config AUTO_TRIM --default   # back to the default
sudo gitreflector-admin config --fill            # add every setting config.env lacks, and tidy it
```

`config` catches typos and adds settings an older `config.env` lacks, with their
comment. Every update (by hand or `AUTO_UPDATE`) runs `config --fill`, which adds each
setting new since your `config.env` was written, with its comment and default, and logs
which it added. It also tidies the file: settings go in the order of the repository's
`config.env`, each under its current comment, and settings of your own (ones git-reflector
doesn't have) go at the end with their comments. Before writing, it checks that bash reads
every setting back with the same value; the file as it was is kept as `config.env.old-<UTC time>`, and the 5 newest of those are kept.
Comments of your own above git-reflector's settings are not kept (they are in
the `config.env.old-*` copies). A file with lines that are neither settings nor comments (bash code, a
value over several lines) is left in its own order. It never changes a value that is
already there, even an empty or commented-out one, and leaves `DOMAIN` and `SCHEME` to setup. Changes apply at the next hourly run, with these exceptions:

- `SITE_TITLE`, `SITE_SUBTITLE`, `DONATIONS` and `DONATE_*`: `config` puts a new homepage
  up at once. After a hand edit, run
  `sudo /usr/local/share/gitreflector/tools/render-homepage.sh`.
- `HSTS_MAX_AGE`, `BEHIND_CLOUDFLARE`, `FCGI_WORKERS`, `BLOCK_CRAWLERS`, `BLOCK_AI_CRAWLERS`,
  `ALLOW_ARCHIVE_CRAWLERS`, `ANUBIS`, `ANUBIS_PORT`, `ANUBIS_ALLOW_ARCHIVES`,
  `ANUBIS_ARCHIVES_FIRST`: applied by `sudo tools/install-security.sh` (every update
  runs it).
- `DOMAIN`, `SCHEME`, the folders, `REPO_LIST`, `SEED_WITH_TRANSMISSION`: written into
  nginx, cgit and the service at setup; change them in the checkout's `config.env` and
  run setup again.

| Setting | Default | Meaning |
|---|---|---|
| **Site and paths** | | |
| `DOMAIN`, `SCHEME` | | the main domain, where the pages are; used in web seeds and feeds |
| `CGIT_URL` | | cgit base URL for links in the updates feed and the pages: `https://git.<domain>/`, or `https://<domain>/repos/` with everything on one name |
| `REPO_LIST` | `/etc/gitreflector/repos.txt` | the repo list |
| `MIRROR_ROOT` | `/srv/git/mirrors` | the mirrors, one `<owner>/<repo>.git` each |
| `SNAPSHOT_ROOT` | `/srv/snapshots` | the snapshots (same filesystem as the mirrors) |
| `TORRENT_ROOT` | `/srv/www/torrents` | torrents, feeds, `stats.json` and `status.json` |
| `TREE_ROOT` | `/srv/www/tree` | the tree view and stats page |
| `TREE` | `1` | `0` = don't build the tree view, and leave its panel and links off the homepage and the other pages; pages already built stay as they are |
| `TIMELINE` | `1` | the same for the timeline |
| `CONTRIBUTORS` | `1` | the same for the contributors page. The three share their data, which is built while any of them is on |
| `TREE_JOBS` | `2` | git processes that read new commits at once for the tree view, and repos' files for cgit's links tab |
| `ARCHIVE_ROOT` | `/srv/archive` | the repo archive |
| `STATE_DIR` | `/var/lib/gitreflector` | events, gone markers, when each source was last checked, caches, author emails (never published) |
| **Security** | | |
| `HSTS_MAX_AGE` | `0` | with `SCHEME=https`, seconds browsers come back over HTTPS only (`0` = no HSTS) |
| `BEHIND_CLOUDFLARE` | `0` | `1` = take visitors' own addresses from Cloudflare, and keep Anubis's challenge easy for them; see [Security](#security) for the firewall |
| `BLOCK_CRAWLERS` | `0` | `1` = every known crawler gets 403: search engines, SEO tools, web archives and AI crawlers |
| `FCGI_WORKERS` | `0` | how many cgit pages and clones are answered at once; `0` = two per CPU, from 4 to 16. On a server (not in Docker), one visitor can run half that many clones at once |
| `BLOCK_AI_CRAWLERS` | `0` | `1` = crawlers that gather pages for AI companies get 403; search engines still get in |
| `ALLOW_ARCHIVE_CRAWLERS` | `0` | `1` = with `BLOCK_CRAWLERS=1`, web archives' crawlers (archive.org and others) still get in |
| `ANUBIS` | `0` | `1` = browsers solve [Anubis](#security)'s challenge before cgit's pages (install Anubis first) |
| `ANUBIS_PORT` | `8923` | the port Anubis listens on, on `127.0.0.1` only; its metrics use the next one |
| `ANUBIS_ALLOW_ARCHIVES` | `1` | with `ANUBIS=1`, web archives' crawlers (the Internet Archive and others) skip the challenge; `0` = they get it too |
| `ANUBIS_ARCHIVES_FIRST` | `1` | `1` = those rules come before Anubis's own, so none of them turns archives away; `0` = after them, so Anubis's deny rules still apply |
| **Homepage** | | |
| `SITE_TITLE` | the domain | the homepage's title and heading |
| `SITE_SUBTITLE` | a line saying what the site is | the line under the heading |
| `DONATIONS` | `0` | `1` = list donation addresses in the homepage's bottom-left corner |
| `DONATE_BTC`, `DONATE_ETH`, `DONATE_USDT`, `DONATE_XRP`, `DONATE_BNB`, `DONATE_SOL`, `DONATE_USDC`, `DONATE_DOGE`, `DONATE_TRX`, `DONATE_ADA`, `DONATE_XMR` | | an address per coin (empty = not listed); `"address note"` shows a note beside it, such as the network or a memo |
| **Repos** | | |
| `REPO_SOURCES` | | pages or JSON files (space-separated) whose repos are added to `repos.txt` before each sync; `URL#key,key` takes only those lists of a JSON file; `https://github.com/NAME` or `https://gitlab.com/NAME` takes every repo of that user, organization or group; `https://github.com/search?q=WORDS&type=repositories` the repos a search finds |
| `GITLAB_HOSTS` | | self-hosted GitLab sites (host names, space-separated) whose user and group pages `gitreflector-add` reads like gitlab.com's |
| `GITLAB_TOKEN_FILE` | `/etc/gitreflector/gitlab-token` | file holding a GitLab token for `gitreflector-add` (optional) |
| `RADICLE_SEED` | `seed.radicle.xyz` | the public seed Radicle repos are taken from when only `rad:<id>` is given, by hand or by a page in `REPO_SOURCES` (see [Radicle](#radicle)) |
| `SOURCE_MAX_NEW` | `50` | most new repos `REPO_SOURCES` adds in one run |
| `SOURCE_IGNORED` | `0` | `1`: `REPO_SOURCES` also takes ignored entries whose reason passes the filter |
| `SOURCE_SCREEN` | `1` | screen new repos from sources before adding them (see [Repo Screening](#repo-screening)); `0` = off; `?screen=0` on one source's address turns it off for that one |
| `SCREEN_MIN_SUBSTANCE` | `35` | least substance score (0-100) a new repo from a source needs; `0` = no limit |
| `SCREEN_MIN_README` | `400` | least README length (characters); `0` = no limit |
| `SCREEN_FORK_MIN_STARS` | `10` | least stars a fork needs, unless forks were asked for; `0` = no limit |
| `SCREEN_MIN_STARS` | `0` | least stars any new repo from a source needs; `0` = no limit |
| `SCREEN_CLONES` | `3` | this many new repos with one description (or one name, without code) are a clone network; `0` = off |
| `SCREEN_COPY_PERCENT` | `60` | README this much (%) the same as an older repo found with it: a copy; `0` = off |
| `SCREEN_SAME_NAME_PERCENT` | `30` | README this much (%) the same as a same-named mirror here: a copy; `0` = off |
| `SCREEN_PASS_STARS` | `100` | a new repo with this many stars skips the README and substance rules; `0` = none skip |
| `SCREEN_LURES` | `1` | turn away names and descriptions that promise a download; `0` = off |
| `AUTO_TRIM` | `0` | `1` = `REPO_SOURCES` doesn't clone copies of repos already here, and new repos that turn out to be copies are retired after the next sync (see [trim](#gitreflector-admin)) |
| `AUTO_REMOVE_BLOCKED` | `0` | `1` = after each sync, blocked repos still on disk are deleted for good, as `block --remove` does (see [block](#gitreflector-admin)); a run that would delete more than 100 deletes none |
| `TRIM_ORIGINAL` | `1` | `trim` and `trim --auto` keep the original (the repo the others were forked from, per GitHub) over its forks, even with fewer commits; `0` = the most commits wins, as `trim --no-original` |
| `TRIM_EACH_HOST` | `1` | `trim`, `trim --auto` and `gitreflector-add --trim` keep the best copy fetched from each git host, so the work is still fetched if one host fails; `0` = copies on other hosts are retired too, as `trim --any-host` |
| **Sync** | | |
| `SYNC_JOBS` | `8` | repos checked and fetched at once (and read at once by the stats step and by trim) |
| `SYNC_SHUFFLE` | `0` | `1` = sync the repos in a new random order each time, so a sync that is cut short doesn't always miss the end of the list; `0` = in the list's order |
| `CHECK_FIRST` | `1` | ask the host for a repo's refs first (`git ls-remote`) and fetch only when they differ; `0` = fetch every repo every time |
| `SKIP_EMPTY` | `1` | don't mirror a new repo with no branches or tags upstream; it is asked again every `GONE_RECHECK_HOURS` (existing mirrors are never affected) |
| `FETCH_PULLS` | `1` | also fetch every pull request's commits (`refs/pull/<n>/head`) |
| `SAVE_WIKIS` | `1` | mirror each repo's wiki as `<repo>.wiki.git` |
| `KEEP_REWRITTEN` | `1` | keep force-pushed and deleted work under `refs/archive/` (an extra source's under its own `refs/sources/.../archive/`) |
| `FETCH_TIMEOUT` | `1800` | seconds before a fetch is abandoned (one under 1 KB/s for a minute ends sooner) |
| `BACKOFF_MAX_HOURS` | `24` | a repo whose git host doesn't answer is tried again the next hour, then after 2, 4, 8... hours, up to this many; `0` = every hour |
| `GONE_RECHECK_HOURS` | `24` | how often repos gone upstream, empty ones, and extra sources that don't answer are asked again (not in `config.env`; add it to change it) |
| `PROGRESS_EVERY` | `5` | log a progress line every N repos |
| **Disk** | | |
| `MIN_FREE_PERCENT` | `5` | stop fetching (checked before every repo) and saving release files below this much free disk; `0` = off |
| `DISK_ALERT_PERCENT` | `10` | warn in the sync's log and the doctor below this much free disk; `0` = off |
| `MIN_FREE_MB` | `2048` | skip new repos and release files below this much free space |
| **Torrents** | | |
| `TORRENT` | `1` | `0` = don't make snapshots and torrents, and leave their panels, links and clone commands off the homepage; the last snapshot stays as it is |
| `TORRENT_EVERY_HOURS` | `24` | hours between torrent snapshots, from midnight UTC |
| `TORRENT_THREADS` | `0` | CPUs that compute the torrent's checksums at once; `0` = all (where mktorrent can use several) |
| `KEEP_SNAPSHOTS` | `1` | snapshots to keep |
| `TORRENT_NAME` | `git-mirrors` | folder name inside every torrent |
| `TORRENT_ARCHIVE` | `1` | put the repo archive in the torrent |
| `WEBSEED` | `1` | add the HTTP web seed to torrents |
| `TRACKERS` | three public trackers | trackers named in each torrent (space-separated); DHT and the web seed work without them |
| `SEED_WITH_TRANSMISSION` | `0` | also seed with transmission-daemon (port 51413) |
| `TRANSMISSION_RPC` | `localhost:9091` | where transmission-daemon listens |
| **Repo archive** | | |
| `SAVE_RELEASES`, `SAVE_ISSUES`, `SAVE_FORKS` | `1` | what the repo archive saves; with all three `0` it is off and has no panel or link on the homepage |
| `ARCHIVE_FORGEJO` | `1` | also archive repos on Forgejo and Gitea sites; `0` = GitHub only |
| `FORGE_TOKEN_FILE` | `/etc/gitreflector/forge-tokens` | file holding tokens for Forgejo and Gitea sites, a `host token` line each, several for one site if needed (optional), for the sync, the repo archive and `gitreflector-add` |
| `RELEASE_MAX_MB` | `2048` | release files bigger than this are listed, not saved |
| `GITHUB_DOWNLOAD_JOBS` | `4` | release files downloaded at once |
| `GITHUB_TOKEN_FILE` | `/etc/gitreflector/github-token` | file holding a GitHub token |
| `GITHUB_EVERY_HOURS` | `24` | how often each repo is checked, on every host |
| `GITHUB_MAX_MINUTES` | `15` | longest a repo archive run may take |
| `GITHUB_MAX_MEMORY_MB` | `0` | most memory it may use (MB); `0` = half of the server's. A repo that needs more is skipped |
| `FORK_RESCUE` | `5` | forks fetched when a repo disappears (`0` = off) |
| **Stats page** | | |
| `STATS` | `1` | `0` = don't make the stats page's data, and leave its panel and link off the homepage; the page stays as it is |
| `STATS_HISTORY_DAYS` | `365` | days of history the stats page keeps (1 to 3650); lowering it deletes the older history |
| `STATS_CHART_DAYS` | `7` | days the stats page's charts show (1 to 365, no more than `STATS_HISTORY_DAYS`); over 7, failed repos are shown per day |
| **Backups** | | |
| `BACKUP` | `0` | `1` = back up this server with restic after a sync (see [Backups](#backups)) |
| `BACKUP_EVERY_HOURS` | `6` | hours between backups, from midnight UTC |
| `BACKUP_PATHS` | empty | what to back up (space-separated); empty = `/etc/gitreflector`, the mirrors, the repo archive and `STATE_DIR`; `/` = the whole server |
| `BACKUP_EXCLUDES` | empty | more paths or patterns to leave out (space-separated) |
| `BACKUP_PRUNE` | `1` | forget and prune old snapshots after each backup; `0` for a repository this server may only add to |
| `BACKUP_KEEP_HOURLY`, `BACKUP_KEEP_DAILY`, `BACKUP_KEEP_WEEKLY`, `BACKUP_KEEP_MONTHLY` | `24`, `14`, `8`, `12` | how many hourly, daily, weekly and monthly snapshots to keep |
| **Updates** | | |
| `AUTO_UPDATE` | `1` | update git-reflector from its repository before every sync |
| `DOCTOR_BEFORE_UPDATE` | `1` | run `gitreflector-doctor --quick` before each update and log what it finds (never stops the update) |

## Admin commands

**Tab completion:** in bash, press Tab twice after a command to see what it takes, with a
line of help for each choice. It works after `sudo` too, and also fills in categories, repos
from `repos.txt`, blocked entries and setting names:

```
$ sudo gitreflector-admin kill <Tab><Tab>
sync     the hourly sync (the default)
publish  the publish run: archive, tree view, stats
torrent  the snapshot torrent
backup   the restic backup
all      all of them
--force  even while trim --auto is moving or deleting mirrors
```

Setup and updates install it; open a new shell to pick it up. It needs the `bash-completion`
package, which setup installs; an update only says so if it's missing. Where a command takes
options and repos, type the first letters of the owner to get the repos. The Docker image
doesn't have it.

### Running and watching the hourly job

```sh
sudo systemctl start --no-block gitreflector.service       # the hourly run, now
sudo gitreflector-admin log                                # follow it: every service in one log
sudo gitreflector-admin log publish --since today          # one service, from a time, then follow
sudo gitreflector-admin kill                               # stop the sync now, and all it started
sudo gitreflector-admin kill all                           # ... and the publish run, torrent and backup
systemctl list-timers gitreflector.timer                   # next run
sudo gitreflector-doctor                                   # what is wrong, and how to fix it
sudo gitreflector-doctor --quick                           # only: are the basic files in place?
```

A run is: the self-update (only with new commits upstream), `REPO_SOURCES`, the sync
(`SYNC_JOBS` repos at once, skipping those whose refs haven't changed),
`trim --auto` (deleting blocked repos first with `AUTO_REMOVE_BLOCKED=1`, then
retiring copies with `AUTO_TRIM=1`), and cgit's groups, Idle dates and lists of links and files
(`gitreflector-tree --cgit`, a few seconds, or up to about 5 minutes when many repos have changed). cgit reads the mirrors directly, so it is up
to date when the run ends. It then starts `gitreflector-publish.service`: the
repo archive (repos that are due), the tree view and the stats page; and, in a new
`TORRENT_EVERY_HOURS` window, `gitreflector-torrent.service`: the snapshot and its torrent
(only if something changed). Both run on their own, at the lowest priority, beside the
next sync; if the last one is still going, the next sync doesn't start another. Only one sync runs at a
time, and Ctrl+C stops following the log, not the run.

`gitreflector-admin kill` stops the sync and every process it started: it asks them to stop,
and kills what is left after 2 seconds. Nothing already mirrored is lost, and the next sync
fetches what this one didn't. `kill publish`, `kill torrent`, `kill backup` and `kill all` do the same for
the other jobs. It refuses while `trim --auto` is moving or deleting mirrors after the
fetching, unless you add `--force`, and never kills the self-update. The next hourly run
still starts; `sudo systemctl stop gitreflector.timer` prevents that until you start the
timer again. In Docker: `docker exec gitreflector gitreflector-admin kill`.

The log shows `NEW`, `GONE`, `EMPTY`, `FAIL`, `WAIT` and `HEAD` (a missing default branch, repaired) lines per repo, `DOWN` for a git host that hangs, progress every
`PROGRESS_EVERY` repos, and ends each sync with a **SYNC DONE** banner, after the stats
and feed are written: how long it took, repos checked per minute, how many were
unchanged, updated, new, gone, failed and waiting, how much the fetches downloaded, the mirrors'
size on disk, and what runs next. Under it is one `sync done in ...` line with the same
numbers, easy to grep. The last lines of the run say whether the torrent (in a new
window) and the publish run were started, or not because the last one is still going
(`gitreflector-publish --start`). Repo sizes for
the homepage are cached and only changed repos are measured again, so the end of a sync is
quick.

The publish run (`bin/gitreflector-publish`) logs a line as each of its three steps starts
and ends (`[2/3] tree: building the tree view...`, `[2/3] tree: done in 41s`), and ends
with a **PUBLISH DONE** banner: each step's result, how long it took, and its last line.
The GitHub step says how many repos are due when it starts, then a progress line at least
once a minute (`120 of 870 repos`, files saved, requests made, GitHub's rate limit left and
when it resets, minutes used of `GITHUB_MAX_MINUTES`), with lines for big downloads, long
issue lists and fork fetches, so a quiet log means it really is stuck.

`gitreflector-admin log` is the one log of everything: the self-update, sync, trim,
publish, torrent, backup, firewall and Cloudflare jobs, in time order, each line marked with the program
that wrote it. It shows the last 50 lines and follows; `-n N` shows more, `--since WHEN`
starts from a time ("today", "1 hour ago"), `--no-follow` prints and stops, and `sync`,
`publish`, `torrent`, `backup` or `update` shows only that service. In a terminal it is in colour:
failures red, warnings yellow, new repos and finished steps green, skipped repos dim, and each
program's name in its own colour. Piped or saved to a file it is plain text, as it is with
`sudo NO_COLOR=1 gitreflector-admin log`. It reads the systemd journal (as root, or
a member of the `systemd-journal` group); in Docker use `docker logs -f` instead.

To run the parts that usually skip:

```sh
sudo -u gitreflector FORCE_TORRENT=1 gitreflector-torrent       # a torrent snapshot now
sudo -u gitreflector gitreflector-github owner/repo other/repo   # archive these repos now, no time limit
sudo -u gitreflector gitreflector-tree --force                  # rebuild the whole tree view
sudo systemctl start gitreflector-update.service                # only the self-update
```

**Disk:** about 1x the size of the mirrors, plus release files; snapshots cost a few MB.
`sudo du -sh /srv/git/mirrors /srv/snapshots` counts hard links once.

### gitreflector-add

Adds repos to `/etc/gitreflector/repos.txt` (editing it by hand works too):

```sh
sudo gitreflector-add https://github.com/owner/repo   # one, or several
sudo gitreflector-add -f new-repos.txt                # from a file (- for stdin)
sudo gitreflector-add -c tools URL                    # and put it in category [tools]
sudo gitreflector-add --now URL                       # and fetch it right away
sudo gitreflector-add --source URL                    # fetch a repo already here from URL too
sudo gitreflector-add --main URL                      # make URL its main source
sudo gitreflector-add --waiting                       # try the repos whose git host didn't answer again now
sudo gitreflector-add --all                           # start a full run now
sudo gitreflector-add -n --from https://example.com/tracker.json   # the repos a page names (dry run)
sudo gitreflector-add --user octocat                  # every repo of a GitHub user or organization
sudo gitreflector-add --gitlab gitlab-org            # every repo of a GitLab group (or user)
sudo gitreflector-add rad:z3gqcJUoA1n9HaHKufZs5FCSGazv5   # a Radicle repo, from a public seed
sudo gitreflector-add --trim URL                      # don't clone copies of repos already here
```

In a terminal, the word each line starts with (`add`, `have`, `SKIP` and so on) is coloured,
and errors are red. Files, pipes and the hourly log get plain text, as does `NO_COLOR=1`.

It takes browser links (`.../tree/main`), addresses without `https://` and SSH addresses,
and skips repos already listed, commented out, retired by `trim` or blocked. `--check`
asks the host first and skips unknown repos; `-n` only shows what would happen.

Above the repos it adds, it writes a line with the day and the page that named them
(`# added 2026-12-10 from https://example.com/tracker.json`). It covers the addresses below
it, up to a blank line or another note, and `/repos.txt` on the site shows it after each
one. Write such a line yourself to date repos you add by hand.

- **`--source URL`** adds another address of a repo that is already listed, and **`--main
  URL`** makes one the main source, with the address before it kept as an extra one. `--to
  owner/repo` says which repo an extra source belongs to when it has another name. Both ask
  the host first, and take `--now` and `-n`. See [Several sources](#several-sources).
- **`rad:<id>`** adds a [Radicle](#radicle) repo as `radicle/<its name>`; `--name owner/repo`
  calls it something else.
- **`--from URL`** takes the repos a web page or JSON file names: `owner/repo` in a
  `repo`, `repository` or `full_name` field, and links to a repo's front page on GitHub,
  GitLab, Codeberg or Bitbucket. A link to any git host counts in those fields and in
  `repo_url` or `repoUrl`, and in a `url` field when it is just `<host>/<owner>/<repo>`
  (or its `/releases` page). [Radicle](#radicle) repos count anywhere. Lists named like `ignored`, `flagged`, `blocked`, `spam`
  or `malware` are never taken, and neither is a repo those lists name anywhere else in the
  file, or an entry whose reason says off-topic, thin, no real README, empty, placeholder,
  no code, spam, lure, fake or malware. `--ignored` (or `SOURCE_IGNORED=1`) also takes
  entries of `ignored`, `excluded` and `hidden` lists whose reason passes. `--rejected`
  prints the repos already in `repos.txt` that the page rejects, as lines for
  `gitreflector-admin block -f`, and changes nothing. `URL#key,key` takes only those top-level lists. A Gitea or
  Forgejo site's front page, `/explore/repos` or `/<owner>` takes every public repo there,
  from its API. Put the address in `REPO_SOURCES` to do this before every sync (at most
  `SOURCE_MAX_NEW` a run). The page decides what you mirror: only use sources you trust.
  A GitHub search address (`https://github.com/search?q=WORDS&type=repositories`) takes
  the 100 repos it finds that were updated last; `{since}` in the words is the date 30
  days ago (`{since:N}`: N days ago), so `q=git+mirror+created:>={since}` keeps to new repos.
  Repos a source names on a private or local address (`localhost`, `192.168.x.x`, a name
  that leads there) are skipped, so a page can't point the server at your own network.
  Ones on the source's own host, or on a host in `GITHUB_WEB` or `GITLAB_HOSTS`, are taken.
  Add any other by hand: addresses you give yourself are not checked for this. The check
  looks at the address when a repo is added, not at redirects or at later changes.
- **`--user NAME`** (or `--org NAME`, or a link to their page) takes every public repo of
  a GitHub user or organization, every page of the list, from GitHub's API with the token
  in `GITHUB_TOKEN_FILE` if there is one (without it: 60 requests an hour, 100 repos
  each). Forks are left out, since they are mostly copies (`--forks` takes them), and
  archived repos are taken (`--no-archived` leaves them out). It is the same as
  `--from https://github.com/NAME`: put that in `REPO_SOURCES` to pick up their new repos
  before every sync, with `?forks=1` or `?archived=0` on it for the same choices. Empty
  repos are listed but not cloned until they have something in them (`SKIP_EMPTY`).
- **`--gitlab NAME`** does the same for a GitLab group, with its subgroups (`a/b` names a
  subgroup), or user on gitlab.com. `--user` takes GitLab links too, including ones on a
  self-hosted GitLab named in `GITLAB_HOSTS`. Only public repos are added, with the same
  `--forks` and `--no-archived` choices. A token in `GITLAB_TOKEN_FILE` (`read_api`
  scope) raises the API's limits; a line with just the token is for every GitLab host,
  `host token` lines set one per host. In `REPO_SOURCES`, `https://gitlab.com/NAME` works
  like a GitHub page, and `?subgroups=0` leaves subgroups out.
- **`--trim`** asks a new repo's host for its branches first. If its default branch is
  already in a mirror here that is still fetched, its branches go into that mirror under
  `refs/forks/<owner>/<repo>/` instead of a new clone, and it is recorded as retired, as
  `gitreflector-admin trim` would. Rebased copies can't be spotted before cloning;
  `AUTO_TRIM=1` retires those after the next sync.

#### Repo Screening

New repos from `--from`, `--user`, `--gitlab` and `REPO_SOURCES` are checked before they
are added, by the rules the scout of [port-watch](https://github.com/4lwayz/portwatch-vi)
uses on what its searches find.

> **Credit:** Repo Screening's rules and default numbers come from port-watch
> ([github.com/4lwayz/portwatch-vi](https://github.com/4lwayz/portwatch-vi)), from its
> scout (`scripts/scout.mjs`, `scripts/lib/pipeline.mjs` and `scripts/lib/core.mjs`). So
> does the GitHub search source with `{since}`. Thanks to its authors.

Each rule's number is a setting (see the settings table), and `0` turns that rule off. A repo is turned away if:

- its name or description promises a download (`SCREEN_LURES`)
- its description is on 3 or more new repos (the oldest passes), or its name is under 3 or
  more new owners and it has no code (`SCREEN_CLONES`)
- it is a fork with under 10 stars, unless forks were asked for (`SCREEN_FORK_MIN_STARS`);
  or has fewer stars than `SCREEN_MIN_STARS` (off unless set)
- its README is 60% the same as an older repo found with it (`SCREEN_COPY_PERCENT`), or
  30% the same as a same-named mirror here (`SCREEN_SAME_NAME_PERCENT`)
- its README is under 400 characters (`SCREEN_MIN_README`)
- its substance score is under 35 (`SCREEN_MIN_SUBSTANCE`). The score runs from 0 to 100.
  It counts a code language, size, README length, build and usage words in the README,
  a status table, tests and the last week's commits, and loses points for download
  pitches with little else.

A repo with 100 or more stars skips the README and substance rules (`SCREEN_PASS_STARS`).
This rule is not the scout's. The scout's score is tuned to its own topic, and on its
own it turns away real projects with short READMEs.

The repo's host is asked through its API: GitHub (with `GITHUB_TOKEN_FILE`), GitLab
(`GITLAB_HOSTS`, `GITLAB_TOKEN_FILE`), Gitea and Forgejo (`FORGE_TOKEN_FILE`), and Radicle seeds. Repos on other hosts pass as they
are. At most 200 repos are looked up in a run; the rest, and any left when an API limit
runs out, are screened next run. Repos turned away go in `$STATE_DIR/screened.json` and are
looked at again after a week, then only if they were pushed since.
`gitreflector-add --screened` lists them and why.

To get past the screen: add a repo by hand (`sudo gitreflector-add URL` is not screened,
unless you add `--screen`). Add `?screen=0` to one address in `REPO_SOURCES` to turn the
screen off for that source. `SOURCE_SCREEN=0` turns it off for every source, and then
`?screen=1` turns it on for one. `--no-screen` skips it for one run. The scout's checks for
its own topic are left out: the source decides what a mirror is about.

### gitreflector-admin

```sh
sudo gitreflector-admin categories                        # each category and its repo count
sudo gitreflector-admin categories add tools "Asset & file tools" 🧰
sudo gitreflector-admin categories up tools 2             # also: down, top, bottom
sudo gitreflector-admin categories auto [--apply|--pick]  # categories for repos in none
sudo gitreflector-admin categories import [-n] [--no-regroup] FILE   # replace categories.txt
sudo gitreflector-admin news import [-n] FILE             # replace news.txt
sudo gitreflector-admin move tools owner/repo owner/other # put repos in a category
sudo gitreflector-admin unsorted                          # repos in no category
sudo gitreflector-admin check [--online]                  # problems in the lists
sudo gitreflector-admin banner "Maintenance at 22:00 UTC" --warning --link https://example.com/status
sudo gitreflector-admin banner --clear
sudo gitreflector-admin trim --sources [--apply] [--wait]   # combine a repo with other hosts' mirrors of it
sudo gitreflector-admin trim [--apply|--pick] [--no-original] [--any-host] [--wait|--interrupt]   # copies of other repos
sudo gitreflector-admin attic                             # is all the work of retired copies kept?
sudo gitreflector-admin attic --clean [-n] [--wait]       # ... and delete the copies where it is
sudo gitreflector-admin block [-c malware]                # what is blocked, when and why
sudo gitreflector-admin block [-n] owner/repo https://host/owner -c spam -m "SEO pages"   # never mirror these
sudo gitreflector-admin block owner/repo -m "New reason"  # change why a blocked one is blocked (or -c)
sudo gitreflector-admin block [-n] -f ~/bad-repos.txt     # every repo in a file (- for stdin)
sudo gitreflector-admin block --remove [-n] [--wait] owner/repo   # ... and delete them from disk
sudo gitreflector-admin unblock owner/repo
sudo gitreflector-admin screen [-n] [--list] [--forks] [--again]   # screen the repos already here, block yes/no
sudo gitreflector-admin unpack owner/archive [--map FILE] [--apply]   # split an archive of several projects
sudo gitreflector-admin unpack owner/archive --remove-source --apply  # ...then delete the archive
sudo gitreflector-admin unpack owner/archive --block-source --apply   # ...then block and delete it
sudo gitreflector-admin token [HOST] [--add|--remove]     # Forgejo and Gitea tokens (see Install)
sudo gitreflector-admin log [SERVICE]                     # every service in one log (see above)
sudo gitreflector-admin kill [JOB]                        # stop the sync, or another job (see above)
sudo gitreflector-admin config KEY VALUE                  # see Settings
```

- **Categories** edits `categories.txt` in place, keeping comments; the tree view and
  cgit follow at the next build. `auto` suggests a category for each repo in none, from
  its forks and copies or a name match (name matches are only suggested); `--apply`
  writes them all, `--pick` asks for each. `import` checks a new file first, shows what
  changes, keeps a `.bak` and regroups cgit at once (`--no-regroup` leaves that to the
  next hourly build).
- **News**: `news import` replaces `news.txt` with a file (`-` for stdin). It checks every
  line first, shows which posts are new, changed or dropped, keeps the old file as a `.bak`,
  and puts the news on the pages at once. `-n` only checks and shows.
- **Check** finds what would break the sync or build: unreadable addresses, repos listed
  twice or on two lines with different hosts, ignored category lines, repos in two categories or in a
  category but not the list, blocked repos still listed. It exits 1 on a problem, for
  monitoring.
- **Banner** is a note across the top of the homepage, tree view, timeline, contributors
  and archive, shown at once (not in cgit). `--warning` makes it red.
- **Trim** finds repos the tree view marks as the same as, or a copy of, another, and
  keeps one: the one still fetched, then the original (the repo its git host says the
  others were forked from), then the most commits, then branches. Without
  `--apply` it only shows the plan; `--pick` lets you choose, listing what speaks for and
  against each copy, and what decided the suggestion. Which is the original is only known
  when the repo archive has read from GitHub that another copy here is a fork of it; a known
  fork comes after the rest, and otherwise the most commits wins. `--no-original` (or `TRIM_ORIGINAL=0`, which `trim --auto` follows
  too) leaves it out, so the most commits wins. A copy is only retired when another copy
  fetched from the same git host has its work: the best copy from each host stays, so if
  the same work is mirrored from github.com and codeberg.org, both go on being fetched
  should one host fail or delete it. The plan lists those as `stays`. `--any-host` (or
  `TRIM_EACH_HOST=0`, which `trim --auto` and `gitreflector-add --trim` follow too)
  retires them as well. Mirrors are named by owner and repo only, so the same owner/repo
  on two hosts is still one mirror (see Git hosts). For each other copy it fetches all its branches and tags into the
  kept mirror under `refs/forks/<owner>/<repo>/` (and checks they arrived), comments it
  out of `repos.txt`, takes it out of `categories.txt`, moves its folder to
  `<MIRROR_ROOT>/.attic/` (`attic --clean` frees the space), and records it in
  `/etc/gitreflector/moved.txt` so its cgit pages, clone address and tree view links
  redirect to the kept copy. That list is public at `/moved.txt` (linked from the
  homepage), rewritten whenever the redirects are. Commit counts are cached and counted `SYNC_JOBS` at once,
  and copies at the same commits are counted once, so reruns are quick. All the copies
  going into one kept mirror are fetched into it together, in one fetch, and different
  kept mirrors are filled `SYNC_JOBS` at once; a long run prints a progress line every 30s. Forks with work of their own are left alone. To undo one, move its folder
  back, uncomment it, delete its `moved.txt` line and run `trim --redirects`. While its
  `moved.txt` line is there, the sync never clones it again, even if it is listed again
  (`check` and the doctor point such a line out).
- **Combining hosts** (`trim --sources`): some git hosts mirror repos from others under an
  account named after the host, such as `github/owner--repo` for `github.com/owner/repo`
  (`gitlab`, `codeberg`, `bitbucket`, `mirror` and `mirrors` count too, and
  `github/codeberg.org--owner--repo` names another host). When both are listed, this retires
  the mirror into the original as `--apply` does, and puts its address on the original's line
  as `also=`, so both hosts are still fetched (see [Several sources](#several-sources)).
  Copies trimmed earlier that fit are fetched again the same way. It only shows the plan
  without `--apply`. Left as they are, with the reason: a mirror with commits the original
  lacks, or with another history, and one whose original is gone. The same names under
  other accounts are people's own forks, which it doesn't touch.
- **Attic** is where trim puts the folders of retired copies; nothing else goes there.
  `attic` compares every branch, tag and pull request in them with the mirror that kept
  their work, and changes nothing. `--clean` then deletes the ones whose work is all there,
  for good, after you type yes; `-n` only shows them. A copy with anything missing, or whose
  kept mirror is gone, is marked `CHECK` with the reason and never deleted. Name repos to
  look at only those. `moved.txt` and the redirects stay, so retired repos aren't cloned
  again. A trim can't be undone by moving the folder back once it is deleted. Nothing
  deletes from the attic on its own.
- **Auto-trim** (`AUTO_TRIM=1`): after each sync, `trim --auto` looks only at repos
  `gitreflector-add` added since (by hand or from `REPO_SOURCES`) and retires a new one
  that is a copy of a repo already here and still fetched. It never retires a repo that
  was here before; where it can't tell, it logs it for `trim --pick`.
- **Block** keeps repos out for good (`/etc/gitreflector/blocklist.txt`): `owner/repo`
  (on any host), `owner/*`, `https://host/owner/repo`, `https://host/owner` or
  `https://host`. `gitreflector-add` refuses them from anywhere, and the sync skips any
  still in `repos.txt`. Listed repos it covers are commented out and stop being fetched;
  their mirrors stay. `unblock` removes the entry (a frozen repo stays commented out).
  - Each line records site, owner, repo, address, category, time (UTC) and comment:
    `* | ArcherEsteem | * | - | malware | 2026-12-08T05:10Z | fake "free download" lure`.
    `-c` is one of `malware`, `empty`, `placeholder`, `spam`, `duplicate`, `off-topic`,
    `legal` or `other` (the default; `block --categories` lists them), and `-m` the
    comment (`--reason` works too). You can edit the file by hand; `check` names lines it
    can't read.
  - To change the reason or category of something already blocked, block it again with `-m`
    or `-c`, naming the entry as `block` lists it. Its time stays, and `-m ""` clears the
    reason. Entries read with `-f` never change one that is already there.
  - `-f FILE` takes one or more entries per line, optionally followed by a category word
    and `# why` (`ArcherEsteem/* malware # fake download lure`), which win over `-c` and `-m`.
    Lines split by `|` are read like `blocklist.txt`, so another server's list can be
    read in. A bad line stops it before anything changes.
  - **The list is public:** every change copies it to `/blocklist.txt` on the site, so
    don't write in a comment what shouldn't be seen.
  - Older lines that are only an entry still work; `update.sh` runs `block --migrate` to
    give them all the fields (keeping `blocklist.txt.bak`).
- **Block and delete** (`block --remove`) is for what must not stay on the server at all.
  It deletes each covered repo for good: its mirror and wiki, leftovers and attic copies,
  its repo archive, branches `trim` kept of it in other mirrors (and the objects only they
  used), its `categories.txt` and `moved.txt` lines, log lines, state and cgit cache. It
  lists every folder with its size and asks you to type `yes` (`--yes` skips the
  question, `-n` only lists), and waits for a running sync (see below). The tree view drops it at the
  next build; the torrent snapshot keeps it until the next one, and torrents already
  published can't be changed.
  - With `AUTO_REMOVE_BLOCKED=1` the hourly run does this on its own, after the sync, for
    every blocked repo still on disk, so `block` alone is enough. It skips the hour while
    the tree view, the torrent snapshot or an admin task is running, and deletes nothing
    when it would take more than 100 repos at once (a slip in `blocklist.txt`); run
    `block --remove` by hand for those. It is off by default.
- **Screen** (`screen`) runs [Repo Screening](#repo-screening)'s rules over the repos
  already mirrored (repos added by hand included) and asks about each repo it would have
  turned away: its name, a short description, stars and forks, its first and last
  commits, and the reason. `y` blocks it (with a category that fits the reason: lures as
  `malware`, clone networks as `spam`, copies and forks as `duplicate`, thin repos as
  `placeholder`), `n` keeps it, `q` stops asking and blocks the ones you said yes to. Blocking
  freezes them as `block` does; nothing is deleted. Repos you keep are noted in
  `$STATE_DIR/screen-kept.json` and not asked about again (`--again` asks). It asks each
  host once per repo (stars, forks, description) and reads the rest from the mirror, so a
  repo gone from its host is screened too, with its stars unknown. Same-named repos are
  compared with the older ones, and the oldest of a name is never a clone. `--forks` leaves
  out forks with few stars (on a mirror of forks, that is most of them), `--list` only
  prints, and `-n` asks but changes nothing.

- **Unpack** is for a mirror that is itself an archive of other projects, each on its own
  branches (`<project>/main`, `<project>/branch/<name>`, `<project>/pr/<n>`, tags
  `<project>/<tag>`), often with their issues in `github-export/<project>/data/` (GitHub
  API objects, gzipped JSON Lines). It sends each project to its original address: from
  `--map FILE` (`<project> <address or owner/repo>` per line, `<project> -` to skip one),
  or else from the archive's README table. A project with no mirror here becomes one,
  with main, its branches, pull requests and tags as the original had them, and its
  address goes in `repos.txt`: the sync follows it if it's still up and keeps it as an
  archived copy if not. A project already mirrored gets only the refs it lacks, under
  `refs/imported/<archive owner>/<archive repo>/<project>/` (hidden in cgit; `git clone
  --mirror` has them). Issues and comments the repo archive lacks are added to its
  `issues/`, never replacing what's there. Blocked addresses are skipped. Without
  `--apply` it only shows the plan; it waits for a running sync (see below), and it changes nothing
  in the archive itself, so afterwards the archive can be blocked without losing what it
  carried. Running it again only adds what's new.
  `--remove-source` deletes the archive for good once every project is unpacked, as
  `block --remove` does, and comments out its `repos.txt` line so the sync doesn't fetch
  it again. It isn't blocked, so it can be added back. `--block-source` also blocks it
  (as `duplicate`), so `gitreflector-add` and `REPO_SOURCES` never add it again. Before
  changing anything both refuse while a project has no address or a blocked one, list
  what goes (and the archive's branches and tags that belong to no project, or to one the
  map skips), and ask you to type `yes` (`--yes` skips the question). If a project fails
  to unpack, the archive is kept.
- **Behind a running sync:** `trim --apply`/`--pick`, `block --remove` and `unpack
  --apply` move or delete mirrors, which would break the hourly sync or the publish run
  after it. If one is running, they say which (the self-update, the sync and how many
  repos it has done, or the publish step: github, tree, stats or torrent) and for how
  long, and offer to queue the task: it waits, showing that job's progress, and starts by
  itself when it ends (Ctrl-C stops waiting and changes nothing). `--wait` queues without
  asking, for scripts and cron; without a terminal and without `--wait` they stop instead.
  While the sync is fetching, the publish run is going, or the torrent is making its
  snapshot, they also offer to stop it now and start it again when the task is done
  (`--interrupt` does that without asking). The sync then fetches every repo again from the
  start, and the publish run and the snapshot start over; lock files a stopped fetch left in
  its repos are deleted. A torrent that is already computing its checksums no longer reads
  the mirrors, so it is left running. They still wait for the self-update and the short
  steps before and after the sync's fetching
  (new repos from `REPO_SOURCES`, `trim --auto`, cgit's groups), which edit `repos.txt` or
  move mirrors. Not in Docker, which has no systemd to stop them with.
  While the task runs it holds `$STATE_DIR/locks/admin.lock`, and a sync or publish run
  that starts meanwhile waits for it (up to an hour, then skips that hour).
  `sudo gitreflector-admin log` follows every job as it goes.

### gitreflector-doctor

`sudo gitreflector-doctor` checks the whole install and prints a line per check, with a
fix under each warning or problem (`-q` shows only those). It never changes anything and
exits 1 when something is wrong. It covers settings, programs and versions, folders and
permissions, disk space and leftovers (counting folder sizes, with live progress in a
terminal; it gives up after 60 seconds in a terminal and 10 seconds elsewhere, and
`DOCTOR_DU_SECONDS=600` waits longer), the services and their last
runs, the last sync and torrent, the lists and the blocklist (by category, and whether
`/blocklist.txt` is current), the GitHub, Forgejo and Gitea tokens, nginx, cgit (including whether it can
show SHA-256 repos, and per-domain settings on a split-domains server), the main pages
and certificates, the homepage on every domain and through Cloudflare, the security
headers, sandboxes and firewall, the warrant canary, and SELinux denials. With several
domains, every `<domain>` and `git.<domain>` is asked for its page, certificate, headers
and HTTPS redirect.

`--quick` checks only that the basics are in place: the main settings, the programs and
commands, the folders (and that the service can write to them), the pages, the systemd
units, and the nginx and cgit settings. It fetches no pages, reads no mirrors and counts
no folder sizes, so it takes a second or two on any size of site. Updates run this one.
With `-q` too, it shows only what is wrong.

### gitreflector-links

```sh
sudo gitreflector-links > links.tsv         # every mirror's README, with progress
sudo gitreflector-links -q > links.tsv      # only the summary at the end
sudo gitreflector-links --all               # also links to this site and to listed repos
sudo gitreflector-links --links > all.tsv   # also every link (scheme://...) in each README
sudo gitreflector-links --skip-sources      # leave out the sites repos are taken from
sudo gitreflector-links --skip example.org  # leave out a site (repeat for more)
```

Lists the chat links and backup places named in each mirror's README, one per line,
tab-separated: the repo, the kind, and what was found. `chat` is a chat or community
link (Discord, Telegram, Fluxer, Matrix, Revolt, Guilded, Signal, WhatsApp, Reddit, X,
YouTube, Rumble, Twitch, Kick, IRC, QQ groups). `host` is another place for the code
(Codeberg, GitLab, a self-hosted git site, Radicle, `.onion` and `.i2p` addresses).
`note` is a README line about backups, mirrors, takedowns or a move. With `--links`,
`link` lines list every `scheme://...` link in the README, whatever it points at.

`host` lines leave out links to this site and to repos already in `repos.txt` (`--all`
keeps them). `--skip-sources` leaves out links to the sites in
`REPO_SOURCES` and in `/repo_sources.txt` (the pages repos were added from by hand);
if a source is on `github.com` or `gitlab.com`, that leaves out every link there.
`--skip SITE` leaves out one more site. A site covers its subdomains, and notes are
kept either way. It reads the README on each mirror's default branch straight from
git, so the website gets no load, and it only reads. Email addresses are never printed.
In a terminal a spinner shows how far it has got and what it has found; in a log, a
line every 50 repos.

## How it works

### Sync

`bin/gitreflector-sync` keeps a bare mirror of each repo at
`/srv/git/mirrors/<owner>/<repo>.git`, `SYNC_JOBS` repos at a time. With `CHECK_FIRST=1`
it compares upstream's refs with the mirror's and fetches only when they differ, so an
hour with little new takes minutes for 1000 repos. New repos are built in a hidden
folder and moved into place when complete; damaged ones are set aside and re-created.
Repos that use SHA-256 object ids upstream are mirrored in that format. Small packs are
merged geometrically so the big pack is never rewritten. Each fetch also updates the mirror's
commit-graph, git's index of commits and their parents, which makes cgit's log pages of long
histories quick; mirrors without one get it at the next sync.

- **Rewritten work:** when upstream force-pushes over a branch, deletes it or moves a
  tag, the old tip is kept as `refs/archive/<UTC time>/heads/<branch>` (or `tags/...`).
  This also holds when the fetch fails halfway or the sync is killed: what the refs were is
  in the mirror's `refs-before/` folder until the old tips are kept.
- **Gone repos:** a repo that now needs a login or shows a takedown is logged as `GONE`
  once, kept, and rechecked every `GONE_RECHECK_HOURS`. To freeze a dead repo yourself,
  comment it out of `repos.txt`; it stays in cgit and the torrent.
- **Hosts that don't answer:** a repo that can't be reached (no connection, a timeout, an
  error from the host) is logged as `FAIL` and tried again the next hour. If it keeps failing, the
  wait doubles each time, up to `BACKOFF_MAX_HOURS`, and is logged as `WAIT`. The sync
  counts these repos as waiting, not failed. One answer puts it back to every hour. If no
  repo at all could be reached, this server is offline and no wait grows. To try one now:
  `sudo gitreflector-add --now URL`; to try all of them: `sudo gitreflector-add --waiting`
  (`-n` only lists them). One that still doesn't answer keeps the wait it had.
- **Hosts that hang:** when three repos in a row on one host got only silence (each for half a
  minute or more, and the host's web page didn't answer either), the host is logged as `DOWN`
  and its other repos are left for the next run, counted as waiting. Otherwise every one of
  them would hold up the sync for minutes.
- **Default branch:** when a mirror's default branch doesn't exist, the sync points it at `main`,
  else `master`, else the branch with the newest commit, and logs `HEAD`. Without that the repo
  looks empty in cgit.
- **Pull requests and wikis:** every pull request's commits are fetched as
  `refs/pull/<n>/head` where the host publishes them, and a wiki is mirrored beside its
  repo as `<repo>.wiki.git`.
- **cgit descriptions** name the address and size (`Mirror of https://<host>/<owner>/<repo> · 312 MB`,
  or `Archived copy of ... (upstream gone)`).
- **cgit pages:** file pages are in colour (Pygments), and a repo's README
  (`README.md`, `README`, `README.txt` and similar, from its default branch) is on its
  about page, formatted if it is Markdown (Python-Markdown). Setup and updates install
  both packages. READMEs come from any host, so only plain formatting is kept: no
  scripts, styles, frames or forms, links only to web pages, mail addresses and files in
  the repo, and images from other sites become links rather than being loaded.
- **cgit's look:** the site's colours, with dark mode, and a layout for phones in which
  wide tables scroll sideways. Times follow the homepage's choice of UTC or local time and
  name their zone. Click a line number on a file page to link to that line; shift-click
  another to link to the lines between (`#n10-n20`). Clone addresses and commit hashes
  get a copy button. Every repo has a "sources" tab: the address it is mirrored from, and any
  [extra sources](#several-sources). A "links" tab lists the web addresses in the files of
  its default branch by kind: chats, social media, donations, websites, code, downloads and
  images, each with the file and line it is in. Email addresses, links with a password or key in them,
  addresses on a local network and lock files are left out, and nobody has checked the links.
  A "strings" tab shows the readable text inside the repo's programs, as the `strings` command
  does (8 and 16-bit), or in all its binary files, or in every file. It can show only
  unique text, only host names, IP addresses or web addresses, or what matches your own
  pattern (a JavaScript regular expression). The visitor's browser does this: it gets the files from cgit's
  `/plain/` pages, about four a second to stay under nginx's limit, up to 2,000 files and 256 MB at a time, leaving out
  files over 64 MB. Nothing is run, and the pattern isn't sent anywhere. Packed or encrypted
  programs hide their text, so finding nothing proves nothing.
  `gitreflector-tree --cgit` lists each repo's links and files after each sync, only for repos whose default branch
  has moved, and for 5 minutes at most: on a big site the first lists take a few syncs. An "archive" tab opens the repo's page in the
  [repo archive](#repo-archive); it is left out when the archive is off. Hover over
  a repo's tab to read what it shows. These are `tree/cgit.css` and `tree/cgit.js`, which
  `gitreflector-tree` puts in the tree view's folder along with
  `.cgit-head.html`, the file `/etc/cgitrc` includes in every page (`head-include`).
  So they show once the tree view's pages are written: at the first build, or by update.sh.
- **Commit messages** (`commit-filter`, `cgit/gitreflector-commit`): `#123` links to the issue
  or pull request on the git host (GitHub, GitLab, Gitea, Forgejo and Codeberg; other hosts
  number them differently), commit hashes link to the commit here, and web addresses
  are links. Trailers such as `Signed-off-by:` are set apart, without email addresses.
  Commit pages show authors' names only (`noplainemail=1`).
- **More from cgit:** a graph of branches and merges in the log (`enable-commit-graph`),
  and images and PDFs from `/plain/` pages open in the browser (`mimetype-file`). Each
  repo's summary has a "homepage" link to where it is mirrored from (a `cgitrc` file
  in the mirror, written with its group by `gitreflector-tree`). Blame pages are off,
  as they cost CPU on big files: add `enable-blame=1` before `scan-path=` to turn them on.
- Settings already in `/etc/cgitrc` (`source-filter`, `about-filter`, `readme`,
  `commit-filter`, `enable-commit-graph`, `noplainemail`, `mimetype-file`,
  `head-include`) stay as they are; updates also leave the last five alone when they are
  commented out.

### Git hosts

Any host that serves `https://<host>/<owner>/<repo>(.git)` works, and hosts can be mixed
in `repos.txt`. A repo is named by the last two parts of its URL, so two repos with the
same owner and name on different hosts share one mirror, which can fetch from both (see
[Several sources](#several-sources); a GitLab subgroup project
`group/sub/repo` is `sub/repo`).

| | GitHub | Gitea / Forgejo / Codeberg | GitLab | Other hosts |
|---|---|---|---|---|
| Mirror, cgit, clone, torrent, tree view, `refs/archive/` | yes | yes | yes | yes |
| Pull request commits | yes | yes | no | no |
| Wiki | yes | yes | yes | if served there |
| Gone detection | yes | yes | yes | from git errors and HTTP 404/410/451 |
| Repo archive | yes | yes | no | no |
| DMCA notices | yes | no | no | no |

#### Radicle

`gitreflector-add rad:<id>` mirrors a public [Radicle](https://radicle.xyz) repo. It also takes
`https://<seed>/<id>.git` and links to a repo's page on `radicle.network`. The repo is fetched
from a public seed over https, like a repo on any other host.

**This server does not become a Radicle seed.** No Radicle node is installed or started, nothing
is announced to the Radicle network, and nothing listens for it. The seed a repo is fetched from
sees this server's IP address, as every git host does.

A Radicle repo has an id but no owner, so its line in `repos.txt` has the mirror's name after
the id. The last two parts are yours to choose:

```
https://seed.radicle.xyz/z3gqcJUoA1n9HaHKufZs5FCSGazv5/radicle/heartwood
```

- **Mirrored:** the project's own branches and its tags. Issues, patches (Radicle's pull
  requests) and each contributor's own branches are not.
- **Names** are `radicle/<project name>`. Anyone can pick any project name there, so check the id.
  If the name is taken, choose another with `--name owner/repo`.
- **From a page:** `--from` and `REPO_SOURCES` take every `rad:<id>`, `https://<seed>/<id>.git` and
  link to a repo on `radicle.network` that a page or JSON file has. A link says which seed to
  use. If the name is taken, part of the id is put after it. They are screened like other repos,
  without the rules on stars and forks, which Radicle doesn't have.
- **Other seeds:** `RADICLE_SEED` sets the one to use when only `rad:<id>` is given. `gitreflector-add --source
  https://<other seed>/<id>.git` fetches a listed repo from a second one too.
- **Gone** means that the seed no longer has the repo. Another seed may: `--main
  https://<other seed>/<id>.git` switches to it.

#### Several sources

A repo can be fetched from more than one address. Its line in `repos.txt` has the main one
first, then `also=<address>` for each extra one (`gitreflector-add --source` writes it):

```
https://git.example.org/owner/repo also=https://github.com/owner/repo
```

- **Main source:** gives the mirror its branches and tags, its wiki and its repo archive.
- **Extra sources** are fetched every sync into the same mirror, under
  `refs/sources/<host>/<owner>/<repo>/`. An outdated or changed copy never overwrites the
  main one's branches, and commits only it has are kept. The tree view and cgit's own branch
  lists show only the main one's; the "sources" tab on a repo's pages in cgit
  links to each extra one's branches and newest tags (written every hour), and says when each source
  was last checked and last had something new. Branches and tags it rewrites or deletes are kept
  under `archive/<UTC time>/` there. One that doesn't answer is logged and asked again
  every `GONE_RECHECK_HOURS`. Delete its `also=` to stop; what was fetched stays.
- **When the main source goes away** the extra ones are still fetched, but none takes its
  place by itself: choose one with `gitreflector-add --main URL`.
- **Changing the main address**, with `--main` or by hand in `repos.txt`, moves the existing
  mirror to it at the next sync. All branches, tags and pull requests from the old address
  are first saved under its `refs/sources/`. The owner and repo name have to stay the same,
  since they name the mirror. If two lines name the same mirror, the first counts.

`/repos.txt` on the site lists main addresses only. `gitreflector-admin check` also checks the
extra ones, and blocked ones are not fetched. A copy that `trim` retires stops being fetched
from all its sources, except with `gitreflector-admin trim --sources`, which combines a repo
with other hosts' mirrors of it.

### Snapshots and torrents

`bin/gitreflector-torrent` builds a snapshot once every `TORRENT_EVERY_HOURS` (by
default once a day, after 00:00 UTC), only if something changed, in its own service
(`gitreflector-torrent.service`), which the sync starts. Its checksums cover every file
and take hours on a big site, so nothing waits for them: the publish run goes on, and
`gitreflector-admin` tasks wait only while the snapshot itself is made. mktorrent uses
every CPU where it can (`TORRENT_THREADS`). A snapshot is a folder of bare repos
whose object files are hard links to the mirrors, so it costs a few MB; mirrors and
snapshots must be on the same filesystem and mount. Each repo is locked while it is
linked, so a snapshot never catches a fetch half done. Every torrent holds a folder with
the same name (`git-mirrors`), so a client that saves each new one to the same place
downloads only what changed. Each torrent's web seed points at its own snapshot, so
nginx alone can serve it; with several domains every domain is a web seed (`DOMAIN`
first), so it still downloads when one stops answering.

### Backups

Off by default. With `BACKUP=1`, `bin/gitreflector-backup` backs the server up to a
[restic](https://restic.net/) repository once every `BACKUP_EVERY_HOURS` (6 by default),
in its own service (`gitreflector-backup.service`, as root, at the lowest priority),
which the sync starts when it ends. restic encrypts the backup and stores only what
changed, so a run after the first takes minutes.

By default it backs up `/etc/gitreflector` (settings, lists, tokens), the mirrors, the
repo archive and `STATE_DIR`. `BACKUP_PATHS=/` backs up the whole server instead, without
`/proc`, `/tmp`, caches and the like. The tree view and the torrent snapshots are left
out either way: both are made again from the mirrors.

To set it up, install restic (`apt install restic`, `dnf install restic`; setup.sh
doesn't), then say where the backup goes and the password that encrypts it, in a file
only root can read:

```sh
sudo install -m 600 /dev/null /etc/gitreflector/restic.env
sudoedit /etc/gitreflector/restic.env
```

```sh
RESTIC_REPOSITORY="rest:http://USER:PASS@192.168.1.10:8000/USER/myserver"
RESTIC_PASSWORD="a-long-random-password"
```

Any place restic can write to works (`rest:`, `sftp:`, `s3:`, `b2:`, a folder), with the
variables restic wants for it. **Keep a copy of the password somewhere else:** without
it nothing can be restored, and `restic.env` itself is not in the backup. Then:

```sh
sudo gitreflector-backup --init                        # create the repository, once
sudo gitreflector-admin config BACKUP 1                # turn backups on
sudo systemctl start --no-block gitreflector-backup    # the first one now (it can take long)
sudo gitreflector-admin log backup                     # follow it
```

Each run clears stale locks, backs up, forgets and prunes old snapshots (`BACKUP_PRUNE`,
`BACKUP_KEEP_*`), checks the repository and says how big it is. Its snapshots have the
tag `gitreflector`, and only those are ever forgotten, so the repository can hold other
backups too. A run that fails is tried again after the next sync, and
`gitreflector-doctor` reports it.

`gitreflector-backup restic ...` runs any restic command on the repository:

```sh
sudo gitreflector-backup restic snapshots
sudo gitreflector-backup restic restore latest --target /restore
```

A backup runs beside the hourly sync. A repo that is being fetched while restic reads it
may be incomplete in that snapshot; the next one has it whole. After a restore,
`git fsck` in a mirror says whether it is. There is no backup job in the Docker image (it
has no restic): back up its volumes from the host.

### Repo archive

For repos on GitHub and on Forgejo and Gitea sites (Codeberg and self-hosted ones),
`bin/gitreflector-github` saves under `/srv/archive/<owner>/<repo>/`:
release files (checked against GitHub's SHA-256 where given; files over
`RELEASE_MAX_MB` are only listed), issues and pull requests with every comment, repo
details, and forks. Nothing is deleted: what goes upstream stays, marked with when it
went. Each run first checks every due repo (details, the release list, issues, forks: API
requests only), then downloads the release files still missing across all repos, newest
release first, `GITHUB_DOWNLOAD_JOBS` at a time, with the time that is left. So a repo with
gigabytes of releases can't hold up the checks of the others. Each run stops after
`GITHUB_MAX_MINUTES` and carries on next time; a file cut off there is kept as `.part`
and resumed. A file that the host no longer serves (removed, or answered with 404, 410 or
451) isn't asked for every run: removed files are left alone, and refused ones are tried
again once a day. Each repo is checked every `GITHUB_EVERY_HOURS`. When a repo disappears, up to `FORK_RESCUE` of its
forks are fetched into its mirror under `refs/forks/<owner>/heads/`, and the archive page
names the fork with the most new work. Release files and snapshots are served as
downloads only, so an uploaded `.html` or `.svg` can never run as a page of the site.

Each release on the archive page shows how many files it has and their size together, and
has a button for all of them as one zip. The visitor's browser makes that zip when the
button is clicked, from the same files nginx serves: the server stores no zips and does no
work for them (cgit and clones share fcgiwrap's few processes, which slow downloads would
block). Files that aren't saved yet are left out. From 512 MB on, Chrome and
Edge ask where to save it and write straight to disk (this needs HTTPS); other browsers hold
the whole zip until it is done.

Forgejo and Gitea sites are recognized by their API, which needs no token (`FORGE_TOKEN_FILE` can hold one per site). All hosts share
the time limit, and one that is down or has had enough requests doesn't hold up the others.
Issues and pull requests are kept in pieces, so a repo with a very long history can be updated,
and read on the archive page, without loading all of it: `issues/list.json` names them all
without their text, and `issues/<n>.json` holds numbers n to n+49 whole, with their comments.
Searching looks at titles and text; from 20 MB of text on, only at titles until you ask for the
rest. Older installs had one `issues.json` per repo. The publish run moves each into pieces by
itself, and removes the old file once everything in it was found in them; one that is damaged is
kept as `issues.json.damaged`, and its issues are read again.

The step uses at most `GITHUB_MAX_MEMORY_MB`. A repo that needs more is skipped and named in the
log, and one during which a run was killed goes last in the next, so one repo can't keep the
others from being checked.

A big repo's first pass reads its issues and comments in pieces, over several runs if it has
to. Not saved: files attached to issues and comments, code review comments (GitHub's
neither), and release entries that are only links to another site, which are listed. If
`repos.txt` moves a repo to another host, what the old one had is put aside in the repo's
`releases/~<old host>/` folder. `ARCHIVE_FORGEJO=0` archives GitHub repos only.

### Tree view

`bin/gitreflector-tree` rebuilds `/tree/` in the publish run after each sync, reading only
new commits (on a big site this takes hours; cgit doesn't wait for it):

- **List** (`/tree/`): every commit of every project, newest first, with a categorized
  project sidebar and search
- **Full tree** (`/tree/graph/`): the whole history as one zoomable tree, with where
  projects start, fork, merge each other's work and end
- **Timeline** (`/timeline/`): commits played back over time
- **Contributors** (`/contributors/`): lines added and removed per person. Bots are shown
  too, and can be left out or shown alone. AI assistants that commit under their own name
  or email (Claude, Codex, Copilot, DeepSeek, Qwen...) are bots, one row each whatever the
  version; the list is `AI` in `bin/gitreflector-tree`. Their icons come from their GitHub profiles:
  the build fetches them (with `GITHUB_TOKEN_FILE` if there is one) and checks them again
  every 30 days, so visitors' browsers ask only this server. The homepage's Contributors card
  lists the top 5 humans and top 5 bots by lines added (main branches, all time)

The menus that list repos (projects, and dead repos) have a search box: type any part of an
owner or repo name.

Commit links open in cgit (`CGIT_URL`; with several domains, on the `git.` subdomain of the
one the visitor is on). Gone projects and archived work are marked. Repos carrying the same work are spotted even
under new hashes (same author, time and message) and labelled **same as**, **copy of** or
**fork**; `trim` uses this. Author emails never reach published files.
Mirrors of SHA-256 repos are left out of the tree view (git can't put SHA-1 and SHA-256
history in one repo); the build log names them, and cgit and the torrent still have them.

Reading what each new commit changed is the slow part. It runs `TREE_JOBS` at once and is
saved as it goes, so a run that is stopped is carried on by the next one. A run reads for
at most 4 hours, then leaves the rest to the next; the pages change once everything is
read. A commit git needs over 10 minutes for, twice, is shown without files or line counts
(the log names it; `--force` tries it again), and files over 50 MB have no line counts.
`TREE=0` turns the tree view off, `TIMELINE=0` the timeline and `CONTRIBUTORS=0` the
contributors page: the homepage has no panel or link for it, and the other pages don't link
to it. Pages already built stay at their addresses. The three share one set of data, which
is built while any of them is on, so turning off only one or two saves little time. With all
three off, `trim` goes by the last build when it looks for copies. `sudo gitreflector-admin
config TIMELINE 0` changes the homepage at once; after editing `config.env` by hand, the
next update does.
`STATS=0`, `TORRENT=0`, and `SAVE_RELEASES`, `SAVE_ISSUES` and `SAVE_FORKS` all `0` do the
same for the stats, the torrent and the repo archive.

Three optional files next to `config.env` are read at every build:

- `categories.txt`: `[key] Label | icon` starts a category, `owner/repo` lines under it
  belong to it, the rest go under Other (or the category of the repos they are tied to).
  cgit is grouped the same way, in the same order, right after each sync;
  `owner/repo.wiki` places a wiki.
- `milestones.txt`: `<time> | <name> | <note>`, drawn across every view.
- `news.txt`: `<time> | good, bad or neutral | <title> | <link or note>`, drawn as a
  coloured dashed line and listed in the timeline's News panel. `gitreflector-admin news
  import FILE` replaces it and shows it without waiting for a build.

The stats page's data comes from `bin/gitreflector-stats` after the tree build. It reads
`SYNC_JOBS` mirrors at once, takes only ref names from each (no objects), and keeps each
branch tip's commit date in `$STATE_DIR/stats/heads.json`, so only new tips are read again.
Each run adds a line to `$STATE_DIR/stats/history.tsv` (repos, size, the last sync's
result, new commits since the run before) and one to `blocked.tsv` beside it (blocked
repos, owners and git hosts), kept for `STATS_HISTORY_DAYS` days (365 unless
set; older lines are dropped), which the page's charts are drawn from. The first run fills in
that many days of new commits from the sync's event log, as far back as it goes, and
the blocked counts from the times in `blocklist.txt` (without what was unblocked since); the other
charts fill in hour by hour from then on. The charts show the last `STATS_CHART_DAYS` days
(7 unless set, and no more than `STATS_HISTORY_DAYS`), and only those days go into
data.json.

## Warrant canary and `/.well-known/`

A signed statement (`canary-statement.txt`) that the site has had no secret legal
demands, served at `/.well-known/canary.txt` with its key at
`/.well-known/canary-key.asc`. The homepage shows its dates and turns red when it is
overdue. Sign it on **your own computer**, never the server:

```sh
gpg --quick-generate-key "example.com canary" ed25519 sign 3y   # once
tools/sign-canary.sh example.com example.org   # -d DAYS until the next is due (31)
```

It adds the latest Bitcoin block hash (`--no-block` to skip) and prints the commands to
upload both files to `/srv/www/home/.well-known/`. Visitors check it with
`gpg --verify canary.txt`.

Any file in `/srv/www/home/.well-known/` is served on every domain and `git.`
subdomain (`security.txt`, a certbot `--webroot` challenge, ...), with a sandboxing
Content-Security-Policy so nothing there runs as a page; paths with no file still go to cgit. Keybase proofs are per domain:

```sh
sudo tools/manage-keybase.sh example.com               # paste it in an editor, save and quit
sudo tools/manage-keybase.sh example.com keybase.txt   # or give the file, or - to read a pipe
sudo tools/manage-keybase.sh --overwrite example.com   # replace the one there is
sudo tools/manage-keybase.sh --delete example.com      # take it down
```

## Layout

```
setup.sh                  installer for every Linux system (setup-debian.sh, setup-fedora.sh run it)
onboard.sh                guided first install
update.sh                 update a running server; --auto for the self-update, --refresh to rebuild
config.env                settings, installed to /etc/gitreflector/config.env
repos.txt                 example repo list
categories.txt, milestones.txt, news.txt   example tree view lists
canary-statement.txt      the warrant canary's wording
CHANGELOG.md              what changed, by day
AGENTS.md                 how to change git-reflector safely, for AI agents and people
.claude/skills/scan-repos/  a skill for AI agents (and a guide for people): how to scan new repos,
                          what to block, which category fits
bin/gitreflector-sync     hourly: fetch what changed, record events, write stats and the updates feed
bin/gitreflector-publish  the publish run: the three steps below in order, logged as each ends
bin/gitreflector-github   publish run: the repo archive (GitHub, Forgejo and Gitea APIs, time-limited)
bin/gitreflector-tree     publish run: the tree view's pages and data; --cgit, after each sync: cgit's groups, Idle dates and lists of links and files
bin/gitreflector-stats    publish run: the stats page's data (TREE_ROOT/stats/data.json)
bin/gitreflector-torrent  its own service, every 24h: snapshot, torrent, magnet link, torrent feed
bin/gitreflector-backup   its own service, with BACKUP=1: the restic backup
bin/gitreflector-add      add repos to the list
bin/gitreflector-admin    categories, news, list check, banner, trim, blocklist, tokens, settings, log, kill
bin/gitreflector-doctor   health check with a fix for each problem
bin/gitreflector-links    chat links and backup places named in the mirrors' READMEs
completions/gitreflector  tab completion in bash for the commands above, with help text
web/                      homepages: index.html (one site), index-multi.html (several domains)
tree/, stats/, archive/   the tree view (and timeline), stats and repo archive pages
timeline/                 the timeline page; it shares the tree view's data, common scripts and style.css
contributors/             the contributors page; it shares the tree view's data, common scripts and style.css
cgit/                     cgitrc template, header, and filters: gitreflector-highlight
                          (files in colour), gitreflector-about (READMEs), gitreflector-commit
                          (links in commit messages), installed to /usr/local/lib/gitreflector/
tree/cgit.css, cgit.js    git-reflector's look for cgit's pages (installed with the tree view)
tree/cgit-strings.js      the strings tab on cgit's pages; cgit-strings-worker.js finds and filters the text
nginx/                    site config, multi-domain include, tree view, security and homepage headers
systemd/                  gitreflector.service + .timer (sync), gitreflector-publish.service,
                          gitreflector-torrent.service, gitreflector-backup.service, gitreflector-update.service, sandbox drop-ins, Cloudflare firewall units
docker/                   Dockerfile, start script, hourly runner, nginx.conf, health check, compose file
tools/render-homepage.sh  writes the homepage with the site's address, title and donations
tools/split-domains.sh    homepage on <domain>, cgit on git.<domain>, for several domains
tools/git-pages.sh        sends the pages on git.<domain> to <domain> (split-domains.sh, updates run it)
tools/cgit-sites.sh       each git.<domain>'s cgit title, Home link and logo link (setup, updates run it)
tools/install-tree.sh     bring an older install up to date (tree view, stats, units)
tools/install-completion.sh  installs the tab completion, with a link per command (setup, updates run it)
tools/install-page.sh     installs the stats and archive pages, their scripts and styles linked by hash
tools/install-security.sh security headers, HSTS and sandboxing (setup and updates run it)
tools/fcgiwrap-workers.sh how many fcgiwrap processes answer cgit and clones (FCGI_WORKERS)
tools/crawlers-inc.sh     the crawler lists, and nginx's rules for BLOCK_CRAWLERS, BLOCK_AI_CRAWLERS
                          and ALLOW_ARCHIVE_CRAWLERS
tools/install-anubis.sh   Anubis in front of cgit with ANUBIS=1 (setup and updates run it)
tools/nginx-anubis.py     puts Anubis's nginx includes in the server blocks and locations that serve cgit
tools/www-gitconfig.sh    git settings for cgit and clones: partial clones (setup and updates run it)
tools/install-default-server.sh  refuse requests for names this server doesn't serve
tools/nginx-security.py, tools/nginx-well-known.py   per-server-block nginx helpers
tools/cloudflare.sh       visitors' addresses behind Cloudflare, and the Cloudflare-only firewall
tools/move-server.sh      move the install to a new computer
tools/clone-server.sh     make a second running server like this one
tools/move-fetchable.py   which repos a move can leave out (move-server.sh --skip-fetchable)
tools/import-mirrors.sh   import bare mirrors made elsewhere
tools/sign-canary.sh      sign the warrant canary (on your own computer)
tools/manage-keybase.sh   publish, change or delete a domain's Keybase proof
tools/check-os.sh         stop setup early on a release too old
tools/progress.sh         the "still running" line with a spinner under a shell script's output, in a terminal
tools/gitreflector_progress.py  the same for the Python commands
tools/gitreflector_issues.py    how the repo archive's issues are kept on disk (gitreflector-github, gitreflector-admin)
tools/distro.sh           package manager helpers (apt, dnf, pacman, zypper)
tools/selinux-fix.sh      show (and optionally allow) SELinux denials
```

Not in the checkout: `/etc/gitreflector/blocklist.txt` (made by `gitreflector-admin
block`, published at `/blocklist.txt`) and `/etc/gitreflector/moved.txt` (made by `trim`,
published at `/moved.txt`). The addresses in `/etc/gitreflector/repos.txt` are published
at `/repos.txt`, with when and from where each was added, and the pages they came from
(`REPO_SOURCES` among them) at `/repo_sources.txt`.
