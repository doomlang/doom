# The DOOM language specification

This document defines the DOOM language, version 0.5. Use it to look up the
exact rule behind something. To learn the language, start with the
[guide](guide.md).

DOOM is not at 1.0, so rules can still change between minor versions. The
[changelog](../CHANGELOG.md) lists what changed, and the
[design decisions](adr/README.md) say why. If the compiler and this document
disagree, one of them has a bug: please [report it](https://github.com/doomlang/doom/issues).
Parts of the design that the compiler does not support yet are listed
[at the end](#planned-features).

## Goals

DOOM is a general-purpose systems language. It borrows its syntax from
TypeScript, ownership from Rust, compile-time code and allocation habits from
Zig, and quick builds from Go. When goals conflict, they rank in this order:

1. Correct programs
2. Behavior you can predict from the source
3. Speed of the finished program
4. Speed of the compiler
5. Convenience

These decisions follow from that and are not expected to change:

- Types are static. Numbers, text, and references never convert on their own.
- There is no garbage collector, no virtual machine, and no required runtime
  for async code.
- Release builds mean the same as debug builds. Checks are not removed.
- There are no classes, no exceptions, no textual macros, and no automatic
  semicolons.
- Allocation is visible in the source or in the documentation of a function.

DOOM looks like TypeScript, but it is not a dialect of it. JavaScript programs
do not run in DOOM.

## Source files

Source files are UTF-8 and end in `.dm`. Each file is a module. A byte
order mark at the start of a file is ignored.

Identifiers consist of ASCII letters, digits, and `_`, and do not start with a
digit. `//` starts a comment that ends with the line. `/* */` comments do not
nest. Whitespace only separates tokens.

These words are reserved:

```text
as break comptime const continue defer dyn else enum export extend extends
extern false for function if implements import interface let match mut null
private readonly return struct true unsafe while
```

`async`, `await`, `from`, `is`, `kernel`, `move`, `of`, and `type` have a meaning in
certain places and are ordinary names elsewhere.

### Literals

| Literal | Examples | Type |
|---|---|---|
| Integer | `42` `1_000_000` `0xFF` `0b1010` `0o755` | what the context expects, or `i32` |
| Floating point | `0.5` `1e9` `2.5e-3` | what the context expects, or `f64` |
| Character | `'a'` `'\n'` | an integer, `u8` by default |
| Text | `"hello"` | `str` |
| Template | `` `${name} is ${age}` `` | `String` |
| C string | `c"hello"` | `*const u8`, ends with a zero byte |
| Others | `true` `false` `null` | |

Escapes are `\n`, `\t`, `\r`, `\0`, `\\`, `\"`, `\'`, `` \` ``, `\$`, `\x41`
up to `\x7F`, and `\u{1F980}`. A template can contain line breaks, other text
cannot. A C string must not contain a zero byte.

A value in a template can have a format after a colon: `` `${name:12}` ``,
`` `${price:>8.2}` ``. It is, in this order, a side (`<` left, `>` right, `^` center),
a width in characters, and a dot with the number of decimal places. Each part can
be left out. Numbers stand on the right without a side, other values on the left.
A width that starts with `0` fills with zeros after the sign. Only `f32` and `f64`
have decimal places. Longer values are not cut.

For an integer, a letter at the end chooses the notation, as in `` `${flags:08b}` ``:
`x` and `X` write hexadecimal digits, `b` binary digits, and `o` octal digits.
Negative numbers show their bits, so `-1 as i8` is `ff`. `c` writes the character with
that number, on the left without a side, and U+FFFD when there is none.

An integer literal that does not fit its type is an error.

## Grammar

`{ }` means any number of times, `[ ]` means optional, and quotes mark tokens.
Lists in parentheses, brackets, and braces accept a comma after the last item.

```ebnf
module       = { import | reexport | declaration | test } ;
import       = "import" ( "{" [ names ] "}" | "*" "as" name ) "from" string ";"
             | "import" "c" string ";" ;
reexport     = "export" ( "{" [ names ] "}" | "*" "as" name ) "from" string ";" ;
names        = name [ "as" name ] { "," name [ "as" name ] } ;
test         = "test" string [ "panics" [ string ] ] block ;

declaration  = { attribute } [ "export" ]
               ( function | struct | enum | interface | extend | alias | global | externBlock ) ;
attribute    = "@" "repr" "(" "\"C\"" ")" | "@" "caller" ;
function     = [ "extern" "\"C\"" ] [ "async" ] [ "unsafe" ] ( "function" | "kernel" ) signature block ;
signature    = name [ typeParams ] "(" [ params ] ")" [ ":" type ] ;
params       = param { "," param } ;
param        = name ":" type [ "=" expression ] ;
typeParams   = "<" typeParam { "," typeParam } ">" ;
typeParam    = name [ "extends" type { "&" type } ] [ "=" type ] | "const" name ":" "usize" ;
struct       = "struct" name [ typeParams ] [ implements ] "{" { field | method } "}" ;
field        = [ "private" ] [ "readonly" ] name ":" type [ "=" expression ] ";" ;
method       = { "private" | "unsafe" | "async" | "@" "caller" } "function" signature ( block | ";" ) ;
enum         = "enum" name [ typeParams ] [ implements ] "{" { variant [ "," ] | method } "}" ;
variant      = name [ "(" [ params ] ")" ] [ "=" expression ] ;
interface    = "interface" name [ typeParams ] "{" { method } "}" ;
extend       = [ "unsafe" ] "extend" [ typeParams ] type [ implements ] "{" { method } "}" ;
implements   = "implements" type { "," type } ;
alias        = "type" name [ typeParams ] "=" type ";" ;
global       = [ "comptime" ] ( "let" | "const" ) name [ ":" type ] "=" expression ";" ;
externBlock  = "extern" "\"C\"" "{" { "function" signature ";" | ( "let" | "const" ) name ":" type ";" } "}" ;

type         = primaryType { "|" "null" } ;
primaryType  = [ name "." ] name [ "<" typeArg { "," typeArg } ">" ]
             | "&" [ "mut" ] primaryType
             | "*" ( "const" | "mut" ) primaryType
             | "[" type ";" expression "]"
             | "[" "]" [ "mut" ] primaryType
             | "(" type "," type { "," type } ")"
             | [ "move" ] [ "once" ] [ "extern" "\"C\"" ] "(" [ type { "," type } ] ")" "=>" type
             | "dyn" primaryType ;
typeArg      = type | integer | "{" expression "}" ;

block        = "{" { statement } [ expression ] "}" ;
statement    = binding ";" | assignment ";" | expression ";" | block | "unsafe" block
             | "if" condition block [ "else" ( block | if ) ]
             | [ name ":" ] ( while | for )
             | "return" [ expression ] ";"
             | ( "break" | "continue" ) [ name ] ";"
             | "defer" statement ;
while        = "while" condition block ;
for          = "for" [ "await" ] "(" ( "const" | "let" ) target "of" expression ")" block
             | "for" "(" [ simple ] ";" [ expression ] ";" [ simple ] ")" block ;
simple       = binding | assignment | expression ;
binding      = [ "comptime" ] ( "let" | "const" ) target [ ":" type ] "=" expression
             | "let" name ":" type ;
target       = name | "_" | "(" target { "," target } ")"
             | "{" [ name [ ":" target ] { "," name [ ":" target ] } [ "," ] ] "}"
             | "[" [ ( target | ".." ) { "," ( target | ".." ) } [ "," ] ] "]" ;
assignment   = expression ( "=" | "+=" | "-=" | "*=" | "/=" | "%=" | "&=" | "|=" | "^=" | "<<=" | ">>=" | "??=" ) expression
             | expression ( "++" | "--" ) ;
condition    = "(" expression ")" ;
is           = expression "is" pattern ;

match        = "match" condition "{" { arm } "}" ;
arm          = pattern [ "if" condition ] "=>" ( block [ "," ] | ( simple | jump | if ) "," ) ;
jump         = "return" [ expression ] | ( "break" | "continue" ) [ name ] ;
pattern      = single { "|" single } ;
single       = "_" | name | literal | literal ( ".." | "..=" ) literal
             | [ name "." ] name [ "(" [ pattern { "," pattern } ] ")" ]
             | "(" pattern { "," pattern } ")"
             | "[" [ element { "," element } [ "," ] ] "]"
             | "{" [ name [ ":" pattern ] { "," name [ ":" pattern ] } [ "," ] ] "}" ;
element      = pattern | ".." [ name ] ;
closure      = [ "async" ] [ "move" ] ( name | "(" [ closureParams ] ")" [ ":" type ] ) "=>" ( block | expression ) ;
asyncBlock   = "async" [ "move" ] block ;
```

Function declarations in an `extern "C"` block can end their
parameters with `...`.

In an expression, `<` after a name starts type arguments when a matching `>`
follows that is itself followed by `(`, `.`, or `{`. Otherwise it is a
comparison. The parser never needs to know what a name means.

### Precedence

From the strongest to the weakest. Operators of one line associate to the left
unless noted.

| Operators | |
|---|---|
| `f(x)` `x.y` `x[i]` `x!` `x?` | postfix |
| `-x` `!x` `~x` `&x` `&mut x` `*x` `await x` | prefix |
| `as` | |
| `*` `/` `%` | |
| `+` `-` | |
| `<<` `>>` | |
| `<` `<=` `>` `>=` `is` | the right side of `is` is a pattern |
| `==` `!=` | |
| `&` | |
| `^` | |
| `\|` | |
| `&&` | |
| `\|\|` | |
| `??` | to the right |
| `a..b` `a..=b` | do not associate |
| `c ? a : b` | to the right |

A range is no condition and no number, so `a..c ? x : y` chooses the end, and
`list[c ? 1 : 2..]` the start of a range in an index.

Assignments, `++`, and `--` are statements and have no value.

## Modules and names

`import { name } from "path";` makes exported names of another module
available. `import * as name` gives access to all of them through one name.

| Path | Module |
|---|---|
| `"./shapes.dm"` `"../shapes.dm"` | a file, relative to the importing one |
| `"std/json"` | the standard library |
| `"pkg/shapes"` `"pkg/shapes/circle"` | a [package](packages.md) |

The ending `.dm` can be left out. Modules can import each other in a circle.

A declaration is visible in its file, and with `export` also in others. Its
order in the file does not matter. Fields and methods marked `private` are
only accessible in the file that declares the type, and `readonly` fields only
change there.

Some names need no import, such as `String`, `Vector`, `Map`, `Option`,
`Result`, `print`, `println`, `assert`, and `panic`.

A variable can have the name of an earlier one, in an inner block or in the same
one, and hides it from there on. Declarations of a module have different names.

## Types

| Types | |
|---|---|
| `i8` `i16` `i32` `i64` `i128` | signed integers, two's complement |
| `u8` `u16` `u32` `u64` `u128` | unsigned integers |
| `isize` `usize` | integers with the size of a pointer |
| `f32` `f64` | IEEE 754 floating point numbers |
| `bool` | `true` or `false` |
| `void` | no value |
| `str` | a borrowed view of UTF-8 text |
| `String` | text that owns its memory |
| `[T; N]` | `N` elements in a row |
| `[]T` `[]mut T` | a view of elements, shared or exclusive |
| `(A, B)` | a tuple, with the members `.0` and `.1` |
| `&T` `&mut T` | a reference, shared or exclusive, never null |
| `*const T` `*mut T` | a raw pointer |
| `T \| null` | `Option<T>`: a value or `null` |
| `(A) => B` | a function that borrows what it uses |
| `move (A) => B` | a function that owns what it uses |
| `&dyn I` | a reference to any type that implements `I` |
| `simd<T, N>` | a vector of numbers |

Types of parameters, results, and fields are always written. Types of
variables, closures, and most type arguments are inferred inside one function.
Inference never crosses the border of a function. An operator that takes a value
out of a result says which one it is: in `const shop: Shop = parseJson(text)?`, `T`
is `Shop`. The same holds for `!`, `??`, `await`, and the methods `expect`, `ok`,
`okOr`, and `mapErr`.

A variable without a written type can leave type arguments open, start with
`null`, or hold a closure whose parameters have no types. Statements after it in the same block then decide:

```typescript
function main(): void {
    let sizes = Vector.new();
    sizes.push(4 as u8);        // Vector<u8>
    let last = null;
    if (sizes.length > 0) { last = sizes[0]; }   // u8 | null
    println(`${sizes.length} ${last!}`);
}
```

The first use that needs a certain type decides, and other uses have to fit. A
number without a suffix leaves the choice to later uses, and is an `i32` or `f64`
if there are none. It is an error if no use decides.

A variable that starts with a plain number is an `i32` or `f64` as well, if that fits all
its uses in the function. If not, the first use that needs a certain type of number
decides: after `let i = 0;`, the condition `i < text.length` makes `i` a `usize`. The same
goes for `for (const i of 0..10)`.

### Numbers

- `+`, `-`, `*`, `/`, `%`, and unary `-` are checked in every build. A result
  that does not fit and a division by zero stop the program with a
  [panic](#panics).
- Shifts move bits, and `<<` drops those that leave the type: `1 << 31` is the
  lowest `i32`, and `2 << 7` as a `u8` is 0. Only the distance is checked. A
  negative one, or one of the width of the type or more, is a panic.
- Integer division rounds toward zero, and `%` has the sign of the left side.
  `>>` on signed integers keeps the sign.
- `wrappingAdd`, `wrappingSub`, `wrappingMul`, `checkedAdd`, `saturatingAdd`,
  and similar methods ask for another result.
- Both sides of an operator have the same type. `as` converts. Between
  integers it panics when the value does not fit. From floating point it
  rounds toward zero, and panics for NaN and values out of range. `truncate`
  keeps the lower bits.
- Floating point follows IEEE 754. Overflow gives infinity.
- `i32.MAX` and `i32.MIN` are the largest and the smallest number of a type. All types
  of numbers have them, also type parameters. For `f32` and `f64`, they are finite.

### Text

`str` and `String` are always valid UTF-8. Lengths and indexes count bytes. An
index gives a `u8`, and a range gives a `str`. Cutting a character in half
panics. A `&String` can be used as a `str`.

### Arrays and slices

`[1, 2, 3]` is an array, and `[0; 64]` repeats a value. An array converts to a
slice where one is expected. `values[a..b]` is a slice without `b`, and
`a..=b` includes it. Every integer type can be an index. An index out of
bounds panics.

### Structs

`Point { x: 1.0, y: 2.0 }` creates a value and names every field once.
Only fields with a default value, declared as in `port: u16 = 80;`, can be left out.
Their value is computed each time, after the others. It sees the names of the module
of the struct, but no other field and nothing around the literal.
`{ name }` is short for `{ name: name }`.

The type before `{` can be left out where a struct is expected: `const point: Point = { x: 1.0,
y: 2.0 };`, `return { x, y };`, and arguments whose parameter names a struct. A `{` at
the start of a statement or after a condition always starts a block. After `=>` and `??`
it starts a struct if `name:`, `name,`, or `...` follows. The struct in
`(x) => ({ x })` needs its parentheses, because `{ x }` is a block that gives `x`.

`Point { ...point, x: 3.0 }` takes the fields that it does not name from another value
of the same type, which comes first. It copies or moves only these fields, so the other
value keeps the rest. A type with a `drop` method does not allow that, and neither does
a type with private fields outside of its module, unless the literal names them.

The compiler chooses the order of
fields in memory unless the struct has `@repr("C")`. Structs have no hidden
fields.

A method whose first parameter is `self` is called on a value:
`point.move(1.0, 2.0)` borrows `point` as the method needs it. Other functions
in a struct are called on the type: `Point.origin()`.

### Enums

A value of an enum is one of its variants, and variants can carry values:
`Circle(radius: f64)`. `Shape.Circle(1.0)` creates one. Variants without values
can have a number, as in `Red = 3`, and convert to integers with `as`.

Where an enum is expected, or an optional value of it, its variants need no name of
the enum: `const shape: Shape = Circle(1.0);`. Variables, functions, and constants
with the same name come first. An argument of a generic function can be such a variant
too: in `return sizes.get(name).cloned().okOr(Missing(name));` the result of the
function names the enum.

Where a function is expected, a variant with values stands for the function that
creates it. `load(path).mapErr(Broken)` means
`load(path).mapErr((reason) => Broken(reason))`, and `sizes.map(Shape.Circle)` makes
circles.

### Missing values

`T | null` is `Option<T>` with the variants `Some` and `None`. A `T` converts to
it. The value inside is not accessible without a check:

- `x ?? other` gives `other` when `x` is null. If `x` holds a reference and `other` is none,
  the value is read: `list.last() ?? 0` copies the number, and `names.first() ?? "none"` and
  `lists.get(key) ?? []` give a view of the text or the items. The same goes for a `&T` in one
  branch of `?:`, `if`, or `match` and a `T` in another. Text and lists also give a view if
  `x` owns them and `other` owns nothing, as in `user.name ?? "nobody"`, unless the context
  asks for a `String` or `Vector`.
- `x ??= value;` stores a value if `x` is null, and only then computes it.
- `x!` panics when `x` is null.
- After a comparison with `null`, a `const` has the type `T` where it cannot be
  null. A `let` does not, since it could change. The same goes for a field such as
  `node.next.name`, if the path starts at a `const` or a parameter and goes through
  no `&mut`, index, or holder from outside the standard library.
- `x.asRef()` and `x.asMut()` give a reference to the value inside. `&x` does it as well
  where a `(&T) | null` or `(&mut T) | null` is expected.
- `==` and `!=` compare an optional value with a plain one or with another optional value,
  also if one of them holds a reference: `tokens.get(0) == Comma`. Two that are null are
  equal.

## Declarations and statements

`const` names a value that never changes. `let` names one that can. `let x: T;`
gets its value later, and the compiler rejects programs that could read it
before. `_` ignores a value.

Conditions have the type `bool`. Expressions are evaluated from left to right,
and `&&`, `||`, `??`, and `?:` skip the side they do not need.

A block ends in a value when its last expression has no semicolon. An `if`
with an `else`, `match`, and `unsafe` blocks give values in the same way, also
where an expression is expected: `const sign = if (x < 0) { "-" } else { "+" };`.

`return`, `break`, or `continue` can stand on the right of `??`, as in
`const port = text.parseU64() ?? return Err("no port");`. So can a block, which
gives a value or leaves.

A `const` or `let` outside of functions exists while the program runs. So does what the
literals in its value borrow, as in `const SIZES: []Size = &[Size { names: &["s"] }];`.
Every thread can use a constant, so its type must be `ThreadSafe`. Functions, `&dyn`
values, and raw pointers can also be constants.

`for (const x of items)` accepts slices, iterators, and types with an
`iterate` method. For a slice, `x` is a reference to the element. `a..b`
counts from `a` up to but not including `b`.

An iterator in a variable that can change, or behind a `&mut`, is not copied, also if it
only consists of numbers and references: `lines.take(2)` and `for (const x of lines)` use
it up. `&mut lines` is an iterator as well. It takes items out of `lines`, and the others
stay there: `(&mut lines).take(2)`. `lines.clone()` makes a copy that goes on by itself.
Ranges such as `0..3` are plain values and are copied.

`for await (const x of source)` is for async code. It calls `nextAsync` of the source
before each round, waits for the future, and ends when the result is null.

`defer` runs a statement when its block ends, for any reason except a panic.
Several run in reverse order.

### Match

`match` compares a value with patterns from top to bottom and takes the first
arm that fits. The arms must cover every value, which the compiler checks. An
arm with a guard does not count toward that.

A name in a pattern is a new variable, unless a constant or variant has that
name. Then it is compared.

`|` separates alternatives, at the top or inside of a pattern. Alternatives can name parts
of the value if each of them has the same names with the same types:

```typescript
enum Shape { Square(side: f64), Cube(side: f64), Circle(radius: f64) }

function width(shape: &Shape): f64 {
    return match (shape) { Square(side) | Cube(side) => *side, Circle(radius) => radius * 2.0 };
}

function main(): void { println(width(&Shape.Cube(2.0))); }
```

The first alternative that matches gives the names. If the guard is not true then, the arm
does not fit, and the other alternatives are not tried. Behind a guard, alternatives cannot
take a part out that is not copied. Match a reference for that.

`[a, b]` matches arrays, slices, and types with an `asSlice` method that have two
elements. One `..` stands for any number of others, and `..rest` names them as a
slice: `[first, ..rest]`, `[.., last]`. The names are references to the elements, as in
loops, so this never moves them out. With a `&mut` they can be changed, but only
elements that are counted from the start can have names together.

### Patterns in conditions

`value is pattern` tells whether a value matches a pattern: `letter is 'a'..='z'`.
Names in the pattern can be used where the condition proves that it matched:

- in the block of an `if`, `while`, or `for`, in the arm after a guard, and in the first
  branch of `?:`,
- on the right of `&&`, as in `shape is Circle(radius) && radius > 2`,
- after `!(value is pattern)`, in the `else` block, and in the code after the statement if
  the first block always leaves: `if (!(shape is Named(name))) { return; }`.

In all other places they do not exist. The rules for moving are those of `match`: a
pattern that names a part which cannot be copied consumes the value, whether it matches
or not. Use `&value is pattern` to only look at it. A pattern that fits every value is
an error.

If a condition gives names to values, its temporary values live until the end of the
statement, for each round of a loop. If the names can be used after the statement, they
live until the end of the block.

`is` is not a reserved word, and other things can have that name.

### Taking values apart

`const (a, b) = pair;` names the parts of a tuple, and `const { x, y } = point;`
the fields of a struct. `{ x: left }` gives a field another name, and a pattern can
stand in place of that name, as in `{ home: { city } }`. Fields that the pattern
does not mention are ignored. The same patterns work in `for (const ... of items)`
and in `match`, where a field can also be compared: `{ x: 0, y } => y`.

`const [first, .., last] = array;` names elements of an array. The pattern has to fit
the length, which is part of the type, and `..` stands for all other elements. Slices
and vectors can have any length, so they need `is` or `match`.

Taking a value apart moves it, and parts without a name are freed. If the value is
a reference, the names are references to its parts. A field cannot move out of a
struct with a `drop` method.

### Errors

`Result<T, E>` is `Ok(value)` or `Err(error)`. `x?` gives the value or returns
the error from the function, whose error type must be the same. If it is
`String`, any error that implements `Display` is converted to text. If it is an
enum and exactly one variant has the type of the error as its only payload, the
error becomes that variant. This needs a struct or an enum other than `String` as
the error, and more than one such variant is an error. `x?` also works on
`T | null` in a function that returns an `Option`.

A function with the result `Result<void, E>` returns `Ok()` when it reaches its
end, and `return;` does the same.

Ignoring a `Result` is an error. `const _ = f();` does it on purpose.

### Panics

A panic prints a message with the file, line, and column to standard error and
ends the program with status 101. It does not unwind: destructors and `defer`
do not run, and no code can catch it. Failures in a function marked `@caller`
report the place of the call.

Calls that use up the stack are a panic with the message `stack overflow` on
Linux, macOS, and Windows. It cannot name a place.

## Functions and closures

Parameters cannot be assigned, and there are no overloads.

The last parameters of a function with a body can have default values, as in
`function open(path: str, limit: usize = 1024)`. A call that leaves out such an
argument computes the value each time, after the other arguments. The value sees
the names of the module of the function, but no other parameter and nothing around
the call. The type of a function does not include default values, so a call of a
variable that holds a function names every argument. Interfaces cannot declare
them.

The name of a function is a value too. If references are expected, it can also take what
they refer to: `names.iterate().map(slug)` works for `function slug(name: str): String`,
although the items are `&String` or `&str`.

A closure `(x) => x + offset` borrows what it uses and allocates nothing. It
cannot outlive what it borrows. `move (x) => x + offset` owns what it uses, in
one heap allocation, and can be returned or stored. `(A) => B & ThreadSafe`
also requires that other threads may call it.

`once (A) => B` is the type of a function that is called at most once. The call uses it
up, like a move. So a `move` closure for it can give away what it owns, for example a
connection that it passes to another function: `run(move () => answer(stream))`. Every
function with the same parameters and result fits, also one that borrows.

`move once (A) => B` also owns what it uses, so it can be returned, stored, and run by
another thread. A `move` function fits there, unless its result could refer to what the
function owns. A `once` function never fits where the function can be called again. `once`
is only special before the parentheses of a function type.

A type parameter that stands for `void` passes nothing: `(T) => U` is then the type
`() => U`.

`main` takes no parameters. It returns `void`, an `i32` that becomes the exit
status, or a `Result`. An error is printed and ends the program with status 1. It can
be an `async` function, which `run` of `std/async` then runs.

## Ownership

Each value has one owner: a variable, a field, or an element. When the owner
goes away, the value is destroyed.

- Assigning or passing a value moves it. The old name cannot be used until it
  gets a new value.
- Numbers, `bool`, `str`, shared references, raw pointers, and types made only
  of those are copied instead. Iterators that can change are not.
- A type with a `drop` method runs it before its fields are destroyed.
- Variables are destroyed in the reverse order of their declaration, and
  temporary values at the end of their statement. If a declaration makes a
  variable that can hold references, the temporary values of its initializer live
  as long as the variable: `const text = lock.lock().asStr();` keeps the
  lock.

`&x` borrows a value and `&mut x` borrows it exclusively. Two rules hold at any
point in a program:

1. A value has any number of shared borrows, or one exclusive borrow.
2. No borrow outlives its value, and a borrowed value is not moved.

A borrow lasts until its last use. Lifetimes are not part of the syntax. For
each function the compiler infers which parameters the result can borrow from,
and checks every call with that. A call through `&dyn` follows the rules of every
type of the program that is used behind that interface. For function types the
compiler assumes every parameter that could.

Where a `&T` or a `[]T` is expected, a `&mut T` or a `[]mut T` is only borrowed for
reading. So `compare(list, list)` works for a `list: &mut List` when `compare` takes two
`&List`, and others can read the list as long as the result is in use.

A closure uses its captured variables like references that it received, one for each.
It cannot store a reference that is one of its arguments in them, and cannot return a
reference to a captured variable that it changes.

If a parameter has the type `&T` and `T` is a type parameter of the function,
an argument that is not a reference is borrowed. That is why `println(list)`
does not need `&`. Other functions need it at the call.

### Holders

A type that implements `Holder<T>` keeps a value and lends it with `get`. `Box`, `Rc`,
`Arc`, `Owned`, and the guard of a `Mutex` do. The compiler calls `get` where the
holder itself does not fit:

- `box.name` and `box.area()` use the field or the method of the value if the
  holder has none of that name. Private fields of the holder do not count
  outside its module. `clone` is never looked up in the value.
- `*box` is the value, and `box[i]` and `box[a..b]` use its items.
- `&box` can be passed as `&T`, and as `&dyn` of an interface that only the
  value implements. If the value can be viewed as `str` or as a slice, so can
  the holder.

To change the value, the compiler calls `getMut` instead, so the holder must be
declared with `let`. `getMut` must have the type `(self: &mut Self) => &mut T`.
That of `Rc` does not, and `Arc` has none, so both share their value only for
reading. A holder in a holder is opened as often as necessary. The value never
leaves its holder this way, because `get` returns a reference.

### Unsafe code

These need an `unsafe` block or function: reading and writing through raw
pointers, calling C, calling `unsafe` functions, and using C variables.
`pointer[n]` is the value `n` places behind `*pointer`. Nothing checks that there
is one, and `n` cannot be negative. `&mut pointer[n] as *mut T` is a pointer to it.
An `unsafe` block turns off no other check. The author is responsible for:

- pointers that are valid, aligned, and point to a value of their type
- the two rules of borrowing, also for memory reached through pointers
- text that is valid UTF-8
- no access to the same memory from two threads when one of them writes,
  except through atomics and locks

A program that breaks one of these has no defined behavior.

## Interfaces and generics

A type implements an interface by naming it: `struct Circle implements Shape`,
or later `extend Circle implements Shape`. Having the same methods is not
enough. Interfaces can give methods a default body. `Self` is the implementing
type.

`function largest<T extends Ordered>(items: []T)` accepts every type that
implements `Ordered`. Several bounds are joined with `&`. Generic code is
compiled for each type it is used with. Type arguments are inferred or
written: `parseJson<Point>(text)`. Numbers without a type take the type that the result
needs, so `larger` returns a `u64` in `const size: u64 = larger(1, 2)`.

Generic code of a program is also checked if nothing calls it. The compiler then
reports what is wrong for every type, such as an unknown name or a missing field of a
known type. What depends on a type parameter is checked when a call decides the type,
and so are the rules of ownership.

A type parameter can also stand for a number: `struct Grid<T, const N: usize>`.
Inside, `N` is a constant of the type `usize`, for example for the length of an
array. As an argument, write an integer literal, the name of a constant or of
another such parameter, or a constant expression in braces, as in
`Grid<i32, { N * 2 }>`. The numbers go up to 2^32 - 1. `Grid<i32, 2>` and
`Grid<i32, 3>` are different types. A number is inferred from the length of an
array, the lanes of a vector, or another type argument, as long as the parameter
stands there on its own and not inside of an expression.

The last type parameters of a struct, enum, alias, or function can have defaults, as
in `struct Counter<T, N = u64>`. A type that leaves out such an argument gets the
default. A call gets it if the arguments of the call do not decide the type, and an
argument that takes its type from its surroundings, such as a plain number, `null`, a
variant without the name of its enum, or a struct literal without a type, gets that of
the default if it fits. A number whose type is still open, as after `let wanted = 2;`,
does too. This also holds behind a reference, as for `value: &Q`. A default can use
the other parameters, also in both directions: with `<T = U, U = T>` either one can
decide the other.

Brackets work on types with these methods: `x[key]` calls `at(key)`, which returns a
reference, and changing the item calls `atMut(key)`. `x[key] = value;` calls
`set(key, value)` if the type has `at` and such a method, so it can add items to a
map.

Types get operators from interfaces of the core library:

| Operator | Interface | Method |
|---|---|---|
| `==` `!=` | `Equal` | `equals` |
| `<` `<=` `>` `>=` | `Ordered` | `compare` |
| `+` `-` `*` `/` `%` | `Add` `Subtract` `Multiply` `Divide` `Remainder` | `add` `subtract` `multiply` `divide` `remainder` |
| `-value` | `Negate` | `negate` |
| `value * factor` and `factor * value` | `Scale<N>` | `scale` |

The methods borrow both sides. `Scale` is for a factor of another type `N`, and
literals adopt it. `a += b` means `a = a + b`. For a `String`, `text += more` appends like
`text.push(more)`. Numbers satisfy these interfaces,
so `T extends Add` accepts them too. The other operators are for built-in types
only.

`&dyn Shape` picks the method while the program runs. Methods with type
parameters, or that take `self` by value, are not available through it.

The compiler writes the methods of `Clone`, `Display`, `Equal`, `Ordered`,
`Hashable`, `ToJson`, and `FromJson` when a type names them without a body.
`Copy` and `ThreadSafe` follow from the parts of a type, and a type that is `Copy` also
counts as `Clone`. `unsafe extend`
promises `ThreadSafe` for a type with raw pointers.

## Threads

Only `ThreadSafe` values can move to or be shared with another thread, so safe
code has no data races. `std/sync` has atomics, locks, and channels. Atomic
operations are sequentially consistent.

## Async functions

`await load()?` waits for a `Result` and then takes its value or returns its error, like
`(await load())?`. For a `Result` with a future inside, `?` comes first.

Calling an `async` function gives a `Future<T>` and runs nothing. `await` runs
a future to its end and lets other tasks run while it waits. It is only
allowed in `async` functions, closures, and blocks, and in tests. Destroying an unfinished future cancels it and
destroys its variables. A finished one is destroyed before the value of `await` is used,
so it borrows nothing any more.

`async { ... }` is a future on the spot, with the type of the value that the block
returns or ends with, as in `async { await load() }`. Inside, `return` and `?` leave the block and not the function around
it. A closure can be async too: `async (id) => await load(id)` is a function that returns
a `Future<T>`, and a type after its parameters is the one of the value: `async (id): Page =>`.

Such a future owns its parameters and borrows the variables around it. With `async move`,
it owns those as well. An `async move` closure can be called many times, and every future
needs values of its own. So each call copies what is `Copy`, and calls `share()` on values
whose type has a method `share(self: &Self): Self`, such as `Rc`, `Arc`, and `Sender`.
Other values are an error, and no async closure can change the variables around it, because
its calls can overlap. An async block only runs once, so it can own and change anything,
and so can an async closure for a `once` function.

The language does not come with an executor. The one in `std/async` runs tasks
on one thread. An async `main` and tests that await use it.

## Compile time

`comptime { }` runs while the program is compiled, and `comptime const`
requires that for its value. All of the language works there except files, the
network, the clock, random numbers, threads, and C. The size of types is that
of the target.

Code that runs for more than 200 million steps, uses more than 256 MiB, or
nests more than 400 calls is an error.

The functions of `std/embed` read files while the program is compiled. Their
argument is a literal with a path that starts at the directory of the source
file. The result is constant, so `comptime` code can use it.

## Vectors

`simd<T, N>` has `N` lanes, a power of two from 2 to 64, of integers up to 64
bits or floating point numbers. Operators work on every lane. Integer lanes
wrap instead of panicking, and cannot be divided. Comparisons give a `Mask`.
The result does not depend on what the processor supports.

## Kernels

A `kernel` is a function whose first parameter is a `usize` index. The other
parameters are numbers, structs of numbers, and slices of them.
`scale.dispatch(count, ...)` calls it for every index below `count` and returns
when all calls are done. They run in any order, on threads or a graphics card.

Kernels cannot use the heap, text, closures, recursion, or global variables.
Checks stay on: a failed one ends the program after the dispatch. Two calls
must not write the same element, except through `Atomic<i32>` and
`Atomic<u32>`. The compiler does not check that. The result is then a wrong
number, never invalid memory.

`+`, `-`, `*`, `/`, and `sqrt` give the same results everywhere, except that
cards may treat numbers near zero as zero. Other functions can differ in their
last digits.

## Calling C

`import c "sqlite3.h";` makes the functions, types, variables, and constants of
a header available as `c.name`. An `extern "C"` block declares them by hand.
`export extern "C" function` makes a function callable from C under its own
name.

- `@repr("C")` gives a struct the layout of C. `extern "C" union` declares a
  union.
- `extern "C" (i32) => i32` is a pointer to a C function.
- Functions with `...` can be called but not written.
- In imported headers, `char` is `u8`, and `long` is `isize`, or `i32` on
  Windows. Structs with bit fields can only be used through pointers. Inline
  functions, `long double`, and thread-local variables are left out.
- A panic never passes through C, since it ends the program.

## Programs without an operating system

With `--freestanding`, a program provides `doom_panic` and its own entry point,
and three allocation functions if it uses the heap. `std/core`, `String`,
`Vector`, and other modules that need no operating system are available. The
[bare metal example](../examples/bare-metal/README.md) shows a complete one.

## Tests

`test "name" { }` declares a test. `doom test` runs it, and other commands
leave it out. A test fails when it panics. It can use `await`.

`test "name" panics "text" { }` passes only when it panics with a message that
contains the text. Without a text, every panic counts. The program ends there, so
nothing after the panic runs and no value is destroyed.

## Planned features

These belong to the design but do not work yet:

| Feature | Today |
|---|---|
| `f16` | use `f32` |
| Allocators as parameters | one allocator for the program, and arenas in `std/arena` |
| Giving fields of an empty variable their values one by one | `let x: T;` gets a complete value |
| Identifiers with letters outside of ASCII | |
