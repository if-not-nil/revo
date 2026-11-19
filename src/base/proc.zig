const std = @import("std");

const revo = @import("../root.zig");
const Value = revo.Value;
const VM = revo.VM;
const root = @import("root.zig");
const host = root.host;
const specs = @import("specs.zig");

const Proc = struct {
    child: std.process.Child,
    waited: bool = false,
};

pub const impls: []const specs.Impl = if (!revo.default_caps.io) &.{} else &.{
    .{ .name = "start", .f = host.define(&.{.table}, start) },
    .{ .name = "wait", .f = host.define(&.{.resource}, wait) },
    .{ .name = "__gc", .f = host.define(&.{.resource}, gc) },
};

fn procOf(args: []const Value, vm: *VM) ?*Proc {
    const ptr = vm.handlePtr(args[0], .proc) orelse return null;
    return @ptrCast(@alignCast(ptr));
}

fn start(args: []const Value, vm: *VM) !host.HostResult {
    const alloc = vm.runtime.alloc;
    const table = try vm.tables.get(args[0].asTable().?);
    if (table.array.items.len == 0) return host.HostResult.Err(vm, "EmptyArgs");

    const argv = try alloc.alloc([]const u8, table.array.items.len);
    defer alloc.free(argv);
    for (table.array.items, 0..) |arg, i| {
        const sid = arg.asString() orelse return .errType(0, "table of strings", root.typeof(arg, vm));
        argv[i] = vm.stringValue(sid);
    }

    const p = try alloc.create(Proc);
    errdefer alloc.destroy(p);
    p.* = .{ .child = std.process.spawn(vm.runtime.io, .{
        .argv = argv,
        .stdout = .pipe,
        .stderr = .pipe,
    }) catch |err| return host.HostResult.Err(vm, @errorName(err)) };

    return host.HostResult.Ok(vm, try vm.ptrHandle(.proc, p));
}

fn wait(args: []const Value, vm: *VM) !host.HostResult {
    const p = procOf(args, vm) orelse return .errType(0, "proc", root.typeof(args[0], vm));
    if (p.waited) return host.HostResult.Err(vm, "AlreadyWaited");

    // drain stdout and stderr concurrently
    // reading one pipe to EOF while the child blocks writing the other (full pipe buffer) would deadlock
    var mr_buf: std.Io.File.MultiReader.Buffer(2) = undefined;
    var multi_reader: std.Io.File.MultiReader = undefined;
    multi_reader.init(vm.runtime.alloc, vm.runtime.io, mr_buf.toStreams(), &.{ p.child.stdout.?, p.child.stderr.? });
    defer multi_reader.deinit();

    const depth = revo.vm.dispatch.gilDropForBlocking(vm);
    errdefer revo.vm.dispatch.gilTakeAfterBlocking(vm, depth);

    try multi_reader.fillRemaining(.none);
    const term = try p.child.wait(vm.runtime.io);
    p.waited = true;

    revo.vm.dispatch.gilTakeAfterBlocking(vm, depth);

    const code: f64 = switch (term) {
        .exited => |c| @floatFromInt(c),
        .signal, .stopped => |sig| -@as(f64, @floatFromInt(@intFromEnum(sig))),
        .unknown => -1,
    };

    const out = try vm.adoptValueString(try multi_reader.toOwnedSlice(0));
    const err = try vm.adoptValueString(try multi_reader.toOwnedSlice(1));
    const id = try vm.tables.create();
    try vm.putField(id, "out", out);
    try vm.putField(id, "err", err);
    try vm.putField(id, "code", Value.new.num(code));
    return host.HostResult.Ok(vm, Value.new.table(id));
}

/// reads the cell directly, since at vm teardown the module lookup is already gone
fn gc(args: []const Value, vm: *VM) !host.HostResult {
    const cell = vm.resources.get(args[0].asResource().?) catch return .data(Value.new.core(.ok));
    const p: *Proc = @ptrCast(@alignCast(cell.ptr orelse return .data(Value.new.core(.ok))));
    if (!p.waited) p.child.kill(vm.runtime.io);
    vm.runtime.alloc.destroy(p);
    cell.ptr = null;
    return .data(Value.new.core(.ok));
}

test "proc runs a command and collects its output" {
    const testing = revo.lang.test_helpers;
    try testing.topString(
        \\ const e = proc.start({"echo", "hi"})?:wait()?
        \\ e.out
    , "hi\n");
    try testing.topNumber(
        \\ proc.start({"sh", "-c", "exit 3"})?:wait()?.code
    , 3);
    try testing.topString(
        \\ proc.start({"sh", "-c", "echo oops 1>&2"})?:wait()?.err
    , "oops\n");
}

test "proc wait twice is an error" {
    const testing = revo.lang.test_helpers;
    try testing.topAtom(
        \\ const p = proc.start({"true"})?
        \\ p:wait()?
        \\ match p:wait() | {:err, e} => e | _ => :ok
    , "AlreadyWaited");
}

test "proc that is never waited for gets killed on teardown" {
    const testing = revo.lang.test_helpers;
    try testing.topNumber(
        \\ proc.start({"sleep", "30"})?
        \\ 1
    , 1);
}
