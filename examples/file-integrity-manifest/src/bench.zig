//! Measure whole, uninstrumented runs. Only this application knows which
//! configurations are equivalent and how to check their effects.
const std = @import("std");
const app = @import("app");
const zrx = @import("zrx");
const limits = @import("limits");
const program = zrx.program;
const pipe = zrx.pipe;
const concurrent = zrx.concurrent;
const queue = zrx.queue;
const fromSlice = zrx.fromSlice;
const rescue = zrx.rescue;
const perf = zrx.ext.perf;
const Io = std.Io;
const Row = []const u8;
const worker_counts = [_]usize{ 1, 2, 4, 8 };
const capacities = [_]usize{ 0, 8, 64 };
const variants = worker_counts.len * capacities.len;
const rounds = 48;
const p95_rank = @divCeil(95 * rounds, 100);

// Benchmark the exact default and vary only the worker count and output queue.
fn Variant(comptime n: usize, comptime slots: usize) type {
    const pool = concurrent(n, app.worker);
    return struct {
        const pipeline = if (slots == 0) pipe(.{
            pool,
            app.output,
        }) else pipe(.{
            pool,
            queue(slots),
            app.output,
        });
    };
}

const Constraints = struct {
    max_workers: usize = limits.max_workers,
    queue_bytes: ?usize = limits.queue_bytes,
    target_files_per_s: ?u64 = limits.target,
    max_p95_ns: ?u64 = limits.p95,

    fn allowed(c: Constraints, workers: usize, bytes: usize) bool {
        if (workers > c.max_workers) return false;
        if (c.queue_bytes) |budget| if (bytes > budget) return false;
        return true;
    }

    fn eligible(c: Constraints, t: *const Trial) bool {
        if (!c.allowed(t.workers, t.queue_bytes)) return false;
        if (c.max_p95_ns) |max| if (t.p95_ns > max) return false;
        if (c.target_files_per_s) |rate| if (t.files_per_s < rate) return false;
        return true;
    }
};

const Trial = struct {
    workers: usize,
    slots: usize,
    queue_bytes: usize,
    chain_bytes: usize,
    elapsed_ns: [rounds]u64 = @splat(0),
    median_ns: f64 = 0,
    median_twice_ns: u128 = 0,
    mad_ns: f64 = 0,
    half_medians_ns: [2]f64 = .{ 0, 0 },
    p95_ns: u64 = 0,
    files_per_s: u128 = 0,
    guarded_files_per_s: u128 = 0,

    fn summarize(t: *Trial, files: usize) !void {
        var sorted = t.elapsed_ns;
        std.mem.sort(u64, &sorted, {}, std.sort.asc(u64));
        if (sorted[0] == 0) return error.UnresolvedClock;
        const lo = sorted[rounds / 2 - 1];
        t.median_twice_ns = @as(u128, lo) + sorted[rounds / 2];
        t.median_ns = @as(f64, @floatFromInt(t.median_twice_ns)) / 2;
        t.p95_ns = sorted[p95_rank - 1];

        // Work in half nanoseconds until taking the median of the deviations.
        // This keeps rate thresholds exact even when the middle values differ.
        var deviations: [rounds]u128 = undefined;
        for (&deviations, sorted) |*d, sample| {
            const twice = @as(u128, sample) * 2;
            d.* = @max(twice, t.median_twice_ns) - @min(twice, t.median_twice_ns);
        }
        std.mem.sort(u128, &deviations, {}, std.sort.asc(u128));
        const mad_fourths = deviations[rounds / 2 - 1] + deviations[rounds / 2];
        t.mad_ns = @as(f64, @floatFromInt(mad_fourths)) / 4;
        var guarded_fourths = 2 * t.median_twice_ns + mad_fourths;

        // Split in chronological order before sorting.
        const half = rounds / 2;
        for (&t.half_medians_ns, 0..) |*median, i| {
            var samples = t.elapsed_ns[i * half ..][0..half].*;
            std.mem.sort(u64, &samples, {}, std.sort.asc(u64));
            const twice = @as(u128, samples[half / 2 - 1]) + samples[half / 2];
            median.* = @as(f64, @floatFromInt(twice)) / 2;
            guarded_fourths = @max(guarded_fourths, 2 * twice);
        }
        const scaled = @as(u128, files) * std.time.ns_per_s;
        t.files_per_s = 2 * scaled / t.median_twice_ns;
        t.guarded_files_per_s = 4 * scaled / guarded_fourths;
    }

    fn cheaper(a: *const Trial, b: *const Trial) bool {
        return a.workers < b.workers or (a.workers == b.workers and a.slots < b.slots);
    }

    fn clearlyFaster(a: *const Trial, b: *const Trial) bool {
        return b.median_ns - a.median_ns > a.mad_ns + b.mad_ns and
            a.half_medians_ns[0] < b.half_medians_ns[0] and
            a.half_medians_ns[1] < b.half_medians_ns[1];
    }
};

const Decision = struct {
    reason: enum { no_allowed_variants, no_feasible_trial, target_met, only_eligible, inconclusive, recommended },
    candidates: [variants]struct { workers: usize, slots: usize } = undefined,
    count: usize = 0,
    selected: ?usize = null,
};

// Compare each eligible measurement with the same fastest trial. Overlap
// between two runners-up cannot bring a slower configuration back in.
fn analyze(trials: []const Trial, c: Constraints) Decision {
    if (trials.len == 0) return .{ .reason = .no_allowed_variants };
    var fastest: ?*const Trial = null;
    var eligible: usize = 0;
    for (trials) |*t| {
        if (!c.eligible(t)) continue;
        eligible += 1;
        if (fastest) |f| {
            if (t.median_twice_ns > f.median_twice_ns) continue;
            if (t.median_twice_ns == f.median_twice_ns and !t.cheaper(f)) continue;
        }
        fastest = t;
    }
    const leader = fastest orelse return .{ .reason = .no_feasible_trial };
    var result: Decision = .{ .reason = if (eligible == 1) .only_eligible else .recommended };
    for (trials, 0..) |*t, i| {
        if (!c.eligible(t)) continue;
        if (c.target_files_per_s) |rate| {
            if (t.guarded_files_per_s < rate) continue;
        } else if (leader.clearlyFaster(t)) continue;
        result.candidates[result.count] = .{ .workers = t.workers, .slots = t.slots };
        result.count += 1;
        if (result.selected == null or t.cheaper(&trials[result.selected.?])) result.selected = i;
    }
    if (c.target_files_per_s != null) result.reason = if (result.count == 0) .inconclusive else .target_met;
    return result;
}

fn before(_: void, a: Row, b: Row) bool {
    return std.mem.lessThan(u8, a, b);
}

// Build the expected multiset independently, without the zrx file source,
// fold or encoder. Duplicates are intentional. Only regular files are trials.
fn reference(io: Io, arena: std.mem.Allocator, paths: []const Row) ![]Row {
    const Sha = std.crypto.hash.sha2.Sha256;
    const rows = try arena.alloc(Row, paths.len);
    for (paths, rows) |path, *row| {
        if ((try Io.Dir.cwd().statFile(io, path, .{})).kind != .file) return error.NotRegularFile;
        const file = try Io.Dir.cwd().openFile(io, path, .{});
        defer file.close(io);
        var buffer: [65536]u8 = undefined;
        var hash = Sha.init(.{});
        var size: u64 = 0;
        while (true) {
            const n = file.readStreaming(io, &.{&buffer}) catch |err| switch (err) {
                error.EndOfStream => break,
                else => return err,
            };
            if (n == 0) break;
            hash.update(buffer[0..n]);
            size += n;
        }
        var digest: [Sha.digest_length]u8 = undefined;
        hash.final(&digest);
        row.* = try std.json.Stringify.valueAlloc(arena, .{ .path = path, .bytes = size, .sha256 = std.fmt.bytesToHex(digest, .lower) }, .{});
    }
    std.mem.sort(Row, rows, {}, before);
    return rows;
}

fn verify(expected: []const Row, rows: []Row, output: []const u8) !void {
    var lines = std.mem.splitScalar(u8, output, '\n');
    for (rows) |*row| row.* = lines.next() orelse return error.InvalidManifest;
    if ((lines.next() orelse return error.InvalidManifest).len != 0 or lines.next() != null) return error.InvalidManifest;
    std.mem.sort(Row, rows, {}, before);
    for (rows, expected) |row, want| if (!std.mem.eql(u8, row, want)) return error.InvalidManifest;
}

const Failure = struct {
    err: ?anyerror = null,
    fn record(self: *Failure, err: anyerror) void {
        self.err = err;
    }
};

const Inputs = struct {
    io: Io,
    paths: []const Row,
    expected: []const Row,
    rows: []Row,
    out: *Io.Writer.Allocating,

    fn run(input: Inputs, comptime workers: usize, comptime slots: usize, trial: *Trial, round: ?usize, c: Constraints) !bool {
        const work = program(fromSlice(input.paths), Variant(workers, slots).pipeline);
        input.out.clearRetainingCapacity();
        var exit: zrx.ext.process.Exit = .{};
        var failure: Failure = .{};
        const deps = .{ input.io, &exit, app.Manifest{ .writer = &input.out.writer }, &failure, rescue(Failure.record) };
        if (round == null) {
            const layout = perf.layout(work, @TypeOf(deps));
            const bytes = if (slots == 0) 0 else layout.stage("queue").queue.?.inline_bytes;
            if (!c.allowed(workers, bytes)) return false;
            trial.* = .{ .workers = workers, .slots = slots, .queue_bytes = bytes, .chain_bytes = layout.programs[0].chain_bytes };
        }
        const start = Io.Clock.awake.now(input.io);
        work.run(deps);
        const end = Io.Clock.awake.now(input.io);
        if (failure.err) |err| return err;
        if (exit.code != 0) return error.IncompleteManifest;
        try verify(input.expected, input.rows, input.out.written());
        if (round) |i| trial.elapsed_ns[i] = std.math.lossyCast(u64, end.nanoseconds - start.nanoseconds);
        return true;
    }
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 2) return error.ExpectedFiles;
    const paths = try arena.alloc(Row, args.len - 1);
    for (paths, args[1..]) |*dest, path| dest.* = path;
    var output: Io.Writer.Allocating = .init(init.gpa);
    defer output.deinit();
    const input: Inputs = .{
        .io = init.io,
        .paths = paths,
        .expected = try reference(init.io, arena, paths),
        .rows = try arena.alloc(Row, paths.len),
        .out = &output,
    };
    const c: Constraints = .{};
    var trials: [variants]Trial = undefined;
    var count: usize = 0;
    inline for (worker_counts) |n| {
        inline for (capacities) |slots| {
            if (try input.run(n, slots, &trials[count], null, c)) count += 1;
        }
    }
    // Rotate the first configuration. All work, including each warmup, is checked.
    for (0..rounds) |r| {
        for (0..count) |offset| {
            const t = &trials[(offset + r) % count];
            inline for (worker_counts) |n| {
                inline for (capacities) |slots| {
                    if (t.workers == n and t.slots == slots) _ = try input.run(n, slots, t, r, c);
                }
            }
        }
    }
    for (trials[0..count]) |*t| try t.summarize(paths.len);
    const decision = analyze(trials[0..count], c);
    var buffer: [8192]u8 = undefined;
    var out = Io.File.stdout().writer(init.io, &buffer);
    try std.json.Stringify.value(.{
        .version = 3,
        .kind = "benchmark",
        .files = paths.len,
        .rounds = rounds,
        .p95_rank = p95_rank,
        .sink = "memory",
        .validated_runs = count * (rounds + 1),
        .current = .{ .workers = app.workers, .slots = 0 },
        .constraints = c,
        .policy = @as([]const u8, if (c.target_files_per_s != null) "cheapest_meeting_guarded_target" else "cheapest_near_fastest"),
        .decision = @tagName(decision.reason),
        .candidates = decision.candidates[0..decision.count],
        .trials = trials[0..count],
        .selected = if (decision.selected) |i| @as(?Trial, trials[i]) else null,
    }, .{}, &out.interface);
    try out.interface.writeByte('\n');
    try out.interface.flush();
}

test "validation compares a multiset including multiplicity and final newline" {
    var rows: [3]Row = undefined;
    const want = &[_]Row{ "a", "a", "b" };
    try verify(want, &rows, "a\nb\na\n");
    for ([_][]const u8{ "a\nb\nb\n", "a\nb\n", "a\na\nb", "a\na\nb\nx\n" }) |bad| {
        try std.testing.expectError(error.InvalidManifest, verify(want, &rows, bad));
    }
}

fn synthetic(workers: usize, slots: usize, ns: u64) !Trial {
    var t: Trial = .{ .workers = workers, .slots = slots, .queue_bytes = slots * 128, .chain_bytes = 0, .elapsed_ns = @splat(ns) };
    try t.summarize(1);
    return t;
}

test "limits precede comparisons and a target prefers fewer workers then fewer slots" {
    const trials = [_]Trial{ try synthetic(8, 0, 10), try synthetic(4, 8, 15), try synthetic(2, 0, 20), try synthetic(2, 8, 18) };
    const c: Constraints = .{ .max_workers = 8, .queue_bytes = null, .target_files_per_s = null, .max_p95_ns = null };
    try std.testing.expectEqual(.recommended, analyze(&trials, c).reason);
    try std.testing.expectEqual(0, analyze(&trials, c).selected.?);
    var capped = c;
    capped.max_workers = 4;
    try std.testing.expectEqual(1, analyze(&trials, capped).selected.?);
    capped.queue_bytes = 1023;
    try std.testing.expectEqual(.only_eligible, analyze(&trials, capped).reason);
    try std.testing.expectEqual(2, analyze(&trials, capped).selected.?);
    capped.max_p95_ns = 19;
    try std.testing.expectEqual(.no_feasible_trial, analyze(&trials, capped).reason);
    var target = c;
    target.target_files_per_s = 50_000_000;
    try std.testing.expectEqual(.target_met, analyze(&trials, target).reason);
    try std.testing.expectEqual(2, analyze(&trials, target).selected.?);
    target.target_files_per_s = 50_000_001;
    try std.testing.expectEqual(3, analyze(&trials, target).selected.?);
    target.target_files_per_s = 100_000_001;
    try std.testing.expect(analyze(&trials, target).selected == null);
    try std.testing.expectEqual(.no_allowed_variants, analyze(&.{}, c).reason);
}

test "near ties favor the cheapest candidate without chaining overlapping spreads" {
    const c: Constraints = .{ .max_workers = 8, .queue_bytes = null, .target_files_per_s = null, .max_p95_ns = null };
    const fast = try synthetic(8, 64, 1000);
    const direct = try synthetic(8, 0, 1000);
    var near = try synthetic(8, 8, 1000);
    for (&near.elapsed_ns, 0..) |*ns, i| ns.* = if (i % 2 == 0) 999 else 1003;
    try near.summarize(1);
    const slow = try synthetic(4, 0, 1002);
    try std.testing.expect(!near.clearlyFaster(&slow));
    const grid = [_]Trial{ fast, slow, near, direct };
    const d = analyze(&grid, c);
    try std.testing.expectEqual(.recommended, d.reason);
    try std.testing.expectEqual(3, d.count);
    try std.testing.expectEqual(3, d.selected.?);
    for (d.candidates[0..d.count]) |pair| try std.testing.expectEqual(8, pair.workers);
    near.workers = 4;
    try std.testing.expectEqual(0, analyze(&.{ near, direct }, c).selected.?);
    try std.testing.expectEqual(1, analyze(&.{ direct, near }, c).selected.?);
}

test "a target needs margin for spread and both chronological halves" {
    var c: Constraints = .{ .max_workers = 8, .queue_bytes = null, .target_files_per_s = 999_000, .max_p95_ns = null };
    const safe = try synthetic(8, 0, 900);
    var cheap = try synthetic(4, 0, 1000);
    for (&cheap.elapsed_ns, 0..) |*ns, i| ns.* = if (i % 2 == 0) 998 else 1002;
    try cheap.summarize(1);
    try std.testing.expectEqual(1_000_000, cheap.files_per_s);
    try std.testing.expectEqual(998_003, cheap.guarded_files_per_s);
    const uncertain = analyze(&.{cheap}, c);
    try std.testing.expectEqual(.inconclusive, uncertain.reason);
    try std.testing.expect(uncertain.selected == null);
    try std.testing.expectEqual(1, analyze(&.{ cheap, safe }, c).selected.?);
    c.target_files_per_s = 998_003;
    try std.testing.expectEqual(.target_met, analyze(&.{cheap}, c).reason);
    for (0..2) |slower| {
        for (&cheap.elapsed_ns, 0..) |*ns, i| ns.* = if (i / (rounds / 2) == slower and i % (rounds / 2) < 13) 1200 else 800;
        try cheap.summarize(1);
        try std.testing.expectEqual(0.0, cheap.mad_ns);
        try std.testing.expectEqual(.inconclusive, analyze(&.{cheap}, c).reason);
        var speed = c;
        speed.target_files_per_s = null;
        try std.testing.expectEqual(2, analyze(&.{ safe, cheap }, speed).count);
    }
}

test "median, spread and nearest rank p95 preserve raw trial order" {
    var t: Trial = .{ .workers = 1, .slots = 0, .queue_bytes = 0, .chain_bytes = 10 };
    try std.testing.expectError(error.UnresolvedClock, t.summarize(1));
    for (&t.elapsed_ns, 0..) |*ns, i| ns.* = 2 * (rounds - i);
    try t.summarize(1);
    try std.testing.expectEqual(49.0, t.median_ns);
    try std.testing.expectEqual(24.0, t.mad_ns);
    try std.testing.expectEqual([2]f64{ 73, 25 }, t.half_medians_ns);
    try std.testing.expectEqual(92, t.p95_ns);
    try std.testing.expectEqual(96, t.elapsed_ns[0]);
    try std.testing.expectEqual(20_408_163, t.files_per_s);
}
