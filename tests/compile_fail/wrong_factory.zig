const z = @import("zrx");
const ex = @import("support.zig");
test {
    const Factory = struct {
        fn make(_: type) type {
            return ex.sink;
        }
    };
    _ = z.genericStream(null, Factory.make, .{}).of(u8);
}
