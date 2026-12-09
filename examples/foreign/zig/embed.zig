//! Emdedding revo in zig

const std = @import("std");
const revo = @import("revo");

const revo_code =
    \\global add = fn(x, y) x + y
    \\
    \\add(40, 2)
;

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    // Create runtime
    var runtime = try revo.Runtime.init(allocator, io, args);
    defer runtime.deinit();

    // Eval revo program and print return value
    {
        const res = try runtime.evalSource("main.rv", revo_code);
        switch (res) {
            .ok => |val| {
                const ret = try val.asNum();
                std.debug.print("Program returned: {d}\n", .{ret});
            },
            .err => return error.CompilationError,
        }
    }

    // Compile to bytecode
    const bytecode = runtime.compile("main.rv", revo_code);
    switch (bytecode) {
        .ok => |compiled| {
            defer allocator.free(compiled.instructions);
            defer allocator.free(compiled.spans);

            const res = try runtime.run("main.rv", compiled);
            switch (res) {
                .ok => |val| std.debug.assert((try val.asNum()) == 42),
                .err => return error.CompilationError,
            }
        },
        .err => return error.CompilationError,
    }

    // Run function and inspect the return value
    {
        const res = try runtime.evalSource("main.rv", revo_code);
        std.debug.assert(res == .ok);

        const add_func = runtime.vm.?.getGlobal("add").?;
        const ret = try runtime.callFunction(add_func, &.{ .numberRaw(1), .numberRaw(2) });

        std.debug.assert((try ret.asNum()) == 3);
        std.debug.print("Function add(1, 2) returned: {d}\n", .{try ret.asNum()});
    }
}
