# Spike: one self-contained server binary

`ledgerd/` is a Blood 0.0.19 project: JSON API, login, HTTPS, background job, server-sent events,
settings and request log in one process. State is in memory only.

    cd ledgerd
    blood test
    blood build -o ledgerd-bin
    printf 'a password' | ./ledgerd-bin hash-password     # put the line in ledgerd.toml
    ./ledgerd-bin ledgerd.toml                            # https://localhost:18443

`ledgerd.toml` holds the test settings; the matching password is in `test-password`. Every key can be
overridden with `LEDGERD_<KEY>` (`LEDGERD_TLS=false LEDGERD_PORT=8080 ...`). Without `tls_cert` and
`tls_key` a self-signed certificate for `localhost` is made at startup.

| File | Holds |
|---|---|
| `ledger.blood` | the state behind a mutex, the report, the API service |
| `auth.blood` | Argon2id hash text, JWT session |
| `web.blood` | login, logout, events, and the session, gzip and log middleware |
| `jobs.blood` | the scheduled recompute |
| `cert.blood`, `settings.blood`, `main.blood` | certificate, settings, wiring |

`load.c` is the keep-alive load generator used for the numbers (`clang -O2 -o load load.c`),
`stop.py` signals a pid and times its exit, `run.sh` starts the server in the background.

Linux: `blood build --emit ir --target linux-x64 -o DIR` works on the Mac; `sh DIR/bootstrap.sh` on
the Linux host should compile and link it with clang alone (the link was not tested).
