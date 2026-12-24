# ui-web

One Blood UI in the browser (WebAssembly) and in a native window, with one server binary for both.

- `ledger_ui/`: the app: data, `Msg`, `draw`, `update`. No I/O; requests queue in `State.outbox`.
- `web/`: the wasm exports that `ui.web`'s JavaScript calls, and `take_call`/`deliver_reply` for HTTP.
- `desktop/`: `ui.app.run` over the same `draw` and `update`.
- `server/`: serves `site/` and the JSON API on loopback.
- `page/`: the HTML page, the `fetch` loop, and Canvas 2D drawing for chart strokes.

## Run

```sh
export BLOOD_WASM_LD=$PWD/tools/wasm-ld-old.sh   # only without `brew install lld`
./build.sh
./bin/server site 8137      # then open http://127.0.0.1:8137
./bin/desktop               # needs the server running
blood test
node tools/drive.mjs        # headless Chrome: click, type, screenshots in shots/
node tools/bench.mjs        # frame times and memory
```

A release wasm build needs a `wasm-ld` as new as the clang that Blood uses (LLVM 23 here).
`tools/wasm-ld-old.sh` gets by with the Android NDK's older one and Homebrew's LLVM.
`blood build --dev` works with the old linker directly.

`build.sh` copies the JavaScript out of the `ui.web` package, renames `ui`'s Linux shader file to
`ui.wgsl`, and makes three one-line additions to `host.js` and `window.js`. It stops if they no
longer apply.
