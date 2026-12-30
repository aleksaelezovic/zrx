//! Small declarations shared by the negative cases.
const z = @import("zrx");
const std = @import("std");

pub const Rows = struct { n: u32 };
pub const Report = struct { n: u32 = 0 };
pub const Config = struct { name: []const u8 };
pub const Queue = struct { // Defaults cannot make a private resource public.
    n: usize = 0,
};
pub const queue = z.value(Queue{});
pub const runtime = z.resources(.{ z.input(std.Io), z.input(*Report) });
pub const worker = z.app(.{ queue, Read(Queue) });

pub fn Read(T: type) type {
    return z.stream(struct {
        const Self = @This();
        pub const Output = z.End;
        dependency: T,
        pub fn push(_: *Self, _: void, _: void) z.Flow {
            return .done;
        }
    });
}

pub fn inc(n: u32) u32 {
    return n + 1;
}

pub const source = z.stream(struct {
    const Self = @This();
    pub const Output = u32;
    pub fn push(_: *Self, _: void, dest: anytype) z.Flow {
        return dest.push(1);
    }
});
pub const sink = z.stream(struct {
    const Self = @This();
    pub const Output = z.End;
    pub fn push(_: *Self, _: u32, _: void) z.Flow {
        return .done;
    }
});
pub const pipeline = z.pipe(.{ source, sink });
