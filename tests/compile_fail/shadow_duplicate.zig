const z = @import("zrx");
const ex = @import("support.zig");

test {
    const child = z.app(.{ ex.queue, z.resources(.{ex.queue}), ex.Read(ex.Queue) });
    _ = child;
}
