//! Award points per customer. Fix the rate here and take the cap from the run.
const std = @import("std");
const zrx = @import("zrx");
const program = zrx.program;
const fromSlice = zrx.fromSlice;
const compose = zrx.compose;
const constant = zrx.constant;
const inject = zrx.inject;
const field = zrx.field;
const map = zrx.map;
const print = zrx.print;
const rescue = zrx.rescue;
const foldBy = zrx.ext.collections.foldBy;
const itself = zrx.ext.collections.itself;
const process = zrx.ext.process;
const Stdout = process.Stdout;

const Order = struct { customer: u32, amount: u32 };
const Rate = struct { points: u32 };
const Cap = struct { per_order: u64 };

fn award(rate: Rate, cap: Cap, total: u64, amount: u32) u64 {
    return total + @min(cap.per_order, @as(u64, rate.points) * amount);
}

// Only the last two slots consume inputs. Each customer's total starts
// at zero in the type declared by award, and the order supplies its amount.
const points = compose(.{
    .{ constant(Rate{ .points = 2 }), inject, itself, field(.amount) },
    award,
});

fn summary(result: zrx.Tagged(u32, u64)) struct { u32, u64 } {
    return .{ result.source, result.item };
}

pub fn main(init: std.process.Init) u8 {
    var exit: process.Exit = .{};
    const orders = [_]Order{
        .{ .customer = 1, .amount = 10 },
        .{ .customer = 2, .amount = 20 },
        .{ .customer = 1, .amount = 5 },
    };
    const app = program(fromSlice(&orders), .{
        foldBy(2, field(.customer), 0, points),
        map(summary),
        print(Stdout, "customer {d} earned {d} points\n"),
    });
    app.run(.{
        init.io,
        Cap{ .per_order = 25 },
        process.stdout(Stdout, 128),
        &exit,
        rescue(process.fail(.{ .prefix = null })),
    });
    return exit.code;
}
