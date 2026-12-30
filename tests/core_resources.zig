const std = @import("std");
const z = @import("zrx");
const expect = std.testing.expectEqual;
const string = std.testing.expectEqualStrings;

const Trace = struct {
    data: [32]u8 = undefined,
    len: usize = 0,
    fail: bool = false,
    fn emit(self: *Trace, c: u8) void {
        self.data[self.len] = c;
        self.len += 1;
    }
    fn entries(self: *Trace) []const u8 {
        return self.data[0..self.len];
    }
};

const Config = struct { amount: u32 };
const Database = struct { trace: *Trace, amount: u32 };
const Lookup = struct { db: Database };
const Service = struct { read: Lookup, count: u32 = 0 };
const Worker = struct { service: Service };
const Final = struct { trace: *Trace };

fn dbAcquire(trace: *Trace, config: Config) Database {
    trace.emit('D');
    return .{ .trace = trace, .amount = config.amount };
}
fn dbRelease(db: *Database) void {
    db.trace.emit('d');
}
fn workerAcquire(service: Service) Worker {
    service.read.db.trace.emit('W');
    return .{ .service = service };
}
fn workerRelease(worker: Worker) void {
    worker.service.read.db.trace.emit('w');
}
fn lastAcquire(worker: Worker) error{Refused}!Final {
    const trace = worker.service.read.db.trace;
    trace.emit('F');
    if (trace.fail) return error.Refused;
    return .{ .trace = trace };
}
fn lastRelease(item: *Final) void {
    item.trace.emit('f');
}

// Declared in reverse order. The inner group needs a sibling's Database
// through the two fields Service.read.db.
const Inner = z.resources(.{
    z.resource(lastAcquire, lastRelease),
    z.resource(workerAcquire, workerRelease),
});
const App = z.resources(.{
    Inner,
    z.resource(dbAcquire, dbRelease),
    z.value(Config{ .amount = 3 }),
    z.input(*Trace),
});
test "failure rolls back only successfully acquired resources" {
    var t: Trace = .{ .fail = true };
    var app: App = .{};
    try std.testing.expectError(error.Refused, app.acquire(.{&t}));
    try string("DWFwd", t.entries());
}

test "a release-only dependency also contributes an edge" {
    const A = struct {
        t: *Trace,
        fn start(t: *Trace) @This() {
            t.emit('A');
            return .{ .t = t };
        }
        fn stop(db: Database, _: *@This()) void {
            db.trace.emit('a');
        }
    };
    const R = z.resources(.{
        z.resource(A.start, A.stop),
        z.resource(dbAcquire, dbRelease),
        z.value(Config{ .amount = 7 }),
        z.input(*Trace),
    });
    var t: Trace = .{};
    var owner: R = .{};
    _ = try owner.acquire(.{&t});
    owner.release();
    try string("DAad", t.entries());
}

test "a dependency can have init without it being called" {
    const Pure = struct {
        config: Config,
        pub fn init() @This() {
            @compileError("inject must never call a constructor");
        }
    };
    const made = z.inject(Pure, .{@as(u32, 4)});
    try expect(4, made.config.amount);
}

test "a single resource is usable by itself" {
    var c: z.value(Config{ .amount = 8 }) = .{};
    const deps = try c.acquire(.{});
    defer c.release();
    try expect(8, z.inject(Config, deps).amount);
}

const Store = struct {
    seen: usize = 0,
    log: *Trace,
    fn create(log: *Trace) Store {
        log.emit('c');
        return .{ .log = log };
    }
    fn destroy(self: *Store) void {
        self.log.emit(@intCast('0' + self.seen));
    }
};
const Reader = struct {
    store: *const Store,
    fn create(store: *const Store) Reader {
        return .{ .store = store };
    }
    fn destroy(self: Reader) void {
        self.store.log.emit('r');
    }
};

test "borrowed mutable and const references point to the same stable slot including through release" {
    const R = z.resources(.{
        z.resource(Reader.create, Reader.destroy),
        z.resource(Store.create, Store.destroy),
        z.input(*Trace),
    });
    var t: Trace = .{};
    var owner: R = .{};
    const deps = try owner.acquire(.{&t});
    const store = z.inject(*Store, deps);
    const read = z.inject(*const Store, deps);
    const other = z.inject(Reader, deps);
    const snapshot = z.inject(Store, deps);
    try std.testing.expect(store == read and read == other.store);
    store.seen += 2;
    try expect(2, other.store.seen);
    try expect(0, snapshot.seen);
    owner.release();
    try string("cr2", t.entries());
}

test "constants and inputs have stable read-only addresses, explicit mutable pointers can be read" {
    const N = struct { limit: u32 };
    const R = z.resources(.{ z.value(Config{ .amount = 32 }), z.input(N), z.input(*Trace) });
    var owner: R = .{};
    var t: Trace = .{};
    const deps = try owner.acquire(.{ N{ .limit = 12 }, &t });
    defer owner.release();
    try expect(32, z.inject(*const Config, deps).amount);
    try expect(12, z.inject(*const N, deps).limit);
    try std.testing.expect(z.inject(*const Trace, deps) == &t);
    try std.testing.expect(z.inject(*Trace, deps) == &t);
}

test "the caller can pass a pointer to an existing tuple" {
    var tuple: @Tuple(&.{Config}) = .{.{ .amount = 3 }};
    const ptr = z.inject(*Config, &tuple);
    ptr.amount = 42;
    const readonly: *const @TypeOf(tuple) = &tuple;
    try expect(42, z.inject(*const Config, readonly).amount);
}

test "optional keys, local defaults, and an override of a whole options value" {
    const Options = struct { max: usize = 10, trace: ?*Trace = null };
    const State = struct {
        trace: ?*Trace,
        pending: ?*Trace = null,
        retries: usize = 0,
        options: Options,
    };
    var t: Trace = .{};
    const present: ?*Trace = &t;
    const local = z.inject(State, .{ present, @as(usize, 99) });
    try std.testing.expect(local.trace == &t);
    try expect(null, local.pending);
    try expect(0, local.retries);
    try expect(10, local.options.max);
    try expect(null, local.options.trace);
    const configured = z.inject(State, .{ @as(?*Trace, null), Options{ .max = 2, .trace = &t } });
    try expect(null, configured.trace);
    try expect(2, configured.options.max);
    try std.testing.expect(configured.options.trace == &t);
}
