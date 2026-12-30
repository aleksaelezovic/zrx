const z = @import("zrx");

test {
    const simple = z.stream(struct {
        pub const Output = z.End;
        pub fn push(_: *@This(), _: void, _: void) z.Flow {
            return .done;
        }
    });
    try z.app(.{ simple, simple }).run(.{});
}
