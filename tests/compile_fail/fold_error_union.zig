const z = @import("zrx");

fn fail(_: u32, _: u32) error{Failed}!u32 {
    return error.Failed;
}

test {
    try z.pipe(.{ z.fold(0, fail), z.drain() }).run(z.fromSlice(&[_]u32{1}), .{});
}
