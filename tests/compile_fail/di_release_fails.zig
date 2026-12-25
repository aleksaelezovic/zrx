const z = @import("zrx");

fn open() u32 {
    return 7;
}
fn close(_: u32) !void {
    return error.Failed;
}
test {
    _ = z.resource(open, close);
}
