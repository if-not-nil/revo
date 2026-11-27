//
// dynamic library loading on top of vendored dyncall dynload
//
// std.DynLib has no windows backend so we just kind of have to do this
//

const builtin = @import("builtin");
const std = @import("std");

const c = struct {
    const Handle = opaque {};
    const Table = opaque {};

    extern "c" fn dlLoadLibrary(path: ?[*:0]const u8) ?*Handle;
    extern "c" fn dlFindSymbol(lib: ?*Handle, name: [*:0]const u8) ?*anyopaque;
    extern "c" fn dlFreeLibrary(lib: ?*Handle) void;
    extern "c" fn dlGetLibraryPath(lib: ?*Handle, out: [*]u8, size: c_int) c_int;

    extern "c" fn dlSymsInit(path: [*:0]const u8) ?*Table;
    extern "c" fn dlSymsCount(table: *Table) c_int;
    extern "c" fn dlSymsName(table: *Table, index: c_int) ?[*:0]const u8;
    extern "c" fn dlSymsCleanup(table: *Table) void;
};

/// a real os
const can_load = builtin.os.tag != .freestanding and
    builtin.os.tag != .wasi and
    !builtin.cpu.arch.isWasm();

/// static musl links a failing dlopen stub
const zig_elf = builtin.os.tag == .linux and
    (!builtin.link_libc or (builtin.abi == .musl and builtin.link_mode == .static));

/// where they overlap, methods match std.DynLib
pub const Lib = if (!can_load) StubLib else if (zig_elf) ElfLib else LoadedLib;

pub const LoadedLib = struct {
    handle: ?*c.Handle,

    pub fn openZ(lib_path: [*:0]const u8) error{OpenFailed}!LoadedLib {
        return .{ .handle = c.dlLoadLibrary(lib_path) orelse return error.OpenFailed };
    }

    /// running process
    pub fn openSelf() error{OpenFailed}!LoadedLib {
        return .{ .handle = c.dlLoadLibrary(null) orelse return error.OpenFailed };
    }

    pub fn lookup(self: *const LoadedLib, comptime T: type, name: [:0]const u8) ?T {
        const sym = c.dlFindSymbol(self.handle, name.ptr) orelse return null;
        return @ptrCast(@alignCast(sym));
    }

    pub fn close(self: *LoadedLib) void {
        c.dlFreeLibrary(self.handle);
        self.handle = null;
    }

    /// resolved path, when os can tell us
    pub fn path(self: *const LoadedLib, buf: []u8) ?[]const u8 {
        const need = c.dlGetLibraryPath(self.handle, buf.ptr, @intCast(buf.len));
        if (need <= 0) return null;

        const len: usize = @intCast(need);
        if (len > buf.len) return null;

        return std.mem.sliceTo(buf[0..len], 0);
    }
};

pub const ElfLib = struct {
    inner: std.DynLib,

    pub fn openZ(lib_path: [*:0]const u8) !ElfLib {
        return .{ .inner = try std.DynLib.openZ(lib_path) };
    }

    pub fn openSelf() error{SelfUnsupported}!ElfLib {
        return error.SelfUnsupported;
    }

    pub fn lookup(self: *ElfLib, comptime T: type, name: [:0]const u8) ?T {
        return self.inner.lookup(T, name);
    }

    pub fn close(self: *ElfLib) void {
        self.inner.close();
    }

    /// the elf loader keeps the path to itself
    pub fn path(_: *const ElfLib, _: []u8) ?[]const u8 {
        return null;
    }
};

/// no loader on this target, the caps gate every call site
pub const StubLib = struct {
    pub fn openZ(_: [*:0]const u8) error{Unsupported}!StubLib {
        return error.Unsupported;
    }

    pub fn openSelf() error{Unsupported}!StubLib {
        return error.Unsupported;
    }

    pub fn lookup(_: *const StubLib, comptime T: type, _: [:0]const u8) ?T {
        return null;
    }

    pub fn close(_: *StubLib) void {}

    pub fn path(_: *const StubLib, _: []u8) ?[]const u8 {
        return null;
    }
};

/// text for the last failed open
/// empty when the backend doesnt have it
pub fn lastError() []const u8 {
    if (comptime !can_load or zig_elf) return "";

    if (comptime builtin.os.tag == .windows) {
        return std.mem.print(&err_buf, "{t}", .{std.os.windows.GetLastError()}) catch "";
    }
    const msg = std.c.dlerror() orelse return "";
    return std.mem.span(msg);
}

threadlocal var err_buf: [128]u8 = undefined;

/// dlSyms parses the file
/// it needs the path not the loaded handle
pub const Syms = struct {
    table: ?*c.Table,

    pub fn openZ(path: [*:0]const u8) error{OpenFailed}!Syms {
        return .{ .table = c.dlSymsInit(path) orelse return error.OpenFailed };
    }

    pub fn count(self: *const Syms) usize {
        const table = self.table orelse return 0;
        const n = c.dlSymsCount(table);
        return if (n > 0) @intCast(n) else 0;
    }

    pub fn name(self: *const Syms, index: usize) ?[*:0]const u8 {
        const table = self.table orelse return null;
        return c.dlSymsName(table, @intCast(index));
    }

    pub fn close(self: *Syms) void {
        if (self.table) |table| c.dlSymsCleanup(table);
        self.table = null;
    }
};
