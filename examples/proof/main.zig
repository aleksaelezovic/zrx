//! Any discount sent to the ledger must leave at least ten cents.
const std = @import("std");
const zrx = @import("zrx");
const program = zrx.program;
const fromSlice = zrx.fromSlice;
const proof = zrx.ext.proof;
const route = zrx.route;
const when = zrx.when;
const otherwise = zrx.otherwise;
const map = zrx.map;
const filter = zrx.filter;
const ge = zrx.ge;
const print = zrx.print;
const rescue = zrx.rescue;
const sub = zrx.ext.math.sub;
const process = zrx.ext.process;
const stdout = process.stdout;
const Stdout = process.Stdout;

pub fn main(init: std.process.Init) u8 {
    var exit: process.Exit = .{};
    const prices = [_]u32{ 9, 10, 99, 100, 120 };
    const ledger = print(Stdout, "{d} cents\n");
    const app = program(fromSlice(&prices), .{
        route(.{
            when(ge(100), .{map(proof.fits(sub(20)))}),
            otherwise(.{filter(ge(10))}),
        }),
        proof.assert(ge(10)),
        ledger,
    });

    app.run(.{
        init.io,
        stdout(Stdout, 64),
        &exit,
        rescue(process.fail(.{ .prefix = null })),
    });
    return exit.code;
}
