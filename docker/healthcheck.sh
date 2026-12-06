#!/bin/sh
# Docker HEALTHCHECK: the homepage (nginx) and cgit (through fcgiwrap) both answer.
# cgit answers 404 while it has no repos to list (before the first sync); a 502 means
# fcgiwrap is not running.
set -eu
curl -fsS -o /dev/null --max-time 8 http://127.0.0.1/ || { echo "the homepage does not answer"; exit 1; }
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 8 http://127.0.0.1/repos/ || true)
case "$code" in
    200|404) ;;
    *) echo "cgit (/repos/) answers $code"; exit 1 ;;
esac
