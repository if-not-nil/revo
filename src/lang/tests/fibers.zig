const revo = @import("revo");

const t = revo.lang.test_helpers;

test "fiber syntax spawn join yield" {
    try t.topNumber(
        \\ const add = fn(a, b) a + b
        \\ const h = spawn add(39, 3)
        \\ h:join()
    , 42);

    try t.topType(
        \\ do
        \\   yield
        \\ end
    , .atom);
}

test "channels coordinate spawned workers" {
    try t.topNumber(
        \\ const ch = chan(0)
        \\ const worker = fn(v) do
        \\   ch:send(v)
        \\   0
        \\ end
        \\ const a = spawn worker(20)
        \\ const b = spawn worker(22)
        \\ const x = ch:recv()
        \\ const y = ch:recv()
        \\ a:join()
        \\ b:join()
        \\ x + y
    , 42);
}

test "sleep join values are preserved per handle" {
    try t.topNumber(
        \\ const f = fn(v) do
        \\   sleep(10)
        \\   v
        \\ end
        \\ const a = spawn f(20)
        \\ const b = spawn f(22)
        \\ const c = spawn f(30)
        \\ a:join() + b:join() + c:join()
    , 72);
    try t.topNumber(
        \\ const f = fn(v) do
        \\   sleep(10)
        \\   v
        \\ end
        \\ const a = spawn f(20)
        \\ const b = spawn f(22)
        \\ const c = spawn f(30)
        \\ const x = a:join()
        \\ const y = b:join()
        \\ const z = c:join()
        \\ x
    , 20);
}

test "spawn and join nest inside iterator maps" {
    try t.topNumber(
        \\ const pmap = fn(collection, func)
        \\   iter.of(collection)
        \\   :map(fn(x) spawn func(x))
        \\   :map(fn(x) x:join()):collect()
        \\ const r = pmap({10, 20, 30}, fn(x) x * 2)
        \\ r[0] + r[1] + r[2]
    , 120);
}

test "spawn snapshots loop iteration values" {
    try t.topNumber(
        \\ let hs = {}
        \\ for i in 0..5 do hs:push(spawn (fn(x) x)(i)) end
        \\ const r = iter.of(hs):map(fn(h) h:join()):collect()
        \\ r[0] + r[1] + r[2] + r[3] + r[4]
    , 10);
}

test "spawn requires a call" {
    try t.expectCompileError("spawn fn() 42", .UnsupportedSyntax);
    try t.expectCompileError("spawn 42", .UnsupportedSyntax);
}

test "closing a chan" {
    try t.topTrue(
        \\ const c = chan(2)
        \\ c:send(1)
        \\ c:send(2)
        \\ c:close()
        \\ c:closed?() and c:recv() == 1 and c:recv() == 2 and c:recv() == :undef
    );
    try t.topTrue(
        \\ const c = chan()
        \\ c:close()
        \\ match c:send(1)
        \\ | {:err, :Closed} => :true
        \\ | _ => :false
    );
    // parked wakes with :undef
    try t.topTrue(
        \\ const c = chan()
        \\ const waiter = spawn c:recv()
        \\ sleep(2)
        \\ c:close()
        \\ waiter:join() == :undef
    );
}

test "chan select and timeout" {
    try t.topString(
        \\ const a = chan()
        \\ const b = chan()
        \\ const send_later = fn() do
        \\   sleep(2)
        \\   b:send("hi")
        \\ end
        \\ spawn send_later()
        \\ const got = chan.select({a, b})
        \\ if got[0] == b got[1] else "wrong chan"
    , "hi");
    try t.topTrue(
        \\ const a = chan()
        \\ const got = chan.select({a, chan.timeout(5)})
        \\ got[1] == :ok
    );
    // something already there is picked without parking
    try t.topNumber(
        \\ const a = chan(1)
        \\ a:send(7)
        \\ chan.select({chan(), a})[1]
    , 7);
}

test "fiber cancel, done? and current" {
    try t.topTrue(
        \\ const sleeper = spawn sleep(100000)
        \\ sleep(2)
        \\ const woke = sleeper:cancel()
        \\ const out = sleeper:join()
        \\ const again = sleeper:cancel()
        \\ woke and sleeper:done?() and not again and (match out | {:err, :Cancelled} => :true | _ => :false)
    );
    try t.topTrue(
        \\ const c = chan()
        \\ const waiter = spawn c:recv()
        \\ sleep(2)
        \\ waiter:cancel()
        \\ match waiter:join()
        \\ | {:err, :Cancelled} => :true
        \\ | _ => :false
    );
    try t.topTrue("not fiber.current():done?()");
}
