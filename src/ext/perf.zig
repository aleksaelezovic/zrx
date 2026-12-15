//! Static layout of the original program and opt-in flow counts.
//! The two reports share a declaration order. Only layout needs bindings.
const std = @import("std");
const z = @import("../root.zig");
const tree = @import("perf/tree.zig");
const flow = @import("perf/flow.zig");

pub const Stage = tree.Stage;
pub const Layout = tree.Layout;
pub const Sample = flow.Sample;

/// Specialize without running handlers or acquiring resources.
pub inline fn layout(app: anytype, comptime Bindings: type) Layout {
    @setEvalBranchQuota(z.di.quota);
    return comptime tree.describe(@TypeOf(app), z.meta.specialize(@TypeOf(app), Bindings));
}

/// A declaration can have many runtime instances. Keep type layout out
/// of this table, since the bindings for a measured run are supplied later.
const Site = struct {
    program: usize,
    node: ?usize,
    name: []const u8,
    path: []const u8,
    end: usize,
    next: ?usize,
};

/// Storage for one run. Pass its address to the measured program.
pub fn Report(comptime App: type) type {
    @setEvalBranchQuota(z.di.quota);
    const shape = tree.describe(App, null);
    return struct {
        const Self = @This();
        pub const sites = blk: {
            @setEvalBranchQuota(z.di.quota);
            var result: [shape.stages.len]Site = undefined;
            for (&result, shape.stages) |*site, s| site.* = .{
                .program = s.program,
                .node = s.node,
                .name = s.name,
                .path = s.path,
                .end = s.end,
                .next = s.next,
            };
            break :blk result;
        };
        samples: [sites.len]Sample = @splat(.{}),

        pub fn indices(comptime name: []const u8) []const usize {
            return comptime shape.indices(name);
        }

        pub fn stage(self: *const Self, comptime name: []const u8) Sample {
            return self.samples[comptime shape.index(name)];
        }

        /// Call after run. A failed run can leave local counts unpublished.
        /// Record its outcome separately from the status of the counters.
        pub fn write(self: *const Self, writer: *std.Io.Writer, outcome: enum { succeeded, failed }) !void {
            @setEvalBranchQuota(z.di.quota);
            var partial = false;
            for (self.samples) |s| if (s.started != s.finished) {
                partial = true;
                break;
            };
            try writer.print("{{\"version\":1,\"kind\":\"flow\",\"outcome\":\"{s}\",\"partial\":{},\"stages\":[", .{ @tagName(outcome), partial });
            inline for (sites, self.samples, 0..) |site, sample, i| {
                if (i != 0) try writer.writeByte(',');
                // A direct successor has just one incoming edge in this pipe.
                // Skip joins, narrowed slices and incomplete counters.
                const next_pushes: ?usize = if (site.next) |next| blk: {
                    const successor = self.samples[next];
                    if (partial or sample.narrowed != 0 or successor.narrowed != 0) break :blk null;
                    break :blk successor.pushes;
                } else null;
                try std.json.Stringify.value(.{
                    .program = site.program,
                    .node = site.node,
                    .path = site.path,
                    .name = site.name,
                    .sample = sample,
                    .next_pushes = next_pushes,
                }, .{}, writer);
            }
            try writer.writeAll("]}\n");
        }
    };
}

/// Return a regular zrx program or system with a count before each operator.
/// The caller owns the report and uses the ordinary run boundary.
pub fn measured(app: anytype) flow.Measured(Report(@TypeOf(app)), 0, @TypeOf(app)) {
    return flow.measure(Report(@TypeOf(app)), 0, app);
}
