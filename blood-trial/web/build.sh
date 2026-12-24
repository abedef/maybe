#!/bin/sh
# Builds the page into .blood/web/ (or the folder given). Run by `bin/dx web` and `bin/dx web-test`; needs a
# wasm-ld, see README.md.
set -eu
cd "$(dirname "$0")/.."
site=${1:-.blood/web}
cached() { blood pkg info "$1" | sed -n 's/^ *cached: //p'; }

blood pkg fetch >/dev/null
web=$(cached ui.web); ui=$(cached ui)
[ -d "$web/js" ] && [ -d "$ui/linux" ] || { echo "web: the ui.web and ui packages are not in the cache" >&2; exit 1; }

# Blood hands the linker, and on Linux the C compiler too, LLVM 23 bitcode and text. A distribution's own
# `wasm-ld` and `clang` are usually older (Ubuntu 24.04 has 18), so versioned names are tried as well.
# Exit status 3 means "this machine cannot build the page", which `smoke.sh` takes as a reason to skip.
major() { "$1" --version 2>/dev/null | sed -n -e 's/.*LLD \([0-9][0-9]*\)\..*/\1/p' -e 's/.*version \([0-9][0-9]*\)\..*/\1/p' | head -1; }
newest() {
  for tool in "$1" "$1-25" "$1-24" "$1-23"; do
    if command -v "$tool" >/dev/null && [ "$(major "$tool")" -ge 23 ] 2>/dev/null; then echo "$tool"; return; fi
  done
}
if [ -z "${BLOOD_WASM_LD:-}" ]; then
  BLOOD_WASM_LD=$(newest wasm-ld)
  if [ -z "$BLOOD_WASM_LD" ] && [ "$(uname)" = Darwin ]; then
    if command -v wasm-ld >/dev/null; then BLOOD_WASM_LD=wasm-ld
    elif "$PWD/web/tools/wasm-ld-old.sh" --version >/dev/null 2>&1; then BLOOD_WASM_LD="$PWD/web/tools/wasm-ld-old.sh"; fi
  fi
  [ -n "$BLOOD_WASM_LD" ] || { echo "web: no wasm-ld 23 or newer: install lld (brew install lld; on Ubuntu lld-23 from apt.llvm.org) or set BLOOD_WASM_LD" >&2; exit 3; }
  export BLOOD_WASM_LD
fi
if [ -z "${BLOOD_CC:-}" ] && [ "$(uname)" = Linux ]; then
  BLOOD_CC=$(newest clang)
  [ -n "$BLOOD_CC" ] || { echo "web: no clang 23 or newer: install clang-23 from apt.llvm.org or set BLOOD_CC" >&2; exit 3; }
  export BLOOD_CC
fi

mkdir -p "$site"
cp web/page/* "$site/"
cp -f "$web/js/abi.js" "$web/js/editor.js" "$web/js/trap.js" "$web/js/render.js" "$site/"
# `render.js` loads this name, but the package does not ship the file.
cp -f "$ui/linux/shaders.wgsl.inc" "$site/ui.wgsl"

# Three additions to the package's host: a paint hook, and access to `send` and to the module's exports.
sed 's|^    lastInterleaved = !!draw(frame.*|&\
    opts.onPaint?.(frame, ink, scale)|; s|^    teardown.announce = .*|&\
    Object.assign(teardown, { send, ui })|' "$web/js/host.js" > "$site/host.js"
sed 's|^    get dead() { return dead },|&\
    exports: e, handle,|' "$web/js/window.js" > "$site/window.js"
grep -q 'opts.onPaint' "$site/host.js" && grep -q '{ send, ui }' "$site/host.js" && grep -q 'exports: e, handle' "$site/window.js" \
  || { echo "web: ui.web's JavaScript changed and the additions no longer apply" >&2; exit 1; }

blood build web --target wasm32-unknown-unknown --emit cdylib -o "$site/surface.wasm"
