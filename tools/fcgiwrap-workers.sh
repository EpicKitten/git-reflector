#!/usr/bin/env bash
# How many fcgiwrap processes answer cgit and clones. fcgiwrap starts one by default, and
# one answers one request at a time: a single slow clone then holds up every cgit page.
#   tools/fcgiwrap-workers.sh --count [FCGI_WORKERS]   print the number to start:
#        FCGI_WORKERS, or for 0 (automatic) two per CPU, at least 4 and at most 16
#   systemctl cat UNIT | tools/fcgiwrap-workers.sh --dropin N
#        print a systemd drop-in that starts the unit's own command with N of them. Exit
#        status 3 when the operator set a number in the unit (-c): that one stays
# tools/install-security.sh runs both on a server; docker/entrypoint.sh the first.
set -euo pipefail
usage() { echo "usage: $0 --count [FCGI_WORKERS] | --dropin N" >&2; exit 2; }
case "${1:-}" in
    --count)
        n=${2:-0}
        if [[ ! $n =~ ^[0-9]{1,3}$ ]]; then
            echo "!!  FCGI_WORKERS=$n is not a number from 0 to 999; using 0 (automatic)" >&2
            n=0
        fi
        n=$((10#$n))
        if [ "$n" = 0 ]; then
            n=$(( $(nproc 2>/dev/null || echo 1) * 2 ))
            [ "$n" -ge 4 ] || n=4
            [ "$n" -le 16 ] || n=16
        fi
        echo "$n" ;;
    --dropin)
        [[ ${2:-} =~ ^[1-9][0-9]*$ ]] || usage
        # The unit's command, without the drop-in this script made before. "systemctl cat"
        # writes "# <path>" above each file; an empty ExecStart= forgets the ones before it.
        cmd=$(awk '
            /^# \// { ours = ($0 ~ /\/gitreflector-workers\.conf$/); next }
            !ours && /^ExecStart[ \t]*=/ { sub(/^ExecStart[ \t]*=[ \t]*/, ""); cmd = $0 }
            END { print cmd }')
        [ -n "$cmd" ] && [[ $cmd != *\\ ]] || { echo "no single ExecStart= line in the unit" >&2; exit 1; }
        prog=${cmd%%[[:space:]]*} args=""
        [[ $cmd != *[[:space:]]* ]] || args=" ${cmd#*[[:space:]]}"
        [[ $prog == *fcgiwrap ]] || { echo "the unit starts $prog, not fcgiwrap" >&2; exit 1; }
        [[ ! $args =~ [[:space:]]-[a-z]*c ]] || exit 3
        # With braces systemd passes all of the options as one word, which only works for a
        # single option; without them each is a word of its own. -c goes first, so that a -c
        # in the operator's DAEMON_OPTS, read after it, wins.
        args=${args//'${DAEMON_OPTS}'/'$DAEMON_OPTS'}
        cat <<EOF
# Written by git-reflector (tools/install-security.sh, which update.sh runs) from
# FCGI_WORKERS in /etc/gitreflector/config.env: how many requests for cgit and clones are
# answered at once. fcgiwrap's own default is one.
[Service]
ExecStart=
ExecStart=$prog -c $2$args
EOF
        ;;
    -h|--help) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//' ;;
    *) usage ;;
esac
