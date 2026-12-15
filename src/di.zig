//! Type-keyed dependency injection, resolved entirely at compile time.
//!
//! An *environment* is a tuple of runtime values; the exact type of each value
//! is its key. A *handler* is a comptime-known function whose leading
//! parameters are dependencies (looked up by type) and whose trailing
//! parameters are the data an operator hands it:
//!
//!     fn scale(factor: Scale, value: u32) u32 { ... }
//!     //       ^ injected     ^ stream item
//!
//! Nothing here exists at runtime: a bound handler stores exactly the
//! dependencies it asked for and calls the function directly.
const std = @import("std");

/// Comptime work grows with the size of a pipeline; every entry point that
/// reflects on one raises the default evaluation budget to this.
pub const quota = 1_000_000;

// ---------------------------------------------------------------------------
// Environments
// ---------------------------------------------------------------------------

pub fn isTuple(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct" => |info| info.is_tuple,
        else => false,
    };
}

/// The dependency types of an environment, in order.
pub fn types(comptime Env: type) []const type {
    return @typeInfo(Env).@"struct".field_types;
}

pub fn indexOf(comptime Env: type, comptime T: type) ?usize {
    return std.mem.indexOfScalar(type, types(Env), T);
}

pub fn has(comptime Env: type, comptime T: type) bool {
    return indexOf(Env, T) != null;
}

/// The dependency of type `T`. Callers check `has` first to report a good error.
pub fn get(env: anytype, comptime T: type) T {
    return env[comptime indexOf(@TypeOf(env), T).?];
}

/// `Env` with `T` added, or unchanged when `T` is already a key (the new value shadows it).
pub fn Extend(comptime Env: type, comptime T: type) type {
    @setEvalBranchQuota(quota);
    if (has(Env, T)) return Env;
    return @Tuple(types(Env) ++ [_]type{T});
}

pub fn extend(env: anytype, value: anytype) Extend(@TypeOf(env), @TypeOf(value)) {
    const Env = @TypeOf(env);
    const T = @TypeOf(value);
    if (comptime !has(Env, T)) return env ++ .{value};
    var out = env;
    out[comptime indexOf(Env, T).?] = value;
    return out;
}

/// "`A`, `B`" for diagnostics.
pub fn listTypes(comptime list: []const type) []const u8 {
    if (list.len == 0) return "(nothing)";
    var text: []const u8 = "";
    for (list, 0..) |T, i| text = text ++ (if (i == 0) "" else ", ") ++ "`" ++ @typeName(T) ++ "`";
    return text;
}

// ---------------------------------------------------------------------------
// Handlers
// ---------------------------------------------------------------------------

/// A composite declares `zrx_handler` and `call(env, args)`. It can
/// implement `requires(arity)` to request or forward dependencies.
fn isComposite(comptime handler: anytype) bool {
    if (@TypeOf(handler) != type) return false;
    return @typeInfo(handler) == .@"struct" and @hasDecl(handler, "zrx_handler");
}

pub fn isHandler(comptime handler: anytype) bool {
    return @typeInfo(@TypeOf(handler)) == .@"fn" or isComposite(handler);
}

fn describe(comptime handler: anytype) []const u8 {
    return if (@TypeOf(handler) == type) @typeName(handler) else @typeName(@TypeOf(handler));
}

/// The same type can occur at several parameter positions. Keep those
/// positions for the call and just the distinct keys for storage.
pub const Signature = struct {
    needs: []const type,
    parameters: []const type = &.{},
    data: []const ?type,
    declared: ?type = null,
};

/// Read a handler without instantiating its body. An untyped data
/// parameter and a result that depends on its arguments are null.
pub fn signature(comptime who: []const u8, comptime handler: anytype, comptime arity: usize) Signature {
    @setEvalBranchQuota(quota);
    if (!isHandler(handler)) @compileError(who ++ ": expected a handler (a comptime-known function), got `" ++ describe(handler) ++ "`");
    if (isComposite(handler)) {
        if (!std.meta.hasFn(handler, "call") or @typeInfo(@TypeOf(handler.call)).@"fn".param_types.len != 2)
            @compileError(who ++ ": handler `" ++ describe(handler) ++ "` needs `pub fn call(env: anytype, args: anytype)`");
        return .{
            .needs = if (@hasDecl(handler, "requires")) merge(&.{}, handler.requires(arity)) else &.{},
            .data = &@as([arity]?type, @splat(null)),
            .declared = @typeInfo(@TypeOf(handler.call)).@"fn".return_type,
        };
    }
    const info = @typeInfo(@TypeOf(handler)).@"fn";
    if (info.attrs.varargs) @compileError(who ++ ": handler `" ++ describe(handler) ++ "` must not be variadic");
    if (info.return_type == type) @compileError(
        who ++ ": `" ++ describe(handler) ++ "` returns a handler and is not one itself; call it and pass what it returns, as in `field(.name)`",
    );
    if (info.param_types.len < arity) @compileError(std.fmt.comptimePrint(
        "{s}: handler `{s}` must end with {d} data parameter(s); dependencies come before them",
        .{ who, describe(handler), arity },
    ));
    const split = info.param_types.len - arity;
    var params: [split]type = undefined;
    for (info.param_types[0..split], &params) |param, *key| {
        key.* = param orelse @compileError(
            who ++ ": handler `" ++ describe(handler) ++ "` has an untyped dependency parameter; only trailing data parameters may be `anytype`",
        );
    }
    const keys = params;
    return .{
        .needs = merge(&.{}, &keys),
        .parameters = &keys,
        .data = info.param_types[split..],
        .declared = info.return_type,
    };
}

/// Set union of dependency lists, keeping first-seen order.
pub fn merge(comptime a: []const type, comptime b: []const type) []const type {
    var out = a;
    for (b) |T| if (std.mem.indexOfScalar(type, out, T) == null) {
        out = out ++ [_]type{T};
    };
    return out;
}

/// Check the data conversions zrx supports without instantiating the
/// handler. Dependencies themselves always use exact type identity.
pub fn accepts(comptime Want: type, comptime Arg: type) bool {
    if (Want == Arg) return true;
    return switch (@typeInfo(Want)) {
        .optional => |o| accepts(o.child, Arg),
        // Union with the empty set also normalizes inferred error sets.
        .error_set => @typeInfo(Arg) == .error_set and (Want || Arg) == (Want || error{}),
        .pointer => @typeInfo(Arg) == .pointer and acceptsPointer(Want, Arg),
        else => false,
    };
}

fn acceptsPointer(comptime Want: type, comptime Arg: type) bool {
    const want = @typeInfo(Want).pointer;
    const arg = @typeInfo(Arg).pointer;
    if (want.size == .slice and arg.size == .one and @typeInfo(arg.child) == .array)
        return accepts(Want, std.meta.Slice(Arg));
    if (want.size != arg.size or want.child != arg.child) return false;
    const to = want.attrs;
    const from = arg.attrs;
    if (to.@"addrspace" != from.@"addrspace" or
        (from.@"const" and !to.@"const") or
        (from.@"volatile" and !to.@"volatile") or
        (from.@"allowzero" and !to.@"allowzero")) return false;
    if (to.@"align" != from.@"align") {
        const natural = if (@typeInfo(want.child) == .@"opaque") 1 else @alignOf(want.child);
        if ((to.@"align" orelse natural) > (from.@"align" orelse natural)) return false;
    }
    return want.sentinel_ptr == null or std.meta.eql(want.sentinel(), arg.sentinel());
}

/// Check the data even for a child inside a combinator. This also works
/// before an environment exists, for example when planning a resource.
pub fn Result(comptime who: []const u8, comptime handler: anytype, comptime Args: []const type) type {
    @setEvalBranchQuota(quota);
    const sig = signature(who, handler, Args.len);
    for (Args, sig.data) |Arg, param| {
        const Want = param orelse continue;
        if (!accepts(Want, Arg)) @compileError(
            who ++ ": handler `" ++ describe(handler) ++ "` takes `" ++ @typeName(Want) ++
                "` but receives `" ++ @typeName(Arg) ++ "` here",
        );
    }

    if (isComposite(handler))
        return @TypeOf(handler.call(@as(@Tuple(sig.needs), undefined), @as(@Tuple(Args), undefined)));
    // Let Zig check the actual call even for a declared result. Pointer
    // reflection, for example, omits the bit offset of a packed field.
    return @TypeOf(@call(.auto, handler, @as(@Tuple(sig.parameters ++ Args), undefined)));
}

/// `Result` without its error union, if any.
pub fn Payload(comptime R: type) type {
    return switch (@typeInfo(R)) {
        .error_union => |info| info.payload,
        else => R,
    };
}

fn select(comptime keys: []const type, env: anytype) @Tuple(keys) {
    var values: @Tuple(keys) = undefined;
    inline for (keys, 0..) |T, i| values[i] = get(env, T);
    return values;
}

/// Calls `handler` with its declared dependencies followed by the supplied data.
pub fn invoke(comptime handler: anytype, env: anytype, args: anytype) Bound("zrx", handler, @TypeOf(env), types(@TypeOf(args))).Return {
    const child = Bound("zrx", handler, @TypeOf(env), types(@TypeOf(args))).init(env);
    return child.call(args);
}

/// `handler` with its dependencies taken out of `Env` once, ready to be called per item.
/// The stored tuple holds only what the handler asked for; a pure handler stores nothing.
pub fn Bound(comptime who: []const u8, comptime handler: anytype, comptime Env: type, comptime Args: []const type) type {
    @setEvalBranchQuota(quota);
    const sig = signature(who, handler, Args.len);
    for (sig.needs) |T| if (!has(Env, T)) @compileError(
        who ++ ": handler `" ++ describe(handler) ++ "` asks for dependency `" ++ @typeName(T) ++
            "`, which is not provided here; provided: " ++ listTypes(types(Env)) ++
            ". Pass it to `run(.{ ... })` or bind it with `program(...).provide(.{ ... })`.",
    );
    const R = Result(who, handler, Args);
    return struct {
        deps: @Tuple(sig.needs),

        pub const Return = R;

        pub fn init(env: Env) @This() {
            return .{ .deps = select(sig.needs, env) };
        }

        pub fn call(self: *const @This(), args: @Tuple(Args)) Return {
            if (comptime isComposite(handler)) return handler.call(self.deps, args);
            const deps = if (sig.parameters.len == sig.needs.len) self.deps else select(sig.parameters, self.deps);
            return @call(.auto, handler, deps ++ args);
        }
    };
}
