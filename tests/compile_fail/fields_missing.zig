const z = @import("zrx");
const Person = struct { name: []const u8 };
const Entry = struct { id: u32, person: Person };

test {
    const row = z.fields(.{ .id, .{ .person, .age } });
    _ = z.di.Result("map", row, &.{Entry});
}
