#!/bin/sh
# A stand-in for wasm-ld 23, for a machine whose only wasm-ld (the Android NDK's, 19) can't read the
# LLVM 23 bitcode a Blood release build hands the linker. It merges and optimises the bitcode with
# Homebrew's LLVM 23, then gives the old linker one plain wasm object. With `brew install lld` this
# script is unnecessary.
set -eu
llvm=${LLVM_BIN:-/opt/homebrew/opt/llvm/bin}
ld=${OLD_WASM_LD:-$(ls "$HOME"/Library/Android/sdk/ndk/*/toolchains/llvm/prebuilt/*/bin/wasm-ld 2>/dev/null | tail -1)}
[ -x "$ld" ] && [ -x "$llvm/llvm-link" ] || { echo "wasm-ld-old: needs an NDK's wasm-ld and Homebrew's llvm" >&2; exit 1; }
case "${1:-}" in --version|-v) exec "$ld" "$@";; esac
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
for a in "$@"; do case "$a" in @*) rsp=${a#@};; esac; done
: > "$tmp/bc"; : > "$tmp/rest"
while IFS= read -r line; do
  f=$(printf '%s' "$line" | sed "s/^[\"']//; s/[\"']\$//")
  if [ -f "$f" ] && [ "$(head -c 2 "$f")" = "BC" ]; then printf '%s\n' "$f" >> "$tmp/bc"; else printf '%s\n' "$line" >> "$tmp/rest"; fi
done < "$rsp"
"$llvm/llvm-link" $(cat "$tmp/bc") -o "$tmp/all.bc"
"$llvm/opt" -O${OPT:-2} "$tmp/all.bc" -o "$tmp/opt.bc"
"$llvm/llc" -O2 -filetype=obj -function-sections -data-sections -mattr=+simd128,+bulk-memory,+mutable-globals,+sign-ext,+nontrapping-fptoint "$tmp/opt.bc" -o "$tmp/all.o"
printf '%s\n' "$tmp/all.o" >> "$tmp/rest"
n=$#; while [ $n -gt 0 ]; do a=$1; shift; n=$((n-1)); case "$a" in @*) set -- "$@" "@$tmp/rest";; --thinlto-cache-dir=*|--lto-O*) ;; *) set -- "$@" "$a";; esac; done
"$ld" "$@"
