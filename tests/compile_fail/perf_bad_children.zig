const z = @import("zrx");
const perf = z.ext.perf;

test {
    const Op = struct {
        pub const zrx_operator = "custom";
        pub const zrx_meta = .{ .zrx = .{ .subpipes = .{ .get = get } } };
        fn get(_: @This()) u32 {
            return 2;
        }
        pub fn Stage(_: type, _: type) type {
            return void;
        }
    };
    const app = z.program(z.range(u32, 0, 3), .{Op{}});
    _ = @sizeOf(perf.Report(@TypeOf(app)));
}
