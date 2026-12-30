const z = @import("zrx");
const std = @import("std");
const t = std.testing;

fn sum(a: u32, b: u32) u32 {
    return a + b;
}
const Log = struct {
    values: [8]u32 = @splat(0),
    len: usize = 0,
    pub fn push(self: *@This(), n: u32) z.Flow {
        self.values[self.len] = n;
        self.len += 1;
        return .more;
    }
    fn items(self: *const @This()) []const u32 {
        return self.values[0..self.len];
    }
};

test "two producers share a fold and the caller finishes it once" {
    var out: Log = .{};
    var tail = z.fold(0, sum).init(u32, .{}, &out);
    const Producer = z.pipe(.{ z.fold(0, sum), z.fold(0, sum) });
    var left = Producer.init(u32, .{}, &tail);
    var right = Producer.init(u32, .{}, &tail);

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
        pub const Output = u32;
        config: Config,
        value: u32 = 0,
        pub fn childState(_: anytype) @This() {
            @compileError("no magic method names");
        }
        pub fn push(self: *@This(), n: u32, dest: anytype) z.Flow {
            self.value += self.config.value;
            return dest.push(n + self.value);
        }
    };
    const c = z.stream(Counter);
    const pair = z.pipe(.{ c, c });
    const P = z.pipe(.{ pair, pair });
    const deps = .{ Config{ .value = 2 }, Counter{ .config = .{ .value = 47 }, .value = 100 } };
    var log: Log = .{};
    var live = P.init(u32, deps, &log);
    _ = live.push(1);
    _ = live.push(1);
    live.finish();
    try t.expectEqualSlices(u32, &.{ 9, 17 }, log.items());
    try t.expectEqual(@sizeOf(Counter) * 4 + @sizeOf(*Log), @sizeOf(@TypeOf(live)));
}

test "nested child sees only a push destination and emits on flush" {
    const Child = struct {
        pub const Output = u32;
        pub fn push(_: *@This(), n: u32, dest: anytype) z.Flow {
            const R = @typeInfo(@TypeOf(dest)).pointer.child;

            comptime {
                if (@hasDecl(R, "finish") or @hasDecl(R, "flush")) @compileError("exposed lifecycle");
            }

            return dest.push(n);
        }
        pub fn flush(_: *@This(), dest: anytype) void {
            _ = dest.push(4);
        }
    };
    const p = z.pipe(.{ z.pipe(.{ z.stream(Child), z.fold(0, sum) }), z.stream(Child), z.fold(0, sum) });
    var log: Log = .{};
    var live = p.init(u32, .{}, &log);
    _ = live.push(1);
    live.finish();
    try t.expectEqualSlices(u32, &.{9}, log.items());
}

test "a spec supplied as a dependency is available as data but never replaces child state" {
    const A = struct {
        pub const Output = u32;
        value: u32 = 1,
        pub fn push(self: *@This(), n: u32, dest: anytype) z.Flow {
            return dest.push(n + self.value);
        }
    };
    const B = struct {
        pub const Output = u32;
        data: A,
        pub fn push(self: *@This(), n: u32, dest: anytype) z.Flow {
            return dest.push(n + self.data.value);
        }
    };
    const p = z.pipe(.{ z.stream(A), z.stream(B) });
    const Wrapped = @FieldType(p.of(u32).Spec, "first");
    var out: Log = .{};
    var live = p.init(u32, .{ A{ .value = 20 }, Wrapped{ .value = .{ .value = 100 } } }, &out);
    _ = live.push(0);
    live.finish();
    try t.expectEqualSlices(u32, &.{21}, out.items());
}
