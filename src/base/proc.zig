const builtin = @import("builtin");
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

pub const impls: []const specs.Impl = if (!revo.default_caps.host_os) &.{} else &.{
    .{ .name = "start", .f = host.define(&.{.table}, start) },
    .{ .name = "wait", .f = host.define(&.{.resource}, wait) },
    .{ .name = "pid", .f = host.define(&.{.resource}, pid) },
    .{ .name = "kill", .f = host.defineVariadic(&.{.resource}, kill) },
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
        .signal, .stopped => |sig| -@as(f64, @floatFromInt(@backingInt(sig))),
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

fn pid(args: []const Value, vm: *VM) !host.HostResult {
    const p = procOf(args, vm) orelse return .errType(0, "proc", root.typeof(args[0], vm));
    const id = p.child.id orelse return host.HostResult.Err(vm, "NotRunning");
    if (builtin.os.tag == .windows) return host.HostResult.Err(vm, "NotSupported");
    return .data(Value.new.num(@as(f64, @floatFromInt(id))));
}

const signals = [_]struct { name: []const u8, sig: std.posix.SIG }{
    .{ .name = "term", .sig = .TERM },
    .{ .name = "kill", .sig = .KILL },
    .{ .name = "int", .sig = .INT },
    .{ .name = "hup", .sig = .HUP },
    .{ .name = "quit", .sig = .QUIT },
    .{ .name = "usr1", .sig = .USR1 },
    .{ .name = "usr2", .sig = .USR2 },
};

fn kill(args: []const Value, vm: *VM) !host.HostResult {
    if (args.len > 2) return .errArity(args.len - 1, 1);
    const p = procOf(args, vm) orelse return .errType(0, "proc", root.typeof(args[0], vm));
    if (builtin.os.tag == .windows) return host.HostResult.Err(vm, "NotSupported");

    var sig: std.posix.SIG = .TERM;
    if (args.len == 2) {
        if (args[1].asAtom()) |given| {
            sig = for (signals) |s| {
                if (given == try vm.internAtom(s.name)) break s.sig;
            } else return host.HostResult.Err(vm, "UnknownSignal");
        } else if (args[1].asNumOpt()) |n| {
            const num = host.numToInt(u8, n) orelse return host.HostResult.Err(vm, "UnknownSignal");
            if (num == 0 or num > 64) return host.HostResult.Err(vm, "UnknownSignal");
            sig = @fromBackingInt(@intCast(num));
        } else return .errType(1, "atom or number", root.typeof(args[1], vm));
    }

    const id = p.child.id orelse return host.HostResult.Err(vm, "NotRunning");
    if (p.waited) return host.HostResult.Err(vm, "NotRunning");
    std.posix.kill(id, sig) catch |err| return host.HostResult.Err(vm, @errorName(err));
    return host.HostResult.Ok(vm, Value.new.core(.ok));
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

test "proc pid and kill" {
    const testing = revo.lang.test_helpers;
    try testing.topTrue(
        \\ const p = proc.start({"sleep", "30"})?
        \\ const id = p:pid()
        \\ p:kill()?
        \\ const e = p:wait()?
        \\ id > 0 and e.code < 0
    );
    try testing.topNumber(
        \\ const p = proc.start({"sleep", "30"})?
        \\ p:kill(:kill)?
        \\ p:wait()?.code
    , -9);
    try testing.topAtom(
        \\ const p = proc.start({"sleep", "30"})?
        \\ const out = match p:kill(:nope) | {:err, e} => e | _ => :ok
        \\ p:kill(:kill)?
        \\ p:wait()?
        \\ out
    , "UnknownSignal");
    try testing.topNumber(
        \\ const p = proc.start({"sleep", "30"})?
        \\ p:kill(9)?
        \\ p:wait()?.code
    , -9);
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
