//! Integer intervals over the public predecessor graph. Metadata locates
//! candidate rules. Only the corresponding zrx declaration can establish one.
const std = @import("std");
const z = @import("../../root.zig");
const math = z.ext.math;
const Graph = @import("../../inspection.zig").Graph;
const fmt = std.fmt.comptimePrint;

const metadata = @import("../../inspection/metadata.zig");
const Finding = @import("../proof.zig").Finding;
const At = struct { id: usize, arm: ?usize = null, via: ?usize = null, step: ?usize = null };
const Issue = struct { at: At, reason: []const u8, known: bool = false };

const Comparison = struct {
    op: std.math.CompareOperator,
    value: comptime_int,

    pub fn symbol(c: Comparison) []const u8 {
        return switch (c.op) {
            .eq => "==",
            .neq => "!=",
            .lt => "<",
            .lte => "<=",
            .gt => ">",
            .gte => ">=",
        };
    }

    fn inverse(c: Comparison) Comparison {
        return .{ .value = c.value, .op = switch (c.op) {
            .eq => .neq,
            .neq => .eq,
            .lt => .gte,
            .lte => .gt,
            .gt => .lte,
            .gte => .lt,
        } };
    }
};

fn integer(T: type) bool {
    return @typeInfo(T) == .int or T == comptime_int;
}

fn comparison(comptime h: anytype) ?Comparison {
    if (@TypeOf(h) != type) return null;
    const f = z.meta.facts(h);
    if (!@hasField(@TypeOf(f), "operand") or !@hasField(@TypeOf(f), "comparison") or
        @TypeOf(f.comparison) != std.math.CompareOperator or !integer(@TypeOf(f.operand))) return null;
    const n = f.operand;
    const builtin = switch (f.comparison) {
        .eq => z.eq(n),
        .neq => z.ne(n),
        .lt => z.lt(n),
        .lte => z.le(n),
        .gt => z.gt(n),
        .gte => z.ge(n),
    };
    return if (h == builtin) .{ .op = f.comparison, .value = n } else null;
}

fn composition(comptime h: anytype) bool {
    if (@TypeOf(h) != type) return false;
    const f = z.meta.facts(h);
    return @hasField(@TypeOf(f), "steps") and z.di.isTuple(@TypeOf(f.steps)) and
        f.steps.len > 0 and h == z.compose(f.steps);
}

fn isField(comptime h: anytype) bool {
    if (@TypeOf(h) != type) return false;
    const f = z.meta.facts(h);
    return @hasField(@TypeOf(f), "field") and @TypeOf(f.field) == @EnumLiteral() and h == z.field(f.field);
}

fn field(T: type, comptime h: anytype) ?type {
    if (@typeInfo(T) != .@"struct" or !isField(h)) return null;
    const f = z.meta.facts(h);
    if (!@hasField(T, @tagName(f.field))) return null;
    return @FieldType(T, @tagName(f.field));
}

// Read only an explicitly declared result. Do not instantiate a generic body.
fn result(comptime h: anytype) ?type {
    if (@typeInfo(@TypeOf(h)) != .@"fn") return null;
    const R = @typeInfo(@TypeOf(h)).@"fn".return_type orelse return null;
    return z.di.Payload(R);
}

const Bound = struct {
    n: comptime_int,
    at: At,
    missing: ?[]const u8 = null,

    fn issue(b: Bound, reason: []const u8) Issue {
        return .{ .at = b.at, .reason = b.missing orelse reason, .known = b.missing == null };
    }
};
const Range = struct {
    lo: Bound,
    hi: Bound,

    fn full(T: type, at: At) Range {
        return .{
            .lo = .{ .n = std.math.minInt(T), .at = at },
            .hi = .{ .n = std.math.maxInt(T), .at = at },
        };
    }

    fn narrow(r: Range, c: Comparison, at: At) Range {
        const k = c.value;
        const low = switch (c.op) {
            .eq, .gte => k,
            .gt => k + 1,
            .neq => if (r.lo.n == k) k + 1 else r.lo.n,
            else => r.lo.n,
        };
        const high = switch (c.op) {
            .eq, .lte => k,
            .lt => k - 1,
            .neq => if (r.hi.n == k) k - 1 else r.hi.n,
            else => r.hi.n,
        };
        // Do not use an empty intersection to prove an arbitrary claim.
        if (@max(low, r.lo.n) > @min(high, r.hi.n)) return r;
        return .{
            .lo = if (low > r.lo.n) .{ .n = low, .at = at } else r.lo,
            .hi = if (high < r.hi.n) .{ .n = high, .at = at } else r.hi,
        };
    }
};

const Projection = struct { key: type, range: Range };

fn hull(x: Range, y: Range) Range {
    return .{
        .lo = if (x.lo.n <= y.lo.n) x.lo else y.lo,
        .hi = if (x.hi.n >= y.hi.n) x.hi else y.hi,
    };
}

const Fact = struct {
    item: ?type,
    range: ?Range,
    fields: []const Projection = &.{},
    // While grouped, all facts describe elements, never the batch itself.
    groups: usize = 0,
    origin: Issue,
    missing: ?Issue = null,

    fn initial(T: ?type, at: At, reason: []const u8) Fact {
        return .{
            .item = T,
            .range = if (T != null and @typeInfo(T.?) == .int) Range.full(T.?, at) else null,
            .origin = .{ .at = at, .reason = reason },
        };
    }

    // Lost evidence belongs to each bound. A join can get its minimum
    // from one arm and its maximum from another.
    fn lost(in: Fact, issue: Issue) Fact {
        var out = in;
        out.missing = issue;
        if (out.range) |*r| {
            r.lo = .{ .n = r.lo.n, .at = issue.at, .missing = issue.reason };
            r.hi = .{ .n = r.hi.n, .at = issue.at, .missing = issue.reason };
        }
        return out;
    }

    fn enter(in: Fact, id: usize) Fact {
        var out = in;
        out.origin.at.via = id;
        if (out.missing) |*issue| issue.at.via = id;
        out.fields = &.{};
        for (in.fields) |f| {
            var r = f.range;
            r.lo.at.via = id;
            r.hi.at.via = id;
            out.fields = out.fields ++ .{Projection{ .key = f.key, .range = r }};
        }
        if (out.range) |*r| {
            r.lo.at.via = id;
            r.hi.at.via = id;
        }
        return out;
    }

    fn projected(in: Fact, key: type, F: type, at: At) Fact {
        var out = initial(F, at, "field is not an integer");
        if (in.missing) |issue| out = out.lost(issue);
        for (in.fields) |f| if (f.key == key) {
            out.range = f.range;
            break;
        };
        return out;
    }

    fn withField(in: Fact, key: type, r: Range) Fact {
        var out = in;
        out.fields = &.{};
        for (in.fields) |f| if (f.key != key) {
            out.fields = out.fields ++ .{f};
        };
        out.fields = out.fields ++ .{Projection{ .key = key, .range = r }};
        return out;
    }

    fn join(a: Fact, b: Fact, at: At) Fact {
        if (a.item == null) return a;
        if (b.item == null) return b;
        if (a.item != b.item or a.groups != b.groups) return initial(null, at, "different item types");
        var out = a;
        if (a.range) |x| out.range = hull(x, b.range.?);
        out.missing = a.missing orelse b.missing;
        out.fields = &.{};
        for (a.fields) |x| {
            for (b.fields) |y| if (x.key == y.key) {
                out = out.withField(x.key, hull(x.range, y.range));
                break;
            };
        }
        return out;
    }

    fn check(in: Fact, c: Comparison) ?Issue {
        const r = in.range orelse return in.origin;
        const k = c.value;
        const bad = switch (c.op) {
            .gte => r.lo.n < k,
            .gt => r.lo.n <= k,
            .lte => r.hi.n > k,
            .lt => r.hi.n >= k,
            .eq => r.lo.n != k or r.hi.n != k,
            .neq => r.lo.n <= k and k <= r.hi.n,
        };
        if (!bad) return null;
        const upper = c.op == .lt or c.op == .lte or (c.op == .eq and r.lo.n == k);
        const bound = if (upper) r.hi else r.lo;
        return bound.issue(fmt("known range {d}..{d}", .{ r.lo.n, r.hi.n }));
    }
};

const Junction = enum { all, any, not };

fn junction(comptime h: anytype) ?Junction {
    if (@TypeOf(h) != type) return null;
    const f = z.meta.facts(h);
    if (!@hasField(@TypeOf(f), "predicates") or !z.di.isTuple(@TypeOf(f.predicates)) or f.predicates.len == 0) return null;
    const ps = f.predicates;
    if (h == z.all(ps)) return .all;
    if (h == z.any(ps)) return .any;
    if (ps.len == 1 and h == z.not(ps[0])) return .not;
    return null;
}

fn required(comptime h: anytype) bool {
    if (@TypeOf(h) != type) return false;
    const f = z.meta.facts(h);
    return @hasField(@TypeOf(f), "predicate") and @hasField(@TypeOf(f), "failure") and
        @typeInfo(@TypeOf(f.failure)) == .error_set and h == z.require(f.predicate, f.failure);
}

// A finding predicate changes the item of when and require. Never pass
// through a fact unless the predicate is known to answer a boolean.
fn boolean(comptime h: anytype) bool {
    if (@TypeOf(h) != type) return result(h) == bool;
    const f = z.meta.facts(h);
    if (composition(h)) return boolean(f.steps[f.steps.len - 1]);
    if (junction(h)) |j| return j != .all or boolean(f.predicates[f.predicates.len - 1]);
    if (@hasField(@TypeOf(f), "operand") and (h == z.eq(f.operand) or h == z.ne(f.operand))) return true;
    return comparison(h) != null;
}

fn refine(in: Fact, comptime h: anytype, at: At, yes: bool) Fact {
    var out = in;
    if (junction(h)) |kind| {
        const ps = z.meta.facts(h).predicates;
        if (kind == .not) return refine(in, ps[0], at, !yes);
        // All true (or any false) intersects. For the other answers any
        // one child may suffice, so keep the hull of the alternatives.
        const intersect = (kind == .all) == yes;
        for (ps, 0..) |child, i| {
            const part = refine(if (intersect) out else in, child, at, yes);
            out = if (intersect or i == 0) part else out.join(part, at);
        }
        return out;
    }
    if (in.groups != 0) return in;
    const T = in.item orelse return in;
    if (composition(h)) {
        const steps = z.meta.facts(h).steps;
        if (steps.len == 2) {
            if (field(T, steps[0])) |F| {
                if (@typeInfo(F) != .int) return in;
                const part = refine(in.projected(steps[0], F, at), steps[1], at, yes);
                out = in.withField(steps[0], part.range.?);
                out.missing = part.missing;
                return out;
            }
        }
    }
    if (in.range) |r| {
        if (comparison(h)) |c| {
            out.range = r.narrow(if (yes) c else c.inverse(), at);
            return out;
        }
    }
    return out.lost(.{ .at = at, .reason = "unsupported predicate" });
}

fn selected(in: Fact, comptime h: anytype, at: At) Fact {
    if (!boolean(h)) return Fact.initial(null, at, "unknown or finding predicate changes the item");
    return refine(in, h, at, true);
}

fn claim(in: Fact, comptime h: anytype, at: At, yes: bool) ?Issue {
    if (junction(h)) |kind| {
        const ps = z.meta.facts(h).predicates;
        if (kind == .not) return claim(in, ps[0], at, !yes);
        const all = (kind == .all) == yes;
        var first: ?Issue = null;
        for (ps) |child| {
            if (claim(in, child, at, yes)) |issue| {
                if (all) return issue;
                if (first == null) first = issue;
            } else if (!all) return null;
        }
        return first;
    }
    if (in.groups != 0) return .{ .at = at, .reason = "flatten the batch before checking its elements" };
    if (composition(h)) {
        const steps = z.meta.facts(h).steps;
        if (steps.len == 2 and isField(steps[0])) {
            const T = in.item orelse return .{ .at = in.origin.at, .reason = "field access on an unknown item type" };
            if (field(T, steps[0])) |F| return claim(in.projected(steps[0], F, at), steps[1], at, yes);
        }
    }
    if (comparison(h)) |c| return in.check(if (yes) c else c.inverse());
    return .{ .at = at, .reason = "unsupported assertion, use an integer comparison" };
}

const Transform = struct {
    op: enum { add, sub, mul, div, mod, neg, abs, clamp, pow },
    k: comptime_int = 0,
    hi: comptime_int = 0,
    checked: bool = false,

    fn apply(self: Transform, x: comptime_int, T: type) ?comptime_int {
        const k = self.k;
        return switch (self.op) {
            .add => x + k,
            .sub => x - k,
            .mul => x * k,
            .div => if (k != 0) @divTrunc(x, k) else null,
            .mod => if (k > 0) @mod(x, k) else null,
            .neg => -x,
            .abs => @abs(x),
            .clamp => @min(self.hi, @max(k, x)),
            .pow => power(T, x, k, self.checked),
        };
    }

    // Keep the same intermediates as math.pow, including the i1 exception.
    fn power(T: type, x: comptime_int, exponent: comptime_int, checked: bool) ?comptime_int {
        if (checked and T == i1 and exponent % 2 == 1) return x;
        var square = x;
        var n = exponent;
        var product: comptime_int = 1;
        while (n > 0) : (n >>= 1) {
            if (n & 1 == 1) {
                product *= square;
                if (!fitsType(T, product)) return null;
            }
            if (n > 1) {
                square *= square;
                if (!fitsType(T, square)) return null;
            }
        }
        return product;
    }
};

fn fitsType(T: type, x: comptime_int) bool {
    return x >= std.math.minInt(T) and x <= std.math.maxInt(T);
}

fn transform(comptime h: anytype) ?Transform {
    if (@TypeOf(h) != type or @typeInfo(h) != .@"struct") return null;
    if (h == math.neg or h == math.checked.neg) return .{ .op = .neg, .checked = h == math.checked.neg };
    if (h == math.abs) return .{ .op = .abs };
    if (!@hasDecl(h, "zrx_meta") or !@hasField(@TypeOf(h.zrx_meta), "math")) return null;
    const m = h.zrx_meta.math;
    if (@hasField(@TypeOf(m), "clamp")) {
        const c = m.clamp;
        if (integer(@TypeOf(c.lo)) and integer(@TypeOf(c.hi)) and c.lo <= c.hi and h == math.clamp(c.lo, c.hi))
            return .{ .op = .clamp, .k = c.lo, .hi = c.hi };
    }
    if (@hasField(@TypeOf(m), "power")) {
        const k = m.power.operand;
        if (!integer(@TypeOf(k)) or k < 0) return null;
        if (h == math.pow(k) or h == math.checked.pow(k))
            return .{ .op = .pow, .k = k, .checked = h == math.checked.pow(k) };
    }
    if (math.meta.arithmetic(h)) |a| {
        const k = a.operand;
        if (!integer(@TypeOf(k))) return null;
        const builtin = switch (a.op) {
            .add => if (a.checked) math.checked.add(k) else math.add(k),
            .sub => if (a.checked) math.checked.sub(k) else math.sub(k),
            .mul => if (a.checked) math.checked.mul(k) else math.mul(k),
            .div => math.div(k),
            .mod => math.mod(k),
        };
        if (h == builtin) return .{ .op = @field(@FieldType(Transform, "op"), @tagName(a.op)), .k = k, .checked = a.checked };
    }
    return null;
}

pub fn plain(comptime h: anytype) bool {
    const t = transform(h) orelse return false;
    return !t.checked;
}

const Analysis = struct {
    graph: Graph,
    program: []const usize,
    findings: []const Finding = &.{},

    fn location(a: *Analysis, at: At) []const u8 {
        const node = a.graph.nodes[at.id];
        const arm = if (at.arm) |id| fmt(" in {s} {d}", .{ a.graph.nodes[id].name, a.graph.nodes[id].index.? }) else "";
        const part = if (at.step) |step| fmt(" step {d}", .{step}) else "";
        return fmt("{s} #{d}{s}{s}", .{ node.name, at.id, part, arm });
    }

    fn add(a: *Analysis, at: At, kind: @FieldType(Finding, "kind"), status: @FieldType(Finding, "status"), must: bool, what: []const u8, issue: ?Issue) void {
        const cause = if (issue) |i| i.at else at;
        const arm: ?usize = if (cause.via) |via| via else cause.arm orelse at.arm;
        const reason = if (issue) |i| blk: {
            if (i.at.id == at.id and i.at.step == at.step) break :blk ", " ++ i.reason;
            break :blk fmt(" at {s}, {s}", .{ a.location(i.at), i.reason });
        } else "";
        const hint = if (!must or issue == null or (kind == .assertion and cause.id == at.id)) "" else if (a.graph.nodes[at.id].input == null and !issue.?.known)
            ". Use proof.reportWith(app, deps) to inspect specialized types"
        else if (kind == .assertion)
            ". Establish the bound with filter or map(require(...)) before assert"
        else
            ". Narrow the input or use a checked transform";
        var prefix: []const u8 = "";
        if (a.program.len != 0) {
            prefix = "program";
            for (a.program) |i| prefix = prefix ++ fmt("[{d}]", .{i});
            prefix = prefix ++ " ";
        }
        const message = prefix ++ fmt("{s} {s}{s}{s}", .{ a.location(at), what, reason, hint });
        a.findings = a.findings ++ .{Finding{
            .kind = kind,
            .status = status,
            .required = must,
            .program = a.program,
            .node = at.id,
            .step = at.step,
            .arm = if (arm) |id| a.graph.nodes[id].index else null,
            .cause = if (issue != null) cause.id else null,
            .cause_step = if (issue != null) cause.step else null,
            .message = message,
        }};
    }

    fn describe(comptime h: anytype) []const u8 {
        if (comparison(h)) |c| return fmt("expects {s} {d}", .{ c.symbol(), c.value });
        if (composition(h)) {
            const steps = z.meta.facts(h).steps;
            if (steps.len == 2 and isField(steps[0])) {
                if (comparison(steps[1])) |c| return fmt("expects .{s} {s} {d}", .{
                    @tagName(z.meta.facts(steps[0]).field), c.symbol(), c.value,
                });
            }
        }
        return fmt("expects {s}", .{@typeName(if (@TypeOf(h) == type) h else @TypeOf(h))});
    }

    fn check(a: *Analysis, in: Fact, comptime h: anytype, at: At) void {
        // A junction may short-circuit the proof only after checking every answer.
        const input: ?type = a.graph.nodes[at.id].input orelse if (in.groups == 0) in.item else null;
        if (input) |T| {
            const R = z.di.Result("proof.assert", h, &.{T});
            @import("../../ops/transform.zig").expectHolds("proof.assert", R, "return `bool` here");
        }
        const issue = claim(in, h, at, true);
        const wanted = describe(h);
        a.add(at, .assertion, if (issue) |i| (if (i.known) .unproven else .unknown) else .proven, true, wanted, issue);
    }

    fn arithmetic(a: *Analysis, in: Fact, t: Transform, must: bool, at: At) Fact {
        const op = switch (t.op) {
            .neg, .abs => @tagName(t.op),
            .clamp => fmt("clamp({d}, {d})", .{ t.k, t.hi }),
            else => fmt("{s}({d})", .{ @tagName(t.op), t.k }),
        };
        const name = if (must) "fits(" ++ op ++ ")" else if (t.checked) "checked." ++ op else op;
        if (in.range == null or in.groups != 0) {
            if (!must and in.item != null and @typeInfo(in.item.?) == .float) return in;
            a.add(at, .arithmetic, .unknown, must, name, in.origin);
            return Fact.initial(null, at, "unknown arithmetic input");
        }
        const T = in.item.?;
        const Out = if (t.op == .abs) @TypeOf(@abs(@as(T, 0))) else T;
        const r = in.range.?;
        if ((t.op != .pow and (!fitsType(T, t.k) or !fitsType(T, t.hi))) or
            (t.op == .div and t.k == 0) or (t.op == .mod and t.k <= 0))
        {
            a.add(at, .arithmetic, .unknown, must, name, .{ .at = at, .reason = "invalid integer operand" });
            return Fact.initial(null, at, "invalid integer operand");
        }
        const x: ?comptime_int = if (t.op == .mod) 0 else t.apply(r.lo.n, T);
        const y: ?comptime_int = if (t.op == .mod) t.k - 1 else t.apply(r.hi.n, T);
        const crosses = r.lo.n <= 0 and r.hi.n >= 0;
        const zero_min = t.op == .abs or (t.op == .pow and t.k > 0 and t.k % 2 == 0);
        const low = if (zero_min and crosses) 0 else @min(x orelse 0, y orelse 0);
        const high = @max(x orelse 0, y orelse 0);
        if (x == null or y == null or !fitsType(Out, low) or !fitsType(Out, high)) {
            const input = fmt("input {d}..{d}, ", .{ r.lo.n, r.hi.n });
            const why = input ++ if (x == null or y == null) "intermediate may overflow " ++ @typeName(Out) else fmt("result {d}..{d} may overflow {s}", .{ low, high, @typeName(Out) });
            const upper = y == null or (x != null and fitsType(Out, x.?));
            const bound = if (upper) r.hi else r.lo;
            var issue = bound.issue(why);
            if (!issue.known) issue.reason = issue.reason ++ ", " ++ why;
            a.add(at, .arithmetic, if (issue.known) .unproven else .unknown, must, name, issue);
            return Fact.initial(Out, at, why);
        }
        a.add(at, .arithmetic, .proven, must, name, null);
        var out = Fact.initial(Out, at, "arithmetic result");
        out.range = .{ .lo = .{ .n = low, .at = at }, .hi = .{ .n = high, .at = at } };
        return out;
    }

    fn mapped(a: *Analysis, in: Fact, comptime h: anytype, at: At, index: *usize) Fact {
        if (composition(h)) {
            var out = in;
            for (z.meta.facts(h).steps) |child| {
                var step = at;
                step.step = index.*;
                out = a.mapped(out, child, step, index);
            }
            return out;
        }
        index.* += 1;
        if (metadata.annotation(h) != null)
            return a.arithmetic(in, transform(metadata.lowered(h)).?, true, at);
        if (transform(h)) |op| return a.arithmetic(in, op, false, at);
        if (required(h)) return selected(in, z.meta.facts(h).predicate, at);
        if (in.groups == 0 and in.item != null) {
            if (field(in.item.?, h)) |F| return in.projected(h, F, at);
        }
        const reason = if (in.item == null and isField(h)) "field access on an unknown item type" else "opaque map";
        a.add(at, .unsupported, .unknown, false, reason, null);
        const R = if (a.graph.nodes[at.id].input != null and in.item != null and in.groups == 0)
            z.di.Payload(z.di.Result("map", h, &.{in.item.?}))
        else
            result(h);
        const out = Fact.initial(R, at, reason);
        return out.lost(out.origin);
    }

    fn operator(a: *Analysis, prior: Fact, at: At) Fact {
        const node = a.graph.nodes[at.id];
        // A specialized stage knows the item type even if no transfer rule
        // described its predecessor. Start again with the whole type domain.
        var in = prior;
        if (node.input) |T| {
            if (in.groups == 0 and in.item != T) {
                in = Fact.initial(T, prior.origin.at, prior.origin.reason);
                in = in.lost(prior.origin);
            }
        }
        const Op = node.declaration.?;
        const info = metadata.get(Op);
        if (@hasField(@TypeOf(info), "assertion")) a.check(in, info.assertion, at);
        var out = in;
        switch (node.emission) {
            .filtered => {
                out = refine(in, z.meta.handler(Op).?, at, true);
                if (out.missing != null and out.missing.?.at.id == at.id)
                    a.add(at, .unsupported, .unknown, false, "unsupported predicate", null);
            },
            .mapped => {
                var index: usize = 0;
                return a.mapped(in, info.declared_handler, at, &index);
            },
            .grouped => out.groups += 1,
            .elements => {
                if (out.groups != 0) {
                    out.groups -= 1;
                } else {
                    const T = if (in.item) |T| @import("../../ops/transform.zig").Element(T) else null;
                    return Fact.initial(T, at, "unknown element");
                }
            },
            .dispatch, .nested, .unchanged, .terminal => {},
            .unknown => {
                a.add(at, .unsupported, .unknown, false, "unsupported operator", null);
                const R = if (@hasField(@TypeOf(info), "result")) info.result else null;
                const fresh = Fact.initial(R, at, "unsupported operator");
                return fresh.lost(fresh.origin);
            },
        }
        return out;
    }
};

pub fn analyze(comptime graph: Graph, comptime program: []const usize) []const Finding {
    @setEvalBranchQuota(z.di.quota);
    const nodes = graph.nodes;
    var a: Analysis = .{ .graph = graph, .program = program };
    var facts: [nodes.len]Fact = undefined;
    var arms: [nodes.len]?usize = @splat(null);
    for (nodes, 0..) |node, id| {
        const parent = if (node.parents.len == 0) 0 else node.parents[0];
        arms[id] = if (node.parents.len == 0) null else arms[parent];
        const at: At = .{ .id = id, .arm = arms[id] };
        facts[id] = switch (node.kind) {
            .source => Fact.initial(node.item, at, if (node.item == null) "unknown source type" else "source item is not an integer"),
            .operator => a.operator(facts[parent], at),
            .case, .otherwise, .arm => blk: {
                arms[id] = id;
                const here: At = .{ .id = id, .arm = id };
                var in = facts[parent].enter(id);
                if (node.kind == .arm) break :blk in;
                for (nodes[parent + 1 .. id]) |prior| {
                    if (prior.kind == .case and prior.parents[0] == parent)
                        in = refine(in, prior.declaration.?.predicate, here, false);
                }
                if (node.kind == .otherwise) break :blk in;
                break :blk selected(in, node.declaration.?.predicate, here);
            },
            .join => blk: {
                if (node.declaration) |S| break :blk Fact.initial(S.Item, at, "merged source");
                if (arms[parent]) |arm| arms[id] = arms[nodes[arm].parents[0]];
                var out = facts[parent];
                for (node.parents[1..]) |p| out = out.join(facts[p], at);
                break :blk out;
            },
            .path => if (node.emission == .unchanged) facts[parent] else Fact.initial(null, at, "unknown path item"),
            .handled_error => Fact.initial(null, at, "error path receives Failed"),
        };
    }
    return a.findings;
}
