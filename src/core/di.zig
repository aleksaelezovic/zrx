//! Leading parameters come from the run. Trailing arguments come from the caller.
const std = @import("std");
const fields = std.meta.fieldTypes;

pub fn Env(Inputs: type) type {
    const types = fields(Inputs);
    var values: [types.len]type = undefined;
    for (types, 0..) |Input, i| {
        const T = Value(Input);
        values[i] = T;
        if (std.mem.indexOfScalar(type, values[0..i], T) != null)
            @compileError("run expects one dependency of type " ++ @typeName(T) ++ ", found two");
    }
    const keys = values;
    return struct {
        deps: @Tuple(&keys),

        // Share the lookup for repeated handler and resource requirements.
        fn Slot(T: type) type {
            return struct {
                const index = std.mem.indexOfScalar(type, &keys, T);
            };
        }

        pub fn has(T: type) bool {
            return Slot(T).index != null;
        }

        pub fn get(self: *const @This(), T: type) T {
            const index = comptime Slot(T).index orelse
                @compileError("run was given no " ++ @typeName(T) ++
                    ", which the pipe or its source asks for: add one to its dependencies");
            return self.deps[index];
        }

        pub fn call(self: *const @This(), comptime f: anytype, args: anytype) Output(f, fields(@TypeOf(args))) {
            return self.invoke(.auto, f, args);
        }

        pub inline fn invoke(
            self: *const @This(),
            comptime mode: std.builtin.CallModifier,
            comptime f: anytype,
            args: anytype,
        ) Output(f, fields(@TypeOf(args))) {
            const Leading = Dependencies(f, args.len);
            var leading: Leading = undefined;
            inline for (comptime fields(Leading), 0..) |T, i| leading[i] = self.get(T);
            return @call(mode, f, leading ++ args);
        }
    };
}

// Pick the first ready binding at compile time. Each defer releases one
// successful acquisition after its users, even if a later acquisition fails.
pub inline fn bind(
    env: anytype,
    inputs: anytype,
    comptime ready: [inputs.len]bool,
    comptime body: anytype,
    args: anytype,
) !void {
    if (comptime std.mem.allEqual(bool, &ready, true)) return @call(.auto, body, .{env} ++ args);

    find: inline for (inputs, 0..) |input, i| {
        if (ready[i]) continue;
        const needs = if (comptime isResource(@TypeOf(input))) input.needs else &.{};
        inline for (needs) |T| {
            const j = comptime @TypeOf(env.*).Slot(T).index orelse
                @compileError("missing dependency of type " ++ @typeName(T));
            if (!ready[j]) continue :find;
        }

        try acquire(input, &env.deps[i], env);
        defer release(input, &env.deps[i], env);
        comptime var next = ready;
        next[i] = true;
        return bind(env, inputs, next, body, args);
    }
    @compileError("circular resource dependencies");
}

fn Dependencies(comptime f: anytype, comptime arity: usize) type {
    if (@typeInfo(@TypeOf(f)) != .@"fn") @compileError("expected a handler function, found " ++ @typeName(@TypeOf(f)));
    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    if (params.len < arity) @compileError("the handler takes fewer parameters than the operator has data for it");
    var keys: [params.len - arity]type = undefined;
    for (&keys, 0..) |*key, i| key.* = params[i] orelse
        @compileError("give each dependency of a handler a concrete type");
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

pub fn State(comptime seed: anytype) type {
    if (isResource(@TypeOf(seed)) or @typeInfo(@TypeOf(seed)) == .@"fn")
        @compileError("pass the resource to run and use its provided type as the initial state");
    return if (@TypeOf(seed) == type) seed else @TypeOf(seed);
}
