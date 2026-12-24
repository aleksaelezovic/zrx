//! Misuse must fail to compile, with a message that says what was found
//! and what to write instead. Each entry names a file in `compile_fail/`
//! and text its compile error must contain.
pub const cases = .{
    .{ "pipe_empty", "pipe expects a tuple of at least one pipe, found @TypeOf(.{})" },
    .{ "not_a_pipe", "expected a pipe or a tuple of pipes, found fn (u32) u32" },
    .{ "run_without_source", "run expects a source first, such as fromSlice(items), found *const [3]u32" },
    .{ "run_without_sink", "end the pipe with forEach" },
    .{ "after_sink", "nothing can follow a sink" },
    .{ "handler_not_function", "expected a handler function, found comptime_int" },
    .{ "map_void", "map expects a handler that returns a value: use forEach for an effect" },
    .{ "filter_not_bool", "filter expects a predicate that returns bool, found one that returns u32" },
    .{ "filter_error_union", "filter expects a predicate that returns bool, found one that returns error{Failed}!bool" },
    .{ "for_each_error_union", "forEach expects a handler that returns nothing, found one that returns error{Failed}!void: use map to emit it" },
    .{ "for_each_returns", "forEach expects a handler that returns nothing, found one that returns u32: use map to emit it" },
    .{ "flatten_not_slices", "flatten expects slices or arrays, found u32" },
    .{ "fold_returns_other", "fold expects a reducer that returns its state, a u32, found one that returns u64" },
    .{ "fold_error_union", "fold expects a reducer that returns its state, a u32, found one that returns error{Failed}!u32" },
    .{ "fold_untyped_seed", "fold cannot tell the type of its state: write the seed as @as(T, seed)" },
    .{ "error_to_generic", "unhandled error item: consume it with an explicitly typed handler" },
    .{ "error_to_generic_map", "unhandled error item: consume it with an explicitly typed handler" },
    .{ "error_to_take", "unhandled error item: consume it with an explicitly typed handler" },
    .{ "transform_missing_apply", "transform requires a struct with an apply method" },
    .{ "transform_invalid_emit", "a transform must return Emit(T) or void" },
    .{ "finish_type", "finish must emit the same item type as apply" },
};
