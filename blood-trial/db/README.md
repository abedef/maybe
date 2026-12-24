# db

The ledger in one SQLite file, through Blood's `sql` and `sql.sqlite`.

```blood
provide { sql.sqlite.Open(path, .{}), db.Sqlite } {
    db.prepare()?                       // synchronous = FULL, then migrations
    ledger.Ledger.overview()?
    db.tidy()?                          // on the way out: fold the -wal file into the main one
}
```

Since Blood 0.0.22 `Open` needs `std.sys.Clock` (`main` has it; a test provides `std.sys.Clock.Fixed`), and
closing the last connection folds the `-wal` file and removes it.

| File | Holds |
|---|---|
| `schema.blood` | the tables, `migrations`, `prepare`, `tidy` |
| `columns.blood` | how `Amount`, `Day` and `Kind` are read from columns |
| `db.blood` | `layer Sqlite: ledger.Ledger` |

- `accounts` and `entries` are STRICT tables. Amounts are INTEGER ten-thousandths, positive for money
  in; days are INTEGER counts from 1970-01-01; kinds are names. `CHECK` and foreign keys refuse what the
  ledger would never write.
- **Every call reads the whole file** into a `ledger.Book`. A change is checked by the book and then
  written as one INSERT, so it is in the file in full or not at all. Adding one transaction took about
  5 ms with 5,000 in the file and 26 ms with 100,000 (release build, Apple silicon).
- While the program runs, and after a crash, recent changes may be in `FILE-wal`. Copy both, or quit first.
- An unreadable row is `Refusal.Unavailable`, never skipped.

Two programs on one file: a clash of ids fails and is reported, nothing is overwritten. Two that start
at the same instant can both be refused with `Busy`; starting again works. A file whose migrations are
newer than this program's is opened without complaint, so do not go back to an older build.

`contract_tests.blood` runs the same expectations against `Ledger.Memory` and `Sqlite`, then compares
every answer of the two on 40 generated sessions. `file_tests.blood` closes and reopens a real file.
Killing the program with `kill -9` while it wrote was tried by hand six times: every transaction it had
reported as saved was in the file, and `integrity_check` said ok. Power loss was not tested.
