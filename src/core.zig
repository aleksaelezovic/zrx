//! Declarative push streams and type-keyed resources.
const r = @import("core/resource.zig");

pub const inject = @import("core/di.zig").inject;
pub const input = r.input;
pub const value = r.value;
pub const resource = r.resource;
pub const resources = r.resources;

const streams = @import("core/stream.zig");
pub const stream = streams.stream;
pub const Flow = streams.Flow;
pub const End = streams.End;

const composition = @import("core/pipe.zig");
pub const pipe = composition.pipe;
pub const Op = composition.Op;

const ops = @import("core/ops.zig");
pub const map = ops.map;
pub const filter = ops.filter;
pub const tap = ops.tap;
pub const fold = ops.fold;
pub const flatten = ops.flatten;
pub const terminate = ops.terminate;

pub const App = @import("core/app.zig").App;
pub const app = @import("core/app.zig").app;
