const Args = root.host.ArgTypes;

const OpenMode = enum { r, w, a };

const open_modes = [_]struct { name: []const u8, mode: OpenMode }{
    .{ .name = "read", .mode = .r },
    .{ .name = "write", .mode = .w },
    .{ .name = "append", .mode = .a },
};

const dir_default: f64 = if (builtin.target.os.tag == .windows) 0 else 0o777;

pub const Impl = struct {
    pub const @"os.readdir" = readdirImpl(Args.string);

    pub fn @"os.chdir"(vm: *VM, path: Args.string) !HostResult {
        _ = vm;
        _ = path;

        return .{ .ok = Value.new.core(.ok) };
    }

    pub fn @"os.which"(vm: *VM, name: Args.string) !HostResult {
        const cmd = vm.stringValue(@backingInt(name));
        if (cmd.len == 0) return .data(Value.new.nil());

        // a name with a slash is a path and PATH isnt searched for it
        if (std.mem.findScalar(u8, cmd, '/') != null) {
            const expanded = expandPath(vm, cmd) catch |err| return .skill(err);
            defer vm.runtime.alloc.free(expanded);

            if (!isExecutable(vm, expanded)) return .data(Value.new.nil());
            return .data(try vm.ownValueString(expanded));
        }

        const path_z = std.c.getenv("PATH") orelse return .data(Value.new.nil());
        var dirs = std.mem.splitScalar(u8, std.mem.span(path_z), std.Io.Dir.path.delimiter);
        while (dirs.next()) |dir| {
            if (dir.len == 0) continue;
            const full = try std.Io.Dir.path.join(vm.runtime.alloc, &.{ dir, cmd });
            defer vm.runtime.alloc.free(full);

            if (isExecutable(vm, full)) return .data(try vm.ownValueString(full));
        }
        return .data(Value.new.nil());
    }

    pub fn @"os.today"(vm: *VM) !HostResult {
        const secs: u64 = @intCast(@divFloor(std.Io.Clock.real.now(vm.runtime.io).toMilliseconds(), 1000));
        const day = std.time.epoch.EpochSeconds.getEpochDay(.{ .secs = secs });
        const year_day = day.calculateYearDay();
        const month_day = year_day.calculateMonthDay();
        const text = try std.fmt.allocPrint(
            vm.runtime.alloc,
            "{d:0>4}-{d:0>2}-{d:0>2}",
            .{ year_day.year, month_day.month.numeric(), month_day.day_index + 1 },
        );

        return .data(try vm.adoptValueString(text));
    }

    pub fn @"os.arch"(vm: *VM) !HostResult {
        return .data(try vm.ownValueString(@tagName(builtin.cpu.arch)));
    }

    pub fn @"os.tmpdir"(vm: *VM) !HostResult {
        const names: []const [:0]const u8 =
            if (builtin.target.os.tag == .windows)
                &.{ "TMP", "TEMP" }
            else
                &.{"TMPDIR"};

        for (names) |n| {
            const val = std.c.getenv(n) orelse continue;
            const dir = std.mem.span(val);
            if (dir.len > 0) return .data(try vm.ownValueString(std.mem.trimEnd(u8, dir, "/")));
        }
        return .data(try vm.ownValueString(if (builtin.target.os.tag == .windows) "C:\\Windows\\Temp" else "/tmp"));
    }

    pub fn @"os.realpath"(vm: *VM, path: Args.string) !HostResult {
        const expanded = expandPath(vm, vm.stringValue(@backingInt(path))) catch |err| return .skill(err);
        defer vm.runtime.alloc.free(expanded);

        const real = try Dir.cwd().realPathFileAlloc(vm.runtime.io, expanded, vm.runtime.alloc);
        defer vm.runtime.alloc.free(real);

        return .Ok(vm, try vm.ownValueString(real));
    }

    pub fn @"os.exists?"(vm: *VM, path: Args.string) !HostResult {
        const expanded = expandPath(vm, vm.stringValue(@backingInt(path))) catch |err| return .skill(err);
        defer vm.runtime.alloc.free(expanded);

        probe(vm, expanded) catch |err| switch (err) {
            error.FileNotFound => return .{ .ok = Value.new.boolean(false) },
            else => return .errIo(@errorName(err)),
        };

        return .{ .ok = Value.new.boolean(true) };
    }

    pub fn @"os.remove"(vm: *VM, path: Args.string, recursive: Args.Optional(.bool, false)) !HostResult {
        const expanded = expandPath(vm, vm.stringValue(@backingInt(path))) catch |err| return .skill(err);
        defer vm.runtime.alloc.free(expanded);

        if (recursive.value) {
            try Dir.cwd().deleteTree(vm.runtime.io, expanded);
            return .Ok(vm, revo.Value.new.core(.ok));
        }

        Dir.cwd().deleteFile(vm.runtime.io, expanded) catch |err| switch (err) {
            error.IsDir => {
                try Dir.cwd().deleteDir(vm.runtime.io, expanded);
                return .Ok(vm, revo.Value.new.core(.ok));
            },
            else => return err,
        };

        return .Ok(vm, revo.Value.new.core(.ok));
    }

    pub fn @"os.mkdir"(
        vm: *VM,
        path: Args.string,
        parents: Args.Optional(.bool, false),
        permissions: Args.Optional(.number, dir_default),
    ) !HostResult {
        const expanded = expandPath(vm, vm.stringValue(@backingInt(path))) catch |err| return .skill(err);
        defer vm.runtime.alloc.free(expanded);

        const perms = numPermissions(permissions.value) catch return .errType(1, "integer permissions", "number");

        if (parents.value) {
            _ = try Dir.cwd().createDirPathStatus(vm.runtime.io, expanded, perms);
        } else {
            try Dir.cwd().createDir(vm.runtime.io, expanded, perms);
        }

        return .Ok(vm, revo.Value.new.core(.ok));
    }

    pub fn @"os.touch"(vm: *VM, path: Args.string) !HostResult {
        const expanded = expandPath(vm, vm.stringValue(@backingInt(path))) catch |err| return .skill(err);
        defer vm.runtime.alloc.free(expanded);

        if (probe(vm, expanded)) {
            return .Ok(vm, revo.Value.new.core(.ok));
        } else |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        }

        const file = if (std.Io.Dir.path.isAbsolute(expanded))
            Dir.createFileAbsolute(vm.runtime.io, expanded, .{ .truncate = false })
        else
            Dir.cwd().createFile(vm.runtime.io, expanded, .{ .truncate = false });

        const f = try file;
        defer f.close(vm.runtime.io);

        return .Ok(vm, revo.Value.new.core(.ok));
    }

    pub fn @"os.copy"(vm: *VM, src: Args.string, dst: Args.string) !HostResult {
        const from = expandPath(vm, vm.stringValue(@backingInt(src))) catch |err| return .skill(err);
        defer vm.runtime.alloc.free(from);
        const to = expandPath(vm, vm.stringValue(@backingInt(dst))) catch |err| return .skill(err);
        defer vm.runtime.alloc.free(to);

        const st = try Dir.cwd().statFile(vm.runtime.io, from, .{});
        if (st.kind == .directory) return error.IsDir;

        try Dir.cwd().copyFile(from, Dir.cwd(), to, vm.runtime.io, .{});

        return .Ok(vm, revo.Value.new.core(.ok));
    }

    pub fn @"os.rename"(vm: *VM, old_path: Args.string, new_path: Args.string) !HostResult {
        const old = expandPath(vm, vm.stringValue(@backingInt(old_path))) catch |err| return .skill(err);
        defer vm.runtime.alloc.free(old);
        const new = expandPath(vm, vm.stringValue(@backingInt(new_path))) catch |err| return .skill(err);
        defer vm.runtime.alloc.free(new);

        try Dir.cwd().rename(old, Dir.cwd(), new, vm.runtime.io);

        return .Ok(vm, revo.Value.new.core(.ok));
    }

    pub fn @"file.read"(vm: *VM, self: Args.resource) !HostResult {
        const data = readAll(vm, self) catch |err| return switch (err) {
            error.InvalidFile, error.Closed => try stateErr(vm, err),
            else => err,
        };
        return .Ok(vm, try vm.adoptValueString(data));
    }

    pub fn @"file.lines"(vm: *VM, self: Args.resource) !HostResult {
        const data = readAll(vm, self) catch |err| return switch (err) {
            error.InvalidFile, error.Closed => try stateErr(vm, err),
            else => err,
        };
        defer vm.runtime.alloc.free(data);

        var out: std.ArrayList(Value) = .empty;
        defer out.deinit(vm.runtime.alloc);

        var it = std.mem.splitScalar(u8, data, '\n');
        while (it.next()) |raw| {
            // the empty piece after a last "\n" is not a line
            if (it.peek() == null and raw.len == 0) break;
            try out.append(vm.runtime.alloc, try vm.ownValueString(std.mem.trimEnd(u8, raw, "\r")));
        }
        return .Ok(vm, try vm.tableOfSlice(out.items));
    }

    pub fn @"file.write"(vm: *VM, self: Args.resource, data: Args.string, append: Args.Optional(.bool, false)) !HostResult {
        const h = openHandle(vm, self) catch |err| return stateErr(vm, err);
        if (!h.writable) return stateErr(vm, error.NotWritable);

        const fd = h.fd.?;
        const text = try vm.runtime.alloc.dupe(u8, vm.stringValue(@backingInt(data)));
        defer vm.runtime.alloc.free(text);

        const depth = revo.vm.dispatch.gilDropForBlocking(vm);
        errdefer revo.vm.dispatch.gilTakeAfterBlocking(vm, depth);

        // a tty or a pipe cant be truncated or seeked so we can give give it bytes instead
        const stream = blk: {
            var at: u64 = 0;
            if (append.value) {
                at = try fd.length(vm.runtime.io);
            } else fd.setLength(vm.runtime.io, 0) catch |err| switch (err) {
                error.NonResizable => break :blk true,
                else => return err,
            };
            fd.writePositionalAll(vm.runtime.io, text, at) catch |err| switch (err) {
                error.Unseekable => break :blk true,
                else => return err,
            };
            break :blk false;
        };
        if (stream) try fd.writeStreamingAll(vm.runtime.io, text);

        revo.vm.dispatch.gilTakeAfterBlocking(vm, depth);

        return .Ok(vm, Value.new.num(text.len));
    }

    pub const @"file.stat" = statImpl(Args.resource);

    pub fn @"file.close"(vm: *VM, self: Args.resource) !HostResult {
        const h = handleOf(vm, self) orelse return .skill(error.InvalidFile);
        if (h.fd) |fd| fd.close(vm.runtime.io);
        h.fd = null;
        return .Ok(vm, revo.Value.new.core(.ok));
    }

    /// at vm teardown the module lookup is already gone so it reads the cell directly
    pub fn @"file.__gc"(vm: *VM, self: Args.resource) !HostResult {
        const cell = vm.resources.get(@backingInt(self)) catch return .data(Value.new.core(.ok));
        const h: *Handle = @ptrCast(@alignCast(cell.ptr orelse return .data(Value.new.core(.ok))));

        if (h.fd) |fd| fd.close(vm.runtime.io);
        vm.runtime.alloc.free(h.path);
        vm.runtime.alloc.destroy(h);
        cell.ptr = null;

        return .data(Value.new.core(.ok));
    }

    pub const @"os.stat" = statImpl(Args.string);
};

pub const impls: []const specs.Impl = if (!revo.default_caps.io)
    &[_]specs.Impl{}
else
    root.host.impls(Impl).val ++ &[_]specs.Impl{
        // takes optional mode string, parsed by hand
        .{ .name = "file.open", .f = root.host.defineVariadic(&.{.string}, open_fn) },
    };

/// `{mode = :read}`, and nothing at all means `:read`
fn openMode(args: []const Value, vm: *VM) !OpenMode {
    if (args.len < 2) return .r;

    const opts = args[1];
    if (opts.asAtom()) |a| {
        if (a == revo.CoreAtoms.atomId(.nil) or a == revo.CoreAtoms.atomId(.none)) return .r;
        return error.InvalidMode;
    }
    if (!opts.isTable()) return error.InvalidMode;

    const mode = vm.getField(opts, "mode") orelse return .r;
    const a = mode.asAtom() orelse return error.InvalidMode;
    if (a == revo.CoreAtoms.atomId(.nil) or a == revo.CoreAtoms.atomId(.undef)) return .r;
    for (open_modes) |m| {
        if (a == try vm.internAtom(m.name)) return m.mode;
    }
    return error.InvalidMode;
}

fn open_fn(args: []const Value, vm: *VM) !HostResult {
    const raw = args[0].asString() orelse return .errType(0, "string", root.typeof(args[0], vm));
    const expanded = expandPath(vm, vm.stringValue(raw)) catch |err| return .skill(err);
    defer vm.runtime.alloc.free(expanded);

    const mode = openMode(args, vm) catch return .errType(1, "{mode = :read | :write | :append}", root.typeof(args[1], vm));

    const fd = switch (mode) {
        .r => try Dir.cwd().openFile(vm.runtime.io, expanded, .{}),
        .w => try Dir.cwd().createFile(vm.runtime.io, expanded, .{ .truncate = true, .read = true }),
        .a => Dir.cwd().openFile(vm.runtime.io, expanded, .{ .mode = .read_write }) catch |err| switch (err) {
            error.FileNotFound => try Dir.cwd().createFile(vm.runtime.io, expanded, .{ .truncate = false, .read = true }),
            else => return err,
        },
    };
    errdefer fd.close(vm.runtime.io);

    const h = try vm.runtime.alloc.create(Handle);
    errdefer vm.runtime.alloc.destroy(h);
    const path = try vm.runtime.alloc.dupe(u8, expanded);
    errdefer vm.runtime.alloc.free(path);
    h.* = .{ .path = path, .fd = fd, .writable = mode != .r };

    return .Ok(vm, try vm.ptrHandle(.file, h));
}

/// read the whole file
fn readAll(vm: *VM, self: Args.resource) ![]u8 {
    const h = try openHandle(vm, self);
    const fd = h.fd.?;

    const depth = revo.vm.dispatch.gilDropForBlocking(vm);
    errdefer revo.vm.dispatch.gilTakeAfterBlocking(vm, depth);

    const size = try fd.length(vm.runtime.io);
    if (size > max_read_size) return error.FileTooLarge;

    const data = try vm.runtime.alloc.alloc(u8, @intCast(size));
    errdefer vm.runtime.alloc.free(data);
    const n = try fd.readPositionalAll(vm.runtime.io, data, 0);

    revo.vm.dispatch.gilTakeAfterBlocking(vm, depth);
    return vm.runtime.alloc.realloc(data, n);
}

fn selfPath(vm: *VM, self: anytype) ![]const u8 {
    const T = @TypeOf(self);
    if (comptime T != Args.string and T != Args.resource) @compileError("fs path or handle expected");
    if (T == Args.string) {
        return vm.stringValue(@backingInt(self));
    } else {
        return (try openHandle(vm, self)).path;
    }
}

fn statImpl(comptime Self: type) fn (*VM, Self, Args.Optional(.bool, true)) anyerror!HostResult {
    return struct {
        fn f(vm: *VM, self: Self, follow: Args.Optional(.bool, true)) anyerror!HostResult {
            const raw = selfPath(vm, self) catch |err| return stateErr(vm, err);
            const expanded = expandPath(vm, raw) catch |err| return .skill(err);
            defer vm.runtime.alloc.free(expanded);
            return .Ok(vm, try statPath(vm, expanded, follow.value));
        }
    }.f;
}

fn readdirImpl(comptime Self: type) fn (*VM, Self) anyerror!HostResult {
    return struct {
        fn f(vm: *VM, self: Self) anyerror!HostResult {
            const raw = selfPath(vm, self) catch |err| return .skill(err);
            const expanded = expandPath(vm, raw) catch |err| return .skill(err);
            defer vm.runtime.alloc.free(expanded);
            return .Ok(vm, try listDir(vm, expanded));
        }
    }.f;
}

/// a closed or read-only handle is a revo error btu a bad handle is a skill error
fn stateErr(vm: *VM, err: anyerror) !HostResult {
    return switch (err) {
        error.Closed, error.NotWritable => HostResult.Err(vm, @errorName(err)),
        else => .skill(err),
    };
}

// -- [helpers] ---------------------------------------------------------------

// Anything that isn't a pattern

fn expandPath(vm: *VM, path: []const u8) ![]u8 {
    if (path.len == 0 or path[0] != '~') return vm.runtime.alloc.dupe(u8, path);

    if (path.len > 1 and path[1] != '/') return error.UnsupportedExpansion;

    const home_z = try vm.runtime.alloc.dupeSentinel(u8, "HOME", 0);
    defer vm.runtime.alloc.free(home_z);

    const home_ptr = std.c.getenv(home_z) orelse return error.NoHome;
    const home = std.mem.span(home_ptr);

    if (path.len == 1) return vm.runtime.alloc.dupe(u8, home);

    return std.mem.concat(vm.runtime.alloc, u8, &.{ home, path[1..] });
}

fn numPermissions(n: f64) !File.Permissions {
    if (!std.math.isFinite(n) or @floor(n) != n) return error.InvalidPermissions;
    const raw: PermTag = @intFromFloat(n);
    return @as(File.Permissions, @fromBackingInt(@intCast(raw)));
}

fn isExecutable(vm: *VM, path: []const u8) bool {
    const st = Dir.cwd().statFile(vm.runtime.io, path, .{}) catch return false;
    if (st.kind == .directory) return false;
    Dir.cwd().access(vm.runtime.io, path, .{ .execute = true }) catch return false;
    return true;
}

fn probe(vm: *VM, path: []const u8) !void {
    const file = if (std.Io.Dir.path.isAbsolute(path))
        Dir.openFileAbsolute(vm.runtime.io, path, .{ .allow_directory = true, .path_only = true })
    else
        Dir.cwd().openFile(vm.runtime.io, path, .{ .allow_directory = true, .path_only = true });

    const f = try file;
    defer f.close(vm.runtime.io);
}

fn listDir(vm: *VM, path: []const u8) !Value {
    const open_dir = try Dir.cwd().openDir(vm.runtime.io, path, .{ .iterate = true });
    defer open_dir.close(vm.runtime.io);
    var iter = open_dir.iterate();

    var entries = try std.ArrayList(Value).initCapacity(vm.runtime.alloc, 16);
    defer entries.deinit(vm.runtime.alloc);

    while (try iter.next(vm.runtime.io)) |ent| {
        const entry_table = try vm.tables.create();
        try vm.putField(entry_table, "name", try vm.ownValueString(ent.name));
        try vm.putField(entry_table, "kind", try vm.atomValue(kindName(ent.kind)));
        try entries.append(vm.runtime.alloc, Value.new.table(entry_table));
    }

    return try vm.tableOfSlice(entries.items);
}

fn statPath(vm: *VM, path: []const u8, follow: bool) !Value {
    const st = try Dir.cwd().statFile(vm.runtime.io, path, .{ .follow_symlinks = follow });
    return makeStatTable(vm, st);
}

pub const max_read_size = 1024 * 1024 * 1024;
const PermTag = @typeInfo(File.Permissions).@"enum".tag_type;

/// what a file resource points at, `fd` is null once closed
const Handle = struct {
    path: []u8,
    fd: ?File,
    writable: bool,
};

fn handleOf(vm: *VM, self: Args.resource) ?*Handle {
    const ptr = vm.handlePtr(Value.new.resource(@backingInt(self)), .file) orelse return null;
    return @ptrCast(@alignCast(ptr));
}

/// the handle, or `InvalidFile` and `Closed`
fn openHandle(vm: *VM, self: Args.resource) !*Handle {
    const h = handleOf(vm, self) orelse return error.InvalidFile;
    if (h.fd == null) return error.Closed;
    return h;
}

fn kindName(kind: File.Kind) []const u8 {
    return switch (kind) {
        .sym_link => "symlink",
        else => |e| @tagName(e),
    };
}

fn makeStatTable(vm: *VM, stat: File.Stat) !Value {
    const table = try vm.tables.create();

    try vm.putField(table, "size", Value.new.num(stat.size));
    try vm.putField(table, "kind", try vm.atomValue(@tagName(stat.kind)));
    try vm.putField(table, "permissions", Value.new.num(@backingInt(stat.permissions)));
    try vm.putField(table, "mtime", Value.new.num(stat.mtime.toSeconds()));
    try vm.putField(table, "atime", Value.new.num((stat.atime orelse stat.mtime).toSeconds()));
    try vm.putField(table, "ctime", Value.new.num(stat.ctime.toSeconds()));

    return Value.new.table(table);
}

fn sourceForPath(comptime template: []const u8, path: []const u8) ![]u8 {
    return alloc.print(template, .{path});
}

test "os.today is an iso date" {
    try testing.topTrue("os.today():len() == 10 and os.today():split('-'):len() == 3");
    try testing.topTrue("number(os.today():split('-')[0])? >= 2026");
}

test "os.which, arch, tmpdir and realpath" {
    try testing.topTrue("os.which(\"sh\") != :nil");
    try testing.topTrue("os.which(\"/bin/sh\") == \"/bin/sh\"");
    try testing.topTrue("os.which(\"definitely_not_a_command_zz\") == :nil");
    try testing.topTrue("os.which(\"/tmp\") == :nil");
    try testing.topTrue("os.arch():len() > 0");
    try testing.topTrue("os.tmpdir():len() > 0");
    try testing.topTrue("os.realpath(\"/tmp/../tmp/.\")? == os.realpath(\"/tmp\")?");
    try testing.topTrue(
        \\ match os.realpath("/nope/zz")
        \\ | {:err, :FileNotFound} => :true
        \\ | _ => :false
    );
}

test "file.open/read reads file contents" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "a.txt", .data = "hello from fs" });

    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);
    const file_path = try std.Io.Dir.path.join(alloc, &.{ dir_path, "a.txt" });
    defer alloc.free(file_path);

    const source = try sourceForPath(
        \\ file.open('{s}')?:read()?
    , file_path);
    defer alloc.free(source);

    try testing.topString(source, "hello from fs");
}

test "file.write overwrites file" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "w.txt", .data = "old" });

    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);
    const file_path = try std.Io.Dir.path.join(alloc, &.{ dir_path, "w.txt" });
    defer alloc.free(file_path);

    const source = try sourceForPath(
        \\ const f = file.open('{s}', {{mode = :write}})?
        \\ f:write("new value", :false)?
        \\ f:read()?
    , file_path);
    defer alloc.free(source);

    try testing.topString(source, "new value");
}

test "file.write appends with flag" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "app.txt", .data = "hello" });

    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);
    const file_path = try std.Io.Dir.path.join(alloc, &.{ dir_path, "app.txt" });
    defer alloc.free(file_path);

    const source = try sourceForPath(
        \\ const f = file.open('{s}', {{mode = :append}})?
        \\ f:write(" world", :true)?
        \\ f:read()?
    , file_path);
    defer alloc.free(source);

    try testing.topString(source, "hello world");
}

test "os.readdir returns table of entries" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "a.txt", .data = "a" });
    try tmp.dir.writeFile(io, .{ .sub_path = "b.txt", .data = "b" });

    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);

    const source = try sourceForPath(
        \\ typeof(os.readdir('{s}')?) == :table
    , dir_path);
    defer alloc.free(source);
    try testing.topTrue(source);
}

test "os.readdir returns entries with name and kind" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "x.txt", .data = "hello" });
    try tmp.dir.writeFile(io, .{ .sub_path = "y.txt", .data = "world" });

    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);

    const source = try sourceForPath(
        \\ const entries = os.readdir('{s}')?
        \\ const e1 = entries[1]
        \\ e1.name != :nil and e1.kind != :nil
    , dir_path);
    defer alloc.free(source);
    try testing.topTrue(source);
}

test "os.readdir works with current directory" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "c.txt", .data = "data" });

    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);

    const source = try sourceForPath(
        \\ const entries = os.readdir('{s}')?
        \\ typeof(entries) == :table
    , dir_path);
    defer alloc.free(source);
    try testing.topTrue(source);
}

test "file.lines splits on line breaks" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "l.txt", .data = "one\r\ntwo\n\nfour\n" });

    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);
    const file_path = try std.Io.Dir.path.join(alloc, &.{ dir_path, "l.txt" });
    defer alloc.free(file_path);

    const source = try sourceForPath(
        \\ const ls = file.open('{s}')?:lines()?
        \\ ls:len() == 4 and ls[0] == "one" and ls[2] == "" and ls[3] == "four"
    , file_path);
    defer alloc.free(source);

    try testing.topTrue(source);
}

test "file.open w creates missing file" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);
    const file_path = try std.Io.Dir.path.join(alloc, &.{ dir_path, "new.txt" });
    defer alloc.free(file_path);

    const source = try sourceForPath(
        \\ const f = file.open('{s}', {{mode = :write}})?
        \\ f:write("created")?
        \\ f:read()?
    , file_path);
    defer alloc.free(source);

    try testing.topString(source, "created");
}

test "file.open w truncates existing file" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "t.txt", .data = "old content here" });

    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);
    const file_path = try std.Io.Dir.path.join(alloc, &.{ dir_path, "t.txt" });
    defer alloc.free(file_path);

    const source = try alloc.print(
        \\ file.open('{s}', {{mode = :write}})?:close()
        \\ file.open('{s}')?:read()?
    , .{ file_path, file_path });
    defer alloc.free(source);

    try testing.topString(source, "");
}

test "file.open a creates missing file and keeps existing content" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "k.txt", .data = "keep" });

    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);
    const kept = try std.Io.Dir.path.join(alloc, &.{ dir_path, "k.txt" });
    defer alloc.free(kept);
    const made = try std.Io.Dir.path.join(alloc, &.{ dir_path, "made.txt" });
    defer alloc.free(made);

    const source = try alloc.print(
        \\ file.open('{s}', {{mode = :append}})?:close()
        \\ file.open('{s}', {{mode = :append}})?:close()
        \\ file.open('{s}')?:read()?
    , .{ made, kept, kept });
    defer alloc.free(source);

    try testing.topString(source, "keep");
}

test "closed handle fails every call and close twice is ok" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "c.txt", .data = "x" });

    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);
    const file_path = try std.Io.Dir.path.join(alloc, &.{ dir_path, "c.txt" });
    defer alloc.free(file_path);

    const source = try sourceForPath(
        \\ const f = file.open('{s}')?
        \\ f:close()?
        \\ f:close()?
        \\ match f:read() | {{:err, e}} => e | _ => :ok
    , file_path);
    defer alloc.free(source);

    try testing.topAtom(source, "Closed");
}

test "read handle can't write" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "r.txt", .data = "x" });

    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);
    const file_path = try std.Io.Dir.path.join(alloc, &.{ dir_path, "r.txt" });
    defer alloc.free(file_path);

    const source = try sourceForPath(
        \\ match file.open('{s}')?:write("y") | {{:err, e}} => e | _ => :ok
    , file_path);
    defer alloc.free(source);

    try testing.topAtom(source, "NotWritable");
}

test "file.open missing file in r mode is FileNotFound" {
    const source = try sourceForPath(
        \\ match file.open('{s}/nope.txt') | {{:err, e}} => e | _ => :ok
    , "/tmp/revo-fs-test-missing-12345");
    defer alloc.free(source);

    try testing.topAtom(source, "FileNotFound");
}

test "file.open unknown mode is a type error" {
    try testing.expectRuntimeError(
        \\ const open = fn(opts) file.open('/tmp/revo-fs-test-missing-12345', opts)
        \\ open({mode = :x})
    , .TypeError);
}

test "file.open non-string path is a compile error" {
    try testing.expectSemanticFailure(
        \\ file.open(42)
    , 1, 12, "arg 1 (`path`) to `open` wants string, got number");
}

test "os.touch creates missing file and leaves existing content" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "e.txt", .data = "stay" });

    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);
    const kept = try std.Io.Dir.path.join(alloc, &.{ dir_path, "e.txt" });
    defer alloc.free(kept);
    const made = try std.Io.Dir.path.join(alloc, &.{ dir_path, "touched.txt" });
    defer alloc.free(made);

    const source = try alloc.print(
        \\ os.touch('{s}')
        \\ os.touch('{s}')
        \\ file.open('{s}')?:read()?
    , .{ made, kept, kept });
    defer alloc.free(source);

    try testing.topString(source, "stay");
}

test "os.mkdir parents flag creates nested parents" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);
    const nested = try std.Io.Dir.path.join(alloc, &.{ dir_path, "a", "b", "c" });
    defer alloc.free(nested);

    const source = try alloc.print(
        \\ os.mkdir('{s}', :true)
        \\ os.exists?('{s}')
    , .{ nested, nested });
    defer alloc.free(source);

    try testing.topTrue(source);
}

test "os.copy roundtrips contents" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "src.txt", .data = "copied!" });

    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);
    const src = try std.Io.Dir.path.join(alloc, &.{ dir_path, "src.txt" });
    defer alloc.free(src);
    const dst = try std.Io.Dir.path.join(alloc, &.{ dir_path, "dst.txt" });
    defer alloc.free(dst);

    const source = try alloc.print(
        \\ os.copy('{s}', '{s}')
        \\ file.open('{s}')?:read()?
    , .{ src, dst, dst });
    defer alloc.free(source);

    try testing.topString(source, "copied!");
}

test "os.remove recursive deletes tree" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);
    const tree = try std.Io.Dir.path.join(alloc, &.{ dir_path, "tree" });
    defer alloc.free(tree);
    const deep = try std.Io.Dir.path.join(alloc, &.{ dir_path, "tree", "sub", "deep.txt" });
    defer alloc.free(deep);

    const source = try alloc.print(
        \\ os.mkdir('{s}/sub', :true)
        \\ os.touch('{s}')
        \\ os.remove('{s}', :true)
        \\ os.exists?('{s}') == :false
    , .{ tree, deep, tree, tree });
    defer alloc.free(source);

    try testing.topTrue(source);
}

test "os.remove non-recursive on non-empty dir is DirNotEmpty" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "full");
    try tmp.dir.writeFile(io, .{ .sub_path = "full/f.txt", .data = "x" });

    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);

    const source = try sourceForPath(
        \\ match os.remove('{s}/full') | {{:err, e}} => e | _ => :ok
    , dir_path);
    defer alloc.free(source);

    try testing.topAtom(source, "DirNotEmpty");
}

test "os.remove explicit false is not recursive" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "full");
    try tmp.dir.writeFile(io, .{ .sub_path = "full/f.txt", .data = "x" });

    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);

    const source = try sourceForPath(
        \\ match os.remove('{s}/full', :false) | {{:err, e}} => e | _ => :ok
    , dir_path);
    defer alloc.free(source);

    try testing.topAtom(source, "DirNotEmpty");
}

test "fs expands tilde to home" {
    const source =
        \\ os.exists?("~/")
    ;
    try testing.topTrue(source);
}

test "fs rejects tilde user paths" {
    try testing.expectRuntimeError(
        \\ os.exists?("~nosuchuser12345/x")
    , .Panic);
}

test "os.mkdir with fractional permissions is a type error" {
    try testing.expectRuntimeError(
        \\ os.mkdir("/tmp/revo-fs-test-missing-12345", :false, 1.5)
    , .TypeError);
}

test "os.stat reads size from path" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "s.txt", .data = "12345" });

    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);
    const file_path = try std.Io.Dir.path.join(alloc, &.{ dir_path, "s.txt" });
    defer alloc.free(file_path);

    const source = try sourceForPath(
        \\ os.stat('{s}')?.size
    , file_path);
    defer alloc.free(source);

    try testing.topNumber(source, 5);
}

test "os.stat follow flag sees through symlinks" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "real.txt", .data = "12345" });
    try tmp.dir.symLink(io, "real.txt", "link.txt", .{});

    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);
    const link_path = try std.Io.Dir.path.join(alloc, &.{ dir_path, "link.txt" });
    defer alloc.free(link_path);

    const source = try alloc.print(
        \\ string({{os.stat('{s}')?.kind, os.stat('{s}', :false)?.kind}})
    , .{ link_path, link_path });
    defer alloc.free(source);

    try testing.topString(source, "{ :file, :sym_link }");
}

test "file.stat follow flag reads metadata from handle" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "h.txt", .data = "12345" });

    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(dir_path);
    const file_path = try std.Io.Dir.path.join(alloc, &.{ dir_path, "h.txt" });
    defer alloc.free(file_path);

    const source = try alloc.print(
        \\ const f = file.open('{s}')?
        \\ string({{f:stat()?.size, f:stat(:false)?.size}})
    , .{file_path});
    defer alloc.free(source);

    try testing.topString(source, "{ 5, 5 }");
}

const std = @import("std");
const Dir = std.Io.Dir;
const File = std.Io.File;
const io = std.testing.io;
const alloc = std.testing.allocator;
const builtin = @import("builtin");

const revo = @import("../root.zig");
const Value = revo.Value;
const VM = revo.VM;
const testing = revo.lang.test_helpers;
const root = @import("root.zig");
const specs = @import("specs.zig");
const HostResult = root.host.HostResult;
