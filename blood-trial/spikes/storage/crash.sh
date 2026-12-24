#!/bin/bash
# Kills the writer at a random moment, reopens, and compares what survived with what was acknowledged.
# usage: crash.sh sqlite|kv ROUNDS
set -u
cd "$(dirname "$0")"
kind=$1; rounds=$2; path=data/crash-$kind; bad=0
rm -rf "$path" "$path"-wal "$path"-shm "$path".log
if [ "$kind" = sqlite ]; then ./bin_ledger sqlite-load "$path" 50 >/dev/null; fi
for r in $(seq "$rounds"); do
  ./bin_ledger crash-"$kind" "$path" >"$path".log 2>"$path".err &
  pid=$!
  python3 -c 'import random,time; time.sleep(random.uniform(0.08,0.6))'
  kill -9 $pid 2>/dev/null || { echo "round $r: writer had already stopped: $(head -c 700 "$path".err)"; }
  wait $pid 2>/dev/null; code=$?
  [ $code -eq 137 ] || echo "round $r: writer exit code $code"
  # Only whole lines count as acknowledged.
  acked=$(python3 -c 'import sys; t=open(sys.argv[1]).read(); t=t[:t.rfind("\n")+1].split(); print(t[-1] if t else 0)' "$path".log)
  # $(...) waits for the checker to exit; until it does it holds the lock on the store.
  found=$(./bin_ledger crash-"$kind"-check "$path"); read -r last count health <<<"$found"
  verdict=ok
  [ "$health" = ok ] || verdict=DAMAGED
  [ $((count % 50)) -eq 0 ] || verdict=TORN
  [ "$last" -eq "$count" ] || verdict=GAP
  [ "$last" -ge "$acked" ] || verdict=LOST
  [ $verdict = ok ] || bad=$((bad+1))
  echo "round $r: acknowledged $acked, found $last ($count entries), $verdict"
done
echo "$kind: $rounds kills, $bad bad"
