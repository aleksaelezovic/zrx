const std = @import("std");
const assert = @import("../assert.zig");
const utils = @import("../utils.zig");
const pipes = @import("../pipe.zig");
const forks = @import("fork_join.zig");
const Pipe = pipes.Pipe;
const Flow = pipes.Flow;

/// Visit open paths in order. Named paths preserve their identity on output.
pub fn branch(comptime paths: anytype) Pipe {
    comptime assert.branch(@TypeOf(paths));

    const info = @typeInfo(@TypeOf(paths)).@"struct";
    var children: [info.field_types.len]Pipe = undefined;
    inline for (info.field_names, 0..) |name, i| children[i] = utils.asPipe(@field(paths, name));
    const list = children;
    return forks.forkJoin(&list, Broadcast(if (info.is_tuple) &.{} else info.field_names));
}

fn Broadcast(comptime labels: []const [:0]const u8) type {
    return struct {
        pub const starts_workers = false;
        pub const names = labels;

        pub fn Instance(_: type) type {
            return @This();
        }

        pub fn init(_: anytype) @This() {
            return .{};
        }

        pub fn Output(comptime stages: []const type) ?type {
            if (names.len == 0) return forks.commonOutput(stages, assert.branchOutput);
            return Tagged(names, stages);
        }

        pub fn push(_: @This(), item: anytype, out: anytype) Flow {
            var flow: Flow = .done;
            inline for (0..@TypeOf(out).len) |i| {
                if (out.send(i, item) == .more) flow = .more;
                if (out.closed()) return .done;
            }
            return flow;
        }
    };
}

fn Tagged(comptime names: []const [:0]const u8, comptime types: []const type) type {
    var payloads: [names.len]type = undefined;
    for (names, types, 0..) |name, Child, i| payloads[i] = assert.emitting(name, Child.Output);
    const Tag = std.math.IntFittingRange(0, names.len - 1);
    const Which = @Enum(Tag, .exhaustive, names, &std.simd.iota(Tag, names.len));
    return @Union(.auto, Which, names, &payloads, &@splat(.{}));
}
