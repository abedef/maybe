# Blood notes: traps

Taken from the Blood repository docs on 2026-12-23 by a research agent. Unverified against a running toolchain.

**Source:** https://github.com/anomalyco/blood/blob/dev/docs/guide/traps.md (dev branch, HTTP 200). The page is titled "Traps, Gotchas and Current Gaps." Everything below comes from that page. Where it says nothing, I say "not found."

**Missing features ("Not here yet")**
- No imports. Only `@prelude` items are bare. Use full paths for `std`, `bind`, `cli`, `abi`, `ws`.
- No implicit sharing. `Box<T>` owns one value.
- No arithmetic overloads and no `as`. `==`/`!=` use `std.Eq`, comparisons use `std.Ord`. Write `x.to_u8()`, `to_i64()`, `to_u64()` instead.
- No `Map.iter()` or `Vec.iter()`. Use `for_each`, or `Vec.map`/`filter`/`fold`.
- Second-class closures cannot name failures. Pass literals directly. Inline `Shared.with_mutex` callbacks may `fail`/`?` via `fails E`.
- No `String`/`Substring`. Use `str` or `std.bytes.Bytes`. For binary encoding, use `@derive(bind.Pack)`.
- Runtime: "No guaranteed tail calls; use `loop` + `continue(...)`."

**Traps named**

*CLI and refusals:*
- `blood --json check` prints `{ ok, diagnostics }`. Outside a `package.blood` or `workspace.blood` tree, `check`/`test`/`build` exit 2 (JSON: `no_project`).
- `--frozen needs an accepted head`: run `blood check` first.
- `untyped_literal`: annotate or suffix, e.g. `let x: u64 = 5` or `5u64`.
- `unbound_name`, `dot_call`: use `.Some(x)`/`.None` for values.
- `syntax_error`: no `/* */`, use `//` or `///`. `region`/`recur` are keywords, so write `r#region`. Parenthesize trailing-brace closures in `if`/`while`/`for`/`match` headers.
- `loop_arity_mismatch`, `infinite_loop_without_type`: `continue(..)` passes all state. `loop` needs `break` or `return`.
- `moved_read_param`, `region_escape_return`: read params need `move` or clone. Views cannot outlive `provide { std.mem.Arena }`.
- `totality_violation`: for `requires a < b` on `K: Ord`, `blood check` verifies the trait signature. At specialization, `build`/`run`/`test` must prove the concrete method terminates without effects.
- `service_wiring`: declare `fn f() needs { std.os.Libc }`. Use `provide` at the root or in a helper with the service.

*Runtime:*
- Native `blood test` prints `blood trap: <code>` and exits 1. Built programs exit 101 on traps, 1 on uncaught failures.
- Checked: `+ - *` and unary `-` (`integer_overflow`), shift counts (`shift_out_of_bounds`), division (`division_by_zero`). `@overflow(wrap)` wraps arithmetic and masks shift counts. `/ 0` and signed `MIN / -1` still trap.
- Integer conversions never trap. Values that don't fit wrap: with `let n: i64 = -4`, `n.to_u64()` is 18446744073709551612. Clamp first: `std.num.clamp(n, 0, 255).to_u8()`. Floats stop at the type's limits, and NaN gives 0.
- `bounds_check`: use `v.get(i)?`. Also `requires_violation`, `ensures_violation`, `assertion_failed` (native test: `blood failure: assert failed`), `empty_read`, `use_after_free`, `double_free`, `change_under_view`.
- `step_budget_exceeded`, `heap_budget_exceeded`, `buffer_copy_budget_exceeded` map to `max_steps`/`max_heap_allocs`/`max_buffer_copies`. Put `@budget(max_heap_allocs: 0)` on a test wrapper, not a hot leaf.
- Hostile keys can slow unseeded `Map`, `Set`, and `std.OrderedMap`. Use `std.SecureMap<K, V>`.

*Clone and ownership:*
- `Vec.append_cloned(mut v, more)` clones. Prefer `append_move(mut v, move more)` or `append_copy`.
- `Vec.slice(v, a, b)` clones. Prefer `v.view_of()[a..b]` or `v.slice_mut(a, b)`.
- `v.get(i)`, `find(p)`, `filter(k)` clone. Prefer `v.get_view(i)` or `v[i]`, `find_index(p)`, `retain(k)`.
- `Map.get`, `get_str`, `lookup*`, and `std.OrderedMap.get`/`*_at` clone. Prefer `get_view(k)`, `get_view_str(key)`, `key_view_at(i)`, `value_view_at(i)`.
- `Map.keys/values/entries` clone. Prefer `keys_view()`, `values_view()`, `for_each`, `into_entries()`.
- `std.buf.get<T>` borrows and traps. `Vec.get` and `std.json.Value.get`/`at` clone. Use `get_view` or `at_view`. `to_str()` is owned, so drop `.clone()`.
- Avoid slice allocation: `let tail: view str = s[a..b]`.
- `for x in vec` borrows. `for x in move xs` owns. For a FIFO drain: `v.reverse()`, `v.pop()`. After `v[last]`, call `v.truncate(last)`. No `move v[i]`. Use `std.Vec.replace(mut v, i, move x)` or `std.Vec.take(mut v, i)`.

**Relevance to your areas** (the page does not address these topics directly)
- **Decimal money arithmetic:** Decimal type not found. Relevant: checked integer overflow traps (`integer_overflow`), no arithmetic overloads, and integer conversions wrap silently instead of trapping.
- **Parsing JSON in tests:** Not covered beyond clone rules. Use `std.json.Value.at_view` / `get_view` instead of `get`/`at`, which clone. Test budgets (`@budget`) can trip on heavy parsing.
- **PostgreSQL:** Not found.
- **Date handling:** Not found.
- **String formatting:** No `String`/`Substring`, so use `str` or `std.bytes.Bytes`. Also `let tail: view str = s[a..b]` avoids allocating.
- **Generic collections (maps, sorted iteration):** No `Map.iter()`/`Vec.iter()`, so iterate with `for_each` or `keys_view()`/`values_view()`. Unseeded `Map`, `Set`, and `std.OrderedMap` are hash-flooding-prone, so use `std.SecureMap<K, V>`. `std.OrderedMap` has `key_view_at(i)`/`value_view_at(i)`. Sorted-iteration specifics not found.
