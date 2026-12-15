const z = @import("zrx");
const perf = z.ext.perf;

test {
    const app = z.program(z.range(u32, 0, 3), .{z.drain()});
    perf.measured(app).run(.{});
}
