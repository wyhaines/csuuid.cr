# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

A Crystal shard providing `CSUUID`, a UUID variant that embeds a high-resolution timestamp so the IDs sort chronologically both as strings and as objects. The entire public surface lives in a single struct in `src/csuuid.cr`.

## Commands

```sh
shards install                    # install dependencies into lib/
mkdir -p bin && crystal build -o bin/ameba lib/ameba/bin/ameba.cr  # build the linter (ameba >= 1.7 no longer does this on install)
crystal spec -t -s                # full test suite (matches CI)
crystal spec spec/csuuid_spec.cr  # one file
crystal spec -e "creates a UUID randomly"  # one example by name
crystal tool format --check       # CI format gate
crystal tool format               # apply formatting
bin/ameba                         # lint (CI runs this)
crystal docs                      # build API docs into docs/
crystal run -p -s -t --release benchmark.cr   # benchmark vs stdlib UUID
```

The CI workflow (`.github/workflows/ci.yml`) is the source of truth for what must pass: `crystal spec -t -s`, `crystal tool format --check`, and `bin/ameba`. `shard.lock` is gitignored, so CI resolves dependencies fresh on every run and can pick up newer versions than your local `lib/`. A stale local `bin/ameba` can pass while CI fails. If CI and local results disagree, run `shards update` and rebuild ameba. GitHub disables the scheduled CI workflow after 60 days of repository inactivity. Re-enable it with `gh workflow enable ci.yml`. The full suite takes about 20 seconds, almost all of it a `Benchmark.ips` block comparing against `UUID.v7`. Its table and the "benchmarking without the `--release` flag" warning are expected output. Use `-e` to skip it while iterating.

The PCG32 and benchmark examples set `CSUUID.prng = Random::PCG32.new` globally and never restore it, so any example that runs after them is not using the default ISAAC generator. That's why the multithreaded stress example ("uses ISAAC safely across threads") sets ISAAC itself and restores the old generator in an `ensure`. PCG32 doesn't crash under races, so that example would pass even with the locking broken.

## Byte layout (the central design decision)

The 16-byte buffer, as the code actually writes it:

```
buffer offsets:  | nanoseconds | seconds (low 6 bytes) | identifier |
                 |    0..3     |         4..9          |   10..15   |

to_s output:     SSSSSSSS-SSSS-NNNN-NNNN-IIIIIIIIIIII
```

`initialize_impl` encodes the full 8-byte seconds value at offset 2 and then writes nanoseconds over bytes 0..3, and that overwrite is what drops the top two bytes of seconds. The order of those two `encode` calls matters. Dropping the bytes is a deliberate tradeoff: it keeps 6 identifier bytes without doing seconds*1e9+nanoseconds math on every generation. Identifiers, whether hex `String` or `Slice`, are cut to their first 6 bytes, and shorter ones are padded with zeros on the right.

`to_s` reorders the buffer so the **string form** sorts chronologically (seconds first). `initialize(uuid : String)` reverses that reordering. If you change one, change the other and add a round-trip test. The raw buffer is not sortable, so `<=>` compares `(seconds, nanoseconds, to_s)` instead of bytes.

`==` and `hash` come from `def_equals_and_hash @bytes`. `seconds_and_nanoseconds`, `timestamp` and `utc` decode `@bytes` on every call. Don't bring back memoization. `bytes` is public and mutable, so any cache can go stale, and under Crystal's default `Struct#==` the old cached fields made CSUUIDs with identical bytes compare unequal. The caches didn't help speed either: a release-build benchmark got faster at sorting 100k CSUUIDs and at calling `timestamp` on 100k after they were removed.

## Concurrency model

There are two `Crystal::SpinLock`s:

- `@@mutex` guards `CSUUID.unique`'s shared state (`@@unique_seconds_and_nanoseconds`, `@@unique_identifier`). When a call lands on the same nanosecond as the previous one, `unique` increments the identifier bytes instead of drawing new random ones. That is how it avoids duplicates within the process.
- `@@isaac_mutex` exists because `Random::ISAAC#random_bytes` is not thread-safe. Concurrent calls raise `IndexError`, which the stress spec reproduces on 8 threads. Every `prng.random_bytes` call must go through it: the one in `initialize_impl` (constructors pass a `nil` identifier down instead of generating their own) and the one in `unique`.

`unique` calls `new` while holding `@@mutex`, and neither lock is reentrant, so nothing reachable from a constructor may take `@@mutex`. Breaking that rule caused the MT deadlock fixed in commit b71cf5c, and it is why the second lock exists. Lock order is always `@@mutex` first, then `@@isaac_mutex`, never the reverse.

`SpinLock` was chosen back when it compiled to a no-op in non-MT builds. In current Crystal (1.22 at the time of writing) it is a real atomic spinlock unless the program is built with `-Dwithout_mt`. It is also `:nodoc:` stdlib-internal API.

## Version sync invariant

`VERSION` (plain text) is the single source of truth. `src/version.cr` reads it at compile time with the `read_file` macro. `shard.yml`'s `version:` must match it, and `spec/version_spec.cr` enforces that. When bumping, update `VERSION` and `shard.yml` together.

## Dependencies worth knowing

- `time-ext` adds `Time#internal_seconds` / `Time#internal_nanoseconds`, which expose `Time`'s raw `@seconds` / `@nanoseconds`. The encoding depends on them.
- `parse_date` is only used by the specs. It is declared under `dependencies`, not `development_dependencies`, so it gets installed for anyone who depends on this shard.

## Style

`.editorconfig` enforces 2-space indent, LF, trimmed trailing whitespace, and a final newline. `crystal tool format` handles this for `.cr` files.
