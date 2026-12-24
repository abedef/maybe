#!/bin/sh
# Starts the server, drives it with the client and curl, stops it.
cd "$(dirname "$0")" || exit 1
PORT=${1:-18473}; U=http://127.0.0.1:$PORT
./bin-server "$PORT" & S=$!
trap 'kill $S 2>/dev/null' EXIT
sleep 1
r() { echo "\$ client $*"; ./bin-client $U "$@"; echo "[exit $?]"; }
r accounts
r add 1 2026-03-01 2500.00 Salary Income
r add 1 2026-03-04 -82.1905 "Corner shop" Food
r entries 1 2026-03-01 2026-03-31
r report 2026-03
r accounts
r add 9 2026-03-01 5 Ghost X
r add 1 2026-03-01 0 Nothing X
r entries 1 2026-04-01 2026-03-01
r bogus
echo "\$ curl entries of account 9"; curl -si $U/v1/accounts/9/entries; echo
echo "server memory (KB): $(ps -o rss= -p $S)"
kill $S; wait $S 2>/dev/null
echo "-- server stopped"; r accounts
