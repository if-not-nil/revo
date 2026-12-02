const Args = root.host.ArgTypes;

pub const Impl = struct {
    pub fn len(vm: *VM, self: Args.string) !HostResult {
        const str = vm.stringValue(@backingInt(self));
        return .data(Value.new.num(str.len));
    }

    pub fn upper(vm: *VM, self: Args.string) !HostResult {
        const str = vm.stringValue(@backingInt(self));
        const buf = try vm.runtime.alloc.dupe(u8, str);
        for (buf) |*c| c.* = std.ascii.toUpper(c.*);
        return .data(try vm.adoptValueStringNoDedup(buf));
    }

    pub fn lower(vm: *VM, self: Args.string) !HostResult {
        const str = vm.stringValue(@backingInt(self));
        const buf = try vm.runtime.alloc.dupe(u8, str);
        for (buf) |*c| c.* = std.ascii.toLower(c.*);
        return .data(try vm.adoptValueStringNoDedup(buf));
    }

    pub fn replace(vm: *VM, self: Args.string, old: Args.string, new: Args.string) !HostResult {
        const str = vm.stringValue(@backingInt(self));
        const o = vm.stringValue(@backingInt(old));
        const n = vm.stringValue(@backingInt(new));
        if (o.len == 0) return .data(try vm.adoptValueStringNoDedup(try vm.runtime.alloc.dupe(u8, str)));
        const res = try std.mem.replaceOwned(u8, vm.runtime.alloc, str, o, n);
        return .data(try vm.adoptValueStringNoDedup(res));
    }

    pub fn split(vm: *VM, self: Args.string, delim: Args.string) !HostResult {
        const str = vm.stringValue(@backingInt(self));
        const d = vm.stringValue(@backingInt(delim));
        if (d.len == 0) return chars(vm, self);
        var parts = try std.ArrayList(Value).initCapacity(vm.runtime.alloc, 10);
        defer parts.deinit(vm.runtime.alloc);

        const collapse = d.len == 1 and d[0] == ' ';
        var pos: usize = 0;
        while (std.mem.find(u8, str[pos..], d)) |idx| {
            const abs_idx = pos + idx;
            const part = str[pos..abs_idx];
            if (!collapse or part.len > 0) {
                try parts.append(vm.runtime.alloc, try vm.ownValueStringNoDedup(part));
            }
            pos = abs_idx + d.len;
        }
        const final_part = str[pos..];
        if (!collapse or final_part.len > 0) {
            try parts.append(vm.runtime.alloc, try vm.ownValueStringNoDedup(final_part));
        }

        return .data(try vm.tableOfSlice(parts.items));
    }

    pub fn trim(vm: *VM, self: Args.string) !HostResult {
        const str = vm.stringValue(@backingInt(self));
        return .data(try vm.ownValueStringNoDedup(std.mem.trim(u8, str, " \t\r\n")));
    }

    pub fn reverse(vm: *VM, self: Args.string) !HostResult {
        const str = vm.stringValue(@backingInt(self));
        const duped = try vm.runtime.alloc.dupe(u8, str);
        std.mem.reverse(u8, duped);
        return .data(try vm.adoptValueStringNoDedup(duped));
    }

    pub fn chars(vm: *VM, self: Args.string) !HostResult {
        const str = vm.stringValue(@backingInt(self));
        var out = try std.ArrayList(Value).initCapacity(vm.runtime.alloc, str.len);
        defer out.deinit(vm.runtime.alloc);
        for (str) |b| {
            const one = try vm.adoptValueStringNoDedup(try vm.runtime.alloc.dupe(u8, &[_]u8{b}));
            try out.append(vm.runtime.alloc, one);
        }
        return .data(try vm.tableOfSlice(out.items));
    }

    pub fn lines(vm: *VM, self: Args.string) !HostResult {
        const str = vm.stringValue(@backingInt(self));
        var out: std.ArrayList(Value) = .empty;
        defer out.deinit(vm.runtime.alloc);

        var it = std.mem.splitScalar(u8, str, '\n');
        while (it.next()) |raw| {
            // the empty piece after a last "\n" is not a line
            if (it.peek() == null and raw.len == 0) break;
            const line = std.mem.trimEnd(u8, raw, "\r");
            try out.append(vm.runtime.alloc, try vm.ownValueStringNoDedup(line));
        }
        return .data(try vm.tableOfSlice(out.items));
    }

    pub fn byte(vm: *VM, self: Args.string, idx: Args.Optional(.number, 0)) !HostResult {
        const str = vm.stringValue(@backingInt(self));
        const i = root.host.numToInt(usize, idx.value) orelse return .errType(1, "non-negative integer", "invalid integer");
        if (i >= str.len) return .data(revo.Value.new.core(.undef));
        return .data(Value.new.num(str[i]));
    }

    pub fn index_of(vm: *VM, self: Args.string, search: Args.string) !HostResult {
        const str = vm.stringValue(@backingInt(self));
        const s = vm.stringValue(@backingInt(search));
        if (std.mem.find(u8, str, s)) |idx| {
            return .data(Value.new.num(idx));
        }
        return .data(revo.Value.new.core(.nil));
    }

    pub fn char(vm: *VM, n: Args.number) !HostResult {
        const code: u32 = root.host.numToInt(u32, n) orelse return .errType(0, "non-negative integer", "invalid integer");
        if (code > 127) return .other("ASCII code out of range");
        const one = try vm.runtime.alloc.dupe(u8, &[_]u8{@as(u8, @truncate(code))});
        return .data(try vm.adoptValueString(one));
    }

    pub fn join(vm: *VM, tbl: Args.table, sep: Args.string) !HostResult {
        const tbl_data = try vm.tables.get(@backingInt(tbl));
        const separator = vm.stringValue(@backingInt(sep));
        var buf = try std.ArrayList(u8).initCapacity(vm.runtime.alloc, 64);
        defer buf.deinit(vm.runtime.alloc);
        for (tbl_data.array.items, 0..) |item, i| {
            const item_str = if (item.asString()) |sid|
                vm.stringValue(sid)
            else if (item.asNumOpt()) |num| blk: {
                var fmt_buf: [64]u8 = undefined;
                break :blk std.mem.print(&fmt_buf, "{}", .{num}) catch "?";
            } else "?";
            try buf.appendSlice(vm.runtime.alloc, item_str);
            if (i < tbl_data.array.items.len - 1) {
                try buf.appendSlice(vm.runtime.alloc, separator);
            }
        }
        return .data(try vm.adoptValueStringNoDedup(try buf.toOwnedSlice(vm.runtime.alloc)));
    }

    pub fn concat(vm: *VM, self: Args.string, other: Args.string) !HostResult {
        const l_str = vm.stringValue(@backingInt(self));
        const r_str = vm.stringValue(@backingInt(other));
        if (l_str.len == 0) return .data(Value.new.str(@backingInt(other)));
        if (r_str.len == 0) return .data(Value.new.str(@backingInt(self)));
        const buf = try std.mem.concat(vm.runtime.alloc, u8, &.{ l_str, r_str });
        return .data(try vm.adoptValueStringNoDedup(buf));
    }

    pub fn repeat(vm: *VM, self: Args.string, n: Args.number) !HostResult {
        const str = vm.stringValue(@backingInt(self));
        const times: i64 = root.host.numToInt(i64, n) orelse return .errType(1, "integer number", "non-integer numberber");
        if (times < 0) return .errType(1, "non-negative numberber", "negative number");
        const count: usize = @intCast(times);
        if (count == 0) return .data(try vm.ownValueString(""));
        if (count == 1) return .data(Value.new.str(@backingInt(self)));
        const total_len = std.math.mul(usize, str.len, count) catch return .other("result too large");
        const buf = try vm.runtime.alloc.alloc(u8, total_len);
        for (0..count) |i| {
            @memcpy(buf[i * str.len ..][0..str.len], str);
        }
        return .data(try vm.adoptValueStringNoDedup(buf));
    }

    pub fn __call(vm: *VM, self: Args.any, arg: Args.any) !HostResult {
        _ = self;
        return root.string_(&.{arg}, vm);
    }

    pub fn @"has?"(vm: *VM, self: Args.string, arg: Args.string) !HostResult {
        const str = vm.stringValue(@backingInt(self));
        const search = vm.stringValue(@backingInt(arg));
        return ._bool(std.mem.find(u8, str, search) != null);
    }
    pub fn @"starts_with?"(vm: *VM, self: Args.string, prefix: Args.string) !HostResult {
        const str = vm.stringValue(@backingInt(self));
        const pfx = vm.stringValue(@backingInt(prefix));
        return ._bool(std.mem.startsWith(u8, str, pfx));
    }
    pub fn @"ends_with?"(vm: *VM, self: Args.string, suffix: Args.string) !HostResult {
        const str = vm.stringValue(@backingInt(self));
        const sfx = vm.stringValue(@backingInt(suffix));
        return ._bool(std.mem.endsWith(u8, str, sfx));
    }

    pub fn @"upper?"(vm: *VM, self: Args.string) !HostResult {
        const str = vm.stringValue(@backingInt(self));
        if (str.len == 0) return ._bool(false);
        for (str) |c| {
            if (!std.ascii.isUpper(c)) return ._bool(false);
        }
        return ._bool(true);
    }

    pub fn @"lower?"(vm: *VM, self: Args.string) !HostResult {
        const str = vm.stringValue(@backingInt(self));
        if (str.len == 0) return ._bool(false);
        for (str) |c| {
            if (!std.ascii.isLower(c)) return ._bool(false);
        }
        return ._bool(true);
    }

    pub fn @"alnum?"(vm: *VM, self: Args.string) !HostResult {
        const str = vm.stringValue(@backingInt(self));
        if (str.len == 0) return ._bool(false);
        for (str) |c| {
            if (!std.ascii.isAlphanumeric(c)) return ._bool(false);
        }
        return ._bool(true);
    }

    pub fn @"alpha?"(vm: *VM, self: Args.string) !HostResult {
        const str = vm.stringValue(@backingInt(self));
        if (str.len == 0) return ._bool(false);
        for (str) |c| {
            if (!std.ascii.isAlphabetic(c)) return ._bool(false);
        }
        return ._bool(true);
    }

    pub fn @"whitespace?"(vm: *VM, self: Args.string) !HostResult {
        const str = vm.stringValue(@backingInt(self));
        if (str.len == 0) return ._bool(false);
        for (str) |c| {
            if (!std.ascii.isWhitespace(c)) return ._bool(false);
        }
        return ._bool(true);
    }

    pub fn @"punct?"(vm: *VM, self: Args.string) !HostResult {
        const str = vm.stringValue(@backingInt(self));
        if (str.len == 0) return ._bool(false);
        for (str) |c| {
            if (!std.ascii.isPunctuation(c)) return ._bool(false);
        }
        return ._bool(true);
    }
};

pub const impls: []const root.specs.Impl = root.host.impls(Impl).val ++ &[_]root.specs.Impl{
    .{ .name = "format", .f = root.host.defineVariadic(&[_]root.host.ParamType{.string}, root.fmt) },
};

test "string metatable" {
    try testing.topString("\"hello\"[0..2]", "he");

    try testing.topNumber("len(\"asdf\")", 4);
    try testing.topNumber("\"asdf\":len()", 4);
    try testing.topString("let s = \"asdf\"; s[0..1] ~ \"y\" ~ s[2..]", "aydf");
    try testing.topString("string(\"asdf\")", "asdf");
    try testing.topString("\"asdf\"[2]", "d");
    try testing.topString("\"asdf\" ~ \"qwer\"", "asdfqwer");
}

test "string lines" {
    try testing.topNumber("\"a\\nb\\n\":lines():len()", 2);
    try testing.topNumber("\"a\\nb\":lines():len()", 2);
    try testing.topNumber("\"\":lines():len()", 0);
    try testing.topNumber("\"\\n\\n\":lines():len()", 2);
    try testing.topString("\"a\\r\\nb\":lines()[0]", "a");
    try testing.topString("\"x\\ny\":lines()[1]", "y");
}

test "string methods" {
    try testing.topTrue("\"hello\":has?(\"ell\")");
    try testing.topFalse("\"hello\":has?(\"xyz\")");
    try testing.topTrue("\"HELLO\":upper?()");
    try testing.topFalse("\"Hello\":upper?()");
    try testing.topTrue("\"hello\":lower?()");
    try testing.topFalse("\"Hello\":lower?()");
    try testing.topFalse("\"hello\":has?(\"xyz\")");
    try testing.topNumber("\"hello\":index_of(\"ll\")", 2);
    try testing.topAtom("\"hello\":index_of(\"zz\")", "nil");
    try testing.topString("string.char(97)", "a");
    try testing.topNumber("\"a\":byte()", 97);
    try testing.topNumber("\"hello\":byte(1)", 101);
    try testing.topAtom("\"hello\":byte(9)", "undef");
    try testing.topString("'hello':upper()", "HELLO");
    try testing.topNumber("'hello':index_of('el')", 1);
    try testing.expectSemanticError("'hello':index_of(42)");
    try testing.topString("'hello':replace('l', 'x')", "hexxo");
    try testing.expectSemanticError("'hello':replace(1, 'x')");
    try testing.topString("'hello':concat(' world')", "hello world");
    try testing.topString("\"\":concat(\"abc\")", "abc");
    try testing.topString("\"abc\":concat(\"\")", "abc");
    try testing.topString("\"ab\":repeat(3)", "ababab");
    try testing.topString("\"x\":repeat(1)", "x");
    try testing.topString("\"x\":repeat(0)", "");
}

const std = @import("std");

const revo = @import("../root.zig");
const testing = revo.lang.test_helpers;
const Value = revo.Value;
const VM = revo.VM;
const root = @import("root.zig");
const HostResult = root.host.HostResult;
