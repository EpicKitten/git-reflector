#!/usr/bin/env bash
# Kept so older notes and scripts that name it still work: the installer for every Linux
# system is now setup.sh, which finds out what this system needs.
exec "$(dirname "$0")/setup.sh" "$@"
