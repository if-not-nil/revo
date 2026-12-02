const Args = root.host.ArgTypes;

pub const Impl = struct {
    pub fn of(vm: *VM, obj: Args.any) !HostResult {
        const w = (try wrapIterable(vm, obj)) orelse
            return .errType(0, "iterable", typeof(obj, vm));
        if (w.isString() or w.isTable())
            return makeSeqIterator(vm, w);
        return .data(w);
    }

    pub fn collect(vm: *VM, obj: Args.any) !HostResult {
        const st_id = toState(vm, obj) catch
            return .errType(0, "iterable", typeof(obj, vm));
        const out_id = try vm.tables.create();
        var v: Value = undefined;
        var idx: Value = undefined;
        while (try pullStep(vm, st_id, &v, &idx))
            try (try vm.tables.get(out_id)).array.append(vm.runtime.alloc, v);
        return .data(Value.new.table(out_id));
    }

    pub fn index_of(vm: *VM, obj: Args.any, needle: Args.any) !HostResult {
        const st_id = toState(vm, obj) catch
            return .errType(0, "iterable", typeof(obj, vm));

        var v: Value = undefined;
        var idx: Value = undefined;
        while (try pullStep(vm, st_id, &v, &idx)) {
            if (vm.compare(v, needle) == .eq) return .data(idx);
        }

        return .coreAtom(.nil);
    }

    pub fn each(vm: *VM, obj: Args.any, f: Args.function) !HostResult {
        const st_id = toState(vm, obj) catch
            return .errType(0, "iterable", typeof(obj, vm));
        var v: Value = undefined;
        var idx: Value = undefined;
        while (try pullStep(vm, st_id, &v, &idx))
            _ = try callPred(vm, Value.new.function(@backingInt(f)), v, idx);
        return HostResult.coreAtom(.ok);
    }

    pub fn find(vm: *VM, obj: Args.any, f: Args.function) !HostResult {
        const st_id = toState(vm, obj) catch
            return .errType(0, "iterable", typeof(obj, vm));
        var v: Value = undefined;
        var idx: Value = undefined;
        while (try pullStep(vm, st_id, &v, &idx)) {
            if (isTruthy(try callPred(vm, Value.new.function(@backingInt(f)), v, idx))) return .data(v);
        }
        return .data(revo.Value.new.core(.nil));
    }

    pub fn @"all?"(vm: *VM, obj: Args.any, f: Args.function) !HostResult {
        const st_id = toState(vm, obj) catch
            return .errType(0, "iterable", typeof(obj, vm));
        var v: Value = undefined;
        var idx: Value = undefined;
        while (try pullStep(vm, st_id, &v, &idx)) {
            if (!isTruthy(try callPred(vm, Value.new.function(@backingInt(f)), v, idx))) return ._bool(false);
        }
        return ._bool(true);
    }

    pub fn @"any?"(vm: *VM, obj: Args.any, f: Args.function) !HostResult {
        const st_id = toState(vm, obj) catch
            return .errType(0, "iterable", typeof(obj, vm));
        var v: Value = undefined;
        var idx: Value = undefined;
        while (try pullStep(vm, st_id, &v, &idx)) {
            if (isTruthy(try callPred(vm, Value.new.function(@backingInt(f)), v, idx))) return ._bool(true);
        }
        return ._bool(false);
    }

    pub fn reduce(vm: *VM, obj: Args.any, f: Args.function, init: Args.any) !HostResult {
        const st_id = toState(vm, obj) catch
            return .errType(0, "iterable", typeof(obj, vm));
        var acc = init;
        var v: Value = undefined;
        var idx: Value = undefined;
        while (try pullStep(vm, st_id, &v, &idx))
            acc = try vm.callFunctionParts(Value.new.function(@backingInt(f)), null, &[_]Value{ acc, v }, null);
        return .data(acc);
    }

    pub fn sum(vm: *VM, obj: Args.any) !HostResult {
        const st_id = toState(vm, obj) catch
            return .errType(0, "iterable", typeof(obj, vm));
        var total: f64 = 0;
        var v: Value = undefined;
        var idx: Value = undefined;
        while (try pullStep(vm, st_id, &v, &idx)) {
            if (v.asNumOpt()) |n| total += n;
        }
        return .data(Value.new.num(total));
    }
};

pub const impls: []const specs.Impl = root.host.impls(Impl).val ++ &[_]specs.Impl{
    .{ .name = "map", .f = root.host.define(&.{ .any, .function }, transformFn(.map)) },
    .{ .name = "filter", .f = root.host.define(&.{ .any, .function }, transformFn(.filter)) },
    .{ .name = "take", .f = root.host.define(&.{ .any, .any }, boundedFn(.take)) },
    .{ .name = "drop", .f = root.host.define(&.{ .any, .any }, boundedFn(.drop)) },
    .{ .name = "zip", .f = root.host.defineVariadic(&.{.any}, zip_fn) },
    .{ .name = "chunk", .f = root.host.define(&.{ .any, .any }, boundedFn(.chunk)) },
    .{ .name = "flat_map", .f = root.host.define(&.{ .any, .function }, transformFn(.flat_map)) },
    .{ .name = "count", .f = root.host.defineVariadic(&.{.any}, count_fn) },
    .{ .name = "join", .f = root.host.defineVariadic(&.{.any}, join_fn) },
    .{ .name = "flatten", .f = root.host.define(&.{.any}, plainFn(.flat_map)) },
    .{ .name = "unique", .f = root.host.define(&.{.any}, uniqueFn) },
    .{ .name = "chain", .f = root.host.defineVariadic(&.{.any}, chain_fn) },
    .{ .name = "min", .f = root.host.defineVariadic(&.{.any}, extremeFn(.lt)) },
    .{ .name = "max", .f = root.host.defineVariadic(&.{.any}, extremeFn(.gt)) },
};

fn join_fn(args: []const Value, vm: *VM) !HostResult {
    if (args.len > 2) return .errArity(args.len, 2);
    const sep: []const u8 = if (args.len == 2)
        vm.stringValue(args[1].asString() orelse return .errType(1, "string", typeof(args[1], vm)))
    else
        "";
    const st_id = toState(vm, args[0]) catch
        return .errType(0, "iterable", typeof(args[0], vm));
    var buf = std.Io.Writer.Allocating.init(vm.runtime.alloc);
    defer buf.deinit();
    var first = true;
    var v: Value = undefined;
    var idx: Value = undefined;
    while (try pullStep(vm, st_id, &v, &idx)) {
        if (!first) try buf.writer.writeAll(sep);
        first = false;
        try v.write(&buf.writer, vm, .plain, vm.runtime.supports_color);
    }
    return .data(try vm.adoptValueString(try buf.toOwnedSlice()));
}

/// an iterator of `kind` over one iterable, with no other state
fn plainFn(comptime kind: Kind) root.host.HostFn {
    return struct {
        fn f(args: []const Value, vm: *VM) anyerror!HostResult {
            const up = (try wrapIterable(vm, args[0])) orelse
                return .errType(0, "iterable", typeof(args[0], vm));
            const it_id = try makeIterator(vm, kind);
            try putState(vm, it_id, .up, up);
            return .data(Value.new.table(it_id));
        }
    }.f;
}

fn uniqueFn(args: []const Value, vm: *VM) !HostResult {
    const up = (try wrapIterable(vm, args[0])) orelse
        return .errType(0, "iterable", typeof(args[0], vm));
    const it_id = try makeIterator(vm, .unique);
    try putState(vm, it_id, .up, up);
    try putState(vm, it_id, .cur, try vm.tableOfSlice(&.{}));
    return .data(Value.new.table(it_id));
}

/// `cur` holds what's been yielded so far
fn uniqueNext(st_id: mem.TableID, vm: *VM) !HostResult {
    while (true) {
        var v: Value = undefined;
        var idx: Value = undefined;
        if (!try pullStep(vm, st_id, &v, &idx)) return .data(revo.Value.new.core(.done));
        const seen_id = (try vm.tables.get(st_id)).getRawAtom(revo.CoreAtoms.cur.atomId(), vm).?.asTable().?;
        const seen = try vm.tables.get(seen_id);
        for (seen.array.items) |s| {
            if (vm.compare(s, v) == .eq) break;
        } else {
            try seen.array.append(vm.runtime.alloc, v);
            return .data(v);
        }
    }
}

/// todo: don't
const Kind = enum(usize) {
    seq,
    map,
    filter,
    take,
    drop,
    pairs,
    ipairs,
    chunk,
    zip,
    flat_map,
    range,
    unique,
    chain,
};

/// `a..b` and `a..s..b` compile to this
pub fn range_fn(args: []const Value, vm: *VM) !HostResult {
    const start = args[0].asNumOpt() orelse return .errType(0, "number", typeof(args[0], vm));
    const end = args[1].asNumOpt() orelse return .errType(1, "number", typeof(args[1], vm));
    const step = args[2].asNumOpt() orelse return .errType(2, "number", typeof(args[2], vm));
    if (step == 0) return .errType(2, "non-zero step", "0");

    const it_id = try makeIterator(vm, .range);
    try putState(vm, it_id, .a, Value.new.num(start));
    try putState(vm, it_id, .b, Value.new.num(end));
    try putState(vm, it_id, .step, Value.new.num(step));
    return .data(Value.new.table(it_id));
}

fn transformFn(comptime kind: Kind) root.host.HostFn {
    return struct {
        fn f(args: []const Value, vm: *VM) anyerror!HostResult {
            const up = (try wrapIterable(vm, args[0])) orelse
                return .errType(0, "iterable", typeof(args[0], vm));
            const it_id = try makeIterator(vm, kind);
            try putState(vm, it_id, .up, up);
            try putState(vm, it_id, .func, args[1]);
            return .data(Value.new.table(it_id));
        }
    }.f;
}

fn boundedFn(comptime kind: Kind) root.host.HostFn {
    return struct {
        fn f(args: []const Value, vm: *VM) anyerror!HostResult {
            const up = (try wrapIterable(vm, args[0])) orelse
                return .errType(0, "iterable", typeof(args[0], vm));
            const n = args[1].asNumOpt() orelse return .errType(1, "number", typeof(args[1], vm));
            const it_id = try makeIterator(vm, kind);
            try putState(vm, it_id, .up, up);
            try putState(vm, it_id, .n, Value.new.num(n));
            return .data(Value.new.table(it_id));
        }
    }.f;
}

pub fn zip_fn(args: []const Value, vm: *VM) !HostResult {
    if (args.len < 2) return .errArity(args.len, 2);
    var ups = try std.ArrayList(Value).initCapacity(vm.runtime.alloc, args.len);
    defer ups.deinit(vm.runtime.alloc);
    for (args) |a| {
        const w = (try toCallable(vm, a)) orelse
            return .errType(0, "iterable", typeof(a, vm));
        try ups.append(vm.runtime.alloc, w);
    }
    const up_table = try vm.tableOfSlice(ups.items);
    const it_id = try makeIterator(vm, .zip);
    try putState(vm, it_id, .up, up_table);
    return .data(Value.new.table(it_id));
}

fn chain_fn(args: []const Value, vm: *VM) !HostResult {
    if (args.len < 1) return .errArity(args.len, 1);
    var ups = try std.ArrayList(Value).initCapacity(vm.runtime.alloc, args.len);
    defer ups.deinit(vm.runtime.alloc);

    for (args) |a| {
        const w = (try toCallable(vm, a)) orelse
            return .errType(0, "iterable", typeof(a, vm));
        try ups.append(vm.runtime.alloc, w);
    }

    const up_table = try vm.tableOfSlice(ups.items);
    const it_id = try makeIterator(vm, .chain);

    try putState(vm, it_id, .up, up_table);
    return .data(Value.new.table(it_id));
}

/// the first element that no later one beats
/// by `key(element)` when given
fn extremeFn(comptime want: std.math.Order) root.host.HostFn {
    return struct {
        fn f(args: []const Value, vm: *VM) anyerror!HostResult {
            if (args.len > 2) return .errArity(args.len, 2);
            if (args.len == 2 and !args[1].isFunction()) return .errType(1, "function", typeof(args[1], vm));
            const st_id = toState(vm, args[0]) catch
                return .errType(0, "iterable", typeof(args[0], vm));

            var best: Value = undefined;
            var best_key: Value = undefined;
            var have = false;
            var v: Value = undefined;
            var idx: Value = undefined;

            while (try pullStep(vm, st_id, &v, &idx)) {
                const k = if (args.len == 2) try vm.callFunctionParts(args[1], null, &[_]Value{v}, null) else v;
                if (!have or vm.compare(k, best_key) == want) {
                    best = v;
                    best_key = k;
                    have = true;
                }
            }
            if (!have) return .data(revo.Value.new.core(.nil));
            return .data(best);
        }
    }.f;
}

pub fn count_fn(args: []const Value, vm: *VM) !HostResult {
    if (args.len < 1 or args.len > 2) return .errArity(args.len, 1);
    const st_id = toState(vm, args[0]) catch
        return .errType(0, "iterable", typeof(args[0], vm));
    var n: f64 = 0;
    var v: Value = undefined;
    var idx: Value = undefined;
    while (try pullStep(vm, st_id, &v, &idx)) {
        if (args.len == 2 and !isTruthy(try callPred(vm, args[1], v, idx))) continue;
        n += 1;
    }
    return .data(Value.new.num(n));
}

fn iteratorNext(args: []const Value, vm: *VM) !HostResult {
    const table_id = args[0].asTable() orelse
        return .data(revo.Value.new.core(.done));
    const kind_val = (try vm.tables.get(table_id)).getRawAtom(revo.CoreAtoms.kind.atomId(), vm) orelse
        return .data(revo.Value.new.core(.done));
    const kind_num = kind_val.asNumOpt() orelse return .data(revo.Value.new.core(.done));
    const kind: Kind = @fromBackingInt(@intCast(@as(usize, @intFromFloat(kind_num))));
    return switch (kind) {
        .seq => seqNext(table_id, vm),
        .map => mapNext(table_id, vm),
        .filter => filterNext(table_id, vm),
        .take => takeNext(table_id, vm),
        .drop => dropNext(table_id, vm),
        .pairs => pairsNext(table_id, vm),
        .ipairs => ipairsNext(table_id, vm),
        .chunk => chunkNext(table_id, vm),
        .zip => zipNext(table_id, vm),
        .flat_map => flatMapNext(table_id, vm),
        .range => rangeNext(table_id, vm),
        .unique => uniqueNext(table_id, vm),
        .chain => chainNext(table_id, vm),
    };
}

fn seqNext(st_id: mem.TableID, vm: *VM) !HostResult {
    var v: Value = undefined;
    var idx: Value = undefined;
    if (!try pullStep(vm, st_id, &v, &idx)) return .data(revo.Value.new.core(.done));
    return .data(v);
}

fn mapNext(st_id: mem.TableID, vm: *VM) !HostResult {
    var v: Value = undefined;
    var idx: Value = undefined;
    if (!try pullStep(vm, st_id, &v, &idx)) return .data(revo.Value.new.core(.done));
    const f = (try vm.tables.get(st_id)).getRawAtom(revo.CoreAtoms.func.atomId(), vm) orelse
        return .data(revo.Value.new.core(.done));
    return .data(try callPred(vm, f, v, idx));
}

fn filterNext(st_id: mem.TableID, vm: *VM) !HostResult {
    const f = (try vm.tables.get(st_id)).getRawAtom(revo.CoreAtoms.func.atomId(), vm) orelse
        return .data(revo.Value.new.core(.done));
    while (true) {
        var v: Value = undefined;
        var idx: Value = undefined;
        if (!try pullStep(vm, st_id, &v, &idx)) return .data(revo.Value.new.core(.done));
        if (isTruthy(try callPred(vm, f, v, idx))) return .data(v);
    }
}

fn takeNext(st_id: mem.TableID, vm: *VM) !HostResult {
    var st = try vm.tables.get(st_id);
    const n = (st.getRawAtom(revo.CoreAtoms.n.atomId(), vm) orelse Value.new.num(0)).asNumOpt().?;
    const taken = (st.getRawAtom(revo.CoreAtoms.count.atomId(), vm) orelse Value.new.num(0)).asNumOpt().?;
    if (taken >= n) return .data(revo.Value.new.core(.done));
    var v: Value = undefined;
    var idx: Value = undefined;
    if (!try pullStep(vm, st_id, &v, &idx)) return .data(revo.Value.new.core(.done));
    st = try vm.tables.get(st_id);
    try st.putRawAtom(revo.CoreAtoms.count.atomId(), Value.new.num(taken + 1), vm);
    return .data(v);
}

fn dropNext(st_id: mem.TableID, vm: *VM) !HostResult {
    while (true) {
        var v: Value = undefined;
        var idx: Value = undefined;
        if (!try pullStep(vm, st_id, &v, &idx)) return .data(revo.Value.new.core(.done));
        var st = try vm.tables.get(st_id);
        const n = (st.getRawAtom(revo.CoreAtoms.n.atomId(), vm) orelse Value.new.num(0)).asNumOpt().?;
        const dropped = (st.getRawAtom(revo.CoreAtoms.count.atomId(), vm) orelse Value.new.num(0)).asNumOpt().?;
        if (dropped >= n) return .data(v);
        try st.putRawAtom(revo.CoreAtoms.count.atomId(), Value.new.num(dropped + 1), vm);
    }
}

/// a lazy `{key, value}` iterator over a table, array part first
pub fn tablePairs(vm: *VM, t: Value, kind: enum { pairs, ipairs }) !Value {
    const it_id = try makeIterator(vm, switch (kind) {
        .pairs => .pairs,
        .ipairs => .ipairs,
    });
    try putState(vm, it_id, .up, t);
    return Value.new.table(it_id);
}

fn ipairsNext(st_id: mem.TableID, vm: *VM) !HostResult {
    const st = try vm.tables.get(st_id);
    const up = st.getRawAtom(revo.CoreAtoms.up.atomId(), vm) orelse
        return .data(revo.Value.new.core(.done));
    const pos_val = st.getRawAtom(revo.CoreAtoms.pos.atomId(), vm) orelse Value.new.num(0);
    const pos = root.host.numToInt(usize, pos_val.asNumOpt().?) orelse
        return .data(revo.Value.new.core(.done));
    const t = vm.tables.get(up.asTable().?) catch return .data(revo.Value.new.core(.done));
    if (pos >= t.array.items.len) return .data(revo.Value.new.core(.done));
    const item = t.array.items[pos];
    try (try vm.tables.get(st_id)).putRawAtom(revo.CoreAtoms.pos.atomId(), Value.new.num(@as(f64, @floatFromInt(pos + 1))), vm);
    return .data(try vm.tableOfSlice(&[_]Value{ Value.new.num(@as(f64, @floatFromInt(pos))), item }));
}

fn pairsNext(st_id: mem.TableID, vm: *VM) !HostResult {
    var v: Value = undefined;
    var idx: Value = undefined;
    if (!try pullStep(vm, st_id, &v, &idx)) return .data(revo.Value.new.core(.done));
    return .data(try vm.tableOfSlice(&[_]Value{ idx, v }));
}

fn chunkNext(st_id: mem.TableID, vm: *VM) !HostResult {
    const n_val = (try vm.tables.get(st_id)).getRawAtom(revo.CoreAtoms.n.atomId(), vm) orelse
        return .data(revo.Value.new.core(.done));
    const n = root.host.numToInt(usize, n_val.asNumOpt().?) orelse
        return .data(revo.Value.new.core(.done));
    const out_id = try vm.tables.create();
    var count: usize = 0;
    while (count < n) {
        var v: Value = undefined;
        var idx: Value = undefined;
        if (!try pullStep(vm, st_id, &v, &idx)) break;
        try (try vm.tables.get(out_id)).array.append(vm.runtime.alloc, v);
        count += 1;
    }
    if (count == 0) return .data(revo.Value.new.core(.done));
    return .data(Value.new.table(out_id));
}

fn zipNext(st_id: mem.TableID, vm: *VM) !HostResult {
    const ups_data = (try vm.tables.get(st_id)).getRawAtom(revo.CoreAtoms.up.atomId(), vm) orelse
        return .data(revo.Value.new.core(.done));
    const ups_id = ups_data.asTable() orelse return .data(revo.Value.new.core(.done));
    var vals = try std.ArrayList(Value).initCapacity(vm.runtime.alloc, 0);
    defer vals.deinit(vm.runtime.alloc);
    var i: usize = 0;
    while (true) : (i += 1) {
        const ups = vm.tables.get(ups_id) catch return .data(revo.Value.new.core(.done));
        if (i >= ups.array.items.len) break;
        const v = try vm.callFunctionParts(ups.array.items[i], null, &.{}, null);
        if (isDone(v)) return .data(revo.Value.new.core(.done));
        try vals.append(vm.runtime.alloc, v);
    }
    return .data(try vm.tableOfSlice(vals.items));
}

fn flatMapNext(st_id: mem.TableID, vm: *VM) !HostResult {
    while (true) {
        var st = try vm.tables.get(st_id);
        const cur = st.getRawAtom(revo.CoreAtoms.cur.atomId(), vm) orelse revo.Value.new.core(.nil);
        if (cur.asAtom()) |a| {
            if (a == revo.CoreAtoms.atomId(.nil)) {
                var v: Value = undefined;
                var idx: Value = undefined;
                if (!try pullStep(vm, st_id, &v, &idx)) return .data(revo.Value.new.core(.done));

                const sub = if ((try vm.tables.get(st_id)).getRawAtom(revo.CoreAtoms.func.atomId(), vm)) |f| blk: {
                    const mapped = try callPred(vm, f, v, idx);
                    break :blk (try toCallable(vm, mapped)) orelse
                        return .errType(1, "iterable", typeof(mapped, vm));
                } else if (v.isTable())
                    (try toCallable(vm, v)).?
                else
                    // flatten, a lone element is a one-element sequence
                    (try toCallable(vm, try vm.tableOfSlice(&.{v}))).?;

                st = try vm.tables.get(st_id);
                try st.putRawAtom(revo.CoreAtoms.cur.atomId(), sub, vm);
                continue;
            }
        }
        const val = try vm.callFunctionParts(cur, null, &.{}, null);
        if (isDone(val)) {
            st = try vm.tables.get(st_id);
            try st.putRawAtom(revo.CoreAtoms.cur.atomId(), revo.Value.new.core(.nil), vm);
            continue;
        }
        return .data(val);
    }
}

fn chainNext(st_id: mem.TableID, vm: *VM) !HostResult {
    while (true) {
        const st = try vm.tables.get(st_id);
        const ups = (st.getRawAtom(revo.CoreAtoms.up.atomId(), vm) orelse return .data(revo.Value.new.core(.done))).asTable().?;
        const pos: usize = @intFromFloat((st.getRawAtom(revo.CoreAtoms.pos.atomId(), vm) orelse Value.new.num(0)).asNumOpt().?);

        const items = (try vm.tables.get(ups)).array.items;
        if (pos >= items.len) return .data(revo.Value.new.core(.done));

        const val = try vm.callFunctionParts(items[pos], null, &.{}, null);
        if (!isDone(val)) return .data(val);

        const st2 = try vm.tables.get(st_id);
        try st2.putRawAtom(revo.CoreAtoms.pos.atomId(), Value.new.num(@as(f64, @floatFromInt(pos + 1))), vm);
    }
}

fn rangeNext(st_id: mem.TableID, vm: *VM) !HostResult {
    var st = try vm.tables.get(st_id);

    const a = (st.getRawAtom(revo.CoreAtoms.a.atomId(), vm) orelse Value.new.num(0)).asNumOpt().?;
    const b = (st.getRawAtom(revo.CoreAtoms.b.atomId(), vm) orelse Value.new.num(0)).asNumOpt().?;
    const step = (st.getRawAtom(revo.CoreAtoms.step.atomId(), vm) orelse Value.new.num(1)).asNumOpt().?;
    const cur = (st.getRawAtom(revo.CoreAtoms.pos.atomId(), vm) orelse Value.new.num(a)).asNumOpt().?;

    if ((step > 0 and cur >= b) or (step < 0 and cur <= b))
        return .data(revo.Value.new.core(.done));

    st = try vm.tables.get(st_id);
    try st.putRawAtom(revo.CoreAtoms.pos.atomId(), Value.new.num(cur + step), vm);

    return .data(Value.new.num(cur));
}

fn wrapIterable(vm: *VM, obj: Value) !?Value {
    if (obj.isFunction()) return obj;

    if (try vm.getMetamethodByAtom(obj, revo.CoreAtoms.__iter.atomId())) |mm|
        return try vm.callFunctionParts(mm, null, &[_]Value{obj}, null);

    if (obj.isTable() and try vm.resolveField(obj, Value.new.atom(revo.CoreAtoms.atomId(.__call)), null) != null)
        return obj;

    if (obj.isString() or obj.isTable()) return obj;

    return null;
}

fn toCallable(vm: *VM, obj: Value) !?Value {
    const w = (try wrapIterable(vm, obj)) orelse return null;
    if (w.isFunction()) return w;
    if (w.isTable() and try vm.resolveField(w, Value.new.atom(revo.CoreAtoms.atomId(.__call)), null) != null)
        return w;
    const it_id = try makeIterator(vm, .seq);
    try putState(vm, it_id, .up, w);
    return Value.new.table(it_id);
}

fn toState(vm: *VM, xs: Value) !mem.TableID {
    const w = (try wrapIterable(vm, xs)) orelse
        return error.NotIterable;
    return makeState(vm, w);
}

fn makeState(vm: *VM, obj: Value) !mem.TableID {
    const st_id = try vm.tables.create();
    const st = try vm.tables.get(st_id);
    try st.putRawAtom(revo.CoreAtoms.up.atomId(), obj, vm);
    try st.putRawAtom(revo.CoreAtoms.pos.atomId(), Value.new.num(0), vm);
    try st.putRawAtom(revo.CoreAtoms.phase.atomId(), Value.new.num(0), vm);
    try st.putRawAtom(revo.CoreAtoms.idx.atomId(), Value.new.num(0), vm);
    return st_id;
}

fn makeSeqIterator(vm: *VM, obj: Value) !HostResult {
    const it_id = try makeIterator(vm, .seq);
    try putState(vm, it_id, .up, obj);
    return .data(Value.new.table(it_id));
}

fn makeIterator(vm: *VM, kind: Kind) !mem.TableID {
    const it_id = try vm.tables.create();
    const it = try vm.tables.get(it_id);
    try it.putRawAtom(revo.CoreAtoms.kind.atomId(), Value.new.num(@as(f64, @floatFromInt(@backingInt(kind)))), vm);
    const next_id = try vm.installHost("iter_next", .{
        .arity = 1,
        .param_types = &.{.any},
        .func = iteratorNext,
    });
    try it.putRawAtom(revo.CoreAtoms.__call.atomId(), Value.new.function(next_id), vm);
    if (vm.builtin_globals.get(try vm.internAtom("iter"))) |iter_val| {
        if (iter_val.asTable()) |iter_tid| {
            try vm.setTableMetatable(it_id, iter_tid);
        }
    }
    return it_id;
}

fn putState(vm: *VM, it_id: mem.TableID, comptime k: revo.CoreAtoms, val: Value) !void {
    try (try vm.tables.get(it_id)).putRawAtom(k.atomId(), val, vm);
}

fn pullStep(vm: *VM, st_id: mem.TableID, out: *Value, out_idx: *Value) !bool {
    var st = try vm.tables.get(st_id);
    const up = st.getRawAtom(revo.CoreAtoms.up.atomId(), vm) orelse return false;

    const callable = up.isFunction() or
        (up.isTable() and try vm.resolveField(up, Value.new.atom(revo.CoreAtoms.atomId(.__call)), null) != null);
    if (callable) {
        const v = try vm.callFunctionParts(up, null, &.{}, null);
        if (isDone(v)) return false;
        st = try vm.tables.get(st_id);
        const idx_val = st.getRawAtom(revo.CoreAtoms.idx.atomId(), vm) orelse Value.new.num(0);
        out.* = v;
        out_idx.* = idx_val;
        try st.putRawAtom(revo.CoreAtoms.idx.atomId(), Value.new.num(idx_val.asNumOpt().? + 1), vm);
        return true;
    }

    const phase_val = st.getRawAtom(revo.CoreAtoms.phase.atomId(), vm) orelse Value.new.num(0);
    var phase = phase_val.asNumOpt().?;
    const pos_val = st.getRawAtom(revo.CoreAtoms.pos.atomId(), vm) orelse Value.new.num(0);
    var pos = root.host.numToInt(usize, pos_val.asNumOpt().?) orelse return false;

    if (phase == 0) {
        const yielded = switch (up.tag()) {
            .string => blk: {
                const str = vm.stringValue(up.asString().?);
                if (pos >= str.len) break :blk false;
                out.* = try vm.ownValueString(str[pos .. pos + 1]);
                break :blk true;
            },
            .table => blk: {
                const table_id = up.asTable().?;
                const t = try vm.tables.get(table_id);
                if (pos < t.array.items.len) {
                    out.* = t.array.items[pos];
                    break :blk true;
                }
                break :blk false;
            },
            else => return false,
        };
        out_idx.* = Value.new.num(@as(f64, @floatFromInt(pos)));
        if (yielded) {
            st = try vm.tables.get(st_id);
            try st.putRawAtom(revo.CoreAtoms.pos.atomId(), Value.new.num(@as(f64, @floatFromInt(pos + 1))), vm);
            return true;
        }
        if (up.tag() != .table) return false;

        const table_id = up.asTable().?;
        var entries = try std.ArrayList(Value).initCapacity(vm.runtime.alloc, 0);
        defer entries.deinit(vm.runtime.alloc);
        {
            const t = try vm.tables.get(table_id);
            var hash_it = t.hash.orderedIterator();
            while (hash_it.next()) |entry| {
                try entries.append(vm.runtime.alloc, try vm.tableOfSlice(&[_]Value{ entry.key, entry.value }));
            }
        }
        const entries_table = try vm.tableOfSlice(entries.items);
        st = try vm.tables.get(st_id);
        try st.putRawAtom(revo.CoreAtoms.entries.atomId(), entries_table, vm);
        try st.putRawAtom(revo.CoreAtoms.phase.atomId(), Value.new.num(1), vm);
        try st.putRawAtom(revo.CoreAtoms.pos.atomId(), Value.new.num(0), vm);
        phase = 1;
        pos = 0;
    }

    if (phase == 1) {
        const entries_data = st.getRawAtom(revo.CoreAtoms.entries.atomId(), vm) orelse return false;
        const entries_id = entries_data.asTable() orelse return false;
        const entries = vm.tables.get(entries_id) catch return false;
        if (pos >= entries.array.items.len) return false;
        const pair_data = entries.array.items[pos];
        const pair = vm.tables.get(pair_data.asTable().?) catch return false;
        out.* = pair.array.items[1];
        out_idx.* = pair.array.items[0];
        st = try vm.tables.get(st_id);
        try st.putRawAtom(revo.CoreAtoms.pos.atomId(), Value.new.num(@as(f64, @floatFromInt(pos + 1))), vm);
        return true;
    }
    return false;
}

fn callPred(vm: *VM, f: Value, v: Value, idx: Value) !Value {
    return if (passesIndex(vm, f))
        try vm.callFunctionParts(f, null, &[_]Value{ v, idx }, null)
    else
        try vm.callFunctionParts(f, null, &[_]Value{v}, null);
}

fn passesIndex(vm: *VM, f: Value) bool {
    const fn_id = f.asFunction() orelse return false;
    const func = vm.callable.get(fn_id) catch return false;
    return func.arity() >= 2;
}

inline fn isDone(data: Value) bool {
    if (data.asAtom()) |a| return a == revo.CoreAtoms.atomId(.done);
    return false;
}

inline fn isTruthy(data: Value) bool {
    return !revo.isFalse(data);
}

test "iter functions" {
    try testing.topString(
        \\ iter.join(iter.map("abc", fn(c) "x"))
    , "xxx");

    try testing.topString(
        \\ iter.join(iter.map("", fn(c) "x"))
    , "");

    try testing.topNumber(
        \\ iter.sum(iter.collect(iter.map({a = 1, b = 2}, fn(v) v + 10)))
    , 23);

    try testing.topNumber(
        \\ const out = {}
        \\ iter.each({a = 1, b = 2}, fn(v, k) out[k] = v + 10)
        \\ out.a
    , 11);

    try testing.topNumber(
        \\ iter.reduce({1, 2, 3, 4}, fn(acc, x) acc + x, 0)
    , 10);

    try testing.topNumber(
        \\ iter.reduce(iter.map({1, 2, 3}, fn(x) x * 2), fn(acc, x) acc + x, 0)
    , 12);

    try testing.topNumber(
        \\ iter.reduce("abc", fn(acc, c) acc + 1, 0)
    , 3);

    try testing.topNumber(
        \\ iter.reduce("", fn(acc, c) acc + 1, 42)
    , 42);

    try testing.topAtom(
        \\ iter.each({1, 2, 3}, fn(x) x)
    , "ok");

    try testing.topAtom(
        \\ iter.each("", fn(c) c)
    , "ok");

    try testing.topNumber(
        \\ const it = iter.filter({1, 2, 3, 4, 5}, fn(x) x > 3)
        \\ it() + it()
    , 9);

    try testing.topNumber(
        \\ iter.find({1, 2, 3, 4}, fn(x) x > 2)
    , 3);

    try testing.topNil(
        \\ iter.find({1, 2}, fn(x) x > 10)
    );

    try testing.topTrue(
        \\ iter.all?({1, 2, 3}, fn(x) x > 0)
    );

    try testing.topFalse(
        \\ iter.all?({1, 2, 0}, fn(x) x > 0)
    );

    try testing.topFalse(
        \\ iter.any?({1, 2}, fn(x) x > 10)
    );

    try testing.topTrue(
        \\ iter.any?({0, 0, 3}, fn(x) x > 2)
    );

    try testing.topTrue(
        \\ iter.all?("", fn(x) 0)
    );

    try testing.topFalse(
        \\ iter.any?("", fn(x) 0)
    );
}

test "iter lazy transforms" {
    try testing.topNumber(
        \\ iter.sum(iter.collect(iter.take({1, 2, 3, 4}, 2)))
    , 3);

    try testing.topNumber(
        \\ iter.sum(iter.collect(iter.drop({1, 2, 3, 4}, 2)))
    , 7);

    try testing.topNumber(
        \\ iter.collect(iter.take({1, 2, 3}, 0)):len()
    , 0);

    try testing.topNumber(
        \\ iter.sum(iter.collect(iter.take({1, 2}, 5)))
    , 3);

    try testing.topNumber(
        \\ iter.collect(iter.drop({1, 2}, 5)):len()
    , 0);

    try testing.topNumber(
        \\ iter.sum(iter.collect(iter.flat_map({1, 2}, fn(x) {x, x * 10})))
    , 33);

    try testing.topNumber(
        \\ {1, 2, 3, 4}
        \\     |> iter.map(fn(x) x * 2)
        \\     |> iter.filter(fn(x) x > 4)
        \\     |> iter.collect()
        \\     |> iter.sum()
    , 14);

    try testing.topString(
        \\ iter.join(iter.filter("hello", fn(c) c != "l"))
    , "heo");
}

test "iter range" {
    try testing.topNumber(
        \\ iter.sum(iter.collect((0..5)))
    , 10);

    try testing.topNumber(
        \\ iter.sum(iter.collect((1..5)))
    , 10);

    try testing.topNumber(
        \\ iter.sum(iter.collect((0..2..10)))
    , 20);

    try testing.topNumber(
        \\ iter.sum(iter.collect((5..-1..0)))
    , 15);

    try testing.topNumber(
        \\ let total = 0
        \\ for x in 0..4 do total = total + x end
        \\ total
    , 6);
}

test "iter reduce count sum" {
    try testing.topNumber(
        \\ iter.reduce({1, 2, 3, 4}, fn(a, x) a + x, 0)
    , 10);

    try testing.topNumber(
        \\ iter.reduce({}, fn(a, x) a + x, 0)
    , 0);

    try testing.topNumber(
        \\ iter.count({1, 2, 3, 4})
    , 4);

    try testing.topNumber(
        \\ iter.count({1, 2, 3, 4}, fn(x) x > 2)
    , 2);

    try testing.topNumber(
        \\ iter.count((0..10), fn(x) x % 2 == 0)
    , 5);

    try testing.topNumber(
        \\ iter.sum({1, "x", 3})
    , 4);

    try testing.topNumber(
        \\ iter.sum({a = 1, b = "y", c = 3})
    , 4);
}

test "iter index callbacks and state hiding" {
    try testing.topNumber(
        \\ let last = -1
        \\ iter.each({10, 20}, fn(v, i) last = i)
        \\ last
    , 1);

    try testing.topNumber(
        \\ let total = 0
        \\ for x, i in {7, 8} do total = total + x + i end
        \\ total
    , 16);

    try testing.topNumber(
        \\ const it = iter.map({1, 2, 3}, fn(x) x)
        \\ it:len()
    , 4);

    try testing.topString(
        \\ const out = {}
        \\ iter.each({a = 1, b = 2}, fn(v, k) out:push(k))
        \\ out[0] ~ out[1]
    , ":a:b");

    try testing.topAtom(
        \\ let k = :none
        \\ iter.find({a = 1, b = 2}, fn(v, key) do k = key; :true end)
        \\ k
    , "a");
}

test "iter Host closures can allocate tables without corrupting pools" {
    try testing.topNumber(
        \\ const xs = {}
        \\ xs:push("abc")
        \\ xs:push("")
        \\ const wrap = fn(f) do
        \\     iter.reduce(f, fn(acc, c) do acc:push(c); acc end, {})
        \\ end
        \\ iter.collect(iter.map(xs, wrap))[0]:len()
    , 3);

    try testing.topAtom(
        \\ const xs = {}
        \\ xs:push("abc")
        \\ xs:push("")
        \\ const wrap = fn(f) do
        \\     iter.reduce(f, fn(acc, c) do acc:push(c); acc end, {})
        \\     :done
        \\ end
        \\ iter.each(xs, fn(f) do wrap(f) end)
    , "ok");

    try testing.topNumber(
        \\ iter.reduce({1, 2, 3}, fn(acc, n) do
        \\     const t = {}
        \\     t:push("x")
        \\     acc + 1
        \\ end, 0)
    , 3);
}

test "iter method chaining" {
    try testing.topNumber(
        \\ iter.of({1, 2, 3, 4, 5})
        \\   :map(fn(x) x * 2)
        \\   :filter(fn(x) x / 1.5 > 3)
        \\   :collect()
        \\   |> iter.sum()
    , 24);

    try testing.topNumber(
        \\ {1, 2, 3, 4, 5}
        \\   |> iter.map(fn(x) x * 2)
        \\   |> iter.filter(fn(x) x / 1.5 > 3)
        \\   |> iter.collect()
        \\   |> iter.sum()
    , 24);

    try testing.topNumber(
        \\ (0..5)
        \\   :map(fn(x) x + 1)
        \\   :collect()
        \\   |> iter.sum()
    , 15);
}

test "iter join, index_of, flatten and unique" {
    try testing.topTrue("{1, 2, 3}:join(\", \") == \"1, 2, 3\"");
    try testing.topTrue("{1, 2, 3}:join() == \"123\"");
    try testing.topTrue("iter.join({}, \",\") == \"\"");
    try testing.topNumber("{5, 7}:index_of(7)", 1);
    try testing.topAtom("{5, 7}:index_of(9)", "nil");
    try testing.topTrue("{1, {2, 3}, 4}:flatten():collect() == {1, 2, 3, 4}");
    try testing.topTrue("{\"ab\", {1}}:flatten():collect() == {\"ab\", 1}");
    try testing.topTrue("{1, 2, 1, 3, 2}:unique():collect() == {1, 2, 3}");
    try testing.topNumber("{1, 2, 1}:unique():count()", 2);
}

test "range literals as values" {
    try testing.topTrue("(0..5):collect() == {0, 1, 2, 3, 4}");
    try testing.topTrue("(0..2..10):collect() == {0, 2, 4, 6, 8}");
    try testing.topTrue("(5..-1..0):collect() == {5, 4, 3, 2, 1}");
    try testing.topTrue("(3..3):collect() == {}");
    try testing.topNumber("(0..5):map(fn(x) x * x):sum()", 30);
    try testing.topNumber("const r = 1..4; r:sum()", 6);
    try testing.topNumber("let t = 0; for x in 0..2..6 do t += x end; t", 6);
    try testing.topTrue("\"hello\"[1..3] == \"el\"");
    try testing.expectRuntimeError("(0..0..5):collect()", .TypeError);
}

const std = @import("std");

const revo = @import("../root.zig");
const Value = revo.Value;
const VM = revo.VM;
const root = @import("root.zig");
const specs = @import("specs.zig");
const mem = revo.memory;
const HostResult = root.host.HostResult;
const typeof = root.typeof;
const testing = revo.lang.test_helpers;
