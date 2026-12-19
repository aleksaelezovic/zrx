const z = @import("zrx");
const itself = z.ext.collections.itself;

fn add(state: u64, amount: u32) u64 {
    return state + amount;
}

test {
    const total = z.compose(.{ .{ itself, itself }, add });
    z.program(z.fromValue(@as(u32, 1)), .{ z.fold(@as(u32, 0), total), z.drain() }).run(.{});
}
