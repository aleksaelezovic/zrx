const z = @import("zrx");
const perf = z.ext.perf;

test {
    const Custom = struct {
        pub const zrx_program = {};
        pub fn run(_: @This(), _: anytype) void {}
    };
    _ = perf.layout(z.system(.{Custom{}}), @TypeOf(.{}));
}
