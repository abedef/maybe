# API spike

One `ledger.Ledger` service, reached three ways: in memory, in a SQLite file, or over HTTP through the
router and client that `@derive(http.Api)` generates.

| Folder | What it is |
|---|---|
| `ledger/` | Domain types, typed `Error`, the `Ledger` service and an in-memory layer. No HTTP, no SQL. |
| `api/` | The routes (`api.blood`), both ends as layers (`bridge.blood`), typed events (`events.blood`), help for browsers (`answer.blood`, `offline.blood`) |
| `server/` | `bin-server PORT` |
| `client/` | `bin-client URL accounts\|entries\|add\|report` and `bin-watch URL [COUNT]` |
| `store/` | `Ledger` over SQLite |
| `desktop/` | One headless window built twice: `bin-embedded [FILE]` (SQLite linked in) and `bin-remote URL [DELAY_MS]` (HTTP on a worker thread) |
| `webprobe/` | WebAssembly exports: compiles, but linking needs `wasm-ld` |

```sh
blood test ledger api store desktop
blood bench api
blood build server.main -o bin-server && blood build client.main -o bin-client
./demo.sh                                  # starts the server, drives it, stops it
blood build client.watch.main -o bin-watch
blood build desktop.embedded.main -o bin-embedded
blood build desktop.remote.main -o bin-remote
```

Experimental: cleartext HTTP to localhost, no authentication, and Blood's networking is pre-alpha.
