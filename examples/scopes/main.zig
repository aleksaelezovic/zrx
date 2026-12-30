//! The API and worker borrow one database. Only the worker owns a queue.
const std = @import("std");
const zrx = @import("zrx");
const app = zrx.app;
const input = zrx.input;
const resource = zrx.resource;
const resources = zrx.resources;
const value = zrx.value;
const stream = zrx.stream;

const shared = resources(.{
    input(std.Io),
    input(*Report),
    value(Config{ .name = "shared" }),
    resource(Database.open, Database.close),
});
const worker = app(.{
    value(Config{ .name = "private" }),
    resource(Queue.open, null),
    readQueue,
});
const service = app(.{ shared, readApi, worker });

pub fn main(init: std.process.Init) !void {
    var report: Report = .{};
    try service.run(.{ init.io, &report });
    std.debug.print("api: {s}, worker: {s}\n", .{ report.api, report.worker });
}

const Config = struct { name: []const u8 };
const Report = struct { api: []const u8 = "", worker: []const u8 = "" };

const Database = struct {
    name: []const u8,
    active: bool = true,

    fn open(config: Config) Database {
        return .{ .name = config.name };
    }

    fn close(self: *Database) void {
        self.active = false;
    }
};

const Queue = struct {
    name: []const u8,

    fn open(db: *const Database, config: Config) error{Offline}!Queue {
        if (!db.active) return error.Offline;
        return .{ .name = config.name };
    }
};

const readApi = stream(struct {
    const Self = @This();
    pub const Output = zrx.End;
    db: *const Database,
    report: *Report,

    pub fn push(self: *Self, _: void, _: void) zrx.Flow {
        self.report.api = self.db.name;
        return .done;
    }
});

const readQueue = stream(struct {
    const Self = @This();
    pub const Output = zrx.End;
    queue: *const Queue,
    report: *Report,

    pub fn push(self: *Self, _: void, _: void) zrx.Flow {
        self.report.worker = self.queue.name;
        return .done;
    }
});
