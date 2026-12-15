const z = @import("zrx");

// A caller's runnable is opaque to the outer system. Its own program
// still crosses the public run boundary.
const Custom = struct {
    pub const zrx_program = {};

    pub fn run(_: @This(), deps: anytype) !void {
        z.program(z.fromValue(@as(u8, 11)), .{
            z.ext.proof.assert(z.ge(10)),
            z.drain(),
        }).run(deps);
    }
};

test {
    z.system(.{Custom{}}).run(.{});
}
