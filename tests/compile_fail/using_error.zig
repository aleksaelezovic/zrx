const z = @import("zrx");

fn open() error{Busy}!u32 {
    return error.Busy;
}
fn close(_: u32) void {}
fn save(_: u8) void {}

test {
    const p = z.using(.{z.resource(open, close)}, z.forEach(save));
    try z.provide(.{}, p).run(z.fromSlice("x"));
}
