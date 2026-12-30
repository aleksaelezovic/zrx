# Backlog

The stream core is experimental. The previous API and extension catalog remain
in the history of `main`. They are outside the scope of this replacement.

## Decisions left open

- Application-wide shutdown requested by a pipeline. Today a caller can inject
  its own coordination primitive. A stream returning `.done` stops only its own
  producer.
- Consumers of declaration metadata, such as inspection and tracing. The core
  preserves metadata at compile time without interpreting it.

## Performance

- Investigate scalar construction of a 256-byte row in `map` followed by
  `fold`. In [loops.zig](../tests/zero_overhead/loops.zig), switching the
  final argument of `wideRows` in `same_wide_rows` to `false` reproduces
  64 vs 36 LLVM instructions on baseline AArch64 Linux and 67 vs 41 on
  baseline x86-64 Linux with Zig 0.17.0. The explicit vector version matches.
