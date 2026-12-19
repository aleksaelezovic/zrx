const z = @import("zrx");
const itself = z.ext.collections.itself;

test {
    _ = z.compose(.{.{ itself, itself }});
}
