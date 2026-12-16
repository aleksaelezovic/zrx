# Layout and flow counts

The three contracts are operator facts, specialization with bindings and
opt-in child-pipe replacement.
[Usage](guide.md#layout-and-flow-counts) · [Tests](../tests/perf.zig) ·
[Manifest experiment](../examples/file-integrity-manifest/README.md#benchmarking)

## Read-only layout

`zrx.inspect(app)` still needs no bindings. Each pool publishes
`concurrent.workers` and each queue publishes `queue.capacity` and
`queue.storage` through `zrx.meta.facts(Op)`. Storage is `inline_buffer`
or `caller_owned`. Slot bytes depend on the input type at that site.

## Specialization

`zrx.meta.specialize(App, Bindings)` returns the original program chains
in declaration order. A system contributes its members recursively.
The binding planner supplies resolved types, including defaults and
resources. Execution and specialization share the same choice of chain,
including demand tracking for cooperative producers. The query does not
call a handler or check the errors of an actual run.

Layout uses the existing chain `Input` and exposes `StageTypes` in pipe
order. Each stage contributes its input, output, state size and, where
declared, separate `Storage` size.
A composite can publish `subpipes.get(op)` in operator facts and `chains`
in stage facts. The former returns a tuple of constructed child pipes.
The latter is a slice of the corresponding specialized chain types in
that same order. This keeps the rules about each child's input and local
dependencies with its operator. Contents of a custom stage that publishes
neither fact are opaque. Inspection paths, child pipes and stage chains
must agree in declaration order. The [layout tests](../tests/perf.zig)
check actual input and output types, including an `attempt` whose two
children both use `map` with different input types.

`chain_bytes` is the size of the original specialized chain type. A pool's
state already holds its worker chains. A child of `each` is constructed
per input. Adding their sizes to the parent does not give a peak. The
layout excludes task stacks, resource buffers and allocations behind
pointers. It describes declared storage, including padding, before LLVM
optimization.

## Child-pipe replacement

Static inspection only needs the reader. Flow measurement also needs
the matching
`zrx.meta.facts(Op).subpipes.replace(op, parts)`. It returns an operator
with the supplied child pipes in the reader's order. Children may change
type. Preserve every other setting, including runtime values and case
predicates. Return the same output type when child outputs are unchanged.
The caller supplies a tuple of the original arity. The [external gate
fixture](../tests/perf.zig) shows both sides without a private marker.

No core path rewrites a program during ordinary execution. The extension
constructs a new program at the author's request. It rebuilds composites
through these hooks, preserving sources, defaults and systems. It inserts
a synchronous count immediately before each original operator, including
inside children. The original operators still use the normal downstream
cursor, task registration and demand logic. A count ahead of an operator
supporting slice narrowing passes the slice through to that operator.

## Flow

`perf.Report(App)` needs only the operator tree. Its runtime contents are
one sample per declaration. An instance records its start once. Its local
push counter increments before it hands the item on, including an attempt
that fails or gets a done answer. On finish it adds that count to the
shared sample and records a finish. Publication uses relaxed atomic adds.
The counter's own push updates a local integer without reading a clock.
A push that constructs child stages also pays for their publication.
Counts wrap at native unsigned width. Using native atomics keeps the
freestanding 32-bit targets in the compile checks.

A failed run can skip finish. Even a successful run may abandon a child
inside a handled error. The JSON field `partial` is true exactly when
some counter started more or fewer times than it finished. All zeros
mean no counters started. They tell us nothing about run success.
The caller knows the rescue outcome and supplies it to the JSON writer.
The last sink can fail in its finish after every counter has published.
Complete counts keep their direct `next_pushes` even in that failed run.
A successful run with no input is different from a stage whose counts
were lost. Reset a used report with `report = .{};` after the run returns.
Otherwise the next run adds to the same samples.

The version 1 layout and flow documents use the same program number,
path, operator name and graph node. Paths start with the program number,
then alternate operator and child positions in declaration order. Numbers
and paths are local to a build. A third-party composite can reveal children
the structural graph does not describe. For that program node references
are null and paths still distinguish sites. Lookup by a missing or
ambiguous name with `stage` is a compile error. Use `indices(name)` for
all matches in the layout or report type. A missing name still fails at
compile time.

`next_pushes` counts inputs of the next operator in the same pipe when
both sites used ordinary pushes and the report is complete. This includes
final values from a batch. A sub-pipe's last operator has no such sibling.
The counts alone cannot establish instantaneous occupancy. A send can
hand off directly to a receiver. Failed and overlapping sends further
prevent reconstructing queue state.

## Per-item publication

Each instance of a child of `each` or `using` updates its shared sample
on construction and finish. Inside `concurrent`, the workers can contend
on the same declaration even when they process different items.

A local experiment kept child samples beside the parent stage and added
them to the report when that parent finished. For a two-map child on
arm64 macOS, median synchronous time fell from 5.99 to 3.82 ns per item
for `each` and from 5.93 to 3.68 for `using`. The plain loop took about
0.26 ns per item. These were ReleaseFast runs on ten million inputs,
with twelve measured samples per implementation. With a separate handoff
to four workers per item, the difference was small compared to the cost
of the handoff. The measured chain grew from 512 to 928 bytes in that
case.

When the second item failed and the parent skipped finish, the local
table lost even the first completed child's counts. A second experiment
published the local table as each outer push returned, including on error.
That passed the [failure test](../tests/perf.zig). For a single child
item it slowed synchronous `each` from 6.03 to 10.56 ns per item.

Contention matters when workers produce many local items between queue
operations. Four workers each processing blocks of 1,024 inner items
took 197.90 ns per inner item with shared counters and 2.75 ns with
publication on outer return for nested `each`. The plain run took 2.01 ns.
These medians on a shared host illustrate sensitivity to workload shape.
The measured chain grew from 512 to 1,184 bytes. Both experiments remain
outside the extension. See the [backlog](BACKLOG.md#performance).

## Measurement choices

The earlier prototype timed every push and every downstream call.
On a 20-million-item arithmetic pipeline the ordinary run took about 9 ms
and the timed run took about 4.2 s. Subtracting nested calls cannot restore
compiler optimizations or remove instrumentation effects. This design
leaves timing to whole uninstrumented runs. The `same_counted` fixture
compares against a hand loop publishing the **same counts**, with a
separate behavior test. It makes no claim of free counting.

The manifest application owns candidate settings, limits, row verification
and selection. A worker-local fold can emit a different number of values
when the worker count changes. Only the application can check the effects
it cares about. No untried configuration is recommended. The output queue
is an explicit experiment and the original direct continuation stays the
default. A machine inventory alone cannot establish an application's
effective quota, available buffer budget or service rate.

A clear advantage over four workers can coexist with a tie between three
output queues at eight workers. The [manifest report](../examples/file-integrity-manifest/README.md#benchmarking)
keeps every eligible candidate the fastest trial fails to beat clearly
and selects the fewest workers, then the fewest slots. A requested
throughput instead needs headroom for measured variation. These are
application policies. Neither changes a running program.
