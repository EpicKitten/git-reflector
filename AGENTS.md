# AGENTS.md (git-reflector)

Notes for AI coding agents (and people) changing git-reflector. README.md covers what it
does and how to run it; this file covers how to change it safely.

## What this is

A read-only mirror server for public git repos from any git host. There is no
database, no build step and no package manager. The only daemon is nginx; the rest is
an hourly systemd oneshot (`gitreflector.service`): `gitreflector-sync` (repos in parallel,
`SYNC_JOBS`) → `gitreflector-admin trim --auto` → `gitreflector-tree --cgit` (cgit's groups,
Idle dates and lists of links and files, so cgit is current every hour), which then starts a second oneshot
(`gitreflector-publish.service`, which runs `gitreflector-publish`): `gitreflector-github` → `gitreflector-tree` →
`gitreflector-stats`, and once per `TORRENT_EVERY_HOURS` a third (`gitreflector-torrent.service`,
`gitreflector-torrent`; in Docker it is the publish run's last step). With `BACKUP=1` (off
by default) it also starts `gitreflector-backup.service` (`gitreflector-backup`, as root:
a restic backup) once per `BACKUP_EVERY_HOURS`. Those run beside
the next sync, so anything in them must cope with mirrors changing underneath; the sync and the torrent take
a per-repo lock (`$STATE_DIR/locks/<owner>@<repo>.lock`, flock) around fetching and linking.

- `bin/`: the hourly jobs, and the admin commands (`gitreflector-add`, `gitreflector-admin`,
  `gitreflector-doctor`, `gitreflector-links`). Bash (`gitreflector-sync`, `gitreflector-torrent`,
  `gitreflector-publish`, `gitreflector-backup`, `gitreflector-doctor`, `gitreflector-links`) and
  Python 3 with the standard library only (`gitreflector-tree`, `gitreflector-github`,
  `gitreflector-stats`).
- `completions/gitreflector`: tab completion in bash for everything in `bin/`, with help text.
- `web/`: the homepage. `tree/`: tree view and timeline pages.
  `timeline/` and `contributors/`: the timeline and contributors pages, which use the tree view's data, `common.js`,
  `static.js` and `style.css`; `gitreflector-tree` publishes it.
  `archive/`: the repo archive page. `stats/`: the stats page. All plain HTML, CSS and JavaScript, no frameworks.
- `nginx/`, `cgit/`, `systemd/`: config templates the installers fill in.
- `setup.sh`: fresh installs on any Linux system (`setup-debian.sh` and
  `setup-fedora.sh` are kept as wrappers that run it). What differs between systems
  (packages, paths, SELinux, firewall) is detected there, and package names live in
  `tools/distro.sh`. `update.sh`: updates a running
  server. `tools/install-tree.sh`: brings an older install up to date (config, nginx,
  folders). `tools/`: the rest of what setup and updates run, one-off helpers, and code the
  commands share (`progress.sh`, `gitreflector_progress.py`, `gitreflector_issues.py`).

## Pushing `main` deploys

Servers with `AUTO_UPDATE=1` pull `main` and run `update.sh --auto` before every
hourly sync. A push to `main` is a release: don't push anything that is half done or
breaks a running server. Every change has to work on an existing install, not just a
fresh one. A new setting only needs to go in `config.env`: every update adds settings an
install's config.env lacks, with their comment and default (`gitreflector-admin config
--fill`, run by `tools/install-tree.sh`), and never changes a value already there. If it
needs new folders or nginx changes, add them to `update.sh` or `tools/install-tree.sh` so
they are applied in place, and don't overwrite what the operator already has.

**Every change goes on a new branch and through a pull request.** Start each piece of
work on a fresh branch cut from the latest `main` (`git fetch` first), not on the branch
of earlier work, even one already merged. Open a PR for it and let it be merged there.
Never commit or push to `main` directly.

## Rules

- **The name is git-reflector** in prose and on the pages. Commands, files, the
  service, the system user, paths and localStorage keys stay `gitreflector`: renaming
  them would break every running install.
- **Don't commit the example lists by accident.** `repos.txt`, `categories.txt`,
  `milestones.txt` and `news.txt` are examples, and a maintainer's checkout often has local edits to
  them. Stage files by name, never `git add -A` or `git add .`. The installers never
  overwrite the copies in `/etc/gitreflector/`; keep it that way.
- **Line endings are LF** (`.gitattributes`). Everything runs on Linux. Editors and
  scripts on Windows must not write CRLF (in Python, `open(..., newline="\n")`).
- **Keep the two homepages in step.** `web/index.html` (one site) and
  `web/index-multi.html` (several domains) share most of their markup, CSS and script.
  A change to one almost always belongs in both.
- **Keep pages CSP-clean.** The tree view, timeline, contributors, stats and archive are
  served with a strict Content-Security-Policy (`nginx/tree.inc`): no inline scripts,
  no inline styles, no outside requests. cgit's pages get one too (`nginx/security.inc`):
  no inline scripts or outside requests there either, so anything added to cgit goes in
  `tree/cgit.js` or `tree/cgit.css`. Scripts and styles go in their own files under
  `tree/`, `timeline/`, `contributors/`, `archive/` or `stats/`. A file added under `tree/`, `timeline/` or `contributors/` also goes in `ASSETS` or `PAGES`
  in `bin/gitreflector-tree`, so it is installed and its version hash changes.
- **What's installed.** Bash, coreutils, git, curl and Python's standard library are
  there, plus Pygments and Python-Markdown, which only cgit's filters
  (`cgit/gitreflector-highlight`, `cgit/gitreflector-about`) use; the hourly jobs stay
  standard library only. Anubis (`ANUBIS=1`, `tools/install-anubis.sh`) is optional and
  the operator installs it; so is restic (`BACKUP=1`), which only `gitreflector-backup` uses. Debian/Ubuntu and Fedora/RHEL must keep working, and nothing
  new may assume one package manager or path: detect it in `setup.sh` or
  `tools/distro.sh`.
- **Mirrors are never deleted or rewritten.** Work that upstream rewrites or deletes is
  kept (`refs/archive/`, `refs/forks/`, `refs/sources/`), and repos that disappear are frozen, not
  removed. Don't add pruning. The exceptions are run by an operator, by hand:
  `gitreflector-admin trim` folds a copy's refs into the kept mirror first, and moves its
  folder to `.attic/` instead of deleting it; `gitreflector-admin attic --clean` deletes
  such a folder only after checking that all its refs are in the kept mirror, and asking
  them to type yes; `gitreflector-admin block --remove` deletes
  repos the operator names, for good, after showing what goes and asking them to type yes.
  Nothing that runs on its own (the hourly jobs, `trim --auto`, `--sources`) may delete,
  with one exception the operator turns on: `AUTO_REMOVE_BLOCKED=1` (off by default) has
  `trim --auto` delete blocked repos as `block --remove` would, capped per run.
- **Not only GitHub.** The mirror works with any host that serves
  `https://<host>/<owner>/<repo>`. Text that users see says "git host", not "GitHub".
  The exception is something that really is about GitHub: its token, its API limits and
  the DMCA notices. The repo archive (`gitreflector-github`, named before it read other
  hosts) also covers Forgejo and Gitea. What those sites answer is untrusted: any host can
  end up in `repos.txt`.
- **Times:** the homepage toggle sets the site-wide choice in localStorage
  `gitreflector.time` (`"utc"`, the default, or `"local"`). Every page that shows a time
  follows it, and labels the time with its zone. The timeline can also pick another
  zone (`tree.zone`). New pages that show times should follow `gitreflector.time` too.
- **Long steps show a spinner.** Anything a person can run in a terminal and that may take
  more than a second or two without printing (the network, git over many mirrors, packages,
  `find`, `chown` or `du` over the mirrors, waiting for another job) shows that it is still going.
  Use the shared helpers, don't write another one:
  - Shell: source `tools/progress.sh` and call `progress_start`. `==> ...` headings name the
    step; without them use `progress_step "Reading the mirrors: 12 of 80"`.
  - Python: `gitreflector_progress` (`tools/gitreflector_progress.py`), with `spin.spinner`,
    `spin.step` and `spin.track`. `gitreflector-admin` and the others already run inside a
    spinner, so a new command or loop there only needs `spin.step` or `spin.track`.
  - Say how far it is (`12 of 80`) whenever the total is known.
  - Stop it before anything that asks a question on the terminal (`read`, certbot, gpg, an SSH
    or git password) or draws its own line: `progress_stop`, or `with spin.paused():`.
  - A shell script that sets an `EXIT` trap after `progress_start` calls `progress_stop` in it, and
    doesn't use a bare `wait`, which may wait for the spinner.
  - Without a terminal (the hourly jobs, a pipe, a file) nothing is drawn, so the log still needs its
    own regular progress lines.
- **Private data stays private.** Author emails stay in `$STATE_DIR` and never reach
  published files. Tokens live in files under `/etc/gitreflector/`, never in the repo; the backup's
  password and address are in `/etc/gitreflector/restic.env`, never in `config.env` or a log.
- **Docs move with the code.** A new setting goes in `config.env` (commented) and in
  README's settings table; a new file goes in README's Layout list; a new address goes
  in the "What you get" table. A new or changed command or option goes in
  `completions/gitreflector` too, with a short help text. A change that an operator or visitor
  would notice gets a line in `CHANGELOG.md`, under the day it was written, marked **Check** if
  it changes how a running server behaves or needs something from the operator.

## Checking a change

There is no test suite. Before committing:

```sh
for f in bin/gitreflector-sync bin/gitreflector-torrent bin/gitreflector-publish bin/gitreflector-backup bin/gitreflector-doctor bin/gitreflector-links update.sh setup*.sh onboard.sh tools/*.sh completions/gitreflector; do bash -n "$f"; done
python3 -B -m py_compile bin/gitreflector-tree bin/gitreflector-github bin/gitreflector-stats bin/gitreflector-add bin/gitreflector-admin tools/nginx-well-known.py tools/nginx-security.py tools/nginx-anubis.py tools/move-fetchable.py tools/gitreflector_progress.py tools/gitreflector_issues.py cgit/gitreflector-highlight cgit/gitreflector-about cgit/gitreflector-commit
node --check tree/*.js timeline/timeline.js contributors/contributors.js archive/archive.js stats/stats.js
```

- **Sync:** run it against a few local repos: put `file://` URLs in a test `repos.txt`
  and point `MIRROR_ROOT`, `STATE_DIR` and the other paths at a scratch folder.
- **Spinners:** run the command in a real terminal (or under `script -qec "..." /dev/null`), and
  again with `| cat`: the second must print no spinner and no escape codes.
- **Pages:** serve the folder with `python3 -m http.server --bind 127.0.0.1` and look
  in a browser at phone (375px) and desktop widths. Check UTC and local time if the page
  shows times.
- **nginx changes:** run `nginx -t` with the change on a real install. Say plainly if
  you couldn't.

## Style

- Comments and user-facing text are plain, short sentences that say what happens and
  why. Avoid jargon on the pages.
- Shell scripts use `set -euo pipefail`, except `gitreflector-sync` (`set -uo pipefail`),
  which has to carry on past one repo's failure. Keep to what both GNU tools and the target
  distros' bash support.
- Commit messages: a one-line summary of the change, a short body when the reason
  isn't obvious.
