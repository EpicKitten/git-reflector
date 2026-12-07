#!/usr/bin/env bash
# Stops setup early on a system too old for git-reflector, saying what it found and what
# is needed, instead of failing halfway through installing packages.
#
#   tools/check-os.sh          before installing: the distribution and its release
#   tools/check-os.sh --tools  after installing: the git and Python that are there
#
# Needed: Debian 12+, Ubuntu 22.04+, Fedora 38+, RHEL/Alma/Rocky/CentOS Stream 9+,
# openSUSE Leap 16+ or Tumbleweed, or Arch (rolling, so any); Python 3.9+ (the scripts
# use its features) and git 2.32+ (the sync's repacking).
# Another distribution only gets a warning: the check after installing still runs.
# GITREFLECTOR_SKIP_OS_CHECK=1 skips both, for a system you know has what is needed.
set -euo pipefail
[ "${GITREFLECTOR_SKIP_OS_CHECK:-0}" != 1 ] || exit 0

mode=${1:-}
fail() {
    echo "ERROR: $1"
    shift
    printf '       %s\n' "$@"
    if [ "$mode" = --tools ]; then echo "       Setup stopped after installing packages; nothing else was changed."
    else echo "       Nothing was installed or changed."; fi
    echo "       (GITREFLECTOR_SKIP_OS_CHECK=1 skips this check.)"
    exit 1
}
# at_least <have> <need>: version <have> is <need> or newer
at_least() { printf '%s\n%s\n' "$2" "$1" | sort -V -C; }

if [ "${1:-}" = --tools ]; then
    have=$(python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null || echo none)
    [ "$have" != none ] && at_least "$have" 3.9 ||
        fail "Python $have is too old: git-reflector needs Python 3.9 or newer." \
             "Upgrade the operating system to a supported release (see README, Install)."
    have=$(git --version 2>/dev/null | awk '{print $3}')
    [ -n "$have" ] && at_least "$have" 2.32 ||
        fail "git ${have:-none} is too old: git-reflector needs git 2.32 or newer." \
             "Upgrade the operating system to a supported release (see README, Install)."
    exit 0
fi

[ -r /etc/os-release ] || { echo "warning: no /etc/os-release, so the release can't be checked; carrying on"; exit 0; }
# shellcheck source=/dev/null
. /etc/os-release
id=${ID:-unknown} ver=${VERSION_ID:-0} name=${PRETTY_NAME:-$id $ver}
case "$id" in
    debian) need=12 ;;
    ubuntu) need=22.04 ;;
    fedora) need=38 ;;
    rhel|almalinux|rocky|centos|ol) need=9 ;;
    opensuse-leap|sles) need=16 ;;
    # Rolling releases: whatever is installed is current
    arch|opensuse-tumbleweed|opensuse-slowroll) exit 0 ;;
    *)
        # A derivative (Mint, Pop!_OS, Manjaro, ...) names its base in ID_LIKE
        echo "warning: $name isn't one of the systems git-reflector is made for (Debian, Ubuntu,"
        echo "         Fedora, RHEL and its rebuilds, openSUSE, Arch)${ID_LIKE:+; it is like: $ID_LIKE}."
        echo "         Carrying on, and checking git and Python after installing packages."
        exit 0 ;;
esac
at_least "$ver" "$need" ||
    fail "$name is too old for git-reflector: it needs ${NAME:-$id} $need or newer." \
         "Its packages are too old (git, Python) or missing (fcgiwrap, cgit), and a release this" \
         "old gets no security updates. Install a current release, or upgrade this one."
exit 0
