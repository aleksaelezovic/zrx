const z = @import("zrx");
const p = z.ext.proof;
const math = z.ext.math;

test {
    _ = p.fits(math.checked.add(1));
}
