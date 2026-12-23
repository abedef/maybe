# Blood notes: workflow

Taken from the Blood repository docs on 2026-12-23 by a research agent. Unverified against a running toolchain.

Sources read (all via GitHub blob view, HTTP 200, no truncation):
- https://github.com/anomalyco/blood/blob/dev/skills/blood/SKILL.md (v0.0.19 snapshot)
- https://github.com/anomalyco/blood/blob/dev/docs/guide/testing.md
- https://github.com/anomalyco/blood/blob/dev/docs/guide/packages.md
- https://github.com/anomalyco/blood/blob/dev/examples/README.md

PROJECT LAYOUT AND MANIFEST
- SKILL.md: start with `blood new app && cd app && blood test`. Minimal manifest: `Package { name: "app" }`. Needs Clang 16+ (`$BLOOD_CC`).
- `blood new [PATH] [--name PKG] [--lib | --workspace]` (SKILL.md CLI table).
- packages.md: "Only `name` is required". Full example fields: `entry: "app.main"`, `deps`, `test_deps`, `grants`.
- Library: `blood new mylib --lib`, then tag and push to Git (packages.md, Publishing).
- Workspace: `Workspace { members: ["app", "pkg/*"] }` (packages.md).
- A full directory tree for a library was not found in these pages.

DEPENDENCIES
- packages.md: `Dep { name: "regex", source: .Blood }`. Add with `blood pkg add csv`. Git form: `blood pkg add github:owner/repo@v1.0.0`.
- SKILL.md lists `pkg/decimal`, `pkg/pg` under "Already Exists". `pkg/json` is not listed; `std.json` is documented as `@derive(std.Json)`, `encode`, `decode`. The exact dep snippet for decimal/json/pg was not found.
- Dep example from packages.md: `Dep { name: "http", source: .Blood, caps: [.Clock, .Fs, .Net] }`. External packages get no capabilities unless `caps` lists them.

MODULES AND IMPORTS
- Not found. Pages show `entry: "app.main"` and `blood build app.main`, and `bench.everyday.todobackend.main` as a dotted module path. No `module` or `import` syntax is shown. Code refers to fully qualified names like `std.sys.Fs`.

TEST BLOCKS (testing.md)
    test "greets" { assert greet("blood") == "hello, blood" }
    test "rt" (seed: u64) { provide { std.sys.MemFs } { assert round_trip()? == "hi" } }
- Tests go in `*_tests.blood` (batch "tests"). Inline `test` also works (packages.md).
- `(seed: u64)` runs seeds 0..7.
- `assert <bool>` in tests. `dbg(expr)` prints to stderr.

TABLE-DRIVEN TESTS: not found in these pages. The only iteration pattern is `verify.property(seed: 494, trials: 200) { mut t => ... }` (testing.md, pkg/verify).

READING A FILE IN A TEST
- No complete example found. Pieces from the pages:
- `std.sys.Fs.read_text(str)->str fails { std.sys.IoError, Malformed }`, and it needs `{ std.sys.Fs }` (SKILL.md).
- `std.r#test.TempDir.with_prefix(str)`: `needs { std.sys.Env, std.sys.Fs }`, fails `IoError`. Methods: `t.path()`, `t.join(rel)`, `close(move t)` (testing.md).
- `provide { std.sys.MemFs } { ... }` keeps `std.sys.Fs` in memory (testing.md).
- Signature form from SKILL.md: `fn f(x: T) -> U needs { S } fails { E }`. The page warns that `needs`/`fails` go after `->` and not before it.

RUNNING ONE TEST
- `blood test [TARGET...] [-k TEXT]`. `-k TEXT` is a name filter; `--list` lists only. A non-test file target runs its sibling `*_tests.blood` plus one-hop callers (testing.md).
- A zero-match run exits 2. Exact single-test example: not found.
- Inner loop per SKILL.md: edit, then `blood test`.

LINT, FORMAT, CHECK
- `blood check [PATH|SYM...]` (types, ownership).
- `blood lint [--fix [--dry-run]] [NAME|FILE...]`.
- `blood build [ENTRY] [-o OUT]` for binaries.
- Finish gate: "`blood check` + `blood lint` (plus `blood build` for binaries)" (SKILL.md).
- A format command: not found in the CLI table.

EXAMPLES (examples/README.md)
- `blood new hello` makes a project that checks, tests, and builds. Starter files: `skills/blood/examples/hello.blood` (a `main` plus a `test`), `tour.blood`.

RULES FOR WRITING BLOOD (SKILL.md "Write this", verbatim pairs)
- "`pub` exported items/fields; `priv` hidden" vs "bare new items".
- "`let i: u64 = 0`; `i += 1`" vs "`let mut`".
- "`@derive(Copy)` / `linear struct`" vs "`copy struct`".
- "`pub fn main() -> u8`: the exit status" vs "`std.os.exit(1)` (needs FFI)".
- "`dbg(expr)` (stderr; banned in external deps)" vs "ad-hoc prints".
- "`get_view` / `get_cloned` (`get` fails, `[i]` traps)".
- "`for i in 0..n`, `1..=n`" vs typed binder / range patterns.
- "Omit trailing `;`." Also: "`//`/`///` only (`/* */` refused); one statement/line".
- "`Map`/`Set`/`OrderedMap` are unseeded (not HashDoS-safe); use `std.SecureMap` for untrusted keys."
- "`s.len()`, `v.len()`" vs "`s.len`".
- "`f(mut x)`, `f(move x)` (dot `mut` is automatic)".
- Pre-alpha: no back-compat before 1.0. Crypto and TLS packages are unaudited, "not for production".
- Add an existing `Dep` instead of reimplementing it.
