# One pipe

A pipe should be usable on its own, inside another pipe, or as one path of a
branch. Moving a path onto a task should change where it runs and nothing
else. So the unit of composition and the thing that runs are the same: a pipe.

This is the second version of the design.
[What changed](#what-changed-from-the-first-version) lists every difference
from the first and what it rests on. All of it is a proposal until the owner
decides.

## One example

```zig
const first = z.pipe(.{ z.take(2), z.fold(@as(u32, 0), add) });
const rest = z.queue(2, .{ z.skip(2), z.fold(@as(u32, 0), add) });

const total = z.pipe(.{
    z.branch(.{ first, rest }),
    z.fold(seed, add),
    z.forEach(store),
});
try total.run(z.fromSlice(items), .{ io, &result });
```

Given `1, 2, 3, 4`, the first path emits `3` and the queued path emits `7`.
The fold after the branch receives both and stores `seed + 10` once.
Replacing `z.queue(2, ...)` with `z.pipe(...)` takes the buffer and the task
away and leaves everything else: the same values are emitted, in an order
that is then fixed.

## What a pipe is

| When | What exists | Why |
| --- | --- | --- |
| Written | A value of the type `Pipe(Settings, describe, options)`, which holds its settings | A count or a seed is a value like any other and can come from a file. |
| Its input type is known | Its `Meta`: `name`, `Output`, `State`, `spawns` | Whoever composes pipes reads each of them the same way. |
| Each run | One `State` for each place the pipe is written, with its dependencies bound by type | A pipe that is used twice, or run twice, shares no counter. |

- **Every operator returns a `Pipe`.** `map(f)`, `take(n)`, `branch(paths)`,
  `queue(n, ops)` and `pipe(ops)` differ in their settings and in what
  `describe` answers. The values have different Zig types because their
  settings do, and one function, `Pipe`, makes all of them. A pipe is told
  by a mark of a type private to [src/pipe.zig](src/pipe.zig), so it is
  exactly what `Pipe` made.
- **`pipe`, `queue` and `concurrent` are the three ways to compose in
  order**: where it is pushed to, behind a buffer on one task, and behind a
  buffer on several. A tuple may stand wherever a pipe may.
- **`run` is a method of `Pipe`.** It takes the source and the dependencies.
  The source says what the input is, and the state lives for the call, so
  there is no program to construct. That the pipe ends in a sink is checked
  where `run` is written.
- **`Meta` is all that composition knows of a pipe.** The names of the
  operators appear in no code that runs: a chain, a split and a worker ask
  for `Output` and `spawns` and call the state.

## The three contracts

| What | It declares | Written against it |
| --- | --- | --- |
| A state | `init(self, settings, env)`, optional. `push(self, item, down) !Flow`. `finish(self, down) !void`, optional | Every operator, and one of a caller's own |
| A source | `Item` and `run(self, env, out) !void` | `fromSlice`, `fromProducer`, `merge`, and one of a caller's own |
| A task | `run(self, scope) !void` and `abort(self)`, optional | The feed of a run, a worker, a merged source |

A state that starts tasks also has `Tasks(Down)` and `tasks(self, down,
demand)`. `queue` and `concurrent` are the ones that do, and a chain or a
split passes on what its children have. That part, with the join, the demand
and the scope, is not public: an operator of a caller's own runs where it is
pushed to. [tests/extending.zig](tests/extending.zig) writes two operators
and a source against the public module alone.

## Push, done and finish

- **Push** delivers one item. The state pushes any number of items on:
  `filter` none or one, `flatten` many.
- **Done** is the answer `.done`: send no more. It is a value and never an
  error. It stays true where it began. It is a hint: a fold that owes its
  result still pushes it, to a receiver that refuses it.
- **Finish** means the input has ended. A state that declares `finish`
  pushes what it still owes and then passes the end on with
  `down.finish()`, or hands that to a task of its own, as `queue` does.

One rule says when: **whoever feeds a pipe finishes it once, when it answers
`.done` or when its input ends.** There are three feeders. A run feeds the
pipe it was called on. A worker feeds the pipe behind its buffer. A split
feeds each of its paths. `.done` travels up a chain until it reaches one of
them.

So `take(2), fold` as a path of a branch emits its sum when it has taken two
items, whether the path is inline or queued, and not when the last of the
other paths ends. The first version finished an inline path only at the end
of all input and a queued one when it was done, and the two disagreed about
what arrives before a `take` after the branch.

**An input that several producers share is finished by the last of them.**
That holds for paths on one task as for workers: the join counts the
producers that have not finished ([src/join.zig](src/join.zig)).

## Tasks

- **`queue` and `concurrent`** ([src/work.zig](src/work.zig)) own a bounded
  buffer, and a full buffer makes the producer wait. Each worker has state
  of its own, so a fold inside `concurrent` gives one result for each
  worker. A fold after it gives one for all. The end travels with the
  items: `finish` closes the buffer and the workers pass the end on when
  they have taken what is in it.
- **A join** serializes producers that are on tasks of their own. It
  forwards what arrives when it arrives and pairs nothing by input item.
- **Demand** ([src/scope.zig](src/scope.zig)) is how "nobody wants more"
  reaches a source across a buffer. Pipes in series share one. A split
  gives each path its own and is done when all of them are. When the root
  is withdrawn, the next push of the source is answered `.done`, and a
  source that waits for something else is woken through `Stop`, which every
  source can ask for by type.
- **One scope** starts every task of a run and waits for them in one place.
  The first failure is the run's. The task that fails withdraws the demand
  at once. Then every task is aborted (its buffer or gate closes, so nobody
  waits on it whatever became of its request to cancel), asked to cancel
  and joined.
- **A run without a task needs no `std.Io`** and compiles for targets
  without an operating system.

## What is checked

| Claim | Check | State |
| --- | --- | --- |
| What each operator does inline | [tests/pipes.zig](tests/pipes.zig), 26 tests | pass |
| Every shape of pipe with tasks, with its input running out, what follows being done, and a failure inside it, after it and before it | [tests/flow.zig](tests/flow.zig), 16 shapes in 24 tests | pass |
| An operator and a source of a caller's own | [tests/extending.zig](tests/extending.zig), 5 tests | pass |
| Misuse is a compile error that says what to write | [tests/compile_fail.zig](tests/compile_fail.zig), 24 cases | pass |
| A pipe is the loop one would write by hand | [tests/zero_overhead/cases.zig](tests/zero_overhead/cases.zig), 11 fixtures on aarch64 and x86-64 | 8 `same`, 3 `lean` |
| An `Io` that cannot start a task fails the run, and a cancelled run returns `error.Canceled` with its tasks joined | `tests/flow.zig` | pass |
| An inline pipe compiles without an operating system | `zig build cross`, 2 targets | pass |

`zig build test` runs all but the last, and `zig build check` adds it and
formatting. The first version had no test in the branch.

- **Zero overhead.** `same` means the same instructions as the loop by
  hand, compared as [tools/same_code.zig](tools/same_code.zig) says. `lean`
  means another loop shape with no call and no extra memory traffic: `take`
  and `skip` with `takeWhile` have as many instructions as the loop, and a
  branch of two folds has one more on aarch64 and three more on x86-64.
  The first version gives the same eleven results on these fixtures, so
  nothing below costs code. Buffers and tasks cost what they are.
- **Write a stage in statements.** `if (ok) return down.push(item); return
  .more;` compiles to the loop. `return if (ok) down.push(item) else
  .more;` kept the answer in memory, and the branch fixture grew from 20
  instructions to 57 on aarch64. A handler is no different: one written
  `return if (bad) error.TooLarge else value;` made its fixture 31
  instructions against 18.
- **Repeats.** The final `flow` suite ran 300 times in Debug and
  600 times in ReleaseFast, six runs abreast, under a watchdog
  that counts a run of more than a minute as a failure. A hang is a
  failure: every test here that guards against waiting forever fails that
  way, and `zig build test` has no watchdog of its own, so such a
  regression shows as a build that does not end.
- **Mutants.** 35 safeguards were removed one at a time: the early finish
  of a path, each line of the join, of a worker and of the scope that
  closes, counts or withdraws, the stop of a merge. A test fails for each
  of the 35. Six had no test that held them at first, and each has one
  now. A mutant that did not compile was counted as such and written
  again.
- **What removing safeguards cannot find** is one that was never there.
  A review found it: a case of a `route` that is done emits its last
  value at once, and when that was all the pipe after the route wanted,
  the route still answered `.more`. A source with nothing more to push
  was then never told. The split now looks at its join again after it
  has finished a path, and that look is the 35th mutant.

## Not promised

- The order in which tasks emit.
- That no handler runs for a value nobody takes. A fold pushes its result
  to a receiver that is done.
- Which failure is the run's when two tasks fail.
- That a source which waits without asking for `Stop` is interrupted when
  the pipe is done. It is asked to cancel only when the run fails.
- Anything about items left in a buffer when its consumer is done or the
  run fails. They are dropped.
- That a request to cancel arrives as `error.Canceled`. `std` can report it
  as another failure and use the request up. An aborted task is not waited
  on either way, and `tests/flow.zig` holds that.

## What changed from the first version

| Change | Why | Held by |
| --- | --- | --- |
| The value an operator returns is a `Pipe`. What it is once its input is known is its `Meta`. Before, the value was a `Define` and the description was called `Pipe` | "Every operator is a pipe" was true of a type nobody held. `Pipe` and `Meta` are public, so a caller's operator uses what the built-in ones use. The `Stage` form, the second way in, is gone | `tests/extending.zig` |
| A state has `push` and nothing else for input. `Step` is gone | Two ways to write a stage, told apart by which declaration a type has. No difference in code: both versions pass the same fixtures | fixtures, `tests/pipes.zig` |
| A path that answers `.done` is finished then | Inline and queued paths emitted different values ahead of a `take`: `2, 4, 6` against `2, 4, 3`. One rule now covers the run, the worker and the split | "a path that is done is finished then", "a path emits the same on a task as inline" |
| The join counts producers on one task too | Follows from the row above: an input is finished by its last producer in both cases, with no special case for inline paths | "what follows a branch is finished once" |
| A failure withdraws the demand, by the task that fails | A source that never waits kept running after a worker failed. With `route`, where the failing item goes to a queue and the rest stays inline, the run did not return. The first version fails this test | "a failure inside stops a source that never ends and never waits" |
| `merge` tells its sources through `Stop` and never cancels one because the pipe is done | Two ways to say "no more" to a source, and the cancelling one dropped any failure that came after. A sibling of a failed source is still asked to cancel, and its gate closes | "a source that waits is told when the pipe is done with another source", "a failure of one source stops another" |
| Every source is given `Stop`. The `stoppable` declaration is gone | A source had to say in advance whether it would ask. Unused, the signal costs nothing: the fixtures are unchanged | fixtures |
| `threaded` is `spawns` | An `Io` decides whether a task is a thread | |
| Tests, compile-error cases, fixtures and the comparison tool are in the branch | The first version claimed seven matching examples that were not in it | `zig build test` |

## Open

- **`Step`.** It kept `down` out of a stage's hands. If that matters more
  than one way to write a stage, it returns as the only way and `flatten`
  needs another.
- **A source that waits and does not ask for `Stop`** keeps a finished run
  from returning. Cancelling it would be simple here, since a source has
  nothing to finish, and is what the first version did for `merge` alone.
  It should be one answer for one source and for several.
- **`queue` and `concurrent` take their counts at compile time**, because
  the buffer is part of the state. A count from a file needs an allocator
  or a slice of the caller's.
- **What a run fails with is an error it returns.** The rescue, the error
  paths and `provide` of the main branch are not here.
