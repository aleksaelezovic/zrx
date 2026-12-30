# Stream core

Start with the [quickstart](../examples/quickstart/main.zig). All examples use
the `zrx` module and Zig 0.17.0.

## Choose how to run

| Call | Input | Result | Lifetime |
| --- | --- | --- | --- |
| `p.once(deps, item)` | One item, type inferred | First output as `?Output`, or `void` for a sink | One instance per call |
| `p.of(T).once(deps, item)` | One item coerced to `T` | Same as above | One instance per call |
| `p.run(deps)` | One `void` event | `void`, requires `End` | One instance per call |
| `p.of(T).init(deps, dest)` | Caller pushes items of type `T` | An instance | Caller invokes `finish()` once |
| `try service.run(inputs)` | Each pipeline starts with `void` | Each ends in `End` | The app owns resource acquisition, execution and release |

A declaration such as `map(f)` or `pipe(...)` waits for its input type.
`p.of(T)` produces a specialized stream at compile time. Its `Spec` is the
concrete struct containing the fields and methods for one stage. Only
`init` constructs an instance with its own state and a destination.
Both `once` and `run` do that for you and finish the instance before returning.

### Capture a result

```zig
const find = zrx.pipe(.{ zrx.flatten(), zrx.filter(isEven) });
const first = find.once(.{}, [_]u32{ 3, 5, 8, 10 }); // ?u32 holding 8
const empty = find.once(.{}, [_]u32{ 3, 5 });        // null

fn isEven(n: u32) bool {
    return n % 2 == 0;
}
```

One input can produce many outputs. For an open stream, `once` asks the
producer to stop at the first output. It still finishes the instance.
A value emitted during finish can fill an empty result, as in the quickstart's
fold. It cannot replace a captured value. If the result contains a pointer
or slice, its backing storage must survive the call. A view into temporary
stream state is only safe to consume during the push.

A sink declares `pub const Output = zrx.End` and receives `{}` as its
destination. In that case `once` returns `void` and the sink decides when
to stop. A stream emitting a `void` event instead returns `?void`, which
distinguishes the event from an empty result. An optional item likewise
gives two levels of optionality. Error unions travel as items.

### Drive an instance

A handler's trailing parameters receive data. Leading parameters are
dependencies bound when the stream is created.

```zig
const zrx = @import("zrx");
const Factor = struct { by: u32 };

fn scale(factor: Factor, n: u32) u32 {
    return n * factor.by;
}

const Total = struct {
    n: u32 = 0,

    pub fn push(self: *Total, n: u32) zrx.Flow {
        self.n += n;
        return .more;
    }
};

test "manual driver" {
    var total: Total = .{};
    var live = zrx.map(scale).of(u32).init(.{Factor{ .by = 3 }}, &total);
    for ([_]u32{ 2, 4 }) |n| {
        if (live.push(n) == .done) break;
    }
    live.finish();
    try @import("std").testing.expectEqual(18, total.n);
}
```

Pass `&total` to update the caller's destination. Passing `total` by value
stores a copy in the instance. Use `@TypeOf(live)` to name the instance type.

Call `finish()` once, even if a push answered `.done`. Each stage invokes
its spec's optional `finish(dest)` before the next stage finishes. This lets a
final fold result pass through the rest of the pipe. The caller remains
responsible for finishing an external destination. Do not push again
after finishing.

## Compose streams

Use `pipe(.{ ... })` with operators, custom streams and nested pipes. A nested
operator tuple works too. The end of one stage determines the next input.
A sink must come last.

| Operator | Behavior |
| --- | --- |
| `map(f)` | Emit the result of `f(deps..., item)`. |
| `filter(f)` | Forward the item when the predicate returns `true`. |
| `tap(f)` | Call a void effect, then forward the original item. |
| `fold(seed, f)` | Accumulate with `f(deps..., state, item)`. Emit the final state at finish, including the seed for empty input. |
| `flatten()` | Emit elements of a slice, array or pointer to an array. Stop iterating on `.done`. |
| `terminate()` | Consume `E!void` or an error set. Stop this pipeline on the first error. |

A declaration waits for its input type. For example, `zrx.map(scale).of(u32)`
has `Input` and `Output` equal to `u32`. The compiler checks the handler's
item parameter and passes each output type to the next stage. Use
`p.of(T).Output` to inspect the result without injecting dependencies.
Pass the original declaration to `pipe` or `app`.

`p.once(deps, @as(u32, 42))` specializes on the exact type of its argument.
For an untyped literal, write `p.of(u32).once(deps, 42)`. Both forms create
the same stream. Similarly, `p.run(deps)` delegates to `p.of(void).run(deps)`.
A specialized stream can run only when its input is `void` and its output
is `End`.

A fold takes its state type from the reducer's state parameter when declared.
For an `anytype` state, give the seed a concrete type such as `@as(u64, 0)`.

### Custom streams

The spec is the state for one occurrence. The type of the second parameter
of `push` is the input. Use a factory for an operator whose output depends on
that input. Pass one comptime argument to `genericStream`. Use a struct for
several settings or `.{}` for none. The factory receives the input type and
that argument and returns the spec itself.

```zig
fn repeat(comptime times: usize) type {
    return zrx.genericStream(Repeat, times);
}

fn Repeat(In: type, comptime times: usize) type {
    return struct {
        const Self = @This();
        pub const Output = In;

        pub fn push(_: *Self, item: In, dest: anytype) zrx.Flow {
            for (0..times) |_| {
                if (dest.push(item) == .done) return .done;
            }
            return .more;
        }
    };
}
```

For a fixed type, use `zrx.stream(Spec)` directly. An optional
`pub fn finish(self: *Self, dest: anytype) void` can emit buffered items.
The destination is borrowed for that call. A producer stops pushing when
answered `.done`. A stage that ends a stream itself must keep answering
`.done` if later offered a final value.

### Errors and metadata

A fallible map emits its entire error union as an item. Use a handler that
explicitly accepts that type. A successful payload needs a consumer too.
The [errors example](../examples/errors/main.zig) sends `error{Full}!void`
through `tap(report)` and `terminate()`. The error stays local to that pipeline.
A spec can emit errors during `finish` the same way.

`op.withMeta(.{ .name = "read" })` labels an occurrence, including a whole
pipe. Read the label through `op.meta.name` at compile time. A second
`withMeta` replaces the labels. The factory argument remains in `op.params`.
A pipe stores the original grouping in `p.params.children`, so
`p.params.children[0].meta` reads the first child's labels before execution.

`stream(Spec)` takes its initial labels from `Spec.meta` when declared.
For a generic stream, set labels on the declaration with `withMeta`. A
factory's own `Spec.meta` remains available through `p.of(T).Spec.meta`.
Specialization keeps the declaration's labels, even for a one-child pipe.

## Dependency injection

`zrx.inject(T, deps)` resolves a type from a tuple or an acquired view. A
stream uses the same rules for its spec and every child. An exact value wins.
Supplying a `Counter{ .n = 5 }` dependency starts every occurrence of that
spec with a copy of the supplied counter. Its pointer fields still refer to
the same targets. Otherwise the injector fills required fields recursively
and preserves defaults, including fold seeds. Injection never calls constructors.

| Field | Meaning |
| --- | --- |
| `config: Config` | Use the supplied `Config` or construct it recursively. |
| `count: usize = 0` | Local state. It starts at zero even with a `usize` dependency. |
| `trace: ?*Trace` | Supply the exact optional type. A typed null is valid. |
| `trace: ?*Trace = null` | A local default. To override a nested options struct, inject that whole struct. |

A value request copies the value. A pointer request borrows stable storage.
A mutable pointer can satisfy a read-only request. Constness is shallow, as
in Zig. Provide distinct role types when two dependencies would have the same
key. Duplicate, ambiguous and missing dependencies are compile errors.

| Storage for `T` | Possible borrows |
| --- | --- |
| Slot acquired by `resource` | `*T`, `*const T` |
| Slot declared by `input(T)` or `value(t)` | `*const T` |
| Tuple passed by value | Pass pointers explicitly |
| Pointer to a tuple | Borrow according to the tuple's mutability |

Keep borrowed values alive through the last use. In particular, do not move an
acquired owner or let its pointers escape release. An explicit `input(*T)`
passes the caller's mutable pointer through unchanged.

## Resources

A resource declaration is a type. `input(T)` names an external argument,
`value(v)` supplies a constant and `resource(acquire, release)` owns a computed
value. Use `null` for an unnecessary release. Acquisition may return `T` or
`E!T`. Release returns `void` and its last parameter is `T`, `*T` or `*const T`.
Both functions can request dependencies as leading parameters.

```zig
const Runtime = zrx.resources(.{
    zrx.resource(processIo, null),
    zrx.input(std.process.Init),
});

fn processIo(init: std.process.Init) std.Io {
    return init.io;
}

fn serve(init: std.process.Init, comptime pipeline: anytype) !void {
    var owner: Runtime = .{};
    const deps = try owner.acquire(.{init});
    defer owner.release();
    pipeline.run(deps);
}
```

Nested `resources` merge into one scope. The compiler orders dependencies of
both acquisition and release, including dependencies inside aggregates.
Declaration order breaks ties among ready providers. Cycles are compile errors.
Acquisition failure releases the successful prefix in reverse order.

## Apps and scope

The [scopes example](../examples/scopes/main.zig) runs an API and a worker.
Here is its declaration using the example's names.

```zig
const worker = app(.{
    value(Config{ .name = "private" }),
    resource(Queue.open, null),
    readQueue,
});
const service = app(.{ shared, readApi, worker });
```

| Consumer | Config | Database | Queue |
| --- | --- | --- | --- |
| API | shared | root instance | unavailable |
| Worker | private | same root instance | worker instance |

Each app collects all its local resources before assigning streams to scopes.
Children inherit from their parent. A nearer binding hides the parent for
`T`, `*T` and `*const T` together. A read-only child value therefore cannot
expose a mutable parent through a different pointer spelling. A resource
requesting its own local key forms a cycle. Use distinct types for an input
and its replacement. Parents and siblings cannot inject a private provider,
even if the provider's struct has defaults.

The app type keeps the written tree in `declaration`. Its compile-time `plan`
contains a composite resource, jobs with scope indices and the supervisor's
scope. A group without local resources can reuse its parent's view. Each
occurrence with local resources owns separate slots. The compiler walks
ancestors for each requested type. A live view holds one pointer to the owner.

Call `try service.run(.{ init.io, &report })` with the inputs required across the
tree. The runner acquires parents before children, then starts the pipelines.
One pipeline runs on the caller. Several run concurrently in one
`std.Io.Group` on the `std.Io` visible at their common ancestor. A child's
own `std.Io` is available to its handlers and resources. It does not select
the scheduler. Synchronize shared mutable
state or have each job write separate fields. The runner joins tasks before
releasing resources in reverse order. A launch failure can occur after some
jobs started. In that case the supervisor requests cancellation and joins
those tasks. Cancellation requires cooperation from blocking work.

An app can return resource acquisition errors and, for concurrent apps,
`error.ConcurrencyUnavailable` or `error.Canceled`. Stream errors remain items.

## Verification

- `zig build test` runs the public suites, compile-error cases, examples and
  optimized-code checks. Repeat with `-Doptimize=ReleaseFast`.
- `zig build check` adds formatting and cross-compilation. Hosted targets cover
  Linux on x86-64, AArch64 and RISC-V, macOS on AArch64 and Windows on x86-64.
  The synchronous fixtures also compile for freestanding Wasm32 and Thumb.
- `zig build zero-overhead` compares normalized LLVM instruction shapes against
  handwritten loops on baseline AArch64 and x86-64 Linux. On each target,
  34 fixtures match exactly after normalization. Nine use the `lean_*`
  limit of 25% extra instructions, no non-intrinsic calls and no increase
  in the number of loads, stores or stack allocations. They cover buffering,
  early stops and flattening slices. Separate tests compare results.
- Some workloads use test-only custom streams for operations such as batching.
  The 256-byte row comparison uses explicit vectors in both implementations.
  Building the same row with a scalar loop passes the behavior test but
  exceeds the instruction budget on both targets. See the [backlog](BACKLOG.md).
  These checks do not measure concurrent scheduling.
- `zig build benchmark` times a pipeline and its loop on the host.
