const zrx = @import("zrx");

fn read(p: *align(1:3:2) const u3) u3 {
    return p.*;
}

test {
    _ = zrx.di.Result("map", read, &.{*align(1:2:2) u3});
}
