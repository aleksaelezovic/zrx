const zrx = @import("zrx");

const Missing = struct {
    pub const zrx_operator = "missing";
};

test {
    _ = zrx.pipe(.{Missing{}});
}
