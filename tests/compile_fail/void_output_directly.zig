const z = @import("zrx");

test {
    const Pulse = z.stream(struct {
        const Self = @This();
        pub const Output = void;
        pub fn push(_: *Self, _: void, dest: anytype) z.Flow {
            return dest.push({});
        }
    });
    z.pipe(.{Pulse}).run(.{});
}
