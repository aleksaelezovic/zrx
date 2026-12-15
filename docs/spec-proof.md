# Compile-time proofs

The [guide](guide.md#compile-time-proofs) shows how to use the checker.
This record describes the design behind `zrx.ext.proof` and its tests.

## What a claim means

`proof.assert(predicate)` asks whether every value arriving at that position
satisfies the predicate. `proof.fits(transform)` asks whether the plain
integer operation fits its result type for every input at that step of
a map. The two claims are independent. Proving a downstream bound says
nothing about an earlier arithmetic failure. A missing output does not
prove that a particular item reached its sink.

The first prototype selected a target by operator type. Two identical
sinks then shared a claim. Inline positions distinguish repeated operators,
arms and steps in `compose`. A checked transform keeps its error union.
Use it directly for runtime overflow handling. A guard such as `filter`
or `map(require(...))` can supply evidence because its passing values
satisfy the predicate. An assertion supplies no evidence of its own.

Fuzzing and exhaustive iteration exercise independent runtime properties.
They do not authorize a proof rule. Finite integer domains let the checker
start with the exact machine limits without enumerating the domain or
assuming a bound on the number of input events.

## Two views of the same program

1. `zrx.inspect(app)` reads the declarations of one program.
   `proof.report(app)` uses this view, also descending through zrx systems.
   This works before dependencies exist and never requests a stage. A
   typed accumulator can publish its state type here. A custom operator
   can choose its output based on its environment, so a declaration-only
   report may lack that type.
2. `proof.reportWith(app, deps)` and the validation performed by `run`
   use the same binding plan and pipeline specialization. Neither validation
   nor reporting acquires resources. Each graph operator receives the input
   type of its occurrence from the specialized pipe. A nested program path
   identifies each zrx member of a system. A caller's own runnable does
   not expose a zrx pipe and is outside this inspection.

An opaque operator discards prior facts. With a known output type the
analysis starts again from that domain. For instance, after an opaque
`u32` output, `filter(ge(10))` establishes `10..4294967295` and
`map(proof.fits(sub(10)))` can compile. Guessing that the operator kept
the input type could incorrectly approve a narrowing conversion. Treating
the comparison as an untyped bound would still leave the result width of
the subtraction unresolved. The environment-dependent `Resize` test in
[tests/proof.zig](../tests/proof.zig) exercises both widths.

### Enforcement

Constructing a program must leave it available to tools. Compiling
`program.run` or `system.run` checks explicit claims before resource
acquisition. A resource can return an error without entering its
continuation. A check solely inside `runBound` could therefore escape
compilation. [The failing-resource fixture](../tests/compile_fail/proof_resource.zig)
places a weak filter in a system behind such a resource.

The public boundary requests validation through the same specialization
walk as [layout](spec-perf.md#specialization). Each pipe discovers its
optional validator from trusted declarations. Unannotated programs skip
graph storage and interval analysis. Each annotated program has one
validator type. Conflicting types are rejected. No proof token or runtime
dependency is needed. The validator collects every unmet explicit claim
across the system before reporting the compile error.

`resources.Resolved` supplies the same environment and rescue selection
used for layout. A program's `execution` function selects its chain,
including the demand tracking environment used by cooperating sources.
The existing `StageTypes` supply the input at each occurrence. No graph,
program path or interval lives in a running stage.

### Registering a sub-pipe

An owner registers `paths` in its private inspection record. Discovery
reads the child pipe types from `subpipes.get` only for registered owners.
Typed inspection matches those graph paths with the specialized stage's
`chains` in order. A different pipe type or an unconsumed chain fails the
build. Reading the declaration graph still works without bindings. The
coverage test counts required findings in both views for branch, route,
using, each, concurrent, attempt, recover and HTTP serve.

A custom operator can delegate to a public `Stage` without exposing its
children in the graph. The shared `metadata.Standalone` entry rejects
claims hidden this way. Only registered operators may use the internal
implementation during planning. The [hidden pipe](../tests/compile_fail/proof_hidden_pipe.zig)
and [hidden map](../tests/compile_fail/proof_hidden_map.zig) fixtures pin
that distinction. Requiring one unchecked entry for both contexts would
allow a hidden assertion to become a runtime identity without evidence.

The flow counters in `perf.measured` pass each item through unchanged.
Their type query for slice narrowing uses the registered stage entry.
The operator they precede still appears in the measured graph and its
claims are checked there. The [measured failure fixture](../tests/compile_fail/proof_measured.zig)
checks that inserting counters preserves enforcement.

## Trusted evidence and diagnostics

An emission rule must hold during both `push` and `finish`. The private
record is tied to the operator's type. A published handler can describe
a comparison even when the operator emits zero at finish. Public readers
see the ordinary handler of a map, including the lowered steps of a
composition. Inspection keeps the original annotated handler for locating
`fits`. The arithmetic and predicate rules also verify the identity of
the library declaration. Names and copied public facts convey no trust.

The analysis tracks closed intervals and direct record field projections.
At a route it applies the earlier misses and the selected guard, then
takes the hull of emitting paths. Each endpoint carries its own evidence.
An inherited bound can travel through an arm without moving its originating
node into that arm. Grouped element facts are available after flattening.
Bounds cover values alone, independent of completion, ordering and count.

A known interval that is too wide yields `.unproven`. Missing evidence
yields `.unknown`. Both fail explicit claims. A conservative interval may
contain unreachable values. A diagnostic about possible overflow reports
the input and computed result range, or the intermediate that did not fit.
The checker intentionally leaves ordinary floating-point arithmetic outside
the integer advisories.

## Verification

[Proof tests](../tests/proof.zig) compare arithmetic against wider
computations for every input of several small signed intervals. They also
exercise final emissions, actual weak-arm output, field guards, typed
bindings, per-item environments, system paths and the public graph label.
[Compile-error fixtures](../tests/compile_fail.zig) check diagnostics.
The [behavior suite](../tests/zero_overhead/behavior.zig) checks outputs
separately from the [instruction comparison](../tests/zero_overhead/cases.zig).

With Zig 0.17.0 the `same_proof` fixture matched the handwritten instruction
multiset on both tested targets (17 and 69 instructions). This result
applies to the fixture.
