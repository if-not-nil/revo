const revo = @import("revo");

const t = revo.lang.test_helpers;

//
// match
//
test "match wildcards" {
    try t.topNumber(
        \\ const x = 999
        \\ match x
        \\ | 1 => do 1 end
        \\ | 2 => do 2 end
        \\ | v => do v end
    , 999);
    try t.topNumber(
        \\ const nextword = "."
        \\ let a = match nextword
        \\ | "." => 6
        \\ | _ => 2
        \\ let b = match nextword
        \\ | "," => 1
        \\ | _ => 7
        \\ a + b
    , 13);
}

test "match locals dont clobber enclosing call temps" {
    // binder used inside a call in the arm body must see the subject,
    // not callee (slots n registers share frame storage)
    try t.topString(
        \\ fn id(x) x
        \\ id(match "hi" | v => id(v))
    , "hi");
    // match used as a call argument must leave its result contiguous with the callee ([callee, arg])
    // , not stranded above a dead subject slot
    try t.topNumber(
        \\ fn id(x) x
        \\ id(match 1 | 1 => 42 | _ => 0)
    , 42);
    try t.topString(
        \\ fn id(x) x
        \\ id(match "why is it a function" | :nil => :oops | v => id(v))
    , "why is it a function");
}

test "match guards" {
    try t.topNumber(
        \\ const x = 15
        \\ match x
        \\ | v when v < 10 => do 1 end
        \\ | v when v > 10 => do 2 end
        \\ | v => do 3 end
    , 2);
    try t.topNumber(
        \\ let n = 0
        \\ for i in 0..7 do
        \\   let status: any = if i == 5
        \\     :done
        \\   else i
        \\ 
        \\   match status
        \\   | v when v == :done => n += 1
        \\ end
        \\ 
        \\ n
    , 1);
}
test "match table array patterns" {
    try t.topNumber(
        \\ const x = {:ok, 42}
        \\ match x
        \\ | {:asdf, v} => 1
        \\ | {:ok, v} => v
        \\ | {:err, e} => 2
    , 42);
    try t.topNumber(
        \\ const x = {:ok, 42}
        \\ match x
        \\ | {:asdf, v} => 1
        \\ | {:ok, v} when v < 20 => 2
        \\ | {:ok, v} when v > 40 => v
        \\ | {:ok, v} when number?(v) => 3
        \\ | {:err, e} => 2
    , 42);
}

test "match table patterns fall through on shape mismatch" {
    try t.topNumber(
        \\ match 99
        \\ | {:ok, v} => 1
        \\ | _ => 3
    , 3);
    try t.topNumber(
        \\ match {:ok}
        \\ | {:ok, v} => 1
        \\ | _ => 4
    , 4);
    try t.topNumber(
        \\ match {:ok, 1, 2}
        \\ | {:ok, v} => 1
        \\ | _ => 5
    , 5);
    try t.topNumber(
        \\ match {1, 2, x = 9}
        \\ | {a, b} => a + b
        \\ | _ => 6
    , 3);
}

test "match table rest patterns" {
    // `..rest` takes what the fixed elements leave, as a new table
    try t.topNumber(
        \\ match {1, 2, 3, 4}
        \\ | {_, _, ..rest} => rest[0] * 10 + rest[1]
        \\ | _ => 0
    , 34);
    try t.topNumber(
        \\ match {1, 2}
        \\ | {a, b, ..rest} => len(rest)
        \\ | _ => 9
    , 0);
    // fewer elements than the fixed ones fall through
    try t.topNumber(
        \\ match {1}
        \\ | {_, _, ..rest} => 1
        \\ | _ => 2
    , 2);
    try t.topNumber(
        \\ match {7, 8}
        \\ | {x, .._} => x
        \\ | _ => 0
    , 7);
    try t.expectCompileError(
        \\ match {1, 2}
        \\ | {..r, x} => x
        \\ | _ => 0
    , .UnsupportedSyntax);
    try t.expectCompileError("let x = 1 {1, ..x}", .UnsupportedSyntax);
}

test "match table key patterns" {
    // `key = pat`: literals compare, names bind, `_` ignores
    const src =
        \\ fn f(t) match t
        \\ | {a = 5, y = y} => 5 + y
        \\ | {x, kind = :pt} => x
        \\ | {a = {b = n}} => n
        \\ | {n = 1..5, _ = _} => 100
        \\ | {z = :nil, w = 1} => 200
        \\ | _ => 0
    ;
    try t.topNumber(src ++ "\nf({a = 5, y = 10})", 15);
    // extra keys and an array part dont matter to a keys-only pattern
    try t.topNumber(src ++ "\nf({1, a = 5, y = 1, q = 2})", 6);
    try t.topNumber(src ++ "\nf({7, kind = :pt})", 7);
    // positional entries keep their exact count
    try t.topNumber(src ++ "\nf({7, 8, kind = :pt})", 0);
    try t.topNumber(src ++ "\nf({a = {b = 3}})", 3);
    try t.topNumber(src ++ "\nf({n = 2})", 100);
    try t.topNumber(src ++ "\nf({n = 5})", 0);
    // a missing key reads as nil
    try t.topNumber(src ++ "\nf({w = 1})", 200);
    try t.topNumber(src ++ "\nf({z = 1, w = 1})", 0);
    try t.topNumber(src ++ "\nf(4)", 0);
    try t.topNil(
        \\ fn g(t) match t
        \\ | {k = v} => v
        \\ | _ => 1
        \\ g({})
    );
    try t.topNumber(
        \\ match {"s" = 1, 2 = 3}
        \\ | {"s" = a, 2 = b} => a + b
        \\ | _ => 0
    , 4);
    try t.expectNoWarning(
        \\ fn h(t) match t
        \\ | {a = 5} => 1
        \\ | {a = 6} => 2
        \\ | {x, a = 7} => x
        \\ | _ => 3
        \\ h({a = 6})
    );
}

test "match range patterns" {
    // `lo..hi` matches like `for i in lo..hi`: lo inclusive, hi exclusive
    const src =
        \\ fn f(x) match x
        \\ | 1..5 => 1
        \\ | 5..10 => 2
        \\ | _ => 3
    ;
    try t.topNumber(src ++ "\nf(1)", 1);
    try t.topNumber(src ++ "\nf(4.5)", 1);
    try t.topNumber(src ++ "\nf(5)", 2);
    try t.topNumber(src ++ "\nf(0)", 3);
    try t.topNumber(src ++ "\nf(10)", 3);
    try t.topNumber(src ++ "\nf(\"a\")", 3);
    try t.topNumber(src ++ "\nf({1})", 3);
    try t.expectCompileError("match 3 | 0..1..5 => 1 | _ => 0", .UnsupportedSyntax);
}

test "match table nested patterns" {
    try t.topNumber(
        \\ match {:a, {:b, 7}}
        \\ | {:a, {:b, v}} => v
        \\ | _ => 0
    , 7);
    try t.topNumber(
        \\ match {{:ok, 1}, 2}
        \\ | {{:ok, v}, _} => v
        \\ | _ => 0
    , 1);
    try t.topNumber(
        \\ match {:ok, {:x, 5}}
        \\ | {:ok, {_, v}} => v
        \\ | _ => 0
    , 5);
    try t.topNumber(
        \\ const data = {:ok, {:inner, 10}}
        \\ match data
        \\ | {:ok, {:inner, v}} when v < 5 => 1
        \\ | {:ok, {:inner, v}} when v > 5 => 2
        \\ | _ => 0
    , 2);
}

test "match ascriptions" {
    try t.topNumber(
        \\ let a = 123
        \\ match a
        \\ | x: number => x
        \\ | x: string => 0
    , 123);
    try t.topNumber(
        \\ let a = "hi"
        \\ match a
        \\ | x: number => 0
        \\ | x: string => 7
        \\ | _ => 8
    , 7);
    try t.topNumber(
        \\ let a = 123
        \\ match a
        \\ | x: string => 0
        \\ | _ => 9
    , 9);

    try t.topNumber(
        \\ match {1, 2}
        \\ | {x, y: number} => x + y
        \\ | _ => 0
    , 3);
    try t.topNumber(
        \\ match {1, "two"}
        \\ | {x, y: number} => 1
        \\ | {x, y} => 2
        \\ | _ => 3
    , 2);
    try t.topNumber(
        \\ match {:ok, 1}
        \\ | {t: :ok | :err, v} => v
        \\ | _ => 0
    , 1);
    try t.topNumber(
        \\ match {{5}, 1}
        \\ | {{n: number}, _} => n
        \\ | _ => 0
    , 5);
    try t.topNumber(
        \\ let a = {1, 2}
        \\ match a
        \\ | {x} => 10
        \\ | {x, y: number, z} => 7
        \\ | {x, y} => 5
    , 5);
}

test "ascriptions in value position are rejected" {
    try t.expectSemanticFailure(
        \\ const t = {x: number}
        \\ t
    ,
        1,
        13,
        "type ascriptions only go in match patterns",
    );
}
