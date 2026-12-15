const zrx = @import("zrx");

const Fake = struct {
    pub const zrx_case = {};
    pub const predicate = null;
    pub const is_otherwise = true;
    pub const Sub = @TypeOf(zrx.pipe(.{zrx.drain()}));

    pipe: Sub,
};

test {
    _ = zrx.route(.{Fake{ .pipe = zrx.pipe(.{zrx.drain()}) }});
}
