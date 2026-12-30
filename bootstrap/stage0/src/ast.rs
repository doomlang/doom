//! Flat syntax arena shared by every module. Node and list index 0 mean "none".

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum K {
    None,
    // Declarations
    /// a: path symbol, b: list of name/alias symbol pairs, c: namespace symbol, d: 1 for a re-export
    Import,
    /// a: name, b: type parameters, c: parameters, d: extra [result, body, flags, implements]
    Function,
    /// a: name, b: type parameters, c: fields, d: extra [methods, implements, flags]
    Struct,
    /// a: name, b: type parameters, c: variants, d: extra [methods, implements, flags]
    Enum,
    /// a: name, b: type parameters, c: methods, d: extra [0, 0, flags]
    Interface,
    /// a: target type, b: type parameters, c: methods, d: implements
    Extend,
    /// a: name, b: type parameters, c: type, d: flags
    Alias,
    /// a: name, b: type, c: initializer, d: flags
    Global,
    /// a: name text, b: body
    Test,
    /// a: name, b: constraints
    TypeParam,
    /// a: name, b: type
    Param,
    /// a: name, b: type, c: flags
    Field,
    /// a: name, b: payload parameters, c: discriminant
    Variant,
    // Types
    /// a: namespace, b: name, c: arguments
    TyName,
    /// a: inner, b: 1 for mut
    TyRef,
    TyPtr,
    TySlice,
    /// a: inner, b: length expression
    TyArray,
    /// a: elements
    TyTuple,
    /// a: parameter types, b: result, c: 1 for the C ABI
    TyFn,
    /// a: inner
    TyOption,
    /// a: interface type
    TyDyn,
    // Statements
    /// a: statements, b: tail expression
    Block,
    /// a: pattern, b: type, c: initializer, d: 1 for let
    Let,
    Return,
    /// a: condition, b: then, c: else
    If,
    While,
    /// a: init, b: condition, c: update, d: body
    For,
    /// a: pattern, b: iterated expression, c: body
    ForOf,
    Break,
    Continue,
    /// a: deferred statement
    Defer,
    /// a: expression
    Expr,
    /// a: target, b: value, c: operator symbol or 0
    Assign,
    /// a: block
    Unsafe,
    // Expressions
    /// a: low bits, b: high bits, c: 1 for a character
    Int,
    /// a: text
    Float,
    Str,
    CStr,
    /// a: 0 or 1
    Bool,
    Null,
    /// a: symbol
    Name,
    /// a: operator symbol, b: operand
    Unary,
    /// a: operand, b: 1 for mut
    Borrow,
    Deref,
    /// a: operator symbol, b: left, c: right
    Binary,
    /// a: operand, b: type
    Cast,
    /// a: callee, b: arguments, c: type arguments
    Call,
    /// a: base, b: name
    Member,
    /// a: base, b: index
    Index,
    /// a: start, b: end, c: 1 for inclusive
    Range,
    /// a: type, b: initializers
    StructLit,
    /// a: name, b: value
    FieldInit,
    /// a: elements
    Array,
    /// a: value, b: count
    Repeat,
    Tuple,
    /// a: condition, b: yes, c: no
    Ternary,
    /// a: scrutinee, b: arms
    Match,
    /// a: pattern, b: guard, c: body
    Arm,
    /// Postfix `?`
    Try,
    /// Postfix `!`
    Unwrap,
    /// a: parts
    Template,
    /// a: parameters, b: result type, c: body
    Arrow,
    /// a: type used as an expression receiver
    TypeExpr,
    /// a: block or expression
    Comptime,
    // Patterns
    PatWild,
    /// a: name
    PatBind,
    /// a: literal
    PatLit,
    /// a: enum name, b: variant, c: payload patterns
    PatVariant,
    PatTuple,
    PatOr,
}

pub const EXPORT: u32 = 1;
pub const UNSAFE: u32 = 2;
pub const EXTERN_C: u32 = 4;
pub const INTRINSIC: u32 = 8;
pub const MUTABLE: u32 = 16;
pub const COMPTIME: u32 = 32;
pub const PRIVATE: u32 = 64;
pub const READONLY: u32 = 128;
pub const ASYNC: u32 = 256;

#[derive(Clone, Copy, Debug)]
pub struct Node {
    pub kind: K,
    pub start: u32,
    pub end: u32,
    pub a: u32,
    pub b: u32,
    pub c: u32,
    pub d: u32,
}

pub struct Ast {
    pub nodes: Vec<Node>,
    /// Length-prefixed lists and fixed-size records.
    pub extra: Vec<u32>,
}

impl Ast {
    pub fn new() -> Self {
        let none = Node {
            kind: K::None,
            start: 0,
            end: 0,
            a: 0,
            b: 0,
            c: 0,
            d: 0,
        };
        Self {
            nodes: vec![none],
            extra: vec![0],
        }
    }
    pub fn get(&self, id: u32) -> Node {
        self.nodes[id as usize]
    }
    pub fn list(&self, id: u32) -> Vec<u32> {
        let id = id as usize;
        let count = self.extra[id] as usize;
        self.extra[id + 1..id + 1 + count].to_vec()
    }
    pub fn add_list(&mut self, items: &[u32]) -> u32 {
        if items.is_empty() {
            return 0;
        }
        let id = self.extra.len() as u32;
        self.extra.push(items.len() as u32);
        self.extra.extend_from_slice(items);
        id
    }
    pub fn record(&mut self, items: &[u32]) -> u32 {
        let id = self.extra.len() as u32;
        self.extra.extend_from_slice(items);
        id
    }
    pub fn word(&self, id: u32, index: u32) -> u32 {
        self.extra[(id + index) as usize]
    }
}
