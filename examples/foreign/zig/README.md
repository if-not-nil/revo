# embedding revo in zig

run:

```sh
zig build
./zig-out/bin/embed
```

## running a simple revo program

let's try to run this revo program:

```revo
global add = fn(x, y) x + y

add(40, 2)
```

first we need to create a runtime

```zig
var runtime = try revo.Runtime.init(allocator, io, args);
defer runtime.deinit();
```

we can use it to run revo programs directly

```zig
const res = try runtime.evalSource("main.rv", revo_code);
switch (res) {
    .ok => |val| std.debug.print("Program returned: {d}\n", .{try val.asNum()}),
    .err => return error.CompilationError,
}
```

## compiling to bytecode

it's possible to first compile the program to bytecode and then execute it many times

### example

```zig
const bytecode = runtime.compile("main.rv", revo_code);
switch (bytecode) {
    .ok => |compiled| {
        defer allocator.free(compiled.instructions);
        defer allocator.free(compiled.spans);

        const res = try runtime.run("main.rv", compiled);
        switch (res) {
            .ok => |val| std.debug.assert((try val.asNum()) == 42),
            .err => return error.CompilationError,
        }
    },
    .err => return error.CompilationError,
}
```

## calling revo function

to call a revo function we need to access the vm and get the function
but first we need to eval the program to register all functions

### example

```zig
_ = try runtime.evalSource("main.rv", revo_code);

const add_func = runtime.vm.?.getGlobal("add").?;
const ret = try runtime.callFunction(add_func, &.{ .numberRaw(1), .numberRaw(2) });

std.debug.print("{d}\n", .{try ret.asNum()});
```

full example can be found in embed.zig

# zig extensions in revo

run:

```sh
zig build && cp zig-out/lib/libzrevo.* ./zrevo.so
revo ./extension.rv
```

see docs:

```sh
$ revo doc .

top-level

  fn zadd(a: number, b: number) -> number
    add a + b

  fn zconcat(parts: table, sep: string) -> string
    get a string of parts separated by separator

  fn zecho(s: string) -> string
    echo s

  fn zsetglobal(name: string, value) -> number
    set global called name to value
```

## writing a native zig extension

native extensions export functions that match the `HostFn` signature:
`(args: []const Value, vm: *VM) anyerror!HostResult`

in it, are:

- actual error handling via `anyerror!HostResult`
  this means you can use `try` anywhere and return any
- arity & type checking by vm (you don't always have to do it manually;
  revo still checks arities at runtime from the binding tags)
- access to the actual full revo `*VM` (for string interning, table ops, etc.)

### example

```zig
const revo = @import("revo");
const HostBinding = revo.HostBinding;
const HostResult = revo.std_lib.HostResult;
const Value = revo.Value;
const VM = revo.VM;

fn add(args: []const Value, _: *VM) anyerror!HostResult {
    if (args.len < 2) return HostResult.errArity(args.len, 2);
    const a = args[0].asNum() orelse return HostResult.errType(0, "number", "other");
    const b = args[1].asNum() orelse return HostResult.errType(1, "number", "other");
    return HostResult.data(Value.new.num(a + b));
}

pub export const revo_native_bindings = [_]HostBinding{
    .{ .name = "add", .fn_ptr = @ptrCast(&add), .arity = 2, .variadic = false },
    std.mem.zeroes(HostBinding),
};
```

### returning values

**just values**

```zig
// success
return HostResult.data(Value.new.num(42));
return HostResult.data(Value.new.str(string_id));
return HostResult._bool(true);

// error with arity info
return HostResult.errArity(got, expected);

// error with type info
return HostResult.errType(arg_index, "expected_type", "got_type");

// generic error
return HostResult.other("something went wrong");
```

**error tables**

### accessing the vm

```zig
fn echo(args: []const Value, vm: *VM) anyerror!HostResult {
    const id = args[0].asString() orelse return HostResult.errType(0, "string", "other");
    const bytes = vm.stringValue(id);
    // intern a new string
    const new_id = revo.ffi.revo_intern(@ptrCast(vm), bytes.ptr, bytes.len);
    return HostResult.data(Value.new.str(new_id));
}
```

### exporting bindings

```zig
pub export const revo_native_bindings = [_]HostBinding{
    .{ .name = "func_name", .fn_ptr = @ptrCast(&func_name), .arity = N, .variadic = false },
    std.mem.zeroes(HostBinding),  // null terminator
};
```

the vm looks up `revo_native_bindings` from the `.so`/`.dylib` and registers each
entry as a host function. the `arity` field is used for runtime arity checking.

### build setup

the extension's `build.zig.zon` should depend on revo:

```zig
.dependencies = .{
    .revo = .{ .path = "../../.." },
},
```

and `build.zig` should create a dynamic library with the revo module:

```zig
const ext = b.addLibrary(.{
    .name = "zrevo",
    .root_module = b.createModule(.{
        .root_source_file = b.path("functions.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "revo", .module = revo_dep.module("revo") },
        },
    }),
    .linkage = .dynamic,
});
```
