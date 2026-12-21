const z = @import("zrx");

fn fail(_: u32) error{Failed}!bool {
    return error.Failed;
}

test {
    try z.pipe(.{ z.filter(fail), z.drain() }).run(z.fromSlice(&[_]u32{1}), .{});
}
