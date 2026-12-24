# db

The ledger in one SQLite file, through Blood's `sql` and `sql.sqlite`.

```blood
provide { sql.sqlite.Open(path, .{}), db.Sqlite } {
    db.prepare()?                       // synchronous = FULL, then migrations
    ledger.Ledger.overview()?
    db.tidy()?                          // on the way out: fold the -wal file into the main one
}
```

| File | Holds |
|---|---|
| `schema.blood` | the tables, `migrations`, `prepare`, `tidy` |
| `columns.blood` | how `Amount`, `Day` and `Kind` are read from columns |
| `db.blood` | `layer Sqlite: ledger.Ledger` |

- `accounts` and `entries` are STRICT tables. Amounts are INTEGER ten-thousandths, positive for money
  in; days are INTEGER counts from 1970-01-01; kinds are names. `CHECK` and foreign keys refuse what the
  ledger would never write.
- **Every call reads the whole file** into a `ledger.Book`, at one moment. A change is one transaction
  that takes the write lock, reads, lets the book decide and writes, so it is in the file in full or not
  at all: an account and its entries go together, and so do a new row and the count of ids.
  Adding, editing or deleting one transaction took about 2 ms with 5,000 in the file and 25 to 55 ms with
  100,000 (release build, Apple silicon, on a busy machine).
- **`last_ids` is one row with the highest ids ever given out.** SQLite's own `INTEGER PRIMARY KEY` gives
  the highest id left plus one, so it would hand out the id of a deleted newest row again.
  `AUTOINCREMENT` would not, but it needs both tables rebuilt, and `Ledger.Memory` could not share the rule.
- **Migrations.** 1 made the two tables, 2 added `last_ids`, filled from the highest ids present, since no
  earlier program could delete. A file from before opens and keeps its data.
- While the program runs, and after a crash, recent changes may be in `FILE-wal`. Copy both, or quit first.
- An unreadable row is `Refusal.Unavailable`, never skipped.

Two programs on one file: changes wait for each other, and each is decided on what the one before left. Two that start
at the same instant can both be refused with `Busy`; starting again works. A file whose migrations are
newer than this program's is opened without complaint, so do not go back to an older build.

13 tests. `contract_tests.blood` runs the same expectations against `Ledger.Memory` and `Sqlite`, then
compares every answer of the two on 40 generated sessions of additions and 60 of every kind of change.
`file_tests.blood` closes and reopens a real file, opens one made with migration 1 alone, and makes the
second statement of a change fail to see the first one undone.
Tried by hand, not a test here: a small program that creates, adds, edits and deletes without pause was stopped with
`kill -9` 40 times on one file, and the file read with the `sqlite3` command each time. All 15,193 changes it had reported
were there, at most one more was, in full, no entry was without its account, no id came twice, and `integrity_check` said
ok. Two such programs running on one file for 8 seconds never gave out the same id. Power loss was not tested.
No test here fails if a change takes the write lock only when it writes (`sql.tx` for `sql.tx_write`): SQLite then refuses
the write as busy when another program changed the file in between, which takes two programs at once to see.
