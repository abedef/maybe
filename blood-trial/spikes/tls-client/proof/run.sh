#!/bin/sh
# Builds the proof program, starts the test server on PORT..PORT+4, runs, stops the server.
set -u; cd "$(dirname "$0")/.."; port=${1:-28743}
[ -f proof/certs/root.pem ] || sh proof/certs/gen.sh
blood build proof.main -o proof/proof || exit 1
python3 proof/server.py "$port" > proof/server.log 2>&1 & pid=$!
trap "kill $pid 2>/dev/null" EXIT; sleep 1
grep -q ready proof/server.log || { echo "server did not start (port taken?)"; exit 1; }
proof/proof "$port" proof/certs/root.pem; code=$?
echo "-- server log"; grep -v ready proof/server.log; exit $code
