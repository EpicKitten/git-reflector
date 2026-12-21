#!/usr/bin/env bash
# Tab completion in bash for git-reflector's commands (completions/gitreflector), after
# sudo too. setup.sh and tools/install-tree.sh (update.sh) run it.
#
#   sudo tools/install-completion.sh
#
# The bash-completion package looks in this folder for a file named after the command, so
# there is one file and a link to it for each command. Without the package nothing loads
# it; that is said here, and nothing else depends on it.
set -euo pipefail
cd "$(dirname "$0")/.."

DIR=/usr/local/share/bash-completion/completions
install -d "$DIR"
install -m 644 completions/gitreflector "$DIR/gitreflector"
for c in admin add doctor links tree github stats publish torrent sync; do
    ln -sfn gitreflector "$DIR/gitreflector-$c"
done
if [ ! -e /usr/share/bash-completion/bash_completion ]; then
    # shellcheck source=tools/distro.sh
    . tools/distro.sh
    echo "    tab completion for the commands needs one more package: $(pkg_hint bash-completion)"
fi
