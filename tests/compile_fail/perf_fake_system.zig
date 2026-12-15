const z = @import("zrx");

test {
    const inner = z.program(z.range(u32, 0, 1), .{z.drain()});
    const Fake = struct {
        pub const zrx_program = {};
        programs: @TypeOf(.{inner}),
    };
    _ = @sizeOf(z.ext.perf.Report(Fake));
}
