//! An app compiles to a composite resource and a flat list of jobs.
//! Its run method does not walk child apps.
const std = @import("std");
const r = @import("resource.zig");
const di = @import("di.zig");

/// This list is the input to planning. It preserves the declaration the user wrote.
pub const App = []const union(enum) {
    app: App,
    stream: type,
    resource: type,
};

/// A nested app introduces a scope for its own resources. Validate supplied
/// types here and resolve dependencies only once the outer app is run.
pub fn app(comptime parts: anytype) type {
    @setEvalBranchQuota(di.quota);
    var entries: [parts.len]std.meta.Elem(App) = undefined;
    for (parts, &entries) |part, *entry| {
        entry.* = if (@TypeOf(part) == type and @typeInfo(part) == .@"struct" and @hasDecl(part, "declaration") and @TypeOf(part.declaration) == App)
            .{ .app = part.declaration }
        else if (r.isResource(part))
            .{ .resource = part }
        else if (@TypeOf(part) == type and @typeInfo(part) == .@"struct" and @hasDecl(part, "of") and @hasDecl(part, "run"))
            .{ .stream = part }
        else
            @compileError("expected a stream or pipe");
    }
    const tree = entries;

    comptime {
        // Check only this declaration, before it has a parent.
        _ = localResources(&tree);
    }

    return struct {
        pub const declaration: App = &tree;
        pub const plan = compileApp(declaration);

        pub fn run(inputs: anytype) !void {
            var owner: plan.Resources = .{};
            _ = try owner.acquire(inputs);
            defer owner.release();
            return execute(plan, &owner);
        }
    };
}

// A first pass collects only the resources at this level. A provider at
// the end of the declaration also applies to a stream written first.
fn localResources(comptime node: App) type {
    var groups: []const type = &.{};
    for (node) |entry| switch (entry) {
        .resource => |R| groups = groups ++ [_]type{R},
        else => {},
    };
    comptime {
        if (groups.len == node.len)
            @compileError("app needs a stream. Use resources for resources alone");
    }

    return r.resources(groups);
}

const Job = struct { Stream: type, scope: usize };
const Plan = struct { Resources: type, jobs: []const Job, supervisor: usize };

fn compileApp(comptime root: App) Plan {
    @setEvalBranchQuota(di.quota);
    var b: Builder = .{};
    const supervisor = b.visit(root, null);
    return .{ .Resources = r.Bundle(b.scopes), .jobs = b.jobs, .supervisor = supervisor };
}

const Builder = struct {
    scopes: []const r.Scope = &.{},
    jobs: []const Job = &.{},

    // Register only the slots owned by this level. A child with no local
    // providers can use its parent's view directly.
    fn calculateScope(self: *Builder, comptime node: App, parent: ?usize) usize {
        const local = localResources(node).leaves;
        if (local.len == 0 and parent != null) return parent.?;

        const index = self.scopes.len;
        self.scopes = self.scopes ++ [_]r.Scope{.{
            .members = local,
            .parent = parent,
        }};
        return index;
    }

    fn visit(self: *Builder, comptime node: App, parent: ?usize) usize {
        if (node.len == 1 and node[0] == .app) return self.visit(node[0].app, parent);
        const here = self.calculateScope(node, parent);

        // The second pass assigns streams to views and visits nested apps.
        var supervisor = here;
        var branches: usize = 0;
        for (node) |entry| switch (entry) {
            .resource => {},
            .stream => |S| {
                self.jobs = self.jobs ++ [_]Job{.{ .Stream = S, .scope = here }};
                branches += 1;
            },
            .app => |child| {
                supervisor = self.visit(child, here);
                branches += 1;
            },
        };
        // Concurrency needs Io at the lowest common ancestor of all jobs.
        // A wrapper around just one subtree can inherit its supervisor.
        return if (branches == 1) supervisor else here;
    }
};

fn execute(comptime plan: Plan, owner: *plan.Resources) !void {
    const jobs = plan.jobs;

    comptime {
        if (jobs.len > 1 and !di.has(@TypeOf(owner.view(plan.supervisor)), std.Io))
            @compileError("app needs std.Io for concurrent streams. Provide it in their common app or an ancestor");
    }

    if (jobs.len == 1) {
        const job = jobs[0];
        return job.Stream.run(owner.view(job.scope));
    }
    const supervisor = owner.view(plan.supervisor);
    const io = di.inject(std.Io, supervisor);
    var group: std.Io.Group = .init;
    inline for (jobs) |job| {
        const deps = owner.view(job.scope);
        const start = struct {
            fn run(view: @TypeOf(deps)) void {
                job.Stream.run(view);
            }
        }.run;
        group.concurrent(io, start, .{deps}) catch |err| {
            group.cancel(io);
            try io.checkCancel();
            return err;
        };
    }
    try group.await(io);
    try io.checkCancel();
}
