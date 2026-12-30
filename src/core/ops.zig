//! Operators use the same push and flush contract as custom streams.
const std = @import("std");
const Op = @import("pipe.zig").Op;
const Flow = @import("stream.zig").Flow;
const End = @import("stream.zig").End;

pub fn map(comptime f: anytype) Op {
    var op = Op.spec(MapSpec, .{f});
    op.input = Bound(f, 1).inputs[0];
    return op;
}

fn MapSpec(Input: type, comptime f: anytype) type {
    const F = Bound(f, 1);
    handled(Input, F.inputs[0]);
    if (F.Result(&.{Input}) == void) @compileError("map needs a value, use tap for an effect");
    return struct {
        pub const Output = F.Result(&.{Input});
        transform: F,

        pub fn push(self: *@This(), item: Input, dest: anytype) Flow {
            return dest.push(self.transform.call(.{item}));
        }
    };
}

pub fn filter(comptime f: anytype) Op {
    var op = Op.spec(FilterSpec, .{f});
    op.input = Bound(f, 1).inputs[0];
    return op;
}

fn FilterSpec(Input: type, comptime f: anytype) type {
    const F = Bound(f, 1);
    handled(Input, F.inputs[0]);
    if (F.Result(&.{Input}) != bool) @compileError("filter requires a bool predicate");
    return struct {
        pub const Output = Input;
        keep: F,

        pub fn push(self: *@This(), item: Input, dest: anytype) Flow {
            return if (self.keep.call(.{item})) dest.push(item) else .more;
        }
    };
}

pub fn tap(comptime f: anytype) Op {
    var op = Op.spec(TapSpec, .{f});
    op.input = Bound(f, 1).inputs[0];
    return op;
}

fn TapSpec(Input: type, comptime f: anytype) type {
    const F = Bound(f, 1);
    handled(Input, F.inputs[0]);
    if (F.Result(&.{Input}) != void) @compileError("tap requires a void effect");
    return struct {
        pub const Output = Input;
        effect: F,

        pub fn push(self: *@This(), item: Input, dest: anytype) Flow {
            self.effect.call(.{item});
            return dest.push(item);
        }
    };
}

pub fn fold(comptime seed: anytype, comptime f: anytype) Op {
    var op = Op.spec(FoldSpec, .{ seed, f });
    op.input = Bound(f, 2).inputs[1];
    return op;
}

fn FoldSpec(Input: type, comptime seed: anytype, comptime f: anytype) type {
    const F = Bound(f, 2);
    const State = F.inputs[0] orelse @TypeOf(seed);
    handled(Input, F.inputs[1]);
    if (State == comptime_int or State == comptime_float) @compileError("fold requires a typed seed or typed reducer state");
    if (F.Result(&.{ State, Input }) != State) @compileError("fold reducer must return its state type");
    return struct {
        pub const Output = State;
        reduce: F,
        value: State = seed,

        pub fn push(self: *@This(), item: Input, _: anytype) Flow {
            self.value = self.reduce.call(.{ self.value, item });
            return .more;
        }

        pub fn flush(self: *@This(), dest: anytype) void {
            _ = dest.push(self.value);
        }
    };
}

/// Explicitly consume write results. A failure ends this pipeline locally.
/// Errors that should be reported can be observed by tap before this sink.
pub fn terminate() Op {
    return .spec(TerminateSpec, .{});
}

fn TerminateSpec(Input: type) type {
    const bare = @typeInfo(Input) == .error_set;
    if (!bare and (@typeInfo(Input) != .error_union or @typeInfo(Input).error_union.payload != void))
        @compileError("terminate expects E!void or an error set. Handle successful values explicitly first");
    return struct {
        pub const Output = End;
        stopped: bool = false,

        pub fn push(self: *@This(), result: Input, _: void) Flow {
            if (self.stopped) return .done;
            if (!bare) {
                if (result) |_| return .more else |_| {}
            }
            self.stopped = true;
            return .done;
        }
    };
}

pub fn flatten() Op {
    return .spec(FlattenSpec, .{});
}

fn FlattenSpec(Input: type) type {
    const Element = ElementOf(Input) orelse
        @compileError("flatten expects an array, array pointer or slice");
    return struct {
        pub const Output = Element;

        pub fn push(_: *@This(), items: Input, dest: anytype) Flow {
            for (items) |item| {
                if (dest.push(item) == .done) return .done;
            }
            return .more;
        }
    };
}

/// Bind the leading parameters once. Trailing arguments come from the operator.
fn Bound(comptime f: anytype, comptime arity: usize) type {
    if (@typeInfo(@TypeOf(f)) != .@"fn") @compileError("expected a handler function with trailing data parameters");
    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    if (params.len < arity) @compileError("handler has too few data parameters");
    const n = params.len - arity;
    var leading: [n]type = undefined;
    var keys: []const type = &.{};
    for (params[0..n], 0..) |param, i| {
        const T = param orelse @compileError("give leading dependency parameters a concrete type");
        leading[i] = T;
        if (std.mem.findScalar(type, keys, T) == null) keys = keys ++ [_]type{T};
    }
    const prefix = leading;
    const unique = keys;

    return struct {
        const Self = @This();
        pub const inputs = params[n..].*;
        pub const needs = unique;

        deps: @Tuple(needs),

        pub fn Result(args: []const type) type {
            const Args = @Tuple(prefix ++ args);
            return @TypeOf(@call(.auto, f, sample(Args)));
        }

        pub fn call(
            self: *const Self,
            args: anytype,
        ) Result(@typeInfo(@TypeOf(args)).@"struct".field_types) {
            if (prefix.len == needs.len) return @call(.auto, f, self.deps ++ args);

            // One slot per dependency, even when a parameter type repeats.
            var values: @Tuple(&prefix) = undefined;
            inline for (prefix, 0..) |T, i| {
                values[i] = self.deps[comptime std.mem.findScalar(type, needs, T).?];
            }
            return @call(.auto, f, values ++ args);
        }
    };
}

// Only inside @TypeOf. A call expression preserves the argument type without
// asking Zig to coerce a comptime undefined error into an error union.
fn sample(T: type) T {
    unreachable;
}

// Elem also accepts types that cannot be iterated, such as optional slices.
fn ElementOf(In: type) ?type {
    switch (@typeInfo(In)) {
        .array => |a| return a.child,
        .pointer => |p| if (p.size == .slice or (p.size == .one and @typeInfo(p.child) == .array))
            return std.meta.Elem(In),
        else => {},
    }
    return null;
}

fn isFallible(T: type) bool {
    return @typeInfo(T) == .error_union or @typeInfo(T) == .error_set;
}
fn handled(In: type, declared: ?type) void {
    if (declared) |T| if (T != In)
        @compileError("handler expects " ++ @typeName(T) ++ ", received " ++ @typeName(In) ++ ". Supply the declared input type");
    if (!isFallible(In)) return;
    if (declared) |T| if (isFallible(T)) return;
    @compileError("unhandled error item: consume it with an explicitly typed handler");
}
