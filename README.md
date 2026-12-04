# gitreflector

A minimal, read-only mirror of public GitHub repositories:

- **Hourly sync** of every repo in `repos.txt` (branches and tags only, no pull-request refs)
- **cgit** web viewer and read-only **`git clone`** over HTTPS, served by **nginx**
- **Homepage** with live stats, plus **RSS feeds** for repository updates and torrent snapshots
- **Torrent snapshot** of all repos **every 12 hours**, served by an HTTP **web seed**, that clients can **update in place**
- Repos deleted or taken down on GitHub are detected, kept if a copy exists, and rechecked daily
- Branches **force-pushed over or deleted** upstream keep their old version (`refs/archive/`)
- **Tree view** at `/tree/`: every project's history side by side as a list, a zoomable
  tree, a timeline and a contributors table, with forks and merges between projects

No database. Only nginx runs all the time; everything else is an hourly systemd job.

## Layout

```
setup-debian.sh        installer for Debian 12+ / Ubuntu 22.04+
setup-fedora.sh        installer for Fedora (also RHEL/Alma/Rocky 9+ with EPEL)
config.env             settings, installed to /etc/gitreflector/config.env
repos.txt              example repo list, installed to /etc/gitreflector/repos.txt
bin/gitreflector-sync     hourly: fetch every repo, record events, write stats + updates feed
bin/gitreflector-torrent  every 12h: hard-linked snapshot, torrent, magnet link, torrent RSS feed
bin/gitreflector-tree     hourly: the tree view's pages and data, from the mirrors
tree/                  tree view pages and scripts, installed to /usr/local/share/gitreflector/tree
categories.txt         example tree view categories, installed to /etc/gitreflector/
milestones.txt         example tree view milestones, installed to /etc/gitreflector/
systemd/               gitreflector.service + gitreflector.timer (templates)
nginx/                 single-site configs (debian.conf, fedora.conf), the shared
                       include used by the multi-domain setup (gitreflector-common.inc)
                       and the tree view's locations (tree.inc)
cgit/                  cgitrc template and the header bar snippet
web/index.html         homepage for a single site
web/index-multi.html   homepage for several domains (edit the site list near the top)
tools/split-domains.sh homepage on <domain>, cgit on git.<domain>, for one or more domains
tools/install-homepage.sh  add the homepage to an existing single-site install
update.sh              update a running server from this checkout (no rebuild)
canary-statement.txt   the warrant canary's wording, signed by tools/sign-canary.sh
tools/sign-canary.sh   sign the warrant canary (on your own computer, not the server)
tools/install-tree.sh  add the tree view to an existing install
tools/migrate-from-gitmirror.sh  move a server installed as gitmirror to the new names
tools/import-mirrors.sh   import bare mirrors made elsewhere into the mirror tree
tools/selinux-fix.sh   Fedora: show (and optionally allow) SELinux denials
```

## Install

```sh
nano config.env    # set DOMAIN at minimum
nano repos.txt     # your upstream URLs
sudo ./setup-fedora.sh        # or: sudo ./setup-debian.sh
sudo systemctl start gitreflector.service && journalctl -fu gitreflector
```

Run the scripts from the repo folder. The repo list on the server is
`/etc/gitreflector/repos.txt`; re-running setup never overwrites it.

### Updating a server

```sh
sudo gitreflector/update.sh
```

It pulls, reinstalls the scripts, pages and settings, and swaps in the new tree view
pages over the data already built. Nothing is rebuilt (with hundreds of repos the
first build takes about an hour); the next hourly sync updates the data as usual.
If an update ever needs the data rebuilt, run
`sudo -u gitreflector gitreflector-tree --force` when it suits you.

A server set up before the rename (`/etc/gitmirror`, `gitmirror.service`) needs
`sudo tools/migrate-from-gitmirror.sh` once instead. It renames the user, folders,
nginx files and service in place, so certbot's TLS lines and your edits stay, keeps
copies of everything it replaces in `/root/gitmirror-migration-<time>/`, then runs
`install-tree.sh`. If nginx rejects the renamed config, it puts the old files back.

### Several domains

Homepage on each domain, cgit on each domain's `git.` subdomain:

```sh
sudo tools/split-domains.sh example.com example.org
```

Each domain needs its own TLS certificate covering `<domain>` and `git.<domain>`
(a Cloudflare origin certificate: `/etc/pki/tls/certs/<domain>.pem` and
`/etc/pki/tls/private/<domain>.key`). The first domain may reuse the certificate
already in the nginx config. Also set `CGIT_URL=https://git.<first domain>/` in
`/etc/gitreflector/config.env` so the updates feed links to the right place.

## What you get

| URL | What |
|---|---|
| `/` | homepage: links, live stats, clone commands, feeds |
| `/tree/` | tree view: list, `graph/`, `timeline/`, `contributors/` |
| cgit (`/repos/`, or `git.<domain>/` with split domains) | web viewer |
| `/git/<owner>/<repo>.git` | `git clone` endpoint (read-only) |
| `/torrents/latest.torrent`, `latest.magnet` | newest snapshot torrent |
| `/torrents/feed.xml` | RSS of snapshot torrents (for torrent clients) |
| `/torrents/updates.xml` | RSS of repository updates (new backups, commits, removals) |
| `/torrents/stats.json` | stats shown on the homepage |
| `/snapshots/latest/<owner>/<repo>.git` | clone the latest snapshot over plain HTTP |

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

**Snapshots** (`bin/gitreflector-torrent`) run after the sync but are built once every
`TORRENT_EVERY_HOURS` (12: after 00:00 and 12:00 UTC), and only if something changed;
`sudo -u gitreflector FORCE_TORRENT=1 gitreflector-torrent` builds one now.
They are folders of bare repos whose object files
are **hard links** to the mirrors, so a snapshot costs a few MB, not a second copy.
Mirrors and snapshots must be on the same filesystem and mount; the service grants
write access to `/srv` as a whole for that reason.

**Torrents** contain a folder with the same name every time (`git-mirrors`). A
client that saves each new snapshot (from the RSS feed) to the same folder rechecks
what it has and downloads only what changed. Each torrent's web seed points at its
own snapshot, so nginx alone can serve it; transmission seeding is optional.

## Tree view

`/tree/` shows every project's history together, rebuilt after each sync by
`bin/gitreflector-tree`:

- **List** (`/tree/`): every commit of every project, newest first, with branch lines,
  a project sidebar sorted into categories, search, and a hover card per project
- **Full-page tree** (`/tree/graph/`): the whole history as one zoomable tree, with
  where projects start, fork from each other, merge each other's work, and end
- **Timeline** (`/tree/timeline/`): commits played back over time, per project
- **Contributors** (`/tree/contributors/`): lines added and removed per person

Commit links open in cgit (`CGIT_URL`). Projects gone upstream are marked with when
they went; work that upstream force-pushed over or deleted shows as archived (tick
**Archived**), and a branch whose whole history was replaced is joined to its old
version by a dashed line. Author emails are left out of everything published.

Two optional files next to `config.env` are read at every build:

- `categories.txt`: `[key] Label | icon` starts a category, `owner/repo` lines under it
  belong to it; the rest go under Other
- `milestones.txt`: `<time> | <name> | <note>` per line, drawn across every view and
  offered as "Since ..." on the contributors page; `by <time>` for an upper bound

The build reads the mirrors only: it gathers their refs in a ref-only repo
(`/var/lib/gitreflector/tree/hub.git`) that borrows their objects, caches line counts
there, and writes static pages and JSON to `TREE_ROOT`. A run with nothing new
does nothing; otherwise only new commits are read.

**Existing install:** `sudo tools/install-tree.sh` adds all of this (scripts, nginx
locations, service step, homepage) without re-running setup, then builds once.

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

## Warrant canary

A signed statement (`canary-statement.txt`, edit it to suit) that the site has had
no secret legal demands, served at `/canary.txt` with its key at `/canary-key.asc`.
The homepage shows a card with its dates once it exists, and turns it red when the
next update is overdue.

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
files to `/srv/www/home/`. Renew it before the date it states. Visitors check it with
`gpg --import canary-key.asc` and `gpg --verify canary.txt`; the homepage only
reads the dates. Whether a canary protects you legally depends on where you live.

## Settings (`/etc/gitreflector/config.env`)

| Setting | Default | Meaning |
|---|---|---|
| `DOMAIN`, `SCHEME` | | public address, used in clone URLs, web seeds, feeds |
| `KEEP_SNAPSHOTS` | `1` | snapshots to keep |
| `TORRENT_EVERY_HOURS` | `12` | hours between torrent snapshots, from midnight UTC |
| `WEBSEED` | `1` | add the HTTP web seed to torrents |
| `SEED_WITH_TRANSMISSION` | `0` | also seed with transmission-daemon (port 51413) |
| `TORRENT_NAME` | `git-mirrors` | folder name inside every torrent |
| `CGIT_URL` | | cgit base URL for links in the updates feed and tree view |
| `TREE_ROOT` | `/srv/www/tree` | where the tree view is written |
| `KEEP_REWRITTEN` | `1` | keep force-pushed and deleted work under `refs/archive/` |
| `MIN_FREE_MB` | `2048` | skip new repos when free space is below this |
| `GONE_RECHECK_HOURS` | `24` | how often to recheck repos gone upstream |
| `PROGRESS_EVERY` | `5` | log a progress line every N repos |
| `FETCH_TIMEOUT` | `1800` | seconds before a single fetch is abandoned |

## Operations

```sh
systemctl enable --now gitreflector.timer          # the timer, not the service
systemctl list-timers gitreflector.timer           # next run
journalctl -u gitreflector                         # logs (progress, NEW, GONE, FAIL)
ls /var/lib/gitreflector/gone                      # repos gone upstream
sudo du -sh /srv/git/mirrors /srv/snapshots     # real disk use (one du counts hard links once)
```

- **Add a repo:** add its URL to `/etc/gitreflector/repos.txt`.
- **Dead repo you have a copy of:** remove it from `repos.txt` to freeze it; it stays
  in cgit and in the torrent.
- **Disk:** about 1x the size of the mirrors, plus a little.
