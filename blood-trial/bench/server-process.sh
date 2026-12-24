#!/usr/bin/env bash
# Start time and memory of the Blood server, run by run.py inside the Linux container:
#
#   bench/server-process.sh SERVER RUNS
#
# `ready` is the first accepted connection, tried every 2 ms, from the moment the program was
# started. Memory is its PSS after a second without work. The ledger is a new, empty one.
set -euo pipefail
server=$1 runs=$2 dir=$(mktemp -d)/data
export SERVERPROOF_DIR=$dir SERVERPROOF_PORT=8443
head -c 18 /dev/urandom | base64 | tr -d '\n' | "$server" init "$dir" localhost 2>/dev/null
for _ in $(seq "$runs"); do
  from=$(date +%s%N)
  "$server" serve 2>>"$dir/server.log" &
  pid=$!
  until (exec 3<>/dev/tcp/127.0.0.1/8443) 2>/dev/null; do
    kill -0 $pid 2>/dev/null || { cat "$dir/server.log" >&2; exit 1; }
    sleep 0.002
  done
  ready=$(($(date +%s%N) - from))
  sleep 1
  kb=$(awk '/^Pss:/ { print $2 }' /proc/$pid/smaps_rollup)
  kill -TERM $pid
  wait $pid
  printf '{"bench":1,"side":"blood","process":"serverproof","ready_ns":%s,"memory_kb":%s}\n' "$ready" "$kb"
done
