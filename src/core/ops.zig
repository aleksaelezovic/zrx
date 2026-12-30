//! Operators use the same push and flush contract as custom streams.
const std = @import("std");
const operator = @import("stream.zig").operator;
const stream = @import("stream.zig").stream;
const Flow = @import("stream.zig").Flow;
const End = @import("stream.zig").End;

pub fn map(comptime f: anytype) type {
    return operator(inputOf(f), Map, .{f});
}

fn Map(In: type, comptime f: anytype) type {
    const F = Bound(f, 1, In);
    const Out = F.Result(&.{In});
    if (Out == void) @compileError("map needs a value, use tap for an effect");
    const Spec = struct {
        pub const Input = In;
        pub const Output = Out;
        transform: F,

        pub fn push(self: *@This(), item: Input, dest: anytype) Flow {
            return dest.push(self.transform.call(.{item}));
        }
    };
    return stream(Spec);
}

pub fn filter(comptime f: anytype) type {
    return operator(inputOf(f), Filter, .{f});
}

fn Filter(In: type, comptime f: anytype) type {
    const F = Bound(f, 1, In);
    if (F.Result(&.{In}) != bool) @compileError("filter requires a bool predicate");
    const Spec = struct {
        pub const Input = In;
        pub const Output = Input;
        keep: F,

        pub fn push(self: *@This(), item: Input, dest: anytype) Flow {
            return if (self.keep.call(.{item})) dest.push(item) else .more;
        }
    };
    return stream(Spec);
}

pub fn tap(comptime f: anytype) type {
    return operator(inputOf(f), Tap, .{f});
}

fn Tap(In: type, comptime f: anytype) type {
    const F = Bound(f, 1, In);
    if (F.Result(&.{In}) != void) @compileError("tap requires a void effect");
    const Spec = struct {
        pub const Input = In;
        pub const Output = Input;
        effect: F,

        pub fn push(self: *@This(), item: Input, dest: anytype) Flow {
            self.effect.call(.{item});
            return dest.push(item);
        }
    };
    return stream(Spec);
}

pub fn fold(comptime seed: anytype, comptime f: anytype) type {
    return operator(inputOf(f), Fold, .{ seed, f });
}

fn Fold(In: type, comptime seed: anytype, comptime f: anytype) type {
    const F = Bound(f, 2, In);
    const State = F.inputs[0] orelse @TypeOf(seed);
    if (State == comptime_int or State == comptime_float) @compileError("fold requires a typed seed or typed reducer state");
    if (F.Result(&.{ State, In }) != State) @compileError("fold reducer must return its state type");
    const Spec = struct {
        pub const Input = In;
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
    return stream(Spec);
}

/// Explicitly consume write results. A failure ends this pipeline locally.
/// Errors that should be reported can be observed by tap before this sink.
pub fn terminate() type {
    return operator(null, Terminate, .{});
}

fn Terminate(In: type) type {
    const bare = @typeInfo(In) == .error_set;
    if (!bare and (@typeInfo(In) != .error_union or @typeInfo(In).error_union.payload != void))
        @compileError("terminate expects E!void or an error set. Handle successful values explicitly first");
    const Spec = struct {
        pub const Input = In;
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
    return stream(Spec);
}

pub fn flatten() type {
    return operator(null, Flatten, .{});
}

fn Flatten(In: type) type {
    const Element = ElementOf(In) orelse
        @compileError("flatten expects an array, array pointer or slice");
    const Spec = struct {
        pub const Input = In;
        pub const Output = Element;

        pub fn push(_: *@This(), items: Input, dest: anytype) Flow {
            for (items) |item| {
                if (dest.push(item) == .done) return .done;
            }
            return .more;
        }
    };
    return stream(Spec);
}

// All handler-based operators take the item last, after dependencies and
// any accumulator. Zig reflects an anytype parameter as null.
fn inputOf(comptime f: anytype) ?type {
    if (@typeInfo(@TypeOf(f)) != .@"fn") @compileError("expected a handler function with trailing data parameters");
    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    if (params.len == 0) @compileError("handler has too few data parameters");
    return params[params.len - 1];
}

/// Bind the leading parameters once. Trailing arguments come from the operator.
fn Bound(comptime f: anytype, comptime arity: usize, In: type) type {
    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    if (params.len < arity) @compileError("handler has too few data parameters");
    if (inputOf(f) == null and (@typeInfo(In) == .error_union or @typeInfo(In) == .error_set))
        @compileError("unhandled error item: consume it with an explicitly typed handler");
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
