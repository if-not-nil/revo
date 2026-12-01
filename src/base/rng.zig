const revo = @import("../root.zig");
const root = @import("root.zig");
const specs = @import("specs.zig");
const std = @import("std");
const testing = revo.lang.test_helpers;

const host = root.host;
const Value = revo.Value;
const VM = revo.VM;
const HostResult = host.HostResult;

const Prng = std.Random.DefaultPrng;

pub const impls: []const specs.Impl = &.{
    .{ .name = "__call", .f = host.defineVariadic(&.{.any}, new) },
    .{ .name = "int", .f = host.defineVariadic(&.{ .resource, .number }, int) },
    .{ .name = "float", .f = host.define(&.{.resource}, float) },
    .{ .name = "pick", .f = host.define(&.{ .resource, .table }, pick) },
    .{ .name = "shuffle", .f = host.define(&.{ .resource, .table }, shuffle) },
    .{ .name = "__gc", .f = host.define(&.{.resource}, gc) },
};

fn prngOf(v: Value, vm: *VM) ?*Prng {
    return @ptrCast(@alignCast(vm.handlePtr(v, .rng) orelse return null));
}

fn new(args: []const Value, vm: *VM) !HostResult {
    if (args.len > 2) return .errArity(args.len - 1, 1);
    const seed: u64 = if (args.len == 2)
        host.numToInt(u64, args[1].asNumOpt() orelse return .errType(0, "number", root.typeof(args[1], vm))) orelse
            return .errType(0, "non-negative integer", root.typeof(args[1], vm))
    else
        @intCast(std.Io.Clock.awake.now(vm.runtime.io).toNanoseconds());

    const p = try vm.runtime.alloc.create(Prng);
    errdefer vm.runtime.alloc.destroy(p);
    p.* = Prng.init(seed);
    return .data(try vm.ptrHandle(.rng, p));
}

fn int(args: []const Value, vm: *VM) !HostResult {
    const p = prngOf(args[0], vm) orelse return .errType(0, "rng", root.typeof(args[0], vm));
    if (args.len > 3) return .errArity(args.len - 1, 2);

    const a = host.numToInt(isize, args[1].asNumOpt().?) orelse return .errType(1, "integer", "number");
    const b: isize = if (args.len == 3)
        host.numToInt(isize, args[2].asNumOpt() orelse return .errType(2, "number", root.typeof(args[2], vm))) orelse
            return .errType(2, "integer", "number")
    else
        0;

    return .data(Value.new.num(p.random().intRangeAtMost(isize, @min(a, b), @max(a, b))));
}

fn float(args: []const Value, vm: *VM) !HostResult {
    const p = prngOf(args[0], vm) orelse return .errType(0, "rng", root.typeof(args[0], vm));
    return .data(Value.new.num(p.random().float(f64)));
}

fn pick(args: []const Value, vm: *VM) !HostResult {
    const p = prngOf(args[0], vm) orelse return .errType(0, "rng", root.typeof(args[0], vm));
    const items = (try vm.tables.get(args[1].asTable().?)).array.items;
    if (items.len == 0) return .data(Value.new.nil());
    return .data(items[p.random().uintLessThan(usize, items.len)]);
}

fn shuffle(args: []const Value, vm: *VM) !HostResult {
    const p = prngOf(args[0], vm) orelse return .errType(0, "rng", root.typeof(args[0], vm));
    const t = try vm.tables.get(args[1].asTable().?);
    if (t.frozen) return .other("pub records are read-only");

    p.random().shuffle(Value, t.array.items);
    return .data(args[1]);
}

/// reads the cell directly, since at vm teardown the module lookup is already gone
fn gc(args: []const Value, vm: *VM) !HostResult {
    const cell = vm.resources.get(args[0].asResource().?) catch return .data(Value.new.core(.ok));
    const p: *Prng = @ptrCast(@alignCast(cell.ptr orelse return .data(Value.new.core(.ok))));
    vm.runtime.alloc.destroy(p);
    cell.ptr = null;
    return .data(Value.new.core(.ok));
}

test "a seeded rng repeats itself" {
    try testing.topTrue(
        \\ const a = rng(2226)
        \\ const b = rng(2226)
        \\ let same = :true
        \\ for _ in 0..20 do same = same and a:int(100) == b:int(100) end
        \\ same
    );
}

test "rng int stays in bounds" {
    try testing.topTrue(
        \\ const r = rng(7)
        \\ let ok = :true
        \\ for _ in 0..200 do
        \\   const x = r:int(3, 5)
        \\   const y = r:int(4)
        \\   ok = ok and x >= 3 and x <= 5 and y >= 0 and y <= 4
        \\ end
        \\ ok
    );
}

test "rng float is in [0, 1)" {
    try testing.topTrue(
        \\ const r = rng()
        \\ const f = r:float()
        \\ f >= 0 and f < 1
    );
}

test "rng pick ignores named members" {
    try testing.topTrue(
        \\ const r = rng(1)
        \\ r:pick({"hi" = 1, "bye" = 2}) == :nil and r:pick({5}) == 5
    );
}
