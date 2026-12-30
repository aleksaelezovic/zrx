# Agent instructions

This is the canonical guidance for zrx. Edit this file directly. The other
agent instruction files are symlinks.

## Scope and workflow

zrx is an experimental declarative push-stream library for Zig 0.17.0,
pinned by [`.zigversion`](.zigversion). Start with the
[public exports](src/core.zig), [guide](docs/guide.md) and
[examples](examples/README.md). Use Zig's standard library, including
`std.Io`, its containers and allocators. Keep the core free of external
dependencies and custom schedulers.

- Work in reviewable increments and stop at agreed review points. Distinguish
  accepted behavior, current implementation choices and proposals. Show the
  actual code behind a proposed API, including any helpers, retained machinery,
  runtime storage and tradeoffs that affect the decision.
- Prefer one spelling for a concept. Check whether existing primitives already
  express the behavior before adding an operator, option or public entry point.
  Keep public constructors lowercase and type names capitalized. Follow Zig
  conventions internally. Use lowercase names for stream declarations.
  Alias `@This()` to `Self` for method signatures. Group type assertions in a `comptime { ... }` block
  at the top of the relevant function or loop, after any required declarations.
  Separate the block from the surrounding code with blank lines.
- Keep [docs/BACKLOG.md](docs/BACKLOG.md) as the single list of deferred work
  and open decisions. The previous implementation lives in Git history. Its
  feature catalog creates no obligation to port anything. Get agreement before
  restoring features or changing shared contracts.
- Keep the README short. Put details and examples in the guide. Report what
  changed, what was measured, any coverage lost, and a concrete next step.

## Streams and pipes

- [stream.zig](src/core/stream.zig) separates a generic `Declaration`, its
  specialized `Stream` and a live `Instance`. `genericStream(make, params)`
  defers `make(In, params)`. `stream(Spec)` wraps a fixed spec. Compose
  declarations in `pipe` and `app`.
- `p.of(T)` validates the concrete `Spec` and exposes `Input`, `Output`,
  `Result`, `meta`, `init(deps, dest)`, `once` and `run`. Specialization
  requires no dependencies and does no injection.
- A spec declares `Output`, defines `push(self: *Self, item: In, dest: anytype) Flow`
  and can define `finish(self: *Self, dest: anytype) void`. The item parameter
  and any explicit `Input` must match the supplied type. A source starts with a
  `void` event. A sink declares `End` and receives `{}`. A `void` output still
  carries events.
- [ops.zig](src/core/ops.zig) checks the final handler parameter against the
  input at specialization. Keep error-item and operator-specific checks here.
  `di.Bound(f, arity)` binds typed leading dependencies once. Trailing
  parameters receive data and can be generic. A fold emits its state at finish.
- [pipe.zig](src/core/pipe.zig) implements `sequence`, exported as `pipe`.
  Normalize nested tuples here. The original grouping lives in
  `p.params.children`. `Sequence(In, params)` is a normal spec factory.
  Resolve each input from the preceding output. Reject stages after a sink.
  Store child specs directly and borrow them through `initInstance` for
  each call. Finish children in order.
- [metadata.zig](src/core/metadata.zig) keeps labels on declarations.
  `withMeta(data)` replaces labels and preserves parameters.
  `stream(Spec)` reads defaults from the supplied spec. A generic factory's
  result cannot change declaration metadata. Keep labels out of instance types.
- A declaration delegates `once(deps, item)` to `of(@TypeOf(item))` and
  `run(deps)` to `of(void)`. The specialized stream owns execution.
  `once` pushes one input and finishes even after `.done`. For open streams
  `First` keeps the first emission, including one at finish, and answers
  `.done`. An empty result is null. For sinks `once` returns void.
  Only `void` to `End` streams can `run`.
- `p.of(T).init(deps, dest)` creates a manually driven instance.
  `Instance` stores `spec` and `dest` by value or borrows via pointers.
  A spec receives a push-only `Receiver` for the duration of a call. Never
  retain it. The caller finishes any external destination.
- Stop producing when a push answers `.done`. A stage that decides to stop
  keeps answering `.done` if offered a final item. The caller invokes
  `finish()` once, including after `.done`.
- Application errors travel as items. Require explicit handling of error
  items. `terminate()` accepts an error set or `E!void` and stops its own
  pipeline on failure. Keep acquisition and task errors in the app runner.

## Injection and resource ownership

- [di.zig](src/core/di.zig) resolves types at compile time. Prefer an exact
  dependency and otherwise construct structs recursively. This also applies
  to each spec. An exact spec value seeds each occurrence with a shallow copy.
  When constructing from fields, preserve defaults. A required optional needs
  a typed optional value, possibly null.
  Injection does no acquisition and calls no user constructors.
- A value request copies. A pointer request needs stable storage. An acquired
  resource can supply mutable and const borrows. Constant and external value
  slots are read-only. Explicit pointers retain Zig's shallow const semantics.
  Pass a pointer to a tuple to borrow its fields. Reject ambiguous borrows
  and attempts to gain mutability.
- [resource.zig](src/core/resource.zig) is independent of streams. `input(T)`,
  `value(v)` and `resource(acquire, release)` are declarations. `resources`
  merges nested groups into one scope. Derive edges from the same resolution
  plan used for injection, including release arguments and nested fields.
  Reject duplicate keys in a scope and report cycles with the dependency path.
- Acquire ready providers in declaration order. Roll back the acquired prefix
  on failure. After success, keep the owner in place until reverse release.
  Release returns void. Borrowed views and pointers must stay within that
  lifetime.

## Apps and concurrency

- [app.zig](src/core/app.zig) preserves the declared tree and builds a flat
  job list and a composite resource at compile time. Collect local providers
  before resolving streams. A nested app can receive dependencies from a
  later enclosing app. Defer checks requiring the full environment until
  acquisition or execution.
- Each occurrence owns its local slots. Scopes without local providers can
  reuse a parent's view. Lookup walks ancestors. A nearer binding shadows
  `T`, `*T` and `*const T` together. Keep child resources private from parents
  and siblings, including through structural construction. Never copy whole
  ancestor environments into children.
- The outer app accepts the declared inputs, acquires parents before children
  and completes acquisition before launching work. One pipeline runs directly.
  Several run concurrently using `std.Io` visible at their common ancestor.
  Shared mutable data requires synchronization or separate write locations.
- The common ancestor's `std.Io` schedules all jobs in one `std.Io.Group`.
  A child can inject a different `std.Io` for its own operations.
  On partial launch failure or caller cancellation, request cancellation and join started
  work before releasing resources. Blocking operations must cooperate.
  Keep `error.ConcurrencyUnavailable` observable. Never silently serialize
  concurrent jobs.

## Verification

- Run `zig build test` in Debug and with `-Doptimize=ReleaseFast`.
  `zig build check` adds formatting and the cross-target catalog, including
  freestanding builds of the synchronous core. Behavior suites in `tests/`
  import the public `zrx` module. Keep the examples small, one operator per
  line, with exact output checked in [build.zig](build.zig).
- Diagnose misuse at the earliest point with enough type information. Explain
  the mismatch and how to fix it. Pair each negative fixture in
  [tests/compile_fail](tests/compile_fail) with its expected diagnostic in
  [tests/compile_fail.zig](tests/compile_fail.zig). Check both success and
  rejection when changing inference or injection. Keep reflection within
  `di.quota` and exercise deep composition in [tests/depth.zig](tests/depth.zig).
- Coordinate concurrency tests with observable events. Avoid sleeps, fixed
  yield counts and unsynchronized logs. Test failed startup, partial launch,
  caller cancellation, local termination and release after joins. For
  supervision changes repeat the concurrency suite under a watchdog in both
  modes. Treat a hang or a missing binary as failure.
- Run `zig build zero-overhead` for changes to the synchronous path. Add or
  extend [fixtures](tests/zero_overhead/cases.zig) and compare results against
  the handwritten versions in [behavior.zig](tests/zero_overhead/behavior.zig).
  Prefer `same_*`. Document any weaker `lean_*` comparison. Keep
  [same_code.zig](tools/same_code.zig) strict. Avoid forced inlining.
- Report the fixtures, targets and results. Matching normalized LLVM
  instruction shapes does not prove identical machine code or establish
  costs for untested pipelines, resource setup or task scheduling.
  `zig build benchmark` measures one pipeline against its loop. Give the
  hardware, units, input size and sampling method when quoting timings.

## Packaging and releases

- Keep the README quickstart in sync with
  [examples/quickstart/main.zig](examples/quickstart/main.zig). Check install
  instructions with [.github/scripts/consumer-smoke.sh](.github/scripts/consumer-smoke.sh)
  against a source archive. Include everything the consumer build imports or
  embeds in `.paths` in [build.zig.zon](build.zig.zon).
- [Validation](.github/workflows/validation.yml) checks pull requests into
  `main` on Linux, macOS and Windows. Linux also checks formatting and cross
  compilation. Run the checks locally on feature branches.
- Stack release work into `release/vX.Y.Z`. The release PR targets `main`
  and updates the package version and install instructions. The owner tags
  the merged commit reported by GitHub. Published version tags are immutable.
  [Release CI](.github/workflows/release.yml) validates the tag, checks the
  archive and creates a draft. Leave tags and publication to the owner.
