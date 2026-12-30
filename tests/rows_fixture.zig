const std = @import("std");
const z = @import("zrx");

pub const Rows = struct { items: []const u32 };
pub const Report = struct { total: u32 = 0, writes: usize = 0, finishes: usize = 0 };

pub const pipeline = z.pipe(.{
    fromRows(),
    z.fold(0, plus),
    save(),
}).withMeta(.{ .app = .{ .name = "total" } });

pub const base = z.app(.{ z.input(Rows), pipeline });
const runtime = z.resources(.{ z.resource(processIo, null), z.input(std.process.Init) });
pub const job = z.app(.{ runtime, z.input(*Report), base });

fn processIo(init: std.process.Init) std.Io {
    return init.io;
}

pub fn fromRows() type {
    return z.stream(struct {
        const Self = @This();
        pub const Output = u32;
        rows: *const Rows,
        io: std.Io,

        fn read(rows: *const Rows) []const u32 {
            return rows.items;
        }

        pub fn push(self: *Self, _: void, dest: anytype) z.Flow {
            // Exercise the lifetime of an Io operation. Only the caller pushes.
            var result = self.io.async(read, .{self.rows});
            for (result.await(self.io)) |item| {
                if (dest.push(item) == .done) return .done;
            }
            return .more;
        }
    });
}

pub fn plus(a: u32, b: u32) u32 {
    return a + b;
}

pub fn save() type {
    return z.stream(struct {
        const Self = @This();
        pub const Output = z.End;
        report: *Report,

        pub fn push(self: *Self, item: u32, _: void) z.Flow {
            self.report.total = item;
            self.report.writes += 1;
            return .more;
        }

        pub fn finish(self: *Self, _: void) void {
            self.report.finishes += 1;
        }
    });
}
