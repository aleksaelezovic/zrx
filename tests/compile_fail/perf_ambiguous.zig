const z = @import("zrx");
const perf = z.ext.perf;

test {
    const app = z.program(z.range(u32, 0, 3), .{ z.take(2), z.take(1), z.drain() });
    const report: perf.Report(@TypeOf(app)) = .{};
    _ = report.stage("take");
}
