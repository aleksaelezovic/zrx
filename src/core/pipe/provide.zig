const assert = @import("../assert.zig");
const di = @import("../di.zig");
const pipes = @import("../pipe.zig");
const sources = @import("../source.zig");
const pipe_sequence = @import("sequence.zig");
const Operator = pipes.Operator;

/// Supply runtime dependencies to a program. A nested provide is part of
/// the comptime pipe and can inherit runtime dependencies from its parent.
pub fn provide(args: anytype, comptime sub: anytype) Provide(@TypeOf(args), pipe_sequence.asOperator(sub)) {
    return .{ .args = args };
}

const Mark = struct {};

pub fn isProvided(T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "zrx_provide") and @TypeOf(T.zrx_provide) == Mark;
}

/// A program stores runtime arguments. Its pipe is fixed at compile time.
fn Provide(Args: type, comptime sub: Operator) type {
    return struct {
        const Self = @This();
        pub const zrx_provide: Mark = .{};
        pub const inner = sub;

        args: Args,

        pub fn run(self: *const Self, input: anytype) !void {
            const Source = @TypeOf(input);
            comptime assert.source(Source);
            var scope = try di.acquire(self.*);
            defer scope.release();

            var instance = inner.init(Source.Item, &scope, pipes.End{});
            defer instance.deinit();
            sources.run(input, &scope, &instance);
        }
    };
}

pub fn Config(comptime deps: anytype, comptime sub: anytype) type {
    return struct {
        pub const args = deps;
        pub const inner = pipe_sequence.asOperator(sub);
    };
}
