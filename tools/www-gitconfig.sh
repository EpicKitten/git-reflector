#!/usr/bin/env bash
# Writes the git settings cgit and git-http-backend read (GIT_CONFIG_GLOBAL in nginx's
# config), adding only the ones the file lacks: a value already there, set by hand or by
# an older install, is never changed. setup.sh, tools/install-tree.sh (every update) and
# the Docker image's entrypoint run it.
#   tools/www-gitconfig.sh [FILE]     # default /etc/gitreflector/www-gitconfig
#
# - safe.directory=*: the web user may read repos the gitreflector user owns
# - partial clones (git clone --filter=blob:none): the server sends commits and trees
#   first, and each file only when a checkout needs it. Only blob:none is allowed: other
#   filters (tree:<depth>, sparse:oid) make the server do much more work per clone. A
#   filter that isn't allowed fails the clone with an error from the server.
#   allowReachableSHA1InWant lets a partial clone fetch those files later by their id.
#   The filter limits need git 2.28 or newer; older git ignores them and allows every filter.
set -euo pipefail
file=${1:-/etc/gitreflector/www-gitconfig}
[ -e "$file" ] || install -m 644 /dev/null "$file"
set_missing() {
    git config --file "$file" --get-all "$1" >/dev/null 2>&1 || git config --file "$file" "$1" "$2"
}
set_missing safe.directory '*'
set_missing uploadpack.allowFilter true
set_missing uploadpack.allowReachableSHA1InWant true
set_missing uploadpackfilter.allow false
set_missing uploadpackfilter.blob:none.allow true
