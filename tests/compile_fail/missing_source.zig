const z = @import("zrx");
const ex = @import("support.zig");

test {
    try z.app(.{ex.sink}).run(.{});
}
