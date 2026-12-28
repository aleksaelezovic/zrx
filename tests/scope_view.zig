const z = @import("zrx_test").zrx;
const std = @import("std");
test "using and its nested child restore scope on push and flush" {
    const H = struct {
        var opened: usize = 0;
        var released: usize = 0;
        var log: [4]u32 = undefined;
        var n: usize = 0;
        fn make(outer: u32) u16 {
            opened += 1;
            return @intCast(outer + 1);
        }
        fn drop(_: u16) void {
            released += 1;
        }
        const Local = struct {
            pub fn push(ctx: anytype, x: u32) z.Flow {
                return ctx.dest.push(ctx.deps.get(u32) + ctx.deps.get(u16) + x);
            }
            pub fn flush(ctx: anytype) void {
                _ = ctx.dest.push(ctx.deps.get(u32));
            }
        };
        const After = struct {
            pub fn push(ctx: anytype, x: u32) z.Flow {
                log[n] = ctx.deps.get(u32) * 100 + x;
                n += 1;
                return .more;
            }
        };
        const Seed = struct {
            pub fn push(ctx: anytype, x: u32) z.Flow {
                return ctx.dest.push(x);
            }
            pub fn flush(ctx: anytype) void {
                _ = ctx.dest.push(ctx.deps.get(u32));
            }
        };
    };
    const Inner = z.provide(.{z.value(@as(u32, 20))}, z.Stream(H.Local));
    const Each = z.using(.{z.resource(H.make, H.drop)}, Inner);
    const Probe = z.using(.{}, z.forEach(struct {
        fn save(_: u8) void {}
    }.save));
    var a = Probe.init(.empty);
    var env = .{@as(u32, 2)};
    var b = Probe.init(z.Deps.empty.extend(&env));
    const A = @TypeOf(a.open() catch unreachable);
    const B = @TypeOf(b.open() catch unreachable);
    try std.testing.expect(@FieldType(A, "input") == @FieldType(B, "input"));
    try std.testing.expectEqual(0, @sizeOf(@FieldType(A, "input")));
    const App = z.provide(.{z.value(@as(u32, 10))}, z.pipe(.{ z.Stream(H.Seed), z.pipe(.{Each}), z.Stream(H.After) }));
    var owner = App.init(.empty);
    try std.testing.expectEqual(0, @sizeOf(@FieldType(@TypeOf(owner.open() catch unreachable), "input")));
    var h = try owner.open();
    try std.testing.expectEqual(0, H.opened);
    _ = h.push(@as(u32, 1));
    h.close();
    try std.testing.expectEqualSlices(u32, &.{ 1032, 1020, 1041, 1020 }, &H.log);
    try std.testing.expect(H.opened == 2 and H.released == 2);
}
