const z = @import("zrx");
const std = @import("std");
const t = std.testing;

fn sum(a: u32, b: u32) u32 {
    return a + b;
}
const Log = struct {
    const Self = @This();
    values: [8]u32 = @splat(0),
    len: usize = 0,
    pub fn push(self: *Self, n: u32) z.Flow {
        self.values[self.len] = n;
        self.len += 1;
        return .more;
    }
    fn items(self: *const Self) []const u32 {
        return self.values[0..self.len];
    }
};

test "two producers share a fold and the caller finishes it once" {
    var out: Log = .{};
    var tail = z.fold(0, sum).of(u32).init(.{}, &out);
    const Producer = z.pipe(.{ z.fold(0, sum), z.fold(0, sum) });
    var left = Producer.of(u32).init(.{}, &tail);
    var right = Producer.of(u32).init(.{}, &tail);

    _ = left.push(3);
    left.finish();
    try t.expectEqual(0, out.len);
    _ = right.push(7);
    right.finish();
    try t.expectEqual(0, out.len);
    tail.finish();
    try t.expectEqualSlices(u32, &.{10}, out.items());
}

test "each child gets fresh state and its config comes from dependencies" {
    const Config = struct { value: u32 = 999 };
    const Counter = struct {
        const Self = @This();
        pub const Output = u32;
        config: Config,
        value: u32 = 0,
        pub fn childState(_: anytype) Self {
            @compileError("no magic method names");
        }
        pub fn push(self: *Self, n: u32, dest: anytype) z.Flow {
            self.value += self.config.value;
            return dest.push(n + self.value);
        }
    };
    const c = z.stream(Counter);
    const pair = z.pipe(.{ c, c });
    const P = z.pipe(.{ pair, pair });
    const deps = .{Config{ .value = 2 }};
    var log: Log = .{};
    var live = P.of(u32).init(deps, &log);
    _ = live.push(1);
    _ = live.push(1);
    live.finish();
    try t.expectEqualSlices(u32, &.{ 9, 17 }, log.items());
    try t.expectEqual(@sizeOf(Counter) * 4 + @sizeOf(*Log), @sizeOf(@TypeOf(live)));
}

test "nested child sees only a push destination and emits at finish" {
    const Child = struct {
        const Self = @This();
        pub const Output = u32;
        pub fn push(_: *Self, n: u32, dest: anytype) z.Flow {
            const R = @typeInfo(@TypeOf(dest)).pointer.child;

            comptime {
                if (@hasDecl(R, "finish") or @hasDecl(R, "flush")) @compileError("exposed lifecycle");
            }

            return dest.push(n);
        }
        pub fn finish(_: *Self, dest: anytype) void {
            _ = dest.push(4);
        }
    };
    const p = z.pipe(.{ z.pipe(.{ z.stream(Child), z.fold(0, sum) }), z.stream(Child), z.fold(0, sum) });
    var log: Log = .{};
    var live = p.of(u32).init(.{}, &log);
    _ = live.push(1);
    live.finish();
    try t.expectEqualSlices(u32, &.{9}, log.items());
}

test "a supplied spec provides both child state and a nested dependency" {
    const A = struct {
        const Self = @This();
        pub const Output = u32;
        value: u32 = 1,
        pub fn push(self: *Self, n: u32, dest: anytype) z.Flow {
            return dest.push(n + self.value);
        }
    };
    const B = struct {
        const Self = @This();
        pub const Output = u32;
        data: A,
        pub fn push(self: *Self, n: u32, dest: anytype) z.Flow {
            return dest.push(n + self.data.value);
        }
    };
    const p = z.pipe(.{ z.stream(A), z.stream(B) });
    try t.expectEqual(A, @FieldType(p.of(u32).Spec, "first"));
    var out: Log = .{};
    var live = p.of(u32).init(.{A{ .value = 20 }}, &out);
    _ = live.push(0);
    live.finish();
    try t.expectEqualSlices(u32, &.{40}, out.items());
}
