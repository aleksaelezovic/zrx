const metadata = @import("metadata.zig");
const di = @import("di.zig");

pub const Flow = enum { more, done };
/// Terminal marker. A void item can still carry an event.
pub const End = opaque {};

pub fn genericStream(comptime make: anytype, comptime args: anytype) type {
    return Declaration(make, args, metadata.Metadata(.{}));
}

fn fixed(_: type, Spec: type) type {
    return Spec;
}

pub fn stream(Spec: type) type {
    return Declaration(fixed, Spec, metadata.fromSpec(Spec));
}

// A declaration stays generic until the caller supplies an input type.
fn Declaration(comptime make: anytype, comptime args: anytype, Meta: type) type {
    return struct {
        pub const params = args;
        pub const meta = Meta.value;

        pub fn of(In: type) type {
            @setEvalBranchQuota(di.quota);
            return Stream(In, make(In, params), Meta);
        }

        pub fn withMeta(comptime data: anytype) type {
            return Declaration(make, args, metadata.Metadata(data));
        }

        // Keep the optional result in the caller through both once entry points.
        // Zig 0.17 otherwise packs and unpacks ?u32 in same_first_odd.
        pub inline fn once(deps: anytype, item: anytype) of(@TypeOf(item)).Result {
            return of(@TypeOf(item)).once(deps, item);
        }

        pub fn run(deps: anytype) void {
            of(void).run(deps);
        }
    };
}

fn Stream(In: type, spec: type, Meta: type) type {
    comptime {
        validate(spec, In);
    }

    return struct {
        const Self = @This();
        const is_terminal = Output == End;
        const is_runnable = Input == void and is_terminal;

        pub const Spec = spec;
        pub const Input = In;
        pub const Output = Spec.Output;
        pub const Result = if (is_terminal) void else ?Output;
        pub const meta = Meta.value;

        pub fn init(deps: anytype, dest: anytype) Instance(Spec, In, @TypeOf(dest)) {
            return initInstance(In, di.inject(Spec, deps), dest);
        }

        /// Give one input to a new instance. The first output can arrive at finish.
        pub fn once(deps: anytype, item: Input) callconv(if (is_terminal) .auto else .@"inline") Result {
            var dest: First(Output) = .{};
            var instance = Self.init(deps, receiver(Output, &dest));
            _ = instance.push(item);
            instance.finish();
            return dest.value;
        }

        pub fn run(deps: anytype) void {
            comptime {
                if (!is_runnable) {
                    if (Input != void)
                        @compileError("run requires void input. Use once(deps, item)");
                    @compileError("run still emits " ++ @typeName(Output) ++ ". End the pipe with a sink");
                }
            }

            Self.once(deps, {});
        }
    };
}

fn First(T: type) type {
    if (T == End) return struct { value: void = {} };

    return struct {
        const Self = @This();
        value: ?T = null,

        pub fn push(self: *Self, item: T) Flow {
            if (self.value == null) self.value = item;
            return .done;
        }
    };
}

pub fn initInstance(Input: type, spec: anytype, dest: anytype) Instance(@TypeOf(spec), Input, @TypeOf(dest)) {
    return .{ .spec = spec, .dest = dest };
}

// Keep metadata out of the live type. Two labels on the same stream
// produce the same state and destination type.
fn Instance(Storage: type, Input: type, D: type) type {
    const Spec = if (@typeInfo(Storage) == .pointer) @typeInfo(Storage).pointer.child else Storage;
    const Output = Spec.Output;

    comptime {
        if (Output == End and D != void)
            @compileError("a terminated pipe takes {} as its destination");
        if (Output != End and @typeInfo(D) != .pointer and
            !(@typeInfo(D) == .@"struct" and @hasDecl(D, "push")))
            @compileError("init expects a destination with push");
    }

    return struct {
        const Self = @This();
        spec: Storage,
        dest: D,

        pub fn push(self: *Self, item: Input) Flow {
            return self.spec.push(item, receiver(Output, &self.dest));
        }

        pub fn asDest(self: *Self) Receiver(Input, Self) {
            return receiver(Input, self);
        }

        pub fn finish(self: *Self) void {
            if (@hasDecl(Spec, "finish")) self.spec.finish(receiver(Output, &self.dest));
        }
    };
}

// Borrowed only for the current call. A spec can push its declared output,
// but cannot inspect the next stage's dependencies or finish it prematurely.
fn receiver(Item: type, dest: anytype) Receiver(Item, @TypeOf(dest.*)) {
    if (Item == End) return {};
    return @ptrCast(dest);
}

fn Receiver(Item: type, D: type) type {
    if (Item == End) return void;
    return *align(@alignOf(D)) opaque {
        const Self = @This();

        pub fn push(self: *align(@alignOf(D)) Self, item: Item) Flow {
            const dest: *D = @ptrCast(self);
            return dest.*.push(item);
        }
    };
}

fn validate(Spec: type, In: type) void {
    comptime {
        if (@typeInfo(Spec) != .@"struct" or !@hasDecl(Spec, "push") or @typeInfo(@TypeOf(Spec.push)) != .@"fn")
            @compileError("stream expects a struct with pub fn push(self, item: Input, dest) Flow");
        if (!@hasDecl(Spec, "Output") or @TypeOf(Spec.Output) != type)
            @compileError("stream needs pub const Output. Use End for a sink");

        if (@hasDecl(Spec, "flush") and !@hasDecl(Spec, "finish"))
            @compileError("rename flush(self, dest) to finish(self, dest)");
        if (@hasDecl(Spec, "finish")) {
            if (@typeInfo(@TypeOf(Spec.finish)) != .@"fn" or @typeInfo(@TypeOf(Spec.finish)).@"fn".param_types.len != 2)
                @compileError("use finish(self, dest) void");
            const R = @typeInfo(@TypeOf(Spec.finish)).@"fn".return_type;
            if (R != null and R.? != void)
                @compileError("finish must return void. Send failures as items to the next operator");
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
        if (item != In)
            @compileError("expected input " ++ @typeName(item) ++ ", received " ++ @typeName(In) ++ ". Supply the declared input or adapt it first");
    }
}
