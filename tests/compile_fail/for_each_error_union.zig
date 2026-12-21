const z = @import("zrx");

fn fail(_: u32) error{Failed}!void {
    return error.Failed;
}

test {
    try z.forEach(fail).run(z.fromSlice(&[_]u32{1}), .{});
}
