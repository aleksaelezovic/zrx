const z = @import("zrx");

test {
    const Pulse = z.stream(struct {
        pub const Output = void;
        pub fn push(_: *@This(), _: void, dest: anytype) z.Flow {
            return dest.push({});
        }
    });
    z.pipe(.{Pulse}).run(.{});
}
