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
pub fn Runnable(comptime S: anytype) type {
    if (@TypeOf(S) != type or @typeInfo(S) != .@"struct" or !@hasDecl(S, "Input") or !@hasDecl(S, "Output") or !@hasDecl(S, "runOne"))
        @compileError("expected a stream or pipe");
    if (S.Input != void)
        @compileError("run needs void input, found " ++ @typeName(S.Input) ++ ". Prepend a source or push the input manually");
    if (S.Output != End)
        @compileError("run still emits " ++ @typeName(S.Output) ++ ". End the pipe with a sink");
    return S;
}

/// One fresh chain per call. One input can produce zero, one, or many outputs.
pub fn pushAndFinish(S: type, deps: anytype, value: S.Input) void {
    if (S.Output != End) @compileError("runOne needs a terminated pipe. Add a sink");
    var chain = S.init(deps, {});
    _ = chain.push(value);
    chain.finish();
}

/// Spec is the complete state of one occurrence.
pub fn stream(Spec: type) type {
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
    const args = @typeInfo(@TypeOf(Spec.push)).@"fn".param_types;
    if (args.len != 3 or @typeInfo(@TypeOf(Spec.push)).@"fn".return_type != Flow) @compileError("use push(self, item: Input, dest) Flow");
    const In = args[1] orelse
        @compileError("declare the input type in push(self, item: Input, dest)");
    if (In == End) @compileError("End marks a sink. Use void for an event without data");
    return struct {
        pub const Input = In;
        pub const Output = Spec.Output;
        pub const zrx_meta = if (@hasDecl(Spec, "zrx_meta")) Spec.zrx_meta else .{};

        pub fn run(deps: anytype) void {
            return Runnable(@This()).runOne(deps, {});
        }

        pub fn runOne(deps: anytype, value: Input) void {
            return pushAndFinish(@This(), deps, value);
        }

        pub fn init(deps: anytype, dest: anytype) Live(@TypeOf(dest)) {
            return .{ .state = di.state(Spec, deps), .dest = dest };
        }

        pub fn Live(D: type) type {
            if (Output == End and D != void) @compileError("a terminated pipe takes {} as its destination");
            if (Output != End and !isLive(D) and @typeInfo(D) != .pointer)
                @compileError("init expects a pointer to the caller's destination");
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
