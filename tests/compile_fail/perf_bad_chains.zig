const z = @import("zrx");
const perf = z.ext.perf;

test {
    const Op = struct {
        pub const zrx_operator = "custom";
        pub const zrx_meta = .{ .zrx = .{ .subpipes = .{ .get = get } } };
        fn get(_: @This()) struct { @TypeOf(z.pipe(.{z.drain()})) } {
            return .{z.pipe(.{z.drain()})};
        }
        pub fn Stage(_: type, _: type) type {
            return struct {
                pub const Output = z.End;
            };
        }
    };
    const app = z.program(z.range(u32, 0, 3), .{Op{}});
    _ = perf.layout(app, @TypeOf(.{}));
}
