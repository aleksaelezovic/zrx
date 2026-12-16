//! Ready-made handlers and handler combinators.
//!
//! Each returns a composite handler: a type usable wherever a handler function
//! is. Composites forward the dependencies of the handlers they are built from.
const metadata = @import("inspection/metadata.zig");
const std = @import("std");
const failure = @import("failure.zig");
const di = @import("di.zig");
const sources = @import("sources.zig");
const sequence = @import("ops/transform.zig");

fn Handlers(comptime who: []const u8, comptime handlers: anytype) void {
    @setEvalBranchQuota(di.quota);
    if (!di.isTuple(@TypeOf(handlers))) @compileError(who ++ ": expected a tuple of handlers `.{ a, b }`, got `" ++ @typeName(@TypeOf(handlers)) ++ "`");
    if (handlers.len == 0) @compileError(who ++ ": needs at least one handler");
}

/// Collect each child's dependencies in first-use order. Predicates
/// share their input. After the first step, compose passes one result.
fn needsOf(comptime who: []const u8, comptime children: anytype, comptime first: usize, comptime rest: usize) []const type {
    var needs: []const type = &.{};
    for (children, 0..) |child, i|
        needs = di.merge(needs, di.signature(who, child, if (i == 0) first else rest).needs);
    return needs;
}

fn Fallible(comptime R: type) bool {
    return @typeInfo(R) == .error_union;
}

/// For a combinator that works on one item: `does` says what it does with
/// it, `usage` shows where it belongs.
fn expectOneItem(comptime who: []const u8, comptime does: []const u8, comptime usage: []const u8, comptime arity: usize) void {
    if (arity != 1) @compileError(std.fmt.comptimePrint(
        "{s}: {s} one item, but receives {d} values here; use it where a handler takes a single item, as in {s}",
        .{ who, does, arity, usage },
    ));
}

/// A predicate that is true when `predicate` is false.
pub fn not(comptime predicate: anytype) type {
    return Junction(.not, .{predicate});
}

/// A predicate that holds when every one of `predicates` does; stops at the
/// first that does not. It answers what its last predicate answers: when
/// that one finds a value (an optional), so does `all`, and the predicates
/// before it are what must be true first:
/// `all(.{ http.method(.GET), http.path(item) })`.
pub fn all(comptime predicates: anytype) type {
    return Junction(.all, predicates);
}

/// A predicate that is true when at least one of `predicates` is; stops at the first true.
pub fn any(comptime predicates: anytype) type {
    return Junction(.any, predicates);
}

fn Junction(comptime kind: enum { not, all, any }, comptime predicates: anytype) type {
    const who = @tagName(kind);
    const decisive = kind == .any;
    Handlers(who, predicates);
    return struct {
        pub const zrx_meta = .{ .zrx = .{ .junction = kind, .predicates = predicates } };
        pub const zrx_handler = {};

        pub fn requires(comptime arity: usize) []const type {
            return needsOf(who, predicates, arity, arity);
        }

        pub fn call(env: anytype, args: anytype) Verdict(who, predicates, kind == .all, di.types(@TypeOf(args))) {
            const R = Verdict(who, predicates, kind == .all, di.types(@TypeOf(args)));
            const finds = @typeInfo(di.Payload(R)) == .optional;
            inline for (predicates, 0..) |predicate, i| {
                const result = di.invoke(predicate, env, args);
                // What the last predicate found is the answer, returned as it is.
                if (comptime finds and i + 1 == predicates.len) return result;
                const verdict = if (comptime Fallible(@TypeOf(result))) try result else result;
                if (kind == .not) return !verdict;
                if (verdict == decisive) return if (finds) null else decisive;
            }
            return !decisive;
        }
    };
}

/// One pass over the predicates checks the shape of each answer and
/// combines their errors. Only the last predicate in `all` may find a value.
fn Verdict(comptime who: []const u8, comptime predicates: anytype, comptime last_may_find: bool, comptime Args: []const type) type {
    @setEvalBranchQuota(di.quota);
    var Answer = bool;
    for (predicates, 0..) |predicate, i| {
        const R = di.Result(who, predicate, Args);
        Answer = Then(Answer, R);
        switch (@typeInfo(di.Payload(R))) {
            .bool => continue,
            .optional => {},
            else => @compileError(who ++ ": every predicate must return `bool` or `E!bool`, got `" ++ @typeName(R) ++ "`"),
        }
        if (!last_may_find) sequence.expectHolds(who, R, "return `bool` here; `when`, `require` and the last predicate of `all` take a value");
        if (i + 1 != predicates.len) @compileError(std.fmt.comptimePrint(
            "all: only its last predicate can find a value, but predicate {d} of {d} returns `{s}`; put the predicates that return `bool` before it",
            .{ i + 1, predicates.len, @typeName(R) },
        ));
    }
    return Answer;
}

/// A result after a preceding step that may also fail.
fn Then(comptime Step: type, comptime Result: type) type {
    if (!Fallible(Step)) return Result;
    const E = @typeInfo(Step).error_union.error_set;
    return if (Fallible(Result)) (E || @typeInfo(Result).error_union.error_set)!di.Payload(Result) else E!Result;
}

/// One handler made of several applied left to right: `compose(.{ f, g })`
/// is `g(f(item))`. The first failure stops the sequence.
pub fn compose(comptime handlers: anytype) type {
    Handlers("compose", handlers);
    return struct {
        pub const zrx_meta = .{ .zrx = .{ .steps = handlers } };
        pub const zrx_inspection = blk: {
            for (handlers) |h| if (metadata.annotation(h)) |validator| {
                var steps: @Tuple(di.types(@TypeOf(handlers))) = undefined;
                for (handlers, 0..) |child, i| steps[i] = metadata.lowered(child);
                break :blk metadata.declare(@This(), .{ .validator = validator, .lowered = compose(steps) });
            };
            break :blk metadata.declare(@This(), .{});
        };

        pub const zrx_handler = {};

        pub fn requires(comptime arity: usize) []const type {
            return needsOf("compose", handlers, arity, 1);
        }

        pub fn call(env: anytype, args: anytype) Composed(0, di.types(@TypeOf(args))) {
            return step(0, env, args);
        }

        fn step(comptime i: usize, env: anytype, args: anytype) Composed(i, di.types(@TypeOf(args))) {
            const result = di.invoke(handlers[i], env, args);
            if (i + 1 == handlers.len) return result;
            const value = if (comptime Fallible(@TypeOf(result))) try result else result;
            return step(i + 1, env, .{value});
        }

        /// The result of applying `handlers[i..]` to `Args`.
        fn Composed(comptime i: usize, comptime Args: []const type) type {
            @setEvalBranchQuota(di.quota);
            const R = di.Result("compose", handlers[i], Args);
            if (i + 1 == handlers.len) return R;
            return Then(R, Composed(i + 1, &.{di.Payload(R)}));
        }
    };
}

/// `handler`, with a failure turned into a value: when `handler` returns an
/// error, the result is `fallback(deps..., err, item)` instead. Where `recover`
/// skips an item that failed, this keeps it, as whatever the fallback makes.
/// Like `recover`, it never handles `error.Canceled`: that one is returned.
pub fn orElse(comptime handler: anytype, comptime fallback: anytype) type {
    return struct {
        pub const zrx_handler = {};

        pub fn requires(comptime arity: usize) []const type {
            return needsOf("orElse", .{ handler, fallback }, arity, arity + 1);
        }

        pub fn call(env: anytype, args: anytype) Fallback(di.types(@TypeOf(args))).Return {
            const F = Fallback(di.types(@TypeOf(args)));
            return di.invoke(handler, env, args) catch |err| switch (failure.take(F.Given, .passes, err)) {
                .taken => |e| di.invoke(fallback, env, .{e} ++ args),
                .left => |e| if (comptime @TypeOf(e) == error{}) unreachable else return e,
            };
        }

        /// A generic fallback receives the handler's error set. A typed
        /// one must cover everything except cancellation, which passes.
        fn Fallback(comptime Args: []const type) type {
            @setEvalBranchQuota(di.quota);
            const R = di.Result("orElse", handler, Args);
            if (!Fallible(R)) @compileError("orElse: the handler returns `" ++ @typeName(R) ++ "`, which cannot fail; there is nothing to fall back from");
            const Errors = @typeInfo(R).error_union.error_set;
            const E = di.signature("orElse", fallback, Args.len + 1).data[0] orelse Errors;
            const Left = if (@typeInfo(E) == .error_set) failure.Left(E, .passes, Errors) else anyerror;
            if (!di.accepts(error{Canceled}, Left)) @compileError(
                "orElse: the fallback takes `" ++ @typeName(E) ++ "` but the handler can fail with `" ++ @typeName(Errors) ++ "`",
            );
            const F = di.Result("orElse", fallback, &[_]type{E} ++ Args);
            if (di.Payload(F) != di.Payload(R)) @compileError(
                "orElse: the fallback must return `" ++ @typeName(di.Payload(R)) ++ "` like the handler, got `" ++ @typeName(F) ++ "`",
            );
            return struct {
                const Given = E;
                const Return = if (Left == error{}) F else Then(Left!void, F);
            };
        }
    };
}

/// The item when `predicate` is true for it, the error `err` when it is not:
/// `map(require(isPlausible, error.InvalidReading))`. Where `filter` drops
/// such an item without a word, this fails it, for `orElse` or `recover` to
/// handle or for the run to end with. The reverse of `orElse`.
///
/// With a predicate that finds a value (an optional), the result is what it
/// found, as `predicate(item) orelse return err` is.
pub fn require(comptime predicate: anytype, comptime err: anytype) type {
    if (@typeInfo(@TypeOf(err)) != .error_set) @compileError(
        "require: the second argument must be an error such as `error.Invalid`, got `" ++ @typeName(@TypeOf(err)) ++ "`",
    );
    // Checks the predicate's shape where the combinator is written, not where it is used.
    const needs = di.signature("require", predicate, 1).needs;
    return struct {
        pub const zrx_meta = .{ .zrx = .{ .predicate = predicate, .failure = err } };
        pub const zrx_handler = {};

        pub fn requires(comptime arity: usize) []const type {
            expectOneItem("require", "checks", "map(require(predicate, error.Invalid))", arity);
            return needs;
        }

        pub fn call(env: anytype, args: anytype) Required(di.types(@TypeOf(args))) {
            const result = di.invoke(predicate, env, args);
            const holds = if (comptime Fallible(@TypeOf(result))) try result else result;
            if (comptime @typeInfo(@TypeOf(holds)) == .optional) return holds orelse return err;
            // Two returns, not one that selects: selecting between the item
            // and a constant error leaves the result in a stack slot.
            if (!holds) return err;
            return args[0];
        }

        /// `error{Named}!Item`, or `error{Named}!T` for a predicate that finds
        /// a `T`, with the predicate's own errors when it can fail.
        fn Required(comptime Args: []const type) type {
            @setEvalBranchQuota(di.quota);
            const R = di.Result("require", predicate, Args);
            const Kept = sequence.Finds("require", R) orelse Args[0];
            return Then(R, @TypeOf(err)!Kept);
        }
    };
}

/// Folds an array, slice, batch or iterator item into one value:
/// `map(reduce(Window{}, Window.add))`. The result is `seed` for an empty
/// item. Where `fold` reduces a stream, this reduces one item.
pub fn reduce(comptime seed: anytype, comptime reducer: anytype) type {
    const Seed = sequence.Initial(sequence.State("reduce", reducer, @TypeOf(seed)) orelse seed);
    return struct {
        pub const zrx_handler = {};

        pub fn requires(comptime arity: usize) []const type {
            expectOneItem("reduce", "folds the elements of", "map(reduce(seed, f))", arity);
            return di.signature("reduce", reducer, 2).needs;
        }

        pub fn call(env: anytype, args: anytype) Reduction(@TypeOf(env), @TypeOf(args[0])).Return {
            const In = @TypeOf(args[0]);
            const Fold = Reduction(@TypeOf(env), In);
            const step = Fold.Step.init(env);
            var state: di.Payload(Fold.Return) = seed;
            if (comptime sequence.Element(In) != null) {
                for (if (comptime sequence.isBatch(In)) args[0].slice() else args[0]) |element| {
                    const next = step.call(.{ state, element });
                    state = if (comptime Fallible(@TypeOf(next))) try next else next;
                }
            } else {
                var cursor = args[0];
                while (true) {
                    const read = cursor.next();
                    const element = (if (comptime Fallible(@TypeOf(read))) try read else read) orelse break;
                    const next = step.call(.{ state, element });
                    state = if (comptime Fallible(@TypeOf(next))) try next else next;
                }
            }
            return state;
        }

        fn Reduction(comptime Env: type, comptime In: type) type {
            @setEvalBranchQuota(di.quota);
            const Next = if (sequence.Element(In)) |T| ?T else sources.IteratorNext("reduce", In) orelse
                @compileError("reduce: expected an array, slice, batch or iterator value with `next(*T)`, got `" ++ @typeName(In) ++ "`");
            const Element = @typeInfo(di.Payload(Next)).optional.child;
            return struct {
                const Step = Seed.Bind("reduce", reducer, Env, Element);
                const Return = Then(Next, Step.Return);
            };
        }
    };
}

/// Projects a struct item to one of its fields: `map(field(.price))`.
pub fn field(comptime name: @EnumLiteral()) type {
    return struct {
        pub const zrx_meta = .{ .zrx = .{ .field = name } };

        pub const zrx_handler = {};

        pub fn call(_: anytype, args: anytype) @TypeOf(@field(args[0], @tagName(name))) {
            return @field(args[0], @tagName(name));
        }
    };
}

/// Ignores the item and returns `value`.
pub fn constant(comptime value: anytype) type {
    return struct {
        pub const zrx_handler = {};

        pub fn call(_: anytype, _: anytype) @TypeOf(value) {
            return value;
        }
    };
}

/// `item == value`
pub fn eq(comptime value: anytype) type {
    return Comparison(.eq, value);
}

/// `item != value`
pub fn ne(comptime value: anytype) type {
    return Comparison(.neq, value);
}

/// `item < value`
pub fn lt(comptime value: anytype) type {
    return Comparison(.lt, value);
}

/// `item <= value`
pub fn le(comptime value: anytype) type {
    return Comparison(.lte, value);
}

/// `item > value`
pub fn gt(comptime value: anytype) type {
    return Comparison(.gt, value);
}

/// `item >= value`
pub fn ge(comptime value: anytype) type {
    return Comparison(.gte, value);
}

fn Comparison(comptime op: std.math.CompareOperator, comptime value: anytype) type {
    return struct {
        pub const zrx_meta = .{ .zrx = .{ .comparison = op, .operand = value } };

        pub const zrx_handler = {};

        pub fn call(_: anytype, args: anytype) bool {
            const item = args[0];
            return switch (op) {
                .eq => item == value,
                .neq => item != value,
                .lt => item < value,
                .lte => item <= value,
                .gt => item > value,
                .gte => item >= value,
            };
        }
    };
}
