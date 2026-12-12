const zrx = @import("zrx");

test {
    var bytes = "7".*;
    const input: []volatile u8 = &bytes;
    zrx.program(zrx.fromValue(input), .{ zrx.filter(zrx.ext.pattern.digit), zrx.drain() }).run(.{});
}
