# Examples

## Root-built examples

Run all examples in this section from the repository root with
`zig build example`. To run one, use its named step, such as
`zig build example-quickstart`.

[Quickstart](quickstart/main.zig) ·
[Composing arguments](compose/main.zig) ·
[Concurrent](concurrent/main.zig) ·
[Dependencies](dependencies/main.zig) ·
[Errors](errors/main.zig) ·
[Routing](routing/main.zig) ·
[Compile-time proofs](proof/main.zig) ·
[Backpressure](backpressure/main.zig) ·
[System](system/main.zig) ·
[Copy lines](copy_lines/main.zig)

## Standalone applications

Each application builds as an independent Zig project.

| App | Purpose |
|---|---|
| [Record processor](record-processor/README.md) | Bounded import validation, normalized output, diagnostics and a summary |
| [Audit archive](audit-archive/README.md) | A JSONL export checked and archived in order, with a slow archive holding the reader back (`batch`, `queue`) |
| [File integrity manifest](file-integrity-manifest/README.md) | SHA-256 of each file, four at a time, with a row for every file that could not be hashed (`concurrent`, `each`, `attempt`) |
| [Multi-file log analyzer](multi-file-log-analyzer/README.md) | Two logs read together, failures to an alerts file and counters per log (`mergeTagged`) |
| [Offline telemetry](offline-telemetry/README.md) | Two sensor feeds as two programs, alerts as they are seen and timed windows archived (`system`, `route`, `batchWithin`) |
| [N-Quads check](nquads-check/README.md) | The grammar of N-Quads as text patterns: statements written the one way, the other lines reported by number (`zrx.ext.pattern`, `route`, `scan`) |
| [HTTP benchmark](http-bench/README.md) | A zrx HTTP server and the same server on `std` alone, measured against each other (`zrx.ext.http`) |

### Project boundary

Each app owns its `build.zig`, `build.zig.zon`, `.zigversion`, `README.md`,
source and tests, and builds from its own directory:

- Pin the same exact Zig version as [zrx](../.zigversion).
- Depend on zrx by the local path `../..` through `b.dependency("zrx", ...)`
  and import its `zrx` module. Do not import library source files by path.
- App dependencies stay in the app's manifest; depending on zrx must not pull
  them in.
- Domain decisions and named pipes belong in the app. Reuse library operators;
  when the library lacks something general, work around it in the app and
  record it in the app's README rather than changing the library in passing.
- Keep `main` lean. Tests import the app's own composition and domain modules.

### Checks

Every app supports, from its own directory:

```sh
zig build
zig build test
zig build test -Doptimize=ReleaseFast
zig build check
```

`test` runs unit tests, the production composition with injected I/O, and the
real executable on finite inputs with its exit status and output asserted.
Executable runs use temporary directories, bounded waits and no network, and
clean up their child on failure. `check` adds formatting.

The root build does not build these apps. Each has its own job in
[CI](../.github/workflows/validation.yml).
