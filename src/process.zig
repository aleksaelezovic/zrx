//! Only programs that register process.init need the process-wide slot.
const std = @import("std");
const di = @import("core/di.zig");
const pipes = @import("core/pipe.zig");
const Init = std.process.Init;

var current: ?Init = null;

/// A handwritten main using process.init must call install once before
/// starting any streams or workers. Defer uninstall until they have all
/// finished. z.main does both automatically.
pub fn install(context: Init) void {
    std.debug.assert(current == null);
    current = context;
}

pub fn uninstall() void {
    current = null;
}

fn acquire() !Init {
    return current orelse error.MissingProcessInit;
}

fn getIo(context: Init) std.Io {
    return context.io;
}

fn getAllocator(context: Init) std.mem.Allocator {
    return context.gpa;
}

// Zig owns these resources. An individual scope only borrows them.
fn noop(_: anytype) void {}

pub const init = di.resource(acquire, noop);
pub const io = di.resource(getIo, noop);
pub const allocator = di.resource(getAllocator, noop);

fn Entry(comptime app: pipes.Operator) type {
    return if (di.Root(app).contains(@TypeOf(init))) fn (Init) anyerror!void else fn () anyerror!void;
}

/// Export with pub const main = z.main(app, source).
pub fn main(comptime app: pipes.Operator, comptime source: anytype) Entry(app) {
    const Root = struct {
        fn plain() anyerror!void {
            try pipes.run(app, source);
        }

        fn juicy(context: Init) anyerror!void {
            install(context);
            defer uninstall();
            try pipes.run(app, source);
        }
    };
    return if (Entry(app) == @TypeOf(Root.plain)) Root.plain else Root.juicy;
}
