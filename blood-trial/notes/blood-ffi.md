# Blood notes: ffi

Taken from the Blood repository docs on 2026-12-23 by a research agent. Unverified against a running toolchain.

Sources read (both fetched from github.com blob URLs, HTTP 200, no raw-URL fallback needed):
- https://github.com/anomalyco/blood/blob/dev/docs/guide/ffi.md
- https://github.com/anomalyco/blood/blob/dev/docs/targets.md

1. Blood calling C (ffi.md, "Imports: extern service")
- Declared as `extern service Name { fn op(p: T) -> R = "c_symbol"; }`.
- Each C symbol must be listed in the package manifest: `ffi: Ffi { symbols: [...] }` (exact name or trailing `*`). `std.os.Libc` alone needs `Ffi {}`.
- External deps using FFI need `Dep { allow_ffi: true }` or a root `Grant { via, allow_ffi: true }`; callbacks go in `allow_callbacks`.
- C build settings: `Ffi` fields `common`, `macos`, `linux`, `windows`, each a `Link` with `c_sources`, `include_dirs`, `c_flags`, `libs`, `lib_dirs`, `frameworks` or `ld_flags`.

2. Exporting a C ABI (ffi.md, "Exports: @export, @c_fn")
- Example signature from the page: `@export("f") pub fn f(s: [u8], mut e: [u8]) -> i32`.
- Rules: non-generic, no `fails`, and `needs` only non-`@indirect` `extern service`s.
- Build (ffi.md, "Builds"): `PKG --emit cdylib --emit-header out.h -o libfoo.so` ("hidden-runtime shared lib"). `--emit-header` roots the `@export`s and declares `blood_thread_enter`/`blood_thread_leave`, `blood_last_trap_code`/`blood_last_trap_msg`, and `blood_cdylib_last_trap` (`--rt-prefix NAME` renames them). The pages do not say what the thread enter/leave functions are for.
- `staticlib` is also documented: `PKG --emit staticlib --target ios-arm64 -o libfoo.a`.
- Targets (targets.md, table): cdylib is listed for macos-arm64 (tested in CI, release binary), macos-x64 (cross-compile only), linux-x64 and linux-arm64 (both listed as cdylib-capable), windows-x64 (experimental), wasm32 targets, and android-arm64. Note: "`staticlib` is supported only for arm64 Apple slices and Linux ELF (glibc and musl) targets; Windows, WebAssembly and Android do not build static archives."
- targets.md: "`dylib` is a hot-reload image paired with a native host built with `--export-rt`." This is not a general embedding mechanism.

3. Types across the boundary
Imports (ffi.md):
- `[T]`/`mut [T]` becomes `(ptr, size_t)`; `@ptr [T]` and `Option<[T]>` become a flat `T *` (`None` -> `NULL`).
- Flat `@repr(C)` structs/tagged enums: `s: S` is `const S *`, `mut s: S` is `S *`, `move s: S` is passed by value. `@repr(transparent)` is by value unless `mut`. Structs are also returned by value.
- `std.ffi.CStr` is a NUL-terminated `const char *`. `std.ffi.{Ptr, MutPtr}` need `std.Unsafe` for `from_raw`, `read`, `write` and arithmetic.
- `fails { std.os.Errno }`: a negative result fails with errno.
- Objective-C selectors, classes and `@objc_block` are also covered.
Exports (ffi.md):
- Slices are `(ptr, size_t)`. No slice returns: use `Ptr<u8>` plus `mut u32`, or pack into `u64`.
- `abi.C` and `bind.Pack` define ABI shapes: `@repr(C)` structs/unions and `@repr(C, uN|iN)` payload enums. The page gives this example, verbatim:
```
@repr(C) @derive(abi.C, Copy)
pub struct Quad {
    rect: simd<f32, 4>
    color: u32
}
```
- `abi.C.c_decl(...)` emits C11; `abi.c_header("TYPES_H", [d1, d2])` joins declarations.

4. Safety caveats stated
- Native `staticlib`/`cdylib` exports (except `signal_safe` ones) "return zero on trap". Check `blood_last_trap_code()` immediately on the same thread (0 = success).
- `(NULL, 0)` is an empty slice; `(NULL, n>0)` traps. `mut` slices must be disjoint.
- `NULL` for `CStr` traps on entry; use `Option<CStr>` if nullable.
- Only `@c_fn` callbacks marked `signal_safe: true` can be signal handlers.
- Pointer reads and writes need `std.Unsafe`, usable only in a local `ffi` context.
- Sources do not state thread-safety rules for calling exports from a foreign runtime's threads beyond the thread enter/leave symbols named above.

5. Worked example
- ffi.md has no end-to-end example. It has the `Quad` snippet above, the manifest form, and build command lines. Nothing else is worked out.

6. Ruby embedding
- Neither page mentions Ruby, Ruby C extensions, ruby-ffi, Fiddle, or embedding a runtime in a host process.
- The pages do document a cdylib with a generated C header, which is the general mechanism a C-ABI host could use. They do not say a Ruby process can load it.
- Verdict: NOT STATED. Not confirmed as supported, and no page says it is unsupported. Anyone trying it would need to verify on their own.
