#!/usr/bin/env bash
# Runs the server and client in the Linux container and measures them:
#   bin/dx linux-sh 'serverproof/prove-linux.sh'                 everything
#   bin/dx linux-sh 'serverproof/prove-linux.sh crash 20'        one part: roundtrip | crash [ROUNDS] | numbers | needs
# Reuses /out/server and /out/client when they exist (REBUILD=1 builds them again).
set -euo pipefail
cd "$(dirname "$0")/.."
SERVER=/out/server CLIENT=/out/client
DATA=/work/proof-data URL=https://localhost:8443
export SERVERPROOF_PASSWORD="correct horse battery" SERVERPROOF_DIR=$DATA SERVERPROOF_PORT=8443 SERVERPROOF_JOB_MS=${SERVERPROOF_JOB_MS:-1000}
PID=

if [ ! -x $SERVER ] || [ ! -x $CLIENT ] || [ "${REBUILD:-}" = 1 ]; then
  blood pkg fetch
  blood build serverproof.server.main -o $SERVER
  blood build serverproof.client.main -o $CLIENT
fi

say() { printf '\n== %s\n' "$*"; }
run() { printf '$ %s\n' "$*"; "$@"; }
client() { "$CLIENT" $URL $DATA/ca.pem "$@"; }
fresh() { rm -rf $DATA; mkdir -p $DATA; printf '%s' "$SERVERPROOF_PASSWORD" | $SERVER init $DATA localhost ledger.test 2>/dev/null; }
start() {
  $SERVER serve 2>>$DATA/server.log &
  PID=$!
  for _ in $(seq 500); do
    if curl -s --cacert $DATA/ca.pem $URL/healthz >/dev/null; then return; fi
    kill -0 $PID 2>/dev/null || { cat $DATA/server.log; echo "the server did not start"; exit 1; }
    sleep 0.01
  done
  echo "the server did not answer"; exit 1
}
stop() { kill -TERM "$PID"; local status=0; wait "$PID" || status=$?; echo "server exit status after SIGTERM: $status"; PID=; }
trap '[ -z "$PID" ] || kill -9 $PID 2>/dev/null || true' EXIT
sizes() { stat -c '%n %s' $DATA/ledger.db* | sed "s|$DATA/||" | tr '\n' ' '; }

roundtrip() {
  say "round trip, SIGTERM, restart"
  fresh; start
  run client demo
  (client watch 2 & sleep 0.3; client add 2 2026-12-06 2500 Salary Income; wait)
  echo "-- an independent TLS client"
  curl -s --cacert $DATA/ca.pem -o /dev/null -w 'curl: status %{http_code}, verify result %{ssl_verify_result}\n' $URL/v1/accounts
  echo | openssl s_client -connect localhost:8443 -servername ledger.test -CAfile $DATA/ca.pem -verify_hostname ledger.test 2>/dev/null | grep -E 'Protocol|New,|Verif' | sort -u
  echo "-- refusals"
  "$CLIENT" $URL /etc/ssl/certs/ca-certificates.crt accounts || true
  "$CLIENT" https://other.test:8443 $DATA/ca.pem --at 127.0.0.1 accounts || true
  "$CLIENT" https://ledger.test:8443 $DATA/ca.pem --at 127.0.0.1 accounts
  SERVERPROOF_PASSWORD=wrong client accounts || true
  stop
  tail -3 $DATA/server.log
  start
  echo "-- after the restart"
  run client entries 1; run client entries 2; run client report 2026-12
  stop
  run $SERVER check $DATA
}

# Four connections add entries and a login loop writes sessions while the job writes every 20 ms.
crash() {
  local rounds=${1:-20} bad=0 r before extra lost unknown twice journal cli
  say "$rounds times: kill -9 during a burst, synchronous = FULL"
  SERVERPROOF_JOB_MS=20; export SERVERPROOF_JOB_MS
  fresh; : >/tmp/all.log
  for r in $(seq "$rounds"); do
    start
    client burst 4 "r$r" >/tmp/burst.log 2>/tmp/burst.err & local burst=$!
    (while client accounts >/dev/null 2>&1; do :; done) & local logins=$!
    sleep "$(awk -v s=$RANDOM 'BEGIN { printf "%.3f", 0.4 + s / 32768 * 1.2 }')"
    kill -9 $PID; wait $PID 2>/dev/null || true; PID=
    wait $burst || true; wait $logins || true
    cat /tmp/burst.log >>/tmp/all.log
    journal=$(sizes)
    # The files exactly as the kill left them, recovered by the ordinary sqlite3 program.
    rm -rf /tmp/copy; mkdir /tmp/copy; cp $DATA/ledger.db* /tmp/copy/
    cli=$(sqlite3 /tmp/copy/ledger.db 'PRAGMA integrity_check; SELECT count(*) FROM entries;' | tr '\n' ' ')
    # Then the server itself recovers them and answers.
    start; before=$(client accounts | head -1); stop >/dev/null
    $SERVER check $DATA names 2>/tmp/check.err | sort >/tmp/found
    sed -n 's/^sent //p' /tmp/all.log | sort >/tmp/sent
    sed -n 's/^acked //p' /tmp/all.log | sort >/tmp/acked
    lost=$(comm -23 /tmp/acked /tmp/found | wc -l)
    unknown=$(comm -13 /tmp/sent /tmp/found | wc -l)
    extra=$(comm -13 /tmp/acked /tmp/found | wc -l)
    twice=$(uniq -d /tmp/found | wc -l)
    local verdict=ok
    grep -q '^integrity=ok broken_references=0' /tmp/check.err || verdict=DAMAGED
    [ "$cli" = "ok $(wc -l </tmp/found) " ] || verdict="SQLITE3 DISAGREES"
    [ "$lost" = 0 ] && [ "$unknown" = 0 ] && [ "$twice" = 0 ] || verdict=WRONG
    [ "$extra" -le $((4 * r)) ] || verdict=TOO-MANY
    [ "$verdict" = ok ] || bad=$((bad + 1))
    echo "kill $r: acked $(wc -l </tmp/acked) found $(wc -l </tmp/found) lost $lost unacked-but-stored $extra never-sent $unknown | sqlite3: $cli| after restart: $before | at the kill: $journal| $verdict"
  done
  cat /tmp/check.err
  echo "files after the last clean stop: $(sizes)"
  echo "$rounds kills, $bad bad"
  [ "$bad" = 0 ]
}

memory() { awk '/VmRSS|RssAnon|VmHWM|Threads/ { printf "%s %s %s  ", $1, $2, $3 } END { print "" }' /proc/$PID/status; }

numbers() {
  say "numbers ($(nproc) CPUs, $(uname -m), $(findmnt -no FSTYPE -T $(dirname $DATA)))"
  ls -l $SERVER $CLIENT
  SERVERPROOF_JOB_MS=60000; export SERVERPROOF_JOB_MS
  fresh
  echo "-- process start to first accepted connection, ms"
  perl -MIO::Socket::INET -MTime::HiRes=time,sleep -e '
    my @t; for (1..15) { my $s = time; my $p = fork; if (!$p) { open STDERR, ">/dev/null"; exec "'$SERVER'", "serve" }
      until (IO::Socket::INET->new(PeerAddr => "127.0.0.1", PeerPort => 8443)) { sleep 0.0002 }
      push @t, 1000 * (time - $s); kill "TERM", $p; waitpid $p, 0 }
    @t = sort { $a <=> $b } @t; printf "median %.1f, min %.1f, max %.1f\n", $t[7], $t[0], $t[14]'
  start
  echo "idle memory, before any login: $(memory)"
  client accounts >/dev/null
  echo "after one login:               $(memory)"
  client post 1 500; client post 8 4000; client post 32 4000
  client load 1 2000 /healthz; client load 32 20000 /healthz
  client load 32 4000 "/v1/accounts/1/entries?from=2026-11-01&to=2026-11-30&limit=50"
  local token
  token=$(curl -s --cacert $DATA/ca.pem -d "{\"user\":\"owner\",\"password\":\"$SERVERPROOF_PASSWORD\"}" $URL/v1/session | sed 's/.*"token":"\([0-9a-f]*\)".*/\1/')
  cat >/tmp/post.lua <<LUA
wrk.method = "POST"
wrk.body = '{"date":"2026-12-07","name":"wrk","category":"Load","amount":"-0.01"}'
wrk.headers["Content-Type"] = "application/json"
LUA
  local c path
  for c in 1 32; do
    for path in /healthz "/v1/accounts/1/entries?limit=50" "/v1/accounts/1/entries?from=2026-11-01&to=2026-11-30&limit=50" /v1/reports/2026-11 /v1/accounts; do
      echo "wrk GET $path c=$c: $(wrk -t 1 -c $c -d 4 --latency -H "Authorization: Bearer $token" "$URL$path" | awk '/^ +(50|99)% / { l = l " " $1 " " $2 } /Requests\/sec/ { r = $2 } /Non-2xx|Socket errors/ { e = $0 } END { print r " req/s" l " " e }')"
    done
    echo "wrk POST entry c=$c: $(wrk -t 1 -c $c -d 4 --latency -s /tmp/post.lua -H "Authorization: Bearer $token" "$URL/v1/accounts/1/entries" | awk '/^ +(50|99)% / { l = l " " $1 " " $2 } /Requests\/sec/ { r = $2 } /Non-2xx|Socket errors/ { e = $0 } END { print r " req/s" l " " e }')"
  done
  echo "after the load:                $(memory)"
  echo "-- 20 logins one after another"; time (for _ in $(seq 20); do client accounts >/dev/null; done)
  stop
  echo "files: $(sizes)"
  $SERVER check $DATA
  echo "-- one fsync here, for scale"; dd if=/dev/zero of=$DATA/dd bs=4k count=500 oflag=dsync 2>&1 | tail -1
}

needs() {
  say "what a Linux host needs"
  local b
  for b in $SERVER $CLIENT; do
    run ldd $b
    echo "newest glibc symbols: $(objdump -T $b | grep -o 'GLIBC_[0-9.]*' | sort -uV | tail -3 | tr '\n' ' ')"
  done
  objdump -T $SERVER | grep -E 'GLIBC_2\.(2[89]|3)' || true
  echo "files either binary names:"; strings -a $SERVER $CLIENT | grep -E '^/(etc|usr|proc|dev|sys)/' | sort -u | head -40
}

case "${1:-all}" in
  all) roundtrip; crash 20; numbers; needs ;;
  *) "$@" ;;
esac
