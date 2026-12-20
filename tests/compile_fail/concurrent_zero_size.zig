const std = @import("std");
const z = @import("zrx");

fn double(item: u32) u32 {
    return item * 2;
}
fn even(item: u32) bool {
    return item % 2 == 0;
}
fn add(sum: u32, item: u32) u32 {
    return sum + item;
}
fn ignore(_: u32) void {}
fn text(_: u32) []const u8 {
    return "";
}
const Limit = struct { value: u32 };
fn below(limit: Limit, item: u32) bool {
    return item < limit.value;
}
const items = [_]u32{ 1, 2, 3 };

test {
    try z.pipe(.{ z.map(nothing), z.concurrent(2, .{z.drain()}) }).run(z.fromSlice(&items), .{std.testing.io});
}
const Nothing = struct {};
fn nothing(_: u32) Nothing {
    return .{};
}
