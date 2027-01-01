// Node kinds. Comments list the payload in slots a, b, c, and d. Slots that
// hold nodes or lists use 0 for "none".
export enum Kind {
    None,

    // Declarations
    Import,     // path symbol, list of (name, alias, position) triples, namespace symbol, 1 for a re-export or 2 for a C header
    Function,   // name, type parameters, parameters, FunctionInfo record
    Struct,     // name, type parameters, fields, TypeDeclInfo record
    Enum,       // name, type parameters, variants, TypeDeclInfo record
    Interface,  // name, type parameters, methods, flags
    Extend,     // target type, type parameters, methods, implemented interfaces
    Alias,      // name, type parameters, type, flags
    Global,     // name, type, initializer, flags
    Test,       // name text, body, async function around the body if it awaits, 1 + text of an expected panic
    TypeParam,  // name, interface bounds, type of a parameter that is a number, default
    Param,      // name, type, default value
    Field,      // name, type, flags, default value
    Variant,    // name, payload parameters, discriminant

    // Types
    TypeName,      // namespace symbol, name, arguments
    TypeReference, // inner, 1 for mut
    TypePointer,   // inner, 1 for mut
    TypeSlice,     // inner, 1 for mut
    TypeArray,     // inner, length expression
    TypeTuple,     // elements
    TypeFunction,  // parameter types, result, 1 for the C ABI, OWNED and SHAREABLE flags
    TypeOption,    // inner
    TypeDyn,       // interface

    // Statements
    Block,      // statements, tail expression
    Let,        // pattern, type, initializer, 1 for let
    Return,     // value
    If,         // condition, block, else branch
    While,      // condition, block
    For,        // initializer, condition, update, block
    ForOf,      // pattern, iterated expression, block, 1 for `let` + 2 for `await`
    Break,      // label or 0
    Continue,   // label or 0
    Labeled,    // label, loop
    Defer,      // statement
    Evaluate,   // expression, 1 when it ends its block without a semicolon
    Assign,     // target, value, operator token or 0
    Unsafe,     // block

    // Expressions
    Int,        // low bits, high bits, 1 for a character
    Float,      // text symbol
    Str,        // text symbol; in templates also the format of the expression before it
    CStr,       // text symbol
    Bool,       // value
    Null,
    Name,       // symbol, -, -, 1 for `name` instead of `name: name` in a struct
    Unary,      // operand, operator token
    Borrow,     // operand, 1 for mut
    Deref,      // operand
    Binary,     // left, right, operator token
    Cast,       // operand, type
    Call,       // callee, arguments, type arguments
    Member,     // base, name
    Index,      // base, index
    Range,      // start, end, 1 for inclusive
    Position,   // operand of an index, which can have any integer type
    StructLiteral, // type or 0, FieldInit list, value of the other fields
    FieldInit,  // name, value
    Array,      // elements
    Repeat,     // value, count
    Tuple,      // elements
    Ternary,    // condition, yes, no
    Match,      // scrutinee, arms
    Arm,        // pattern, guard, body
    Is,         // value, pattern
    Try,        // operand
    Unwrap,     // operand
    Template,   // alternating text and expressions
    Closure,    // parameters, result type, body, 1 for move
    TypeValue,  // type used as the receiver of a call or variant
    Comptime,   // block or expression
    Await,      // operand
    Async,      // block or expression, 1 as the body of a closure, 1 for move

    // Patterns
    AnyPattern,
    BindPattern,    // name
    LiteralPattern, // literal or range
    VariantPattern, // enum name, variant, payload patterns
    TuplePattern,   // elements
    StructPattern,  // FieldPattern list
    FieldPattern,   // name, pattern
    OrPattern,      // alternatives
    ListPattern,    // elements, at most one of them a RestPattern
    RestPattern,    // pattern for the name of the other elements
}

export struct Node {
    kind: Kind;
    start: u32;
    end: u32;
    a: u32;
    b: u32;
    c: u32;
    d: u32;
}

export const EXPORTED = 1 as u32;
export const UNSAFE = 2 as u32;
export const EXTERN_C = 4 as u32;
export const INTRINSIC = 8 as u32;
export const MUTABLE = 16 as u32;
export const COMPTIME = 32 as u32;
export const PRIVATE = 64 as u32;
export const READONLY = 128 as u32;
export const ASYNC = 256 as u32;
export const KERNEL = 512 as u32;
export const UNION = 1024 as u32;
export const VARIADIC = 2048 as u32;
// Failures are reported where the function was called.
export const CALLER = 4096 as u32;

// How a template shows a value: the side it stands on, whether zeros fill the
// space, and whether there is a format at all.
export const ALIGN_LEFT = 1 as u32;
export const ALIGN_RIGHT = 2 as u32;
export const ALIGN_CENTER = 3 as u32;
export const FILL_ZERO = 4 as u32;
// The bits above hold how an integer is written, 1 for `x` to 5 for `c`.
export const NOTATION = 3 as u32;

// Fixed records stored in the list buffer.
export struct FunctionInfo {
    result: u32;
    body: u32;
    flags: u32;
}

export struct TypeDeclInfo {
    methods: u32;
    interfaces: u32;
    flags: u32;
}

// Every module shares one arena. Lists are length-prefixed runs of words.
export struct Ast {
    nodes: Vector<Node>;
    words: Vector<u32>;

    function new(): Ast {
        let nodes = Vector<Node>.new();
        nodes.push(Node { kind: Kind.None, start: 0, end: 0, a: 0, b: 0, c: 0, d: 0 });
        let words = Vector<u32>.new();
        words.push(0);
        return Ast { nodes: nodes, words: words };
    }

    function get(self: &Ast, id: u32): Node {
        return self.nodes[id as usize];
    }

    function count(self: &Ast, list: u32): u32 {
        return self.words[list as usize];
    }

    function item(self: &Ast, list: u32, index: u32): u32 {
        return self.words[(list + 1 + index) as usize];
    }

    // Copy the items of a list.
    function itemsOf(self: &Ast, list: u32): Vector<u32> {
        let items = Vector<u32>.new();
        for (const i of 0..self.count(list)) { items.push(self.item(list, i)); }
        return items;
    }

    function add(self: &mut Ast, node: Node): u32 {
        self.nodes.push(node);
        return self.nodes.length as u32 - 1;
    }

    function addList(self: &mut Ast, items: []u32): u32 {
        if (items.length == 0) { return 0; }
        const id = self.words.length as u32;
        self.words.push(items.length as u32);
        self.words.append(items);
        return id;
    }

    function addRecord(self: &mut Ast, first: u32, second: u32, third: u32): u32 {
        const id = self.words.length as u32;
        self.words.push(first);
        self.words.push(second);
        self.words.push(third);
        return id;
    }

    function functionInfo(self: &Ast, node: Node): FunctionInfo {
        const at = node.d as usize;
        return FunctionInfo { result: self.words[at], body: self.words[at + 1], flags: self.words[at + 2] };
    }

    function typeInfo(self: &Ast, node: Node): TypeDeclInfo {
        const at = node.d as usize;
        return TypeDeclInfo { methods: self.words[at], interfaces: self.words[at + 1], flags: self.words[at + 2] };
    }
}
