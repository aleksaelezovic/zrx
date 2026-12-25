const z = @import("zrx");

const Item = error{Err}!u32;
fn failed(x: Item) bool {
    _ = x catch return true;
    return false;
}
fn recover(x: Item) u32 {
    return x catch 0;
}

test {
    _ = z.route(.{z.when(failed, z.map(recover))}).Instance(Item, @TypeOf(z.empty_di), z.End);
}
