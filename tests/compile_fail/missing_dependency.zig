const z = @import("zrx");
const ex = @import("support.zig");

test {
    const F = struct {
        fn add(offset: u16, x: u32) u32 {
            return offset + x;
        }
    };
    z.pipe(.{ z.map(F.add), ex.sink }).runOne(.{}, @as(u32, 1));
}
