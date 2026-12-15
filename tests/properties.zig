const std = @import("std");
const z = @import("zrx");
const support = @import("support.zig");
const every = z.testing.every;
const fuzz = z.testing.fuzz;

const Change = union(enum) { reserve: u4, restock: u4 };
const Input = struct { stock: u4, change: Change };

const Inventory = struct {
    pub const zrx_handler = {};
    pub const zrx_meta = .{ .inventory = .{ .law = checkTransition } };

    pub fn call(_: anytype, args: anytype) u4 {
        const stock = args[0];
        return switch (args[1]) {
            .reserve => |n| if (n <= stock) stock - n else stock,
            .restock => |n| stock +| n,
        };
    }
};

fn checkTransition(input: Input) !void {
    // The reference model uses a wider signed type. Each case gets fresh state.
    const next: i16 = switch (input.change) {
        .reserve => |n| @as(i16, input.stock) - n,
        .restock => |n| @as(i16, input.stock) + n,
    };
    const expected: u4 = if (next < 0) input.stock else @intCast(@min(next, 15));
    var out: support.Recorder(u4) = .{};
    z.program(z.fromValue(input.change), .{
        z.scan(input.stock, Inventory),
        z.forEach(support.record(u4)),
    }).run(.{&out});
    try out.expect(&.{expected});
}

const Seen = struct {
    inputs: [512]bool = @splat(false),

    fn note(self: *Seen, input: Input) !void {
        const offset: usize = switch (input.change) {
            .reserve => |n| n,
            .restock => |n| 16 + @as(usize, n),
        };
        const i = @as(usize, input.stock) * 32 + offset;
        try std.testing.expect(!self.inputs[i]);
        self.inputs[i] = true;
    }
};

test "every stock transition exactly once" {
    var seen: Seen = .{};
    try support.run(z.program(every(Input), .{ z.tap(Seen.note), z.forEach(Inventory.zrx_meta.inventory.law) }), .{&seen});
    for (seen.inputs) |present| try std.testing.expect(present);
}

test "fuzz the same stock law with one fresh run per Smith" {
    try std.testing.fuzz({}, struct {
        fn check(_: void, smith: *std.testing.Smith) !void {
            try support.run(z.program(fuzz(Input), .{z.forEach(Inventory.zrx_meta.inventory.law)}), .{smith});
        }
    }.check, .{});
}

fn checkPrefix(bytes: []const u8, limit: usize) !void {
    var out: support.Recorder(u8) = .{};
    z.program(z.fromSlice(bytes), .{ z.batch(3), z.flatten(), z.take(limit), z.forEach(support.record(u8)) }).run(.{&out});
    try out.expect(bytes[0..@min(bytes.len, limit)]);
}

const Prefix = struct { bits: [5]u1, count: u3 };
fn binaryPrefixes(input: Prefix) !void {
    var bytes: [5]u8 = undefined;
    for (input.bits, 0..) |bit, i| bytes[i] = bit;
    for (0..bytes.len + 1) |len| try checkPrefix(bytes[0..len], input.count);
}

test "every binary prefix through length five and every u3 count" {
    try support.run(z.program(every(Prefix), .{z.forEach(binaryPrefixes)}), .{});
}

test "signed endpoints, sparse enums, early stop on a large domain" {
    var signed: support.Recorder(i2) = .{};
    z.program(every(i2), .{z.forEach(support.record(i2))}).run(.{&signed});
    try signed.expect(&.{ -2, -1, 0, 1 });
    const Mode = enum(u8) { a = 5, b = 10 };
    var modes: support.Recorder(Mode) = .{};
    z.program(every(Mode), .{z.forEach(support.record(Mode))}).run(.{&modes});
    try modes.expect(&.{ .a, .b });
    var first: support.Recorder(u20) = .{};
    z.program(every(u20), .{ z.take(2), z.forEach(support.record(u20)) }).run(.{&first});
    try first.expect(&.{ 0, 1 });
}

test "every emits one empty array even when the element domain exceeds usize" {
    var out: support.Recorder([0]u64) = .{};
    z.program(every([0]u64), .{z.forEach(support.record([0]u64))}).run(.{&out});
    try out.expect(&.{.{}});
}
