#!/usr/bin/env bash
# Find SELinux denials caused by the mirror stack and (optionally) allow them
# with a small local policy module.
#
#   sudo tools/selinux-fix.sh --check   # just show recent denials
#   sudo tools/selinux-fix.sh           # show the rules, ask, then install them
#
# Exercise the site first (open cgit, do a clone, let a sync run) so any
# denials have actually happened before you run this.
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "run as root"; exit 1; }
# shellcheck source=tools/progress.sh
. "$(dirname "$0")/progress.sh"
progress_start "Looking for SELinux denials"
if ! command -v audit2allow >/dev/null; then
    # shellcheck source=tools/distro.sh
    . "$(dirname "$0")/distro.sh"
    pkg_install semanage
fi

# Processes in the mirror stack (comm is truncated to 15 chars by the kernel)
pattern='comm="(nginx|fcgiwrap|cgit|git[^"]*|gitreflector-[^"]*|mktorrent|transmission[^"]*)"'
denials=$(ausearch -m AVC,USER_AVC -ts today 2>/dev/null | grep -E "$pattern" || true)

if [ -z "$denials" ] || ! grep -q denied <<<"$denials"; then
    echo "No SELinux denials from the mirror stack today. Nothing to do."
    exit 0
fi

echo "Recent denials:"
grep -o 'avc:  denied.*' <<<"$denials" | sed -E 's/ pid=[0-9]+//' | sort | uniq -c | sort -rn | head -20
[ "${1:-}" = "--check" ] && exit 1

work=$(mktemp -d); trap 'rm -rf "$work"; progress_stop' EXIT
cd "$work"
progress_step "Making the policy module"
audit2allow -M gitreflector-local <<<"$denials" >/dev/null
echo
echo "Proposed policy (gitreflector-local.te):"
echo "-----------------------------------------"
cat gitreflector-local.te
echo "-----------------------------------------"
progress_stop   # a question
read -r -p "Install this module? [y/N] " ans
if [ "$ans" = y ] || [ "$ans" = Y ]; then
    progress_start "Installing the policy module"
    semodule -i gitreflector-local.pp
    echo "Installed. Remove later with: semodule -r gitreflector-local"
else
    echo "Not installed."
fi
