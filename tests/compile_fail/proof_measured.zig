const z = @import("zrx");
const perf = z.ext.perf;

test {
    const app = z.program(z.fromValue(@as(u8, 42)), .{
        z.filter(z.ge(5)),
        z.ext.proof.assert(z.ge(10)),
        z.drain(),
    });
    var counts: perf.Report(@TypeOf(app)) = .{};
    perf.measured(app).run(.{&counts});
}
