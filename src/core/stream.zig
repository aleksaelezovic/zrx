//! A live stream owns downstream stages and borrows a caller's destination.
//! Call finish once after the last push, including after .done.
const di = @import("di.zig");

pub const Flow = enum { more, done };
/// Terminal marker. A void item can still carry an event.
pub const End = opaque {};

const LiveMarker = struct {};
fn isLive(D: type) bool {
    return @typeInfo(D) == .@"struct" and @hasDecl(D, "zrx_live") and @TypeOf(D.zrx_live) == LiveMarker;
}

/// Both app(...) and direct .run(deps) require a complete stream.
pub fn Runnable(comptime Decl: anytype) type {
    comptime {
        if (@TypeOf(Decl) != type or @typeInfo(Decl) != .@"struct" or !@hasDecl(Decl, "Input") or !@hasDecl(Decl, "of"))
            @compileError("expected a stream or pipe");
    }

    const S = Decl.of(@as(?type, Decl.Input) orelse void);

    comptime {
        if (S.Input != void)
            @compileError("run needs void input, found " ++ @typeName(S.Input) ++ ". Prepend a source or push the input manually");
        if (S.Output != End)
            @compileError("run still emits " ++ @typeName(S.Output) ++ ". End the pipe with a sink");
    }

    return S;
}

/// Call make(In, args...) immediately for a typed entry. Otherwise the
/// preceding stage, .of, run or runOne will supply the missing input.
pub fn operator(comptime known: ?type, comptime make: anytype, comptime args: anytype) type {
    return Pending(known, make, args, &.{}, null);
}

pub fn Pending(comptime known: ?type, comptime make: anytype, comptime args: anytype, comptime list: []const type, comptime meta: anytype) type {
    const Decl = struct {
        pub const Input: ?type = null;
        pub const Output: ?type = null;
        pub const children = list;
        pub const zrx_meta = if (@TypeOf(meta) == @TypeOf(null)) .{} else meta;

        pub fn of(In: type) type {
            @setEvalBranchQuota(di.quota);
            const S = @call(.auto, make, .{In} ++ args);

            comptime {
                if (S.Input != In)
                    @compileError("of requested " ++ @typeName(In) ++ " but push declares " ++ @typeName(S.Input) ++ ". Use the declared input or adapt it first");
            }

            return if (@TypeOf(meta) == @TypeOf(null)) S else S.withMeta(meta);
        }

        pub fn withMeta(comptime data: anytype) type {
            return Pending(null, make, args, list, data);
        }

        pub fn init(_: anytype, _: anytype) noreturn {
            comptime {
                @compileError("unknown input. Call .of(T) or put this operator after a source");
            }
        }

        pub fn runOne(deps: anytype, item: anytype) void {
            of(@TypeOf(item)).runOne(deps, item);
        }

        pub fn run(deps: anytype) void {
            of(void).run(deps);
        }
    };
    return if (known) |In| Decl.of(In) else Decl;
}

/// Both individual streams and pipes use the same concrete interface.
/// Metadata stays outside Layout, so tagging a stream preserves its live type.
pub fn Concrete(Layout: type, comptime list: []const type, comptime meta: anytype) type {
    return struct {
        pub const Input = Layout.Input;
        pub const Output = Layout.Output;
        pub const Live = Layout.Live;
        pub const init = Layout.init;
        pub const children = list;
        pub const zrx_meta = meta;

        pub fn of(In: type) type {
            comptime {
                if (In != Input)
                    @compileError("expected input " ++ @typeName(Input) ++ ", received " ++ @typeName(In) ++ ". Supply the declared input or adapt it first");
            }

            return @This();
        }

        pub fn withMeta(comptime data: anytype) type {
            return Concrete(Layout, list, data);
        }

        pub fn run(deps: anytype) void {
            Runnable(@This()).runOne(deps, {});
        }

        pub fn runOne(deps: anytype, item: Input) void {
            comptime {
                if (Output != End)
                    @compileError("runOne needs a terminated pipe. Add a sink");
            }

            var chain = init(deps, {});
            _ = chain.push(item);
            chain.finish();
        }
    };
}

/// Spec is the complete state of one occurrence.
pub fn stream(Spec: type) type {
    comptime {
        if (@typeInfo(Spec) != .@"struct" or !@hasDecl(Spec, "push") or @typeInfo(@TypeOf(Spec.push)) != .@"fn")
            @compileError("stream expects a struct with pub fn push(self, item: Input, dest) Flow");
        if (!@hasDecl(Spec, "Output") or @TypeOf(Spec.Output) != type)
            @compileError("stream needs pub const Output. Use End for a sink");

        if (@hasDecl(Spec, "flush")) {
            if (@typeInfo(@TypeOf(Spec.flush)) != .@"fn" or @typeInfo(@TypeOf(Spec.flush)).@"fn".param_types.len != 2)
                @compileError("use flush(self, dest) void");
            const R = @typeInfo(@TypeOf(Spec.flush)).@"fn".return_type;
            if (R != null and R.? != void)
                @compileError("flush must return void. Send failures as items to the next operator");
        }

        const push = @typeInfo(@TypeOf(Spec.push)).@"fn";
        if (push.param_types.len != 3 or push.return_type != Flow)
            @compileError("use push(self, item: Input, dest) Flow");
        const item = push.param_types[1] orelse
            @compileError("declare the input type in push(self, item: Input, dest)");
        if (item == End)
            @compileError("End marks a sink. Use void for an event without data");
        if (@hasDecl(Spec, "Input") and Spec.Input != item)
            @compileError("stream Input must match the item parameter of push");
    }

    const In = @typeInfo(@TypeOf(Spec.push)).@"fn".param_types[1].?;
    const Layout = struct {
        pub const Input = In;
        pub const Output = Spec.Output;

        pub fn init(deps: anytype, dest: anytype) Live(@TypeOf(dest)) {
            return .{ .state = di.state(Spec, deps), .dest = dest };
        }

        pub fn Live(D: type) type {
            comptime {
                if (Output == End and D != void)
                    @compileError("a terminated pipe takes {} as its destination");
                if (Output != End and !isLive(D) and @typeInfo(D) != .pointer)
                    @compileError("init expects a pointer to the caller's destination");
            }

            return struct {
                pub const zrx_live: LiveMarker = .{};
                state: Spec,
                dest: D,

                pub fn push(self: *@This(), item: Input) Flow {
                    return self.state.push(item, self.receiver());
                }

                // Each stage emits its pending items before the next one finishes.
                pub fn finish(self: *@This()) void {
                    if (@hasDecl(Spec, "flush")) self.state.flush(self.receiver());
                    if (comptime isLive(D)) self.dest.finish();
                }

                fn receiver(self: *@This()) if (Output == End) void else Receiver(Output, D) {
                    if (Output == End) return {};
                    return @ptrCast(&self.dest);
                }
            };
        }
    };
    return Concrete(Layout, &.{}, if (@hasDecl(Spec, "zrx_meta")) Spec.zrx_meta else .{});
}

// Borrowed only for the current call. A spec can push its declared output,
// but cannot inspect the next stage's dependencies or finish it prematurely.
fn Receiver(Item: type, D: type) type {
    return *align(@alignOf(D)) opaque {
        pub fn push(self: *align(@alignOf(D)) @This(), item: Item) Flow {
            const dest: *D = @ptrCast(self);
            return dest.*.push(item);
        }
    };
}
