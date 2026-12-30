const metadata = @import("metadata.zig");
const di = @import("di.zig");

pub const Flow = enum { more, done };
/// Terminal marker. A void item can still carry an event.
pub const End = opaque {};

pub fn genericStream(comptime make: anytype, comptime args: anytype) type {
    return Stream(make, args, metadata.Metadata(.{}));
}

fn fixed(_: type, Spec: type) type {
    return Spec;
}

pub fn stream(Spec: type) type {
    return Stream(fixed, Spec, metadata.fromSpec(Spec));
}

fn validate(Spec: type, In: type) void {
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
        if (item != In)
            @compileError("expected input " ++ @typeName(item) ++ ", received " ++ @typeName(In) ++ ". Supply the declared input or adapt it first");
    }
}

fn Stream(comptime make: anytype, comptime args: anytype, Meta: type) type {
    return struct {
        pub const params = args;
        pub const meta = Meta.value;

        pub fn of(In: type) type {
            @setEvalBranchQuota(di.quota);
            const Result = make(In, params);

            comptime {
                validate(Result, In);
            }

            return struct {
                pub const Spec = Result;
                pub const Input = In;
                pub const Output = Spec.Output;
                pub const meta = Meta.value;

                pub fn init(deps: anytype, dest: anytype) Instance(Spec, In, @TypeOf(dest)) {
                    return .{ .spec = di.inject(di.Fresh(Spec), deps).value, .dest = dest };
                }
            };
        }

        pub fn withMeta(comptime data: anytype) type {
            return Stream(make, args, metadata.Metadata(data));
        }

        pub const init = Driver(@This()).init;
        pub const run = Driver(@This()).run;
        pub const runOne = Driver(@This()).runOne;
    };
}

pub fn Driver(S: type) type {
    return struct {
        pub fn init(In: type, deps: anytype, dest: anytype) @TypeOf(S.of(In).init(deps, dest)) {
            return S.of(In).init(deps, dest);
        }

        pub fn run(deps: anytype) void {
            runOne(deps, {});
        }

        pub fn runOne(deps: anytype, item: anytype) void {
            const Resolved = S.of(@TypeOf(item));

            comptime {
                if (Resolved.Output != End)
                    @compileError("run still emits " ++ @typeName(Resolved.Output) ++ ". End the pipe with a sink");
            }

            var live = Resolved.init(deps, {});
            _ = live.push(item);
            live.finish();
        }
    };
}

// Keep metadata out of the live type. Two labels on the same stream
// produce the same state and destination type.
fn Instance(Spec: type, Input: type, D: type) type {
    const Output = Spec.Output;

    comptime {
        if (Output == End and D != void)
            @compileError("a terminated pipe takes {} as its destination");
        if (Output != End and @typeInfo(D) != .pointer and
            !(@typeInfo(D) == .@"struct" and @hasDecl(D, "push")))
            @compileError("init expects a destination with push");
    }

    return struct {
        spec: Spec,
        dest: D,

        pub fn push(self: *@This(), item: Input) Flow {
            return self.spec.push(item, receiver(Output, &self.dest));
        }

        pub fn finish(self: *@This()) void {
            if (@hasDecl(Spec, "flush")) self.spec.flush(receiver(Output, &self.dest));
        }
    };
}

// Borrowed only for the current call. A spec can push its declared output,
// but cannot inspect the next stage's dependencies or finish it prematurely.
pub fn receiver(Item: type, dest: anytype) Receiver(Item, @TypeOf(dest.*)) {
    if (Item == End) return {};
    return @ptrCast(dest);
}

fn Receiver(Item: type, D: type) type {
    if (Item == End) return void;
    return *align(@alignOf(D)) opaque {
        pub fn push(self: *align(@alignOf(D)) @This(), item: Item) Flow {
            const dest: *D = @ptrCast(self);
            return dest.*.push(item);
        }
    };
}
