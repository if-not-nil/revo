//!
//! welcome to std root
//!
//! this is the one public interface and the collection of top-level globals
//!
//! ~ host functions are plain zig fns with a `(vm, typed-args...)` signature
//!   , `def` derives their arity and `ParamType`s at comptime
//!   , `impls` collects them into `specs.Impl` arrays
//!   , and the dispatcher in `VM.zig` checks arity and types before calling
//!

const builtin = @import("builtin");
const std = @import("std");

const revo = @import("../root.zig");
const mem = revo.memory;
const metatable = @import("metatable.zig");

const Value = mem.Value;
const VM = revo.VM;
const testing = revo.lang.test_helpers;

pub const dynlib = @import("dynlib.zig");
pub const ffi = @import("ffi.zig");
pub const host = @import("host.zig");
pub const specs = @import("specs.zig");
pub const table_impl = @import("table.zig");

pub const Impl = struct {
    pub fn len(vm: *VM, val: host.ArgTypes.any) !host.HostResult {
        const mm = try vm.getMetamethodByAtom(val, revo.CoreAtoms.atomId(.__len));
        if (mm) |m| return callUnaryMetamethod(m, val, vm);
        return switch (val.tag()) {
            .string => .data(Value.new.num(vm.stringValue(val.asString().?).len)),
            .table => .data(Value.new.num((try vm.tables.get(val.asTable().?)).count())),
            else => .errType(1, "string or table", @import("root.zig").typeof(val, vm)),
        };
    }

    pub fn inspect(vm: *VM, val: host.ArgTypes.any) !host.HostResult {
        if (comptime revo.default_caps.io)
            _ = try print(&[_]Value{val}, vm);
        return .data(val);
    }

    pub fn typeof(vm: *VM, val: host.ArgTypes.any) !host.HostResult {
        return .data(Value.new.atom(try vm.internAtom(@import("root.zig").typeof(val, vm))));
    }

    pub fn sleep(vm: *VM, ms: host.ArgTypes.number) !host.HostResult {
        const n: u64 = host.numToInt(u64, ms) orelse return .errType(0, "non-negative integer", @import("root.zig").typeof(Value.new.num(ms), vm));
        try vm.schedParkCurrentForSleepMS(n);
        return .parked();
    }

    pub fn hash(vm: *VM, val: host.ArgTypes.any) !host.HostResult {
        return .data(Value.new.num(val.hash(vm)));
    }

    pub fn compare(vm: *VM, a: host.ArgTypes.any, b: host.ArgTypes.any) !host.HostResult {
        const name = switch (vm.compare(a, b)) {
            .lt => "less",
            .eq => "equal",
            .gt => "greater",
        };
        return .data(Value.new.atom(try vm.internAtom(name)));
    }
};

pub const root_impls: []const specs.Impl = host.impls(Impl).val ++ &[_]specs.Impl{
    .{ .name = "get_meta", .f = host.define(&[_]host.ParamType{.any}, metatable.get_meta) },
    .{ .name = "set_meta", .f = host.define(&[_]host.ParamType{ .any, .any }, metatable.set_meta) },

    .{ .name = "assert", .f = host.define(&[_]host.ParamType{.any}, assert_) },
    .{ .name = "assert_eq", .f = host.define(&[_]host.ParamType{ .any, .any }, assert_eq) },
    .{ .name = "panic", .f = host.defineVariadic(&[_]host.ParamType{}, panic_) },
    .{ .name = "print", .f = host.defineVariadic(&[_]host.ParamType{}, print) },
};

/// `define` when `on`
/// else a stub of the same arity
fn gated(comptime on: bool, comptime types: []const host.ParamType, impl: host.HostFn) host.HostFunc {
    return if (on) host.define(types, impl) else host.defineStub(types);
}

/// `gated` for variadic impls
fn gatedVariadic(comptime on: bool, comptime types: []const host.ParamType, impl: host.HostFn) host.HostFunc {
    return if (on) host.defineVariadic(types, impl) else host.defineStubVariadic(types);
}

pub const chan_impls: []const specs.Impl = &.{
    .{ .name = "__call", .f = host.defineVariadic(&[_]host.ParamType{.any}, chan_new) },
    .{ .name = "send", .f = host.define(&[_]host.ParamType{ .resource, .any }, chan_send) },
    .{ .name = "recv", .f = host.define(&[_]host.ParamType{.resource}, chan_recv) },
    .{ .name = "close", .f = host.define(&[_]host.ParamType{.resource}, chan_close) },
    .{ .name = "closed?", .f = host.define(&[_]host.ParamType{.resource}, chan_closed) },
    .{ .name = "select", .f = host.define(&[_]host.ParamType{.table}, chan_select) },
    .{ .name = "timeout", .f = host.define(&[_]host.ParamType{.number}, chan_timeout) },
};

pub const fiber_impls: []const specs.Impl = &.{
    .{ .name = "join", .f = host.define(&[_]host.ParamType{.resource}, join) },
    .{ .name = "cancel", .f = host.define(&[_]host.ParamType{.resource}, fiber_cancel) },
    .{ .name = "done?", .f = host.define(&[_]host.ParamType{.resource}, fiber_done) },
    .{ .name = "current", .f = host.define(&[_]host.ParamType{}, fiber_current) },
};

pub const os_module_impls: []const specs.Impl = &.{
    .{ .name = "args", .f = host.define(&[_]host.ParamType{}, os_args) },
    .{ .name = "cwd", .f = gated(revo.default_caps.io, &[_]host.ParamType{}, cwd) },
    .{ .name = "exit", .f = gated(revo.default_caps.io, &[_]host.ParamType{.number}, exit) },
    .{ .name = "env", .f = if (revo.default_caps.setenv)
        host.defineVariadic(&[_]host.ParamType{}, env)
    else
        host.defineStubVariadic(&[_]host.ParamType{}) },
    .{ .name = "setenv", .f = if (revo.default_caps.setenv)
        host.define(&[_]host.ParamType{ .string, .string }, setenv_)
    else
        host.defineStub(&[_]host.ParamType{ .string, .string }) },
    .{ .name = "now", .f = host.define(&[_]host.ParamType{}, now) },
    .{ .name = "clock", .f = host.define(&[_]host.ParamType{}, clock) },
};

pub const os_impls: []const specs.Impl = &.{
    .{ .name = "input", .f = gatedVariadic(revo.default_caps.io, &[_]host.ParamType{}, input) },
    .{ .name = "__internal_range", .f = host.define(&[_]host.ParamType{ .number, .number, .number }, @import("iter.zig").range_fn) },
    .{ .name = "__internal_import", .f = gated(revo.default_caps.io, &[_]host.ParamType{.string}, internal_import) },
    .{ .name = "__internal_native", .f = if (revo.is_freestanding) host.defineStub(&.{.string}) else host.define(&.{.string}, internal_native) },
    .{ .name = "__internal_dotest", .f = gated(revo.default_caps.io, &[_]host.ParamType{ .string, .function }, dotest) },
    .{ .name = "__internal_dosuite", .f = gated(revo.default_caps.io, &[_]host.ParamType{ .string, .function }, dosuite) },
};

pub fn register_base(vm: *revo.VM) !void {
    vm.loaded_specs = try specs.loadAllSpecs(vm.runtime.alloc);

    try specs.registerAll(vm, specs.full_specs, mtPrototype);
    try registerTypePredicates(vm);
}

pub fn now(_: []const Value, vm: *VM) !host.HostResult {
    return .data(Value.new.num(std.Io.Clock.real.now(vm.runtime.io).toMilliseconds()));
}

pub fn clock(_: []const Value, vm: *VM) !host.HostResult {
    return .data(Value.new.num(std.Io.Clock.awake.now(vm.runtime.io).toMilliseconds()));
}

pub fn os_args(_: []const Value, vm: *VM) !host.HostResult {
    const id = try vm.tables.create();
    const t = try vm.tables.get(id);
    for (vm.runtime.argv) |arg| try t.push(vm.runtime.alloc, try vm.ownValueString(arg));
    return .data(Value.new.table(id));
}

fn mtPrototype(target: host.ParamType, vm: *revo.VM) !Value {
    return switch (target) {
        .number => Value.new.num(0),
        .string => try vm.ownValueString(""),
        .table => Value.new.table(std.math.maxInt(usize)),
        else => return error.UnsupportedTarget,
    };
}

/// > string.format(format: string, args: any...) -> string
/// format string with %v, %?, %p specifiers
/// %v: value (plain, strings without quotes), %?: debug (strings with quotes, tables multilined), %p: pretty (debug with colors)
///     string.format("hello %v", "world")
///     string.format("val: %v, dbg: %?", "x", "y")
pub fn fmt(args: []const Value, vm: *VM) !host.HostResult {
    if (args.len == 0) return .errArity(0, 1);
    const format = vm.stringValue(args[0].asString().?);

    var result = std.Io.Writer.Allocating.init(vm.runtime.alloc);
    defer result.deinit();

    const color = vm.runtime.supports_color;

    var arg_idx: usize = 1;
    var i: usize = 0;

    while (i < format.len) {
        if (i + 1 < format.len and format[i] == '%') {
            switch (format[i + 1]) {
                '%' => {
                    try result.writer.writeByte('%');
                    i += 2;
                },
                'v' => {
                    if (arg_idx >= args.len) return .errArity(args.len, arg_idx + 1);
                    try append_data(&result.writer, args[arg_idx], vm, .plain, color);
                    arg_idx += 1;
                    i += 2;
                },
                '?' => {
                    if (arg_idx >= args.len) return .errArity(args.len, arg_idx + 1);
                    try append_data(&result.writer, args[arg_idx], vm, .debug, color);
                    arg_idx += 1;
                    i += 2;
                },
                'p' => {
                    if (arg_idx >= args.len) return .errArity(args.len, arg_idx + 1);
                    try append_data(&result.writer, args[arg_idx], vm, .pretty, color);
                    arg_idx += 1;
                    i += 2;
                },
                else => {
                    try result.writer.writeByte('%');
                    try result.writer.writeByte(format[i + 1]);
                    i += 2;
                },
            }
        } else {
            try result.writer.writeByte(format[i]);
            i += 1;
        }
    }

    const str = try result.toOwnedSlice();
    return .data(try vm.adoptValueString(str));
}

test "os.env reads and lists" {
    if (comptime revo.default_caps.setenv) {
        try testing.topString(
            \\ os.setenv("REVO_TEST_ENV", "hi")
            \\ os.env("REVO_TEST_ENV")
        , "hi");
        try testing.topAtom("os.env(\"REVO_TEST_ENV_UNSET\")", "nil");
        try testing.topString("os.env().REVO_TEST_ENV", "hi");
    }
}

test "os.args is a fresh table" {
    try testing.topNumber("os.args():len()", 0);
}

test "fmt %v formats plain" {
    try testing.topString(
        \\ string.format("%v", 42)
    , "42");
    try testing.topString(
        \\ string.format("%v", 1.5)
    , "1.5");
    try testing.topString(
        \\ string.format("%v", "10.5")
    , "10.5");
    try testing.topString(
        \\ string.format("%v", :hello)
    , ":hello");
}

test "fmt escapes literal percent" {
    try testing.topString(
        \\ string.format("100%%")
    , "100%");
}

test "fmt %? uses debug rendering" {
    try testing.topString(
        \\ const mt = {__debug = fn(self) "custom-debug"}
        \\ const t = set_meta({}, mt)
        \\ string.format("%?", t)
    , "\"custom-debug\"");
}

test "fmt rendering is recursive" {
    try testing.topString(
        \\ const mt = {__display = fn(self) "shown", __debug = fn(self) "debug"}
        \\ const t = set_meta({}, mt)
        \\ string.format("%v|%?", {x = t}, {x = t})
    , "{ x = shown }|{ x = \"debug\" }");
}

/// internal, do not use pls
pub fn dotest(args: []const Value, vm: *VM) !host.HostResult {
    const name = args[0].asString().?;
    const body = args[1].asFunction().?;

    var buf: [128]u8 = undefined;
    var w = revo.stdout().writerStreaming(vm.runtime.io, &buf);
    defer w.flush() catch {};

    w.interface.print("* test \"{s}\"...\n", .{try vm.strings.get(name)}) catch {};
    w.flush() catch {};

    const res = vm.callFunctionParts(Value.new.function(body), null, &[0]Value{}, null) catch |err| {
        const failure = vm.runFailure(err);
        failure.render(&w.interface, vm.currentDebugSource() orelse "", vm.runtime.supports_color) catch {
            try revo.term.printError(&w.interface, vm.runtime.supports_color, "hard fail! {s}", .{@errorName(err)});
            return .data(Value.new.nil());
        };
        return .data(Value.new.nil());
    };
    // only react to err results
    // everything else is pass
    if (vm.resultParts(res)) |parts| {
        if (parts.len != 2)
            return .data(Value.new.nil());
        const tag = parts.tag.asAtom() orelse return .data(Value.new.nil());
        if (tag != revo.CoreAtoms.atomId(.err))
            return .data(Value.new.nil());

        var obuf = std.Io.Writer.Allocating.init(vm.runtime.alloc);
        defer obuf.deinit();
        try append_data(&obuf.writer, parts.payload.?, vm, .debug, vm.runtime.supports_color);

        try revo.term.printError(&w.interface, vm.runtime.supports_color, "fail - {s}", .{obuf.written()});
    }
    return .data(Value.new.nil());
}

/// internal, pls dont use. runs a test suite
pub fn dosuite(args: []const Value, vm: *VM) !host.HostResult {
    const body = args[1].asFunction().?;
    var sbuf: [128]u8 = undefined;
    var sw = revo.stdout().writerStreaming(vm.runtime.io, &sbuf);
    defer sw.flush() catch {};

    _ = vm.callFunctionParts(Value.new.function(body), null, &[0]Value{}, null) catch |err| {
        const failure = vm.runFailure(err);
        var buf = std.Io.Writer.Allocating.init(vm.runtime.alloc);
        defer buf.deinit();

        failure.render(&buf.writer, vm.currentDebugSource() orelse "", vm.runtime.supports_color) catch {
            sw.interface.print("* suite hard-failed: \"{s}\"\n", .{@errorName(err)}) catch {};
            return .coreAtom(.nil);
        };
        sw.interface.print("{s}\n", .{buf.written()}) catch {};
    };

    return .coreAtom(.nil);
}

pub fn info_(args: []const Value, vm: *VM) !host.HostResult {
    _ = args;

    // putField re-fetches the table per write, so no pointer goes stale
    // across the creates below
    const flags_id = try vm.tables.create();
    try vm.putField(flags_id, "dump", Value.new.boolean(vm.debug.dump));
    try vm.putField(flags_id, "trace", Value.new.boolean(vm.debug.trace));
    try vm.putField(flags_id, "instr", Value.new.boolean(vm.debug.each_instr));
    try vm.putField(flags_id, "stack", Value.new.boolean(vm.debug.each_stack));

    const out_id = try vm.tables.create();
    try vm.putField(out_id, "flags", Value.new.table(flags_id));

    const build = @import("build_options");
    const version = if (@import("builtin").mode == .debug)
        try vm.ownValueString("revo #" ++ build.version)
    else
        try vm.ownValueString("revo v" ++ build.version);
    try vm.putField(out_id, "version", version);
    try vm.putField(out_id, "threads", Value.new.num(vm.sched.thread_count));

    const features_id = try vm.tables.create();
    inline for (.{ "ffi", "isocline", "mimalloc", "lsp_enabled", "perf" }) |feat| {
        try vm.putField(features_id, feat, Value.new.boolean(@field(build, feat)));
    }
    try vm.putField(out_id, "features", Value.new.table(features_id));

    const fiber = vm.currentFiber();
    try vm.putField(out_id, "fiber_id", Value.new.num(fiber.id));
    try vm.putField(out_id, "pc", Value.new.num(fiber.pc));
    try vm.putField(out_id, "stack_depth", Value.new.num(fiber.registers_len));
    try vm.putField(out_id, "frame_depth", Value.new.num(fiber.frames.items.len));
    try vm.putField(out_id, "program_len", Value.new.num(fiber.program.len));

    if (vm.currentDebugInfo()) |info| {
        try vm.putField(out_id, "has_debug_info", Value.new.boolean(true));
        try vm.putField(out_id, "source_name", try vm.ownValueString(info.source_name));
        try vm.putField(out_id, "source", try vm.ownValueString(info.source));
        try vm.putField(out_id, "span_count", Value.new.num(info.spans.len));
    } else {
        try vm.putField(out_id, "has_debug_info", Value.new.boolean(false));
        try vm.putField(out_id, "source_name", Value.new.nil());
        try vm.putField(out_id, "source", Value.new.nil());
        try vm.putField(out_id, "span_count", Value.new.num(0));
    }

    try vm.putField(
        out_id,
        "panic_message",
        if (vm.panic_message) |msg| try vm.ownValueString(msg) else Value.new.nil(),
    );
    try vm.putField(
        out_id,
        "runtime_message",
        if (vm.runtime_message) |msg| try vm.ownValueString(msg) else Value.new.nil(),
    );

    return .data(Value.new.table(out_id));
}

pub fn typeof(d: Value, vm: *VM) []const u8 {
    _ = vm;
    return switch (d.tag()) {
        .atom => if (d.asAtom().? == revo.CoreAtoms.atomId(.nil)) "nil" else "atom",
        else => |e| @tagName(e),
    };
}

/// > string(arg0: any) -> string
/// converts value to string representation
/// uses __tostring or __display metamethod if available
pub fn string_(args: []const Value, vm: *VM) !host.HostResult {
    const mm = try vm.getMetamethodByAtom(args[0], revo.CoreAtoms.__tostring.atomId());
    if (mm) |m| return callUnaryMetamethod(m, args[0], vm);
    var buf = std.Io.Writer.Allocating.init(vm.runtime.alloc);
    defer buf.deinit();
    try args[0].write(&buf.writer, vm, .plain, vm.runtime.supports_color);
    const str = try buf.toOwnedSlice();
    return .data(try vm.adoptValueString(str));
}

fn asStackIndex(value: Value) ?usize {
    const num = value.asNumOpt() orelse return null;
    // SAFETY: asIndex returns null for non-integer/out-of-range numbers
    return revo.asIndex(num) catch null;
}

pub fn chan_new(args: []const Value, vm: *VM) !host.HostResult {
    const cap: usize = if (args.len == 1)
        0
    else if (args.len == 2)
        asStackIndex(args[1]) orelse return .errType(0, "number", typeof(args[1], vm))
    else
        return .errArity(args.len - 1, 0);

    const channel_id = try vm.sched.channelCreate(&vm.tables, cap);
    return .data(try vm.idHandle(.chan, channel_id));
}

pub fn chan_send(args: []const Value, vm: *VM) !host.HostResult {
    const cid = vm.handleId(args[0], .chan) orelse return .errType(0, "chan", typeof(args[0], vm));
    vm.sched.channelSend(vm, cid, args[1]) catch |err| switch (err) {
        error.ChannelClosed => return host.HostResult.Err(vm, "Closed"),
        else => return err,
    };
    return host.HostResult.coreAtom(.ok);
}

pub fn chan_close(args: []const Value, vm: *VM) !host.HostResult {
    const cid = vm.handleId(args[0], .chan) orelse return .errType(0, "chan", typeof(args[0], vm));
    const closed_err = try vm.resultTable(.err, try vm.atomValue("Closed"));
    _ = try vm.sched.channelClose(vm, cid, closed_err);
    return .data(args[0]);
}

pub fn chan_closed(args: []const Value, vm: *VM) !host.HostResult {
    const cid = vm.handleId(args[0], .chan) orelse return .errType(0, "chan", typeof(args[0], vm));
    return ._bool(try vm.sched.channelClosed(cid));
}

pub fn chan_select(args: []const Value, vm: *VM) !host.HostResult {
    const items = (try vm.tables.get(args[0].asTable().?)).array.items;
    if (items.len == 0 or items.len > revo.vm.VM.Fiber.SelectSet.max) return .errType(0, "table of 1 to 8 chans", "table of the wrong size");

    var ids: [revo.vm.VM.Fiber.SelectSet.max]usize = undefined;
    var handles: [revo.vm.VM.Fiber.SelectSet.max]Value = undefined;
    for (items, 0..) |item, i| {
        ids[i] = vm.handleId(item, .chan) orelse return .errType(0, "table of chans", typeof(item, vm));
        handles[i] = item;
    }

    const picked = try vm.sched.channelSelect(vm, ids[0..items.len], handles[0..items.len]);
    if (picked) |value| return .data(value);
    return .parked();
}

pub fn chan_timeout(args: []const Value, vm: *VM) !host.HostResult {
    const ms: u64 = host.numToInt(u64, args[0].asNumOpt().?) orelse return .errType(0, "non-negative integer", typeof(args[0], vm));
    const cid = try vm.sched.channelTimeout(&vm.tables, ms, vm.schedNowMonotonicNs());
    return .data(try vm.idHandle(.chan, cid));
}

pub fn fiber_cancel(args: []const Value, vm: *VM) !host.HostResult {
    const fid = vm.handleId(args[0], .fiber) orelse return .errType(0, "fiber", typeof(args[0], vm));
    const cancelled = try vm.resultTable(.err, try vm.atomValue("Cancelled"));
    return ._bool(try vm.sched.cancelFiber(fid, cancelled));
}

pub fn fiber_done(args: []const Value, vm: *VM) !host.HostResult {
    const fid = vm.handleId(args[0], .fiber) orelse return .errType(0, "fiber", typeof(args[0], vm));
    if (fid >= vm.sched.fibers.items.len) return ._bool(true);
    return ._bool(vm.sched.fibers.items[fid].state == .dead);
}

pub fn fiber_current(args: []const Value, vm: *VM) !host.HostResult {
    _ = args;
    return .data(try vm.idHandle(.fiber, vm.sched.currentID()));
}

pub fn chan_recv(args: []const Value, vm: *VM) !host.HostResult {
    const cid = vm.handleId(args[0], .chan) orelse return .errType(0, "chan", typeof(args[0], vm));
    const recv_result = try vm.sched.channelRecv(cid);
    if (recv_result) |value| return .data(value);
    return .parked();
}

pub fn join(args: []const Value, vm: *VM) !host.HostResult {
    const target_id = vm.handleId(args[0], .fiber) orelse return .errType(0, "fiber", typeof(args[0], vm));
    if (target_id >= vm.sched.fibers.items.len) return .errType(0, "live fiber", typeof(args[0], vm));
    if (target_id == vm.sched.currentID())
        return host.HostResult.errAssertionFailed("cannot join self");

    const target = vm.sched.fibers.items[target_id];
    if (target.state == .dead) return .data(target.result);

    if (vm.host_call_depth > 0) {
        if (try revo.vm.dispatch.pumpUntilDone(vm, target_id)) |failure| {
            if (revo.lang.diagnostic.primarySpan(failure.report)) |span| {
                vm.panic_span = span.span;
            }
            return host.HostResult.errAssertionFailed(failure.report.message);
        }
        return .data(vm.sched.fibers.items[target_id].result);
    }

    try target.waiters.append(vm.runtime.alloc, vm.sched.currentID());
    vm.sched.parkCurrent(.{ .join = target_id });
    return .parked();
}

/// converts value to number
/// accepts number (passthrough) or string (parsed)
/// errors on other types
pub fn number_(args: []const Value, vm: *VM) !host.HostResult {
    if (args[0].isNumber()) return host.HostResult.Ok(vm, args[0]);
    if (args[0].asString()) |id| {
        const parsed = try std.fmt.parseFloat(f64, vm.stringValue(id));
        return host.HostResult.Ok(vm, Value.new.num(parsed));
    }
    return .errType(0, "number, string", typeof(args[0], vm));
}

/// > assert(what: any) -> what
/// panics if the value is falsy
pub fn assert_(args: []const Value, vm: *VM) !host.HostResult {
    if (revo.isFalse(args[0])) return panic_(&[1]Value{args[0]}, vm);
    return .data(args[0]);
}

/// > assert(what: any) -> what
/// panics if the value is falsy
pub fn assert_eq(args: []const Value, vm: *VM) !host.HostResult {
    if (vm.compare(args[0], args[1]) != .eq) {
        var buf = std.Io.Writer.Allocating.init(vm.runtime.alloc);
        defer buf.deinit();
        try buf.writer.writeAll("assert_eq failed: ");
        try append_data(&buf.writer, args[0], vm, .plain, vm.runtime.supports_color);
        try buf.writer.writeAll(" (");
        try buf.writer.writeAll(typeof(args[0], vm));
        try buf.writer.writeAll(") != ");
        try append_data(&buf.writer, args[1], vm, .plain, vm.runtime.supports_color);
        try buf.writer.writeAll(" (");
        try buf.writer.writeAll(typeof(args[1], vm));
        try buf.writer.writeAll(")");
        try vm.setPanicMessage(buf.written());
        return .other("panic");
    }
    return .data(args[0]);
}

/// > print(args: any...) -> atom
/// prints values to stdout with space separator
///     print("hello", 42, "world")
pub fn print(args: []const Value, vm: *VM) !host.HostResult {
    var pbuf: [256]u8 = undefined;
    var pw = revo.stdout().writerStreaming(vm.runtime.io, &pbuf);
    defer _ = pw.flush() catch {};
    if (args.len == 0) {
        _ = try pw.interface.writeAll("\n");
        try pw.flush();
        return host.HostResult.coreAtom(.ok);
    }
    for (args, 0..) |a, idx| {
        if (idx != 0) _ = try pw.interface.writeAll(" ");
        try append_data(&pw.interface, a, vm, .plain, vm.runtime.supports_color);
    }
    try pw.interface.print("\n", .{});
    try pw.flush();
    return .data(revo.Value.new.core(.ok));
}

/// > panic(args: any...) -> error
/// panics with given message
///     panic("something went wrong")
pub fn panic_(args: []const Value, vm: *VM) !host.HostResult {
    var buf = std.Io.Writer.Allocating.init(vm.runtime.alloc);
    defer buf.deinit();
    if (args.len == 0) {
        try buf.writer.writeAll("panic");
    } else {
        for (args, 0..) |arg, idx| {
            if (idx != 0) try buf.writer.writeAll(" ");
            try append_data(&buf.writer, arg, vm, .plain, vm.runtime.supports_color);
        }
    }
    try vm.setPanicMessage(buf.written());
    return .other("panic");
}

pub fn input(args: []const Value, vm: *VM) !host.HostResult {
    const rt = &vm.runtime;

    var read_eof = false;
    var delim: u8 = '\n';

    if (args.len > 1) return .errArity(args.len, 1);
    if (args.len == 1) {
        const t = args[0].asTable() orelse return .errType(0, "table", typeof(args[0], vm));
        const table = try vm.tables.get(t);

        if (try table.get(Value.new.atom(revo.CoreAtoms.delimiter.atomId()), vm)) |v| {
            if (v.asAtom()) |atom| {
                const eof_id = revo.CoreAtoms.eof.atomId();
                if (atom == revo.CoreAtoms.nil.atomId() or atom == eof_id)
                    read_eof = true
                else
                    return .errType(0, "string, :nil, or :eof", typeof(v, vm));
            } else if (v.asString()) |id| {
                const s = vm.stringValue(id);
                if (s.len == 1) {
                    delim = s[0];
                } else {
                    return .errType(0, "single char string", "string");
                }
            } else {
                return .errType(0, "string, :nil, or :eof", typeof(v, vm));
            }
        }
    }

    const file = revo.stdin();
    var result = try std.ArrayList(u8).initCapacity(vm.runtime.alloc, 128);
    defer result.deinit(vm.runtime.alloc);

    // drain leftover from previous call first
    if (rt.input_buf_len > 0 and !read_eof) {
        if (std.mem.findScalar(u8, rt.input_buf[0..rt.input_buf_len], delim)) |di| {
            // !!!! it will strip \r when the delimiter is \n (windows leaves those in)
            // an edge-case to keep in mind
            const line_end = if (delim == '\n' and di > 0 and rt.input_buf[di - 1] == '\r') di - 1 else di;

            try result.appendSlice(vm.runtime.alloc, rt.input_buf[0..line_end]);
            const rest = rt.input_buf[di + 1 .. rt.input_buf_len];

            std.mem.copyForwards(u8, rt.input_buf[0..rest.len], rest);
            rt.input_buf_len = rest.len;

            return host.HostResult.Ok(vm, try vm.adoptValueString(try result.toOwnedSlice(vm.runtime.alloc)));
        }

        try result.appendSlice(vm.runtime.alloc, rt.input_buf[0..rt.input_buf_len]);
        rt.input_buf_len = 0;
    }

    while (true) {
        const n = file.readStreaming(vm.runtime.io, &.{rt.input_buf[rt.input_buf_len..]}) catch |err| switch (err) {
            error.EndOfStream => {
                if (result.items.len > 0)
                    return host.HostResult.Ok(vm, try vm.adoptValueString(try result.toOwnedSlice(vm.runtime.alloc)));
                return host.HostResult.Err(vm, "EndOfStream");
            },
            else => |e| return e,
        };
        const total = rt.input_buf_len + n;

        if (!read_eof) {
            if (std.mem.findScalar(u8, rt.input_buf[0..total], delim)) |di| {
                const line_end = if (delim == '\n' and di > 0 and rt.input_buf[di - 1] == '\r') di - 1 else di;
                try result.appendSlice(vm.runtime.alloc, rt.input_buf[0..line_end]);

                const rest = rt.input_buf[di + 1 .. total];
                std.mem.copyForwards(u8, rt.input_buf[0..rest.len], rest);

                rt.input_buf_len = rest.len;
                return host.HostResult.Ok(vm, try vm.adoptValueString(try result.toOwnedSlice(vm.runtime.alloc)));
            }
        }

        try result.appendSlice(vm.runtime.alloc, rt.input_buf[0..total]);
        rt.input_buf_len = 0;
    }
}

pub fn cwd(args: []const Value, vm: *VM) !host.HostResult {
    _ = args;
    const cwd_path = try std.Io.Dir.cwd().realPathFileAlloc(vm.runtime.io, ".", vm.runtime.alloc);
    defer vm.runtime.alloc.free(cwd_path);
    return .data(try vm.ownValueString(cwd_path));
}

pub fn exit(args: []const Value, vm: *VM) !host.HostResult {
    if (args.len != 1) return .errArity(args.len, 1);
    const n = args[0].asNumOpt() orelse return .errType(0, "number", typeof(args[0], vm));
    const status: u8 = host.numToInt(u8, n) orelse 255;
    std.process.exit(status);
}

pub fn env(args: []const Value, vm: *VM) !host.HostResult {
    // really dont feel like threading environ_map down from main, sorry
    if (args.len > 1) return .errArity(args.len, 1);

    if (args.len == 0) {
        const t_id = try vm.tables.create();
        var i: usize = 0;
        while (std.c.environ[i]) |entry| : (i += 1) {
            const kv = std.mem.span(entry);
            const eq = std.mem.findScalar(u8, kv, '=') orelse continue;
            try vm.putField(t_id, kv[0..eq], try vm.ownValueString(kv[eq + 1 ..]));
        }
        return .data(Value.new.table(t_id));
    }

    const name = args[0].asString() orelse return .errType(0, "string", typeof(args[0], vm));
    const name_z = try vm.runtime.alloc.dupeSentinel(u8, vm.stringValue(name), 0);
    defer vm.runtime.alloc.free(name_z);

    if (std.c.getenv(name_z)) |val| return .data(try vm.ownValueString(std.mem.span(val)));
    return .data(Value.new.nil());
}

pub fn setenv_(args: []const Value, vm: *VM) !host.HostResult {
    const name = args[0].asString() orelse return .errType(0, "string", typeof(args[0], vm));
    const value = args[1].asString() orelse return .errType(1, "string", typeof(args[1], vm));

    const name_s = vm.stringValue(name);
    const value_s = vm.stringValue(value);
    const name_z = try vm.runtime.alloc.dupeSentinel(u8, name_s, 0);
    defer vm.runtime.alloc.free(name_z);
    const value_z = try vm.runtime.alloc.dupeSentinel(u8, value_s, 0);
    defer vm.runtime.alloc.free(value_z);

    // really dont feel like threading environ_map down from main, sorry
    _ = libc_setenv(name_z.ptr, value_z.ptr, 1);
    return .data(Value.new.core(.ok));
}

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
const libc_setenv = setenv;

/// the runtime half of `import`, takes a realpath
pub fn internal_import(args: []const Value, vm: *VM) !host.HostResult {
    const path = args[0].asString() orelse return .errType(0, "string", typeof(args[0], vm));
    return awaitModule(vm, vm.stringValue(path), try revo.run.startModule(vm, vm.stringValue(path), .{}));
}

pub var static_natives: ?*const fn (name: []const u8) ?[*]const revo.callable.HostBinding = null;

pub fn internal_native(args: []const Value, vm: *VM) !host.HostResult {
    const name = args[0].asString() orelse return .errType(0, "string", typeof(args[0], vm));
    const alloc = vm.runtime.alloc;

    if (static_natives) |lookup| {
        const table = lookup(vm.stringValue(name)) orelse return .errImportFailed("no such std native");
        return nativeTable(vm, revo.ffi.hostFuncs(vm, table) catch |err| return .errImportFailed(@errorName(err)));
    }

    const dir = for (vm.collections.items) |c| {
        if (std.mem.eql(u8, c.name, "std")) break c.dir;
    } else return .errImportFailed("no std dir, so no std natives");

    const target = builtin.target;
    const lib_name = try std.fmt.allocPrint(alloc, "{s}revo_std{s}", .{ target.libPrefix(), target.dynamicLibSuffix() });
    defer alloc.free(lib_name);
    const path = try std.Io.Dir.path.join(alloc, &.{ dir, lib_name });
    defer alloc.free(path);
    const symbol = try std.fmt.allocPrintSentinel(alloc, "revo_std_{s}", .{vm.stringValue(name)}, 0);
    defer alloc.free(symbol);

    const fns = revo.ffi.loadHost(vm, path, symbol) catch |err| return .errImportFailed(@errorName(err));
    return nativeTable(vm, fns);
}

fn nativeTable(vm: *VM, fns: []const host.HostFunc) !host.HostResult {
    defer vm.runtime.alloc.free(fns);

    const t_id = try vm.tables.create();
    for (fns) |f| {
        const fn_id = try vm.callable.create(.{ .host = f });
        try vm.putField(t_id, f.name, Value.new.function(fn_id));
    }

    return .data(Value.new.table(t_id));
}

/// the module's value, parking on its loading fiber when it's still running
pub fn awaitModule(vm: *VM, path: []const u8, start: revo.run.ModuleStart) !host.HostResult {
    const fid = switch (start) {
        .loaded => |v| return .data(v),
        .failed => |f| return .errImportFailed(f.reason),
        .loading => |fid| fid,
    };

    if (try importCycle(vm, fid)) |chain| return .errCyclicImport(chain);

    if (vm.host_call_depth > 0) {
        if (try revo.vm.dispatch.pumpUntilDone(vm, fid)) |failure| {
            if (revo.lang.diagnostic.primarySpan(failure.report)) |span| vm.panic_span = span.span;
            return host.HostResult.errAssertionFailed(failure.report.message);
        }

        return switch (vm.modules.get(path).?) {
            .loaded => |v| .data(v),
            .loading => .errImportFailed("module did not finish loading"),
        };
    }

    try vm.sched.fibers.items[fid].waiters.append(vm.runtime.alloc, vm.sched.currentID());
    vm.sched.parkCurrent(.{ .join = fid });
    return .parked();
}

/// `a.rv -> b.rv -> a.rv` when joining fid would wait on itself
/// ; follows the join chain from the loading fiber
pub fn importCycle(vm: *VM, fid: VM.FiberID) !?[]const u8 {
    const me = vm.sched.currentID();
    var cur = fid;
    var steps: usize = 0;
    while (cur != me) : (steps += 1) {
        if (steps > vm.sched.fibers.items.len) return null;
        cur = switch (vm.sched.fibers.items[cur].wait) {
            .join => |next| next,
            else => return null,
        };
    }

    var out: std.Io.Writer.Allocating = .init(vm.runtime.diagAlloc());
    const w = &out.writer;

    if (fid == me) {
        const p = vm.module_fibers.get(me) orelse "?";
        try w.print("import cycle: `{s}` imports itself while its still loading", .{std.Io.Dir.path.basename(p)});
        return out.written();
    }

    try w.writeAll("import cycle: ");
    if (vm.module_fibers.get(me)) |p| try w.print("{s} -> ", .{std.Io.Dir.path.basename(p)});
    cur = fid;
    while (true) {
        const p = vm.module_fibers.get(cur) orelse "?";
        try w.writeAll(std.Io.Dir.path.basename(p));
        if (cur == me) break;
        try w.writeAll(" -> ");
        cur = vm.sched.fibers.items[cur].wait.join;
    }

    return out.written();
}

fn append_data(writer: *std.Io.Writer, val: Value, vm: *VM, mode: Value.PrintMode, color: bool) !void {
    try val.write(writer, vm, mode, color);
}

pub fn callUnaryMetamethod(mm: Value, val: Value, vm: *VM) host.HostResult {
    if (!mm.isFunction()) return .errType(0, "function", typeof(mm, vm));
    const result = vm.callFunctionParts(mm, null, &.{val}, null) catch |err| {
        return .other(@errorName(err));
    };
    return .data(result);
}

// type utils
pub fn registerTypePredicates(vm: *VM) !void {
    inline for (@typeInfo(revo.memory.ValueTag).@"enum".field_names) |field_name| {
        // you can't tell a resource from an opaque in revo, so both are `handle?`
        if (comptime std.mem.eql(u8, field_name, "resource") or std.mem.eql(u8, field_name, "opaque")) continue;
        const func = struct {
            fn is_of(args: []const Value, _: *VM) !host.HostResult {
                for (args) |arg| {
                    if (arg.tag() != @field(revo.memory.ValueTag, field_name)) {
                        return ._bool(false);
                    }
                }
                return ._bool(true);
            }
        }.is_of;
        const id = try vm.callable.create(.{ .host = host.define(
            &[1]host.ParamType{.any},
            func,
        ) });
        const atom = try vm.internAtom(field_name ++ "?");
        const val = Value.new.function(id);
        try vm.user_globals.put(atom, val);
        try vm.builtin_globals.put(atom, val);
    }

    const handle_id = try vm.callable.create(.{ .host = host.define(&[1]host.ParamType{.any}, struct {
        fn is_handle(args: []const Value, _: *VM) !host.HostResult {
            for (args) |arg| if (arg.tag() != .resource and arg.tag() != .@"opaque") return ._bool(false);
            return ._bool(true);
        }
    }.is_handle) });
    const handle_atom = try vm.internAtom("handle?");
    try vm.user_globals.put(handle_atom, Value.new.function(handle_id));
    try vm.builtin_globals.put(handle_atom, Value.new.function(handle_id));
}

test "type predicates" {
    try testing.topTrue("number?(42)");
    try testing.topTrue("string?(\"hello\")");
    try testing.topTrue("table?({})");
    try testing.topTrue("atom?(:ok)");
    try testing.topTrue("function?(fn() 42)");
    try testing.topTrue("handle?(chan())");
    try testing.topFalse("handle?({})");
}

test "compare" {
    try testing.topAtom("compare(1, 2)", "less");
    try testing.topAtom("compare(2, 2)", "equal");
    try testing.topAtom("compare(3, 2)", "greater");
    try testing.topAtom("compare('a', 'b')", "less");
    try testing.topAtom("compare('b', 'a')", "greater");
    try testing.topAtom("compare(:a, :a)", "equal");
    try testing.topAtom("compare({}, {})", "equal");
}

test "revo.info() links its nested flags table without a stale pointer" {
    // revo.info() creates the `out` table, then creates a second `flags` table.
    // the second create can reallocate the table pool, so `out` must be
    // fetched after it. these checks fail (or trip the allocator) if `out`
    // is written through a dangling pointer.
    try testing.topTrue("table?(revo.info().flags)");
    try testing.topFalse("revo.info().flags.dump");
    try testing.topTrue("number?(revo.info().stack_depth)");
    try testing.topTrue("revo.info().version:starts_with?('revo ')");
    try testing.topTrue("revo.info().threads >= 1");
    try testing.topTrue("table?(revo.info().features)");
}

test "array sort" {
    try testing.topNumber("{3, 1, 2}:sort():at(0)", 1);
    try testing.topNumber("{3, 1, 2}:sort():at(2)", 3);
    try testing.topNumber("{1, 5, 3}:sort(fn(a) 0 - a):at(0)", 5);
}

test "table pairs and ipairs" {
    try testing.topNumber("iter.collect({5, 7, a = 9}:pairs()):len()", 3);
    try testing.topNumber("iter.collect({5, 7, a = 9}:pairs()):at(2):at(1)", 9);
    try testing.topNumber("iter.collect({5, 7, a = 9}:ipairs()):len()", 2);
    try testing.topNumber("iter.collect({5, 7}:ipairs()):at(1):at(0)", 1);
    try testing.topNumber("iter.collect({5, 7}:ipairs()):at(1):at(1)", 7);
    try testing.topNumber("iter.collect(iter.take({5, 7, 9}:ipairs(), 2)):len()", 2);
}

test "array transform" {
    try testing.topNumber("{1, 2, 3}:reverse():at(0)", 3);
    try testing.topNumber("iter.sum({1, 2, 3}:unique())", 6);
    try testing.topNumber("iter.sum({1, 2, 1, 3, 2}:unique())", 6);
}

test "string chars and bytes" {
    try testing.topNumber("len(\"abc\":chars())", 3);
    try testing.topNumber("\"a\":byte()", 97);
    try testing.topNumber("\"Hello\":byte()", 72);
    try testing.topString("string.char(104) ~ string.char(105)", "hi");
}

test "array flatten" {
    try testing.topNumber("iter.sum({{1, 2}, {3, 4}}:flatten())", 10);
    try testing.topNumber("iter.sum({{1}, {2, 3}, {4}}:flatten())", 10);
}

test "baselib json time and string modules are exposed" {
    try testing.topString("json.encode({\"a\", \"b\", \"c\"}):unwrap()", "[\"a\",\"b\",\"c\"]");
    try testing.topNumber("json.decode(\"{{ \\\"a\\\" : 1}}\"):unwrap().a", 1);
    try testing.topTrue("os.now() > 0");
    try testing.topTrue("os.clock() >= 0");
    try testing.topNumber("len(string.split(\"a,b\", \",\"))", 2);
}

test "len" {
    try testing.topNumber("len(\"hi\")", 2);
    try testing.topNumber("len(\"\")", 0);
    try testing.topNumber("len(\"abcde\")", 5);
    try testing.topNumber("len({1, 2, 3})", 3);
    try testing.topNumber("len({1})", 1);
    try testing.topNumber("len({})", 0);
}

test "meatballs are distinct" {
    try testing.topString(
        \\ const a = set_meta({}, {__tostring = fn(self) "foo"})
        \\ const b = set_meta({}, {__tostring = fn(self) "bar"})
        \\ string(a)
    , "foo");

    try testing.topString(
        \\ const a = set_meta(:true, {__tostring = fn(self) "foo"})
        \\ string(1 == 1)
    , "foo");
}

test "bullshit: metatable constructors closures and method chaining" {
    try testing.topNumber(
        \\ let Counter = set_meta({}, {
        \\   new = fn(start) do
        \\     const state = {n = start}
        \\     set_meta(state, {
        \\       inc = fn(s, step) do s.n = s.n + step s end,
        \\       value = fn(s) s.n
        \\     })
        \\   end
        \\ })
        \\ let a = Counter.new(10)
        \\ let b = Counter.new(1)
        \\ a:inc(5):inc(7)
        \\ b:inc(2)
        \\ a:value() * 10 + b:value()
    , 223);
}

test "Hosts register as functions" {
    try testing.topType("len", .function);
    try testing.topType("number", .table);
    try testing.topType("assert", .function);
    try testing.topTrue("assert(typeof(len) == :function)");
}
