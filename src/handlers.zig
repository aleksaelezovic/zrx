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

// A group and its consumer form one handler. Ordinary composition, including
// inspection and validation of its steps, still passes exactly one result.
fn grouped(comptime handlers: anytype, comptime i: usize, comptime steps: anytype) type {
    if (i == handlers.len) return compose(steps);
    const h = handlers[i];
    if (!di.isTuple(@TypeOf(h))) return grouped(handlers, i + 1, steps ++ .{h});
    if (i + 1 == handlers.len or di.isTuple(@TypeOf(handlers[i + 1])))
        @compileError("compose: a group needs a handler immediately after it, as in `compose(.{ .{ f, g }, h })`");
    return grouped(handlers, i + 2, steps ++ .{Group(h, handlers[i + 1])});
}

/// One handler made of several applied left to right: `compose(.{ f, g })`
/// is `g(f(item))`. A group supplies separate arguments to its next
/// handler: `compose(.{ .{ f, g }, h })` is `h(f(a), g(b))`.
/// The first failure stops the sequence.
pub fn compose(comptime handlers: anytype) type {
    @setEvalBranchQuota(di.quota);
    Handlers("compose", handlers);
    for (handlers) |h| if (di.isTuple(@TypeOf(h))) return grouped(handlers, 0, .{});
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

        pub fn State(comptime Item: type) type {
            return reducerState(handlers[0], Item);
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

const unknown_state = "compose: the reducer does not declare its state type; write `@as(T, seed)`";

// Only the first step receives the accumulator. The reduction checks the
// seed and checks that the last step gives back the same state type.
fn reducerState(comptime h: anytype, comptime Item: type) type {
    if (di.signature("compose", h, 2).data[0]) |T| return T;
    if (@TypeOf(h) == type and @hasDecl(h, "State")) return h.State(Item);
    @compileError(unknown_state);
}

/// Supply the dependency of the corresponding parameter's type in a
/// compose group. Like constant(value), this consumes no input.
pub const inject = struct {
    pub const zrx_handler = {};

    pub fn requires(comptime _: usize) []const type {
        @compileError("inject: use it in a compose group before a typed handler, as in `compose(.{ .{ constant(a), inject, f }, g })`");
    }

    pub fn call(_: anytype, _: anytype) void {
        _ = requires(0);
    }
};

const Constant = struct {};

fn fixed(comptime h: anytype) bool {
    return @TypeOf(h) == type and @typeInfo(h) == .@"struct" and
        @hasDecl(h, "zrx_constant") and @TypeOf(h.zrx_constant) == Constant;
}

fn consumes(comptime h: anytype) bool {
    return !fixed(h) and !(@TypeOf(h) == type and h == inject);
}

// An annotation must remain visible to the validator as a map step.
fn checkMember(comptime h: anytype) void {
    if (metadata.annotation(h) != null)
        @compileError("compose: a group cannot validate a map annotation; put it in a separate step before or after the group and its handler");
}

// Resolve a slot once, before collecting requirements. Nested groups
// transform one tuple component and keep its result together as a tuple.
fn slot(comptime h: anytype, comptime Want: ?type) if (di.isTuple(@TypeOf(h))) type else @TypeOf(h) {
    checkMember(h);
    if (di.isTuple(@TypeOf(h))) {
        var params: [h.len]?type = @splat(null);
        if (Want) |T| {
            if (!di.isTuple(T) or di.types(T).len != h.len)
                @compileError("compose: a nested group supplies one tuple; use one slot per field of the tuple parameter");
            for (&params, di.types(T)) |*p, Field| p.* = Field;
        }
        const targets = params;
        return Projection(h, &targets, .arguments);
    }
    if (@TypeOf(h) == type and h == inject) {
        const T = Want orelse @compileError("compose: `inject` needs a declared parameter type; use a typed function after the group");
        return struct {
            pub const zrx_handler = {};
            pub fn requires(comptime _: usize) []const type {
                return &.{T};
            }
            pub fn call(env: anytype, _: anytype) T {
                return di.get(env, T);
            }
        };
    }
    if (fixed(h)) switch (@typeInfo(@TypeOf(h.literal))) {
        .comptime_int, .comptime_float, .enum_literal, .null => {
            const T = Want orelse @compileError("compose: this constant needs a type; write `constant(@as(T, value))`");
            return constant(@as(T, h.literal));
        },
        else => {},
    };
    return h;
}

fn Projection(comptime slots: anytype, comptime targets: []const ?type, comptime kind: enum { arguments, fields }) type {
    @setEvalBranchQuota(di.quota);
    if (slots.len < 2) @compileError("compose: a group needs at least two slots; write a single handler directly");
    // Type checking and execution use the same input index for each slot.
    // A group takes successive inputs. All field paths start at the same item.
    const layout = if (kind == .fields) .{
        .index = @as([slots.len]?usize, @splat(0)),
        .count = 1,
    } else blk: {
        var index: [slots.len]?usize = @splat(null);
        var n: usize = 0;
        for (slots, 0..) |h, i| if (consumes(h)) {
            index[i] = n;
            n += 1;
        };
        break :blk .{ .index = index, .count = n };
    };
    return struct {
        pub const zrx_handler = {};
        const inputs = layout.count;
        const state_slot = std.mem.indexOfScalar(?usize, &layout.index, 0);

        pub fn requires(comptime arity: usize) []const type {
            if (kind == .fields) expectOneItem("fields", "projects", "map(fields(.{ .id, .name }))", arity);
            if (arity != inputs and !(arity == 1 and inputs > 1)) mismatch();
            var needs: []const type = &.{};
            for (slots, targets, layout.index) |h, T, index| {
                const sig = di.signature("compose", slot(h, T), @intFromBool(index != null));
                needs = di.merge(needs, sig.needs);
            }
            return needs;
        }

        fn mismatch() noreturn {
            @compileError(std.fmt.comptimePrint(
                "compose: this group consumes {d} input{s}; supply one handler per input or tuple field (`constant` and `inject` consume none)",
                .{ inputs, if (inputs == 1) "" else "s" },
            ));
        }

        fn Output(comptime Args: type) type {
            @setEvalBranchQuota(di.quota);
            const In = if (di.types(Args).len == inputs) Args else di.types(Args)[0];
            if (!di.isTuple(In) or di.types(In).len != inputs) mismatch();
            var types: [slots.len]type = undefined;
            var result: type = void;
            for (slots, targets, layout.index, &types) |h, T, index, *out| {
                const R = di.Result("compose", slot(h, T), if (index) |j| &.{di.types(In)[j]} else &.{});
                out.* = di.Payload(R);
                result = Then(result, R);
            }
            return Then(result, @Tuple(&types));
        }

        pub fn call(env: anytype, args: anytype) Output(@TypeOf(args)) {
            const in = if (args.len == inputs) args else args[0];
            var out: di.Payload(Output(@TypeOf(args))) = undefined;
            inline for (slots, targets, layout.index, 0..) |h, T, index, i| {
                const result = di.invoke(slot(h, T), env, if (index) |j| .{in[j]} else .{});
                out[i] = if (comptime Fallible(@TypeOf(result))) try result else result;
            }
            return out;
        }
    };
}

// Preserve each slot's position without putting a type in a runtime tuple.
// Only a plain function can declare a parameter of type `type`.
fn runtimeSlots(comptime slots: anytype, comptime targets: []const ?type) @Tuple(di.types(@TypeOf(slots))) {
    @setEvalBranchQuota(di.quota);
    var result: @Tuple(di.types(@TypeOf(slots))) = undefined;
    inline for (slots, targets, 0..) |h, T, i| {
        if (T == type) {
            if (comptime !fixed(h) or @TypeOf(h.literal) != type)
                @compileError("compose: a type parameter needs a compile-time type; supply it with `constant(T)`");
            result[i] = constant({});
        } else result[i] = h;
    }
    return result;
}

// An ordinary tuple of argument types only says `type` for both u8 and
// u32. A tuple literal keeps the actual type as a comptime field. Build
// the same argument tuple for the result query and the call.
fn Specialized(comptime slots: anytype, comptime next: anytype, comptime sig: di.Signature) type {
    return struct {
        pub const zrx_handler = {};

        pub fn requires(comptime _: usize) []const type {
            return sig.needs;
        }

        fn Args(comptime In: type) type {
            @setEvalBranchQuota(di.quota);
            var A = @Tuple(sig.parameters);
            for (slots, sig.data, di.types(In), 0..) |h, T, V, i| {
                if (T == type) {
                    A = @TypeOf(@as(A, undefined) ++ .{h.literal});
                } else {
                    if (T) |Want| if (!di.accepts(Want, V)) @compileError(std.fmt.comptimePrint(
                        "compose: argument {d} takes `{s}` but receives `{s}`; supply a value of the declared type",
                        .{ sig.parameters.len + i + 1, @typeName(Want), @typeName(V) },
                    ));
                    A = @TypeOf(@as(A, undefined) ++ @as(@Tuple(&.{V}), undefined));
                }
            }
            return A;
        }

        fn Return(comptime In: type) type {
            return @TypeOf(@call(.auto, next, @as(Args(In), undefined)));
        }

        pub fn call(env: anytype, args: anytype) Return(@TypeOf(args)) {
            var full: Args(@TypeOf(args)) = undefined;
            inline for (sig.parameters, 0..) |D, i| full[i] = di.get(env, D);
            inline for (sig.data, 0..) |T, i| {
                if (T != type) full[sig.parameters.len + i] = args[i];
            }
            return @call(.auto, next, full);
        }
    };
}

fn Group(comptime slots: anytype, comptime next: anytype) type {
    checkMember(next);
    const sig = di.signature("compose", next, slots.len);
    if (std.mem.indexOfScalar(type, sig.parameters, type) != null)
        @compileError("compose: a type parameter cannot come from the run; include `constant(T)` in the group");
    const types = std.mem.indexOfScalar(?type, sig.data, type) != null;
    const Project = Projection(if (types) runtimeSlots(slots, sig.data) else slots, sig.data, .arguments);
    const Target = if (types) Specialized(slots, next, sig) else next;
    return struct {
        pub const zrx_handler = {};

        pub fn requires(comptime arity: usize) []const type {
            return di.merge(Project.requires(arity), sig.needs);
        }

        pub fn State(comptime Item: type) type {
            _ = requires(2);
            // Constants and injected arguments can precede the state.
            const i = Project.state_slot.?;
            const state = slot(slots[i], sig.data[i]);
            if (di.signature("compose", state, 1).data[0]) |T| return T;
            const A = sig.data[i] orelse blk: {
                if (slots.len != 2) @compileError(unknown_state);
                const P = di.Payload(di.Result("compose", slot(slots[1], sig.data[1]), &.{Item}));
                break :blk reducerState(next, P);
            };
            if (di.Payload(di.Result("compose", state, &.{A})) != A)
                @compileError("compose: the state projection changes its type; write `@as(T, seed)`");
            return A;
        }

        fn Result(comptime Args: type) type {
            const R = Project.Output(Args);
            return Then(R, di.Result("compose", Target, di.types(di.Payload(R))));
        }

        pub fn call(env: anytype, args: anytype) Result(@TypeOf(args)) {
            const result = Project.call(env, args);
            const values = if (comptime Fallible(@TypeOf(result))) try result else result;
            return di.invoke(Target, env, values);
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

/// One field, or a path through a record. A path lowers to the same steps
/// as writing the individual field projections in a composition.
pub fn field(comptime path: anytype) type {
    @setEvalBranchQuota(di.quota);
    if (@TypeOf(path) == @EnumLiteral()) return struct {
        pub const zrx_meta = .{ .zrx = .{ .field = path } };
        pub const zrx_handler = {};

        pub fn call(_: anytype, args: anytype) @TypeOf(@field(args[0], @tagName(path))) {
            return @field(args[0], @tagName(path));
        }
    };
    if (!di.isTuple(@TypeOf(path)) or path.len < 2)
        @compileError("field: expected a field name or a path of at least two names; write `field(.age)` or `field(.{ .person, .age })`");
    var steps: @Tuple(&@as([path.len]type, @splat(type))) = undefined;
    for (path, 0..) |name, i| {
        if (@TypeOf(name) != @EnumLiteral())
            @compileError("field: every path component must be a field name; write `field(.{ .person, .age })`");
        steps[i] = field(name);
    }
    return compose(steps);
}

/// Project several fields of the same item to one tuple, in the given order.
pub fn fields(comptime paths: anytype) type {
    @setEvalBranchQuota(di.quota);
    if (!di.isTuple(@TypeOf(paths)) or paths.len < 2)
        @compileError("fields: expected at least two selectors in a tuple; write `fields(.{ .id, .name })` or use `field(.id)` for one");
    var slots: @Tuple(&@as([paths.len]type, @splat(type))) = undefined;
    for (paths, 0..) |path, i| slots[i] = field(path);
    return Projection(slots, &@as([paths.len]?type, @splat(null)), .fields);
}

/// Ignores the item and returns `value`. In a compose group it supplies
/// a fixed argument without consuming an input. A `comptime T: type`
/// parameter takes its value from `constant(T)` here.
pub fn constant(comptime value: anytype) type {
    return struct {
        pub const zrx_handler = {};
        pub const zrx_constant = Constant{};
        const literal = value;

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
