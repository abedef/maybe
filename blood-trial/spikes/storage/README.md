# Storage spike

One ledger (10 accounts, 200,000 entries, 10 years) kept in four ways, each answering the same
five questions: `ledger/store_sql.blood` (SQLite, also PostgreSQL), `store_kv.blood`,
`store_arrow.blood`, `store_mem.blood`. Every answer is compared with the in-memory one.

```sh
cd ledger
blood test                                   # the PostgreSQL test fails without LEDGER_PG_URL
blood bench
blood build ledger.main -o ../bin_ledger
cd .. && ./measure.sh                        # all timings, about 40 s
./crash.sh sqlite 30 && ./crash.sh kv 30     # kill -9 the writer, reopen, compare
```

For PostgreSQL, point `LEDGER_PG_URL` at an empty scratch database: the test drops its tables.
The one used here was a throwaway local cluster, on a free port, inside `data/pg`:

```sh
initdb -D data/pg -U ledger --auth=trust
pg_ctl -D $PWD/data/pg -o "-p 15999 -k $PWD/data/pg -h 127.0.0.1" -l data/pg.log -w start
createdb -h 127.0.0.1 -p 15999 -U ledger ledger
export LEDGER_PG_URL=postgres://ledger@127.0.0.1:15999/ledger
pg_ctl -D $PWD/data/pg stop
```

`facts_tests.blood` holds the engine facts the design relies on. `facts.blood` is the reporting
side: 24 bytes an entry, loaded once from SQL. `data/m1.txt` to `m3.txt` are the recorded runs.
