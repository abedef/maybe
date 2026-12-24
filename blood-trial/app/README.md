# app

The desktop program, `maybe`: provides the window, the clock and `db`'s ledger, and carries out what
`screen` asks for. `bin/dx app` and `bin/dx app-shoot <dir>` build and run it.

![The window, from `bin/dx app-shoot`](window.png)

```
maybe [FILE]        open FILE, creating it if missing
                    (default ~/Library/Application Support/Maybe/ledger.db)
maybe --shoot DIR   type a short session into a new ledger, DIR/shoot.db, close it, open it again and
                    draw it to DIR/light.png, dark.png and form.png; needs no display
```

| File | Holds |
|---|---|
| `main.blood` | arguments, layers, the `ui.app.Runner` loop. Only this `main` may provide `ui.WindowHost` |
| `host.blood` | `carry_out`, `act`, `today` (local date) |
| `shoot.blood` | the scripted session and the off-screen pictures |
| `session_tests.blood` | a whole session by clicks and keys on a real file, then the file opened again |
| `model_tests.blood` | generated sessions over several accounts; every figure shown is compared with a count of cents |

- Requests are answered between two frames, on the window's thread. That suits a local file. A ledger
  over a network would need a worker, as in `../spikes/api`.
- The window asks again every minute, so "today" moves on at midnight.
- Quitting folds the `-wal` file into the ledger. `--shoot` replaces the `shoot.db` of an earlier run.
- On Linux the program links and its tests pass, but there it was built without window libraries: it says
  "no window could be opened" and exits with 1.
