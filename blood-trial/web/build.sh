#!/bin/sh
# Builds the page into .blood/web/ (or the folder given). Run by `bin/dx web`; needs a wasm-ld, see README.md.
set -eu
cd "$(dirname "$0")/.."
site=${1:-.blood/web}
cached() { blood pkg info "$1" | sed -n 's/^ *cached: //p'; }

blood pkg fetch >/dev/null
web=$(cached ui.web); ui=$(cached ui)
[ -d "$web/js" ] && [ -d "$ui/linux" ] || { echo "web: the ui.web and ui packages are not in the cache" >&2; exit 1; }

if [ -z "${BLOOD_WASM_LD:-}" ] && ! command -v wasm-ld >/dev/null; then
  export BLOOD_WASM_LD="$PWD/web/tools/wasm-ld-old.sh"
  "$BLOOD_WASM_LD" --version >/dev/null || { echo "web: no wasm-ld: install lld (brew install lld) or set BLOOD_WASM_LD" >&2; exit 1; }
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
