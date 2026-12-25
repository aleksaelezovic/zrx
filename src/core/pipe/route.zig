const assert = @import("../assert.zig");
const Bound = @import("../di.zig").Bound;
const utils = @import("../utils.zig");
const pipes = @import("../pipe.zig");
const Pipe = pipes.Pipe;
const Flow = pipes.Flow;
const forks = @import("fork_join.zig");

pub const Case = struct {
    pipe: Pipe,
    matcher: type = Bound(always, 1),

    pub fn unconditional(comptime self: Case) bool {
        return self.matcher == Bound(always, 1);
    }

    fn always(_: anytype) bool {
        return true;
    }
};

/// The first matching path owns the item, even after that path stops.
pub fn when(comptime predicate: anytype, comptime path: anytype) Case {
    return .{ .matcher = Bound(predicate, 1), .pipe = utils.asPipe(path) };
}

/// The final fallback accepts everything earlier cases skipped.
pub fn otherwise(comptime path: anytype) Case {
    return .{ .pipe = utils.asPipe(path) };
}

pub fn route(comptime cases: anytype) Pipe {
    comptime assert.route(cases);

    var children: [cases.len]Pipe = undefined;
    var matchers: [cases.len]type = undefined;
    inline for (cases, 0..) |case, i| {
        children[i] = case.pipe;
        matchers[i] = case.matcher;
    }
    const list = children;
    return forks.forkJoin(&list, Route(@Tuple(&matchers), cases[cases.len - 1].unconditional()));
}

fn Route(Predicates: type, comptime fallback: bool) type {
    return struct {
        pub const starts_workers = false;

        predicates: Predicates,

        pub fn Instance(In: type) type {
            assert.exhaustive(In, fallback);
            for (@typeInfo(Predicates).@"struct".field_types) |P| assert.predicate(P.Result(&.{In}));
            return @This();
        }

        pub fn init(di: anytype) @This() {
            return .{ .predicates = di.bind(Predicates) };
        }

        pub fn Output(comptime stages: []const type) ?type {
            return forks.commonOutput(stages, assert.routeOutput);
        }

        pub fn push(self: *@This(), item: anytype, out: anytype) Flow {
            inline for (&self.predicates, 0..) |*predicate, i| {
                if (predicate.call(.{item})) {
                    // A stopped match still owns the item. Do not try the next case.
                    return if (out.send(i, item) == .done) out.remaining() else .more;
                }
            }
            return .more;
        }
    };
}
