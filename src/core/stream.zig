const di = @import("di.zig");

pub const Flow = enum { more, done };
/// Terminal marker. A void item can still carry an event.
pub const End = opaque {};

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
pub fn genericStream(comptime known: ?type, comptime make: anytype, comptime args: anytype) type {
    const Generic = GenericStream(make, args, null);
    return if (known) |In| Generic.of(In) else Generic;
}

fn GenericStream(comptime make: anytype, comptime args: anytype, comptime metadata: anytype) type {
    return struct {
        pub const Input: ?type = null;
        pub const Output: ?type = null;
        pub const meta = if (@TypeOf(metadata) == @TypeOf(null)) .{} else metadata;

        pub fn of(In: type) type {
            @setEvalBranchQuota(di.quota);
            const S = @call(.auto, make, .{In} ++ args);

            comptime {
                if (S.Input != In)
                    @compileError("of requested " ++ @typeName(In) ++ " but push declares " ++ @typeName(S.Input) ++ ". Use the declared input or adapt it first");
            }

            return if (@TypeOf(metadata) == @TypeOf(null)) S else S.withMeta(metadata);
        }

        pub fn withMeta(comptime data: anytype) type {
            return GenericStream(make, args, data);
        }

        pub fn init(_: anytype, _: anytype) noreturn {
            comptime {
                @compileError("unknown input. Call .of(T) or put this operator after a source");
            }
        }

        pub const run = Driver(@This()).run;
        pub const runOne = Driver(@This()).runOne;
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

    return Stream(Spec, if (@hasDecl(Spec, "meta")) Spec.meta else .{});
}

fn Stream(S: type, comptime metadata: anytype) type {
    return struct {
        pub const Input = @typeInfo(@TypeOf(S.push)).@"fn".param_types[1].?;
        pub const Output = S.Output;
        pub const meta = metadata;

        pub fn init(deps: anytype, dest: anytype) Instance(S, @TypeOf(dest)) {
            return .{ .state = di.state(S, deps), .dest = dest };
        }

        pub fn of(In: type) type {
            comptime {
                if (In != Input)
                    @compileError("expected input " ++ @typeName(Input) ++ ", received " ++ @typeName(In) ++ ". Supply the declared input or adapt it first");
            }

            return @This();
        }

        pub fn withMeta(comptime data: anytype) type {
            return Stream(S, data);
        }

        pub const run = Driver(@This()).run;
        pub const runOne = Driver(@This()).runOne;
    };
}

// Streams and resolved pipes share the two entry points.
pub fn Driver(S: type) type {
    return struct {
        pub fn run(deps: anytype) void {
            Runnable(S).runOne(deps, {});
        }

        pub const runOne = if (@as(?type, S.Input) == null) inferred else typed;

        fn inferred(deps: anytype, item: anytype) void {
            S.of(@TypeOf(item)).runOne(deps, item);
        }

        fn typed(deps: anytype, item: S.Input) void {
            comptime {
                if (S.Output != End)
                    @compileError("runOne needs a terminated pipe. Add a sink");
            }

            var chain = S.init(deps, {});
            _ = chain.push(item);
            chain.finish();
        }
    };
}

// Keep metadata out of the live type. Two labels on the same stream
// produce the same state and destination type.
fn Instance(Spec: type, D: type) type {
    const Input = @typeInfo(@TypeOf(Spec.push)).@"fn".param_types[1].?;
    const Output = Spec.Output;

    comptime {
        if (Output == End and D != void)
            @compileError("a terminated pipe takes {} as its destination");
        if (Output != End and @typeInfo(D) != .pointer and
            !(@typeInfo(D) == .@"struct" and @hasDecl(D, "push")))
            @compileError("init expects a destination with push");
    }

    return struct {
        state: Spec,
        dest: D,

        pub fn push(self: *@This(), item: Input) Flow {
            return self.state.push(item, self.receiver());
        }

        pub fn finish(self: *@This()) void {
            if (@hasDecl(Spec, "flush")) self.state.flush(self.receiver());
        }

        fn receiver(self: *@This()) if (Output == End) void else Receiver(Output, D) {
            if (Output == End) return {};
            return @ptrCast(&self.dest);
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
