# Why one pipe

A pipe should be usable on its own, inside another pipe, or as one path of a
branch. Moving a path onto a worker should change where it runs while keeping
the same way to connect its output. That is why the unit of composition and
the thing we run are both pipes.

## One example

```zig
const first = z.pipe(.{ z.take(2), z.fold(0, add) });
const rest = z.queue(2, .{ z.skip(2), z.fold(0, add) });

const total = z.pipe(.{
    z.branch(.{ first, rest }),
    z.fold(seed, add),
    z.forEach(store),
});
try total.run(z.fromSlice(items), .{ io, &result });
```

Given `1, 2, 3, 4`, the first path emits `3` and the queued path emits `7`.
The shared fold receives both and stores `seed + 10` once. Replacing
`z.queue(2, ...)` with `z.pipe(...)` keeps the same connections. The extra
queue and task disappear. The sum works in either emission order.

## What is shared

| When | What exists | Why |
| --- | --- | --- |
| Construction | A definition with its settings | Counts and seeds can come from runtime data. |
| Compilation, once the input type is known | One internal `Pipe` type with `name`, `Output`, `State` and `threaded` | Composition can inspect every child the same way. |
| Each run | Fresh state per occurrence, with dependencies bound by type | Reusing a definition cannot accidentally share a counter or accumulator. |

The public values can have different Zig types. A filter stores different
settings from a fold. Forcing every value into one concrete runtime layout
would require a common storage strategy or indirection. Our earlier
`Pipe(In, Out).init(...)` avoided that cost by freezing the settings at
compile time. It also gave named pipes a separate construction path.

Instead, [the binder](src/pipe.zig) gets the input type from the source or
the preceding pipe. It can then check the connections and specialize the
calls. Handlers and wiring are known at compile time. Queue capacities and
worker counts currently determine array sizes, so they are also compile-time
values. The name records intent. The execution code uses capabilities such
as `threaded` and the state’s methods.

## Why push, stop and finish are separate

- **Push** delivers one input. The [step](src/step.zig) helper lets a handler
  skip it or emit one value. A pipe such as `flatten` can call the next input repeatedly.
- **Stop** answers whether the producer should send more. In the example,
  `take(2)` answers `.done` after the second item. The branch keeps feeding
  the other path. An error travels separately as a Zig error.
- **Finish** lets a successful path emit pending output. The first fold
  still owes its `3` after it stops taking input. Finishing the shared fold
  at that point could lose the queued path’s `7`.

Zig checks at compile time that a pipe passed to `.run(source, deps)`
ends in a sink. The source supplies the input and the run
owns the state, so a separate program object would add no information.

## Where coordination belongs

[Branch and route](src/split.zig) decide who receives an item. Branch sends
it to every live path. Route selects the first match. Emitting paths agree
on one output type and feed the same [downstream input](src/join.zig).
A sink contributes no items.

Synchronous paths call that input directly and finish in a known order.
When several paths or workers can push concurrently, the input serializes
pushes and the last producer finishes it. [Merged sources](src/source.zig)
reuse the same serialization, then the run finishes the pipe once the sources
return. A join forwards emissions as they arrive. It does not pair results
by input item.

[Queue and concurrent](src/work.zig) own the bounded buffer. A full buffer
makes the producer wait. Each worker has private state, so a fold inside
`concurrent` computes a result per worker. Put the fold after the join for
one result across all workers. These choices are local to the pipe that
introduces the work. There is no separate segment abstraction.

## What zero overhead means here

The target for synchronous composition is the handwritten loop. Check the
optimized code as well as the result. At `4c5347b`, all seven baseline
examples matched the handwritten LLVM instruction comparisons on ARM64 and
x86-64. In the wider set, one x86-64 branch example still used three extra
machine instructions. Buffering and coordinating actual workers have costs.

## Why the code says Pipe or Self

Inside `Pipe`, the name `Pipe` and `@This()` denote the same type.
`const Self = @This();` gives it a local alias. The alias is useful in
`Chain`, which returns an anonymous struct. Its nested `Forward` link uses
`@This()` for the link and `*Self` for the enclosing chain. The spelling
has no effect on specialization or inlining.
