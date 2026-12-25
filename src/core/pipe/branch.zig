const pipes = @import("../pipe.zig");
const Pipe = pipes.Pipe;
const Flow = pipes.Flow;

pub fn Branch(In: type, comptime paths: []const Pipe) type {
    const initial = blk: {
        var types: [paths.len]type = undefined;
        for (paths, 0..) |path, i| types[i] = @TypeOf(path.asRoot(In));

        var roots: @Tuple(&types) = undefined;
        for (paths, 0..) |path, i| roots[i] = path.asRoot(In);
        break :blk roots;
    };

    return struct {
        pub const Output: ?type = null;

        roots: @TypeOf(initial) = initial,
        live: [paths.len]bool = @splat(true),

        pub fn push(self: *@This(), item: In, _: anytype) Flow {
            var flow: Flow = .done;
            inline for (&self.roots, &self.live) |*root, *live| {
                if (live.*) {
                    live.* = root.push(item) == .more;
                    if (live.*) flow = .more;
                }
            }
            return flow;
        }

        pub fn finish(self: *@This(), _: anytype) void {
            inline for (&self.roots) |*root| root.finish();
        }
    };
}
