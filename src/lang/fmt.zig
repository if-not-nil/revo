//! formatter? i barely know her!
//!
//! clang-format with `ColumnLimit: 0`, more or less
//! ~ idempotent
//! ~ refuses anything that does not parse, and parses its own output
//! ~ doesnt change semantics
//!
//! one test per rule right here check it out pretty sick right
//!
//! todo:
//! ~ `# fmt: off` / `# fmt: on` regions
//! ~ `/ < > |` keep any gap as operators too, so `x <y`, `a/ b` and `a> 1` stay
//!   clang always spaces them, but that needs to know type from expr
//! ~ code inside `#{ }` is never formatted
test "formatter" {
    const cases = [_]Case{
        // spacing
        .{ .name = "spacing", .src =
        \\setfps{60}
        \\let col = getcolor {0x101042FF}
        \\while winshcl {} == 0 do
        \\  begindraw {}
        \\end
        \\let x=1
        \\let y =f( 1,2 )
        \\let z={a=1,b = 2}
        \\let dot = - 1
        \\let delta = a - 1
        \\let neg = f(- 1) * - 2
        \\
        , .want =
        \\setfps {60}
        \\let col = getcolor {0x101042FF}
        \\while winshcl {} == 0 do
        \\  begindraw {}
        \\end
        \\let x = 1
        \\let y = f(1, 2)
        \\let z = {a = 1, b = 2}
        \\let dot = -1
        \\let delta = a - 1
        \\let neg = f(-1) * -2
        \\
        },
        .{
            .name = "spaced lparen isnt a call",
            .src = "let o = (if self.cur == cur ('> ') else '  ')\n",
            .want = "let o = (if (self.cur == cur) ('> ') else '  ')\n",
        },
        .{ .name = "an atom hugs only when it's called", .src =
        \\let ok = if x == 1 :yes else :no
        \\let n = name() :len()
        \\
        , .want =
        \\let ok = if (x == 1) :yes else :no
        \\let n = name():len()
        \\
        },
        .{ .name = "signs dont merge into one", .src =
        \\let a = --1
        \\let b = 2 - -1
        \\
        , .want =
        \\let a = - -1
        \\let b = 2 - -1
        \\
        },
        .{ .name = "braces hug what they hold", .src =
        \\let p = { x = 1, y = 2 }
        \\let e = { }
        \\let n = { { 1 }, -1 }
        \\type Point = { x: number }
        \\
        , .want =
        \\let p = {x = 1, y = 2}
        \\let e = {}
        \\let n = {{1}, -1}
        \\type Point = {x: number}
        \\
        },
        .{ .name = "unions get spaced bars", .src =
        \\declare x = {Opts: {?type: :tcp|:udp}, f: fn(a: number|:nil) -> :nil}
        \\
        , .want =
        \\declare x = {Opts: {?type: :tcp | :udp}, f: fn(a: number | :nil) -> :nil}
        \\
        },
        .{ .name = "a type hugging its name gets a space", .src =
        \\declare o = {Opts: {?timeout:number, n:number?, mode::tcp}}
        \\declare f = fn(a:number, ?b:string) -> :nil
        \\let s = sock:read()
        \\fn g(a:number, ?b:string = "x") -> number a
        \\const x:number? = 1
        \\
        , .want =
        \\declare o = {Opts: {?timeout: number, n: number?, mode: :tcp}}
        \\declare f = fn(a: number, ?b: string) -> :nil
        \\let s = sock:read()
        \\
        \\fn g(a: number, ?b: string = "x") -> number a
        \\
        \\const x: number? = 1
        \\
        },
        .{ .name = "a rest pattern keeps its space", .src =
        \\match t
        \\| {_,..rest} => rest
        \\| 1..5 => 1
        \\
        , .want =
        \\match t
        \\| {_, ..rest} => rest
        \\| 1..5 => 1
        \\
        },
        .{ .name = "spacing stays put", .src =
        \\let r = file.open("x")?:read()
        \\pub declare f = fn(a: any) -> !any/:Fail
        \\let xs = make<number>(1)
        \\let n = self.tl[ch]
        \\let c = count()
        \\
        \\fn d(b) if (b == 0) {:err, 1} else {:ok, 2}
        \\
        \\fn p(x) -> Point {x = x}
        \\
        \\let b = {x = 2}
        \\type R = {token: string}
        \\pub declare json = {
        \\  encode: fn(value: any, ?pretty: bool) -> !string,
        \\}
        \\pub declare table = {
        \\  slice: fn(self: table, start: number, end: number) -> table,
        \\}
        \\
        },

        // indentation
        .{ .name = "blocks and brackets", .src =
        \\fn f(a) do
        \\if (a) do
        \\print(a)
        \\end
        \\end
        \\
        , .want =
        \\fn f(a) do
        \\  if a do
        \\    print(a)
        \\  end
        \\end
        \\
        },
        .{ .name = "nested tables", .src =
        \\let t={
        \\a=1,
        \\b={
        \\c=2,
        \\},
        \\}
        \\
        , .want =
        \\let t = {
        \\  a = 1,
        \\  b = {
        \\    c = 2,
        \\  },
        \\}
        \\
        },
        .{ .name = "arms align with `match`", .src =
        \\const m = match x
        \\| 1 => "one"
        \\| _ => "other"
        \\
        },
        .{ .name = "arms of a continued match", .src =
        \\const m =
        \\match x
        \\| 1 => "one"
        \\| _ => "other"
        \\
        , .want =
        \\const m =
        \\  match x
        \\  | 1 => "one"
        \\  | _ => "other"
        \\
        },
        .{ .name = "pipes get one level", .src =
        \\let v = x
        \\|> f
        \\|> g
        \\
        , .want =
        \\let v = x
        \\  |> f
        \\  |> g
        \\
        },
        .{ .name = "a block on a pipe line keeps its level", .src =
        \\let v = x
        \\|> bind(fn(c) do
        \\c * 2
        \\end)
        \\|> inspect
        \\
        , .want =
        \\let v = x
        \\  |> bind(fn(c) do
        \\    c * 2
        \\  end)
        \\  |> inspect
        \\
        },
        .{ .name = "a fn ending a continued line indents from that line", .src =
        \\let v = xs
        \\|> fn(c) do
        \\c * 2
        \\end
        \\const f =
        \\fn() do
        \\1
        \\end
        \\
        , .want =
        \\let v = xs
        \\  |> fn(c) do
        \\    c * 2
        \\  end
        \\const f =
        \\  fn() do
        \\    1
        \\  end
        \\
        },
        .{ .name = "a for over a pipe keeps its body one level in", .src =
        \\for i in xs
        \\|> filter(p) do
        \\print(i)
        \\end
        \\
        , .want =
        \\for i in xs
        \\  |> filter(p) do
        \\  print(i)
        \\end
        \\
        },
        .{ .name = "method chains continue", .src =
        \\const w =
        \\file.open(c)?:read()?
        \\:replace("a", "b")
        \\:split(" ")
        \\
        , .want =
        \\const w =
        \\  file.open(c)?:read()?
        \\  :replace("a", "b")
        \\  :split(" ")
        \\
        },
        .{ .name = "field chains continue", .src =
        \\let n = self
        \\.tl
        \\.len
        \\
        , .want =
        \\let n = self
        \\  .tl
        \\  .len
        \\
        },
        .{ .name = "trailing operators continue, comments too", .src =
        \\let x = 1 +
        \\2 +
        \\3
        \\let y = 1 +
        \\# note
        \\2
        \\
        , .want =
        \\let x = 1 +
        \\  2 +
        \\  3
        \\let y = 1 +
        \\  # note
        \\  2
        \\
        },
        .{ .name = "leading closers dedent to their opener", .src =
        \\fn f() do
        \\f2(fn() do
        \\1
        \\end)
        \\end
        \\
        , .want =
        \\fn f() do
        \\  f2(fn() do
        \\    1
        \\  end)
        \\end
        \\
        },
        .{ .name = "comments keep their place", .src =
        \\let x=1 # trailing
        \\# leading
        \\let y=2
        \\
        , .want =
        \\let x = 1  # trailing
        \\# leading
        \\let y = 2
        \\
        },
        .{ .name = "trailing comments on consecutive lines line up", .src =
        \\let x = 1 # a
        \\let longer = 2 # b
        \\f() # c
        \\
        , .want =
        \\let x = 1       # a
        \\let longer = 2  # b
        \\f()             # c
        \\
        },
        .{ .name = "a blank line or a comment line ends the run", .src =
        \\let x = 1 # a
        \\
        \\let longer = 2 # b
        \\# about y
        \\let y = 3 # c
        \\
        , .want =
        \\let x = 1  # a
        \\
        \\let longer = 2  # b
        \\# about y
        \\let y = 3  # c
        \\
        },
        .{ .name = "trailing comments line up by display column", .src =
        \\let s = "é" # a
        \\let t = 22 # b
        \\
        , .want =
        \\let s = "é"  # a
        \\let t = 22   # b
        \\
        },
        .{ .name = "mid-line comments get one space", .src =
        \\let x = ## c ## 1
        \\let y = 2 ## c ##
        \\
        , .want =
        \\let x = ## c ## 1
        \\let y = 2  ## c ##
        \\
        },
        .{ .name = "comments stay in the body", .src =
        \\fn f() do
        \\# body comment
        \\print(1)
        \\# before end
        \\end
        \\
        , .want =
        \\fn f() do
        \\  # body comment
        \\  print(1)
        \\  # before end
        \\end
        \\
        },
        .{ .name = "a block comment moves as a whole", .src =
        \\fn f() do
        \\## line one
        \\
        \\   line two ##
        \\print(1)
        \\end
        \\
        , .want =
        \\fn f() do
        \\  ## line one
        \\
        \\     line two ##
        \\  print(1)
        \\end
        \\
        },
        .{ .name = "a doc comment moves as a whole", .src =
        \\    #* doc one
        \\     * doc two *#
        \\fn g() 1
        \\
        , .want =
        \\#* doc one
        \\ * doc two *#
        \\fn g() 1
        \\
        },
        .{
            .name = "comments lose trailing whitespace",
            .src = "let x = 1 # c \t\n" ++
                "## a  \n" ++
                "  \t\n" ++
                "  b \n" ++
                "##\n",
            .want = "let x = 1  # c\n" ++
                "## a\n" ++
                "\n" ++
                "  b\n" ++
                "##\n",
        },
        .{
            .name = "a doc opener can end in whitespace",
            .src = "#! \na\n!#\n" ++
                "#* \t\nd\n*#\n" ++
                "fn g() 1\n",
            .want = "#!\na\n!#\n" ++
                "#*\nd\n*#\n" ++
                "fn g() 1\n",
        },
        .{
            .name = "a doc comment loses trailing whitespace and crs",
            .src = "#* d  \r\n *#\n" ++
                "fn g() 1\n",
            .want = "#* d\n *#\n" ++
                "fn g() 1\n",
        },
        .{ .name = "a line comment gets a space after its #", .src =
        \\#note
        \\#é
        \\#----
        \\#
        \\##block##
        \\let x = 1 #c
        \\
        , .want =
        \\# note
        \\# é
        \\#----
        \\#
        \\##block##
        \\let x = 1  # c
        \\
        },
        .{ .name = "continuations keep their alignment", .src =
        \\let t = {a = 1,
        \\         b = 2}
        \\
        \\fn f() do
        \\  loop g(x)
        \\       |> h
        \\end
        \\
        },
        .{ .name = "a do after an aligned line hangs off the opener", .src =
        \\let g = fn(a,
        \\           b) do
        \\  return a + b
        \\end
        \\
        \\fn f() do
        \\  run(fn(a,
        \\         b) do
        \\    return a
        \\  end)
        \\end
        \\
        },
        .{ .name = "a do past a wrapped condition hangs off the statement", .src =
        \\while (a and
        \\b) do
        \\print(1)
        \\end
        \\if a and
        \\f(b,
        \\c) do
        \\print(1)
        \\end
        \\
        , .want =
        \\while (a and
        \\    b) do
        \\  print(1)
        \\end
        \\if a and
        \\  f(b,
        \\    c) do
        \\  print(1)
        \\end
        \\
        },
        .{ .name = "a do past a wrapped condition in a body", .src =
        \\fn g() do
        \\if (a ==
        \\b) == c do
        \\print(1)
        \\end
        \\end
        \\
        , .want =
        \\fn g() do
        \\  if (a ==
        \\      b) == c do
        \\    print(1)
        \\  end
        \\end
        \\
        },
        .{ .name = "alignment counts display columns", .src =
        \\let t = {a = "é", c = 1,
        \\                  b = 2}
        \\let u = {a = "日", c = 1,
        \\                   b = 2}
        \\
        },
        .{
            .name = "a tab-indented line keeps its alignment",
            .src = "fn f() do\n\tlet t = {a = 1,\n           b = 2}\nend\n",
            .want = "fn f() do\n  let t = {a = 1,\n           b = 2}\nend\n",
        },

        // boolean continuations
        .{ .name = "and/or get one level, leading or trailing", .src =
        \\fn f() do
        \\if a
        \\and b
        \\or c do
        \\d
        \\end
        \\if a and
        \\b do
        \\c
        \\end
        \\end
        \\
        , .want =
        \\fn f() do
        \\  if a
        \\    and b
        \\    or c do
        \\    d
        \\  end
        \\  if a and
        \\    b do
        \\    c
        \\  end
        \\end
        \\
        },

        // blank lines
        .{ .name = "blank runs are capped at two", .src =
        \\let a = 1
        \\
        \\
        \\
        \\
        \\let b = 2
        \\
        \\let c = 3
        \\
        \\
        \\let d = 4
        \\
        , .want =
        \\let a = 1
        \\
        \\
        \\let b = 2
        \\
        \\let c = 3
        \\
        \\
        \\let d = 4
        \\
        },
        .{ .name = "no blank after an opener or before a closer", .src =
        \\fn f() do
        \\
        \\
        \\x
        \\
        \\
        \\end
        \\
        , .want =
        \\fn f() do
        \\  x
        \\end
        \\
        },
        .{ .name = "a blank line keeps the continuation", .src =
        \\let b = 1 +
        \\
        \\2
        \\let c = ok and
        \\
        \\done
        \\
        , .want =
        \\let b = 1 +
        \\
        \\  2
        \\let c = ok and
        \\
        \\  done
        \\
        },
        .{ .name = "a top-level fn gets a blank line on each side", .src =
        \\let x = 1
        \\fn f() 1
        \\fn g() do
        \\  2
        \\end
        \\f()
        \\
        , .want =
        \\let x = 1
        \\
        \\fn f() 1
        \\
        \\fn g() do
        \\  2
        \\end
        \\
        \\f()
        \\
        },
        .{ .name = "the blank line goes above a def's comment, doc and attribute", .src =
        \\let x = 1
        \\# about h
        \\pub fn h() 3
        \\#* doc *#
        \\fn k() 4
        \\@native
        \\fn n() 8
        \\
        , .want =
        \\let x = 1
        \\
        \\# about h
        \\pub fn h() 3
        \\
        \\#* doc *#
        \\fn k() 4
        \\
        \\@native
        \\fn n() 8
        \\
        },
        .{ .name = "tests and methods are defs, fn values arent", .src =
        \\let y = fn() 5
        \\let z = 6
        \\test "t" do
        \\end
        \\fn obj:m() 7
        \\
        , .want =
        \\let y = fn() 5
        \\let z = 6
        \\
        \\test "t" do
        \\end
        \\
        \\fn obj:m() 7
        \\
        },
        .{ .name = "nested and `;`-joined definitions stay put", .src =
        \\fn outer() do
        \\  fn a() 1
        \\  fn b() 2
        \\end
        \\
        \\fn c() 3; c()
        \\
        },

        // structure
        .{ .name = "if and unless take parens, do drops them", .src =
        \\if 1 > 2 4
        \\unless x 1
        \\if ((x)) do
        \\4
        \\end
        \\if x
        \\4
        \\
        , .want =
        \\if (1 > 2) 4
        \\unless (x) 1
        \\if x do
        \\  4
        \\end
        \\if (x)
        \\  4
        \\
        },
        .{ .name = "an inline body keeps one pair of parens", .src =
        \\if ((x)) 4
        \\while (((y))) f()
        \\
        , .want =
        \\if (x) 4
        \\while (y) f()
        \\
        },
        .{ .name = "while takes parens, do drops them", .src =
        \\while i < 10 i += 1
        \\while (i < 10) do
        \\i += 1
        \\end
        \\
        , .want =
        \\while (i < 10) i += 1
        \\while i < 10 do
        \\  i += 1
        \\end
        \\
        },
        .{ .name = "a while condition keeps the parens it cant parse without", .src =
        \\while ((a and b)) do
        \\end
        \\while (a or b) do
        \\end
        \\while (x |> f(_)) do
        \\end
        \\while ((a == b)) do
        \\end
        \\
        , .want =
        \\while (a and b) do
        \\end
        \\while (a or b) do
        \\end
        \\while (x |> f(_)) do
        \\end
        \\while a == b do
        \\end
        \\
        },
        .{ .name = "do-less bodies indent from their construct", .src =
        \\const r = loop/l do
        \\if (:true)
        \\break/l 42
        \\end
        \\
        , .want =
        \\const r = loop/l do
        \\  if (:true)
        \\    break/l 42
        \\end
        \\
        },
        .{ .name = "do-less if and else", .src =
        \\if (:false)
        \\print("then")
        \\else
        \\print("else")
        \\
        , .want =
        \\if (:false)
        \\  print("then")
        \\else
        \\  print("else")
        \\
        },
        .{ .name = "else if chains stay flat", .src =
        \\if (a)
        \\1
        \\else if (b)
        \\2
        \\else if (c)
        \\3
        \\else 4
        \\
        , .want =
        \\if (a)
        \\  1
        \\else if (b)
        \\  2
        \\else if (c)
        \\  3
        \\else 4
        \\
        },
        .{ .name = "an if on the line after else still indents", .src =
        \\if (a) 1
        \\else
        \\if (b) 2
        \\else 3
        \\
        , .want =
        \\if (a) 1
        \\else
        \\  if (b) 2
        \\  else 3
        \\
        },
        .{ .name = "do-less while and for", .src =
        \\let n = 0
        \\while (n < 2)
        \\n = n + 1
        \\for i in 0..3
        \\print(i)
        \\
        , .want =
        \\let n = 0
        \\while (n < 2)
        \\  n = n + 1
        \\for i in 0..3
        \\  print(i)
        \\
        },
        .{ .name = "a gap after `..` ends an open range", .src =
        \\for i in 0.. do break i end
        \\for i in..3 do break i end
        \\for i in 0..2.. do break i end
        \\for i in 0.. 3
        \\
        , .want =
        \\for i in 0.. do break i end
        \\for i in ..3 do break i end
        \\for i in 0..2.. do break i end
        \\for i in 0.. 3
        \\
        },
        .{ .name = "a slice's `..` hugs both sides", .src =
        \\let xs = {1, 2, 3}
        \\print(xs[ 1 .. 2 ], xs[1.. ], xs[ ..2 ], xs[ 0 .. 1 .. 3 ])
        \\
        , .want =
        \\let xs = {1, 2, 3}
        \\print(xs[1..2], xs[1..], xs[..2], xs[0..1..3])
        \\
        },
        .{ .name = "a body on its own line gets a level", .src =
        \\for i in 0..3
        \\f(i)
        \\|> g
        \\
        , .want =
        \\for i in 0..3
        \\  f(i)
        \\    |> g
        \\
        },
        .{ .name = "an unaligned continuation gets one level", .src =
        \\loop parse_json(input()?)
        \\|> print("x")
        \\
        , .want =
        \\loop parse_json(input()?)
        \\  |> print("x")
        \\
        },
        .{ .name = "continued do-less bodies", .src =
        \\fn f() do
        \\const direction =
        \\if (context.argv:len() > 1)
        \\context.argv[1]
        \\else ""
        \\end
        \\
        , .want =
        \\fn f() do
        \\  const direction =
        \\    if (context.argv:len() > 1)
        \\      context.argv[1]
        \\    else ""
        \\end
        \\
        },
        .{ .name = "glued statements split", .src =
        \\print("the basics") const n = 42 const f = 3.14 print(n, f)
        \\
        , .want =
        \\print("the basics")
        \\const n = 42
        \\const f = 3.14
        \\print(n, f)
        \\
        },
        .{ .name = "a split block ends on its own line", .src =
        \\fn f() do a b end
        \\
        , .want =
        \\fn f() do
        \\  a
        \\  b
        \\end
        \\
        },
        .{ .name = "semicolons keep their line", .src =
        \\let a = {inner = 21, mutate = fn(self) do self.inner *= 2; self end}
        \\
        },

        // nothing else moves
        .{ .name = "declarations stay put", .src =
        \\const a = 1
        \\const bbb = 2
        \\let x = 3
        \\let yyyy = 4
        \\
        \\fn f() 1
        \\
        \\fn g() 2
        \\
        \\const c = 3
        \\
        },
        .{ .name = "strings and docs stay as-is", .src =
        \\#! a
        \\b
        \\!#
        \\
        \\#* d *#
        \\const s = "a  b #{ x }"
        \\let x=1
        \\
        , .want =
        \\#! a
        \\b
        \\!#
        \\
        \\#* d *#
        \\const s = "a  b #{ x }"
        \\let x = 1
        \\
        },

        // rejects
        .{ .name = "stray paren", .src = ")\n", .reject = true },
        .{ .name = "stray brace", .src = "}\n", .reject = true },
    };
    for (cases) |c| {
        check(c) catch |err| {
            std.debug.print("case `{s}`\n", .{c.name});
            return err;
        };
    }
}

/// `src` with only `first` to `last` (1-based) formatted
fn formatRange(arena: std.mem.Allocator, src: []const u8, first: usize, last: usize) ![]const u8 {
    return diff.apply(arena, src, try formatLines(arena, src, first, last));
}

test "range formatting touches only the lines asked for" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    try testing.expectEqualStrings(
        "let a=1\nlet b = 2\nlet c=3\n",
        try formatRange(arena, "let a=1\nlet b=2\nlet c=3\n", 2, 2),
    );
    // each reindented line is its own edit, so `x=1` stays as it was
    try testing.expectEqualStrings(
        "fn f() do\nx=1\n  y = 2\nend\n",
        try formatRange(arena, "fn f() do\nx=1\ny=2\nend\n", 3, 3),
    );
    // a fn's blank line comes along with it
    try testing.expectEqualStrings(
        "let a = 1\n\nfn f() 1\n",
        try formatRange(arena, "let a = 1\nfn f() 1\n", 2, 2),
    );
    // past the end is nothing to do
    try testing.expectEqualStrings("let a=1\n", try formatRange(arena, "let a=1\n", 5, 9));
}

test "range formatting keeps a condition's parens paired" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // the `(` goes on line 2, so its `)` on line 4 has to come too
    try testing.expectEqualStrings(
        "if (a and\n    b and\n    c) print(1)\n",
        try formatRange(arena, "if a and\nb and\nc print(1)\n", 1, 1),
    );
    // and the other way around, from the `)` back up to the `(`
    try testing.expectEqualStrings(
        "if a and\n  b and\n  c do\nprint(1)\nend\n",
        try formatRange(arena, "if (a and\nb and\nc) do\nprint(1)\nend\n", 3, 3),
    );
}

test "output that means something else is refused" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const src = "# keep\nlet w = f (1)\nif y 4\n";
    const lexed = try Lexer.lexAll(arena, src);
    var walk: Walk = .{ .alloc = arena, .source = src };
    walk.visit((try parse(arena, src)).ok);

    // moving a token to the next line and adding the condition's parens is fine
    try testing.expect(try sameTokens(arena, lexed, &walk, "# keep\nlet w = f\n(1)\nif (y) 4\n"));
    // `f (1)` isnt a call, but `f(1)` is
    try testing.expect(!try sameTokens(arena, lexed, &walk, "# keep\nlet w = f(1)\nif (y) 4\n"));
    // a token went missing
    try testing.expect(!try sameTokens(arena, lexed, &walk, "# keep\nlet w = f\n(1)\nif (y)\n"));
    // the parens the walk asked for went missing
    try testing.expect(!try sameTokens(arena, lexed, &walk, "# keep\nlet w = f\n(1)\nif y 4\n"));
    // a comment went missing, or got edited
    try testing.expect(!try sameTokens(arena, lexed, &walk, "let w = f\n(1)\nif (y) 4\n"));
    try testing.expect(!try sameTokens(arena, lexed, &walk, "# kept\nlet w = f\n(1)\nif (y) 4\n"));
}

const std = @import("std");

const cst = @import("cst.zig");
const diagnostic = @import("diagnostic.zig");
const diff = @import("../diff.zig");
const Lexer = @import("Lexer.zig");
const Parser = @import("Parser.zig");

const TokenType = Lexer.TokenType;

pub const indent_unit = "  ";

const indent_cols: u32 = indent_unit.len;

/// longest run of blank lines to keep
const max_blanks: u32 = 2;

/// stripped from the end of every comment line
const trailing_space = " \t\r";

pub const FormatError = error{ OutOfMemory, InvalidSource, FormatterBug };

// -- [test helpers] ----------------------------------------------------------

const testing = std.testing;

const Case = struct {
    name: []const u8,
    src: []const u8,
    /// expected output
    /// null means the source is already formatted
    want: ?[]const u8 = null,
    reject: bool = false,
};

fn check(c: Case) !void {
    if (c.reject) {
        try testing.expectError(error.InvalidSource, format(testing.allocator, c.src));
        return;
    }
    const want = c.want orelse c.src;
    const got = try format(testing.allocator, c.src);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);

    // a second pass changes nothing
    const again = try format(testing.allocator, got);
    defer testing.allocator.free(again);
    try testing.expectEqualStrings(want, again);
}

// -- [types] -----------------------------------------------------------------

/// strings swallow their whole modal form
const Item = struct {
    text: []const u8,
    kind: TokenType,
    line: u32,
    start: usize,
    /// display column in the source, to infer alignment
    src_col: u32 = 0,
    space_before: bool = false,
    trivia: bool = false,
    /// a paren the formatter adds
    synth: bool = false,
    in_slice: bool = false,
};

/// items from one source line, plus the indent and blank lines it gets
const Line = struct {
    items: []const Item,
    /// indent in spaces
    col: u32 = 0,
    /// blank lines before this one, at most `max_blanks`
    blanks: u8 = 0,
    /// offset of the first code item at or after this line
    /// , so a comment line is placed like the code it precedes
    lo: usize = 0,
};

/// lines starting in `[start, end)` sit at least `indent` columns in
///   from the line that has `anchor`
/// - a `do`-less body: `indent` is one level
/// - a `match` arm or an `else`: `indent` is zero, they line up with the
///   keyword that owns them
const Floor = struct {
    anchor: usize,
    start: usize,
    end: usize,
    indent: u32,
    /// set once the anchor's line is placed
    col: ?u32 = null,
};

/// an open `do` or bracket
const Open = struct {
    /// column its body is at
    col: u32,
    line: usize = 0,
    /// first item after a bracket whose line carries on: later lines can
    /// align under an item fromhereon
    from: ?usize = null,
};

/// the line a statement starts on, for the continuation lines that follow
const Head = struct {
    /// bracket/block depth the line starts at
    depth: usize,
    col: u32,
    line: usize,
    /// first item a continuation may align under
    from: usize,
};

/// parens to add around an `if` condition: `if (1 > 2) 4`
const Parens = struct {
    open_at: usize,
    /// just past the condition's last token
    close_at: usize,
    open_line: u32,
    close_line: u32,
};

// -- [entry] -----------------------------------------------------------------

/// format `source`, caller owns the result
/// `InvalidSource` on anything the parser wont take, `FormatterBug` when the
/// output wouldnt parse or would mean something else
pub fn format(allocator: std.mem.Allocator, source: []const u8) FormatError![]u8 {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const lexed = try Lexer.lexAll(arena, source);
    if (lexed.errors.len > 0) return error.InvalidSource;

    const root = switch (try parse(arena, source)) {
        .ok => |r| r,
        .err => return error.InvalidSource,
    };
    var walk: Walk = .{ .alloc = arena, .source = source };
    walk.visit(root);
    if (walk.failed) return error.OutOfMemory;
    for (try cst.retainedTokens(arena, root)) |tok| if (tok.type == .colon) try walk.colons.append(arena, tok.start);
    // sorted, so `has` can binary search them
    for ([_][]usize{ walk.drops.items, walk.ends.items, walk.cuts.items, walk.seps.items, walk.cond_dos.items, walk.slice_dots.items, walk.colons.items }) |set|
        std.mem.sort(usize, set, {}, std.sort.asc(usize));

    const items = try collectItems(arena, source, lexed, &walk);
    const lines = try splitLines(arena, items, walk.cuts.items);
    trimBlanks(lines);
    separateDefs(lines, walk.seps.items);
    try assignLevels(arena, lines, walk.floors.items, walk.cond_dos.items);
    const out = try emit(allocator, lines);
    errdefer allocator.free(out);

    // sometimes you NEED whitespace (`:method(`)
    // , so never hand back something the parser wouldnt take
    switch (try parse(arena, out)) {
        .ok => {},
        .err => return error.FormatterBug,
    }
    // parsing alone misses `f (1)` -> `f(1)`, which parses but now calls `f`
    if (!try sameTokens(arena, lexed, &walk, out)) return error.FormatterBug;
    return out;
}

/// the edits from `format` that touch lines `first` to `last` (1-based,
/// inclusive), for range formatting; everything lives in `arena`
pub fn formatLines(arena: std.mem.Allocator, source: []const u8, first: usize, last: usize) FormatError![]const diff.Edit {
    const all = try diff.edits(arena, source, try format(arena, source));
    const from = lineStart(source, first);
    const to = lineStart(source, last + 1);

    // an insertion right at `from` counts, one at `to` belongs to the next line
    var lo: usize = 0;
    while (lo < all.len and all[lo].start < from and all[lo].end <= from) lo += 1;
    var hi = lo;
    while (hi < all.len and all[hi].start < to) hi += 1;

    // a paren the formatter adds or drops can sit on a line past the range, so
    // grow the pick (ahead, behind, then both) until applying it parses
    var grow: usize = 0;
    while (true) : (grow += 1) {
        const ahead = @min(hi + grow, all.len);
        const behind = lo -| grow;
        const picks = [_][]const diff.Edit{ all[lo..ahead], all[behind..hi], all[behind..ahead] };
        for (picks[if (grow == 0) 2 else 0..]) |picked| {
            if (try parses(arena, try diff.apply(arena, source, picked))) return picked;
        }
        // all of them is `format`'s output, which parsed
        if (behind == 0 and ahead == all.len) return all;
    }
}

/// offset where 1-based `line` starts, or the end of `text`
fn lineStart(text: []const u8, line: usize) usize {
    var at: usize = 0;
    var n: usize = 1;
    while (n < line) : (n += 1) at = (std.mem.indexOfScalarPos(u8, text, at, '\n') orelse return text.len) + 1;
    return at;
}

fn parses(arena: std.mem.Allocator, text: []const u8) FormatError!bool {
    const result = parse(arena, text) catch |err| return if (err == error.OutOfMemory) err else false;
    return result == .ok;
}

fn parse(arena: std.mem.Allocator, source: []const u8) FormatError!Parser.ParseResult {
    return Parser.parseSourceReport(arena, source, .{}) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidSource,
    };
}

/// `out` lexes to the source's tokens and comments, minus the dropped parens
/// and plus the synthetic ones, and keeps every gap that picks a call over a
/// grouping
fn sameTokens(arena: std.mem.Allocator, lexed: Lexer.LexOutput, w: *const Walk, out: []const u8) FormatError!bool {
    const relexed = try Lexer.lexAll(arena, out);
    const got = relexed.tokens;

    // a comment changes nothing at runtime, but losing one loses the user's text
    if (relexed.trivia.len != lexed.trivia.len) return false;
    for (relexed.trivia, lexed.trivia) |g, x| {
        if (g.type != x.type or !sameText(g.type, g.text, x.text)) return false;
    }

    const open: Lexer.Token = .{ .type = .lparen, .text = "(", .line = 0, .column = 0, .start = 0, .end = 0, .space_before = true };
    const close: Lexer.Token = .{ .type = .rparen, .text = ")", .line = 0, .column = 0, .start = 0, .end = 0 };
    // the added parens, sorted to sweep alongside the tokens
    const opens = try arena.alloc(usize, w.parens.items.len);
    const closes = try arena.alloc(usize, w.parens.items.len);
    for (w.parens.items, opens, closes) |p, *o, *c| {
        o.* = p.open_at;
        c.* = p.close_at;
    }
    std.mem.sort(usize, opens, {}, std.sort.asc(usize));
    std.mem.sort(usize, closes, {}, std.sort.asc(usize));
    var o: usize = 0;
    var c: usize = 0;
    var want: std.ArrayList(Lexer.Token) = .empty;
    for (lexed.tokens) |tok| {
        while (o < opens.len and opens[o] <= tok.start) : (o += 1) if (opens[o] == tok.start) try want.append(arena, open);
        if (splitAtom(w, tok)) |name| {
            var colon = tok;
            colon.type = .colon;
            colon.text = ":";
            try want.append(arena, colon);
            try want.append(arena, name);
        } else if (!has(w.drops.items, tok.start)) try want.append(arena, tok);
        while (c < closes.len and closes[c] <= tok.end) : (c += 1) if (closes[c] == tok.end) try want.append(arena, close);
    }
    if (got.len != want.items.len) return false;

    for (got, want.items, 0..) |g, x, i| {
        if (g.type != x.type or !sameText(g.type, g.text, x.text)) return false;
        // `f(x)` and `f<T>(x)` call, `f (x)` and `a < b` dont; after a
        // keyword or a dropped paren the gap means nothing
        const prev = if (i > 0) want.items[i - 1].type else continue;
        const after_expr = endsExpr(prev) or oneOf(prev, &.{ .string_end, .ml_string_end });
        if (oneOf(g.type, &.{ .lparen, .lt }) and after_expr and g.space_before != x.space_before) return false;
    }
    return true;
}

/// the name half of an atom the parser split into `:` and a type name
fn splitAtom(w: *const Walk, tok: Lexer.Token) ?Lexer.Token {
    if (tok.type != .atom or !has(w.colons.items, tok.start)) return null;
    var name = tok;
    name.type = TokenType.of_string.get(tok.text[1..]) orelse .ident;
    name.text = tok.text[1..];
    name.start = tok.start + 1;
    return name;
}

/// a comment's later lines move with the code and lose trailing whitespace,
/// and `#note` gains a space, see `emit`
fn sameText(kind: TokenType, a: []const u8, b: []const u8) bool {
    if (!oneOf(kind, &.{ .comment, .doc_comment, .module_doc })) return std.mem.eql(u8, a, b);
    var rows_a = std.mem.splitScalar(u8, pastHash(kind, a), '\n');
    var rows_b = std.mem.splitScalar(u8, pastHash(kind, b), '\n');
    while (rows_a.next()) |row| {
        const other = rows_b.next() orelse return false;
        const x = std.mem.trimEnd(u8, std.mem.trimStart(u8, row, " "), trailing_space);
        const y = std.mem.trimEnd(u8, std.mem.trimStart(u8, other, " "), trailing_space);
        if (!std.mem.eql(u8, x, y)) return false;
    }
    return rows_b.next() == null;
}

/// a line comment past its `#`, so the row compare skips the space after it
fn pastHash(kind: TokenType, text: []const u8) []const u8 {
    if (kind != .comment or text.len == 0 or std.mem.startsWith(u8, text, "##")) return text;
    return text[1..];
}

// -- [structure] -------------------------------------------------------------

/// one walk over the tree collects everything the line passes need
const Walk = struct {
    alloc: std.mem.Allocator,
    /// source text, for counting newlines in a wrapped condition
    source: []const u8,
    /// set on oom; stops the walk
    failed: bool = false,
    floors: std.ArrayList(Floor) = .empty,
    /// offsets of the `end`s that close a `do` block; any other `end` is a name
    ends: std.ArrayList(usize) = .empty,
    /// offsets that start a new line: statements glued onto one source line
    cuts: std.ArrayList(usize) = .empty,
    /// `if`/`unless`/`while` conditions to wrap
    parens: std.ArrayList(Parens) = .empty,
    /// paren tokens to drop around a `do`-block condition
    drops: std.ArrayList(usize) = .empty,
    /// offsets of the `do`s that end an `if`/`while`/`for` condition
    cond_dos: std.ArrayList(usize) = .empty,
    /// offsets of the top-level statements that get a blank line before them
    seps: std.ArrayList(usize) = .empty,
    slice_dots: std.ArrayList(usize) = .empty,
    /// offsets of every `:` the parser kept; one that starts an atom token is a
    /// type's `name:T` the parser split, printed as `name: T`
    colons: std.ArrayList(usize) = .empty,

    /// append and flag oom so the walk stops
    fn push(self: *Walk, list: anytype, item: std.meta.Child(@TypeOf(list.items))) void {
        list.append(self.alloc, item) catch {
            self.failed = true;
        };
    }

    pub fn visit(self: *Walk, node: *const cst.CstNode) void {
        if (self.failed) return;

        if (cst.blockStmts(node)) |stmts| {
            const end_tok: ?Lexer.Token = switch (node.kind) {
                .do_block => |d| d.end_tok,
                else => null,
            };
            if (end_tok) |end| self.push(&self.ends, end.start);

            // 2+ statements glued onto one source line each start a line,
            // and a split block's `end` gets one too
            var i: usize = 0;
            while (i < stmts.len) {
                var j = i + 1;
                while (j < stmts.len and stmts[j].span.line == stmts[i].span.line) j += 1;
                if (j - i >= 2) {
                    for (stmts[i..j]) |s| self.push(&self.cuts, s.span.start);
                    if (end_tok) |end| {
                        if (end.line == stmts[i].span.line) self.push(&self.cuts, end.start);
                    }
                }
                i = j;
            }
        }

        const at = node.span.start;
        switch (node.kind) {
            .if_expr => |i| {
                self.body(at, i.then);
                if (i.else_tok) |t| {
                    // the else branch hangs off the `else` line; an `else if` chains flat
                    if (i.else_) |e| if (e.kind != .if_expr or e.span.line != t.line) self.body(t.start, e);
                    self.pin(at, t.start);
                }
                self.condParens(i.cond, i.then, false);
                self.condDo(i.then);
            },
            .while_loop => |w| {
                self.body(at, w.body);
                self.condParens(w.pred, w.body, true);
                self.condDo(w.body);
            },
            .for_loop => |f| {
                self.body(at, f.body);
                self.condDo(f.body);
            },
            .loop_expr => |l| self.body(at, l.body),
            .fn_def => |f| self.body(at, f.body),
            .fn_method => |f| self.body(at, f.body),
            // arms line up with the `match` keyword itself
            .match => |m| for (m.bars) |bar| self.pin(at, bar.start),
            .root => |r| self.separateDefs(r.stmts),
            .slice => |sl| for (sl.dots) |d| self.push(&self.slice_dots, d.start),
            else => {},
        }

        cst.walkCst(Walk, self, node);
    }

    /// a top-level fn, method, test or suite gets a blank line on each side
    fn separateDefs(self: *Walk, stmts: []const *cst.CstNode) void {
        var prev: ?*const cst.CstNode = null;
        for (stmts) |s| {
            if (prev) |p| if (isDef(p) or isDef(s)) self.push(&self.seps, firstOffset(s));
            prev = s;
        }
    }

    /// a body that isnt a `do` block indents one level
    fn body(self: *Walk, anchor: usize, node: *const cst.CstNode) void {
        if (node.kind == .do_block or node.span.end <= node.span.start) return;
        self.push(&self.floors, .{
            .anchor = anchor,
            .start = node.span.start,
            .end = node.span.end,
            .indent = indent_cols,
        });
    }

    /// the line starting at `offset` lines up with the line holding `anchor`
    fn pin(self: *Walk, anchor: usize, offset: usize) void {
        self.push(&self.floors, .{ .anchor = anchor, .start = offset, .end = offset + 1, .indent = 0 });
    }

    fn condDo(self: *Walk, body_node: *const cst.CstNode) void {
        if (body_node.kind == .do_block) self.push(&self.cond_dos, body_node.kind.do_block.do_tok.start);
    }

    /// `if (cond) 4` wraps, `if cond do` unwraps: parens delimit an
    /// inline body, a `do` block already does; a bare `while` condition stops
    /// at `and`/`or`/`orelse`/`|>`/`=`, so those keep a pair
    fn condParens(self: *Walk, cond: *const cst.CstNode, body_node: *const cst.CstNode, is_while: bool) void {
        const do_body = body_node.kind == .do_block;
        if (!do_body and cond.kind != .paren) {
            self.push(&self.parens, .{
                .open_at = cond.span.start,
                .close_at = cond.span.end,
                .open_line = cond.span.line,
                .close_line = self.endLine(cond.span),
            });
            return;
        }
        // an inline body keeps the innermost pair: `if ((x)) 4` -> `if (x) 4`
        var cur = cond;
        while (cur.kind == .paren) {
            const p = cur.kind.paren;
            const inner = p.expr orelse return;
            const loose = switch (inner.kind) {
                .logical, .pipe, .assign, .compound => true,
                else => false,
            };
            if (inner.kind != .paren and (!do_body or (is_while and loose))) return;
            self.push(&self.drops, p.lparen_tok.start);
            self.push(&self.drops, p.rparen_tok.start);
            cur = inner;
        }
    }

    fn endLine(self: *Walk, span: Lexer.Span) u32 {
        if (span.end <= span.start or span.end > self.source.len) return span.line;
        return span.line + @as(u32, @intCast(std.mem.count(u8, self.source[span.start..span.end], "\n")));
    }
};

/// a named `fn`, a method, a `test` or a `suite`; `let f = fn() 1` is a value
fn isDef(node: *const cst.CstNode) bool {
    return switch (node.kind) {
        .decl => |d| isDef(d.inner),
        .binding => |b| b.value.kind == .fn_def and b.value.kind.fn_def.head == .named,
        .fn_method, .test_block, .test_suite => true,
        else => false,
    };
}

/// a doc comment, an attribute and `pub` come before the statement's span
fn firstOffset(node: *const cst.CstNode) usize {
    var at = node.span.start;
    if (node.doc_tok) |t| at = @min(at, t.start);
    if (node.attrs.len > 0) at = @min(at, node.attrs[0].start);
    if (node.kind == .decl) if (node.kind.decl.pub_tok) |t| {
        at = @min(at, t.start);
    };
    return at;
}

/// `set` is sorted
fn has(set: []const usize, x: usize) bool {
    return std.sort.binarySearch(usize, set, x, orderOffset) != null;
}

fn orderOffset(a: usize, b: usize) std.math.Order {
    return std.math.order(a, b);
}

// -- [items] -----------------------------------------------------------------

/// code tokens + their leading comments + absorbed strings, in source order;
/// wraps conditions that need parens and drops the parens a `do` block or an
/// inner pair makes redundant
fn collectItems(arena: std.mem.Allocator, source: []const u8, lexed: Lexer.LexOutput, w: *const Walk) ![]Item {
    var items: std.ArrayList(Item) = .empty;

    // synthetic parens, in source order, go in as the loop reaches them,
    // before any item they share a start with
    var synth: std.ArrayList(Item) = .empty;
    for (w.parens.items) |p| {
        try synth.append(arena, .{ .text = "(", .kind = .lparen, .line = p.open_line, .start = p.open_at, .space_before = true, .synth = true });
        try synth.append(arena, .{ .text = ")", .kind = .rparen, .line = p.close_line, .start = p.close_at, .synth = true });
    }
    std.mem.sort(Item, synth.items, {}, lessItem);
    var next: usize = 0;

    var i: usize = 0;
    // a dropped paren hands its gap on, so `if ((x)) 4` keeps `if (`
    var dropped_gap = false;
    while (i < lexed.tokens.len) {
        const tok = lexed.tokens[i];
        for (lexed.leadingTrivia(tok)) |c| {
            while (next < synth.items.len and synth.items[next].start <= c.start) : (next += 1) try items.append(arena, synth.items[next]);
            try items.append(arena, .{
                .text = source[c.start..c.end],
                .kind = c.type,
                .line = c.line,
                .start = c.start,
                .src_col = srcCol(source, c.start),
                .trivia = true,
            });
        }
        if (tok.type == .eof) break;
        i += 1;
        if (has(w.drops.items, tok.start)) {
            dropped_gap = dropped_gap or tok.space_before;
            continue;
        }

        // a whole `"..."`/`"""..."""` is one item, interp code included
        var end = tok.end;
        var kind = tok.type;
        if (kind == .string_start or kind == .ml_string_start) {
            var depth: usize = 1;
            while (i < lexed.tokens.len and depth > 0) : (i += 1) switch (lexed.tokens[i].type) {
                .string_start, .ml_string_start => depth += 1,
                .string_end, .ml_string_end => depth -= 1,
                else => {},
            };
            end = lexed.tokens[i - 1].end;
            kind = .string;
        }

        // `end` doubles as a plain name (`fn(..., end: number)`, `{end = 1}`);
        // only the ones that close a `do` block stay closers
        if (kind == .kw_end and !has(w.ends.items, tok.start)) kind = .ident;

        while (next < synth.items.len and synth.items[next].start <= tok.start) : (next += 1) try items.append(arena, synth.items[next]);
        if (splitAtom(w, tok)) |name| {
            try items.append(arena, .{ .text = ":", .kind = .colon, .line = tok.line, .start = tok.start, .src_col = srcCol(source, tok.start), .space_before = tok.space_before });
            try items.append(arena, .{ .text = name.text, .kind = name.type, .line = tok.line, .start = name.start, .src_col = srcCol(source, name.start), .space_before = true });
            dropped_gap = false;
            continue;
        }
        try items.append(arena, .{
            .text = source[tok.start..end],
            .kind = kind,
            .line = tok.line,
            .start = tok.start,
            .src_col = srcCol(source, tok.start),
            .space_before = tok.space_before or dropped_gap,
            .in_slice = kind == .dotdot and has(w.slice_dots.items, tok.start),
        });
        dropped_gap = false;
    }
    try items.appendSlice(arena, synth.items[next..]);
    return items.items;
}

/// stable, so parens on the same spot keep the walk's order
fn lessItem(_: void, a: Item, b: Item) bool {
    return a.start < b.start;
}

/// display column, not bytes: `é` is 1 wide, `日` 2, a tab snaps to `diagnostic`'s stops
fn srcCol(source: []const u8, at: usize) u32 {
    const nl = std.mem.lastIndexOfScalar(u8, source[0..at], '\n');
    return @intCast(diagnostic.displayWidth(source[if (nl) |n| n + 1 else 0..at], 0));
}

// -- [lines] -----------------------------------------------------------------

/// group items by original line, stamping blank-line gaps; glued
/// statements then split onto their own lines
fn splitLines(arena: std.mem.Allocator, items: []const Item, cuts: []const usize) ![]Line {
    var lines: std.ArrayList(Line) = .empty;
    var start: usize = 0;
    var end_line: u32 = 0;
    var blanks: u8 = 0;

    for (items, 0..) |it, idx| {
        if (idx > 0 and it.line > end_line) {
            try appendSourceLine(arena, items[start..idx], blanks, cuts, &lines);
            blanks = @intCast(@min(it.line - end_line - 1, max_blanks));
            start = idx;
        }
        end_line = it.line + @as(u32, @intCast(std.mem.count(u8, it.text, "\n")));
    }
    if (items.len > start) try appendSourceLine(arena, items[start..], blanks, cuts, &lines);

    // comment lines borrow the position of the code after them
    const out = lines.items;
    var next_code: ?usize = null;
    var i = out.len;
    while (i > 0) {
        i -= 1;
        if (firstCodeItem(out[i].items)) |it| next_code = it.start;
        out[i].lo = next_code orelse out[i].items[0].start;
    }
    return out;
}

fn appendSourceLine(
    arena: std.mem.Allocator,
    group: []const Item,
    blank: u8,
    cuts: []const usize,
    lines: *std.ArrayList(Line),
) !void {
    // `;`-separated statements keep their line, per the house style
    const semi = for (group) |it| {
        if (!it.trivia and it.kind == .semicolon) break true;
    } else false;

    // statements the walk marked as glued get their own line
    var first: usize = 0;
    if (!semi) for (group, 0..) |it, idx| {
        if (it.trivia or idx == first or !has(cuts, it.start)) continue;
        try lines.append(arena, .{ .items = group[first..idx], .blanks = if (first == 0) blank else 0 });
        first = idx;
    };
    try lines.append(arena, .{ .items = group[first..], .blanks = if (first == 0) blank else 0 });
}

/// a blank line before each statement in `seps`, above the comments that
/// lead into it
fn separateDefs(lines: []Line, seps: []const usize) void {
    var prev_lo: ?usize = null;
    for (lines) |*line| {
        if (prev_lo) |p| if (line.lo != p and has(seps, line.lo)) {
            line.blanks = @max(line.blanks, 1);
        };
        prev_lo = line.lo;
    }
}

/// no blank line right after an opener or right before a closer
fn trimBlanks(lines: []Line) void {
    var prev_last: ?TokenType = null;
    for (lines) |*line| {
        if (line.blanks != 0) {
            const after_opener = if (prev_last) |k| isOpener(k) else false;
            const before_closer = if (firstCodeItem(line.items)) |it| isCloser(it.kind) else false;
            if (after_opener or before_closer) line.blanks = 0;
        }
        if (lastCodeItem(line.items)) |it| prev_last = it.kind;
    }
}

// -- [levels] ----------------------------------------------------------------

/// indent from `do`/`end` + bracket nesting and `do`-less bodies / match arms / `else` (floors)
///
/// a line that was aligned under a token of its statements head line, or
/// under an item after an open bracket that went on, stays under that token
fn assignLevels(arena: std.mem.Allocator, lines: []Line, floors: []Floor, cond_dos: []const usize) FormatError!void {
    var stack: std.ArrayList(Open) = .empty;
    var heads: std.ArrayList(Head) = .empty;
    var prev_kind: ?TokenType = null;

    // `lo` and the line ends only grow, so sweep the floors: by anchor to
    // place them, by start to keep the ones the current line sits in
    std.mem.sort(Floor, floors, {}, anchorFirst);
    const by_start = try arena.alloc(*Floor, floors.len);
    for (by_start, floors) |*p, *f| p.* = f;
    std.mem.sort(*Floor, by_start, {}, startFirst);
    var next_anchor: usize = 0;
    var next_start: usize = 0;
    var inside: std.ArrayList(*Floor) = .empty;

    for (lines, 0..) |*line, li| {
        const slice = line.items;
        const depth = stack.items.len;
        const first_idx = firstCodeIndex(slice);

        // how does the line opens
        const leads = if (first_idx) |fi| switch (slice[fi].kind) {
            .pipe_forward, .kw_and, .kw_or, .kw_orelse, .dot => true,
            // a bare `:atom` is its own statement, `:m(` continues
            .atom => if (firstCodeIndex(slice[fi + 1 ..])) |n|
                slice[fi + 1 + n].kind == .lparen and !slice[fi + 1 + n].space_before
            else
                false,
            else => false,
        } else false;
        const tail = if (prev_kind) |k| isContinuationTail(k) else false;
        const continued = leads or tail;

        // the statement this line belongs to, if it is a continuation
        while (heads.items.len > 0 and heads.items[heads.items.len - 1].depth > depth) _ = heads.pop();
        const head: ?Head = if (heads.items.len > 0 and heads.items[heads.items.len - 1].depth == depth)
            heads.items[heads.items.len - 1]
        else
            null;

        var col: u32 = if (depth > 0) stack.items[depth - 1].col else 0;
        while (next_start < by_start.len and by_start[next_start].start <= line.lo) : (next_start += 1)
            try inside.append(arena, by_start[next_start]);
        var k: usize = 0;
        while (k < inside.items.len) {
            if (inside.items[k].end <= line.lo) {
                _ = inside.swapRemove(k);
                continue;
            }
            if (inside.items[k].col) |fc| col = @max(col, fc);
            k += 1;
        }
        const base_col = col;
        const stmt_col = if (head) |h| h.col else base_col;
        if (continued) col = @max(col, stmt_col + indent_cols);

        // keep an alignment the source had
        if (first_idx) |fi| {
            const f = slice[fi];
            if (!f.synth and !isCloser(f.kind)) {
                var aligned: ?u32 = null;
                if (continued and head != null) aligned = inferCol(lines[head.?.line], head.?.from, f.src_col);
                if (aligned == null and depth > 0) {
                    const o = stack.items[depth - 1];
                    if (o.from) |from| aligned = inferCol(lines[o.line], from, f.src_col);
                }
                if (aligned) |a| col = @max(base_col, a);
            }
        }

        var leading = true;
        // where an opener hangs from: this line, or the line that opened the
        // last thing closed on it (`fn(a,\n     b) do` hangs off the `fn(` line)
        var hang = col;
        for (slice, 0..) |it, idx| {
            if (it.trivia) continue;

            if (isCloser(it.kind)) {
                // the parser guarantees balance
                const o = stack.pop() orelse continue;
                hang = o.col - indent_cols;
                if (leading) col = hang;
                leading = false;
                continue;
            }

            if (isOpener(it.kind)) {
                // a `do` that ends a wrapped condition hangs its body off the
                // statement, even past a `)` closed here (`while (a and\n  b) do`);
                // any other `do` (`|> fn(c) do`) hangs off its own line
                const closed = stack.items.len < depth;
                const from = if ((continued or closed) and stack.items.len <= depth and has(cond_dos, it.start))
                    headCol(heads.items, stack.items.len) orelse stmt_col
                else
                    hang;
                const goes_on = it.kind != .kw_do and firstCodeIndex(slice[idx + 1 ..]) != null;
                try stack.append(arena, .{
                    .col = from + indent_cols,
                    .line = li,
                    .from = if (goes_on) idx + 1 else null,
                });
            }
            leading = false;
        }

        line.col = col;
        if (lastCodeItem(slice)) |it| prev_kind = it.kind;

        if (first_idx != null and !continued) {
            while (heads.items.len > 0 and heads.items[heads.items.len - 1].depth >= depth) _ = heads.pop();
            try heads.append(arena, .{ .depth = depth, .col = col, .line = li, .from = first_idx.? + 1 });
        }

        // place the floors anchored on this line
        const last = slice[slice.len - 1];
        const hi = last.start + last.text.len;
        while (next_anchor < floors.len and floors[next_anchor].anchor < hi) : (next_anchor += 1) {
            const f = &floors[next_anchor];
            if (f.anchor >= line.lo) f.col = col + f.indent;
        }
    }
}

fn anchorFirst(_: void, a: Floor, b: Floor) bool {
    return a.anchor < b.anchor;
}

fn startFirst(_: void, a: *Floor, b: *Floor) bool {
    return a.start < b.start;
}

/// where `anchor` prints the item from `from` on that sat at source column
/// `src_col`; null if none did or the line is too odd to measure
fn inferCol(anchor: Line, from: usize, src_col: u32) ?u32 {
    var col = anchor.col;
    var prev: ?Item = null;
    var prev2: ?Item = null;

    for (anchor.items, 0..) |it, i| {
        if (std.mem.indexOfScalar(u8, it.text, '\n') != null) return null;
        if (prev) |p| col += @intCast(separator(prev2, p, it, nextItem(anchor.items, i)).len);
        if (i >= from and !it.trivia and !it.synth and it.src_col == src_col) return col;

        col += @intCast(diagnostic.displayWidth(it.text, col));
        prev2 = prev;
        prev = it;
    }
    return null;
}

/// col of the statement that started at bracket `depth`, if one did
fn headCol(heads: []const Head, depth: usize) ?u32 {
    var i = heads.len;
    while (i > 0) {
        i -= 1;
        if (heads[i].depth == depth) return heads[i].col;
        if (heads[i].depth < depth) return null;
    }
    return null;
}

fn firstCodeIndex(items: []const Item) ?usize {
    for (items, 0..) |it, i| {
        if (!it.trivia) return i;
    }
    return null;
}

fn firstCodeItem(items: []const Item) ?Item {
    return if (firstCodeIndex(items)) |i| items[i] else null;
}

fn nextItem(items: []const Item, i: usize) ?Item {
    return if (i + 1 < items.len) items[i + 1] else null;
}

fn lastCodeItem(items: []const Item) ?Item {
    var i = items.len;
    while (i > 0) {
        i -= 1;
        if (!items[i].trivia) return items[i];
    }
    return null;
}

// -- [emit] ------------------------------------------------------------------

fn emit(allocator: std.mem.Allocator, lines: []const Line) std.mem.Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    // trailing comments on consecutive lines, lined up once the run ends
    var run: std.ArrayList(Trailing) = .empty;
    defer run.deinit(allocator);

    for (lines) |line| {
        const trailing = isTrailing(line.items);
        if (!trailing or line.blanks > 0) try alignRun(allocator, &out, &run);
        if (out.items.len > 0) try out.appendNTimes(allocator, '\n', @intCast(line.blanks));
        const start = out.items.len;
        try out.appendNTimes(allocator, ' ', @intCast(line.col));

        var prev: ?Item = null;
        var prev2: ?Item = null;
        for (line.items, 0..) |it, i| {
            if (trailing and i == line.items.len - 1) {
                // a line that wraps onto more rows starts a new run
                if (std.mem.indexOfScalar(u8, out.items[start..], '\n') != null) try alignRun(allocator, &out, &run);
                try run.append(allocator, .{ .at = out.items.len, .col = srcCol(out.items, out.items.len) });
            }
            if (prev) |p| try out.appendSlice(allocator, separator(prev2, p, it, nextItem(line.items, i)));
            if (it.trivia or it.kind == .doc_comment) {
                // a multi-line comment keeps its shape: later lines move as far as the first did
                const delta = @as(i64, srcCol(out.items, out.items.len)) - it.src_col;
                if (unspacedLineComment(it)) {
                    try out.appendSlice(allocator, "# ");
                    try appendShifted(allocator, &out, it.text[1..], delta);
                } else try appendShifted(allocator, &out, it.text, delta);
            } else try out.appendSlice(allocator, it.text);
            prev2 = prev;
            prev = it;
        }
        try out.append(allocator, '\n');
    }
    try alignRun(allocator, &out, &run);

    return out.toOwnedSlice(allocator);
}

/// a trailing comment `emit` has written
const Trailing = struct {
    /// offset of the gap before it
    at: usize,
    /// display column its code ends at
    col: u32,
};

/// a one-row comment that ends a line with code on it
fn isTrailing(items: []const Item) bool {
    const last = items[items.len - 1];
    return last.trivia and firstCodeIndex(items) != null and std.mem.indexOfScalar(u8, last.text, '\n') == null;
}

/// pad the comments in `run` out to one column, then empty it
fn alignRun(allocator: std.mem.Allocator, out: *std.ArrayList(u8), run: *std.ArrayList(Trailing)) std.mem.Allocator.Error!void {
    defer run.clearRetainingCapacity();
    var widest: u32 = 0;
    for (run.items) |t| widest = @max(widest, t.col);
    // back to front, so the offsets still to pad stay put
    var i = run.items.len;
    while (i > 0) {
        i -= 1;
        const t = run.items[i];
        @memset(try out.addManyAt(allocator, t.at, widest - t.col), ' ');
    }
}

/// `#note` -> `# note`; `##`, `#----` and a tab after the `#` stay as typed
fn unspacedLineComment(it: Item) bool {
    if (it.kind != .comment or it.text.len < 2) return false;
    return std.ascii.isAlphanumeric(it.text[1]) or it.text[1] >= 0x80;
}

/// `text` with every line after the first moved `delta` columns, never past column 0,
/// and no line ending in whitespace
fn appendShifted(allocator: std.mem.Allocator, out: *std.ArrayList(u8), text: []const u8, delta: i64) !void {
    var rows = std.mem.splitScalar(u8, text, '\n');
    try out.appendSlice(allocator, std.mem.trimEnd(u8, rows.first(), trailing_space));
    while (rows.next()) |full| {
        try out.append(allocator, '\n');
        const row = std.mem.trimEnd(u8, full, trailing_space);
        // shortcut: only leading spaces move, a tab-indented comment line keeps its tabs
        const rest = std.mem.trimStart(u8, row, " ");
        if (rest.len == 0) continue;
        const pad = @max(0, @as(i64, @intCast(row.len - rest.len)) + delta);
        try out.appendNTimes(allocator, ' ', @intCast(pad));
        try out.appendSlice(allocator, rest);
    }
}

// -- [spacing] ---------------------------------------------------------------

fn oneOf(k: TokenType, comptime set: []const TokenType) bool {
    inline for (set) |s| {
        if (k == s) return true;
    }
    return false;
}

/// what goes between `p` and `c`; `prev2` tells unary from binary,
/// `next` is the item after `c` on its line
fn separator(prev2: ?Item, p: Item, c: Item, next: ?Item) []const u8 {
    // trailing comments get two spaces, per the house style; a `## ##` with
    // code after it gets one
    if (c.trivia) return if (next == null) "  " else " ";
    const gap: []const u8 = if (c.space_before) " " else "";

    // unary `-`/`+` hug their operand, but not another sign (`- -1`, not `--1`)
    if (oneOf(p.kind, &.{ .minus, .plus }) and !oneOf(c.kind, &.{ .minus, .plus }) and
        (prev2 == null or !endsExpr(prev2.?.kind))) return "";
    // braces hug what they hold: `{a = 1}`, `{token: string}`, `{}`, `{(x)}`
    if (p.kind == .lsquiggly or c.kind == .rsquiggly) return "";
    // `|` (type unions, match arms) always gets one space each side: `number | :nil`
    if (p.kind == .bar or c.kind == .bar) return " ";
    // `f(x)` is a call, `f (x)` is not (also `f<T>(x)`)
    if (c.kind == .lparen) return gap;
    // `?` hugs a postfix target (`x?:read()`) but spaces in prefix
    // positions (`, ?opts`, `a: ?number`)
    if (c.kind == .huh) return if (oneOf(p.kind, &.{ .lparen, .lbracket }) or endsExpr(p.kind)) "" else " ";
    // `/ < >` keep their gaps: tight in types (`!any/:Fail`, `make<number>`),
    // spaced as operators
    if (oneOf(p.kind, &.{ .slash, .lt, .gt }) or
        oneOf(c.kind, &.{ .slash, .lt, .gt })) return gap;

    // `{a, ..rest}`, `for i in ..5`
    if (c.kind == .dotdot and (p.kind == .comma or p.kind.isKeyword())) return " ";
    if (oneOf(c.kind, &.{ .comma, .semicolon, .rparen, .rbracket, .dot, .dotdot, .colon })) return "";
    if (p.kind == .dotdot) return if (p.in_slice) "" else gap;
    if (oneOf(p.kind, &.{ .lparen, .lbracket, .dot, .huh, .bang })) return "";
    // `f[0]` hugs, `if (` doesnt: a call target is anything that can end an
    // expression, plus the `fn` keyword, but not `end`
    if (c.kind == .lbracket and (p.kind == .kw_fn or (p.kind != .kw_end and endsExpr(p.kind)))) return "";
    // `x:method()`; an atom is only a method when a `(` hugs it, so
    // `if (x == 1) :yes` keeps its space
    const method = if (next) |n| n.kind == .lparen and !n.space_before else false;
    if (c.kind == .atom and method and oneOf(p.kind, &.{ .ident, .number, .string, .rparen, .rbracket, .rsquiggly })) return "";
    return " ";
}

fn isOpener(k: TokenType) bool {
    return oneOf(k, &.{ .lparen, .lbracket, .lsquiggly, .kw_do });
}

/// `end` only counts when it closes a `do` block; `collectItems` turns every
/// other one into an `.ident`
fn isCloser(k: TokenType) bool {
    return oneOf(k, &.{ .rparen, .rbracket, .rsquiggly, .kw_end });
}

/// true when `k` can end an expression, so postfix `?` hugs it
fn endsExpr(k: TokenType) bool {
    return oneOf(k, &.{ .ident, .number, .string, .atom, .attribute, .rparen, .rbracket, .rsquiggly, .kw_end });
}

/// an expression left open at end of line
fn isContinuationTail(k: TokenType) bool {
    if (oneOf(k, &.{
        .kw_and,
        .kw_or,
        .kw_not,
        .kw_band,
        .kw_bor,
        .kw_bxor,
        .kw_shl,
        .kw_shr,
        .kw_orelse,
        .kw_in,
        .kw_when,
    })) return true;
    // punctuation that classifies as an operator but doesnt continue
    if (oneOf(k, &.{
        .attribute,
        .dot,
        .dotdot,
        .comma,
        .semicolon,
        .lparen,
        .rparen,
        .lbracket,
        .rbracket,
        .lsquiggly,
        .rsquiggly,
        .huh,
        .bang,
        .interp_open,
        .interp_close,
    })) return false;
    return k.classify() == .operator;
}
