//! Declarative push streams and type-keyed resources.
const r = @import("core/resource.zig");

pub const inject = @import("core/di.zig").inject;
pub const input = r.input;
pub const value = r.value;
pub const resource = r.resource;
pub const resources = r.resources;
