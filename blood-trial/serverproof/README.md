# serverproof

One Blood server binary and one Blood client binary, run on Linux. The server combines what the spikes proved separately: the typed API (`@derive(http.Api)`), a SQLite file through `sql` and `sql.sqlite`, HTTPS from Blood's `tls`, login with Argon2id and sessions in the database, a scheduled job that writes to the same database, server-sent events, and a clean stop on SIGTERM. It is meant to become the server.

Experimental: Blood's TLS and cryptography are unaudited (see `../DECISIONS.md`).

## Verdicts

| Question | Answer |
|---|---|
| Links and runs on Linux | **Yes.** Built and run in the arm64 container. An x86-64 build, emitted as LLVM IR on the Mac and linked by clang in an x86-64 container, also ran, under Rosetta emulation. The Blood compiler itself did not run there; no real x86-64 machine was used |
| SQLite durability under `kill -9` with `synchronous = FULL` | **Holds.** 20 kills during a burst: every acknowledged write was there, integrity was ok each time, Blood and the ordinary `sqlite3` program agreed. It is not *exactly* the acknowledged writes: 11 more entries were stored without their answer getting out, never more than one a kill. Power loss was not tested |
| Blood TLS client to Blood TLS server with a private CA | **Yes**, trusting only that CA. Wrong names and other CAs are refused |
| `sql.Db` from handlers, the worker pool and a job at once | **Yes, with a workaround.** Handlers and forked jobs use it directly. The HTTP worker pool cannot: the compiler refuses it. `desk.blood` (about 100 lines) passes its SQL to forked tasks over a channel |
| Mac client to Linux server | **Yes**, by name with a matching certificate, through a port published on this Mac's loopback. Not tried between two machines on a network |

Biggest problem found: **bsqlite does not stop at `LIMIT` when it follows a secondary index.** See "Slow paging".

## Files

| File | Contents |
|---|---|
| `types.blood` | `Date`, `Month`, `Amount` (i64 ten-thousandths, exact or refused), the wire types, `Error`, the `Ledger` service |
| `schema.blood`, `store.blood` | migrations, append-only triggers, `synchronous = FULL`, `health`; `Ledger.Sql` and the job's `take_snapshot` |
| `auth.blood` | Argon2id text form, `login`, `is_live`, `logout`; only a token's SHA-256 is stored |
| `api.blood` | routes, both ends as layers (`LedgerApi.Serve`, `Ledger.Remote`), typed events (`Change`) |
| `web.blood`, `jobs.blood`, `desk.blood` | login route, session check, event stream; the job; `sql.Db` for the worker pool |
| `host.blood` | the whole server around one socket; the binary and the end-to-end test both call it |
| `cert.blood`, `files.blood`, `trust.blood` | private CA and one certificate per name; key files with mode 0600; the client's `OnlyFile` roots and fixed address |
| `server.blood`, `client.blood`, `settings.blood` | the two programs |
| `prove-linux.sh`, `last-run.txt` | the measurements and their last output |

## Run it on Linux

```sh
bin/dx linux-build serverproof.server.main -o tmp/linux-out/server
bin/dx linux-build serverproof.client.main -o tmp/linux-out/client
bin/dx linux-sh 'serverproof/prove-linux.sh'            # everything below; or: roundtrip | crash 20 | numbers | needs
bin/dx linux-sh 'REBUILD=1 serverproof/prove-linux.sh'  # after changing the code
```

By hand, on any host:

```sh
printf 'a password' | ./server init DIR localhost ledger.test 192.168.1.20   # names or IPv4 addresses
SERVERPROOF_DIR=DIR SERVERPROOF_BIND=0.0.0.0 ./server serve                  # SIGTERM stops it
./server check DIR
SERVERPROOF_PASSWORD='a password' ./client https://ledger.test:8443 DIR/ca.pem --at 192.168.1.20 demo
```

`--at` gives the server's address when its name is in no DNS; the certificate is still checked against the name. Settings are `SERVERPROOF_*` variables, listed in `settings.blood`.

## Run it on the Mac, against the container

```sh
bin/dx linux-sh -p 'export SERVERPROOF_DIR=/work/demo SERVERPROOF_BIND=0.0.0.0
  printf "a password" | /out/server init $SERVERPROOF_DIR ledger.test && cp $SERVERPROOF_DIR/ca.pem /out/
  exec /out/server serve'
# in another terminal; the port is the `https` line of bin/dx status
cd blood-trial && blood build serverproof.client.main -o /tmp/client
SERVERPROOF_PASSWORD='a password' /tmp/client https://ledger.test:PORT ../tmp/linux-out/ca.pem --at 127.0.0.1 demo
```

This ran with login, add, list, report and events; `https://localhost:PORT` worked with a certificate for `localhost`. From the Mac, 1,000 GETs of `/v1/accounts` on one connection ran at 2,087 a second and 300 POSTs at 337 a second.

## What a Linux host needs

- **glibc 2.38 or newer** for a binary built in our Ubuntu 24.04 image (only `fmod` needs 2.38, the rest 2.34). It ran on plain Ubuntu 24.04 and Debian 13. Debian 12 refused it: ``/out/server: /lib/aarch64-linux-gnu/libm.so.6: version `GLIBC_2.38' not found (required by /out/server)``. Building on an older distribution should lower this; not tried.
- **Nothing else installed.** `ldd` lists only `libc`, `libm` and the loader.
- **No CA bundle** for this server and client. A server that fetches market data will need one (`ca-certificates`).
- **No tzdata.** The job's cron line is UTC. Anything using local time zones will need it.
- **More than 64 MB of memory.** One password check takes 64 MiB; in a container limited to 64 MB, `init` was killed. One CPU and 256 MB was enough.
- x86-64 needs an x86-64-v3 CPU according to the Blood documentation; not checked.

## Crash test

`prove-linux.sh crash 20`: four connections add entries, a loop logs in (session writes on the worker pool) and the job writes a snapshot and truncates the log every 20 ms. After 0.4 to 1.6 s the server gets `kill -9`. Then a copy of the files is opened by `sqlite3`, the server restarts on the originals and answers a client, and the stored names are compared with what the client sent and what was acknowledged.

20 kills, 0 bad: 12,657 acknowledged, 12,668 found, 0 lost, 0 never sent, 0 duplicates. An earlier run gave 5,692, 5,702 and 0 lost. The x86-64 build under emulation: 5 kills, 0 bad.

- The unacknowledged extras are commits whose answer was cut off. A client that retries after a lost connection would add them twice. **The real API needs a client-chosen key per entry.**
- `kill -9` leaves the kernel's cache alone, so this says nothing about power loss. `strace` did show one `fdatasync` per commit: 101 for one login and 100 entries.
- Sizes at the kills: database up to 1.5 MB for 12,668 entries, log 0 to 194 KB. With the job only once a minute the log reached 2 to 3.4 MB.

## Numbers

Linux arm64 container on an M2 Max shared with other busy work (load average 20 to 56), so treat them as rough. Everything is over TLS 1.3 and, except `/healthz`, checks the session in the database.

| | |
|---|---|
| Binary, stripped | server 7,145,592 bytes, client 2,230,392 (x86-64 through IR: 11.4 MB and 3.9 MB) |
| Build, first time | server 61 s, client 21 s |
| Start to first accepted connection | median 8.7 ms of 15 (58 ms in one run on a busier machine) |
| Memory | idle 10 to 14 MB; peak 75 to 79 MB at a login, then back to 10 to 15 MB; about 31 MB after the load test |
| 20 logins, each a new client process | 3.6 s |
| `GET /healthz` (`wrk`, 1 / 32 connections) | 21,753 / 72,004 a second |
| `GET` a month of entries, page of 50 | 1,643 / 1,667 |
| `GET` a month's report | 3,045 / 2,896 |
| `GET /v1/accounts` (sums 13,000 entries) | 483 / 361 |
| `GET` newest 50 entries, no date range | 117 / 143 |
| `POST` an entry | 411 / 760; 239 to 984 across runs |

More connections do not help database work: handlers run on one server thread and each write waits for its own `fdatasync`. A login does not block them.

## Slow paging

"The newest 50 of 12,000 entries" takes 2 to 6 ms and grows with the account, although an index on (account, day, id) holds them in order. Timed on 12,000 rows: ascending or descending, index declared `DESC` or not, with the columns covered or not, `trusted: true` or not, all took 0.9 to 3.3 ms, while the same query ordered by rowid took 0.01 ms. So bsqlite appears to read and sort every matching row before applying `LIMIT`. Until that changes, give list queries a date range: one month took 0.6 ms.

## Failures, with the exact text

- **`sql.Db` in the worker pool:** `layer_service_mismatch: this layer implements shareable service http.WorkerHandler, whose ops parallel workers may call at once, but it needs sql.Db, which a worker cannot forward: mark sql.Db shareable too, or drop shareable from the service`. A `fork` accepts the same `sql.Db`. `DeskDb` implements `sql.Db` over a channel, so worker code is unchanged; it needs as many desk tasks as workers, or one worker's `BEGIN` could block another's `COMMIT`.
- **IPv4 certificates:** `tls.cert_leaf_p256` writes one, but naming it in `ServerIdentity.from_pem` fails with `ServerConfigError.BadName`. Passing no name and making it the fallback works.
- **Workspace grants:** adding `tls` as a direct dependency of any member makes the existing grants an error: ``package.lock: `tls` exceeds its package.blood edge: a direct dependency's authority stays on its Dep edge, not a grant``. Both grants were removed from `workspace.blood`; `store` still passes.
- **Blood compiler under Rosetta x86-64:** `rosetta error: bss_size overflow`, then `Trace/breakpoint trap`. Way round: `blood build ENTRY --emit ir --target linux-x64 -o DIR`, then `sh bootstrap.sh` in DIR on the x86-64 side.
- **Client timeouts under `execute_all`:** requests waiting for a free connection use up their 10 s and fail with `timed out during connect`. The load commands switch timeouts off.
- **Every arm64 link prints** `/usr/bin/ld: warning: -z pack-relative-relocs ignored`. Harmless so far.
- `errdefer close(move x)` followed by using `x` is refused (`use_after_move`); a linear value cannot be moved into a `fork` (`worker_violation`). `host.blood` shows the shapes that work.

## Not proven

Power loss; a real x86-64 server; two machines on a network; long runs; certificate renewal (they last a year, and the CA's key is dropped, so a new name means a new CA); backups; login rate limits.
