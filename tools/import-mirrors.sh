#!/usr/bin/env bash
# Import bare mirrors made elsewhere (another backup tool, another server) into the
# mirror tree, so they are served, synced and snapshotted like the rest.
#
#   sudo tools/import-mirrors.sh /path/to/copied/mirrors [DEST]
#
# SRC holds <owner>/<repo>.git bare repos, copied over with rsync. An optional
# SRC/manifest.tsv says which upstreams are still there, one line per repo:
#   <owner>/<repo>.git <TAB> live|gone <TAB> upstream URL
# Without it every repo counts as live, upstream https://github.com/<owner>/<repo>.
# DEST defaults to MIRROR_ROOT from /etc/gitreflector/config.env. Each repo goes to
# DEST/<owner>/<repo>.git, owned by gitreflector.
#
# Repos are MOVED out of SRC, not copied, so no extra disk space is needed (put SRC on
# the same filesystem as DEST). A repo already in DEST is updated from SRC and its
# source copy deleted once that succeeds. Anything that fails stays in SRC, so a
# re-run picks it up. KEEP_SOURCE=1 copies instead and leaves SRC untouched.
#
# Safe to re-run: repos already on the server are updated, never pruned, so refs
# only get added or moved. All ref namespaces are copied (heads, tags, pull,
# archive), not just branches.
#
# Live repos get the origin gitreflector-sync sets up and are added to repos.txt, so
# the hourly sync keeps their branches and tags current. Gone repos get no origin and
# are commented out of repos.txt, so they stay frozen as archived copies, and are
# marked gone (as gitreflector-sync would) so the tree view shows when they went.
set -euo pipefail

SRC=${1:?usage: $0 SRC_MIRRORS_DIR [DEST_DIR]}
CONFIG=${GITREFLECTOR_CONFIG:-/etc/gitreflector/config.env}
STATE_DIR=$( [[ -f $CONFIG ]] && . "$CONFIG"; echo "${STATE_DIR:-/var/lib/gitreflector}")
DEST=${2:-$( [[ -f $CONFIG ]] && . "$CONFIG"; echo "${MIRROR_ROOT:-/srv/git/mirrors}")}
USER_=${GIT_USER:-gitreflector}
KEEP_SOURCE=${KEEP_SOURCE:-0}
[[ $(id -u) -eq 0 ]] || { echo "error: run with sudo" >&2; exit 2; }
SRC=$(cd "$SRC" && pwd)
if [[ -d $DEST && $(cd "$DEST" && pwd -P) == $(cd "$SRC" && pwd -P) ]]; then
  echo "error: SRC is the server tree itself ($DEST). rsync the mirrors to a separate" >&2
  echo "folder (e.g. /srv/git/incoming) and import from there." >&2
  exit 2
fi

# In a terminal, a line under the output shows how far it is
# shellcheck source=tools/progress.sh
. "$(dirname "$0")/progress.sh"
progress_start "Importing"

isrepo() { as git -c safe.directory="*" -C "$1" rev-parse --is-bare-repository > /dev/null 2>&1; }

as() { sudo -u "$USER_" "$@"; }

# Match gitreflector.service (UMask=0002, setgid 2775 dirs) so the hourly sync can
# write to what we import.
umask 0002

# Don't import while gitreflector-sync is fetching into the same tree: pause the
# hourly timer, wait out a run in progress, and turn the timer back on at exit.
if systemctl list-unit-files gitreflector.timer > /dev/null 2>&1 \
   && systemctl is-active --quiet gitreflector.timer; then
  systemctl stop gitreflector.timer
  trap 'systemctl start gitreflector.timer; progress_stop' EXIT
  while systemctl is-active --quiet gitreflector.service; do
    echo "waiting for the running git-reflector sync to finish..."; sleep 30
  done
fi

declare -A STATE URL
if [[ -f $SRC/manifest.tsv ]]; then
  while IFS=$'\t' read -r rel state url; do
    [[ -n $rel ]] || continue
    STATE[$rel]=$state; URL[$rel]=$url
  done < "$SRC/manifest.tsv"
else
  echo "warning: no manifest.tsv in $SRC, descriptions will not say which upstreams are gone" >&2
fi

as mkdir -p "$DEST"
new=0 updated=0 failed=0
LIVE_URLS=() GONE_URLS=()
shopt -s nullglob
repos=("$SRC"/*/*.git)
for repo in "${repos[@]}"; do
  rel=${repo#"$SRC"/}
  progress_step "Importing: $((new + updated + failed)) of ${#repos[@]} done, now $rel"
  D=$DEST/$rel
  url=${URL[$rel]:-https://github.com/${rel%.git}}
  if [[ ${STATE[$rel]:-live} == gone ]]; then
    desc="Archived copy of $url (upstream gone)"
  else
    desc="Mirror of $url"
  fi

  # A half-copied source (rsync still running or cut off) has no HEAD/objects yet.
  if ! isrepo "$repo"; then
    echo "FAILED $rel: source copy is incomplete, re-run rsync" >&2; failed=$((failed + 1)); continue
  fi
  # A folder at the destination that isn't a repo: clear it if empty, else stop.
  if [[ -d $D ]] && ! isrepo "$D"; then
    if [[ -z $(ls -A "$D") ]]; then
      rmdir "$D"
    else
      echo "FAILED $rel: $D exists but is not a git repo, move it aside" >&2
      failed=$((failed + 1)); continue
    fi
  fi

  if [[ -d $D ]]; then
    # Update: fetch every ref, no --prune, so nothing on the server is ever deleted.
    if ! as git -c safe.directory="*" -C "$D" fetch --quiet "$repo" '+refs/*:refs/*'; then
      echo "FAILED update $rel" >&2; failed=$((failed + 1)); continue
    fi
    updated=$((updated + 1))
    # Everything is on the server now, so the source copy can go.
    [[ $KEEP_SOURCE == 1 ]] || rm -rf "$repo"
  elif [[ $KEEP_SOURCE == 1 ]]; then
    as mkdir -p "$(dirname "$D")"
    if ! as git -c safe.directory="*" clone --quiet --mirror "$repo" "$D"; then
      echo "FAILED clone $rel" >&2; as rm -rf "$D"; failed=$((failed + 1)); continue
    fi
    new=$((new + 1))
  else
    # Move, not copy: on the same filesystem this is instant and needs no extra space.
    as mkdir -p "$(dirname "$D")"
    if ! mv "$repo" "$D"; then
      echo "FAILED move $rel" >&2; failed=$((failed + 1)); continue
    fi
    # The copy may come from Windows and from whoever ran rsync: hand it to gitreflector
    # with group write (as the service expects) and drop Windows-only git settings.
    chown -R "$USER_:$USER_" "$D"
    chmod -R u+rwX,g+rwX,o+rX,o-w "$D"
    find "$D" -type d -exec chmod g+s {} +
    as git -C "$D" config --unset core.ignorecase || true
    as git -C "$D" config --unset core.symlinks || true
    as git -C "$D" config core.filemode true
    new=$((new + 1))
  fi

  # origin: the import's own (local path) or a dead upstream goes away. Live repos get
  # the same origin gitreflector-sync sets up, so the hourly sync keeps them current.
  # Its refspecs and prune only touch refs/heads and refs/tags; refs/archive and
  # refs/pull from the backup are never fetched over or pruned.
  as git -C "$D" remote remove origin 2>/dev/null || true  # its notes list every branch
  if [[ ${STATE[$rel]:-live} == live ]]; then
    as git -C "$D" remote add origin "$url"
    as git -C "$D" config --replace-all remote.origin.fetch '+refs/heads/*:refs/heads/*'
    as git -C "$D" config --add remote.origin.fetch '+refs/tags/*:refs/tags/*'
    as git -C "$D" config remote.origin.prune true
    LIVE_URLS+=("$url")
  else
    GONE_URLS+=("$url")
    # Mark it gone the way gitreflector-sync does, so stats, the updates feed and the
    # tree view all show it as kept after it disappeared upstream.
    gone_name=${rel%.git}
    marker=$STATE_DIR/gone/${gone_name%%/*}@${gone_name#*/}
    if [[ ! -e $marker ]]; then
      as mkdir -p "$STATE_DIR/gone"
      as touch "$marker"
      printf '%s\tgone\t%s\t%s\t%s\n' "$(date -u +%FT%TZ)" "$gone_name" "$gone_name is no longer accessible on its git host" \
        "Reason: gone upstream before it was imported. The imported copy is preserved here." | as tee -a "$STATE_DIR/events.tsv" > /dev/null
    fi
  fi

  # Never expire anything: archived refs and their objects must survive gc.
  as git -C "$D" config gc.pruneExpire never
  as git -C "$D" config gc.reflogExpire never
  as git -C "$D" config gc.reflogExpireUnreachable never
  echo "$desc" | as tee "$D/description" > /dev/null
  as git -C "$D" update-server-info
  echo "ok  $rel"
done

# Keep gitreflector-sync's list in step: add live repos it doesn't have yet, and comment
# out gone ones (fetching them would fail every hour). Comments are kept, so this is
# easy to undo by hand.
REPO_LIST=$( [[ -f $CONFIG ]] && . "$CONFIG"; echo "${REPO_LIST:-}")
if [[ -n $REPO_LIST && -f $REPO_LIST ]]; then
  norm() { local u=${1,,}; u=${u%/}; echo "${u%.git}"; }
  cp -p "$REPO_LIST" "$REPO_LIST.bak"
  declare -A GONE LISTED
  for u in "${GONE_URLS[@]}"; do GONE[$(norm "$u")]=1; done
  tmp=$(mktemp); commented=0 added=0
  while IFS= read -r line || [[ -n $line ]]; do
    u=${line%%#*}; u=${u%%[[:space:]]also=*}; u=${u//[[:space:]]/}   # the main address, not also=<extra source>
    if [[ -n $u && -n ${GONE[$(norm "$u")]:-} ]]; then
      echo "# gone upstream, archived copy kept: ${line%%#*}" >> "$tmp"; commented=$((commented + 1))
    else
      [[ -n $u ]] && LISTED[$(norm "$u")]=1
      printf '%s\n' "$line" >> "$tmp"
    fi
  done < "$REPO_LIST"
  for u in "${LIVE_URLS[@]}"; do
    if [[ -z ${LISTED[$(norm "$u")]:-} ]]; then
      # Say when, like gitreflector-add; the blank line below ends the group
      (( added )) || echo "# added $(date -u +%F) with import-mirrors.sh" >> "$tmp"
      echo "$u" >> "$tmp"; LISTED[$(norm "$u")]=1; added=$((added + 1))
    fi
  done
  (( added )) && echo >> "$tmp"
  cat "$tmp" > "$REPO_LIST"; rm -f "$tmp"
  echo "$REPO_LIST: $added added, $commented gone ones commented out (backup: $REPO_LIST.bak)"
else
  echo "warning: no git-reflector repo list found; the hourly sync won't update these repos" >&2
fi

# Fedora/SELinux: label the tree so nginx can read it.
if command -v restorecon > /dev/null; then
  progress_step "Setting SELinux labels"
  restorecon -R "$DEST"
fi

# Moved repos leave owner folders behind in SRC. A copied mirror tree can also hold
# hidden .<repo>.git.partial folders: repos gitreflector-sync was still building when
# the copy was made. They never finished, the real repo came over (or the sync builds
# it again), so they go too. .<repo>.git.broken-* folders are repos the sync set aside
# and may hold work: those are kept and listed.
if [[ $KEEP_SOURCE != 1 ]]; then
  progress_step "Clearing up $SRC"
  find "$SRC" -mindepth 2 -maxdepth 2 -type d -name '.*.git.partial' -prune -exec rm -rf {} +
  find "$SRC" -mindepth 1 -maxdepth 1 -type d -empty -delete
  left=$(find "$SRC" -mindepth 2 -maxdepth 2 | sed "s|^$SRC/||")
  if [[ -n $left ]]; then
    echo "left in $SRC (not repos this tool imports; look before deleting):"
    head -n 20 <<< "$left" | sed 's/^/  /'
    n_left=$(wc -l <<< "$left")
    if [[ $n_left -gt 20 ]]; then echo "  ... $n_left in all"; fi
  else
    rmdir "$SRC" 2>/dev/null && echo "$SRC was empty and is removed"
  fi
fi

echo "done: $new new, $updated updated, $failed failed -> $DEST"
[[ $failed -eq 0 ]]
