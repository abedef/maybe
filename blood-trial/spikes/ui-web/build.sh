#!/bin/sh
# Builds everything into site/ and bin/. Needs a wasm-ld for LLVM 23 (BLOOD_WASM_LD), see README.md.
set -eu
cd "$(dirname "$0")"
pkg() { dirname "$(grep -lx "    name: \"$1\"" .blood/pkgs/*/package.blood)"; }
rm -rf site; mkdir -p site bin
cp page/* site/
web=$(pkg ui.web)
cp "$web"/js/abi.js "$web"/js/editor.js "$web"/js/trap.js "$web"/js/render.js site/
cp "$(pkg ui)/linux/shaders.wgsl.inc" site/ui.wgsl
# Three additions to the package's host: a paint hook, and access to `send` and the wasm exports.
sed 's|^    lastInterleaved = !!draw(frame.*|&\
    opts.onPaint?.(frame, ink, scale)|; s|^    teardown.announce = .*|&\
    Object.assign(teardown, { send, ui })|' "$web/js/host.js" > site/host.js
sed 's|^    get dead() { return dead },|&\
    exports: e, handle,|' "$web/js/window.js" > site/window.js
grep -q onPaint site/host.js && grep -q 'send, ui' site/host.js && grep -q 'exports: e' site/window.js
blood build web --target wasm32-unknown-unknown --emit cdylib -o site/surface.wasm
blood build server.main -o bin/server
blood build desktop.main -o bin/desktop
