const z = @import("zrx");

pub const Trace = struct {
    data: [32]u8 = undefined,
    len: usize = 0,
    fail: bool = false,
    pub fn emit(self: *Trace, c: u8) void {
        self.data[self.len] = c;
        self.len += 1;
    }
    pub fn entries(self: *Trace) []const u8 {
        return self.data[0..self.len];
    }
};

pub const Config = struct { amount: u32 };
pub const Database = struct { trace: *Trace, amount: u32 };
const Lookup = struct { db: Database };
pub const Service = struct { read: Lookup, count: u32 = 0 };
const Worker = struct { service: Service };
const Final = struct { trace: *Trace };

pub fn dbAcquire(trace: *Trace, config: Config) Database {
    trace.emit('D');
    return .{ .trace = trace, .amount = config.amount };
}
pub fn dbRelease(db: *Database) void {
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
pub const App = z.resources(.{
    Inner,
    z.resource(dbAcquire, dbRelease),
    z.value(Config{ .amount = 3 }),
    z.input(*Trace),
});
