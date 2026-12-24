# Market data over Blood's own TLS (spike)

> Blood's TLS and crypto are pre-alpha and unaudited. Fine for this experiment; do not send secrets through it.

Exchange rates (Frankfurter v2) and daily closes (Yahoo, Alpha Vantage's CSV sample) fetched, parsed
into exact decimals, and served to `money.Rates`. Rates and Yahoo need no key; Alpha Vantage's
published `demo` key serves IBM only.

| Folder | Contents |
|---|---|
| `market/` | `web.blood` (the `Web` service), `tape.blood` (record and replay), `feeds.blood` (addresses and parsers), `market.blood` (`MarketData`, `money.Rates.Market`, `rates_over`), `main.blood` (command line), `tapes/` |
| `money/` | Unchanged copy of `blood-trial/money`, tests left out |
| `proof/` | TLS checks against real hosts and a misbehaving local server, plus timings |

Run everything from this folder:

    blood test market                       # 8 tests, no network
    blood build market.main -o marketd
    ./marketd rates 2026-12-10 2026-12-13
    ./marketd closes AAPL 2026-12-14 2026-12-23
    ./marketd range                         # 20 ranges, one at a time then 5 at a time
    ./marketd record market/tapes           # refresh the tapes
    sh proof/run.sh                         # needs python3 with OpenSSL, and openssl for test certificates
    proof/proof compare                     # HTTP/1.1 against HTTP/2, after run.sh has built it

`openssl` and Python only play the server in `proof/`; the Blood programs link neither.
