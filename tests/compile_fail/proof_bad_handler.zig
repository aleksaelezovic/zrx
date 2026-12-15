const z = @import("zrx");
const p = z.ext.proof;

test {
    _ = p.fits(z.field(.amount));
}
