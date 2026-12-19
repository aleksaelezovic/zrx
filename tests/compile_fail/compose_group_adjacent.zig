const z = @import("zrx");
const itself = z.ext.collections.itself;

test {
    _ = z.compose(.{ .{ itself, itself }, .{ itself, itself }, z.ext.math.sum });
}
