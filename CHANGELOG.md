# Changelog

What changed in git-reflector, newest first, by the day each change was written. There are no version numbers: a push to `main` is a release, and servers
with `AUTO_UPDATE=1` install it before their next hourly sync. Small fixes are left out;
`git log` has everything.

**Check** marks a change that can alter how a running server behaves, or that needs
something from its operator. Settings are explained in the
[README](README.md#settings). Every update adds the ones your `config.env` lacks, and
never changes a value already there.

## 2027-01-01

### Added
- cgit: a "links" tab on every repo, with the web addresses in its files by kind: chats, social
  media, donations, websites, code, downloads and images.
- cgit: a "strings" tab on every repo, with the readable text in its programs, its binary files
  or every file: all of it or only unique text, host names, IP addresses, web addresses or
  your own pattern.
- **Check:** the lists these two tabs need are made after the next syncs, which take up to
  5 minutes longer until every repo has them.

## 2026-12-31

### Added
- `gitreflector-add` starts each repo's line with how far through the list it is, such as
  `[  12/1028]`.

## 2026-12-28

### Changed
- **Check:** the tree view, timeline and contributors have a switch each: `TREE`, `TIMELINE`
  and `CONTRIBUTORS`. `TREE=0` now turns off the tree view only; an update adds
  `TIMELINE=0` and `CONTRIBUTORS=0` where `TREE` was `0`.

### Added
- `tools/split-domains.sh --certbot` gets the certificates a domain lacks from Let's Encrypt,
  verified through Cloudflare's DNS (it asks once for an API token).
- `tools/split-domains.sh --add <domain>` adds a domain without listing the ones already there.

## 2026-12-27

### Added
- [Radicle](README.md#radicle) repos can be mirrored: `gitreflector-add rad:<id>`, from a
  public seed (`RADICLE_SEED`). Pages in `REPO_SOURCES` can name them too.
- The sync's `FAIL` lines name the token that was used, by its number and line in
  `forge-tokens`, and a 429 (too many requests) without one says so.
- `SYNC_SHUFFLE=1` syncs the repos in a new random order each time. Off by default.
- `tools/manage-keybase.sh <domain>` opens a text editor to paste the Keybase proof in, and
  has `--overwrite` and `--delete`. **Check:** it was `tools/add-keybase.sh`, and no longer
  replaces a proof without asking or `--overwrite`.

## 2026-12-26

### Added
- cgit: an "archive" tab on every repo, and a note on each tab that says what it shows.
- Several tokens for one Forgejo or Gitea site, used by turns
  (`gitreflector-admin token <host> --add`).
- `FCGI_WORKERS`: how many cgit pages and clones are answered at once. **Check:** one visitor
  can now run only half that many clones at once (not in Docker).
- `GITHUB_MAX_MEMORY_MB`: the most memory the repo archive step may use, half of the
  server's by default. A repo that needs more is skipped.
- `gitreflector-add --from` takes repos on any git host from a page's `url` fields.

### Changed
- **Check:** with cgit on `git.<domain>`, the site's other pages are on `<domain>` only, and
  `git.<domain>` sends visitors there. Updates add the redirects.
- The homepage has no panels or links for the stats, torrent or repo archive when they are off.
- The repo archive keeps issues in pieces of 50 instead of one `issues.json` per repo. Old
  files are moved over by themselves.
- Each mirror gets a commit-graph, so cgit's log pages of long histories are quick.
- A git host that hangs is skipped for the rest of the run, and logged as `DOWN`.

### Fixed
- A branch deleted upstream was lost when that same fetch failed or the sync was killed.
- Wikis and repos whose default branch doesn't exist looked empty. The sync now repairs it,
  and logs `HEAD`.
- One slow clone held up every cgit page.
- One repo with a very long issue history could stop the whole publish run.

## 2026-12-25

### Added
- Every script shows a spinner on its long steps when run in a terminal.

## 2026-12-24

### Added
- `tools/clone-server.sh`: make a second running server like this one.
- `tools/move-server.sh`: `--skip-fetchable` leaves out repos the new computer can fetch by
  itself, `missing` lists the ones it doesn't have yet, and `-i` logs in with a key file.
- `gitreflector-admin news import`: replace `news.txt` and show it at once.
- A loading bar on the tree views and contributors page, like the timeline's.

### Changed
- The guided install (`onboard.sh`) puts cgit on `git.<domain>` by default. An install on one
  name stays that way.
- The homepage has no tree view panels or links with `TREE=0`.
- The homepage's footer no longer links to the source code.

## 2026-12-23

### Added
- A guide for scanning and sorting new repos, for AI agents and people
  (`.claude/skills/scan-repos/`).
- The timeline's loading bar follows the download.

### Changed
- **Check:** a repo whose git host doesn't answer is tried less and less often, up to once every
  `BACKOFF_MAX_HOURS` (24). `0` goes back to every hour.
- The contributors page has its own folder, `contributors/`, out of `tree/`.

## 2026-12-22

### Added
- [Backups](README.md#backups) with restic: `gitreflector-backup`, off unless `BACKUP=1`.
- Tokens for Forgejo and Gitea sites (`FORGE_TOKEN_FILE`), and `gitreflector-admin token` to
  add, replace or remove one.
- cgit: a "sources" tab on every repo, with when each source was last checked and updated.
- `gitreflector-admin log` is in colour in a terminal.
- `TREE=0` turns the tree view off, and `TREE_JOBS` sets how many git processes read for it.

### Changed
- The tree view's build carries on where the last run stopped, and reads commits in parallel.

### Fixed
- On big sites the tree view's first build could never finish.

## 2026-12-21

### Added
- [Several sources](README.md#several-sources) for one repo: `also=<address>` in `repos.txt`,
  or `gitreflector-add --source` and `--main`.
- `gitreflector-admin trim --sources`: combine a repo with other hosts' mirrors of it.
- `gitreflector-admin kill`: stop the sync, or any other job, and all it started.
- Tab completion in bash for every command, with help text.
- Stats: blocked repos, owners and git hosts, with charts.
- Updates show the step and the command that is running.

### Changed
- **Check:** Anubis is never turned off when it fails. An update by hand stops there
  (`--ignore-anubis` goes on), and only `ANUBIS=0` turns it off.

### Fixed
- Anubis gave every visitor behind Cloudflare a much harder challenge.
- `BEHIND_CLOUDFLARE=1` works with a `real_ip_header` the operator already has.

## 2026-12-14

### Added
- Anubis in front of cgit (`ANUBIS=1`, off by default). Web archives' crawlers skip its
  challenge unless `ANUBIS_ALLOW_ARCHIVES=0`.
- `BLOCK_CRAWLERS`, `BLOCK_AI_CRAWLERS` and `ALLOW_ARCHIVE_CRAWLERS`, all off by default.
- `gitreflector-links`: chat links and backup places named in the mirrors' READMEs.
- Stats: charts of activity, failed repos, growth, commit age and repo sizes
  (`STATS_CHART_DAYS`, `STATS_HISTORY_DAYS`).

### Changed
- `config.env` is sorted into sections by topic, and updates tidy a server's copy into the same
  order. The 5 newest copies from before a tidy are kept. **Check:** comments of your own above
  git-reflector's settings are only in those copies.

## 2026-12-13

### Added
- `AUTO_REMOVE_BLOCKED=1` deletes blocked repos in the hourly run, for good (off by default).

### Changed
- **Check:** `trim` keeps one copy of a repo per git host. `TRIM_EACH_HOST=0` retires copies on
  other hosts too, as before.

## 2026-12-12

### Added
- cgit: the site's look with dark mode and a phone layout, files in colour, each repo's README
  on its about page, and links in commit messages.
- A Content-Security-Policy on cgit's pages, so nothing in a mirrored repo can run there.

## 2026-12-11

### Added
- Partial clones (`git clone --filter=blob:none`). Other filters are refused.
- `/repo_sources.txt`: the pages this mirror takes repos from.

## 2026-12-10

### Added
- The repo archive saves releases and issues from Forgejo and Gitea sites, not only GitHub.
- All of a release's files as one zip, made in the visitor's browser.
- `/repos.txt`: the repos this mirror follows, when each was added and from where.
- `gitreflector-admin attic`: check the folders of retired copies, and delete the safe ones.
- `gitreflector-doctor --quick`: check only that the basics are in place.
- Contributors: bots are shown by default, with icons, and can be shown alone. The homepage
  lists the top 5 humans and top 5 bots.
- Tree view: a search box in the menus that list repos.

### Security
- Repos that a source names on private or local addresses are skipped.

## 2026-12-09

### Added
- `gitreflector-admin screen`: run Repo Screening over the repos already here.
- `/moved.txt`: the list of trimmed repos.
- Change the reason or category of something already blocked by blocking it again.

### Changed
- **Check:** `trim` keeps the original over its forks, even with fewer commits.
  `TRIM_ORIGINAL=0` goes back to the most commits winning.

## 2026-12-08

### Added
- [Repo Screening](README.md#repo-screening) of new repos from sources, by
  [port-watch](https://github.com/4lwayz/portwatch-vi)'s rules (`SOURCE_SCREEN`, on by default).
- `gitreflector-add --user` and `--gitlab`: every repo of a GitHub or GitLab user or group.
- `gitreflector-admin unpack`: split an archive of several projects into their own mirrors.
- `gitreflector-admin log`: one log of every service.
- Admin tasks can wait for a running job, or stop it and start it again after (`--wait`,
  `--interrupt`).
- Mirrors of SHA-256 repos, in their own format.
- The blocklist records why and when, reads files, and is published at `/blocklist.txt`.
- With several domains, every domain is a web seed in the torrents.

### Changed
- The sync runs `SYNC_JOBS` repos at once and fetches only the ones that changed.
- The repo archive, tree view and stats run in a service of their own
  (`gitreflector-publish.service`), and so does the torrent (`gitreflector-torrent.service`), so
  they no longer hold up the next sync.
- cgit is up to date after every sync, without waiting for the tree view.
- Torrent snapshots are made once a day by default, not every 12 hours.
- A repo archive run stops after 15 minutes by default, not 30.
- New repos that are empty upstream are not mirrored (`SKIP_EMPTY`).
- Updates add settings that `config.env` lacks.

## 2026-12-07

### Added
- `onboard.sh`: a guided first install.
- `setup.sh`: one installer for every Linux system.
- The stats page, at `/stats/`.
- `gitreflector-admin categories import`: replace `categories.txt` from a file.

### Security
- Security headers, sandboxing, HSTS (off by default) and a firewall that lets only
  Cloudflare in (optional).
- nginx refuses requests for names it doesn't serve, and for the bare IP address
  (`tools/install-default-server.sh`).

## 2026-12-06

### Added
- `gitreflector-admin config`: show, set and toggle settings.
- `gitreflector-admin block`: a blocklist of repos never to mirror. `--remove` deletes them from
  disk too.
- The homepage's title, subtitle and donation addresses, set in `config.env`.
- `gitreflector-add --from` takes every repo on a Gitea or Forgejo site.

### Changed
- Setup stops early on a Linux release that is too old.

## 2026-12-05

### Added
- `gitreflector-add`: add repos to the list, by hand or from a page (`--from`,
  `REPO_SOURCES`).
- `gitreflector-admin`: categories, a check of the lists, a site banner, and `trim`, which folds
  copies of a repo into one mirror (`AUTO_TRIM` does it for new repos).
- A Docker image that runs a whole server.
- `tools/move-server.sh`: move the install to a new computer.
- A sync status panel on the homepage.
- `MIN_FREE_PERCENT` and `DISK_ALERT_PERCENT`: stop, and warn, when the disk is nearly full.

## 2026-12-04

### Added
- cgit groups repos by `categories.txt`, and its Idle column shows each repo's last commit.
- Several domains on one server.
- Tree view: a panel that says which repos a project copies or forks.

## 2026-12-03

First version: an hourly mirror of public git repos, with cgit, read-only clones, torrent
snapshots, RSS feeds and a homepage.

### Added
- The tree view, timeline and contributors pages, with milestones and news.
- The repo archive: release files, issues, pull requests and forks. Pull request commits and
  wikis are mirrored too.
- A warrant canary, and Keybase proofs per domain, under `/.well-known/`.
- `update.sh`, and automatic updates before every sync (`AUTO_UPDATE`).
- `gitreflector-doctor`: a health check that says how to fix what it finds.
- One choice of UTC or local time for the whole site.
