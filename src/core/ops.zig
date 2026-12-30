//! Operators use the same push and flush contract as custom streams.
const std = @import("std");
const di = @import("di.zig");
const genericStream = @import("stream.zig").genericStream;
const Flow = @import("stream.zig").Flow;
const End = @import("stream.zig").End;

pub fn map(comptime f: anytype) type {
    return genericStream(Map, f);
}

fn Map(In: type, comptime f: anytype) type {
    const F = di.Bound(f, 1);

    comptime {
        checkInput(f, In);
        if (F.Result(&.{In}) == void)
            @compileError("map needs a value, use tap for an effect");
    }

    const Spec = struct {
        pub const Input = In;
        pub const Output = F.Result(&.{Input});
        transform: F,

        pub fn push(self: *@This(), item: Input, dest: anytype) Flow {
            return dest.push(self.transform.call(.{item}));
        }
    };
    return Spec;
}

pub fn filter(comptime f: anytype) type {
    return genericStream(Filter, f);
}

fn Filter(In: type, comptime f: anytype) type {
    const F = di.Bound(f, 1);

    comptime {
        checkInput(f, In);
        if (F.Result(&.{In}) != bool)
            @compileError("filter requires a bool predicate");
    }

    const Spec = struct {
        pub const Input = In;
        pub const Output = Input;
        keep: F,

        pub fn push(self: *@This(), item: Input, dest: anytype) Flow {
            return if (self.keep.call(.{item})) dest.push(item) else .more;
        }
    };
    return Spec;
}

pub fn tap(comptime f: anytype) type {
    return genericStream(Tap, f);
}

fn Tap(In: type, comptime f: anytype) type {
    const F = di.Bound(f, 1);

    comptime {
        checkInput(f, In);
        if (F.Result(&.{In}) != void)
            @compileError("tap requires a void effect");
    }

    const Spec = struct {
        pub const Input = In;
        pub const Output = Input;
        effect: F,

        pub fn push(self: *@This(), item: Input, dest: anytype) Flow {
            self.effect.call(.{item});
            return dest.push(item);
        }
    };
    return Spec;
}

pub fn fold(comptime seed: anytype, comptime f: anytype) type {
    return genericStream(Fold, .{ .seed = seed, .reduce = f });
}

fn Fold(In: type, comptime params: anytype) type {
    const seed = params.seed;
    const f = params.reduce;
    const F = di.Bound(f, 2);
    const State = F.inputs[0] orelse @TypeOf(seed);

    comptime {
        checkInput(f, In);
        if (State == comptime_int or State == comptime_float)
            @compileError("fold requires a typed seed or typed reducer state");
        if (F.Result(&.{ State, In }) != State)
            @compileError("fold reducer must return its state type");
    }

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
    return Spec;
}

/// Explicitly consume write results. A failure ends this pipeline locally.
/// Errors that should be reported can be observed by tap before this sink.
pub fn terminate() type {
    return genericStream(Terminate, .{});
}

fn Terminate(In: type, comptime _: anytype) type {
    const bare = @typeInfo(In) == .error_set;

    comptime {
        if (!bare and (@typeInfo(In) != .error_union or @typeInfo(In).error_union.payload != void))
            @compileError("terminate expects E!void or an error set. Handle successful values explicitly first");
    }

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
    return Spec;
}

pub fn flatten() type {
    return genericStream(Flatten, .{});
}

fn Flatten(In: type, comptime _: anytype) type {
    comptime {
        if (ElementOf(In) == null)
            @compileError("flatten expects an array, array pointer or slice");
    }

    const Spec = struct {
        pub const Input = In;
        pub const Output = ElementOf(In).?;

        pub fn push(_: *@This(), items: Input, dest: anytype) Flow {
            for (items) |item| {
                if (dest.push(item) == .done) return .done;
            }
            return .more;
        }
    };
    return Spec;
}

// All handler-based operators take the item last, after dependencies and
// any accumulator. Zig reflects an anytype parameter as null.
fn inputOf(comptime f: anytype) ?type {
    comptime {
        if (@typeInfo(@TypeOf(f)) != .@"fn")
            @compileError("expected a handler function with trailing data parameters");
        if (@typeInfo(@TypeOf(f)).@"fn".param_types.len == 0)
            @compileError("handler has too few data parameters");
    }

    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    return params[params.len - 1];
}

// Error items must be accepted explicitly, even if a generic handler
// would otherwise compile for that input.
fn checkInput(comptime f: anytype, In: type) void {
    comptime {
        if (inputOf(f)) |Expected| {
            if (Expected != In)
                @compileError("expected input " ++ @typeName(Expected) ++ ", received " ++ @typeName(In) ++ ". Supply the declared input or adapt it first");
        } else if ((@typeInfo(In) == .error_union or @typeInfo(In) == .error_set))
            @compileError("unhandled error item: consume it with an explicitly typed handler");
    }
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
