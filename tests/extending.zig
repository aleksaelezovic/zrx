//! The public contracts for operators, sources and handlers written outside
//! the library. The operator below is the one shown in docs/guide.md.
const std = @import("std");
const zrx = @import("zrx");
const support = @import("support.zig");

const pipe = zrx.pipe;
const program = zrx.program;
const range = zrx.range;
const map = zrx.map;
const filter = zrx.filter;
const take = zrx.take;
const forEach = zrx.forEach;

const Numbers = support.Recorder(u32);
const record = support.record(u32);

// --- an operator ------------------------------------------------------------

pub fn counted() Counted {
    return .{};
}

const Counted = struct {
    pub const zrx_operator = "counted";

    pub fn Stage(comptime Env: type, comptime In: type) type {
        if (!zrx.di.has(Env, *usize)) @compileError("counted: needs a `*usize` dependency");
        return struct {
            pub const Output = In;

            count: *usize,

            pub fn init(self: *@This(), _: *const Counted, env: Env) void {
                self.count = zrx.di.get(env, *usize);
            }

            pub fn push(self: *@This(), item: In, down: anytype) !zrx.Flow {
                self.count.* += 1;
                return down.push(item);
            }
        };
    }
};

test "a custom operator composes with the built-in ones" {
    var seen: Numbers = .{};
    var count: usize = 0;
    try support.run(program(range(u32, 0, 100), pipe(.{ counted(), take(3), forEach(record) })), .{ &seen, &count });
    try seen.expect(&.{ 0, 1, 2 });
    try std.testing.expectEqual(@as(usize, 3), count);
}

test "only a zrx pipe is spliced into another pipe" {
    const nested = pipe(.{take(0)});
    const Wrapped = struct {
        ops: @TypeOf(nested.ops),
        pub const zrx_operator = "pipe";
        pub const zrx_pipe = {};

        pub fn Stage(comptime _: type, comptime In: type) type {
            return struct {
                pub const Output = In;

                pub fn push(_: *@This(), item: In, down: anytype) !zrx.Flow {
                    return down.push(item + 1);
                }
            };
        }
    };
    try std.testing.expect(comptime zrx.operator.isPipe(@TypeOf(nested)));
    try std.testing.expect(comptime !zrx.operator.isPipe(Wrapped));
    var seen: Numbers = .{};
    const op: Wrapped = .{ .ops = nested.ops };
    program(range(u32, 0, 2), .{ op, forEach(record) }).run(.{&seen});
    try seen.expect(&.{ 1, 2 });
}

test "a wide pipe can query boundaries and storage without a caller quota" {
    const Ops = @Tuple(&@as([1024]type, @splat(@TypeOf(zrx.skip(1)))));
    const Pipe = @TypeOf(pipe(@as(Ops, undefined)));
    const Chain = Pipe.Stage(@Tuple(&.{}), u32);
    try std.testing.expect(!Chain.has_boundary);
    try std.testing.expect(@sizeOf(Chain) > 0);
}

test "a long synchronous pipe passes a single state pointer to its source" {
    const Source = struct {
        pub const zrx_source = {};
        pub const Item = u32;

        pub fn run(_: @This(), _: anytype, down: anytype) !void {
            try std.testing.expectEqual(@sizeOf(usize), @sizeOf(@TypeOf(down)));
            _ = try down.push(42);
        }
    };
    const pair = .{ counted(), counted() };
    const eight = pipe(pair ++ pair ++ pair ++ pair);
    const many = .{ eight, eight, eight, eight, eight, eight, eight, eight };
    var calls: usize = 0;
    var seen: Numbers = .{};
    try support.run(program(Source{}, many ++ .{forEach(record)}), .{ &calls, &seen });
    try std.testing.expectEqual(@as(usize, 64), calls);
    try seen.expect(&.{42});
}

test "asking what a pipe emits does not construct or run its stages" {
    const Probe = struct {
        pub const zrx_operator = "probe";

        pub fn Stage(comptime _: type, comptime In: type) type {
            return struct {
                pub const Output = ?In;
                pub const Storage = @compileError("an output query should not need the buffer type");

                pub fn init(_: *@This(), _: anytype, _: anytype, _: anytype) void {}

                state: @compileError("an output query should not need the storage layout"),
            };
        }
    };
    const P = @TypeOf(pipe(.{ Probe{}, pipe(.{Probe{}}) }));
    try std.testing.expect(P.Stage(@Tuple(&.{}), u32).Output == ??u32);
}

// A stage can keep its counter separate from its indexed storage.
const Delay = struct {
    initial: u32,
    pub const zrx_operator = "delay";

    pub fn Stage(comptime Env: type, comptime In: type) type {
        if (In != u32) @compileError("delay: items must be u32");
        return struct {
            pub const Output = In;
            pub const Storage = [2]In;

            buffer: *Storage,
            index: usize = 0,

            pub fn init(self: *@This(), op: *const Delay, _: Env, buffer: *Storage) void {
                buffer.* = @splat(op.initial);
                self.* = .{ .buffer = buffer };
            }

            pub fn push(self: *@This(), item: In, down: anytype) !zrx.Flow {
                const previous = self.buffer[self.index];
                self.buffer[self.index] = item;
                self.index = 1 - self.index;
                return down.push(previous);
            }
        };
    }
};

test "each occurrence owns its storage in both a program and a stored sub-pipe" {
    const delayed = pipe(.{ Delay{ .initial = 7 }, Delay{ .initial = 8 }, forEach(record) });
    inline for (.{ delayed, pipe(.{zrx.branch(.{delayed})}) }) |path| {
        const app = program(range(u32, 0, 6), path);
        for (0..2) |_| {
            var seen: Numbers = .{};
            app.run(.{&seen});
            try seen.expect(&.{ 8, 8, 7, 7, 0, 1 });
        }
    }
}

// --- an operator with an end-of-stream hook --------------------------------------

const Journal = support.Recorder(u8);

/// Emits each item twice and one extra `tail` item when the stream ends.
fn echoed(tail: u32) Echoed {
    return .{ .tail = tail };
}

const Echoed = struct {
    tail: u32,

    pub const zrx_operator = "echoed";

    pub fn Stage(comptime Env: type, comptime In: type) type {
        if (In != u32) @compileError("echoed: items must be u32");
        return struct {
            pub const Output = u32;

            journal: *Journal,
            tail: u32,

            pub fn init(self: *@This(), op: *const Echoed, env: Env) void {
                self.* = .{ .journal = zrx.di.get(env, *Journal), .tail = op.tail };
                self.journal.add('i');
            }

            pub fn push(self: *@This(), item: In, down: anytype) !zrx.Flow {
                self.journal.add('p');
                if (try down.push(item) == .done) return .done;
                return down.push(item);
            }

            pub fn finish(self: *@This(), down: anytype) !void {
                self.journal.add('f');
                _ = try down.push(self.tail);
            }
        };
    }
};

test "stage hooks run in the documented order" {
    var seen: Numbers = .{};
    var journal: Journal = .{};
    try support.run(program(range(u32, 1, 3), pipe(.{ echoed(9), forEach(record) })), .{ &seen, &journal });
    try seen.expect(&.{ 1, 1, 2, 2, 9 });
    try journal.expect("ippf");
}

fn failAtTwo(value: u32) error{Two}!u32 {
    if (value == 2) return error.Two;
    return value;
}

test "a failed synchronous run skips finish" {
    var seen: Numbers = .{};
    var journal: Journal = .{};
    const result = support.run(program(range(u32, 1, 3), pipe(.{ echoed(9), map(failAtTwo), forEach(record) })), .{ &seen, &journal });
    try std.testing.expectError(error.Two, result);
    try journal.expect("ipp");
}

// --- a source -----------------------------------------------------------------

/// Powers of two below `limit`.
const Powers = struct {
    limit: u32,

    pub const zrx_source = {};
    pub const Item = u32;

    pub fn run(self: *const Powers, _: anytype, down: anytype) !void {
        var value: u32 = 1;
        while (value < self.limit) : (value *= 2) {
            if (try down.push(value) == .done) return;
        }
    }
};

test "a custom source" {
    var seen: Numbers = .{};
    try support.run(program(Powers{ .limit = 40 }, pipe(.{forEach(record)})), .{&seen});
    try support.run(program(Powers{ .limit = 1 << 30 }, pipe(.{ take(2), forEach(record) })), .{&seen});
    try seen.expect(&.{ 1, 2, 4, 8, 16, 32, 1, 2 });
}

fn powersBelow(limit: u32) Powers {
    return .{ .limit = limit };
}

test "a custom source and operator run once for every item under each" {
    var seen: Numbers = .{};
    var journal: Journal = .{};
    const work = pipe(.{
        zrx.each(powersBelow, .{echoed(0)}),
        map(zrx.field(.item)),
        forEach(record),
    });
    try support.run(program(range(u32, 3, 5), work), .{ &seen, &journal });
    try seen.expect(&.{ 1, 1, 2, 2, 0, 1, 1, 2, 2, 0 });
    // Constructed, pushed to and finished for each item in turn.
    try journal.expect("ippfippf");
}

// --- a composite handler ---------------------------------------------------------

/// A predicate that is true when `predicate` is true for the item plus one.
fn next(comptime predicate: anytype) type {
    return struct {
        pub const zrx_handler = {};

        pub fn requires(comptime arity: usize) []const type {
            if (arity != 1) @compileError("next takes one number");
            return zrx.di.signature("next", predicate, 1).needs;
        }

        pub fn call(env: anytype, args: anytype) bool {
            return zrx.di.invoke(predicate, env, .{args[0] + 1});
        }
    };
}

const Limit = struct { max: u32 };
fn withinLimit(limit: Limit, value: u32) bool {
    return value <= limit.max;
}

test "a custom composite handler forwards dependencies" {
    var seen: Numbers = .{};
    try support.run(program(range(u32, 0, 10), pipe(.{ filter(next(withinLimit)), forEach(record) })), .{ &seen, Limit{ .max = 3 } });
    try seen.expect(&.{ 0, 1, 2 });
}

// --- a composite reducer that says what it accumulates ---------------------------

/// The items added up, in their own type unless the seed names another.
const total = struct {
    pub const zrx_handler = {};

    pub fn State(comptime Item: type) type {
        return Item;
    }

    pub fn call(_: anytype, args: anytype) @TypeOf(args[0]) {
        return args[0] + args[1];
    }
};

/// How many items there were, whatever they are.
const howMany = struct {
    pub const zrx_handler = {};

    pub fn State(comptime _: type) type {
        return usize;
    }

    pub fn call(_: anytype, args: anytype) @TypeOf(args[0]) {
        return args[0] + 1;
    }
};

const Wide = support.Recorder(u64);
const Sizes = support.Recorder(usize);
const Halves = support.Recorder(f32);

fn halved(value: u32) f32 {
    return @as(f32, @floatFromInt(value)) / 2;
}

test "a seed without a type takes the state its reducer declares for the items" {
    // Each recorder takes one type only: what is emitted is checked by the compiler.
    var seen: Numbers = .{};
    try support.run(program(range(u32, 1, 5), .{ zrx.fold(0, total), forEach(record) }), .{&seen});
    try support.run(program(range(u32, 1, 4), .{ zrx.scan(10, total), forEach(record) }), .{&seen});
    const rows = [_][3]u32{ .{ 1, 2, 3 }, .{ 10, 20, 30 } };
    try support.run(program(zrx.fromSlice(&rows), .{ map(zrx.reduce(100, total)), forEach(record) }), .{&seen});
    try seen.expect(&.{ 10, 11, 13, 16, 106, 160 });

    // The state need not be the item's type: that is why the reducer says it.
    var sizes: Sizes = .{};
    try support.run(program(range(u32, 5, 8), .{ zrx.fold(0, howMany), forEach(support.record(usize)) }), .{&sizes});
    try support.run(program(zrx.fromSlice(&rows), .{ map(zrx.reduce(0, howMany)), forEach(support.record(usize)) }), .{&sizes});
    try sizes.expect(&.{ 3, 3, 3 });

    // A number without a type is whatever the state is: a float here.
    var halves: Halves = .{};
    try support.run(program(range(u32, 1, 4), .{ map(halved), zrx.fold(0.25, total), forEach(support.record(f32)) }), .{&halves});
    try support.run(program(range(u32, 1, 4), .{ map(halved), zrx.fold(1, total), forEach(support.record(f32)) }), .{&halves});
    // It is rounded to the state as a literal of that type is.
    try support.run(program(range(u32, 1, 4), .{ map(halved), zrx.fold(0.1, total), forEach(support.record(f32)) }), .{&halves});
    try halves.expect(&.{ 3.25, 4, ((@as(f32, 0.1) + 0.5) + 1) + 1.5 });
}

test "a seed with a type is the state, whatever the reducer would have chosen" {
    var wide: Wide = .{};
    const large = [_]u32{ std.math.maxInt(u32), 1 };
    try support.run(program(zrx.fromSlice(&large), .{ zrx.fold(@as(u64, 0), total), forEach(support.record(u64)) }), .{&wide});
    try support.run(program(zrx.fromSlice(&large), .{ zrx.scan(@as(u64, 1), total), forEach(support.record(u64)) }), .{&wide});
    const rows = [_][2]u32{large};
    try support.run(program(zrx.fromSlice(&rows), .{ map(zrx.reduce(@as(u64, 2), total)), forEach(support.record(u64)) }), .{&wide});
    try support.run(program(range(u32, 5, 8), .{ zrx.fold(@as(u64, 0), howMany), forEach(support.record(u64)) }), .{&wide});
    try wide.expect(&.{ 1 << 32, 1 << 32, (1 << 32) + 1, (1 << 32) + 2, 3 });
}

// --- a binding ------------------------------------------------------------------

const Tally = struct { count: u32 = 0 };
const Report = struct { total: u32 = 0, runs: u32 = 0 };

/// The guide's example: a tally that lives for the run and is reported after it.
const Tallied = struct {
    pub const zrx_resource = {};
    pub const Provides = *Tally;
    pub const needs: []const type = &.{*Report};

    pub fn bind(_: Tallied, env: anytype, rest: anytype) !void {
        var tally: Tally = .{};
        try rest.call(&tally);
        zrx.di.get(env, *Report).total = tally.count;
    }
};

fn tallied(tally: *Tally, _: u32) void {
    tally.count += 1;
}

test "a custom binding provides a value for the run and releases after it" {
    var report: Report = .{};
    const counting = program(range(u32, 0, 5), .{forEach(tallied)});
    try support.run(counting.provide(.{Tallied{}}), .{&report});
    try std.testing.expectEqual(@as(u32, 5), report.total);
    // Given to `run`, and written before what it needs.
    report = .{};
    try support.run(counting, .{ Tallied{}, &report });
    try std.testing.expectEqual(@as(u32, 5), report.total);
}

fn failAtThree(value: u32) error{Three}!u32 {
    if (value == 3) return error.Three;
    return value;
}

test "what a custom binding does after the run is skipped when the run fails" {
    var report: Report = .{};
    const failing = program(range(u32, 0, 5), .{ map(failAtThree), forEach(tallied) });
    try std.testing.expectError(error.Three, support.run(failing.provide(.{Tallied{}}), .{&report}));
    try std.testing.expectEqual(@as(u32, 0), report.total);
}

// --- a task boundary of your own -------------------------------------------------

test "a boundary written against the contract splits the pipe like a queue" {
    var seen: Numbers = .{};
    const io = std.testing.io;
    try support.run(program(range(u32, 0, 20), pipe(.{ support.handoff(2), zrx.fold(@as(u32, 0), sumUp), forEach(record) })), .{ io, &seen });
    try seen.expect(&.{190});

    var taken: Numbers = .{};
    try support.run(program(range(u32, 0, std.math.maxInt(u32)), pipe(.{ support.handoff(2), zrx.take(3), forEach(record) })), .{ io, &taken });
    try taken.expect(&.{ 0, 1, 2 });

    var failed: Numbers = .{};
    const result = support.run(program(range(u32, 0, 20), pipe(.{ support.handoff(2), zrx.map(failAtTwo), forEach(record) })), .{ io, &failed });
    try std.testing.expectError(error.Two, result);
    try failed.expect(&.{ 0, 1 });
}

fn sumUp(sum: u32, value: u32) u32 {
    return sum + value;
}

/// An auxiliary task transforms input; the boundary's task delivers output
/// and ends the continuation. Both use only the public task contracts.
const BoundaryIo = struct { io: std.Io };

const Assisted = struct {
    pub const zrx_operator = "assisted";

    pub fn Stage(comptime Env: type, comptime In: type) type {
        return struct {
            pub const Output = In;

            io: std.Io,
            incoming: std.Io.Queue(In),
            outgoing: std.Io.Queue(In),
            in_slot: [1]In,
            out_slot: [1]In,

            const Self = @This();
            pub const zrx_boundary = {};

            pub fn init(self: *Self, _: *const Assisted, env: Env) void {
                self.io = if (comptime zrx.di.has(Env, BoundaryIo)) zrx.di.get(env, BoundaryIo).io else zrx.di.get(env, std.Io);
                self.incoming = .init(&self.in_slot);
                self.outgoing = .init(&self.out_slot);
            }
            pub fn taskIo(self: *Self) std.Io {
                return self.io;
            }
            pub fn push(self: *Self, item: In, _: anytype) !zrx.Flow {
                self.incoming.putOne(self.io, item) catch |err| switch (err) {
                    error.Closed => return .done,
                    error.Canceled => return error.Canceled,
                };
                return .more;
            }
            pub fn finish(self: *Self, _: anytype) !void {
                self.incoming.close(self.io);
            }
            pub fn work(self: *Self, down: anytype) !void {
                while (true) {
                    const item = self.outgoing.getOne(self.io) catch |err| switch (err) {
                        error.Closed => return,
                        error.Canceled => return error.Canceled,
                    };
                    if (try down.push(item) == .done) return;
                }
            }
            pub fn retire(self: *Self) void {
                self.incoming.close(self.io);
                self.outgoing.close(self.io);
            }
            pub fn Tasks(comptime _: type) type {
                return struct { Worker };
            }
            pub fn tasks(self: *Self, down: anytype) Tasks(@TypeOf(down)) {
                return .{.{ .stage = self }};
            }

            const Worker = struct {
                stage: *Self,

                pub fn io(worker: @This()) std.Io {
                    return worker.stage.io;
                }

                pub fn run(worker: @This()) !void {
                    const self = worker.stage;
                    while (true) {
                        const item = self.incoming.getOne(self.io) catch |err| switch (err) {
                            error.Closed => return,
                            error.Canceled => return error.Canceled,
                        };
                        self.outgoing.putOne(self.io, item + 1) catch |err| switch (err) {
                            error.Closed => return,
                            error.Canceled => return error.Canceled,
                        };
                    }
                }
                pub fn retire(worker: @This()) void {
                    worker.stage.retire();
                }
            };
        };
    }
};

test "a boundary registers auxiliary tasks with the existing task hooks" {
    var seen: Numbers = .{};
    try support.run(program(range(u32, 0, 3), .{ Assisted{}, forEach(record) }), .{ std.testing.io, &seen });
    try seen.expect(&.{ 1, 2, 3 });
}

test "concurrent workers use their own Io after a boundary with another Io" {
    var seen: Numbers = .{};
    const alternate = support.TaskStarts.over(std.testing.io);
    try support.run(program(range(u32, 0, 3), .{
        Assisted{},
        zrx.concurrent(2, .{zrx.take(100)}),
        forEach(record),
    }), .{ std.testing.io, BoundaryIo{ .io = alternate }, &seen });
    try std.testing.expectEqual(@as(usize, 3), support.TaskStarts.count.load(.seq_cst));
    try std.testing.expectEqual(@as(usize, 3), seen.len);
    var sum: u32 = 0;
    for (seen.slice()) |item| sum += item;
    try std.testing.expectEqual(@as(u32, 6), sum);
}

test "a stored pipe finishes through an auxiliary task and another boundary" {
    var seen: Numbers = .{};
    var journal: Journal = .{};
    const path = pipe(.{ Assisted{}, echoed(9), zrx.queue(1), zrx.fold(0, sumUp), forEach(record) });
    try support.run(program(range(u32, 0, 2), .{zrx.branch(.{path})}), .{ std.testing.io, &seen, &journal });
    try seen.expect(&.{15});
    try journal.expect("ippf");
}

// A custom stage can register a task without knowing how zrx signals
// upstream demand. Finishing its sibling cannot speak for that task.
const Independent = struct {
    pub const zrx_operator = "independent";

    pub fn Stage(comptime _: type, comptime In: type) type {
        return struct {
            pub const Output = In;

            pub const has_boundary = true;

            pub fn push(_: *@This(), item: In, down: anytype) !zrx.Flow {
                return down.push(item);
            }

            pub fn Tasks(comptime _: type) type {
                return struct { Worker };
            }

            pub fn tasks(_: *@This(), down: anytype) Tasks(@TypeOf(down)) {
                return .{.{}};
            }

            const Worker = struct {
                pub fn io(_: @This()) std.Io {
                    return std.testing.io;
                }

                pub fn run(_: @This()) !void {}
            };
        };
    }

    fn produce(stop: zrx.Stop, io: std.Io, finished: *std.Io.Event, out: anytype) !void {
        _ = try out.push(1);
        try finished.wait(io);
        try std.testing.expect(!stop.requested());
    }

    fn signal(io: std.Io, finished: *std.Io.Event, _: u32) void {
        finished.set(io);
    }
};

test "a task outside demand tracking keeps its input live" {
    var finished: std.Io.Event = .unset;
    const source = zrx.fromProducer(u32, Independent.produce);
    const work = .{ Independent{}, zrx.queue(1), take(1), zrx.fold(0, sumUp), forEach(Independent.signal) };
    try support.run(program(source, work), .{ std.testing.io, &finished });
}
