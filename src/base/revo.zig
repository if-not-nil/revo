fn runSource(vm: *VM, name: []const u8, src: []const u8, module_scope: bool) !HostResult {
    const bytecode = switch (revo.lang.build(
        vm,
        .{ .name = name, .text = src },
        .{ .module_scope = module_scope },
    ) catch |err| return .other(@errorName(err))) {
        .ok => |ok| ok,
        .err => |build_err| {
            const rep = revo.lang.pipeline.errorReport(build_err);
            const table = try diagnostic.evalErrorTable(vm, rep, name, src, @tagName(build_err), null, &.{});
            vm.runtime.resetDiagArena();
            return HostResult.errValue(vm, table);
        },
    };
    defer vm.runtime.alloc.free(bytecode.instructions);
    defer vm.runtime.alloc.free(bytecode.spans);
    const result = revo.run.runBytecodeReport(vm, name, bytecode.instructions) catch |err| return .other(@errorName(err));
    return switch (result) {
        .ok => HostResult.Ok(vm, vm.currentFiber().result),
        .err => |failure| {
            var rep = failure.report;
            rep.parts = failure.parts[0..failure.part_len];
            return HostResult.errValue(vm, try diagnostic.evalErrorTable(
                vm,
                rep,
                name,
                src,
                "runtime",
                @tagName(failure.kind),
                failure.trace[0..failure.trace_len],
            ));
        },
    };
}

pub const Impl = struct {
    pub fn eval(vm: *VM, source: Args.string) !HostResult {
        const src = vm.stringValue(@backingInt(source));
        return runSource(vm, "<eval>", src, true);
    }

    pub fn compile(vm: *VM, source: Args.string) !HostResult {
        const src = vm.stringValue(@backingInt(source));
        const result = revo.lang.build(vm, .{ .text = src, .name = "<anon>" }, .{}) catch |err| return .other(@errorName(err));
        switch (result) {
            .ok => |bytecode| {
                defer vm.runtime.alloc.free(bytecode.instructions);
                defer vm.runtime.alloc.free(bytecode.spans);

                const bc = try revo.bytecode.serialize(vm, bytecode, vm.runtime.alloc, null);
                defer vm.runtime.alloc.free(bc);

                const sid = try vm.strings.own(bc);
                return HostResult.Ok(vm, Value.new.str(sid));
            },
            .err => |build_err| {
                const rep = revo.lang.pipeline.errorReport(build_err);
                const table = try diagnostic.evalErrorTable(vm, rep, "<anon>", src, @tagName(build_err), null, &.{});
                vm.runtime.resetDiagArena();
                return HostResult.errValue(vm, table);
            },
        }
    }

    pub fn check(vm: *VM, source: Args.string) !HostResult {
        const src = vm.stringValue(@backingInt(source));
        var warnings: ?diagnostic.Report = null;
        defer if (warnings) |*w| w.deinit();

        const result = revo.lang.pipeline.buildWithWarnings(vm, .{ .text = src, .name = "<check>" }, .{}, &warnings) catch |err| return .other(@errorName(err));
        switch (result) {
            .ok => |bytecode| {
                vm.runtime.alloc.free(bytecode.instructions);
                vm.runtime.alloc.free(bytecode.spans);

                const out = try vm.tables.create();
                if (warnings) |w| {
                    var rep = w;
                    if (rep.message.len == 0) rep.message = diagnostic.firstWarn(rep) orelse "warning";
                    const table = try diagnostic.evalErrorTable(vm, rep, "<check>", src, "semantic", null, &.{});
                    try (try vm.tables.get(out)).array.append(vm.runtime.alloc, table);
                }
                return HostResult.Ok(vm, Value.new.table(out));
            },
            .err => |build_err| {
                const rep = revo.lang.pipeline.errorReport(build_err);
                const table = try diagnostic.evalErrorTable(vm, rep, "<check>", src, @tagName(build_err), null, &.{});
                vm.runtime.resetDiagArena();
                return HostResult.errValue(vm, table);
            },
        }
    }

    pub fn format(vm: *VM, source: Args.string) !HostResult {
        const src = vm.stringValue(@backingInt(source));
        const out = revo.lang.fmt.format(vm.runtime.alloc, src) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return HostResult.Err(vm, @errorName(err)),
        };
        return HostResult.Ok(vm, try vm.adoptValueString(out));
    }

    pub fn disassemble(vm: *VM, source: Args.string) !HostResult {
        const src = vm.stringValue(@backingInt(source));
        const result = revo.lang.build(vm, .{ .text = src, .name = "<disassemble>" }, .{}) catch |err| return .other(@errorName(err));
        switch (result) {
            .ok => |bytecode| {
                defer vm.runtime.alloc.free(bytecode.instructions);
                defer vm.runtime.alloc.free(bytecode.spans);

                var out = std.Io.Writer.Allocating.init(vm.runtime.alloc);
                defer out.deinit();
                try revo.vm.disasm.writeDisassembly(&out.writer, vm, bytecode, src);
                return HostResult.Ok(vm, try vm.ownValueString(out.written()));
            },
            .err => |build_err| {
                const rep = revo.lang.pipeline.errorReport(build_err);
                const table = try diagnostic.evalErrorTable(vm, rep, "<disassemble>", src, @tagName(build_err), null, &.{});
                vm.runtime.resetDiagArena();
                return HostResult.errValue(vm, table);
            },
        }
    }

    pub fn doc(vm: *VM, source: Args.string) !HostResult {
        const src = vm.stringValue(@backingInt(source));
        const alloc = vm.runtime.alloc;

        const extracted = revo.lang.docgen.docsExtract(alloc, src) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return HostResult.Err(vm, @errorName(err)),
        };
        defer revo.lang.docgen.freeSpecs(alloc, extracted.specs);

        const refs = try alloc.alloc(*const revo.lang.docgen.FnSpec, extracted.specs.len);
        defer alloc.free(refs);
        for (extracted.specs, refs) |*spec, *ref| ref.* = spec;

        var out = std.Io.Writer.Allocating.init(alloc);
        defer out.deinit();
        try revo.lang.docgen.renderText(alloc, &out.writer, refs, extracted.module_doc, false);
        return HostResult.Ok(vm, try vm.ownValueString(out.written()));
    }

    pub fn deps(vm: *VM, path: Args.string) !HostResult {
        const name = vm.stringValue(@backingInt(path));
        const text = std.Io.Dir.cwd().readFileAlloc(vm.runtime.io, name, vm.runtime.alloc, .unlimited) catch |err|
            return HostResult.Err(vm, @errorName(err));
        defer vm.runtime.alloc.free(text);

        var graph = revo.lang.import_graph.Graph.init(vm.runtime.alloc);
        defer graph.deinit();
        try revo.lang.pipeline.importGraph(vm, .{ .name = name, .text = text }, &graph);

        const out = try vm.tables.create();
        for (graph.files.keys()) |dep| {
            const v = try vm.ownValueString(dep);
            try (try vm.tables.get(out)).array.append(vm.runtime.alloc, v);
        }
        return HostResult.Ok(vm, Value.new.table(out));
    }

    pub fn stack(vm: *VM) !HostResult {
        var trace: [revo.vm.RunFailure.max_trace_frames]diagnostic.TraceFrame = undefined;
        const n = vm.captureTrace(&trace);

        const out = try vm.tables.create();
        for (trace[0..n]) |frame| {
            const row = try vm.tables.create();
            try vm.putField(row, "file", if (frame.source_name) |name| try vm.ownValueString(name) else Value.new.nil());
            try vm.putField(row, "line", if (frame.span) |sp| Value.new.num(sp.line) else Value.new.nil());
            try vm.putField(row, "fn", try vm.ownValueString(frame.function_name));
            try (try vm.tables.get(out)).array.append(vm.runtime.alloc, Value.new.table(row));
        }
        return .data(Value.new.table(out));
    }

    pub fn gc(vm: *VM) !HostResult {
        vm.gc_pending = true;
        vm.maybeCollectGarbage();
        return .coreAtom(.ok);
    }

    fn tokenTable(vm: *VM, src: []const u8, tok: revo.lang.Token) !Value {
        const class: revo.lang.TokenClass = switch (tok.type) {
            .ident => if (revo.lang.identIsFunction(src, tok.end)) .function else .variable,
            else => tok.type.classify() orelse .variable,
        };
        const tid = try vm.tables.create();

        try vm.putField(tid, "type", try vm.ownValueString(@tagName(tok.type)));
        try vm.putField(tid, "class", try vm.ownValueString(@tagName(class)));
        try vm.putField(tid, "text", try vm.ownValueString(tok.text));
        try vm.putField(tid, "line", Value.new.num(tok.line));
        try vm.putField(tid, "column", Value.new.num(tok.column));
        try vm.putField(tid, "start", Value.new.num(tok.start));
        try vm.putField(tid, "end", Value.new.num(tok.end));
        return Value.new.table(tid);
    }

    pub fn lex(vm: *VM, source: Args.string) !HostResult {
        const src = vm.stringValue(@backingInt(source));
        var arena = std.heap.ArenaAllocator.init(vm.runtime.alloc);
        defer arena.deinit();

        // cst lexer reports errors inline
        const out = try revo.lang.Lexer.lexAll(arena.allocator(), src);
        defer revo.lang.Lexer.freeLexOutput(arena.allocator(), out);

        if (out.errors.len > 0) {
            const failure = out.errors[0];
            const rep: diagnostic.Report = .{
                .message = failure.message,
                .parts = &.{
                    .{ .@"error" = failure.message },
                    .{ .span = .{ .span = failure.span } },
                },
            };

            return HostResult.errValue(
                vm,
                try diagnostic.evalErrorTable(vm, rep, "<lex>", src, "lex", null, &.{}),
            );
        }
        const tid = try vm.tables.create();

        // comments have trivia but lex like tokens, in source order
        var ti: usize = 0;
        var si: usize = 0;

        while (ti < out.trivia.len or si < out.tokens.len) {
            const tok = if (si >= out.tokens.len or
                (ti < out.trivia.len and out.trivia[ti].start < out.tokens[si].start))
            blk: {
                defer ti += 1;
                break :blk out.trivia[ti];
            } else blk: {
                defer si += 1;
                break :blk out.tokens[si];
            };
            if (tok.type == .eof) continue;
            const tok_val = try tokenTable(vm, src, tok);

            // if you dont re-fetch per write, the table pointer becomew stale
            const ptr = try vm.tables.get(tid);
            try ptr.array.append(vm.runtime.alloc, tok_val);
        }
        return HostResult.Ok(vm, Value.new.table(tid));
    }
};

pub const impls: []const specs.Impl = root.host.impls(Impl).val ++ &[_]specs.Impl{
    .{ .name = "info", .f = root.host.define(&.{}, root.info_) },
    .{ .name = "debug", .f = root.host.define(&.{.table}, @import("metatable.zig").set_debug) },
    .{
        .name = "load",
        .f = if (freestanding) root.host.defineStubVariadic(&.{.string}) else root.host.defineVariadic(&.{.string}, load),
    },
    .{
        .name = "dload",
        .f = if (freestanding) root.host.defineStub(&.{.string}) else root.host.define(&.{.string}, dload),
    },
};

test "native eval works" {
    try testing.topNumber(
        \\ const {_, res} = revo.eval("21*2")
        \\ res
    , 42);
}

test "revo.compile compiles source" {
    try testing.topAtom(
        \\ revo.compile("1 + 1")[0]
    , "ok");
}

test "revo.lex" {
    try testing.topString(
        \\ match revo.lex("let x = 42") | {:ok, toks} => toks[0].type | {:err, _} => "unexpected-err"
    , "kw_let");
    try testing.topString(
        \\ match revo.lex("let x = 42") | {:ok, toks} => toks[0].class | {:err, _} => "unexpected-err"
    , "keyword");
    try testing.topString(
        \\ match revo.lex("let x = 42") | {:ok, toks} => toks[1].class | {:err, _} => "unexpected-err"
    , "variable");
    try testing.topString(
        \\ match revo.lex("let x = 42") | {:ok, toks} => toks[1].text | {:err, _} => "unexpected-err"
    , "x");
    try testing.topString(
        \\ match revo.lex("let x = 42") | {:ok, toks} => toks[3].type | {:err, _} => "unexpected-err"
    , "number");
    try testing.topNumber(
        \\ match revo.lex("let x = 42") | {:ok, toks} => toks[3].column | {:err, _} => -1
    , 9);
    try testing.topString(
        \\ match revo.lex("add(20, 22)") | {:ok, toks} => toks[0].class | {:err, _} => "unexpected-err"
    , "function");
    try testing.topString(
        \\ match revo.lex(":hi") | {:ok, toks} => toks[0].class | {:err, _} => "unexpected-err"
    , "enum_member");
    try testing.topString(
        \\ match revo.lex("'hi'") | {:ok, toks} => toks[0].text | {:err, _} => "unexpected-err"
    , "hi");
    try testing.topString(
        \\ match revo.lex("# hi") | {:ok, toks} => toks[0].class | {:err, _} => "unexpected-err"
    , "comment");
    try testing.topNumber(
        \\ match revo.lex("1") | {:ok, toks} => toks:len() | {:err, _} => -1
    , 1);

    try testing.topAtom(
        \\ match revo.lex("'abc") | {:ok, _} => :unexpected_ok | {:err, e} => e.phase
    , "lex");
    try testing.topNumber(
        \\ match revo.lex("'abc") | {:ok, _} => -1 | {:err, e} => e.line
    , 1);
}

test "eval diags" {
    try testing.topAtom(
        \\ match revo.eval("let x: number = 'hi'") | {:ok, _} => :unexpected_ok | {:err, e} => e.phase
    , "semantic");
    try testing.topString(
        \\ match revo.eval("let x: number = 'hi'") | {:ok, _} => "unexpected-ok" | {:err, e} => e.code
    , "type-mismatch");
    try testing.topNumber(
        \\ match revo.eval("let x: number = 'hi'") | {:ok, _} => -1 | {:err, e} => e.line
    , 1);
    try testing.topAtom(
        \\ match revo.eval("1 + * 2") | {:ok, _} => :unexpected_ok | {:err, e} => e.phase
    , "parse");
    try testing.topNumber(
        \\ match revo.eval("1 + * 2") | {:ok, _} => -1 | {:err, e} => e.line
    , 1);
    try testing.topNumber(
        \\ match revo.eval("1 + * 2") | {:ok, _} => -1 | {:err, e} => e.column
    , 7);
    try testing.topAtom(
        \\ match revo.eval("1 + * 2") | {:ok, _} => :unexpected_ok | {:err, e} => e.rendered:has?("1 + * 2")
    , "true");
    try testing.topNumber(
        \\ match revo.eval("let x = )") | {:ok, _} => :unexpected_ok | {:err, e} => e.line
    , 1);
    try testing.topAtom(
        \\ match revo.eval("let x = )") | {:ok, _} => :unexpected_ok | {:err, e} => e.phase
    , "parse");
    try testing.topAtom(
        \\ match revo.eval("nosuchname(1)") | {:ok, _} => :unexpected_ok | {:err, e} => e.phase
    , "semantic");
    try testing.topAtom(
        \\ match revo.eval("1/0") | {:ok, _} => :unexpected_ok | {:err, e} => e.phase
    , "runtime");
    try testing.topString(
        \\ match revo.eval("1/0") | {:ok, _} => "unexpected-ok" | {:err, e} => e.kind
    , "DivisionByZero");
    try testing.topString(
        \\ match revo.eval("1/0") | {:ok, _} => "unexpected-ok" | {:err, e} => e.message
    , "division by zero!");
    try testing.topAtom(
        \\ match revo.eval("1/0") | {:ok, _} => :unexpected_ok | {:err, e} => e.trace:len() > 0
    , "true");
    try testing.topAtom(
        \\ match revo.compile("let x = )") | {:ok, _} => :unexpected_ok | {:err, e} => e.phase
    , "parse");
}

pub fn load(args: []const Value, vm: *VM) !HostResult {
    const raw = vm.stringValue(args[0].asString() orelse return .errType(0, "string", typeof(args[0], vm)));
    const fresh = if (args.len > 1 and args[1].tag() == .table)
        if (vm.getField(args[1], "fresh")) |f| !revo.isFalse(f) else false
    else
        false;

    const path = revo.import_path.resolveFile(vm.runtime.io, vm.runtime.alloc, raw, ".", vm.collections.items, .dynamic) catch |err| {
        if (err == error.OutOfMemory) return err;
        return HostResult.errValue(vm, try diagnostic.evalErrorTable(vm, .{ .message = revo.import_path.message(err) }, raw, "", "io", null, &.{}));
    };
    defer vm.runtime.alloc.free(path);

    const fid = switch (try revo.run.startModule(vm, path, .{ .fresh = fresh, .report = .value })) {
        .loaded => |v| return HostResult.Ok(vm, v),
        .failed => |f| return HostResult.errValue(vm, f.eval_error.?),
        .loading => |fid| fid,
    };

    if (try root.importCycle(vm, fid)) |chain|
        return HostResult.errValue(vm, try diagnostic.evalErrorTable(vm, .{ .message = chain }, path, "", "runtime", "CyclicImport", &.{}));

    // a result table can't ride a join wake, so this one waits in place
    if (try revo.vm.dispatch.pumpUntilDone(vm, fid)) |failure| {
        var rep = failure.report;
        rep.parts = failure.parts[0..failure.part_len];
        return HostResult.errValue(vm, try diagnostic.evalErrorTable(
            vm,
            rep,
            path,
            "",
            "runtime",
            @tagName(failure.kind),
            failure.trace[0..failure.trace_len],
        ));
    }

    return switch (vm.modules.get(path).?) {
        .loaded => |v| HostResult.Ok(vm, v),
        .loading => HostResult.other("module did not finish loading"),
    };
}

pub fn dload(args: []const Value, vm: *VM) !HostResult {
    const raw = vm.stringValue(args[0].asString() orelse return .errType(0, "string", typeof(args[0], vm)));
    const relative = std.mem.startsWith(u8, raw, "./") or std.mem.startsWith(u8, raw, "../");
    const dir = if (vm.currentDebugSourceName()) |name| std.Io.Dir.path.dirname(name) orelse "." else ".";

    const path = if (relative)
        try std.Io.Dir.path.resolveAlloc(vm.runtime.alloc, &.{ dir, raw })
    else
        try vm.runtime.alloc.dupe(u8, raw);
    defer vm.runtime.alloc.free(path);

    // `revo.extension` libs go first, so you get full arity and type checks
    if (revo.ffi.loadHost(vm, path, "revo_native_bindings_ex")) |native_mods| {
        defer vm.runtime.alloc.free(native_mods);
        const t_id = try vm.tables.create();

        for (native_mods) |host_fn| {
            const fn_id = try vm.callable.create(.{ .host = host_fn });
            try vm.putField(t_id, host_fn.name, Value.new.function(fn_id));
        }
        return .data(Value.new.table(t_id));
    } else |err| {
        if (!std.mem.eql(u8, @errorName(err), "NoBindings")) return HostResult.errImportFailed(@errorName(err));
    }

    const mods = revo.ffi.loadC(vm, path) catch |err| {
        if (std.mem.eql(u8, @errorName(err), "NoBindings")) return HostResult.errImportFailed("dll has no revo_native_bindings_ex or revo_bindings export");
        return HostResult.errImportFailed(@errorName(err));
    };
    defer vm.runtime.alloc.free(mods);

    const t_id = try vm.tables.create();

    for (mods) |c_fn| {
        const fn_id = try vm.callable.create(.{ .c_function = c_fn });
        try vm.putField(t_id, c_fn.name, Value.new.function(fn_id));
    }

    return .data(Value.new.table(t_id));
}

test "revo.load returns the file's value, from the cwd" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "hi.rv", .data = "{x = 2}" });

    const dir_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", std.testing.allocator);
    defer std.testing.allocator.free(dir_path);
    const file_path = try std.Io.Dir.path.join(std.testing.allocator, &.{ dir_path, "hi.rv" });
    defer std.testing.allocator.free(file_path);

    const source = try std.testing.allocator.print(
        \\ const {{_, res}} = revo.load('{s}')
        \\ res.x
    , .{file_path});
    defer std.testing.allocator.free(source);

    try testing.topNumber(source, 2);
}

const std = @import("std");
const freestanding = @import("build_options").is_freestanding;

const revo = @import("../root.zig");
const testing = revo.lang.test_helpers;
const Value = revo.Value;
const VM = revo.VM;
const diagnostic = revo.lang.diagnostic;
const root = @import("root.zig");
const HostResult = root.host.HostResult;
const typeof = root.typeof;
const Args = root.host.ArgTypes;
const specs = @import("specs.zig");
