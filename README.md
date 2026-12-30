# zrx

A declarative push-stream library for **Zig 0.17.0**. This branch replaces the
previous implementation with a small, experimental core. It has no external
dependencies.

## Quickstart

Run `zig build example-quickstart` to print `total: 14`.

```zig
const std = @import("std");
const zrx = @import("zrx");
const pipe = zrx.pipe;
const flatten = zrx.flatten;
const map = zrx.map;
const fold = zrx.fold;
const stream = zrx.stream;

const squares = pipe(.{
    flatten(),
    map(square),
    fold(0, add),
    printTotal,
});

pub fn main() void {
    squares.runOne(.{}, [_]u32{ 1, 2, 3 });
}

fn square(n: u32) u32 {
    return n * n;
}

fn add(total: u32, n: u32) u32 {
    return total + n;
}

const printTotal = stream(struct {
    pub const Output = zrx.End;

    pub fn push(_: *@This(), total: u32, _: void) zrx.Flow {
        std.debug.print("total: {d}\n", .{total});
        return .done;
    }
});
```

A stream owns its state. A pipe connects streams. Handlers ask for dependencies
by type. Resources acquire those dependencies before execution and release them
afterwards. An app runs complete pipelines and scopes the resources they share.

## Install

Use a commit from this branch in a Zig project.

```sh
zig fetch --save=zrx "https://github.com/aleksaelezovic/zrx/archive/<commit>.tar.gz"
```

In `build.zig`, add the dependency to your executable.

```zig
const zrx = b.dependency("zrx", .{ .target = target, .optimize = optimize }).module("zrx");
exe.root_module.addImport("zrx", zrx);
```

## Checks

`zig build test` runs the suites, diagnostics, examples and optimized-code
comparisons. `zig build check` also checks formatting and cross-compiles
hosted and freestanding targets. The [guide](docs/guide.md) explains what the
optimizer checks cover and how to write a custom stream.

See the [examples](examples/README.md) for error handling and nested apps.
