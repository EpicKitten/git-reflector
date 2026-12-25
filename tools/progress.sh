# Shows that a long run is still going, and what it is busy with. Sourced by
# tools/install-tree.sh and tools/move-server.sh (not run on its own):
#
#   . tools/progress.sh
#   progress_start   from here on, a line under the output says which step is running, for
#                    how long, and the command it is waiting for:
#                      ⠹ Security headers, 42s: systemctl reload nginx
#   progress_stop    ends that, before something that asks questions on the terminal or
#                    draws its own line. progress_start can be called again after it.
#
# Everything the script and the scripts it runs print goes through a loop in the
# background, the only one that writes to the terminal, so the line never gets mixed up
# with the output. The step is the last "==> ..." heading, and the command is looked up in
# /proc, so the scripts don't have to say what they are doing. Does nothing when the
# output isn't a terminal (update.sh --auto, a file, a pipe).

PROGRESS_PID=""

# progress_command <pid> <pid to leave out>: PROGRESS_CMD is the command <pid> waits for:
# its child, that one's child and so on, down to the last. Empty when it runs none.
progress_command() {
    local pid=$1 skip=$2 kid kids next arg
    PROGRESS_CMD=""
    while :; do
        kids="" next=""
        { read -r kids < "/proc/$pid/task/$pid/children"; } 2>/dev/null || true
        for kid in $kids; do
            [ "$kid" = "$skip" ] || { next=$kid; break; }
        done
        [ -n "$next" ] || break
        pid=$next
    done
    [ "$pid" != "$1" ] || return 0
    { while IFS= read -r -d '' arg; do PROGRESS_CMD+="$arg "; done < "/proc/$pid/cmdline"; } 2>/dev/null || true
    PROGRESS_CMD=${PROGRESS_CMD//[[:cntrl:]]/ }
    PROGRESS_CMD=${PROGRESS_CMD% }
    case "$PROGRESS_CMD" in "sleep "*) PROGRESS_CMD="" ;; esac   # a loop that waits: says nothing
}

# progress_show <main pid>: prints what it reads, with the line below it
progress_show() {
    local main=$1 me=$BASHPID line="" part step="Starting" since=$SECONDS open=0 rc i=0 text size cols=80
    local frames=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
    # Ctrl-C stops the update, and this ends with it, after its last lines
    trap '' INT TERM HUP
    set +e
    while :; do
        part=""
        IFS= read -r -t 0.2 part; rc=$?
        if [ "$rc" -eq 0 ]; then
            # $'\001' alone is progress_stop's sign that nothing more comes. Waiting for the
            # end of the pipe would hang on anything left running with it open.
            if [ "$part" = $'\001' ]; then
                [ "$open" = 1 ] || printf '\r\033[K'
                return 0
            fi
            [ "$open" = 1 ] || printf '\r\033[K'
            printf '%s\n' "$part"
            line+=$part
            case "$line" in "==> "*) step=${line#==> } step=${step%:} since=$SECONDS ;; esac
            line="" open=0
        elif [ "$rc" -gt 128 ]; then
            # Part of a line, with no end yet (a question, say): shown as it is, and the
            # progress line waits until that line ends
            if [ -n "$part" ]; then
                [ "$open" = 1 ] || printf '\r\033[K'
                printf '%s' "$part"
                line+=$part open=1
            fi
            [ "$open" = 0 ] || continue
            progress_command "$main" "$me"
            text="$step, $((SECONDS - since))s${PROGRESS_CMD:+: $PROGRESS_CMD}"
            if [ $((i % 10)) = 0 ]; then   # the window may have been resized
                size=$(stty size 2>/dev/null </dev/tty)
                cols=${size#* }; [[ "$cols" =~ ^[1-9][0-9]*$ ]] || cols=80
            fi
            # Cut to one row: a longer line would wrap and couldn't be cleared
            [ "$cols" -gt 8 ] && text=${text:0:cols-5}
            printf '\r\033[K  \033[2m%s %s\033[0m' "${frames[i % ${#frames[@]}]}" "$text"
            i=$((i + 1))
        else
            [ "$open" = 1 ] || printf '\r\033[K'
            printf '%s' "$part"
            return 0
        fi
    done
}

progress_start() {
    [ -t 1 ] && [ -t 2 ] && [ "${TERM:-dumb}" != dumb ] && [ -r "/proc/$$/cmdline" ] || return 0
    exec 8>&1 9>&2
    exec > >(exec 8>&- 9>&-; progress_show "$$") 2>&1
    PROGRESS_PID=$!
    trap progress_stop EXIT
}

# Runs when the script ends, however it ends: the last lines are out before the prompt is
progress_stop() {
    [ -n "$PROGRESS_PID" ] || return 0
    printf '\001\n'
    exec 1>&8 2>&9 8>&- 9>&-
    wait "$PROGRESS_PID" 2>/dev/null || true
    PROGRESS_PID=""
}
