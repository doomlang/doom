//! Recursive-descent declarations and statements with precedence-climbing expressions.

use crate::ast::*;
use crate::lexer::*;

pub struct Parser<'a> {
    pub ast: &'a mut Ast,
    pub symbols: &'a mut Symbols,
    pub tokens: Vec<Token>,
    pub at: usize,
}

type Res = Result<u32, Error>;

const RESERVED: &[&str] = &[
    "import",
    "export",
    "function",
    "let",
    "const",
    "comptime",
    "struct",
    "enum",
    "interface",
    "extend",
    "implements",
    "extends",
    "if",
    "else",
    "while",
    "for",
    "match",
    "return",
    "break",
    "continue",
    "defer",
    "unsafe",
    "extern",
    "true",
    "false",
    "null",
    "private",
    "readonly",
    "as",
    "dyn",
    "async",
    "await",
    "kernel",
];

fn precedence(op: &str) -> u32 {
    match op {
        "??" => 1,
        "||" => 2,
        "&&" => 3,
        "|" => 4,
        "^" => 5,
        "&" => 6,
        "==" | "!=" => 7,
        "<" | "<=" | ">" | ">=" => 8,
        "<<" | ">>" => 9,
        "+" | "-" => 10,
        "*" | "/" | "%" => 11,
        _ => 0,
    }
}

impl Parser<'_> {
    fn tok(&self) -> Token {
        self.tokens[self.at]
    }
    fn ahead(&self, count: usize) -> Token {
        self.tokens[(self.at + count).min(self.tokens.len() - 1)]
    }
    fn is_at(&self, count: usize, text: &str) -> bool {
        let token = self.ahead(count);
        matches!(token.tok, Tok::Punct | Tok::Ident)
            && self.symbols.bytes(token.sym) == text.as_bytes()
    }
    fn is(&self, text: &str) -> bool {
        self.is_at(0, text)
    }
    fn bump(&mut self) -> Token {
        let token = self.tok();
        if token.tok != Tok::Eof {
            self.at += 1;
        }
        token
    }
    fn take(&mut self, text: &str) -> bool {
        let found = self.is(text);
        if found {
            self.at += 1;
        }
        found
    }
    fn expect(&mut self, text: &str) -> Result<Token, Error> {
        if self.is(text) {
            return Ok(self.bump());
        }
        fail(self.tok().start, format!("expected '{text}'"))
    }
    /// Consume one `>` and split longer operators that start with it.
    fn close_angle(&mut self) -> Result<(), Error> {
        for (long, rest) in [(">>=", ">="), (">>", ">"), (">=", "=")] {
            if self.is(long) {
                let sym = self.symbols.add(rest.as_bytes());
                let token = &mut self.tokens[self.at];
                token.sym = sym;
                token.start += 1;
                return Ok(());
            }
        }
        self.expect(">").map(|_| ())
    }
    fn ident(&mut self) -> Result<u32, Error> {
        let token = self.tok();
        if token.tok == Tok::Ident && !RESERVED.contains(&self.symbols.text(token.sym)) {
            self.at += 1;
            return Ok(token.sym);
        }
        fail(token.start, "expected an identifier")
    }
    /// Member names may reuse keywords.
    fn member_name(&mut self) -> Res {
        let token = self.tok();
        if token.tok == Tok::Ident {
            self.at += 1;
            return Ok(token.sym);
        }
        fail(token.start, "expected a member name")
    }
    fn add(&mut self, kind: K, start: u32, a: u32, b: u32, c: u32, d: u32) -> u32 {
        let id = self.ast.nodes.len() as u32;
        let end = if self.at == 0 {
            start
        } else {
            self.tokens[self.at - 1].end
        };
        self.ast.nodes.push(Node {
            kind,
            start,
            end,
            a,
            b,
            c,
            d,
        });
        id
    }
    fn list(&mut self, close: &str, mut item: impl FnMut(&mut Self) -> Res) -> Res {
        let mut items = Vec::new();
        while !self.is(close) {
            items.push(item(self)?);
            if !self.take(",") {
                break;
            }
        }
        self.expect(close)?;
        Ok(self.ast.add_list(&items))
    }

    pub fn module(&mut self) -> Result<Vec<u32>, Error> {
        let mut items = Vec::new();
        while self.tok().tok != Tok::Eof {
            self.declaration(&mut items)?;
        }
        Ok(items)
    }

    fn declaration(&mut self, items: &mut Vec<u32>) -> Result<(), Error> {
        let start = self.tok().start;
        if self.take("import") {
            items.push(self.import(start, 0)?);
            return Ok(());
        }
        let mut flags = 0;
        if self.take("export") {
            flags |= EXPORT;
            if self.is("{") {
                items.push(self.import(start, 1)?);
                return Ok(());
            }
        }
        if self.is("test") && self.ahead(1).tok == Tok::Str {
            self.at += 1;
            let name = self.bump().sym;
            let body = self.block()?;
            items.push(self.add(K::Test, start, name, body, 0, 0));
            return Ok(());
        }
        if self.take("comptime") {
            flags |= COMPTIME;
        }
        if self.is("let") || self.is("const") {
            if self.take("let") {
                flags |= MUTABLE;
            } else {
                self.at += 1;
            }
            let name = self.ident()?;
            let ty = if self.take(":") { self.ty()? } else { 0 };
            self.expect("=")?;
            let init = self.expr()?;
            self.expect(";")?;
            items.push(self.add(K::Global, start, name, ty, init, flags));
            return Ok(());
        }
        if self.take("extern") {
            let abi = self.bump();
            flags |= match self.symbols.text(abi.sym) {
                "C" => EXTERN_C,
                "intrinsic" => INTRINSIC,
                _ => return fail(abi.start, "expected \"C\""),
            };
            if self.take("{") {
                while !self.take("}") {
                    let start = self.tok().start;
                    let mut flags = flags;
                    if flags & EXTERN_C != 0 {
                        flags |= UNSAFE;
                    }
                    if self.take("unsafe") {
                        flags |= UNSAFE;
                    }
                    if self.take("function") {
                        items.push(self.function(start, flags, false)?);
                    } else {
                        return fail(start, "expected 'function'");
                    }
                }
                return Ok(());
            }
        }
        if self.take("async") {
            flags |= ASYNC;
        }
        if self.take("unsafe") {
            flags |= UNSAFE;
        }
        if self.take("function") {
            let node = self.function(start, flags, true)?;
            items.push(node);
        } else if self.take("struct") {
            let name = self.ident()?;
            let params = self.type_params()?;
            let implements = self.implements()?;
            self.expect("{")?;
            let (mut fields, mut methods) = (Vec::new(), Vec::new());
            while !self.take("}") {
                let start = self.tok().start;
                let mut flags = 0;
                loop {
                    if self.take("private") {
                        flags |= PRIVATE;
                    } else if self.take("readonly") {
                        flags |= READONLY;
                    } else if self.take("unsafe") {
                        flags |= UNSAFE;
                    } else {
                        break;
                    }
                }
                if self.take("function") {
                    methods.push(self.function(start, flags, true)?);
                } else {
                    let name = self.ident()?;
                    self.expect(":")?;
                    let ty = self.ty()?;
                    self.expect(";")?;
                    fields.push(self.add(K::Field, start, name, ty, flags, 0));
                }
            }
            let fields = self.ast.add_list(&fields);
            let methods = self.ast.add_list(&methods);
            let extra = self.ast.record(&[methods, implements, flags]);
            items.push(self.add(K::Struct, start, name, params, fields, extra));
        } else if self.take("enum") {
            let name = self.ident()?;
            let params = self.type_params()?;
            let implements = self.implements()?;
            self.expect("{")?;
            let (mut variants, mut methods) = (Vec::new(), Vec::new());
            while !self.take("}") {
                let start = self.tok().start;
                if self.is("function") || self.is("private") || self.is("unsafe") {
                    let mut flags = 0;
                    if self.take("private") {
                        flags |= PRIVATE;
                    }
                    if self.take("unsafe") {
                        flags |= UNSAFE;
                    }
                    self.expect("function")?;
                    methods.push(self.function(start, flags, true)?);
                    continue;
                }
                let name = self.ident()?;
                let payload = if self.take("(") {
                    self.list(")", |p| p.param())?
                } else {
                    0
                };
                let value = if self.take("=") { self.expr()? } else { 0 };
                variants.push(self.add(K::Variant, start, name, payload, value, 0));
                if !self.take(",") && !self.is("}") && !self.take(";") {
                    return fail(self.tok().start, "expected ',' after enum variant");
                }
            }
            let variants = self.ast.add_list(&variants);
            let methods = self.ast.add_list(&methods);
            let extra = self.ast.record(&[methods, implements, flags]);
            items.push(self.add(K::Enum, start, name, params, variants, extra));
        } else if self.take("interface") {
            let name = self.ident()?;
            let params = self.type_params()?;
            let methods = self.methods()?;
            let extra = self.ast.record(&[0, 0, flags]);
            items.push(self.add(K::Interface, start, name, params, methods, extra));
        } else if self.take("extend") {
            let params = self.type_params()?;
            let target = self.ty()?;
            let implements = self.implements()?;
            let methods = self.methods()?;
            items.push(self.add(K::Extend, start, target, params, methods, implements));
        } else if self.is("type") && self.ahead(1).tok == Tok::Ident {
            self.at += 1;
            let name = self.ident()?;
            let params = self.type_params()?;
            self.expect("=")?;
            let ty = self.ty()?;
            self.expect(";")?;
            items.push(self.add(K::Alias, start, name, params, ty, flags));
        } else {
            return fail(self.tok().start, "expected a declaration");
        }
        Ok(())
    }

    fn import(&mut self, start: u32, reexport: u32) -> Res {
        let mut names = Vec::new();
        let mut namespace = 0;
        if self.take("*") {
            self.expect("as")?;
            namespace = self.ident()?;
        } else {
            self.expect("{")?;
            while !self.is("}") {
                let name = self.ident()?;
                let alias = if self.take("as") { self.ident()? } else { name };
                names.extend([name, alias]);
                if !self.take(",") {
                    break;
                }
            }
            self.expect("}")?;
        }
        self.expect("from")?;
        let path = self.bump();
        if path.tok != Tok::Str {
            return fail(path.start, "expected a quoted module path");
        }
        let names = self.ast.add_list(&names);
        self.expect(";")?;
        Ok(self.add(K::Import, start, path.sym, names, namespace, reexport))
    }

    fn implements(&mut self) -> Res {
        let mut items = Vec::new();
        if self.take("implements") {
            loop {
                items.push(self.ty_primary()?);
                if !self.take(",") {
                    break;
                }
            }
        }
        Ok(self.ast.add_list(&items))
    }

    fn methods(&mut self) -> Res {
        self.expect("{")?;
        let mut items = Vec::new();
        while !self.take("}") {
            let start = self.tok().start;
            let mut flags = 0;
            if self.take("private") {
                flags |= PRIVATE;
            }
            if self.take("unsafe") {
                flags |= UNSAFE;
            }
            self.expect("function")?;
            items.push(self.function(start, flags, true)?);
        }
        Ok(self.ast.add_list(&items))
    }

    fn type_params(&mut self) -> Res {
        if !self.take("<") {
            return Ok(0);
        }
        let mut items = Vec::new();
        loop {
            let start = self.tok().start;
            let name = self.ident()?;
            let mut bounds = Vec::new();
            if self.take("extends") {
                loop {
                    bounds.push(self.ty_primary()?);
                    if !self.take("&") {
                        break;
                    }
                }
            }
            let bounds = self.ast.add_list(&bounds);
            items.push(self.add(K::TypeParam, start, name, bounds, 0, 0));
            if !self.take(",") {
                break;
            }
        }
        self.close_angle()?;
        Ok(self.ast.add_list(&items))
    }

    fn param(&mut self) -> Res {
        let start = self.tok().start;
        let name = self.ident()?;
        let ty = if self.take(":") { self.ty()? } else { 0 };
        Ok(self.add(K::Param, start, name, ty, 0, 0))
    }

    fn function(&mut self, start: u32, flags: u32, body: bool) -> Res {
        let name = self.member_name()?;
        let params = self.type_params()?;
        self.expect("(")?;
        let args = self.list(")", |p| p.param())?;
        let result = if self.take(":") { self.ty()? } else { 0 };
        let body = if body && self.is("{") {
            self.block()?
        } else {
            self.expect(";")?;
            0
        };
        let extra = self.ast.record(&[result, body, flags]);
        Ok(self.add(K::Function, start, name, params, args, extra))
    }

    pub fn ty(&mut self) -> Res {
        let start = self.tok().start;
        let mut ty = self.ty_primary()?;
        while self.is("|") && self.is_at(1, "null") {
            self.at += 2;
            ty = self.add(K::TyOption, start, ty, 0, 0, 0);
        }
        Ok(ty)
    }

    fn ty_primary(&mut self) -> Res {
        let start = self.tok().start;
        if self.take("&") {
            let exclusive = self.take("mut");
            let inner = self.ty_primary()?;
            return Ok(self.add(K::TyRef, start, inner, exclusive as u32, 0, 0));
        }
        if self.take("*") {
            let exclusive = self.take("mut");
            if !exclusive {
                self.expect("const")?;
            }
            let inner = self.ty_primary()?;
            return Ok(self.add(K::TyPtr, start, inner, exclusive as u32, 0, 0));
        }
        if self.take("[") {
            if self.take("]") {
                let exclusive = self.take("mut");
                let inner = self.ty_primary()?;
                return Ok(self.add(K::TySlice, start, inner, exclusive as u32, 0, 0));
            }
            let inner = self.ty()?;
            self.expect(";")?;
            let length = self.expr()?;
            self.expect("]")?;
            return Ok(self.add(K::TyArray, start, inner, length, 0, 0));
        }
        if self.take("dyn") {
            let inner = self.ty_primary()?;
            return Ok(self.add(K::TyDyn, start, inner, 0, 0, 0));
        }
        let mut c_abi = 0;
        if self.take("extern") {
            self.at += 1;
            c_abi = 1;
        }
        if self.take("(") {
            let items = self.list(")", |p| {
                if p.tok().tok == Tok::Ident && p.is_at(1, ":") {
                    p.at += 2;
                }
                p.ty()
            })?;
            if self.take("=>") {
                let result = self.ty()?;
                return Ok(self.add(K::TyFn, start, items, result, c_abi, 0));
            }
            if self.ast.list(items).len() == 1 {
                return Ok(self.ast.list(items)[0]);
            }
            return Ok(self.add(K::TyTuple, start, items, 0, 0, 0));
        }
        let mut name = self.ident()?;
        let mut namespace = 0;
        if self.is(".") {
            self.at += 1;
            namespace = name;
            name = self.ident()?;
        }
        let args = if self.take("<") { self.type_args()? } else { 0 };
        Ok(self.add(K::TyName, start, namespace, name, args, 0))
    }

    fn type_args(&mut self) -> Res {
        let mut items = vec![self.ty()?];
        while self.take(",") {
            items.push(self.ty()?);
        }
        self.close_angle()?;
        Ok(self.ast.add_list(&items))
    }

    pub fn block(&mut self) -> Res {
        let start = self.expect("{")?.start;
        let mut items = Vec::new();
        let mut tail = 0;
        while !self.is("}") {
            if self.tok().tok == Tok::Eof {
                return fail(self.tok().start, "expected '}'");
            }
            let node = self.statement(true)?;
            let inner = self.ast.get(node);
            if inner.kind == K::Expr && inner.b == 1 {
                tail = inner.a;
                break;
            }
            if self.is("}") && self.yields(node) {
                tail = node;
                break;
            }
            items.push(node);
        }
        self.expect("}")?;
        let items = self.ast.add_list(&items);
        Ok(self.add(K::Block, start, items, tail, 0, 0))
    }

    /// Whether an `if` with an `else` ends in a value.
    fn yields(&self, node: u32) -> bool {
        let n = self.ast.get(node);
        match n.kind {
            K::If => n.c != 0 && (self.yields(n.b) || self.yields(n.c)),
            K::Block => n.b != 0,
            _ => false,
        }
    }

    fn statement(&mut self, in_block: bool) -> Res {
        let start = self.tok().start;
        if self.is("{") {
            return self.block();
        }
        if self.is("unsafe") && self.is_at(1, "{") {
            self.at += 1;
            let body = self.block()?;
            return Ok(self.add(K::Unsafe, start, body, 0, 0, 0));
        }
        if self.is("let") || self.is("const") {
            let node = self.binding()?;
            self.expect(";")?;
            return Ok(node);
        }
        if self.take("if") {
            return self.conditional(start);
        }
        if self.take("while") {
            self.expect("(")?;
            let test = self.expr()?;
            self.expect(")")?;
            let body = self.block()?;
            return Ok(self.add(K::While, start, test, body, 0, 0));
        }
        if self.take("for") {
            return self.for_loop(start);
        }
        if self.take("return") {
            let value = if self.is(";") { 0 } else { self.expr()? };
            self.expect(";")?;
            return Ok(self.add(K::Return, start, value, 0, 0, 0));
        }
        if self.take("break") {
            self.expect(";")?;
            return Ok(self.add(K::Break, start, 0, 0, 0, 0));
        }
        if self.take("continue") {
            self.expect(";")?;
            return Ok(self.add(K::Continue, start, 0, 0, 0, 0));
        }
        if self.take("defer") {
            let body = self.statement(false)?;
            return Ok(self.add(K::Defer, start, body, 0, 0, 0));
        }
        let node = self.simple()?;
        let inner = self.ast.get(node);
        if inner.kind == K::Expr {
            if in_block && self.is("}") {
                self.ast.nodes[node as usize].b = 1;
                return Ok(node);
            }
            if self.ast.get(inner.a).kind == K::Match && !self.is(";") {
                return Ok(node);
            }
        }
        self.expect(";")?;
        Ok(node)
    }

    fn binding(&mut self) -> Res {
        let start = self.tok().start;
        let mutable = self.is("let");
        self.at += 1;
        let pattern = self.binding_pattern()?;
        let ty = if self.take(":") { self.ty()? } else { 0 };
        self.expect("=")?;
        let init = self.expr()?;
        Ok(self.add(K::Let, start, pattern, ty, init, mutable as u32))
    }

    fn binding_pattern(&mut self) -> Res {
        let start = self.tok().start;
        if self.take("(") {
            let items = self.list(")", |p| p.binding_pattern())?;
            return Ok(self.add(K::PatTuple, start, items, 0, 0, 0));
        }
        let name = self.ident()?;
        let kind = if self.symbols.text(name) == "_" {
            K::PatWild
        } else {
            K::PatBind
        };
        Ok(self.add(kind, start, name, 0, 0, 0))
    }

    fn simple(&mut self) -> Res {
        let start = self.tok().start;
        if self.is("let") || self.is("const") {
            return self.binding();
        }
        let target = self.expr()?;
        let token = self.tok();
        if token.tok == Tok::Punct {
            let op = self.symbols.text(token.sym).to_string();
            if op == "=" {
                self.at += 1;
                let value = self.expr()?;
                return Ok(self.add(K::Assign, start, target, value, 0, 0));
            }
            if op == "++" || op == "--" {
                self.at += 1;
                let one = self.add(K::Int, token.start, 1, 0, 0, 0);
                let op = self.symbols.add(&op.as_bytes()[..1]);
                return Ok(self.add(K::Assign, start, target, one, op, 0));
            }
            if op.len() >= 2
                && op.ends_with('=')
                && precedence(&op[..op.len() - 1]) > 3
                && precedence(&op) == 0
            {
                self.at += 1;
                let value = self.expr()?;
                let op = self.symbols.add(&op.as_bytes()[..op.len() - 1]);
                return Ok(self.add(K::Assign, start, target, value, op, 0));
            }
        }
        Ok(self.add(K::Expr, start, target, 0, 0, 0))
    }

    fn conditional(&mut self, start: u32) -> Res {
        self.expect("(")?;
        let test = self.expr()?;
        self.expect(")")?;
        let yes = self.block()?;
        let mut no = 0;
        if self.take("else") {
            let start = self.tok().start;
            no = if self.take("if") {
                self.conditional(start)?
            } else {
                self.block()?
            };
        }
        Ok(self.add(K::If, start, test, yes, no, 0))
    }

    fn for_loop(&mut self, start: u32) -> Res {
        self.expect("(")?;
        if self.is("const") || self.is("let") {
            let save = self.at;
            self.at += 1;
            let pattern = self.binding_pattern()?;
            if self.take("of") {
                let items = self.expr()?;
                self.expect(")")?;
                let body = self.block()?;
                return Ok(self.add(K::ForOf, start, pattern, items, body, 0));
            }
            self.at = save;
        }
        let init = if self.is(";") { 0 } else { self.simple()? };
        self.expect(";")?;
        let test = if self.is(";") { 0 } else { self.expr()? };
        self.expect(";")?;
        let update = if self.is(")") { 0 } else { self.simple()? };
        self.expect(")")?;
        let body = self.block()?;
        Ok(self.add(K::For, start, init, test, update, body))
    }

    pub fn expr(&mut self) -> Res {
        let start = self.tok().start;
        if let Some(node) = self.arrow(start)? {
            return Ok(node);
        }
        let left = self.binary(1)?;
        if self.is("?") {
            self.at += 1;
            let yes = self.expr()?;
            self.expect(":")?;
            let no = self.expr()?;
            return Ok(self.add(K::Ternary, start, left, yes, no, 0));
        }
        if self.is("..") || self.is("..=") {
            let inclusive = self.is("..=") as u32;
            self.at += 1;
            let right = if self.is("]") || self.is(")") {
                0
            } else {
                self.binary(1)?
            };
            return Ok(self.add(K::Range, start, left, right, inclusive, 0));
        }
        Ok(left)
    }

    /// Find the token after the parenthesis matching the current one.
    fn after_parens(&self) -> usize {
        let mut depth = 0;
        let mut ahead = 0;
        loop {
            if self.ahead(ahead).tok == Tok::Eof {
                return ahead;
            }
            if self.is_at(ahead, "(") {
                depth += 1;
            } else if self.is_at(ahead, ")") {
                depth -= 1;
                if depth == 0 {
                    return ahead + 1;
                }
            }
            ahead += 1;
        }
    }

    fn arrow(&mut self, start: u32) -> Result<Option<u32>, Error> {
        let bare = self.tok().tok == Tok::Ident && self.is_at(1, "=>");
        if !bare {
            if !self.is("(") {
                return Ok(None);
            }
            let typed = self.ahead(1).tok == Tok::Ident && self.is_at(2, ":");
            if !typed {
                let after = self.after_parens();
                let empty = self.is_at(1, ")") && self.is_at(after, ":");
                if !self.is_at(after, "=>") && !empty {
                    return Ok(None);
                }
            }
        }
        let params = if bare {
            let param = self.param()?;
            self.ast.add_list(&[param])
        } else {
            self.at += 1;
            self.list(")", |p| p.param())?
        };
        let result = if self.take(":") { self.ty()? } else { 0 };
        self.expect("=>")?;
        let body = if self.is("{") {
            self.block()?
        } else {
            self.expr()?
        };
        Ok(Some(self.add(K::Arrow, start, params, result, body, 0)))
    }

    fn binary(&mut self, min: u32) -> Res {
        let start = self.tok().start;
        let mut left = self.cast()?;
        loop {
            let token = self.tok();
            if token.tok != Tok::Punct {
                break;
            }
            let level = precedence(self.symbols.text(token.sym));
            if level == 0 || level < min {
                break;
            }
            self.at += 1;
            let right = self.binary(level + 1)?;
            left = self.add(K::Binary, start, token.sym, left, right, 0);
        }
        Ok(left)
    }

    fn cast(&mut self) -> Res {
        let start = self.tok().start;
        let mut node = self.unary()?;
        while self.take("as") {
            let ty = self.cast_type()?;
            node = self.add(K::Cast, start, node, ty, 0, 0);
        }
        Ok(node)
    }

    /// In `value as usize < limit` the operator does not start type arguments.
    fn cast_type(&mut self) -> Res {
        if self.tok().tok == Tok::Ident && self.symbols.text(self.ahead(1).sym) == "<" {
            let start = self.tok().start;
            self.at += 1;
            let generic = self.generic_end() != 0;
            self.at -= 1;
            if !generic {
                let name = self.ident()?;
                return Ok(self.add(K::TyName, start, 0, name, 0, 0));
            }
        }
        self.ty_primary()
    }

    fn unary(&mut self) -> Res {
        let start = self.tok().start;
        if self.is("-") || self.is("!") || self.is("~") {
            let op = self.bump().sym;
            let value = self.unary()?;
            return Ok(self.add(K::Unary, start, op, value, 0, 0));
        }
        if self.take("&") {
            let exclusive = self.take("mut");
            let value = self.unary()?;
            return Ok(self.add(K::Borrow, start, value, exclusive as u32, 0, 0));
        }
        if self.take("*") {
            let value = self.unary()?;
            return Ok(self.add(K::Deref, start, value, 0, 0, 0));
        }
        self.postfix()
    }

    /// Skip a balanced type argument list starting at `<`. Returns the offset
    /// of the token after the closing angle, or 0 when it is not one.
    fn generic_end(&self) -> usize {
        let mut depth = 0i32;
        let mut round = 0i32;
        let mut ahead = 0;
        loop {
            let token = self.ahead(ahead);
            match token.tok {
                Tok::Ident | Tok::Int => {}
                Tok::Punct => match self.symbols.text(token.sym) {
                    "<" => depth += 1,
                    ">" => depth -= 1,
                    ">>" => depth -= 2,
                    "(" => round += 1,
                    ")" => {
                        round -= 1;
                        if round < 0 {
                            return 0;
                        }
                    }
                    "[" | "]" | "," | "." | "&" | "*" | "|" | "=>" | ";" => {}
                    _ => return 0,
                },
                _ => return 0,
            }
            ahead += 1;
            if depth <= 0 {
                return if depth == 0 { ahead } else { 0 };
            }
        }
    }

    fn postfix(&mut self) -> Res {
        let start = self.tok().start;
        let mut node = self.primary()?;
        loop {
            if self.is("(") {
                self.at += 1;
                let args = self.list(")", |p| p.expr())?;
                node = self.add(K::Call, start, node, args, 0, 0);
            } else if self.is("<") && matches!(self.ast.get(node).kind, K::Name | K::Member) {
                let end = self.generic_end();
                if end == 0 {
                    break;
                }
                if self.is_at(end, "(") {
                    self.at += 1;
                    let types = self.type_args()?;
                    self.expect("(")?;
                    let args = self.list(")", |p| p.expr())?;
                    node = self.add(K::Call, start, node, args, types, 0);
                } else if self.is_at(end, ".") || self.is_at(end, "{") {
                    self.at += 1;
                    let types = self.type_args()?;
                    let callee = self.ast.get(node);
                    let (namespace, name) = if callee.kind == K::Name {
                        (0, callee.a)
                    } else {
                        (self.ast.get(callee.a).a, callee.b)
                    };
                    let ty = self.add(K::TyName, start, namespace, name, types, 0);
                    node = if self.is("{") {
                        self.struct_literal(start, ty)?
                    } else {
                        self.add(K::TypeExpr, start, ty, 0, 0, 0)
                    };
                } else {
                    break;
                }
            } else if self.is("{") && self.names_type(node) {
                let callee = self.ast.get(node);
                let (namespace, name) = if callee.kind == K::Name {
                    (0, callee.a)
                } else {
                    (self.ast.get(callee.a).a, callee.b)
                };
                let ty = self.add(K::TyName, start, namespace, name, 0, 0);
                node = self.struct_literal(start, ty)?;
            } else if self.take(".") {
                let token = self.tok();
                if !matches!(token.tok, Tok::Ident | Tok::Int) {
                    return fail(token.start, "expected a member name");
                }
                self.at += 1;
                node = self.add(K::Member, start, node, token.sym, 0, 0);
            } else if self.take("[") {
                let index = self.index_operand()?;
                self.expect("]")?;
                node = self.add(K::Index, start, node, index, 0, 0);
            } else if self.is("!") {
                self.at += 1;
                node = self.add(K::Unwrap, start, node, 0, 0, 0);
            } else if self.is("?") && !self.starts_operand(1) {
                self.at += 1;
                node = self.add(K::Try, start, node, 0, 0, 0);
            } else {
                break;
            }
        }
        Ok(node)
    }

    fn names_type(&self, node: u32) -> bool {
        let node = self.ast.get(node);
        node.kind == K::Name || node.kind == K::Member && self.ast.get(node.a).kind == K::Name
    }

    fn index_operand(&mut self) -> Res {
        let start = self.tok().start;
        if self.is("..") || self.is("..=") {
            let inclusive = self.is("..=") as u32;
            self.at += 1;
            let end = if self.is("]") { 0 } else { self.binary(1)? };
            return Ok(self.add(K::Range, start, 0, end, inclusive, 0));
        }
        self.expr()
    }

    fn starts_operand(&self, ahead: usize) -> bool {
        let token = self.ahead(ahead);
        match token.tok {
            Tok::Eof => false,
            Tok::Ident => self.symbols.text(token.sym) != "as",
            Tok::Punct => matches!(
                self.symbols.text(token.sym),
                "(" | "[" | "-" | "!" | "~" | "&" | "*"
            ),
            Tok::TemplateHead | Tok::TemplateTail => token.int == 0,
            _ => true,
        }
    }

    fn struct_literal(&mut self, start: u32, ty: u32) -> Res {
        self.expect("{")?;
        let fields = self.list("}", |p| {
            let start = p.tok().start;
            let name = p.ident()?;
            let value = if p.take(":") {
                p.expr()?
            } else {
                p.add(K::Name, start, name, 0, 0, 0)
            };
            Ok(p.add(K::FieldInit, start, name, value, 0, 0))
        })?;
        Ok(self.add(K::StructLit, start, ty, fields, 0, 0))
    }

    fn primary(&mut self) -> Res {
        let token = self.tok();
        let start = token.start;
        match token.tok {
            Tok::Int => {
                self.at += 1;
                Ok(self.add(
                    K::Int,
                    start,
                    token.int as u32,
                    (token.int >> 32) as u32,
                    0,
                    0,
                ))
            }
            Tok::Char => {
                self.at += 1;
                Ok(self.add(K::Int, start, token.int as u32, 0, 1, 0))
            }
            Tok::Float | Tok::Str | Tok::CStr => {
                self.at += 1;
                let kind = match token.tok {
                    Tok::Float => K::Float,
                    Tok::Str => K::Str,
                    _ => K::CStr,
                };
                Ok(self.add(kind, start, token.sym, 0, 0, 0))
            }
            Tok::TemplateHead | Tok::TemplateTail => {
                let mut parts = Vec::new();
                loop {
                    let chunk = self.bump();
                    if !matches!(chunk.tok, Tok::TemplateHead | Tok::TemplateTail) {
                        return fail(chunk.start, "expected '}' in template literal");
                    }
                    parts.push(self.add(K::Str, chunk.start, chunk.sym, 0, 0, 0));
                    if chunk.tok == Tok::TemplateTail {
                        break;
                    }
                    parts.push(self.expr()?);
                }
                let parts = self.ast.add_list(&parts);
                Ok(self.add(K::Template, start, parts, 0, 0, 0))
            }
            Tok::Ident => {
                if self.take("true") {
                    return Ok(self.add(K::Bool, start, 1, 0, 0, 0));
                }
                if self.take("false") {
                    return Ok(self.add(K::Bool, start, 0, 0, 0, 0));
                }
                if self.take("null") {
                    return Ok(self.add(K::Null, start, 0, 0, 0, 0));
                }
                if self.take("match") {
                    return self.match_expr(start);
                }
                if self.take("comptime") {
                    let body = if self.is("{") {
                        self.block()?
                    } else {
                        self.cast()?
                    };
                    return Ok(self.add(K::Comptime, start, body, 0, 0, 0));
                }
                if self.is("unsafe") && self.is_at(1, "{") {
                    self.at += 1;
                    let body = self.block()?;
                    return Ok(self.add(K::Unsafe, start, body, 0, 0, 0));
                }
                let name = self.ident()?;
                Ok(self.add(K::Name, start, name, 0, 0, 0))
            }
            Tok::Punct => {
                if self.take("(") {
                    let first = self.expr()?;
                    if self.take(")") {
                        return Ok(first);
                    }
                    let mut items = vec![first];
                    while self.take(",") {
                        items.push(self.expr()?);
                    }
                    self.expect(")")?;
                    let items = self.ast.add_list(&items);
                    return Ok(self.add(K::Tuple, start, items, 0, 0, 0));
                }
                if self.take("[") {
                    if self.take("]") {
                        return Ok(self.add(K::Array, start, 0, 0, 0, 0));
                    }
                    let first = self.expr()?;
                    if self.take(";") {
                        let count = self.expr()?;
                        self.expect("]")?;
                        return Ok(self.add(K::Repeat, start, first, count, 0, 0));
                    }
                    let mut items = vec![first];
                    while self.take(",") {
                        if self.is("]") {
                            break;
                        }
                        items.push(self.expr()?);
                    }
                    self.expect("]")?;
                    let items = self.ast.add_list(&items);
                    return Ok(self.add(K::Array, start, items, 0, 0, 0));
                }
                fail(start, "expected an expression")
            }
            Tok::Eof => fail(start, "expected an expression"),
        }
    }

    fn match_expr(&mut self, start: u32) -> Res {
        self.expect("(")?;
        let value = self.expr()?;
        self.expect(")")?;
        self.expect("{")?;
        let mut arms = Vec::new();
        while !self.take("}") {
            let start = self.tok().start;
            let pattern = self.pattern()?;
            let mut guard = 0;
            if self.take("if") {
                self.expect("(")?;
                guard = self.expr()?;
                self.expect(")")?;
            }
            self.expect("=>")?;
            let block = self.is("{");
            let body = if block {
                self.block()?
            } else if self.is("return") || self.is("break") || self.is("continue") {
                let node = self.jump()?;
                let items = self.ast.add_list(&[node]);
                self.add(K::Block, start, items, 0, 0, 0)
            } else {
                let node = self.simple()?;
                let inner = self.ast.get(node);
                if inner.kind == K::Expr {
                    inner.a
                } else {
                    let items = self.ast.add_list(&[node]);
                    self.add(K::Block, start, items, 0, 0, 0)
                }
            };
            arms.push(self.add(K::Arm, start, pattern, guard, body, 0));
            if !self.take(",") && !block && !self.is("}") {
                return fail(self.tok().start, "expected ',' after match arm");
            }
        }
        let arms = self.ast.add_list(&arms);
        Ok(self.add(K::Match, start, value, arms, 0, 0))
    }

    fn jump(&mut self) -> Res {
        let start = self.tok().start;
        if self.take("break") {
            return Ok(self.add(K::Break, start, 0, 0, 0, 0));
        }
        if self.take("continue") {
            return Ok(self.add(K::Continue, start, 0, 0, 0, 0));
        }
        self.expect("return")?;
        let value = if self.is(",") || self.is("}") {
            0
        } else {
            self.expr()?
        };
        Ok(self.add(K::Return, start, value, 0, 0, 0))
    }

    fn pattern(&mut self) -> Res {
        let start = self.tok().start;
        let first = self.pattern_primary()?;
        if !self.is("|") {
            return Ok(first);
        }
        let mut items = vec![first];
        while self.take("|") {
            items.push(self.pattern_primary()?);
        }
        let items = self.ast.add_list(&items);
        Ok(self.add(K::PatOr, start, items, 0, 0, 0))
    }

    fn pattern_primary(&mut self) -> Res {
        let token = self.tok();
        let start = token.start;
        let literal = !matches!(token.tok, Tok::Ident)
            || self.is("true")
            || self.is("false")
            || self.is("null");
        if self.take("(") {
            let items = self.list(")", |p| p.pattern())?;
            return Ok(self.add(K::PatTuple, start, items, 0, 0, 0));
        }
        if literal {
            let mut value = self.unary()?;
            if self.is("..") || self.is("..=") {
                let inclusive = self.is("..=") as u32;
                self.at += 1;
                let end = self.unary()?;
                value = self.add(K::Range, start, value, end, inclusive, 0);
            }
            return Ok(self.add(K::PatLit, start, value, 0, 0, 0));
        }
        let mut name = self.ident()?;
        if self.symbols.text(name) == "_" {
            return Ok(self.add(K::PatWild, start, 0, 0, 0, 0));
        }
        let mut owner = 0;
        if self.take(".") {
            owner = name;
            name = self.ident()?;
        }
        if self.take("(") {
            let items = self.list(")", |p| p.pattern())?;
            return Ok(self.add(K::PatVariant, start, owner, name, items, 0));
        }
        if owner != 0 {
            return Ok(self.add(K::PatVariant, start, owner, name, 0, 0));
        }
        Ok(self.add(K::PatBind, start, name, 0, 0, 0))
    }
}
