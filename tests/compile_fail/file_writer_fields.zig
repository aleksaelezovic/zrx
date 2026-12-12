const zrx = @import("zrx");

const Output = struct { writer: *@import("std").Io.Writer, id: u8 };

test {
    _ = zrx.ext.fs.fileWriter(Output, "unused", 64, .{});
}
