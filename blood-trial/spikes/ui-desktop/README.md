# Spike: a desktop ledger with Blood's `ui`

Blood 0.0.19, macOS arm64. `ledger/` is the spike; `probe/` is the same app on `ui.app.Runner`
(title bar follows the theme, a save on every change, a timer that flips the theme each second).

```sh
cd ledger
blood test                          # 11 headless tests: clicks, typing, shortcuts, shown text
blood build -o ledger-app
./ledger-app                        # the window; Cmd+N adds, Cmd+F filters, Cmd+Q quits
./ledger-app --shoot ..             # renders ../dark.png and ../light.png off-screen with Metal
blood bench                         # CPU cost of one full frame
```

| File | Holds |
|---|---|
| `model.blood` | `State`, `Msg`, `update`, money text, sample data |
| `view.blood` | `draw`: sidebar, chart, filter, list |
| `main.blood` | the window and `--shoot` |
| `ledger_tests.blood` | the headless tests |

`../winid.swift PID` prints the window number of a process and the milliseconds until it is on screen.
Only the `main` named by `entry:` in `package.blood` may provide `ui.WindowHost`.
