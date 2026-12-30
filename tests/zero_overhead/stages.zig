//! Test-only specs for exercising the public stream contract.
const z = @import("zrx");

pub const store = z.stream(struct {
    const Self = @This();
    pub const Output = z.End;
    out: *u64,

    pub fn push(self: *Self, n: u64, _: void) z.Flow {
        self.out.* = n;
        return .done;
    }
});

pub fn take(T: type, comptime count: usize) type {
    return z.stream(struct {
        const Self = @This();
        pub const Output = T;
        left: usize = count,

        pub fn push(self: *Self, x: T, dest: anytype) z.Flow {
            if (self.left == 0) return .done;
            self.left -= 1;
            if (dest.push(x) == .done) return .done;
            return if (self.left == 0) .done else .more;
        }
    });
}

pub fn skip(comptime count: usize) type {
    return z.stream(struct {
        const Self = @This();
        pub const Output = u32;
        left: usize = count,

        pub fn push(self: *Self, x: u32, dest: anytype) z.Flow {
            const skipping = self.left != 0;
            self.left -|= 1;
            return if (skipping) .more else dest.push(x);
        }
    });
}

pub fn scan(comptime seed: u64) type {
    return z.stream(struct {
        const Self = @This();
        pub const Output = u64;
        n: u64 = seed,

        pub fn push(self: *Self, x: u32, dest: anytype) z.Flow {
            self.n +%= x;
            return dest.push(self.n);
        }
    });
}

pub fn Block(comptime capacity: usize) type {
    return struct {
        const Self = @This();
        items: [capacity]u32 = undefined,
        len: usize = 0,

        pub fn slice(self: *const Self) []const u32 {
            return self.items[0..self.len];
        }
    };
}

pub fn batch(comptime capacity: usize) type {
    return z.stream(struct {
        const Self = @This();
        pub const Output = Block(capacity);
        items: [capacity]u32 = undefined,
        len: @import("std").math.IntFittingRange(0, capacity) = 0,

        pub fn push(self: *Self, x: u32, dest: anytype) z.Flow {
            // As in minimal-context, index small blocks with constants so
            // the optimizer can keep individual items in registers.
            if (capacity <= 8) {
                inline for (0..capacity) |i| if (self.len == i) return self.append(i, x, dest);
                unreachable;
            }
            return self.append(self.len, x, dest);
        }

        fn append(self: *Self, i: usize, x: u32, dest: anytype) z.Flow {
            self.items[i] = x;
            if (i + 1 < capacity) {
                self.len = @intCast(i + 1);
                return .more;
            }
            self.len = 0;
            return dest.push(.{ .items = self.items, .len = capacity });
        }

        pub fn finish(self: *Self, dest: anytype) void {
            if (self.len != 0) _ = dest.push(.{ .items = self.items, .len = self.len });
        }
    });
}

// The slice is valid for this synchronous push only.
pub fn unpack(comptime capacity: usize) type {
    return z.stream(struct {
        const Self = @This();
        pub const Output = []const u32;
        pub fn push(_: *Self, group: Block(capacity), dest: anytype) z.Flow {
            return dest.push(group.slice());
        }
    });
}
