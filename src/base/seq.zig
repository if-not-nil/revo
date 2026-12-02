const lazy = [_][]const u8{ "map", "filter", "take", "drop", "chunk", "flat_map", "zip", "flatten", "unique", "chain" };

/// every `iter` impl
pub const impls: []const specs.Impl = blk: {
    var out: [iter.impls.len]specs.Impl = undefined;
    var n: usize = 0;
    for (iter.impls) |im| {
        if (std.mem.eql(u8, im.name, "of")) continue;
        var f = im.f;
        for (lazy) |name| {
            if (std.mem.eql(u8, im.name, name)) f.func = eager(im.f.func);
        }
        out[n] = .{ .name = im.name, .f = f };
        n += 1;
    }
    const final = out[0..n].*;
    break :blk &final;
};

fn eager(comptime inner: root.host.HostFn) root.host.HostFn {
    return struct {
        fn f(args: []const Value, vm: *VM) anyerror!HostResult {
            const r = try inner(args, vm);
            if (r != .ok) return r;
            return iter.Impl.collect(vm, r.ok);
        }
    }.f;
}

const revo = @import("../root.zig");
const std = @import("std");
const Value = revo.Value;
const VM = revo.VM;
const iter = @import("iter.zig");
const root = @import("root.zig");
const specs = @import("specs.zig");
const HostResult = root.host.HostResult;
const testing = revo.lang.test_helpers;

test "seq is collected iter" {
    try testing.topTrue("seq.map({1, 2, 3}, fn(x) x * 2) == {2, 4, 6}");
    try testing.topTrue("seq.filter({1, 2, 3, 4}, fn(x) x > 2) == {3, 4}");
    try testing.topTrue("seq.take({1, 2, 3}, 2) == {1, 2}");
    try testing.topTrue("seq.chunk({1, 2, 3, 4}, 2) == {{1, 2}, {3, 4}}");
    try testing.topTrue("seq.zip({1, 2}, {3, 4}, {5, 6}) == {{1, 3, 5}, {2, 4, 6}}");
    try testing.topTrue("seq.sum({1, 2, 3}) == 6");
}

test "tables fall back to seq" {
    try testing.topTrue("{1, 2, 3}:map(fn(x) x * 2) == {2, 4, 6}");
}
