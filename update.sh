#!/usr/bin/env bash
# Update a running server to the latest gitreflector:   sudo ./update.sh
# Pulls, reinstalls scripts, pages and settings, and swaps in the new tree view pages.
# Nothing is rebuilt: the next hourly sync brings the data up to date as usual.
set -euo pipefail
cd "$(dirname "$0")"
[ "$(id -u)" -eq 0 ] || { echo "run as root: sudo ./update.sh"; exit 1; }
if [ -d /etc/gitmirror ] && [ ! -d /etc/gitreflector ]; then
    echo "This server still uses the old gitmirror names: run sudo tools/migrate-from-gitmirror.sh once."
    exit 1
fi
# Pull as the checkout's owner (git refuses a repo owned by someone else)
sudo -u "$(stat -c %U .)" git pull --ff-only
# The new copy of the installer does the rest; with a tree view already built it only
# refreshes its pages (gitreflector-tree --pages) instead of building
exec tools/install-tree.sh
