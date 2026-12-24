//! Leading parameters come from the run. Trailing arguments come from the caller.
const std = @import("std");
const fields = std.meta.fieldTypes;

pub fn Env(Inputs: type) type {
    return struct {
        deps: Values(Inputs),

        pub fn has(T: type) bool {
            return std.mem.indexOfScalar(type, fields(Values(Inputs)), T) != null;
        }

        pub fn get(self: *const @This(), T: type) T {
            const index = comptime std.mem.indexOfScalar(type, fields(Values(Inputs)), T) orelse
                @compileError("run was given no " ++ @typeName(T) ++ ", which the pipe or its source asks for: add one to its dependencies");
            return self.deps[index];
        }

        pub fn call(self: *const @This(), comptime f: anytype, args: anytype) Output(f, fields(@TypeOf(args))) {
            return self.invoke(.auto, f, args);
        }
        pub inline fn invoke(self: *const @This(), comptime mode: std.builtin.CallModifier, comptime f: anytype, args: anytype) Output(f, fields(@TypeOf(args))) {
            const Deps = Dependencies(f, args.len);
            var leading: Deps = undefined;
            inline for (comptime fields(Deps), 0..) |T, i| leading[i] = self.get(T);
            return @call(mode, f, leading ++ args);
        }
    };
}

fn Dependencies(comptime f: anytype, comptime arity: usize) type {
    if (@typeInfo(@TypeOf(f)) != .@"fn") @compileError("expected a handler function, found " ++ @typeName(@TypeOf(f)));
    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    if (params.len < arity) @compileError("the handler takes fewer parameters than the operator has data for it");
    var keys: [params.len - arity]type = undefined;
    for (&keys, 0..) |*key, i| key.* = params[i] orelse @compileError("give each dependency of a handler a concrete type");
    return @Tuple(&keys);
}

/// Preserve the complete result, including any error union.
pub fn Output(comptime f: anytype, Args: []const type) type {
    const Params = @Tuple(fields(Dependencies(f, Args.len)) ++ Args);
    return @TypeOf(@call(.auto, f, @as(Params, undefined)));
}

/// A declaration, like Pipe. Each use gets independent storage for T.
pub fn Resource(T: type) type {
    return struct {
        pub const zrx_resource = T;
        implementation: type = T,
        needs: []const type = &.{},

        pub fn acquire(comptime self: @This(), out: *T, ctx: anytype) !void {
            try self.implementation.acquire(out, ctx);
        }

        pub fn release(comptime self: @This(), out: *T, ctx: anytype) void {
            self.implementation.release(out, ctx);
        }
    };
}

pub fn resource(T: type, comptime open: anytype, comptime close: anytype) Resource(T) {
    const R = @typeInfo(@TypeOf(open)).@"fn".return_type orelse @compileError("give acquire a concrete return type");
    const fallible = R != T and @typeInfo(R) == .error_union;
    const result = if (fallible) @typeInfo(R).error_union.payload else R;
    const in_place = result == void and T != void;
    if (!in_place and result != T) @compileError("acquire must return T or initialize *T");
    const cleanup = @TypeOf(close) != @TypeOf(null);
    if (cleanup and Output(close, &.{*T}) != void) @compileError("resource release must return void");

    return .{
        .needs = fields(Dependencies(open, @intFromBool(in_place))) ++
            (if (cleanup) fields(Dependencies(close, 1)) else &[_]type{}),
        .implementation = struct {
            pub fn acquire(out: *T, ctx: anytype) !void {
                const acquired = ctx.call(open, if (in_place) .{out} else .{});
                const value = if (fallible) try acquired else acquired;
                if (!in_place) out.* = value;
            }

            pub fn release(out: *T, ctx: anytype) void {
                if (cleanup) ctx.call(close, .{out});
            }
        },
    };
}

pub fn isResource(T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "zrx_resource");
}

pub fn Value(T: type) type {
    return if (isResource(T)) T.zrx_resource else T;
}

pub fn acquire(input: anytype, out: *Value(@TypeOf(input)), ctx: anytype) !void {
    if (comptime isResource(@TypeOf(input))) return input.acquire(out, ctx);
    out.* = input;
}

pub fn release(input: anytype, out: *Value(@TypeOf(input)), ctx: anytype) void {
    if (comptime isResource(@TypeOf(input))) input.release(out, ctx);
}

pub fn Values(Inputs: type) type {
    var values: [fields(Inputs).len]type = undefined;
    for (fields(Inputs), 0..) |T, i| values[i] = Value(T);
    return @Tuple(&values);
}

/// Acquire a tuple in order. On failure only the completed entries are released.
pub fn acquireAll(inputs: anytype, out: anytype, ctx: anytype, comptime order: []const usize) !void {
    var ready: usize = 0;
    errdefer releaseFirst(inputs, out, ctx, order, ready);
    inline for (order) |i| {
        try acquire(inputs[i], &out[i], ctx);
        ready += 1;
    }
}

pub fn releaseAll(inputs: anytype, out: anytype, ctx: anytype, comptime order: []const usize) void {
    releaseFirst(inputs, out, ctx, order, inputs.len);
}

fn releaseFirst(inputs: anytype, out: anytype, ctx: anytype, comptime order: []const usize, ready: usize) void {
    inline for (0..inputs.len) |n| {
        const j = inputs.len - 1 - n;
        const i = order[j];
        if (j < ready) release(inputs[i], &out[i], ctx);
    }
}

// Only injected resources need dependency ordering. Both acquisition and
// release can use earlier bindings. No graph is kept at runtime.
pub inline fn orderOf(inputs: anytype) [inputs.len]usize {
    comptime var needs: [inputs.len][]const type = @splat(&.{});
    inline for (inputs, 0..) |input, i| {
        if (comptime isResource(@TypeOf(input))) needs[i] = input.needs;
    }
    const keys = comptime fields(Values(@TypeOf(inputs)));
    return comptime blk: {
        var ready: [keys.len]bool = @splat(false);

        var result: [needs.len]usize = undefined;
        for (keys, 0..) |T, i| {
            if (std.mem.indexOfScalar(type, keys[0..i], T) != null)
                @compileError("run expects one dependency of type " ++ @typeName(T) ++ ", found two");
        }
        for (&result) |*next| {
            find: for (needs, 0..) |deps, i| {
                if (ready[i]) continue;
                for (deps) |T| {
                    const j = std.mem.indexOfScalar(type, keys, T) orelse @compileError("missing dependency of type " ++ @typeName(T));
                    if (!ready[j]) continue :find;
                }
                ready[i] = true;
                next.* = i;
                break;
            } else @compileError("circular resource dependencies");
        }
        break :blk result;
    };
}

pub fn State(comptime seed: anytype) type {
    if (isResource(@TypeOf(seed)) or @typeInfo(@TypeOf(seed)) == .@"fn")
        @compileError("pass the resource to run and use its provided type as the initial state");
    return if (@TypeOf(seed) == type) seed else @TypeOf(seed);
}

/// A type asks for a binding. A value supplies its own initial state.
pub fn initialValue(T: type, env: anytype, comptime seed: anytype) T {
    return if (@TypeOf(seed) == type) env.get(seed) else seed;
}
