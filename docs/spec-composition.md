# Composition inside zrx

An operator describes work. Its stage holds the state for one run of
that work. The built-in operators share code according to the work
they do and the lifetime of their state.

| Unit of work | What is shared | What varies |
|---|---|---|
| One call | `Apply` binds a handler at stage initialization and calls it on an item. | Which value goes on, whether to drop it, and whether to stop. Only `takeWhile` needs a stop flag between calls. |
| One item | `PerItem` constructs and finishes a synchronous pipe. | `each` supplies a source and tags the output. `using` supplies bindings and feeds the original item once. |
| One stream | `Dispatch` holds a chain for each case. | `branch` visits every live case. `route` selects the first match and can rejoin. |
| One binding scope | The planner computes the order of acquisition and the resulting environment type. | A program supplies defaults, a rescue has its own bindings, and a per-item scope extends the environment. |

These choices are made at compile time. A custom operator still implements
[`Stage(Env, In)`](guide.md#writing-your-own). The pipe and task supervisor
do not dispatch on built-in operator names.

## Which types belong to zrx

Zig gives each struct declaration its own identity. The pipe and route
checks reconstruct the expected type from the tuple or case and compare
it with `==`, as the batch and line checks do. Two structs can have
identical fields and still describe different work.

Programs, systems, rescues and inspection records carry a private marker
specialized for the declaring type. Copying the declaration onto another
type leaves the original owner in the marker. For example, a custom
runnable still receives its values through `run`, and an operator that
embeds a pipe still controls its own `Stage`. The [system tests](../tests/programs.zig)
and [inspection tests](../tests/inspection.zig) exercise those boundaries.

## One signature for a handler

A handler such as `fn add(scale: Scale, offset: Offset, again: Scale, item: u32) u32`
has three leading parameters and needs two values. For a one-item call,
[`di.signature`](../src/di.zig) records the parameter order
`Scale, Offset, Scale`, the storage order `Scale, Offset`, and the data
parameter `u32`. The stage binds the two values once. The call passes the
first value in both positions. The function can use a generic data type
without changing the dependency list.

Dependency keys match exactly. For data, `di.accepts` also checks optional
wrapping, error subsets and compatible pointers, including pointers to
arrays passed as slices. It checks the declared types before instantiating
a generic handler so a mismatch can identify the operator and the two
types. Zig checks the call itself.

A combinator binds the union of its children's requirements. Each child sees
only its own keys in the same order used to infer its result type. This
matters when the children ask for overlapping sets of dependencies. A
pure child gets an empty tuple even when the next child needs a logger.
[Tests for storage and visibility](../tests/di.zig) exercise both cases.

### One field path or several

[`field`](guide.md#selecting-fields) turns a path into a composition of
single-field handlers at compile time. Inspection sees those steps,
and a single name containing a dot still denotes that literal field.
The compiler checks each access against the result of the previous one.

`fields` returns one tuple. The [projection used by argument groups](../src/handlers.zig)
already handles ordered evaluation, result types and errors. Here every
selector reads input zero. A group can then split that tuple explicitly.
This keeps a group of two handlers on two inputs distinct from two
selectors reading one record.

In the [invoice fixture](../tests/zero_overhead/cases.zig), the
pipeline and the hand loop both read twelve bytes per row. LLVM loads
the two nested fields together in the pipeline and splits them. The
hand loop loads each field separately. `lean_fields` checks for no
calls or extra memory traffic. [Behavior tests](../tests/zero_overhead/behavior.zig)
compare the results.

### Argument groups in compose

An ordinary step has one result. Automatically expanding a tuple result
would change calls to handlers that take a tuple as data, and looking at
the available bindings would make the split depend on the program running
the handler. Instead a [group](guide.md#composing-several-arguments) says
how many arguments the following handler receives. Its signature gives
the remaining leading dependencies just as for an operator.

[`compose`](../src/handlers.zig) combines the group and its consumer into
one composite at compile time. Each ordinary slot has an input index.
`constant` and `inject` have none. The same indices drive type checking
and execution. A nested group projects one tuple component into a tuple.
An `inject` slot takes its type from the corresponding declared parameter,
so the usual dependency union and binding rules still apply. A projection
that fails stops evaluation before the next slot.

A type parameter needs its value even when checking the result. The
ordinary result query only sees `type` for both `u8` and `u32`. For
functions declaring a type parameter, the group therefore projects a
zero-size `void` in its place. A composite builds the argument tuple
with the supplied type as a comptime field. It uses that same tuple type
to check the call and to pass the remaining arguments at run time.
The type has no dependency key. Ordinary groups still call their
consumer directly.

Only the first step of a composed reducer receives the state and item.
It can answer the existing [seed query](spec-math.md#the-seed). In a
group the first consuming slot gets the state. Its declared input takes
precedence. Otherwise the consumer's parameter for that slot supplies the
candidate type. A two-slot consumer can also choose the type through
`State` given the item projection's success type. A generic state
projection must preserve the candidate. An explicit seed bypasses that
query, and `Initial.Bind` still checks the result of the whole chain.

Inspection sees the group with its consumer as one opaque step. This
keeps a validator from treating separate arguments as successive
transformations. Map annotations must remain separate steps.
[Handler tests](../tests/handlers.zig) and [proof tests](../tests/proof.zig)
cover these boundaries. The [code comparisons](../tests/zero_overhead/cases.zig)
exercise a record slice, a three-field tuple and a bounded `foldBy`.

## One plan for a pipe

[`Plan`](../src/pipe.zig) specializes a flat operator tuple for an input
type and an environment. It walks the operators once, left to right.
Each operator returns a stage type whose `Output` is the next input.
The pipe exposes `Input` and `Output` on its own stage. Reading those
types does not require the layout of the fields, as the
[extension tests](../tests/extending.zig) check.

The former `Out` function often repeated the work of `Stage`. For example,
`fold` had to infer the accumulator type and bind the reducer in both
functions. It now checks the reducer's return type and uses that same
binding for the execution of the stage. A route can inspect the stage
of each case to check whether the cases can rejoin.

`scan`, `fold`, `foldBy` and `reduce` all use `Initial.Bind` to resolve
the [seed](spec-math.md#the-seed) and check that the reducer can take its
own result as the next state. Only the lifetime of that state varies.
For instance, `foldBy` needs a state per key, while `reduce` binds one
step for a whole iterator and starts fresh on the next item.

The source, a running boundary and a nested pipe use the same cursor.
Its position is part of its type. For example, in a pipe containing
`map`, `queue`, `fold` and `forEach`, the source starts at `map`.
When the source ends, its cursor finishes the stages through `queue`.
The queue's task starts at `fold`. Once it drains the queue it finishes
the remaining stages, so the fold can send its total to `forEach`.
For a nested pipe, finishing stops at the end of that pipe. Its caller
can still push more items into the shared continuation.

Two implementation choices matter for the generated code.

- The cursor points at a tuple of stages. A synchronous program and a
  per-item pipe use `drive` to initialize that tuple in place, keeping the
  buffers in a second local. Combining the two locals added memory traffic
  in six fixtures, including `batch` and `foldBy`. A stored sub-pipe owns
  both tuples. The cursor uses the same address calculation in either case.
  In the [65-stage test](../tests/extending.zig), the source's handle
  shrank from 65 pointers to one. The state itself still grows with the
  number and size of the stages.
- The compiler flattens operator and task lists by sizing the resulting
  tuple once and copying each part into it. This avoids building every
  intermediate prefix of a long list. At setup, one forward walk fills a single tuple in stream order.
  Returning a tuple for each suffix kept intermediate copies on the
  stack. A Debug run with 96 repetitions of a map followed by a queue
  overflowed the stack with those copies and passed with the single tuple.

Bindings enter the [resource planner](../src/resources.zig) as user
bindings or as values already supplied by the enclosing scope. The
caller also knows whether an outer rescue applies. Passing this information
at compile time keeps it out of the value tuple, even when a resource
provides a type that itself looks like a binding.

## Narrowing a source

The first cursor sees the entire source. `feed` gives a leading stage
the opportunity to replace its work with a narrower source. The stage
names the exact source type in `zrx_narrow` and implements
`narrow(self: *const Stage, source: *const Source) Source`. The cursor
advances one position for each match. On the first mismatch the ordinary
source loop starts. Zig resolves the matches at compile time. The original
cursor still owns the end of the stream.

This optimization is for synchronous stages that preserve the item type
and can express their entire effect by changing the source bounds.
The replacement must preserve all observable effects, including what a
later `finish` sees. An ordinary operator needs only its usual `push`.

`skip` and `take` use this for `fromSlice`. Each clamps its own count to
the current length, so there is no `offset + limit` that could overflow.
This requires a fresh pipe and a complete source. A slice pushed through
`flatten` could be just one of many, and merged producers could interleave.
Both keep per-item counting. A slice returned for `each` has a fresh pipe
of its own and can use the same optimization as a program.

[`same_slice_window`](../tests/zero_overhead/cases.zig) compares a nested
`skip` and `take` against slicing directly with runtime bounds. The two
versions have the same 18 instructions on aarch64-linux and the same 78
on x86_64-linux. `same_skip` and `lean_take` exercise the ordinary path
after a filter.

## Where the distinction matters

**One item.** A file reader made from a path belongs to the push of
that path. The handler makes the bindings and the existing resource
planner orders them. This lets a local resource depend on both a value
derived from the item and a program dependency such as `std.Io`.
Opening a resource directly in a mapping handler would leave that handler
responsible for knowing when the last consumer had finished.
[Example and borrowed data](guide.md#using) · [Lifetime tests](spec-segments.md#guarantees)

**One stream.** A route must still test a case that stopped. Otherwise a
later case could take items the stopped case matched. A branch can skip
that case entirely. They share the bookkeeping for the live chains while
keeping the selection rule visible in [`push`](../src/ops/flow.zig).

**One downstream failure.** Both paths of `attempt` send their output
through the same `Seal`. A sink failure makes the seal answer `.done`.
The stage checks that failure before deciding whether to run a fallback.
It takes priority even if the fallback fails after seeing `.done`.
[The nested tests](../tests/nested.zig) cover pushes and final emissions
from both paths.

**Buffered state.** One operation used to appear as two stages to
keep indexed arrays separate from counters. The stage now names its
`Storage`. The pipe supplies a pointer at initialization, so a collection
can use it on the first item and at the end without carrying a pointer
alongside every item. `batch` can also fill its buffer directly. A nested
`pipe` is the only value that needs flattening during composition.
[Storage measurements](spec-collections.md#separate-storage)

## What an extension can keep

Reading text and keeping it are separate decisions. For example, a
collection can order items by a `[]const u8` during a comparison.
`distinct` stores its keys across pushes, so the same slice would be
unsafe there. [The shared value checks](../src/ext/value.zig) describe
how to read bytes and where a type contains a pointer. Each extension
chooses which question to ask. A pattern on a `Line` needs both answers
when it extracts a field that will outlive the line.

The same distinction applies to [stream roles](../src/io.zig). A consumer
needs the stream field. A binding that creates a role has to initialize
every field. Checking those separately lets a program pass a writer with
extra metadata while catching an incomplete role at its constructor.

## How to check the design

`zig build check` checks behavior, diagnostics, examples, formatting,
cross-compilation and optimized code. In particular, `same_using` compares
a per-item value binding with a loop summing squares. `same_reduce_iterator`
compares an iterator passed by value with a loop over the same cursor.
Neither fixture measures file access. The [file test](../tests/fs.zig)
opens real files and checks the bytes read.

[Inspection](../tests/inspection.zig) walks the declared operators before
specialization. `Dispatch` describes its arms or cases. `PerItem` describes
the nested pipe, adding a source and tagging step only for `each`. A graph
can therefore show where each item goes without binding dependencies.
