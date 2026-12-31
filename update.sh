#!/usr/bin/env bash
# Update a running server to the latest git-reflector:   sudo ./update.sh
# Pulls, reinstalls scripts, pages and settings, and swaps in the new tree view pages.
# Nothing is rebuilt: the next hourly sync brings the data up to date as usual.
#
#   update.sh --auto     what gitreflector-update.service runs before every sync: only
#                        with AUTO_UPDATE=1 in config.env, and only when the repository
#                        has new commits; never asks for anything
#   update.sh --refresh  update, then refresh the whole site now: cgit's page cache is
#                        emptied and a full run starts in the background (sync, archive,
#                        and the tree view, timeline and contributors rebuilt from scratch)
#   update.sh --ignore-anubis  go on when Anubis (ANUBIS=1) doesn't work; without it the
#                        update stops there. Works with --refresh too. --auto never stops
#                        halfway: it does the rest, then fails so the problem is noticed
set -euo pipefail
cd "$(dirname "$0")"
[ "$(id -u)" -eq 0 ] || { echo "run as root: sudo ./update.sh"; exit 1; }
auto=0 refresh=0 anubis_errors=stop
for arg in "$@"; do
    case "$arg" in
        --auto) auto=1 ;;
        --refresh) refresh=1 ;;
        --ignore-anubis) anubis_errors=ignore ;;
        *) echo "usage: $0 [--auto | [--refresh] [--ignore-anubis]]"; exit 2 ;;
    esac
done
# Unattended, stopping halfway would leave the last steps undone: the next hour finds
# nothing new and doesn't try again
[ "$auto" = 0 ] || anubis_errors=later
if [ "$auto" = 1 ]; then
    AUTO_UPDATE=$( . /etc/gitreflector/config.env 2>/dev/null; echo "${AUTO_UPDATE:-0}")
    [ "$AUTO_UPDATE" = 1 ] || exit 0
    export GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes"
fi
# A sync still going from an earlier hour (the timer still starts this update when it
# fires) would have its unit rewritten under it: systemd lets the step that is running
# finish, but skips the rest of that run ("Current command vanished from the unit
# file"). Unattended, update next hour instead; by hand, go on and say what happens.
sync_state=$(systemctl show -p ActiveState --value gitreflector.service 2>/dev/null || true)
if [ "$sync_state" = activating ] || [ "$sync_state" = active ] || [ "$sync_state" = deactivating ]; then
    if [ "$auto" = 1 ]; then
        echo "a sync is still running; updating before the next one instead"
        exit 0
    fi
    echo "note: a sync is running. If this update changes gitreflector.service, systemd lets its"
    echo "      current step finish and skips the rest of this run; the next hourly run is normal."
fi
# Git runs as the checkout's owner (git refuses a repo owned by someone else)
owner=$(stat -c %U .)
as_owner() { if [ "$owner" = root ]; then "$@"; else runuser -u "$owner" -- "$@"; fi; }

# shellcheck source=tools/progress.sh
. tools/progress.sh
progress_start
[ "$auto" = 1 ] || echo "==> Checking the repository for a new version"
# In a terminal git may ask for a password, and the progress line would draw over the
# question: so it is first tried in a way that can't ask, and then without the line
fetched=0
if [ -n "$PROGRESS_PID" ]; then
    GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes" as_owner git fetch --quiet origin 2>/dev/null && fetched=1
    progress_stop
fi
if [ "$fetched" = 0 ] && ! as_owner git fetch --quiet origin; then
    echo "could not fetch from $(as_owner git remote get-url origin) (network, or credentials for a private repo?)"
    exit 1
fi
current=0
if [ "$(as_owner git rev-parse HEAD)" = "$(as_owner git rev-parse '@{u}')" ]; then
    current=1
    echo "git-reflector is up to date ($(as_owner git log -1 --format='%h %s'))"
    # By hand, reinstall anyway (e.g. after editing a file here); unattended, stop here
    [ "$auto" = 1 ] && exit 0
fi

# A quick doctor first (DOCTOR_BEFORE_UPDATE, on unless set to 0), so the log shows whether
# the basic files and folders were in place before the update. It only reports: problems
# don't stop the update, which may be what fixes them. Unattended, only warnings and
# problems are shown. The full check (sudo gitreflector-doctor) can take minutes.
doctor=$( . /etc/gitreflector/config.env 2>/dev/null; echo "${DOCTOR_BEFORE_UPDATE:-1}")
if [ "$doctor" = 1 ] && grep -qs -- '--quick)' /usr/local/bin/gitreflector-doctor; then   # (one from before --quick is skipped)
    echo "==> Quick doctor, before updating (DOCTOR_BEFORE_UPDATE=0 in config.env turns this off)"
    rc=0   # (set -e: a non-zero exit here must not end the update)
    if [ "$auto" = 1 ]; then /usr/local/bin/gitreflector-doctor --quick -q || rc=$?; else /usr/local/bin/gitreflector-doctor --quick || rc=$?; fi
    [ "$rc" -eq 0 ] || echo "    the doctor found problems (above); updating anyway"
    echo
fi

if [ "$current" = 0 ]; then
    # Your own lists in this checkout are never replaced: any you changed are put aside,
    # the update runs, and they go back exactly as they were (whatever the update did).
    # The copies the server uses, in /etc/gitreflector, are never touched by updates.
    keep=(repos.txt categories.txt milestones.txt news.txt)
    aside=$(mktemp -d)
    restore() {
        local f
        for f in "${keep[@]}"; do
            if [ -e "$aside/$f" ]; then cp -p "$aside/$f" "$f"
            elif [ -e "$aside/$f.deleted" ]; then rm -f "$f"; fi
        done
        rm -rf "$aside"
    }
    trap restore EXIT
    for f in "${keep[@]}"; do
        as_owner git ls-files --error-unmatch "$f" >/dev/null 2>&1 || continue
        as_owner git diff --quiet HEAD -- "$f" && continue
        if [ -e "$f" ]; then cp -p "$f" "$aside/$f"; else touch "$aside/$f.deleted"; fi
        as_owner git checkout -q HEAD -- "$f"
        echo "keeping your $f"
    done
    # Fast-forward only: local commits, or edits to other files that clash, are never overwritten
    if ! as_owner git merge --ff-only --quiet '@{u}'; then
        echo "cannot fast-forward $(pwd) to the repository's version: it has local commits or changes"
        exit 1
    fi
    restore
    trap - EXIT
    echo "updated to $(as_owner git log -1 --format='%h %s')"
fi
# The new copy of the installer does the rest; with a tree view already built it only
# refreshes its pages (gitreflector-tree --pages) instead of building
REFRESH=$refresh ANUBIS_ERRORS=$anubis_errors exec tools/install-tree.sh
