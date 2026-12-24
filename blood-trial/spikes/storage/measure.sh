#!/bin/bash
# Every measurement, from an empty data folder. LEDGER_PG_URL is optional.
set -eu
cd "$(dirname "$0")"
L=./bin_ledger; N=200000; D=data/measure
rm -rf $D; mkdir -p $D
uptime
echo "== memory";                 $L mem $N
echo "== sqlite load";            $L sqlite-load $D/a.db $N
echo "== sqlite bulk load";       $L sqlite-load $D/b.db $N bulk
echo "== bsqlite direct load";    $L direct $D/d.db $N
echo "== sqlite queries";         $L sqlite-query $D/a.db
echo "== sqlite trusted open";    $L sqlite-query $D/a.db trusted | head -1
echo "== sqlite variants";        $L variants $D/a.db
echo "== sqlite fts";             $L fts $D/f.db $N
echo "== sqlite readers";         $L readers $D/b.db
echo "== kv load";                $L kv-load $D/kv $N; du -sk $D/kv
echo "== kv queries from log";    $L kv-query $D/kv
echo "== kv compact";             $L kv-compact $D/kv; du -sk $D/kv
echo "== kv queries from tables"; $L kv-query $D/kv
echo "== arrow";                  $L arrow-save $D/l.arrow $N; $L arrow-query $D/l.arrow
echo "== arrow zstd";             $L arrow-save $D/z.arrow $N zstd; $L arrow-query $D/z.arrow | head -2
echo "== single commits";         $L sqlite-commits $D/a.db 500; $L kv-commits $D/kvc 500
if [ -n "${LEDGER_PG_URL:-}" ]; then echo "== postgres"; $L pg "$LEDGER_PG_URL" $N; fi
ls -l $D
uptime
