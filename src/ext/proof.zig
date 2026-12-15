//! Positional claims for declared pipelines. Only run enforces claims.
//! report is available even for a program that would fail validation.
const inspection = @import("../inspection.zig");
const z = @import("../root.zig");
const metadata = @import("../inspection/metadata.zig");
const ranges = @import("proof/ranges.zig");

pub const Finding = struct {
    kind: enum { assertion, arithmetic, unsupported },
    status: enum { proven, unproven, unknown },
    /// Only explicit assert and fits claims can prevent a build.
    required: bool,
    /// Zero-based system member indices from the root. Empty for a single program.
    program: []const usize = &.{},
    node: usize,
    /// Zero-based leaf of a composed map.
    step: ?usize = null,
    /// Where the evidence ended, including the local arm if applicable.
    cause: ?usize = null,
    cause_step: ?usize = null,
    arm: ?usize = null,
    message: []const u8,
};

/// Read declarations alone, even before run bindings exist.
pub inline fn report(app: anytype) []const Finding {
    return comptime collect(@TypeOf(app), null);
}

/// Match run's specialized stages without executing the program or acquiring resources.
pub inline fn reportWith(app: anytype, deps: anytype) []const Finding {
    return comptime collect(@TypeOf(app), @TypeOf(deps));
}

fn collect(P: type, Given: ?type) []const Finding {
    var results: Results = .{};
    @import("../program.zig").visit(P, Given, .bindings, &.{}, &results);
    return results.items;
}

const Results = struct {
    items: []const Finding = &.{},

    pub fn accept(r: *Results, App: type, Chain: ?type, path: []const usize) void {
        r.items = r.items ++ ranges.analyze(inspection.build(App, Chain), path);
    }
};

const Validator = struct {
    pub fn errors(App: type, Chain: type, path: []const usize) []const u8 {
        var message: []const u8 = "";
        for (ranges.analyze(inspection.build(App, Chain), path)) |finding| {
            if (finding.required and finding.status != .proven)
                message = message ++ "\n  " ++ finding.message;
        }
        return if (message.len == 0) "" else "proof: unproven claims" ++ message;
    }
};

/// Require a compile-time guarantee on every item at this position.
/// No predicate is called at runtime.
pub fn assert(comptime predicate: anytype) Assertion(predicate) {
    return .{};
}

fn Assertion(comptime predicate: anytype) type {
    if (!z.di.isHandler(predicate))
        @compileError("proof.assert expects a predicate such as ge(10)");
    // Validate every child even before the item type is known.
    _ = z.di.signature("proof.assert", predicate, 1);
    return struct {
        pub const zrx_operator = "assert";
        pub const zrx_inspection = metadata.declare(@This(), .{
            .emission = .unchanged,
            .validator = @as(?type, Validator),
            .stage = inspectedStage,
            .assertion = predicate,
        });

        pub const Stage = metadata.Standalone(@This()).Stage;

        fn inspectedStage(_: type, In: type) type {
            return struct {
                pub const Output = In;
                pub fn push(_: *@This(), item: In, down: anytype) !z.Flow {
                    return down.push(item);
                }
            };
        }
    };
}

/// Require this plain integer transform to fit at its position in a map.
/// The map uses the original handler after validation.
pub fn fits(comptime handler: anytype) type {
    if (!ranges.plain(handler))
        @compileError("proof.fits expects a plain integer transform such as math.sub(20), use checked handlers directly");
    return struct {
        pub const zrx_handler = {};
        pub const zrx_inspection = metadata.declare(@This(), .{ .validator = Validator, .lowered = handler });

        pub fn requires(comptime _: usize) []const type {
            @compileError("proof.fits must be in map, directly or inside compose");
        }
        pub fn call(_: anytype, _: anytype) void {
            @compileError("proof.fits must be in map, directly or inside compose");
        }
    };
}
