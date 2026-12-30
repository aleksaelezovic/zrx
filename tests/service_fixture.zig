const std = @import("std");
const z = @import("zrx");

pub const database = z.resource(Database.acquire, Database.release);
pub const queue = z.resource(Queue.acquire, Queue.release);

pub const runtime = z.resources(.{
    z.input(std.Io),
    z.input(*Report),
    z.value(Config{ .name = "shared" }),
    database,
});

pub const worker_config = z.value(Config{ .name = "private" });
pub const api_pipeline = z.pipe(.{ z.map(readApi), saveApi });
pub const worker_pipeline = z.pipe(.{ z.map(readWorker), saveWorker });

pub const api = z.app(.{api_pipeline});
pub const worker = z.app(.{ queue, worker_config, worker_pipeline });
pub const service = z.app(.{ worker, runtime, api });

pub const Config = struct { name: []const u8 };

pub const Report = struct {
    api_name: []const u8 = "",
    worker_name: []const u8 = "",
    db_name: []const u8 = "",
    queue_name: []const u8 = "",
    db_released_with: []const u8 = "",
    queue_released_with: []const u8 = "",
    fail_queue: bool = false,
    db_active: bool = false,
    queue_active: bool = false,
};

pub const Database = struct {
    name: []const u8,
    fn acquire(config: Config, report: *Report) Database {
        report.db_active = true;
        report.db_name = config.name;
        return .{ .name = config.name };
    }
    fn release(config: Config, report: *Report, _: *Database) void {
        std.debug.assert(!report.queue_active);
        report.db_active = false;
        report.db_released_with = config.name;
    }
};

pub const Queue = struct {
    name: []const u8 = "this default must not bypass visibility",
    fn acquire(db: *const Database, config: Config, report: *Report) error{QueueUnavailable}!Queue {
        std.debug.assert(report.db_active);
        std.debug.assert(std.mem.eql(u8, db.name, report.db_name));
        if (report.fail_queue) return error.QueueUnavailable;
        report.queue_active = true;
        report.queue_name = config.name;
        return .{ .name = config.name };
    }
    fn release(config: Config, report: *Report, _: *Queue) void {
        std.debug.assert(report.db_active);
        report.queue_released_with = config.name;
        report.queue_active = false;
    }
};

fn readApi(config: Config, _: void) []const u8 {
    return config.name;
}

fn readWorker(config: Config, q: *const Queue, _: void) []const u8 {
    std.debug.assert(std.mem.eql(u8, config.name, q.name));
    return config.name;
}

const saveApi = z.stream(struct {
    const Self = @This();
    pub const Output = z.End;
    report: *Report,
    pub fn push(self: *Self, item: []const u8, _: void) z.Flow {
        self.report.api_name = item;
        return .done;
    }
});

const saveWorker = z.stream(struct {
    const Self = @This();
    pub const Output = z.End;
    report: *Report,
    pub fn push(self: *Self, item: []const u8, _: void) z.Flow {
        self.report.worker_name = item;
        return .done;
    }
});
