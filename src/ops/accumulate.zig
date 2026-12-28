const core = @import("../core.zig");
const assert = core.assert;

/// Emit the final state once, including the seed on empty input.
pub fn fold(comptime seed: anytype, comptime f: anytype) type {
    const Acc = Accumulator(@src().fn_name, seed, f);
    return core.Stream(struct {
        reducer: Acc.Reducer,
        acc: Acc = .{},

        pub fn push(ctx: anytype, item: anytype) core.Flow {
            ctx.state.acc.update(&ctx.state.reducer, item);
            return .more;
        }

        pub fn flush(ctx: anytype) void {
            _ = ctx.dest.push(ctx.state.acc.value);
        }
    });
}

/// Emit each updated state, starting with the result of the first item.
pub fn scan(comptime seed: anytype, comptime f: anytype) type {
    const Acc = Accumulator(@src().fn_name, seed, f);
    return core.Stream(struct {
        reducer: Acc.Reducer,
        acc: Acc = .{},

        pub fn push(ctx: anytype, item: anytype) core.Flow {
            ctx.state.acc.update(&ctx.state.reducer, item);
            return ctx.dest.push(ctx.state.acc.value);
        }
    });
}

// DI binds the handler's reducer. Keep the seed inside ordinary state so
// even a Bound value supplied as data retains its original dependencies.
fn Accumulator(comptime name: []const u8, comptime seed: anytype, comptime f: anytype) type {
    const Acc = struct {
        const Reducer = core.Bound(f, 2);
        const State = Reducer.inputs[0] orelse @TypeOf(seed);

        value: State = seed,

        fn check(In: type) void {
            assert.handled(In, Reducer.inputs[1]);
            const Next = Reducer.Result(&.{ State, In });
            // Assignment alone would silently widen a narrower result.
            if (Next != State)
                @compileError(name ++ " expects a reducer that returns its state, a " ++
                    @typeName(State) ++ ", found one that returns " ++ @typeName(Next));
        }

        inline fn update(self: *@This(), reducer: *const Reducer, item: anytype) void {
            comptime check(@TypeOf(item));
            self.value = reducer.call(.{ self.value, item });
        }
    };
    if (Acc.State == comptime_int or Acc.State == comptime_float)
        @compileError(name ++ " cannot tell the type of its state: write the seed as @as(T, seed)");
    return Acc;
}
