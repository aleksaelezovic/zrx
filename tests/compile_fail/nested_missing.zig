const z = @import("zrx");
const ex = @import("support.zig");

test {
    const Service = struct { config: ex.Config };
    _ = z.inject(Service, .{});
}
