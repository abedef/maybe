# Blood notes: data

Taken from the Blood repository docs on 2026-12-23 by a research agent. Unverified against a running toolchain.

Blood first-party packages: decimal, pg, sql, time, JSON. Sources are the repo's pkg/ README files plus std/json and blood-lang.org. Maturity: the pkg index (https://github.com/anomalyco/blood/tree/dev/pkg, README at https://raw.githubusercontent.com/anomalyco/blood/dev/pkg/README.md is the index) marks only `decimal` as "early". pg, sql and time carry no marker in the index. Import paths are not stated on any page; the only stated form is `blood pkg add <name>`, e.g. `blood pkg add sql` and `blood pkg add sql.sqlite`, and code uses `decimal.Decimal` and `sql.pg` as namespaces.

**decimal** (`pkg/decimal`, https://raw.githubusercontent.com/anomalyco/blood/dev/pkg/decimal/README.md)
- Summary: "Exact base-10 money-grade 96-bit `Decimal` arithmetic with explicit scale, rounding modes..." Mantissa < 2^96, scale 0..=28 (`MAX_SCALE`). No `BigDecimal`.
- Construct: `let price = decimal.Decimal.parse("19.99")?`. Also `parse_exact`, `from_i64_scale`, `from_parts`, `from_f64`.
- Add/sub/mul: `checked_add`, `checked_sub`, `checked_mul`, `checked_div`, `checked_rem`; explicit rounding via `add_with`, `sub_with`, `mul_with`, `div_with`. Example: `let line_total = price.mul_rounded(qty, 2u8, .HalfEven)? // 69.96`. Also `div_exact` (fails `Inexact`), `saturating_*`.
- Rounding: `decimal.Rounding` = `HalfEven`, `HalfAwayFromZero`, `HalfTowardZero`, `TowardZero`, `AwayFromZero`, `Ceiling`, `Floor`. Scale ops: `round_dp_with`, `trunc_dp`, `rescale`, `rescale_exact`, `quantize`, `normalize`.
- Money helper: `Decimal.allocate(amount, weights, scale)`, e.g. `Decimal.allocate(decimal.Decimal.parse("100.00")?, [1u64, 1u64, 1u64], 2u8)?` gives shares "[33.34, 33.33, 33.33]". Also `Decimal.sum(xs)`.
- Compare: `std.Eq`/`std.Ord` compare value (`1.2 == 1.20`); `Decimal.exact_eq(a, b)` compares mantissa, sign and scale.
- Format: `to_str`, `format_into`, `format_fixed_into`, `format_scientific_into`; JSON encodes as a quoted string by default (`"123.45"`), with `encode_json_number` for unquoted.
- Errors: `std.Overflow`, `std.DivByZero`, `std.Malformed`, `decimal.Inexact`, `decimal.InvalidScale`.
- Not mentioned: sqrt/pow etc. (stated as absent), signed zero (canonicalised), Postgres mapping.

**pg** (`pkg/pg`, https://raw.githubusercontent.com/anomalyco/blood/dev/pkg/pg/README.md)
- "PostgreSQL v3.0 wire-protocol client (`namespace pg`)". Warning: crypto and TLS are "early pre-alpha and unaudited. Do not use them in production."
- Connect: `Config.from_url` for `postgres://` / `postgresql://`; `Conn.connect`, `connect_with_roots`, `connect_with_stream`. Default `sslmode` is Prefer.
- Query: `simple_query`, extended `exec` / `query`; `encode_bind` / `encode_bind_params` for parameters. No code snippet on the page.
- Transactions: `Conn.tx` / `Conn.tx_with` (rolls back on error), `Conn.savepoint`, `Isolation`, `TxOptions`.
- Row reading: not described in the pg README; the high-level layer is `sql.pg`.
- Supported types: `Jsonb` (strict RFC 8259 validation), `Uuid` (`[u8; 16]`, canonical lowercase), `Timestamptz` (Unix microseconds, RFC 3339), `Date` (`i32` Unix epoch days), `Numeric` (validated canonical decimal string, no `f64` loss), `bool` (text codec), `text[]`/`int8[]` (1-D arrays), `bytea`, ranges.
- NULL: stated only for `text[]` (unquoted `NULL` vs quoted `"NULL"`). Not mentioned: a plain `text` column, a plain `numeric` column mapping to `decimal.Decimal` (Numeric is a string type here), `timestamp` without time zone, NULL handling for other types.

**sql** (`pkg/sql`, https://raw.githubusercontent.com/anomalyco/blood/dev/pkg/sql/README.md)
- "`sql` is Blood's interface for SQL databases." Adapters: `sql.sqlite` and `sql.pg`.
- Snippet (SQLite example): `provide { std.sys.Clock.Live, sql.sqlite.Memory } { ... }`.
- Pg pool: `sql.pg.Open(config)`, `sql.pg.Pooled(pool)`. PgBouncer needs `stmt_cache: sql.StmtCache.Off`.
- Parameterised query: `sql"SELECT id, name FROM items WHERE id = ${created.id}".query_one<Item>()?`. Values written as `$name` or `${expr}` are bound parameters, never pasted. Plain-SQL form: `sql.query_one<Item>("SELECT id, name FROM items WHERE id = ?", [sql.int(1)])`.
- Methods: `exec()`, `query_as<T>()`, `query_one<T>()`, `query_opt<T>()`, `scalar<T>()`, `scalar_opt<T>()`, `returning_one<T>()`, and others.
- Transactions: `sql.tx_write(|mut tx: sql.Tx| -> i64 { ... })?`, plus `sql.tx`, `sql.tx_with`, `sql.tx_retry`.
- Rows: `@derive(sql.Row)` maps columns to fields by name. Fields may be `bool`, `i8`–`i64`, `u8`–`u64`, `f32`, `f64`, `str`, `Vec<u8>`, or `Option<T>` for a nullable column.
- Errors: `sql.Error` (`Connection`, `Busy`, `UniqueViolation`, `NotFound`, `Decode`, ...).
- Not mentioned: a Postgres-to-type mapping table; decimal, date, timestamp, uuid, jsonb, text or boolean mapping. `sql.pg` is covered by the pg page's TLS warning.

**time** (`pkg/time`, https://raw.githubusercontent.com/anomalyco/blood/dev/pkg/time/README.md)
- Pure-Blood TZif (RFC 8536/9636) reader, POSIX TZ evaluator and zone loader. Not a Date or Timestamp type.
- API: `TimeZone.parse(bytes)`, `TimeZone.utc()`, `TimeZone.fixed(offset_secs, abbrev)`, `offset_at`, `date_time_at(t)`, `resolve_local`, `resolve_civil`. Loaders `load_from_dir` and `load_system` need `std.sys.Fs`.
- Not mentioned: a calendar date type, Postgres types, or the timestamp/timestamptz mapping (that is in pg `types.blood`).

**JSON** (std/json, https://github.com/anomalyco/blood/tree/dev/std/json and https://github.com/anomalyco/blood/tree/dev/std)
- `std.json` is a directory with `cursor`, `dom`, `value`, `parse`, `encode`, `emit`, `writer`, `framer`, `patch`, and `doc` modules. It has no README, and I did not open the source files, so no API snippets. The blood-lang.org homepage shows `@derive(std.Json)` with `@std.Json(rename: "target")` and `@std.Json(omit_empty: true)`. std `README.md` is at https://github.com/anomalyco/blood/blob/dev/std/README.md.
- Not read: the API details of `std.json`, and which Postgres types are covered by JSON.

Pages read: https://github.com/anomalyco/blood/tree/dev/pkg, https://blood-lang.org/, https://raw.githubusercontent.com/anomalyco/blood/dev/pkg/decimal/README.md, https://raw.githubusercontent.com/anomalyco/blood/dev/pkg/pg/README.md, https://raw.githubusercontent.com/anomalyco/blood/dev/pkg/sql/README.md, https://raw.githubusercontent.com/anomalyco/blood/dev/pkg/time/README.md, https://github.com/anomalyco/blood/tree/dev/std, https://github.com/anomalyco/blood/tree/dev/std/json.
