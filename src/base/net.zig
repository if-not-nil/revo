//!
//! nonblocking tcp and udp sockets parked on the schedulers io poll
//!
//! ~ a socket is a resource with `net` as its metatable, and `__gc` closes it
//! ~ every fd is nonblocking and close-on-exec
//! ~ calls that would block park the current fiber with `parkCurrentForIo`
//!   and return `.parked()`:
//!   ~ `connect` waits for writability
//!   ~ `accept`, `read`, `chunk`, `read_line` and `recv_from` for readability
//!   ~ `write` and `send_to` for writability
//! ~ `?{timeout = ms}` puts a deadline on the waiter, `pollIoWaiters` expires it
//!   with `{:err, :Timeout}`
//! ~ the scheduler's `pollIoWaiters` runs the blocking `poll` without the gil
//!   , then replays each ready fd through its `on[Something]Ready` callback
//!

const builtin = @import("builtin");
const std = @import("std");
const posix = std.posix;

const revo = @import("../root.zig");
const Scheduler = revo.vm.Scheduler;
const Value = revo.Value;
const VM = revo.VM;
const root = @import("root.zig");
const specs = @import("specs.zig");
const host = root.host;
const HostResult = host.HostResult;

pub const Kind = enum { stream, server, udp };

/// one socket; `pending` holds bytes read past what a stream read asked for
pub const Sock = struct {
    fd: posix.fd_t,
    kind: Kind,
    pending: []u8 = &.{},
};

const Opts = struct {
    udp: bool = false,
    timeout_ms: ?f64 = null,
    backlog: u31 = 128,
};

const msg_flags: u32 = if (builtin.os.tag == .windows) 0 else posix.MSG.DONTWAIT | posix.MSG.NOSIGNAL;

pub const net_on = revo.default_caps.io and revo.default_caps.sockets;

pub const impls: []const specs.Impl = if (!net_on) &.{} else &.{
    .{ .name = "connect", .f = host.defineVariadic(&.{ .string, .number }, connect) },
    .{ .name = "listen", .f = host.defineVariadic(&.{ .string, .number }, listen) },
    .{ .name = "server", .f = host.defineVariadic(&.{ .string, .number, .function }, server) },
    .{ .name = "serve", .f = host.define(&.{ .resource, .function }, serve) },
    .{ .name = "accept", .f = host.defineVariadic(&.{.resource}, accept) },
    .{ .name = "read", .f = host.defineVariadic(&.{ .resource, .any }, read) },
    .{ .name = "chunk", .f = host.defineVariadic(&.{ .resource, .number }, chunk) },
    .{ .name = "read_line", .f = host.defineVariadic(&.{.resource}, readLine) },
    .{ .name = "write", .f = host.defineVariadic(&.{ .resource, .string }, write) },
    .{ .name = "send_to", .f = host.defineVariadic(&.{ .resource, .table, .string }, sendTo) },
    .{ .name = "recv_from", .f = host.defineVariadic(&.{ .resource, .number }, recvFrom) },
    .{ .name = "local", .f = host.define(&.{.resource}, local) },
    .{ .name = "remote", .f = host.define(&.{.resource}, remote) },
    .{ .name = "lookup", .f = host.define(&.{.string}, lookup) },
    .{ .name = "close", .f = host.define(&.{.resource}, close) },
    .{ .name = "__gc", .f = host.define(&.{.resource}, gc) },
};

// ::: making sockets

fn connect(args: []const Value, vm: *VM) !HostResult {
    if (!vm.runtime.caps.sockets) return error.OsNotSupported;
    const opts = parseOpts(vm, args, 2) catch return .errType(2, "net.Opts", root.typeof(args[2], vm));
    const port = host.numToInt(u16, args[1].asNumOpt().?) orelse
        return .errType(1, "port number 0..65535", "number");
    var addr = resolve(vm, vm.stringValue(args[0].asString().?), port) catch |err| return HostResult.Err(vm, @errorName(err));

    const fd = try newSocket(if (opts.udp) posix.SOCK.DGRAM else posix.SOCK.STREAM);
    const sock = try vm.runtime.alloc.create(Sock);
    sock.* = .{ .fd = fd, .kind = if (opts.udp) .udp else .stream };

    const rc = std.c.connect(fd, @ptrCast(&addr), @sizeOf(posix.sockaddr.in));
    switch (posix.errno(rc)) {
        .SUCCESS => return HostResult.Ok(vm, try vm.ptrHandle(.net, sock)),
        .INPROGRESS, .AGAIN => {
            try vm.sched.parkCurrentForIo(fdId(fd), .write, @intFromPtr(sock), onConnectReady, deinitConnect, deadline(vm, opts));
            return .parked();
        },
        else => |err| {
            freeSock(vm, sock);
            return HostResult.Err(vm, @tagName(err));
        },
    }
}

fn listen(args: []const Value, vm: *VM) !HostResult {
    if (!vm.runtime.caps.sockets) return error.OsNotSupported;
    const opts = parseOpts(vm, args, 2) catch return .errType(2, "net.Opts", root.typeof(args[2], vm));
    if (host.numToInt(u16, args[1].asNumOpt().?) == null) return .errType(1, "port number 0..65535", "number");
    return switch (try bindSocket(vm, args, opts)) {
        .ok => |v| HostResult.Ok(vm, v),
        .err => |name| HostResult.Err(vm, name),
    };
}

const Bound = union(enum) { ok: Value, err: []const u8 };

fn bindSocket(vm: *VM, args: []const Value, opts: Opts) !Bound {
    const port = host.numToInt(u16, args[1].asNumOpt().?).?;
    var addr = resolve(vm, vm.stringValue(args[0].asString().?), port) catch |err| return .{ .err = @errorName(err) };

    const fd = try newSocket(if (opts.udp) posix.SOCK.DGRAM else posix.SOCK.STREAM);
    const sock = try vm.runtime.alloc.create(Sock);
    sock.* = .{ .fd = fd, .kind = if (opts.udp) .udp else .server };

    const one: c_int = 1;
    _ = std.c.setsockopt(fd, posix.SOL.SOCKET, posix.SO.REUSEADDR, @ptrCast(&one), @sizeOf(c_int));

    if (posix.errno(std.c.bind(fd, @ptrCast(&addr), @sizeOf(posix.sockaddr.in))) != .SUCCESS or
        (!opts.udp and posix.errno(std.c.listen(fd, opts.backlog)) != .SUCCESS))
    {
        const err = posix.errno(-1);
        freeSock(vm, sock);
        return .{ .err = @tagName(err) };
    }
    return .{ .ok = try vm.ptrHandle(.net, sock) };
}

/// listen, then accept forever on a fiber of its own, one handler fiber per connection
fn server(args: []const Value, vm: *VM) !HostResult {
    if (!vm.runtime.caps.sockets) return error.OsNotSupported;
    const opts = parseOpts(vm, args, 3) catch return .errType(3, "net.Opts", root.typeof(args[3], vm));
    if (opts.udp) return HostResult.Err(vm, "NotStream");
    if (host.numToInt(u16, args[1].asNumOpt().?) == null) return .errType(1, "port number 0..65535", "number");

    const listener = switch (try bindSocket(vm, args, opts)) {
        .ok => |v| v,
        .err => |name| return HostResult.Err(vm, name),
    };
    const net_mod = vm.builtin_globals.get(revo.CoreAtoms.net.atomId()) orelse return error.UndefinedVariable;
    const serve_fn = vm.getField(net_mod, "serve") orelse return error.UndefinedVariable;
    _ = try vm.spawnCall(serve_fn.asFunction().?, &.{ listener, args[2] });
    return HostResult.Ok(vm, listener);
}

/// accept until the listener closes, spawning `handler(conn)` for each
fn serve(args: []const Value, vm: *VM) !HostResult {
    const sock = sockOf(vm, args[0]) orelse return .errType(0, "socket", root.typeof(args[0], vm));
    if (sock.kind != .server) return HostResult.Err(vm, "NotServer");

    switch (try acceptAll(vm, sock.fd, args[1].asFunction().?)) {
        .again => {},
        .err => |e| return HostResult.Err(vm, @tagName(e)),
    }
    try vm.sched.parkCurrentForIo(fdId(sock.fd), .read, args[1].asFunction().?, onServeReady, null, 0);
    return .parked();
}

fn accept(args: []const Value, vm: *VM) !HostResult {
    const opts = parseOpts(vm, args, 1) catch return .errType(1, "net.Opts", root.typeof(args[1], vm));
    const sock = sockOf(vm, args[0]) orelse return .errType(0, "socket", root.typeof(args[0], vm));
    if (sock.kind != .server) return HostResult.Err(vm, "NotServer");

    const rc = std.c.accept(sock.fd, null, null);
    switch (posix.errno(rc)) {
        .SUCCESS => return HostResult.Ok(vm, try adopt(vm, rc)),
        .AGAIN => {
            try vm.sched.parkCurrentForIo(fdId(sock.fd), .read, 0, onAcceptReady, null, deadline(vm, opts));
            return .parked();
        },
        else => |err| return HostResult.Err(vm, @tagName(err)),
    }
}

// ::: reading

const Want = union(enum) { some: usize, all, exact: usize, line };

const ReadToken = struct {
    sock: *Sock,
    want: Want,
};

fn read(args: []const Value, vm: *VM) !HostResult {
    const want: Want = if (args[1].asAtom()) |a|
        if (a == try vm.internAtom("all")) .all else return .errType(1, "number or :all", root.typeof(args[1], vm))
    else if (args[1].asNumOpt()) |n|
        .{ .some = @max(1, host.numToInt(usize, n) orelse return .errType(1, "number or :all", "number")) }
    else
        return .errType(1, "number or :all", root.typeof(args[1], vm));
    return startRead(vm, args, want, 2);
}

fn chunk(args: []const Value, vm: *VM) !HostResult {
    const n = host.numToInt(usize, args[1].asNumOpt().?) orelse return .errType(1, "non-negative integer", "number");
    return startRead(vm, args, .{ .exact = n }, 2);
}

fn readLine(args: []const Value, vm: *VM) !HostResult {
    return startRead(vm, args, .line, 1);
}

fn startRead(vm: *VM, args: []const Value, want: Want, opts_at: usize) !HostResult {
    const opts = parseOpts(vm, args, opts_at) catch return .errType(opts_at, "net.Opts", root.typeof(args[opts_at], vm));
    const sock = sockOf(vm, args[0]) orelse return .errType(0, "socket", root.typeof(args[0], vm));
    if (sock.kind == .server) return HostResult.Err(vm, "NotStream");

    switch (try readStep(vm, sock, want)) {
        .done => |v| return HostResult.Ok(vm, v),
        .fail => |name| return HostResult.Err(vm, name),
        .again => {},
    }
    const token = try vm.runtime.alloc.create(ReadToken);
    token.* = .{ .sock = sock, .want = want };
    try vm.sched.parkCurrentForIo(fdId(sock.fd), .read, @intFromPtr(token), onReadReady, deinitRead, deadline(vm, opts));
    return .parked();
}

const Step = union(enum) { done: Value, fail: []const u8, again };

/// serve `want` from pending, reading more until it fits, the socket runs dry or hits eof
fn readStep(vm: *VM, sock: *Sock, want: Want) !Step {
    while (true) {
        if (try satisfy(vm, sock, want, false)) |v| return .{ .done = v };

        var buf: [64 * 1024]u8 = undefined;
        const rc = std.c.recv(sock.fd, &buf, buf.len, msg_flags);
        switch (posix.errno(rc)) {
            .SUCCESS => {},
            .AGAIN => return .again,
            else => |err| return .{ .fail = @tagName(err) },
        }
        const n: usize = @intCast(rc);
        if (n == 0) {
            if (try satisfy(vm, sock, want, true)) |v| return .{ .done = v };
            return .{ .fail = "Eof" };
        }
        // a udp socket is message based, so each recv is one whole read
        if (sock.kind == .udp and want == .some) return .{ .done = try vm.ownValueString(buf[0..@min(n, want.some)]) };
        try appendPending(vm.runtime.alloc, sock, buf[0..n]);
    }
}

fn satisfy(vm: *VM, sock: *Sock, want: Want, eof: bool) !?Value {
    const p = sock.pending;
    switch (want) {
        .some => |n| if (p.len > 0) return try takePending(vm, sock, @min(n, p.len)),
        .exact => |n| if (p.len >= n) return try takePending(vm, sock, n),
        .line => {
            if (std.mem.findScalar(u8, p, '\n')) |i| {
                const line = try vm.ownValueString(p[0..i]);
                _ = try takePending(vm, sock, i + 1);
                return line;
            }
            if (eof and p.len > 0) return try takePending(vm, sock, p.len);
        },
        .all => if (eof) return try takePending(vm, sock, p.len),
    }
    return null;
}

fn onReadReady(vm: *VM, waiter: *Scheduler.WaitEntry, _: i16) !Scheduler.IoDispatchResult {
    const t: *ReadToken = @ptrFromInt(waiter.token);
    return switch (try readStep(vm, t.sock, t.want)) {
        .done => |v| try completeAndFree(ReadToken, vm, waiter, .ok, v),
        .fail => |name| try completeAndFree(ReadToken, vm, waiter, .err, try vm.atomValue(name)),
        .again => .{},
    };
}

const RecvFromToken = struct {
    sock: *Sock,
    max: usize,
};

fn recvFrom(args: []const Value, vm: *VM) !HostResult {
    const opts = parseOpts(vm, args, 2) catch return .errType(2, "net.Opts", root.typeof(args[2], vm));
    const sock = sockOf(vm, args[0]) orelse return .errType(0, "socket", root.typeof(args[0], vm));
    if (sock.kind != .udp) return HostResult.Err(vm, "NotUdp");
    const max = @max(1, host.numToInt(usize, args[1].asNumOpt().?) orelse return .errType(1, "non-negative integer", "number"));

    switch (try recvFromStep(vm, sock.fd, max)) {
        .done => |v| return HostResult.Ok(vm, v),
        .fail => |name| return HostResult.Err(vm, name),
        .again => {},
    }
    const token = try vm.runtime.alloc.create(RecvFromToken);
    token.* = .{ .sock = sock, .max = max };
    try vm.sched.parkCurrentForIo(fdId(sock.fd), .read, @intFromPtr(token), onRecvFromReady, deinitRecvFrom, deadline(vm, opts));
    return .parked();
}

/// one datagram as `{data, from}`
fn recvFromStep(vm: *VM, fd: posix.fd_t, max: usize) !Step {
    const buf = try vm.runtime.alloc.alloc(u8, max);
    defer vm.runtime.alloc.free(buf);
    var from: posix.sockaddr.in = undefined;
    var from_len: posix.socklen_t = @sizeOf(posix.sockaddr.in);

    const rc = std.c.recvfrom(fd, buf.ptr, buf.len, msg_flags, @ptrCast(&from), &from_len);
    switch (posix.errno(rc)) {
        .SUCCESS => {},
        .AGAIN => return .again,
        else => |err| return .{ .fail = @tagName(err) },
    }
    const id = try vm.tables.create();
    try vm.putField(id, "data", try vm.ownValueString(buf[0..@intCast(rc)]));
    try vm.putField(id, "from", try addrValue(vm, from));
    return .{ .done = Value.new.table(id) };
}

fn onRecvFromReady(vm: *VM, waiter: *Scheduler.WaitEntry, _: i16) !Scheduler.IoDispatchResult {
    const t: *RecvFromToken = @ptrFromInt(waiter.token);
    return switch (try recvFromStep(vm, t.sock.fd, t.max)) {
        .done => |v| try completeAndFree(RecvFromToken, vm, waiter, .ok, v),
        .fail => |name| try completeAndFree(RecvFromToken, vm, waiter, .err, try vm.atomValue(name)),
        .again => .{},
    };
}

// ::: writing

/// where a partial send resumes; `to` is set for `send_to`
const SendToken = struct {
    message: VM.memory.StringID,
    offset: usize = 0,
    to: ?posix.sockaddr.in = null,
};

fn write(args: []const Value, vm: *VM) !HostResult {
    const sock = sockOf(vm, args[0]) orelse return .errType(0, "socket", root.typeof(args[0], vm));
    if (sock.kind == .server) return HostResult.Err(vm, "NotStream");
    return startSend(vm, sock, args[1], null, args, 2);
}

fn sendTo(args: []const Value, vm: *VM) !HostResult {
    const sock = sockOf(vm, args[0]) orelse return .errType(0, "socket", root.typeof(args[0], vm));
    if (sock.kind != .udp) return HostResult.Err(vm, "NotUdp");
    const host_v = vm.getField(args[1], "host") orelse return .errType(1, "net.Addr", "table");
    const port_v = vm.getField(args[1], "port") orelse return .errType(1, "net.Addr", "table");
    const port = host.numToInt(u16, port_v.asNumOpt() orelse return .errType(1, "net.Addr", "table")) orelse
        return .errType(1, "port number 0..65535", "number");
    const to = resolve(vm, vm.stringValue(host_v.asString() orelse return .errType(1, "net.Addr", "table")), port) catch |err|
        return HostResult.Err(vm, @errorName(err));
    return startSend(vm, sock, args[2], to, args, 3);
}

fn startSend(vm: *VM, sock: *Sock, data: Value, to: ?posix.sockaddr.in, args: []const Value, opts_at: usize) !HostResult {
    const opts = parseOpts(vm, args, opts_at) catch return .errType(opts_at, "net.Opts", root.typeof(args[opts_at], vm));
    var token: SendToken = .{ .message = data.asString().?, .to = to };

    switch (sendStep(vm, sock.fd, &token)) {
        .done => |n| return HostResult.Ok(vm, Value.new.num(n)),
        .fail => |name| return HostResult.Err(vm, name),
        .again => {},
    }
    const t = try vm.runtime.alloc.create(SendToken);
    t.* = token;
    try vm.sched.parkCurrentForIo(fdId(sock.fd), .write, @intFromPtr(t), onSendReady, deinitSend, deadline(vm, opts));
    return .parked();
}

const SendStep = union(enum) { done: f64, fail: []const u8, again };

fn sendStep(vm: *VM, fd: posix.fd_t, t: *SendToken) SendStep {
    const msg = vm.stringValue(t.message);
    while (true) {
        const rest = msg[t.offset..];
        const rc = if (t.to) |*to|
            std.c.sendto(fd, rest.ptr, rest.len, msg_flags, @ptrCast(to), @sizeOf(posix.sockaddr.in))
        else
            std.c.send(fd, rest.ptr, rest.len, msg_flags);
        switch (posix.errno(rc)) {
            .SUCCESS => {},
            .AGAIN => return .again,
            else => |err| return .{ .fail = @tagName(err) },
        }
        t.offset += @intCast(rc);
        // a datagram goes out whole or not at all
        if (t.offset >= msg.len or t.to != null) return .{ .done = @floatFromInt(t.offset) };
    }
}

fn onSendReady(vm: *VM, waiter: *Scheduler.WaitEntry, _: i16) !Scheduler.IoDispatchResult {
    const t: *SendToken = @ptrFromInt(waiter.token);
    return switch (sendStep(vm, @intCast(waiter.wait_id), t)) {
        .done => |n| try completeAndFree(SendToken, vm, waiter, .ok, Value.new.num(n)),
        .fail => |name| try completeAndFree(SendToken, vm, waiter, .err, try vm.atomValue(name)),
        .again => .{},
    };
}

// ::: addresses

fn local(args: []const Value, vm: *VM) !HostResult {
    const sock = sockOf(vm, args[0]) orelse return .errType(0, "socket", root.typeof(args[0], vm));
    var sa: posix.sockaddr.in = undefined;
    var len: posix.socklen_t = @sizeOf(posix.sockaddr.in);
    if (posix.errno(std.c.getsockname(sock.fd, @ptrCast(&sa), &len)) != .SUCCESS) return HostResult.Err(vm, "NotConnected");
    return HostResult.Ok(vm, try addrValue(vm, sa));
}

fn remote(args: []const Value, vm: *VM) !HostResult {
    const sock = sockOf(vm, args[0]) orelse return .errType(0, "socket", root.typeof(args[0], vm));
    var sa: posix.sockaddr.in = undefined;
    var len: posix.socklen_t = @sizeOf(posix.sockaddr.in);
    if (posix.errno(std.c.getpeername(sock.fd, @ptrCast(&sa), &len)) != .SUCCESS) return HostResult.Err(vm, "NotConnected");
    return HostResult.Ok(vm, try addrValue(vm, sa));
}

/// every ipv4 address a host name points at
fn lookup(args: []const Value, vm: *VM) !HostResult {
    const name = vm.stringValue(args[0].asString().?);
    const id = try vm.tables.create();
    const t = try vm.tables.get(id);

    if (std.Io.net.IpAddress.parseIp4(name, 0)) |ip| {
        try t.push(vm.runtime.alloc, try ip4String(vm, ip.ip4.bytes));
        return HostResult.Ok(vm, Value.new.table(id));
    } else |_| {}

    var ips: [16][4]u8 = undefined;
    const n = lookupIp4(vm, name, &ips) catch |err| return HostResult.Err(vm, @errorName(err));
    for (ips[0..n]) |ip| try t.push(vm.runtime.alloc, try ip4String(vm, ip));
    return HostResult.Ok(vm, Value.new.table(id));
}

// ::: closing

fn close(args: []const Value, vm: *VM) !HostResult {
    const cell = vm.resources.get(args[0].asResource().?) catch return HostResult.Ok(vm, Value.new.core(.ok));
    if (sockOf(vm, args[0]) == null) return HostResult.Ok(vm, Value.new.core(.ok));
    const sock: *Sock = @ptrCast(@alignCast(cell.ptr.?));
    try cancelWaitersFor(vm, sock.fd, true);
    freeSock(vm, sock);
    cell.ptr = null;
    return HostResult.Ok(vm, Value.new.core(.ok));
}

/// reads the cell directly, since at vm teardown the module lookup is already gone
/// , nobody can be parked on a socket nothing points at, so nobody gets woken
fn gc(args: []const Value, vm: *VM) !HostResult {
    const cell = vm.resources.get(args[0].asResource().?) catch return .data(Value.new.core(.ok));
    const sock: *Sock = @ptrCast(@alignCast(cell.ptr orelse return .data(Value.new.core(.ok))));
    try cancelWaitersFor(vm, sock.fd, false);
    freeSock(vm, sock);
    cell.ptr = null;
    return .data(Value.new.core(.ok));
}

/// take everyone parked on the fd, waking them with `:Closed` when asked to
fn cancelWaitersFor(vm: *VM, fd: posix.fd_t, wake: bool) !void {
    var taken = try vm.sched.takeIoWaitersFor(fdId(fd));
    defer taken.deinit(vm.runtime.alloc);

    for (taken.items) |*waiter| {
        if (waiter.on_deinit) |deinit_fn| deinit_fn(vm.runtime.alloc, waiter.token);
        if (wake) try wakeFiber(vm, waiter.fiber_id, .err, try vm.atomValue("Closed"));
    }
}

// ::: callbacks

fn onConnectReady(vm: *VM, waiter: *Scheduler.WaitEntry, _: i16) !Scheduler.IoDispatchResult {
    const sock: *Sock = @ptrFromInt(waiter.token);
    var err_code: c_int = 0;
    var err_len: posix.socklen_t = @sizeOf(c_int);
    const status = std.c.getsockopt(sock.fd, posix.SOL.SOCKET, posix.SO.ERROR, @ptrCast(&err_code), &err_len);

    waiter.token = 0;
    if (status != 0 or err_code != 0) {
        freeSock(vm, sock);
        return try completeWaiter(vm, waiter, .err, try vm.atomValue("Refused"));
    }
    return try completeWaiter(vm, waiter, .ok, try vm.ptrHandle(.net, sock));
}

fn deinitConnect(alloc: std.mem.Allocator, token: usize) void {
    if (token == 0) return;
    const sock: *Sock = @ptrFromInt(token);
    _ = std.c.close(sock.fd);
    alloc.destroy(sock);
}

fn onAcceptReady(vm: *VM, waiter: *Scheduler.WaitEntry, _: i16) !Scheduler.IoDispatchResult {
    const rc = std.c.accept(@intCast(waiter.wait_id), null, null);
    switch (posix.errno(rc)) {
        .SUCCESS => return try completeWaiter(vm, waiter, .ok, try adopt(vm, rc)),
        .AGAIN => return .{},
        else => |err| return try completeWaiter(vm, waiter, .err, try vm.atomValue(@tagName(err))),
    }
}

fn onServeReady(vm: *VM, waiter: *Scheduler.WaitEntry, _: i16) !Scheduler.IoDispatchResult {
    return switch (try acceptAll(vm, @intCast(waiter.wait_id), @intCast(waiter.token))) {
        .again => .{ .woke = true },
        .err => |e| try completeWaiter(vm, waiter, .err, try vm.atomValue(@tagName(e))),
    };
}

const AcceptAll = union(enum) { again, err: posix.E };

/// accept everything that's waiting, a fiber running `handler(conn)` for each
fn acceptAll(vm: *VM, fd: posix.fd_t, handler: VM.memory.FunctionID) !AcceptAll {
    while (true) {
        const rc = std.c.accept(fd, null, null);
        switch (posix.errno(rc)) {
            .SUCCESS => _ = try vm.spawnCall(handler, &.{try adopt(vm, rc)}),
            .AGAIN => return .again,
            else => |err| return .{ .err = err },
        }
    }
}

// ::: helpers

fn sockOf(vm: *VM, v: Value) ?*Sock {
    return @ptrCast(@alignCast(vm.handlePtr(v, .net) orelse return null));
}

/// a freshly accepted fd as a stream socket
fn adopt(vm: *VM, fd: posix.fd_t) !Value {
    setSocketFlags(fd) catch {
        _ = std.c.close(fd);
        return error.SocketSetupFailed;
    };
    const sock = try vm.runtime.alloc.create(Sock);
    sock.* = .{ .fd = fd, .kind = .stream };
    return try vm.ptrHandle(.net, sock);
}

fn newSocket(kind: u32) !posix.fd_t {
    const fd = std.c.socket(posix.AF.INET, kind, 0);
    if (fd < 0) return error.SocketSetupFailed;
    setSocketFlags(fd) catch {
        _ = std.c.close(fd);
        return error.SocketSetupFailed;
    };
    return fd;
}

fn freeSock(vm: *VM, sock: *Sock) void {
    if (sock.pending.len > 0) vm.runtime.alloc.free(sock.pending);
    _ = std.c.close(sock.fd);
    vm.runtime.alloc.destroy(sock);
}

/// the optional `net.Opts` table at `at`, defaults when it's missing
fn parseOpts(vm: *VM, args: []const Value, at: usize) !Opts {
    var opts: Opts = .{};
    if (args.len <= at) return opts;
    const t = args[at];
    if (t.asTable() == null) return error.TypeError;

    if (vm.getField(t, "type")) |ty| {
        const a = ty.asAtom() orelse return error.TypeError;
        if (a == try vm.internAtom("udp")) opts.udp = true else if (a != try vm.internAtom("tcp")) return error.TypeError;
    }
    if (vm.getField(t, "timeout")) |ms| opts.timeout_ms = ms.asNumOpt() orelse return error.TypeError;
    if (vm.getField(t, "backlog")) |b| opts.backlog = host.numToInt(u31, b.asNumOpt() orelse return error.TypeError) orelse return error.TypeError;
    return opts;
}

fn deadline(vm: *VM, opts: Opts) u64 {
    const ms = opts.timeout_ms orelse return 0;
    return vm.schedNowMonotonicNs() + @as(u64, @intFromFloat(@max(ms, 0) * std.time.ns_per_ms)) + 1;
}

/// "" is every interface and "localhost" is the loopback, anything else is an ip or a name to look up
fn resolve(vm: *VM, name: []const u8, port: u16) !posix.sockaddr.in {
    const bytes: [4]u8 = if (name.len == 0)
        .{ 0, 0, 0, 0 }
    else if (std.mem.eql(u8, name, "localhost"))
        .{ 127, 0, 0, 1 }
    else if (std.Io.net.IpAddress.parseIp4(name, port)) |ip|
        ip.ip4.bytes
    else |_| blk: {
        var ips: [16][4]u8 = undefined;
        if (try lookupIp4(vm, name, &ips) == 0) return error.UnknownHostName;
        break :blk ips[0];
    };
    return .{ .port = std.mem.nativeToBig(u16, port), .addr = @bitCast(bytes) };
}

/// dns without the gil, it blocks the thread
fn lookupIp4(vm: *VM, name: []const u8, out: *[16][4]u8) !usize {
    const host_name = try std.Io.net.HostName.init(name);
    var canon: [std.Io.net.HostName.max_len]u8 = undefined;
    var buf: [32]std.Io.net.HostName.LookupResult = undefined;
    var queue: std.Io.Queue(std.Io.net.HostName.LookupResult) = .init(&buf);

    const depth = revo.vm.dispatch.gilDropForBlocking(vm);
    const res = host_name.lookup(vm.runtime.io, &queue, .{ .port = 0, .family = .ip4, .canonical_name_buffer = &canon });
    revo.vm.dispatch.gilTakeAfterBlocking(vm, depth);
    try res;

    var n: usize = 0;
    while (queue.getOne(vm.runtime.io)) |r| switch (r) {
        .address => |a| switch (a) {
            .ip4 => |ip| if (n < out.len) {
                out[n] = ip.bytes;
                n += 1;
            },
            .ip6 => {},
        },
        .canonical_name => {},
    } else |_| {}
    return n;
}

fn ip4String(vm: *VM, b: [4]u8) !Value {
    var buf: [16]u8 = undefined;
    return try vm.ownValueString(try std.mem.print(&buf, "{d}.{d}.{d}.{d}", .{ b[0], b[1], b[2], b[3] }));
}

/// `{host, port}` for a sockaddr
fn addrValue(vm: *VM, sa: posix.sockaddr.in) !Value {
    const id = try vm.tables.create();
    try vm.putField(id, "host", try ip4String(vm, @bitCast(sa.addr)));
    try vm.putField(id, "port", Value.new.num(@as(f64, @floatFromInt(std.mem.bigToNative(u16, sa.port)))));
    return Value.new.table(id);
}

fn appendPending(alloc: std.mem.Allocator, sock: *Sock, data: []const u8) !void {
    if (data.len == 0) return;
    const merged = try alloc.alloc(u8, sock.pending.len + data.len);
    @memcpy(merged[0..sock.pending.len], sock.pending);
    @memcpy(merged[sock.pending.len..], data);
    if (sock.pending.len > 0) alloc.free(sock.pending);
    sock.pending = merged;
}

/// the first n pending bytes as a string, the rest stays
fn takePending(vm: *VM, sock: *Sock, n: usize) !Value {
    const alloc = vm.runtime.alloc;
    const out = try vm.ownValueString(sock.pending[0..n]);
    const rest = sock.pending[n..];
    const kept: []u8 = if (rest.len > 0) try alloc.dupe(u8, rest) else &.{};
    if (sock.pending.len > 0) alloc.free(sock.pending);
    sock.pending = kept;
    return out;
}

/// nonblocking + close-on-exec for socket fds
/// , raw std.c.socket/accept set neither, so child processes
/// , would inherit them without this
pub fn setSocketFlags(handle: posix.fd_t) !void {
    if (builtin.target.os.tag == .windows) return;
    const flags = std.c.fcntl(handle, posix.F.GETFL, @as(c_int, 0));
    if (flags == -1) return error.Unexpected;
    const new_flags: c_int = flags | @as(c_int, @bitCast(posix.O{ .NONBLOCK = true }));
    if (std.c.fcntl(handle, posix.F.SETFL, new_flags) == -1) return error.Unexpected;
    if (std.c.fcntl(handle, posix.F.SETFD, @as(c_int, posix.FD_CLOEXEC)) == -1) return error.Unexpected;
}

fn wakeFiber(vm: *VM, fiber_id: VM.FiberID, tag: revo.CoreAtoms, payload: Value) !void {
    try vm.sched.wakeFiber(fiber_id, try vm.resultTable(tag, payload));
}

fn completeWaiter(vm: *VM, waiter: *Scheduler.WaitEntry, tag: revo.CoreAtoms, payload: Value) !Scheduler.IoDispatchResult {
    try wakeFiber(vm, waiter.fiber_id, tag, payload);
    return .{ .completed = true, .woke = true };
}

fn deinitToken(comptime T: type, alloc: std.mem.Allocator, token: usize) void {
    if (token == 0) return;
    alloc.destroy(@as(*T, @ptrFromInt(token)));
}

/// complete a waiter and free its heap token, exactly once
/// , callbacks free the token themselves and zero it
/// , pollIoWaiters only frees leftovers when one completes without doing so
fn completeAndFree(comptime T: type, vm: *VM, waiter: *Scheduler.WaitEntry, tag: revo.CoreAtoms, payload: Value) !Scheduler.IoDispatchResult {
    deinitToken(T, vm.runtime.alloc, waiter.token);
    waiter.token = 0;
    return try completeWaiter(vm, waiter, tag, payload);
}

fn deinitRead(alloc: std.mem.Allocator, token: usize) void {
    deinitToken(ReadToken, alloc, token);
}

fn deinitRecvFrom(alloc: std.mem.Allocator, token: usize) void {
    deinitToken(RecvFromToken, alloc, token);
}

fn deinitSend(alloc: std.mem.Allocator, token: usize) void {
    deinitToken(SendToken, alloc, token);
}

fn fdId(fd: posix.fd_t) u64 {
    return switch (@typeInfo(posix.fd_t)) {
        .pointer => @intFromPtr(fd),
        else => @intCast(fd),
    };
}

/// snapshot under lock, poll without the gil, claim each hit before running it
/// , true when anything got woken
pub fn pollIoWaiters(vm: *VM, timeout_ms: i32) !bool {
    if (builtin.target.os.tag == .windows) {
        return false;
    }

    // snapshot under lock
    //
    // the list can grow while we poll, and fds can recycle on close/reopen (generation disambiguates on revalidate)
    // callbacks run GIL-held (all callers), so the heap is safe
    vm.sched.lock();
    var snap_buf = std.ArrayList(Scheduler.WaitEntry).initCapacity(
        vm.runtime.alloc,
        vm.sched.io_waiters.items.len,
    ) catch {
        vm.sched.unlock();
        return error.OutOfMemory;
    };

    snap_buf.appendSliceAssumeCapacity(vm.sched.io_waiters.items);
    vm.sched.unlock();
    defer snap_buf.deinit(vm.runtime.alloc);

    var poll_fds = try std.ArrayList(std.posix.pollfd).initCapacity(vm.runtime.alloc, snap_buf.items.len + 1);
    defer poll_fds.deinit(vm.runtime.alloc);

    // scheduler wakeup pipe first when present
    //
    // runq work landing while we block; level-triggered, drained below
    const use_wakeup = vm.sched.wakeup_r >= 0;
    const off: usize = @intFromBool(use_wakeup);
    if (use_wakeup) {
        poll_fds.appendAssumeCapacity(.{
            .fd = vm.sched.wakeup_r,
            .events = std.posix.POLL.IN,
            .revents = 0,
        });
    }

    for (snap_buf.items) |waiter| {
        const events: i16 = switch (waiter.intent) {
            .read => std.posix.POLL.IN,
            .write => std.posix.POLL.OUT,
            .read_write => std.posix.POLL.IN | std.posix.POLL.OUT,
        };
        poll_fds.appendAssumeCapacity(.{
            .fd = @as(std.posix.fd_t, @intCast(waiter.wait_id)),
            .events = events,
            .revents = 0,
        });
    }

    if (poll_fds.items.len == 0) return false;

    // a waiter with a deadline caps how long we block
    var timeout = timeout_ms;
    const now_ns = vm.schedNowMonotonicNs();
    for (snap_buf.items) |waiter| {
        if (waiter.deadline_ns == 0) continue;
        const left_ms: i32 = if (waiter.deadline_ns <= now_ns) 0 else @intCast(@min((waiter.deadline_ns - now_ns + std.time.ns_per_ms - 1) / std.time.ns_per_ms, std.math.maxInt(i32)));
        if (timeout < 0 or left_ms < timeout) timeout = left_ms;
    }

    // drop the GIL around the blocking poll only
    // ; claim loop and callbacks below touch the heap, caller holds it on entry
    const depth = revo.vm.dispatch.gilDropForBlocking(vm);
    const poll_result = std.posix.poll(poll_fds.items, timeout);
    revo.vm.dispatch.gilTakeAfterBlocking(vm, depth);
    _ = try poll_result;

    if (use_wakeup and poll_fds.items[0].revents != 0) drainWakeup(vm);

    var woke_any = false;

    for (0..snap_buf.items.len) |rev| {
        const snap_idx = snap_buf.items.len - 1 - rev;
        const poll_idx = snap_idx + off;
        const snap = snap_buf.items[snap_idx];
        if (poll_fds.items[poll_idx].revents == 0) continue;
        const pfd = poll_fds.items[poll_idx];

        // claim under lock
        // ; the entry is ours alone from here
        //   , so later appends, removals, or array growth can't invalidate the callback
        vm.sched.lock();
        const live_idx = findWaiter(vm, &snap);
        if (live_idx == null) {
            vm.sched.unlock();
            continue;
        }
        var owned = vm.sched.io_waiters.swapRemove(live_idx.?);
        vm.sched.unlock();

        if (owned.fiber_id >= vm.sched.fibers.items.len) {
            if (owned.on_deinit) |deinit_fn| deinit_fn(vm.runtime.alloc, owned.token);
            continue;
        }

        const dispatch = try owned.on_ready(vm, &owned, pfd.revents);
        if (dispatch.completed) {
            // callbacks deinit the token themselves and zero it
            //   , so this only fires when a path completed without doing so
            if (owned.on_deinit) |deinit_fn|
                deinit_fn(vm.runtime.alloc, owned.token);
        } else {
            vm.sched.lock();
            vm.sched.io_generation += 1;
            owned.generation = vm.sched.io_generation;

            vm.sched.io_waiters.append(vm.runtime.alloc, owned) catch {
                vm.sched.unlock();
                if (owned.on_deinit) |deinit_fn| deinit_fn(vm.runtime.alloc, owned.token);
                return error.OutOfMemory;
            };
            vm.sched.unlock();
        }
        woke_any = woke_any or dispatch.woke;
    }

    return try expireIoWaiters(vm) or woke_any;
}

/// wake every waiter whose deadline passed with `{:err, :Timeout}`, tokens freed
fn expireIoWaiters(vm: *VM) !bool {
    const now_ns = vm.schedNowMonotonicNs();
    var expired = std.ArrayList(Scheduler.WaitEntry).empty;
    defer expired.deinit(vm.runtime.alloc);

    vm.sched.lock();
    var i = vm.sched.io_waiters.items.len;
    while (i > 0) {
        i -= 1;
        const w = vm.sched.io_waiters.items[i];
        if (w.deadline_ns == 0 or w.deadline_ns > now_ns) continue;
        expired.append(vm.runtime.alloc, vm.sched.io_waiters.swapRemove(i)) catch {
            vm.sched.unlock();
            return error.OutOfMemory;
        };
    }
    vm.sched.unlock();

    for (expired.items) |*w| {
        if (w.on_deinit) |deinit_fn| deinit_fn(vm.runtime.alloc, w.token);
        try wakeFiber(vm, w.fiber_id, .err, try vm.atomValue("Timeout"));
    }
    return expired.items.len > 0;
}

pub fn drainWakeup(vm: *VM) void {
    var buf: [64]u8 = undefined;
    while (true) {
        const n = std.c.read(vm.sched.wakeup_r, &buf, buf.len);
        if (n <= 0) break;
    }
}

/// live index of a snapshotted waiter; call with sched mutex held.
/// null when removed or replaced (fd recycled with a new generation).
fn findWaiter(vm: *VM, snap: *const Scheduler.WaitEntry) ?usize {
    for (vm.sched.io_waiters.items, 0..) |*w, i| {
        if (w.wait_id == snap.wait_id and w.fiber_id == snap.fiber_id and
            w.intent == snap.intent and w.generation == snap.generation)
            return i;
    }
    return null;
}

test "net tcp read, read_line, chunk and read all" {
    const testing = revo.lang.test_helpers;
    try testing.topString(
        \\ const l = net.listen("", 0)?
        \\ spawn (fn() do
        \\   const c = l:accept()?
        \\   c:write("hello\nworld\n1234tail")?
        \\   c:close()
        \\ end)()
        \\ const c = net.connect("localhost", l:local()?.port)?
        \\ const out = c:read_line()? ~ "," ~ c:read_line()? ~ "," ~ c:chunk(4)? ~ "," ~ c:read(:all)?
        \\ match c:read(10) | {:err, :Eof} => out ~ ",eof" | _ => out
    , "hello,world,1234,tail,eof");
}

test "net udp send_to and recv_from" {
    const testing = revo.lang.test_helpers;
    try testing.topTrue(
        \\ const a = net.listen("127.0.0.1", 0, {type = :udp})?
        \\ const b = net.listen("127.0.0.1", 0, {type = :udp})?
        \\ b:send_to(a:local()?, "ping")?
        \\ const got = a:recv_from(512)?
        \\ got.data == "ping" and got.from.port == b:local()?.port
    );
}

test "net waits give up on a timeout" {
    const testing = revo.lang.test_helpers;
    try testing.topAtom(
        \\ const l = net.listen("", 0)?
        \\ match l:accept({timeout = 20}) | {:err, e} => e | _ => :accepted
    , "Timeout");
}

test "net server runs a handler per connection" {
    const testing = revo.lang.test_helpers;
    try testing.topString(
        \\ const srv = net.server("", 0, fn(conn) do
        \\   conn:write("echo " ~ conn:read_line()? ~ "\n")?
        \\   conn:close()
        \\ end)?
        \\ const k = net.connect("127.0.0.1", srv:local()?.port)?
        \\ k:write("hi\n")?
        \\ const line = k:read_line()?
        \\ srv:close()
        \\ line
    , "echo hi");
}
