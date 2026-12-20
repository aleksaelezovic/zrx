//! Misuse must fail to compile, with a message that says what was found
//! and what to write instead. Each entry names a file in `compile_fail/`
//! and text its compile error must contain.
pub const cases = .{
    .{ "run_without_sink", "run needs a pipe that ends in a sink, and this one emits u32: end it with forEach(handler) or drain()" },
    .{ "run_without_source", "run expects a source first, such as fromSlice(items), found *const [3]u32" },
    .{ "after_sink", "nothing can follow forEach: it is a sink" },
    .{ "not_a_pipe", "expected a pipe or a tuple of pipes, found fn (u32) u32" },
    .{ "pipe_empty", "pipe expects a tuple of at least one pipe, found @TypeOf(.{})" },
    .{ "dependency_missing", "run was given no dependency_missing.Limit, which the pipe or its source asks for: add one to its dependencies" },
    .{ "dependency_twice", "run expects one dependency of type dependency_twice.Limit, found two" },
    .{ "dependencies_not_tuple", "run expects a tuple of dependencies, found dependencies_not_tuple.Limit" },
    .{ "queue_without_io", "run was given no Io, which the pipe or its source asks for: add one to its dependencies" },
    .{ "map_void", "map expects a handler that returns a value: use tap or forEach for an effect" },
    .{ "filter_not_bool", "filter expects a predicate that returns bool, found one that returns u32" },
    .{ "for_each_returns", "forEach expects a handler that returns nothing, found one that returns u32: use map to emit it" },
    .{ "handler_not_function", "expected a handler function, found comptime_int" },
    .{ "fold_untyped_seed", "fold cannot tell the type of its state: write the seed as @as(T, seed)" },
    .{ "fold_returns_other", "fold expects a reducer that returns its state, a u32, found one that returns u64" },
    .{ "flatten_not_slices", "flatten expects slices or arrays, found u32" },
    .{ "branch_output_types", "branch expects its paths to emit one type, found u32 and []const u8" },
    .{ "branch_of_cases", "branch gives every path each item: use route for when and otherwise" },
    .{ "route_of_pipes", "route expects cases: wrap each pipe in when(predicate, pipe) or otherwise(pipe)" },
    .{ "otherwise_not_last", "otherwise takes every item, so no case after it is reached: put it last" },
    .{ "when_not_bool", "when expects a predicate that returns bool, found one that returns u32" },
    .{ "queue_zero", "queue expects a count of at least 1" },
    .{ "concurrent_zero_size", "concurrent buffers its items, and a concurrent_zero_size.Nothing has no size" },
    .{ "merge_item_types", "merge expects sources of one item type, found u32 and u8" },
};
