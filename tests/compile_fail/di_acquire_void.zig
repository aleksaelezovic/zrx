const z = @import("zrx");

fn open() void {}
fn close(_: void) void {}
test {
    _ = z.resource(open, close);
}
