import { replace } from "std/memory";
import { Failure, Tok, Token, isContextual, lex } from "./lexer.dm";
import { Sources } from "./source.dm";
import { EMPTY, FUTURE, IS, MOVE, ONCE_NAME, SELF, SELF_TYPE, SOME, Symbols, THREAD_SAFE, UNDERSCORE, VOID_NAME } from "./symbols.dm";
import { ONCE, OWNED, SHAREABLE } from "./types.dm";
import {
    ASYNC, Ast, CALLER, COMPTIME, EXPORTED, EXTERN_C, INTRINSIC, KERNEL, Kind, MUTABLE, Node, PRIVATE, READONLY, UNION,
    UNSAFE, VARIADIC, ALIGN_CENTER, ALIGN_LEFT, ALIGN_RIGHT, FILL_ZERO, NOTATION,
} from "./ast.dm";

type Parsed = Result<u32, Failure>;

const MAX_DEPTH: u32 = 200;

function precedence(kind: Tok): u32 {
    return match (kind) {
        QuestionQuestion => 1,
        PipePipe => 2,
        AmpAmp => 3,
        Pipe => 4,
        Caret => 5,
        Amp => 6,
        EqualEqual | BangEqual => 7,
        Less | LessEqual | Greater | GreaterEqual => 8,
        LessLess | GreaterGreater => 9,
        Plus | Minus => 10,
        Star | Slash | Percent => 11,
        _ => 0,
    };
}

// The binary operator of a compound assignment.
function compound(kind: Tok): Tok {
    return match (kind) {
        PlusEqual | PlusPlus => Tok.Plus,
        MinusEqual | MinusMinus => Tok.Minus,
        StarEqual => Tok.Star,
        SlashEqual => Tok.Slash,
        PercentEqual => Tok.Percent,
        AmpEqual => Tok.Amp,
        PipeEqual => Tok.Pipe,
        CaretEqual => Tok.Caret,
        LessLessEqual => Tok.LessLess,
        GreaterGreaterEqual => Tok.GreaterGreater,
        QuestionQuestionEqual => Tok.QuestionQuestion,
        _ => Tok.None,
    };
}

// What to write instead of words that start statements in other languages.
const HABITS = [
    ("var", "use 'let' or 'const'"), ("mut", "use 'let' for a variable that changes"), ("fn", "use 'function'"), ("func", "use 'function'"),
    ("def", "use 'function'"), ("class", "use 'struct', and 'interface' for common methods"), ("impl", "use 'extend', or write methods inside the struct"),
    ("trait", "use 'interface'"), ("pub", "use 'export'"), ("use", "use 'import { name } from \"std/module\";'"), ("elif", "use 'else if'"),
    ("throw", "return an error with 'return Err(...);'"), ("try", "errors are values: pass them on with '?' or use 'match'"),
    ("do", "use 'while (true)' and 'break'"), ("loop", "use 'while (true)'"), ("switch", "use 'match'"),
    ("new", "call a function of the type, such as 'Map.new()'"), ("delete", "values are freed when their owner ends"),
    ("static", "declare constants outside of functions"), ("public", "use 'export', everything else is private to the file"),
];

struct Parser {
    ast: &mut Ast;
    sources: &mut Sources;
    symbols: &mut Symbols;
    tokens: Vector<Token>;
    at: usize;
    depth: u32;
    // Whether the last parameter list ended with "...".
    variadic: bool;
    // Whether the type being read is the result of a closure.
    beforeArrow: bool;
    // The next expression stands between `?` and `:`.
    isChoice: bool;
    // How many times `await` occurred.
    awaits: u32;

    function kind(self: &Parser): Tok {
        return self.tokens[self.at].kind;
    }

    function start(self: &Parser): u32 {
        return self.tokens[self.at].start;
    }

    function ahead(self: &Parser, count: usize): Tok {
        return self.tokens[(self.at + count).min(self.tokens.length - 1)].kind;
    }

    function bump(self: &mut Parser): Token {
        const token = self.tokens[self.at];
        if (token.kind != Tok.Eof) { self.at += 1; }
        return token;
    }

    function take(self: &mut Parser, kind: Tok): bool {
        if (self.kind() != kind) { return false; }
        self.at += 1;
        return true;
    }

    function fail(self: &mut Parser, message: str): Failure {
        const token = self.tokens[self.at];
        self.sources.error(token.start, token.end, String.from(message));
        return Failure {};
    }

    function expect(self: &mut Parser, kind: Tok): Result<Token, Failure> {
        if (self.kind() == kind) { return Ok(self.bump()); }
        // A missing semicolon is clearest at the end of the previous token.
        if (kind == Tok.Semicolon && self.at > 0) {
            if (self.kind() == Tok.LeftBrace && self.tokens[self.at - 1].kind == Tok.RightParen) { self.habitBefore()?; }
            const end = self.tokens[self.at - 1].end;
            self.sources.error(end, end + 1, String.from("expected ';'"));
            return Err(Failure {});
        }
        const found = self.kind();
        const message = `expected '${kind.text()}', found '${found.text()}'`;
        return Err(self.fail(&message));
    }

    // Explain a word of another language at the current position.
    function habit(self: &mut Parser): Result<void, Failure> {
        if (self.kind() != Tok.Ident || self.ahead(1) != Tok.Ident && self.ahead(1) != Tok.LeftBrace) { return Ok(); }
        const word = self.symbols.text(self.tokens[self.at].symbol).toString();
        for (const (name, advice) of &HABITS) { if (*name == word) { return Err(self.fail(&`unknown word '${word}', ${advice}`)); } }
        return Ok();
    }

    // The same for `switch (value) {`, seen from the brace.
    private function habitBefore(self: &mut Parser): Result<void, Failure> {
        let at = self.at - 1;
        let open = 1;
        while (at > 1 && open > 0) {
            at -= 1;
            if (self.tokens[at].kind == Tok.RightParen) { open += 1; }
            if (self.tokens[at].kind == Tok.LeftParen) { open -= 1; }
        }
        const token = self.tokens[at.max(1) - 1];
        if (token.kind != Tok.Ident || self.symbols.text(token.symbol) != "switch") { return Ok(); }
        self.at = at - 1;
        return Err(self.fail("unknown word 'switch', use 'match'"));
    }

    // Consume one '>' and split longer operators that start with it.
    function closeAngle(self: &mut Parser): Result<void, Failure> {
        const rest = match (self.kind()) {
            GreaterGreaterEqual => Tok.GreaterEqual,
            GreaterGreater => Tok.Greater,
            GreaterEqual => Tok.Equal,
            _ => Tok.None,
        };
        if (rest == Tok.None) {
            self.expect(Tok.Greater)?;
            return Ok();
        }
        const at = self.at;
        self.tokens[at].kind = rest;
        self.tokens[at].start += 1;
        return Ok();
    }

    // Consume one '&' where an operand starts. '&&' borrows twice there.
    private function borrows(self: &mut Parser): bool {
        if (self.kind() != Tok.AmpAmp) { return self.take(Tok.Amp); }
        const at = self.at;
        self.tokens[at].kind = Tok.Amp;
        self.tokens[at].start += 1;
        return true;
    }

    function ident(self: &mut Parser): Parsed {
        const kind = self.kind();
        if (kind == Tok.Ident || isContextual(kind)) { return Ok(self.bump().symbol); }
        const isMut = kind == Tok.Mut && self.at > 0 && self.tokens[self.at - 1].kind == Tok.Let;
        if (!isMut && kind >= Tok.Import && kind <= Tok.Mut) {
            return Err(self.fail(&`'${kind.text()}' is a word of the language, choose another name`));
        }
        return Err(self.fail(isMut ? "'let' variables can always change, remove 'mut'" : "expected an identifier"));
    }

    // Member names may reuse keywords.
    function memberName(self: &mut Parser): Parsed {
        const token = self.tokens[self.at];
        if (token.kind != Tok.Ident && (token.kind < Tok.Import || token.kind > Tok.Mut)) {
            return Err(self.fail("expected a name"));
        }
        self.at += 1;
        return Ok(token.symbol);
    }

    function isName(self: &Parser, ahead: usize): bool {
        const kind = self.ahead(ahead);
        return kind == Tok.Ident || isContextual(kind);
    }

    function add(self: &mut Parser, kind: Kind, start: u32, a: u32, b: u32, c: u32, d: u32): u32 {
        const end = self.at == 0 ? start : self.tokens[self.at - 1].end;
        return self.ast.add(Node { kind: kind, start: start, end: end.max(start), a: a, b: b, c: c, d: d });
    }

    function enter(self: &mut Parser): Result<void, Failure> {
        self.depth += 1;
        if (self.depth > MAX_DEPTH) { return Err(self.fail("code is nested too deeply")); }
        return Ok();
    }

    // Declarations

    function module(self: &mut Parser): Vector<u32> {
        let items = Vector<u32>.new();
        while (self.kind() != Tok.Eof) {
            const before = self.at;
            self.depth = 0;
            if (self.declaration(&mut items).isErr()) {
                if (self.at == before) { self.at += 1; }
                self.recover();
            }
        }
        return items;
    }

    // Skip to a token that plausibly starts a declaration.
    function recover(self: &mut Parser): void {
        while (true) {
            const token = self.tokens[self.at];
            const starts = match (token.kind) {
                Eof => true,
                Import | Export | Function | Struct | Enum | Interface | Extend | Extern => {
                    // Declarations start a line in the first column.
                    const at = self.sources.locate(token.start);
                    at.column == 1
                },
                _ => false,
            };
            if (starts) { return; }
            self.at += 1;
        }
    }

    function declaration(self: &mut Parser, items: &mut Vector<u32>): Result<void, Failure> {
        const start = self.start();
        if (self.take(Tok.Import)) {
            items.push(self.import(start, 0)?);
            return Ok();
        }
        let flags = self.attributes()?;
        const isLayout = (flags & EXTERN_C) != 0;
        if (self.take(Tok.Export)) {
            flags |= EXPORTED;
            if (self.kind() == Tok.LeftBrace) {
                items.push(self.import(start, 1)?);
                return Ok();
            }
        }
        const token = self.tokens[self.at];
        if (token.kind == Tok.Ident && self.ahead(1) == Tok.Str && self.symbols.text(token.symbol) == "test") {
            self.at += 1;
            const name = self.bump().symbol;
            let panics: u32 = 0;
            if (self.kind() == Tok.Ident && self.symbols.text(self.tokens[self.at].symbol) == "panics") {
                self.at += 1;
                panics = (self.kind() == Tok.Str ? self.bump().symbol : EMPTY) + 1;
            }
            const awaits = self.awaits;
            const body = self.block()?;
            let call: u32 = 0;
            if (self.awaits != awaits) {
                const result = self.futureOf(0, start);
                const record = self.ast.addRecord(result, body, ASYNC);
                call = self.add(Kind.Function, start, name, 0, 0, record);
            }
            items.push(self.add(Kind.Test, start, name, body, call, panics));
            return Ok();
        }
        if (self.take(Tok.Comptime)) { flags |= COMPTIME; }
        const binding = self.kind();
        if (binding == Tok.Let || binding == Tok.Const) {
            self.at += 1;
            if (binding == Tok.Let) { flags |= MUTABLE; }
            const name = self.ident()?;
            const ty = self.take(Tok.Colon) ? self.type()? : 0;
            self.expect(Tok.Equal)?;
            const value = self.expression()?;
            self.expect(Tok.Semicolon)?;
            items.push(self.add(Kind.Global, start, name, ty, value, flags));
            return Ok();
        }
        if (self.take(Tok.Extern)) {
            const abi = self.expect(Tok.Str)?;
            const text = self.symbols.text(abi.symbol);
            if (text == "C") {
                flags |= EXTERN_C;
            } else if (text == "intrinsic") {
                flags |= INTRINSIC;
            } else {
                self.at -= 1;
                return Err(self.fail("only the C ABI is supported"));
            }
            if (text == "C" && self.isWord("union") && self.ahead(1) == Tok.Ident) {
                items.push(self.structure(start, flags | UNION)?);
                return Ok();
            }
            if (self.take(Tok.LeftBrace)) {
                while (!self.take(Tok.RightBrace)) {
                    const start = self.start();
                    let own = flags;
                    const isVariable = self.kind() == Tok.Let || self.kind() == Tok.Const;
                    if (isVariable && (flags & EXTERN_C) != 0) {
                        if (self.bump().kind == Tok.Let) { own |= MUTABLE; }
                        const name = self.ident()?;
                        self.expect(Tok.Colon)?;
                        const type = self.type()?;
                        self.expect(Tok.Semicolon)?;
                        items.push(self.add(Kind.Global, start, name, type, 0, own));
                        continue;
                    }
                    if (self.take(Tok.Unsafe) || (flags & EXTERN_C) != 0) { own |= UNSAFE; }
                    self.expect(Tok.Function)?;
                    items.push(self.function(start, own, false)?);
                }
                return Ok();
            }
        }
        if (self.kind() == Tok.Async && self.ahead(1) != Tok.Colon) {
            self.at += 1;
            flags |= ASYNC;
        }
        if (self.take(Tok.Unsafe)) { flags |= UNSAFE; }
        if (isLayout && self.kind() != Tok.Struct) { return Err(self.fail("'@repr' describes structs only")); }
        if ((flags & CALLER) != 0 && self.kind() != Tok.Function) { return Err(self.fail("'@caller' describes functions only")); }
        const node = match (self.kind()) {
            Function => {
                self.at += 1;
                self.function(start, flags, true)?
            },
            Kernel => {
                self.at += 1;
                self.function(start, flags | KERNEL, true)?
            },
            Struct => self.structure(start, flags)?,
            Enum => self.enumeration(start, flags)?,
            Interface => {
                self.at += 1;
                const name = self.ident()?;
                const params = self.typeParams()?;
                self.withoutDefaults(params);
                const methods = self.methods()?;
                for (const i of 0..self.ast.count(methods)) {
                    const list = self.ast.get(self.ast.item(methods, i)).c;
                    for (const p of 0..self.ast.count(list)) {
                        const value = self.ast.get(self.ast.item(list, p)).c;
                        if (value == 0) { continue; }
                        const at = self.ast.get(value);
                        self.sources.error(at.start, at.end, String.from("parameters of interfaces have no default values"));
                    }
                }
                self.add(Kind.Interface, start, name, params, methods, flags)
            },
            Extend => {
                self.at += 1;
                const params = self.typeParams()?;
                self.withoutDefaults(params);
                const target = self.type()?;
                const interfaces = self.implements()?;
                for (const i of 0..self.ast.count(interfaces)) {
                    const promise = self.ast.get(self.ast.item(interfaces, i)).b == THREAD_SAFE;
                    if (promise && (flags & UNSAFE) == 0) {
                        return Err(self.fail("write 'unsafe extend' to promise that a type is ThreadSafe"));
                    }
                }
                const methods = self.methods()?;
                self.add(Kind.Extend, start, target, params, methods, interfaces)
            },
            Type => {
                self.at += 1;
                const name = self.ident()?;
                const params = self.typeParams()?;
                self.expect(Tok.Equal)?;
                const ty = self.type()?;
                self.expect(Tok.Semicolon)?;
                self.add(Kind.Alias, start, name, params, ty, flags)
            },
            _ => {
                self.habit()?;
                return Err(self.fail("expected a declaration"));
            },
        };
        items.push(node);
        return Ok();
    }

    // `@repr("C")` guarantees the field order and padding of C, which is also
    // what `extern "C" struct` means. `@caller` makes failures inside of a
    // function appear at its call.
    private function attributes(self: &mut Parser): Parsed {
        let flags: u32 = 0;
        while (self.take(Tok.At)) {
            if (self.isWord("caller")) {
                self.at += 1;
                flags |= CALLER;
                continue;
            }
            if (self.isWord("derive")) { return Err(self.fail(&self.wrongDerive())); }
            if (!self.isWord("repr")) { return Err(self.fail("unknown attribute, '@repr' and '@caller' are supported")); }
            self.at += 1;
            self.expect(Tok.LeftParen)?;
            const layout = self.expect(Tok.Str)?;
            if (self.symbols.text(layout.symbol) != "C") {
                self.at -= 1;
                return Err(self.fail("only the C layout is supported"));
            }
            self.expect(Tok.RightParen)?;
            flags |= EXTERN_C;
        }
        return Ok(flags);
    }

    // `@derive(Clone)` and `#[derive(Clone)]` come from Rust.
    private function wrongDerive(self: &Parser): String {
        let names = Vector<str>.new();
        let at = self.at + 1;
        while (at < self.tokens.length && self.tokens[at].kind != Tok.RightParen) {
            if (self.tokens[at].kind == Tok.Ident) { names.push(self.symbols.text(self.tokens[at].symbol)); }
            at += 1;
        }
        const list = names.isEmpty() ? "Clone".toString() : names.join(", ");
        return `name the interfaces at the type, as in 'struct Item implements ${list}'`;
    }

    private function isWord(self: &Parser, word: str): bool {
        const token = self.tokens[self.at];
        return token.kind == Tok.Ident && self.symbols.text(token.symbol) == word;
    }

    function import(self: &mut Parser, start: u32, reexport: u32): Parsed {
        let names = Vector<u32>.new();
        let namespace: u32 = 0;
        if (self.isWord("c") && self.ahead(1) == Tok.Str) {
            // `import c "stdio.h";` makes the declarations of a C header
            // available as members of `c`.
            namespace = self.bump().symbol;
            const path = self.bump();
            const node = self.add(Kind.Import, path.start, path.symbol, 0, namespace, 2);
            self.expect(Tok.Semicolon)?;
            return Ok(node);
        }
        if (self.take(Tok.Star)) {
            self.expect(Tok.As)?;
            namespace = self.ident()?;
        } else {
            self.expect(Tok.LeftBrace)?;
            while (self.kind() != Tok.RightBrace) {
                const position = self.start();
                const name = self.ident()?;
                names.push(name);
                names.push(self.take(Tok.As) ? self.ident()? : name);
                names.push(position);
                if (!self.take(Tok.Comma)) { break; }
            }
            self.expect(Tok.RightBrace)?;
        }
        self.expect(Tok.From)?;
        const path = self.expect(Tok.Str)?;
        const node = self.add(Kind.Import, path.start, path.symbol, self.ast.addList(&names), namespace, reexport);
        self.expect(Tok.Semicolon)?;
        return Ok(node);
    }

    function structure(self: &mut Parser, start: u32, flags: u32): Parsed {
        self.at += 1;
        const name = self.ident()?;
        const params = self.typeParams()?;
        const interfaces = self.implements()?;
        self.expect(Tok.LeftBrace)?;
        let fields = Vector<u32>.new();
        let methods = Vector<u32>.new();
        while (!self.take(Tok.RightBrace)) {
            const start = self.start();
            const flags = self.modifiers()?;
            if (self.take(Tok.Function)) {
                methods.push(self.function(start, flags, true)?);
                continue;
            }
            if (self.ahead(1) != Tok.Colon) { self.wrongMethod()?; }
            const position = self.start();
            const name = self.ident()?;
            self.expect(Tok.Colon)?;
            const ty = self.type()?;
            const value = self.take(Tok.Equal) ? self.expression()? : 0;
            const isLast = self.kind() == Tok.RightBrace;
            if (isLast || self.kind() == Tok.Comma) {
                // Go on after the message, the fields themselves are clear.
                const end = self.tokens[self.at - 1].end;
                self.sources.error(end, end + 1, String.from("expected ';' after a field"));
                self.sources.suggest(end, end, isLast ? end : self.tokens[self.at].end, `;`);
                if (!isLast) { self.at += 1; }
            } else {
                self.expect(Tok.Semicolon)?;
            }
            fields.push(self.add(Kind.Field, position, name, ty, flags, value));
        }
        self.distinct(&fields);
        const fieldList = self.ast.addList(&fields);
        const methodList = self.ast.addList(&methods);
        const record = self.ast.addRecord(methodList, interfaces, flags);
        return Ok(self.add(Kind.Struct, start, name, params, fieldList, record));
    }

    function enumeration(self: &mut Parser, start: u32, flags: u32): Parsed {
        self.at += 1;
        const name = self.ident()?;
        const params = self.typeParams()?;
        const interfaces = self.implements()?;
        self.expect(Tok.LeftBrace)?;
        let variants = Vector<u32>.new();
        let methods = Vector<u32>.new();
        while (!self.take(Tok.RightBrace)) {
            const start = self.start();
            const flags = self.modifiers()?;
            if (self.take(Tok.Function)) {
                methods.push(self.function(start, flags, true)?);
                continue;
            }
            const name = self.ident()?;
            if (self.kind() == Tok.LeftBrace) {
                const text = self.symbols.text(name).toString();
                return Err(self.fail(&`the values of a variant stand in parentheses, such as '${text}(value: i32)'`));
            }
            if (self.kind() == Tok.LeftParen && self.ahead(1) != Tok.RightParen && self.ahead(2) != Tok.Colon) {
                self.at += 1;
                return Err(self.fail("the values of a variant have names, such as 'value: i32'"));
            }
            const payload = self.take(Tok.LeftParen) ? self.parameters(true, false)? : 0;
            const value = self.take(Tok.Equal) ? self.expression()? : 0;
            variants.push(self.add(Kind.Variant, start, name, payload, value, 0));
            if (!self.take(Tok.Comma) && self.kind() != Tok.RightBrace) {
                return Err(self.fail("expected ',' or '}' after an enum variant"));
            }
        }
        self.distinct(&variants);
        const variantList = self.ast.addList(&variants);
        const methodList = self.ast.addList(&methods);
        const record = self.ast.addRecord(methodList, interfaces, flags);
        return Ok(self.add(Kind.Enum, start, name, params, variantList, record));
    }

    function modifiers(self: &mut Parser): Parsed {
        let flags = self.attributes()?;
        if ((flags & EXTERN_C) != 0) { return Err(self.fail("'@repr' describes structs only")); }
        while (true) {
            if (self.take(Tok.Private)) {
                flags |= PRIVATE;
            } else if (self.take(Tok.Readonly)) {
                flags |= READONLY;
            } else if (self.take(Tok.Unsafe)) {
                flags |= UNSAFE;
            } else if (self.kind() == Tok.Async && self.ahead(1) == Tok.Function) {
                self.at += 1;
                flags |= ASYNC;
            } else {
                self.visibility()?;
                if ((flags & CALLER) != 0 && self.kind() != Tok.Function) { return Err(self.fail("'@caller' describes functions only")); }
                return Ok(flags);
            }
        }
        return Ok(flags);
    }

    // Explain words that other languages put before methods.
    private function visibility(self: &mut Parser): Result<void, Failure> {
        const isMethod = self.kind() == Tok.Ident && (self.ahead(1) == Tok.Function || self.ahead(1) == Tok.Async);
        if (!isMethod) { return; }
        const word = self.symbols.text(self.tokens[self.at].symbol).toString();
        if (word == "static") { return Err(self.fail("remove 'static', a function without 'self' is called on the type")); }
        if (word == "public") { return Err(self.fail("remove 'public', only 'private' limits who can call a method")); }
    }

    function implements(self: &mut Parser): Parsed {
        let items = Vector<u32>.new();
        if (self.take(Tok.Implements)) {
            while (true) {
                items.push(self.typePrimary()?);
                if (!self.take(Tok.Comma)) { break; }
            }
        }
        return Ok(self.ast.addList(&items));
    }

    // Explain methods as other languages write them.
    private function wrongMethod(self: &mut Parser): Result<void, Failure> {
        if (self.kind() != Tok.Ident) { return; }
        self.habit()?;
        const word = self.symbols.text(self.tokens[self.at].symbol).toString();
        const next = self.ahead(1);
        if ((word == "get" || word == "set") && next == Tok.Ident) {
            const name = self.symbols.text(self.tokens[self.at + 1].symbol);
            const head = word == "get" ? `function ${name}(self: &Self)` : `function set${name[..1].toUpperAscii()}${name[1..]}(self: &mut Self, value: ...)`;
            return Err(self.fail(&`there are no '${word}' methods that look like fields, write '${head}'`));
        }
        if (word == "constructor") { return Err(self.fail("write 'function new(...)' without 'self', which returns the value")); }
        if (next == Tok.LeftParen || next == Tok.Less) { return Err(self.fail("write 'function' before the name of a method")); }
    }

    function methods(self: &mut Parser): Parsed {
        self.expect(Tok.LeftBrace)?;
        let items = Vector<u32>.new();
        while (!self.take(Tok.RightBrace)) {
            const start = self.start();
            const flags = self.modifiers()?;
            self.wrongMethod()?;
            self.expect(Tok.Function)?;
            items.push(self.function(start, flags, true)?);
        }
        self.distinct(&items);
        return Ok(self.ast.addList(&items));
    }

    function typeParams(self: &mut Parser): Parsed {
        if (!self.take(Tok.Less)) { return Ok(0); }
        let items = Vector<u32>.new();
        while (true) {
            const start = self.start();
            const isNumber = self.take(Tok.Const);
            const name = self.ident()?;
            if (isNumber) {
                self.expect(Tok.Colon)?;
                const type = self.type()?;
                const written = self.ast.get(type);
                if (written.kind != Kind.TypeName || self.symbols.text(written.b) != "usize") {
                    self.sources.error(written.start, written.end, String.from("a parameter that is a number has the type 'usize'"));
                }
                items.push(self.add(Kind.TypeParam, start, name, 0, type, 0));
                if (!self.take(Tok.Comma)) { break; }
                continue;
            }
            let bounds = Vector<u32>.new();
            if (self.take(Tok.Extends)) {
                while (true) {
                    bounds.push(self.typePrimary()?);
                    if (self.kind() == Tok.Plus) {
                        // Go on after the message.
                        const sign = self.tokens[self.at];
                        self.fail("several interfaces are joined with '&'");
                        self.sources.suggest(sign.start, sign.start, sign.end, "&".toString());
                        self.at += 1;
                        continue;
                    }
                    if (!self.take(Tok.Amp)) { break; }
                }
            }
            if (self.kind() == Tok.Colon) {
                // Go on after the message with the interfaces that stand there.
                const (error, before) = (self.start(), self.tokens[self.at - 1].end);
                self.fail("the interfaces a type needs stand after 'extends', such as 'T extends Ordered'");
                self.at += 1;
                let text = " extends ".toString();
                while (true) {
                    const from = self.start();
                    bounds.push(self.typePrimary()?);
                    text.push(self.sources.textOf(from, self.tokens[self.at - 1].end));
                    if (!self.take(Tok.Amp) && !self.take(Tok.Plus)) { break; }
                    text.push(" & ");
                }
                self.sources.suggest(error, before, self.tokens[self.at - 1].end, text);
            }
            const list = self.ast.addList(&bounds);
            const fallback = self.take(Tok.Equal) ? self.type()? : 0;
            items.push(self.add(Kind.TypeParam, start, name, list, 0, fallback));
            if (!self.take(Tok.Comma)) { break; }
        }
        self.closeAngle()?;
        self.distinct(&items);
        for (const i of 1..items.length) {
            const (before, item) = (self.ast.get(items[i - 1]), self.ast.get(items[i]));
            if (before.d == 0 || item.d != 0) { continue; }
            const name = self.symbols.text(item.a);
            self.sources.error(item.start, item.end, `type parameter '${name}' needs a default too, because the one before it has one`);
        }
        return Ok(self.ast.addList(&items));
    }

    private function withoutDefaults(self: &mut Parser, params: u32): void {
        for (const i of 0..self.ast.count(params)) {
            const param = self.ast.get(self.ast.item(params, i));
            if (param.d != 0) { self.sources.error(param.start, param.end, String.from("only types and functions can have defaults for type parameters")); }
        }
    }

    // Report declarations with the same name in one list.
    private function distinct(self: &mut Parser, items: []u32): void {
        for (const i of 1..items.length) {
            const node = self.ast.get(items[i]);
            if (node.a == UNDERSCORE) { continue; }
            const same = items[..i].iterate().some((other) => self.ast.get(*other).a == node.a);
            if (!same) { continue; }
            const name = self.symbols.text(node.a);
            self.sources.error(node.start, node.end, `'${name}' is declared more than once`);
        }
    }

    // The names that a binding introduces.
    private function names(self: &Parser, pattern: u32, out: &mut Vector<u32>): void {
        const node = self.ast.get(pattern);
        const parts: u32 = match (node.kind) {
            BindPattern => {
                out.push(pattern);
                0
            },
            FieldPattern => {
                self.names(node.b, out);
                0
            },
            TuplePattern | StructPattern | ListPattern => node.a,
            _ => 0,
        };
        for (const i of 0..self.ast.count(parts)) { self.names(self.ast.item(parts, i), out); }
    }

    private function distinctNames(self: &mut Parser, pattern: u32): void {
        let names = Vector<u32>.new();
        self.names(pattern, &mut names);
        self.distinct(&names);
    }

    // Parameters up to the closing parenthesis. Only closures infer types.
    function parameters(self: &mut Parser, typed: bool, defaults: bool): Parsed {
        let items = Vector<u32>.new();
        let hasDefault = false;
        while (self.kind() != Tok.RightParen) {
            if (self.kind() == Tok.DotDot && self.ahead(1) == Tok.Dot) {
                self.at += 2;
                self.variadic = true;
                break;
            }
            items.push(self.parameter()?);
            const last = self.ast.get(items[items.length - 1]);
            if (typed && last.b == 0) {
                if (last.a == SELF) {
                    const type = self.missingSelf(last.start, last.end, false);
                    self.ast.nodes[items[items.length - 1]].b = type;
                } else {
                    self.at -= 1;
                    const name = self.symbols.text(last.a).toString();
                    return Err(self.fail(&`parameter '${name}' needs a type, such as '${name}: i32'`));
                }
            }
            if (self.kind() == Tok.Equal) {
                if (!defaults || last.a == SELF) { return Err(self.fail("only parameters of functions with a body can have default values")); }
                self.at += 1;
                const value = self.expression()?;
                self.ast.nodes[items[items.length - 1]].c = value;
                hasDefault = true;
            } else if (hasDefault) {
                const name = self.symbols.text(last.a);
                self.sources.error(last.start, last.end, `parameter '${name}' needs a default value too, because the one before it has one`);
            }
            if (!self.take(Tok.Comma)) { break; }
        }
        self.expect(Tok.RightParen)?;
        self.distinct(&items);
        return Ok(self.ast.addList(&items));
    }

    // Report a `self` without a type and return the type that it most likely has.
    private function missingSelf(self: &mut Parser, start: u32, end: u32, isMut: bool): u32 {
        const wanted = isMut ? "self: &mut Self" : "self: &Self";
        self.sources.error(start, end, `parameter 'self' needs a type, such as '${wanted}'`);
        self.sources.suggest(start, start, end, wanted.toString());
        const inner = self.add(Kind.TypeName, start, 0, SELF_TYPE, 0, 0);
        return self.add(Kind.TypeReference, start, inner, isMut ? 1 : 0, 0, 0);
    }

    function parameter(self: &mut Parser): Parsed {
        const start = self.start();
        if (self.kind() == Tok.Amp) {
            const isMut = self.ahead(1) == Tok.Mut;
            const at = self.at + (isMut ? 2 : 1);
            if (self.tokens[at].kind == Tok.Ident && self.tokens[at].symbol == SELF) {
                const end = self.tokens[at].end;
                self.at = at + 1;
                const type = self.missingSelf(start, end, isMut);
                return Ok(self.add(Kind.Param, start, SELF, type, 0, 0));
            }
        }
        const name = self.ident()?;
        const ty = self.take(Tok.Colon) ? self.type()? : 0;
        return Ok(self.add(Kind.Param, start, name, ty, 0, 0));
    }

    // Callers of `async function f(): T` receive a `Future<T>`.
    private function futureOf(self: &mut Parser, result: u32, start: u32): u32 {
        const inner = self.ast.addList([result == 0 ? self.add(Kind.TypeName, start, 0, VOID_NAME, 0, 0) : result]);
        return self.add(Kind.TypeName, start, 0, FUTURE, inner, 0);
    }

    function function(self: &mut Parser, start: u32, flags: u32, hasBody: bool): Parsed {
        const position = self.start();
        const name = self.memberName()?;
        const params = self.typeParams()?;
        self.expect(Tok.LeftParen)?;
        self.variadic = false;
        const list = self.parameters(true, hasBody)?;
        const variadic: u32 = replace(&mut self.variadic, false) ? VARIADIC : 0;
        if (variadic != 0 && ((flags & EXTERN_C) == 0 || hasBody)) {
            self.at -= 1;
            return Err(self.fail("only C functions from an extern block take variable arguments"));
        }
        if (self.kind() == Tok.Minus && self.ahead(1) == Tok.Greater) {
            return Err(self.fail("the type of the result stands after ':', such as 'f(): i32'"));
        }
        let result = self.take(Tok.Colon) ? self.type()? : 0;
        if ((flags & ASYNC) != 0) { result = self.futureOf(result, start); }
        let end = self.at;
        let body: u32 = 0;
        if (hasBody && self.kind() == Tok.LeftBrace) {
            body = self.block()?;
        } else {
            self.expect(Tok.Semicolon)?;
        }
        const record = self.ast.addRecord(result, body, flags | variadic);
        const node = self.add(Kind.Function, position, name, params, list, record);
        // Point diagnostics at the signature instead of the whole body.
        self.ast.nodes[node as usize].end = self.tokens[end - 1].end;
        return Ok(node);
    }

    // Types

    function type(self: &mut Parser): Parsed {
        const start = self.start();
        let node = self.typePrimary()?;
        while (self.kind() == Tok.Pipe && self.ahead(1) == Tok.Null) {
            self.at += 2;
            node = self.add(Kind.TypeOption, start, node, 0, 0, 0);
        }
        const item = self.ast.get(node);
        if (item.kind == Kind.TypeFunction && item.c == 0 && self.kind() == Tok.Amp) {
            self.at += 1;
            if (self.ident()? != THREAD_SAFE) {
                self.at -= 1;
                return Err(self.fail("only ThreadSafe can be required of a function"));
            }
            self.ast.nodes[node as usize].d |= SHAREABLE;
        }
        return Ok(node);
    }

    function typePrimary(self: &mut Parser): Parsed {
        self.enter()?;
        const node = self.typeOperand()?;
        self.depth -= 1;
        return Ok(node);
    }

    // Report and go past a `const` that only raw pointers have.
    private function skipConst(self: &mut Parser, what: str, form: str): void {
        if (self.kind() != Tok.Const) { return; }
        const word = self.tokens[self.at];
        self.fail(&`${what} is only for reading without 'mut', write '${form}'`);
        self.at += 1;
        self.sources.suggest(word.start, word.start, self.start(), String.new());
    }

    function typeOperand(self: &mut Parser): Parsed {
        const beforeArrow = replace(&mut self.beforeArrow, false);
        const start = self.start();
        if (self.borrows()) {
            const exclusive: u32 = self.take(Tok.Mut) ? 1 : 0;
            self.skipConst("a reference", "&T");
            const isNested = self.kind() == Tok.Amp || self.kind() == Tok.AmpAmp;
            const inner = isNested ? self.typeOperand()? : self.typePrimary()?;
            return Ok(self.add(Kind.TypeReference, start, inner, exclusive, 0, 0));
        }
        if (self.take(Tok.Star)) {
            const exclusive: u32 = self.take(Tok.Mut) ? 1 : 0;
            if (exclusive == 0) { self.expect(Tok.Const)?; }
            const inner = self.typePrimary()?;
            return Ok(self.add(Kind.TypePointer, start, inner, exclusive, 0, 0));
        }
        if (self.take(Tok.LeftBracket)) {
            if (self.take(Tok.RightBracket)) {
                const exclusive: u32 = self.take(Tok.Mut) ? 1 : 0;
                self.skipConst("a slice", "[]T");
                const inner = self.typePrimary()?;
                return Ok(self.add(Kind.TypeSlice, start, inner, exclusive, 0, 0));
            }
            if (self.kind() == Tok.Int) { return Err(self.fail("write the length after the type, as in '[u8; 4]'")); }
            const inner = self.type()?;
            self.expect(Tok.Semicolon)?;
            const length = self.expression()?;
            self.expect(Tok.RightBracket)?;
            return Ok(self.add(Kind.TypeArray, start, inner, length, 0, 0));
        }
        if (self.take(Tok.Dyn)) {
            const inner = self.typePrimary()?;
            return Ok(self.add(Kind.TypeDyn, start, inner, 0, 0, 0));
        }
        let foreign: u32 = 0;
        // `move` and `once` are only special before parentheses that start a function.
        const isMoveOnce = self.isMark(0, MOVE) && self.isMark(1, ONCE_NAME) && self.ahead(2) == Tok.LeftParen;
        const owned = isMoveOnce || self.atMove();
        if (owned) { self.at += 1; }
        const isOnce = self.isMark(0, ONCE_NAME) && self.ahead(1) == Tok.LeftParen;
        if (isOnce) { self.at += 1; }
        if (self.take(Tok.Extern)) {
            const abi = self.expect(Tok.Str)?;
            if (self.symbols.text(abi.symbol) != "C") {
                self.at -= 1;
                return Err(self.fail("only the C ABI is supported"));
            }
            foreign = 1;
        }
        if (self.take(Tok.LeftParen)) {
            let items = Vector<u32>.new();
            while (self.kind() != Tok.RightParen) {
                if (self.isName(0) && self.ahead(1) == Tok.Colon) { self.at += 2; }
                items.push(self.type()?);
                if (!self.take(Tok.Comma)) { break; }
            }
            self.expect(Tok.RightParen)?;
            if (foreign == 1 || self.kind() == Tok.Arrow && !beforeArrow) {
                self.expect(Tok.Arrow)?;
                const result = self.type()?;
                return Ok(self.add(Kind.TypeFunction, start, self.ast.addList(&items), result, foreign, (owned ? OWNED : 0) | (isOnce ? ONCE : 0)));
            }
            if (items.length == 1) { return Ok(items[0]); }
            return Ok(self.add(Kind.TypeTuple, start, self.ast.addList(&items), 0, 0, 0));
        }
        let name = self.ident()?;
        let namespace: u32 = 0;
        if (self.take(Tok.Dot)) {
            namespace = name;
            name = self.ident()?;
        }
        const arguments = self.take(Tok.Less) ? self.typeArguments()? : 0;
        return Ok(self.add(Kind.TypeName, start, namespace, name, arguments, 0));
    }

    function typeArguments(self: &mut Parser): Parsed {
        let items = Vector<u32>.new();
        while (true) {
            // A number such as the lanes in `simd<f32, 4>`, or `{ N + 1 }`.
            if (self.take(Tok.LeftBrace)) {
                items.push(self.expression()?);
                self.expect(Tok.RightBrace)?;
            } else {
                items.push(self.kind() == Tok.Int ? self.primary()? : self.type()?);
            }
            if (!self.take(Tok.Comma)) { break; }
        }
        self.closeAngle()?;
        return Ok(self.ast.addList(&items));
    }

    // Statements

    // Whether a `{` starts the fields of a struct. A block could start with a
    // name as well, but not with one before `,`, or before `:` without a loop.
    private function atFields(self: &Parser): bool {
        const (first, second, third) = (self.ahead(1), self.ahead(2), self.ahead(3));
        if (first == Tok.DotDot && second == Tok.Dot) { return true; }
        return first == Tok.Ident && (second == Tok.Comma || second == Tok.Colon && third != Tok.While && third != Tok.For);
    }

    function block(self: &mut Parser): Parsed {
        self.enter()?;
        const start = self.expect(Tok.LeftBrace)?.start;
        self.at -= 1;
        if (self.atFields()) { return Err(self.fail("'{' starts a block here, write '({ ... })' for a struct")); }
        self.at += 1;
        let items = Vector<u32>.new();
        let tail: u32 = 0;
        while (self.kind() != Tok.RightBrace && self.kind() != Tok.Eof) {
            const node = self.statement(true)?;
            const statement = self.ast.get(node);
            if (statement.kind == Kind.Evaluate && statement.b == 1) {
                tail = statement.a;
                break;
            }
            if (self.kind() == Tok.RightBrace && self.yields(node)) {
                tail = node;
                break;
            }
            items.push(node);
        }
        self.expect(Tok.RightBrace)?;
        self.depth -= 1;
        return Ok(self.add(Kind.Block, start, self.ast.addList(&items), tail, 0, 0));
    }

    // Whether an `if` with an `else` ends in a value.
    private function yields(self: &Parser, node: u32): bool {
        const n = self.ast.get(node);
        return match (n.kind) {
            If => n.c != 0 && (self.yields(n.b) || self.yields(n.c)),
            Block => n.b != 0,
            _ => false,
        };
    }

    // Whether every `if` of a chain has an `else`.
    private function isComplete(self: &Parser, node: u32): bool {
        const n = self.ast.get(node);
        return n.kind != Kind.If || n.c != 0 && self.isComplete(n.c);
    }

    function statement(self: &mut Parser, inBlock: bool): Parsed {
        const start = self.start();
        self.habit()?;
        match (self.kind()) {
            LeftBrace => { return self.block(); },
            Unsafe => {
                if (self.ahead(1) == Tok.LeftBrace) {
                    self.at += 1;
                    const body = self.block()?;
                    return Ok(self.add(Kind.Unsafe, start, body, 0, 0, 0));
                }
            },
            If => {
                self.at += 1;
                return self.conditional(start);
            },
            While => {
                self.at += 1;
                const condition = self.condition()?;
                const body = self.body("while")?;
                return Ok(self.add(Kind.While, start, condition, body, 0, 0));
            },
            For => {
                self.at += 1;
                return self.forLoop(start);
            },
            Return => {
                self.at += 1;
                const value = self.kind() == Tok.Semicolon ? 0 : self.expression()?;
                self.expect(Tok.Semicolon)?;
                return Ok(self.add(Kind.Return, start, value, 0, 0, 0));
            },
            Break | Continue => {
                const kind = self.bump().kind == Tok.Break ? Kind.Break : Kind.Continue;
                const label = self.kind() == Tok.Ident ? self.ident()? : 0;
                self.expect(Tok.Semicolon)?;
                return Ok(self.add(kind, start, label, 0, 0, 0));
            },
            Ident => {
                if (self.ahead(1) == Tok.Colon && (self.ahead(2) == Tok.For || self.ahead(2) == Tok.While)) {
                    const label = self.ident()?;
                    self.at += 1;
                    const loop = self.statement(false)?;
                    return Ok(self.add(Kind.Labeled, start, label, loop, 0, 0));
                }
            },
            Defer => {
                self.at += 1;
                const body = self.statement(false)?;
                return Ok(self.add(Kind.Defer, start, body, 0, 0, 0));
            },
            _ => {},
        }
        const node = self.simple()?;
        const statement = self.ast.get(node);
        if (statement.kind == Kind.Evaluate) {
            if (inBlock && self.kind() == Tok.RightBrace) {
                self.ast.nodes[node as usize].b = 1;
                return Ok(node);
            }
            if (self.ast.get(statement.a).kind == Kind.Match && self.kind() != Tok.Semicolon) { return Ok(node); }
        }
        self.expect(Tok.Semicolon)?;
        return Ok(node);
    }

    // A binding, assignment, or expression without its semicolon.
    function simple(self: &mut Parser): Parsed {
        const start = self.start();
        if (self.kind() == Tok.Let || self.kind() == Tok.Const) { return self.binding(); }
        if (self.kind() == Tok.Comptime && self.ahead(1) == Tok.Const) {
            // `comptime const x = value` means `const x = comptime value`.
            self.at += 1;
            const node = self.binding()?;
            const value = self.ast.get(node).c;
            const at = self.ast.get(value);
            const wrapped = self.ast.add(Node { kind: Kind.Comptime, start: at.start, end: at.end, a: value, b: 0, c: 0, d: 0 });
            self.ast.nodes[node].c = wrapped;
            return Ok(node);
        }
        const target = self.expression()?;
        const token = self.tokens[self.at];
        if (token.kind == Tok.Equal) {
            self.at += 1;
            const value = self.expression()?;
            return Ok(self.add(Kind.Assign, start, target, value, 0, 0));
        }
        const operator = compound(token.kind);
        if (operator != Tok.None) {
            self.at += 1;
            const step = token.kind == Tok.PlusPlus || token.kind == Tok.MinusMinus;
            const value = step ? self.add(Kind.Int, token.start, 1, 0, 0, 0) : self.expression()?;
            return Ok(self.add(Kind.Assign, start, target, value, operator as u32, 0));
        }
        return Ok(self.add(Kind.Evaluate, start, target, 0, 0, 0));
    }

    function binding(self: &mut Parser): Parsed {
        const token = self.bump();
        const mutable: u32 = token.kind == Tok.Let ? 1 : 0;
        const pattern = self.bindingPattern()?;
        self.distinctNames(pattern);
        const ty = self.take(Tok.Colon) ? self.type()? : 0;
        // `let x: T;` gets its value later.
        if (mutable == 1 && ty != 0 && self.kind() == Tok.Semicolon && self.ast.get(pattern).kind == Kind.BindPattern) {
            return Ok(self.add(Kind.Let, token.start, pattern, ty, 0, mutable));
        }
        self.expect(Tok.Equal)?;
        const value = self.expression()?;
        return Ok(self.add(Kind.Let, token.start, pattern, ty, value, mutable));
    }

    function bindingPattern(self: &mut Parser): Parsed {
        const start = self.start();
        if (self.take(Tok.LeftParen)) {
            let items = Vector<u32>.new();
            while (self.kind() != Tok.RightParen) {
                items.push(self.bindingPattern()?);
                if (!self.take(Tok.Comma)) { break; }
            }
            self.expect(Tok.RightParen)?;
            return Ok(self.add(Kind.TuplePattern, start, self.ast.addList(&items), 0, 0, 0));
        }
        if (self.take(Tok.LeftBrace)) { return self.structPattern(start, false); }
        if (self.take(Tok.LeftBracket)) { return self.listPattern(start, false); }
        const name = self.ident()?;
        self.withoutType(name)?;
        return Ok(self.add(name == UNDERSCORE ? Kind.AnyPattern : Kind.BindPattern, start, name, 0, 0, 0));
    }

    // Other languages repeat the type of a struct in front of its fields.
    private function withoutType(self: &mut Parser, name: u32): Result<void, Failure> {
        if (self.kind() != Tok.LeftBrace) { return Ok(); }
        const text = self.symbols.text(name).toString();
        return Err(self.fail(&`leave out '${text}', the fields alone are the pattern, such as '{ x, y }'`));
    }

    // The fields of a struct after the opening brace. Those of a `match` can
    // compare values, the others only give names.
    function structPattern(self: &mut Parser, start: u32, compares: bool): Parsed {
        let items = Vector<u32>.new();
        while (self.kind() != Tok.RightBrace) {
            const start = self.start();
            if (self.kind() == Tok.DotDot) { return Err(self.fail("leave out '..', fields without a name are ignored")); }
            const name = self.ident()?;
            // `{ name }` is short for `{ name: name }`.
            const inner = !self.take(Tok.Colon) ? self.add(Kind.BindPattern, start, name, 0, 0, 0)
                : compares ? self.pattern()? : self.bindingPattern()?;
            items.push(self.add(Kind.FieldPattern, start, name, inner, 0, 0));
            if (!self.take(Tok.Comma)) { break; }
        }
        self.expect(Tok.RightBrace)?;
        self.distinct(&items);
        return Ok(self.add(Kind.StructPattern, start, self.ast.addList(&items), 0, 0, 0));
    }

    function condition(self: &mut Parser): Parsed {
        if (self.kind() != Tok.LeftParen) {
            return Err(self.fail("expected '(', conditions and the value of a 'match' stand in parentheses"));
        }
        self.expect(Tok.LeftParen)?;
        const node = self.kind() == Tok.Const || self.kind() == Tok.Let ? self.conditionName()? : self.expression()?;
        self.expect(Tok.RightParen)?;
        return Ok(node);
    }

    // Other languages declare a name in a condition. After the message, it counts
    // as `value is Some(name)`.
    private function conditionName(self: &mut Parser): Parsed {
        const (start, end) = (self.start(), self.bump().end);
        const from = self.start();
        const name = self.bindingPattern()?;
        const names = self.sources.textOf(from, self.tokens[self.at - 1].end).toString();
        self.expect(Tok.Equal)?;
        const at = self.start();
        const value = self.expression()?;
        const text = self.sources.textOf(at, self.tokens[self.at - 1].end).toString();
        const kind = self.ast.get(value).kind;
        const fixed = kind == Kind.Binary || kind == Kind.Ternary ? `(${text}) is Some(${names})` : `${text} is Some(${names})`;
        self.sources.error(start, end, `a condition names a value with 'is', write '${fixed}'`);
        self.sources.suggest(start, start, self.tokens[self.at - 1].end, fixed);
        const pattern = self.add(Kind.VariantPattern, from, 0, SOME, self.ast.addList([name]), 0);
        return Ok(self.add(Kind.Is, start, value, pattern, 0, 0));
    }

    function conditional(self: &mut Parser, start: u32): Parsed {
        self.enter()?;
        const condition = self.condition()?;
        const yes = self.body("if")?;
        let no: u32 = 0;
        if (self.take(Tok.Else)) {
            const start = self.start();
            no = self.take(Tok.If) ? self.conditional(start)? : self.body("else")?;
        }
        self.depth -= 1;
        return Ok(self.add(Kind.If, start, condition, yes, no, 0));
    }

    // The block after a condition. A single statement without braces is
    // reported and then used, so that the rest is checked too.
    private function body(self: &mut Parser, word: str): Parsed {
        const next = self.kind();
        if (next == Tok.LeftBrace || next == Tok.RightBrace || next == Tok.Semicolon || next == Tok.Eof) { return self.block(); }
        const start = self.start();
        self.sources.error(start, self.tokens[self.at].end, `write braces around what follows '${word}'`);
        const known = self.sources.diagnostics.length;
        const item = self.statement(false)?;
        const end = self.tokens[self.at - 1].end;
        if (self.sources.diagnostics.length == known) {
            self.sources.suggest(start, start, end, `{ ${self.sources.textOf(start, end)} }`);
        }
        return Ok(self.add(Kind.Block, start, self.ast.addList([item]), 0, 0, 0));
    }

    function forLoop(self: &mut Parser, start: u32): Parsed {
        const waits = self.take(Tok.Await);
        if (waits) { self.awaits += 1; }
        self.expect(Tok.LeftParen)?;
        if (self.kind() == Tok.Const || self.kind() == Tok.Let) {
            const save = self.at;
            self.at += 1;
            const mutable: u32 = self.tokens[save].kind == Tok.Let ? 1 : 0;
            const pattern = self.bindingPattern()?;
            if (self.isWord("in")) { return Err(self.fail("use 'of' to visit the elements")); }
            if (self.take(Tok.Of)) {
                const items = self.expression()?;
                self.expect(Tok.RightParen)?;
                const body = self.body("for")?;
                self.distinctNames(pattern);
                return Ok(self.add(Kind.ForOf, start, pattern, items, body, waits ? mutable | 2 : mutable));
            }
            self.at = save;
        }
        if (waits) { return Err(self.fail("'for await' needs 'const', a name, and 'of'")); }
        const first = self.kind() == Tok.Semicolon ? 0 : self.simple()?;
        self.expect(Tok.Semicolon)?;
        const condition = self.kind() == Tok.Semicolon ? 0 : self.expression()?;
        self.expect(Tok.Semicolon)?;
        const update = self.kind() == Tok.RightParen ? 0 : self.simple()?;
        self.expect(Tok.RightParen)?;
        const body = self.body("for")?;
        return Ok(self.add(Kind.For, start, first, condition, update, body));
    }

    // Expressions

    function expression(self: &mut Parser): Parsed {
        self.enter()?;
        const start = self.start();
        const isChoice = replace(&mut self.isChoice, false);
        if (self.atClosure() || !isChoice && self.hasResultType()) {
            const node = self.closure(start)?;
            self.depth -= 1;
            return Ok(node);
        }
        let node = self.binary(1)?;
        if (self.kind() == Tok.Question) {
            node = self.choice(start, node)?;
        } else if (self.kind() == Tok.DotDot || self.kind() == Tok.DotDotEqual) {
            const inclusive: u32 = self.bump().kind == Tok.DotDotEqual ? 1 : 0;
            const open = self.kind() == Tok.RightBracket || self.kind() == Tok.RightParen;
            const last = self.start();
            let end = open ? 0 : self.binary(1)?;
            // A range is no condition, so `a..c ? x : y` chooses its end.
            if (!open && self.kind() == Tok.Question) { end = self.choice(last, end)?; }
            node = self.add(Kind.Range, start, node, end, inclusive, 0);
        }
        self.depth -= 1;
        return Ok(node);
    }

    // The rest of `condition ? yes : no`.
    private function choice(self: &mut Parser, start: u32, condition: u32): Parsed {
        self.expect(Tok.Question)?;
        self.isChoice = true;
        const yes = self.expression()?;
        self.expect(Tok.Colon)?;
        const no = self.expression()?;
        return Ok(self.add(Kind.Ternary, start, condition, yes, no, 0));
    }

    // Offset of the token after the parenthesis matching the current one.
    function afterParens(self: &Parser): usize {
        let depth = 0;
        let ahead: usize = 0;
        while (self.ahead(ahead) != Tok.Eof) {
            const kind = self.ahead(ahead);
            ahead += 1;
            if (kind == Tok.LeftParen) { depth += 1; }
            if (kind == Tok.RightParen) {
                depth -= 1;
                if (depth == 0) { break; }
            }
        }
        return ahead;
    }

    // Whether a token is a word that has a meaning only in some places.
    private function isMark(self: &Parser, offset: usize, symbol: u32): bool {
        return self.ahead(offset) == Tok.Ident && self.tokens[self.at + offset].symbol == symbol;
    }

    // `move` is only special before parentheses that start a function.
    function atMove(self: &Parser): bool {
        if (self.kind() != Tok.Ident || self.tokens[self.at].symbol != MOVE || self.ahead(1) != Tok.LeftParen) { return false; }
        let depth = 0;
        let ahead: usize = 1;
        while (self.ahead(ahead) != Tok.Eof) {
            const kind = self.ahead(ahead);
            ahead += 1;
            if (kind == Tok.LeftParen) { depth += 1; }
            if (kind == Tok.RightParen) {
                depth -= 1;
                if (depth == 0) { break; }
            }
        }
        const next = self.ahead(ahead);
        return next == Tok.Arrow || next == Tok.Colon && (self.ahead(2) == Tok.RightParen || self.ahead(3) == Tok.Colon);
    }

    function atClosure(self: &Parser): bool {
        if (self.atMove()) { return true; }
        if (self.isName(0) && self.ahead(1) == Tok.Arrow) { return true; }
        if (self.kind() != Tok.LeftParen) { return false; }
        if (self.isName(1) && self.ahead(2) == Tok.Colon) { return true; }
        const after = self.ahead(self.afterParens());
        return after == Tok.Arrow || self.ahead(1) == Tok.RightParen && after == Tok.Colon;
    }

    // Whether `async` starts a future or a closure, and is no name.
    private function atAsync(self: &mut Parser): bool {
        if (self.kind() != Tok.Async) { return false; }
        self.at += 1;
        const isMove = self.kind() == Tok.Ident && self.tokens[self.at].symbol == MOVE && self.ahead(1) == Tok.LeftBrace;
        const found = self.kind() == Tok.LeftBrace || isMove || self.atClosure() || self.hasResultType();
        self.at -= 1;
        return found;
    }

    // `async { }` is a future, and `async (x) => f(x)` a function that returns one.
    private function asyncValue(self: &mut Parser, start: u32): Parsed {
        self.at += 1;
        const isMove = self.kind() == Tok.Ident && self.ahead(1) == Tok.LeftBrace;
        if (isMove || self.kind() == Tok.LeftBrace) {
            if (isMove) { self.at += 1; }
            const body = self.block()?;
            const block = self.ast.get(body);
            if (block.b != 0) {
                // The last expression is the value, as in every block that has one.
                let items = Vector.from(self.ast.itemsOf(block.a));
                items.push(self.ast.add({ ...self.ast.get(block.b), kind: Kind.Return, a: block.b, b: 0, c: 0, d: 0 }));
                self.ast.nodes[body] = { ...block, a: self.ast.addList(&items), b: 0 };
            }
            return Ok(self.add(Kind.Async, start, body, 0, isMove ? 1 : 0, 0));
        }
        const closure = self.closure(start)?;
        const n = self.ast.get(closure);
        const body = self.add(Kind.Async, self.ast.get(n.c).start, n.c, 1, n.d, 0);
        const result = n.b == 0 ? 0 : self.futureOf(n.b, self.ast.get(n.b).start);
        self.ast.nodes[closure] = { ...n, b: result, c: body };
        return Ok(closure);
    }

    // Whether names in parentheses are followed by a type and an arrow, as in
    // `(x): i32 => x + 1`.
    private function hasResultType(self: &Parser): bool {
        if (self.kind() != Tok.LeftParen) { return false; }
        let ahead = self.afterParens();
        if (self.ahead(ahead) != Tok.Colon) { return false; }
        let depth = 0;
        while (true) {
            ahead += 1;
            match (self.ahead(ahead)) {
                Less | LeftParen | LeftBracket => { depth += 1; },
                Greater | RightParen | RightBracket => { depth -= 1; },
                GreaterGreater => { depth -= 2; },
                Arrow => { if (depth == 0) { return true; } },
                Comma | Semicolon | Colon => { if (depth == 0) { return false; } },
                Eof | LeftBrace | RightBrace | Equal => { return false; },
                _ => {},
            }
            if (depth < 0) { return false; }
        }
    }

    function closure(self: &mut Parser, start: u32): Parsed {
        const owned: u32 = self.atMove() ? 1 : 0;
        if (owned == 1) { self.at += 1; }
        let params: u32 = 0;
        if (self.take(Tok.LeftParen)) {
            params = self.parameters(false, false)?;
        } else {
            const param = [self.parameter()?];
            params = self.ast.addList(&param);
        }
        let result: u32 = 0;
        if (self.take(Tok.Colon)) {
            // The arrow after `(A, B)` belongs to the closure here.
            self.beforeArrow = true;
            result = self.type()?;
        }
        self.expect(Tok.Arrow)?;
        const body = self.kind() == Tok.LeftBrace && !self.atFields() ? self.block()? : self.expression()?;
        return Ok(self.add(Kind.Closure, start, params, result, body, owned));
    }

    function binary(self: &mut Parser, minimum: u32): Parsed {
        const start = self.start();
        let left = self.cast()?;
        while (true) {
            const operator = self.kind();
            // `value is pattern` compares, and `is` can still be a name.
            if (operator == Tok.Ident && self.tokens[self.at].symbol == IS && minimum <= precedence(Tok.Less)) {
                self.at += 1;
                left = self.add(Kind.Is, start, left, self.pattern()?, 0, 0);
                continue;
            }
            const level = precedence(operator);
            if (level == 0 || level < minimum) { break; }
            self.at += 1;
            // `a ?? b ?? c` tries the values in order.
            const isFallback = operator == Tok.QuestionQuestion;
            const next = self.kind();
            const leaves = isFallback && (next == Tok.Return || next == Tok.Break || next == Tok.Continue);
            const right = leaves ? self.armBody(false)?
                : isFallback && next == Tok.LeftBrace && !self.atFields() ? self.block()?
                : self.binary(isFallback ? level : level + 1)?;
            left = self.add(Kind.Binary, start, left, right, operator as u32, 0);
        }
        return Ok(left);
    }

    function cast(self: &mut Parser): Parsed {
        const start = self.start();
        let node = self.unary()?;
        while (self.take(Tok.As)) {
            const ty = self.castType()?;
            node = self.add(Kind.Cast, start, node, ty, 0, 0);
        }
        return Ok(node);
    }

    // In `value as usize < limit` the operator does not start type arguments.
    private function castType(self: &mut Parser): Parsed {
        if (self.isName(0) && self.ahead(1) == Tok.Less) {
            const start = self.start();
            self.at += 1;
            const isGeneric = self.genericEnd() != 0;
            self.at -= 1;
            if (!isGeneric) {
                const name = self.bump().symbol;
                return Ok(self.add(Kind.TypeName, start, 0, name, 0, 0));
            }
        }
        return self.typePrimary();
    }

    function unary(self: &mut Parser): Parsed {
        const start = self.start();
        const isBorrow = self.borrows();
        const kind = isBorrow ? Tok.Amp : self.kind();
        const prefix = match (kind) { Minus | Bang | Tilde | Amp | Star | Await => true, _ => false };
        if (!prefix || kind == Tok.Await && !self.startsOperand(1)) { return self.postfix(); }
        self.enter()?;
        if (!isBorrow) { self.at += 1; }
        const exclusive: u32 = kind == Tok.Amp && self.take(Tok.Mut) ? 1 : 0;
        const operand = self.unary()?;
        self.depth -= 1;
        return Ok(match (kind) {
            Amp => self.add(Kind.Borrow, start, operand, exclusive, 0, 0),
            Star => self.add(Kind.Deref, start, operand, 0, 0, 0),
            Await => {
                self.awaits += 1;
                self.add(Kind.Await, start, operand, 0, 0, 0)
            },
            _ => self.add(Kind.Unary, start, operand, kind as u32, 0, 0),
        });
    }

    // Skip a balanced type argument list starting at '<'. Returns the offset
    // of the next token, or 0 when the tokens cannot form one.
    function genericEnd(self: &Parser): usize {
        let angles = 0;
        let parens = 0;
        let ahead: usize = 0;
        while (true) {
            match (self.ahead(ahead)) {
                LeftBrace => {
                    // A computed number such as `{ N + 1 }`.
                    const before = ahead == 0 ? Tok.None : self.ahead(ahead - 1);
                    if (before != Tok.Less && before != Tok.Comma) { return 0; }
                    while (self.ahead(ahead) != Tok.RightBrace) {
                        if (self.ahead(ahead) == Tok.Eof) { return 0; }
                        ahead += 1;
                    }
                },
                Less => { angles += 1; },
                Greater => { angles -= 1; },
                GreaterGreater => { angles -= 2; },
                LeftParen => {
                    // That is a call, as in `a < b(c) > d`, except after the words
                    // that start the type of a function.
                    const before = ahead == 0 ? Tok.None : self.ahead(ahead - 1);
                    const isFunction = before == Tok.Ident && (self.isMark(ahead - 1, MOVE) || self.isMark(ahead - 1, ONCE_NAME));
                    if (!isFunction && (before == Tok.Ident || before == Tok.Greater || before == Tok.GreaterGreater)) { return 0; }
                    parens += 1;
                },
                RightParen => {
                    parens -= 1;
                    if (parens < 0) { return 0; }
                },
                LeftBracket => {
                    // That takes something out of a list, as in `a < (b[c] > (d))`.
                    const before = ahead == 0 ? Tok.None : self.ahead(ahead - 1);
                    if (before == Tok.Ident || before == Tok.RightParen || before == Tok.RightBracket) { return 0; }
                },
                // A reference starts with these. After a value, as in `a < b && c > (d)`,
                // they compute something.
                Amp | AmpAmp | Star => {
                    const before = ahead == 0 ? Tok.None : self.ahead(ahead - 1);
                    if ([Tok.Ident, Tok.Int, Tok.RightParen, Tok.RightBracket, Tok.Greater].contains(&before)) { return 0; }
                },
                Ident | Int | RightBracket | Comma | Dot | Pipe | Arrow | Semicolon
                    | Mut | Const | Null | Dyn | Colon | Extern => {},
                // As in `extern "C" (i32) => i32`.
                Str => { if (ahead == 0 || self.ahead(ahead - 1) != Tok.Extern) { return 0; } },
                _ => { return 0; },
            }
            ahead += 1;
            // As in `a < ((b) > (c) ? d : e)`, where it ends inside of parentheses.
            if (angles <= 0) { return angles == 0 && parens == 0 ? ahead : 0; }
        }
        return 0;
    }

    // Turn a name or namespace member into a type with the given arguments.
    function nameToType(self: &mut Parser, node: u32, arguments: u32): u32 {
        const value = self.ast.get(node);
        const namespace = value.kind == Kind.Member ? self.ast.get(value.a).a : 0;
        const name = value.kind == Kind.Member ? value.b : value.a;
        return self.add(Kind.TypeName, value.start, namespace, name, arguments, 0);
    }

    function postfix(self: &mut Parser): Parsed {
        const start = self.start();
        let node = self.primary()?;
        while (true) {
            const base = self.ast.get(node);
            const named = base.kind == Kind.Name
                || base.kind == Kind.Member && self.ast.get(base.a).kind == Kind.Name;
            match (self.kind()) {
                LeftParen => {
                    self.at += 1;
                    const arguments = self.arguments()?;
                    node = self.add(Kind.Call, start, node, arguments, 0, 0);
                },
                Less => {
                    // A value in parentheses has none, as in `(a) < (b > (c))`.
                    const isOpen = self.tokens[self.at - 1].kind != Tok.RightParen;
                    if (!isOpen || base.kind != Kind.Name && base.kind != Kind.Member) { break; }
                    const end = self.genericEnd();
                    const after = end == 0 ? Tok.None : self.ahead(end);
                    if (after == Tok.LeftParen) {
                        self.at += 1;
                        const types = self.typeArguments()?;
                        self.expect(Tok.LeftParen)?;
                        const arguments = self.arguments()?;
                        node = self.add(Kind.Call, start, node, arguments, types, 0);
                    } else if (named && (after == Tok.Dot || after == Tok.LeftBrace)) {
                        self.at += 1;
                        const types = self.typeArguments()?;
                        const ty = self.nameToType(node, types);
                        node = after == Tok.Dot
                            ? self.add(Kind.TypeValue, start, ty, 0, 0, 0)
                            : self.structLiteral(start, ty)?;
                    } else {
                        break;
                    }
                },
                LeftBrace => {
                    if (!named) { break; }
                    const ty = self.nameToType(node, 0);
                    node = self.structLiteral(start, ty)?;
                },
                Dot => {
                    self.at += 1;
                    if (self.kind() == Tok.Int) {
                        node = self.add(Kind.Member, start, node, self.bump().symbol, 0, 0);
                    } else {
                        const name = self.memberName()?;
                        node = self.add(Kind.Member, start, node, name, 0, 0);
                    }
                },
                LeftBracket => {
                    self.at += 1;
                    const index = self.indexOperand()?;
                    self.expect(Tok.RightBracket)?;
                    node = self.add(Kind.Index, start, node, index, 0, 0);
                },
                Bang => {
                    self.at += 1;
                    node = self.add(Kind.Unwrap, start, node, 0, 0, 0);
                },
                Question => {
                    // A question mark followed by an operand starts a ternary.
                    if (self.startsOperand(1) && !self.isBeforeIs()) { break; }
                    self.at += 1;
                    node = self.add(Kind.Try, start, node, 0, 0, 0);
                },
                _ => { break; },
            }
        }
        return Ok(node);
    }

    function arguments(self: &mut Parser): Parsed {
        let items = Vector<u32>.new();
        while (self.kind() != Tok.RightParen) {
            items.push(self.expression()?);
            if (!self.take(Tok.Comma)) { break; }
        }
        self.expect(Tok.RightParen)?;
        return Ok(self.ast.addList(&items));
    }

    function indexOperand(self: &mut Parser): Parsed {
        const start = self.start();
        if (self.kind() != Tok.DotDot && self.kind() != Tok.DotDotEqual) {
            const operand = self.expression()?;
            let range = self.ast.get(operand);
            if (range.kind == Kind.Ternary && self.ast.get(range.c).kind == Kind.Range && self.ast.get(range.b).kind != Kind.Range) {
                // `x[c ? a : b..]` starts at one of two places.
                const inner = self.ast.get(range.c);
                range = { ...inner, a: self.add(Kind.Ternary, start, range.a, range.b, inner.a, 0) };
            }
            if (range.kind != Kind.Range) { return Ok(self.position(operand)); }
            const (first, last) = (self.position(range.a), self.position(range.b));
            return Ok(self.add(Kind.Range, start, first, last, range.c, 0));
        }
        const inclusive: u32 = self.bump().kind == Tok.DotDotEqual ? 1 : 0;
        const end = self.kind() == Tok.RightBracket ? 0 : self.expression()?;
        const last = self.position(end);
        return Ok(self.add(Kind.Range, start, 0, last, inclusive, 0));
    }

    // Mark an operand that selects an element.
    private function position(self: &mut Parser, node: u32): u32 {
        const n = self.ast.get(node);
        if (node == 0 || n.kind == Kind.Int) { return node; }
        return self.ast.add(Node { kind: Kind.Position, start: n.start, end: n.end, a: node, b: 0, c: 0, d: 0 });
    }

    // Whether `is` and a pattern follow, as in `next()? is Some(x)`. In
    // `c ? is : x`, it is the name of a value.
    private function isBeforeIs(self: &Parser): bool {
        if (self.ahead(1) != Tok.Ident || self.tokens[self.at + 1].symbol != IS) { return false; }
        return match (self.ahead(2)) {
            Ident | Int | Float | Char | Str | True | False | Null | LeftBrace => true,
            _ => false,
        };
    }

    function startsOperand(self: &Parser, ahead: usize): bool {
        const token = self.tokens[(self.at + ahead).min(self.tokens.length - 1)];
        return match (token.kind) {
            Ident | Int | Float | Char | Str | CStr | True | False | Null | Match | Comptime | Unsafe
                | LeftParen | LeftBracket | LeftBrace | Minus | Bang | Tilde | Amp | Star => true,
            From | Of | Type | Kernel | Await | Async => true,
            TemplateHead | TemplateTail => token.value == 0,
            _ => false,
        };
    }

    function structLiteral(self: &mut Parser, start: u32, ty: u32): Parsed {
        self.expect(Tok.LeftBrace)?;
        let items = Vector<u32>.new();
        let rest: u32 = 0;
        while (self.kind() != Tok.RightBrace) {
            const start = self.start();
            if (self.kind() == Tok.DotDot) {
                if (self.ahead(1) != Tok.Dot) { return Err(self.fail("write '...value' to take the other fields from a value")); }
                if (!items.isEmpty() || rest != 0) { return Err(self.fail("a value for the other fields comes first, such as 'Point { ...point, x: 1.0 }'")); }
                self.at += 2;
                rest = self.expression()?;
                if (!self.take(Tok.Comma)) { break; }
                continue;
            }
            const name = self.ident()?;
            // `{ name }` is short for `{ name: name }`.
            const value = self.take(Tok.Colon) ? self.expression()? : self.add(Kind.Name, start, name, 0, 0, 1);
            items.push(self.add(Kind.FieldInit, start, name, value, 0, 0));
            if (!self.take(Tok.Comma)) { break; }
        }
        self.expect(Tok.RightBrace)?;
        return Ok(self.add(Kind.StructLiteral, start, ty, self.ast.addList(&items), rest, 0));
    }

    function primary(self: &mut Parser): Parsed {
        const token = self.tokens[self.at];
        const start = token.start;
        if (self.atAsync()) { return self.asyncValue(start); }
        match (token.kind) {
            Int | Char => {
                self.at += 1;
                const character: u32 = token.kind == Tok.Char ? 1 : 0;
                const low = truncate<u32, u64>(token.value);
                return Ok(self.add(Kind.Int, start, low, (token.value >> 32) as u32, character, 0));
            },
            Float => {
                self.at += 1;
                return Ok(self.add(Kind.Float, start, token.symbol, 0, 0, 0));
            },
            Str => {
                self.at += 1;
                return Ok(self.add(Kind.Str, start, token.symbol, 0, 0, 0));
            },
            CStr => {
                self.at += 1;
                return Ok(self.add(Kind.CStr, start, token.symbol, 0, 0, 0));
            },
            True | False => {
                self.at += 1;
                return Ok(self.add(Kind.Bool, start, token.kind == Tok.True ? 1 : 0, 0, 0, 0));
            },
            Null => {
                self.at += 1;
                return Ok(self.add(Kind.Null, start, 0, 0, 0, 0));
            },
            TemplateHead | TemplateTail => {
                if (token.value == 0) { return self.template(start); }
            },
            Match => {
                self.at += 1;
                return self.matchExpression(start);
            },
            If => {
                self.at += 1;
                const node = self.conditional(start)?;
                if (!self.isComplete(node)) { return Err(self.fail("an 'if' that gives a value needs an 'else'")); }
                return Ok(node);
            },
            Comptime => {
                self.at += 1;
                const body = self.kind() == Tok.LeftBrace ? self.block()? : self.cast()?;
                return Ok(self.add(Kind.Comptime, start, body, 0, 0, 0));
            },
            Unsafe => {
                self.at += 1;
                const body = self.block()?;
                return Ok(self.add(Kind.Unsafe, start, body, 0, 0, 0));
            },
            // The type of such a literal is the one that is expected.
            LeftBrace => { return self.structLiteral(start, 0); },
            LeftParen => {
                self.at += 1;
                const first = self.expression()?;
                if (self.take(Tok.RightParen)) { return Ok(first); }
                let items = Vector<u32>.new();
                items.push(first);
                while (self.take(Tok.Comma)) {
                    if (self.kind() == Tok.RightParen) { break; }
                    items.push(self.expression()?);
                }
                self.expect(Tok.RightParen)?;
                return Ok(self.add(Kind.Tuple, start, self.ast.addList(&items), 0, 0, 0));
            },
            LeftBracket => {
                self.at += 1;
                let items = Vector<u32>.new();
                while (self.kind() != Tok.RightBracket) {
                    items.push(self.expression()?);
                    if (items.length == 1 && self.take(Tok.Semicolon)) {
                        const count = self.expression()?;
                        self.expect(Tok.RightBracket)?;
                        return Ok(self.add(Kind.Repeat, start, items[0], count, 0, 0));
                    }
                    if (!self.take(Tok.Comma)) { break; }
                }
                self.expect(Tok.RightBracket)?;
                return Ok(self.add(Kind.Array, start, self.ast.addList(&items), 0, 0, 0));
            },
            _ => {
                if (self.isName(0)) {
                    if (self.ahead(1) == Tok.Ident) { self.habit()?; }
                    self.at += 1;
                    return Ok(self.add(Kind.Name, start, token.symbol, 0, 0, 0));
                }
            },
        }
        const before = self.at == 0 ? Tok.None : self.tokens[self.at - 1].kind;
        if (token.kind == Tok.Equal && (before == Tok.EqualEqual || before == Tok.BangEqual)) {
            const symbol = before.text();
            self.fail(&`use '${symbol}', which compares values`);
            self.sources.suggest(token.start, token.start, token.end, String.new());
            return Err(Failure {});
        }
        return Err(self.fail("expected an expression"));
    }

    function template(self: &mut Parser, start: u32): Parsed {
        let parts = Vector<u32>.new();
        let (style, width, places) = (0 as u32, 0 as u32, 0 as u32);
        while (true) {
            const chunk = self.tokens[self.at];
            if (chunk.kind != Tok.TemplateHead && chunk.kind != Tok.TemplateTail) {
                return Err(self.fail("expected '}' after a template expression"));
            }
            self.at += 1;
            parts.push(self.add(Kind.Str, chunk.start, chunk.symbol, style, width, places));
            if (chunk.kind == Tok.TemplateTail) { break; }
            parts.push(self.expression()?);
            (style, width, places) = self.kind() == Tok.Colon ? self.valueFormat()? : (0, 0, 0);
        }
        return Ok(self.add(Kind.Template, start, self.ast.addList(&parts), 0, 0, 0));
    }

    // The part of `${price:>8.2}` after the colon: a side with the notation, a
    // width, and the number of decimal places plus one.
    private function valueFormat(self: &mut Parser): Result<(u32, u32, u32), Failure> {
        const first = self.at;
        const start = self.bump().end;
        while (self.kind() != Tok.TemplateHead && self.kind() != Tok.TemplateTail && self.kind() != Tok.Eof) { self.at += 1; }
        const end = self.start();
        const text = self.sources.textOf(start, end).trim();
        const found = readFormat(text);
        if (found != null) { return Ok(found!); }
        self.at = first;
        return Err(self.fail("the format of a value is a side '<', '>', or '^', a width, and decimal places, or 'x', 'X', 'b', 'o', 'c' for integers, as in '>8.2' and '08x'"));
    }

    function matchExpression(self: &mut Parser, start: u32): Parsed {
        const value = self.condition()?;
        self.expect(Tok.LeftBrace)?;
        let arms = Vector<u32>.new();
        while (!self.take(Tok.RightBrace)) {
            const start = self.start();
            const pattern = self.pattern()?;
            const guard = self.take(Tok.If) ? self.condition()? : 0;
            self.expect(Tok.Arrow)?;
            const block = self.kind() == Tok.LeftBrace && !self.atFields();
            const body = block ? self.block()? : self.armBody(true)?;
            arms.push(self.add(Kind.Arm, start, pattern, guard, body, 0));
            if (!self.take(Tok.Comma) && !block && self.kind() != Tok.RightBrace) {
                return Err(self.fail("expected ',' or '}' after a match arm"));
            }
        }
        return Ok(self.add(Kind.Match, start, value, self.ast.addList(&arms), 0, 0));
    }

    // An expression, assignment, or jump as a match arm, or a jump after `??`.
    function armBody(self: &mut Parser, isArm: bool): Parsed {
        const start = self.start();
        let node: u32 = 0;
        if (self.take(Tok.Return)) {
            const next = self.kind();
            const none = next == Tok.Comma || next == Tok.RightBrace || next == Tok.Semicolon || next == Tok.RightParen || next == Tok.RightBracket;
            const value = none ? 0 : self.expression()?;
            node = self.add(Kind.Return, start, value, 0, 0, 0);
        } else if (self.take(Tok.Break)) {
            const label = self.kind() == Tok.Ident ? self.ident()? : 0;
            node = self.add(Kind.Break, start, label, 0, 0, 0);
        } else if (self.take(Tok.Continue)) {
            const label = self.kind() == Tok.Ident ? self.ident()? : 0;
            node = self.add(Kind.Continue, start, label, 0, 0, 0);
        } else {
            if (isArm && self.kind() == Tok.If) {
                // Without an `else`, it is a statement.
                const at = self.at;
                self.at += 1;
                node = self.conditional(start)?;
                const isWhole = self.kind() == Tok.Comma || self.kind() == Tok.RightBrace;
                if (isWhole && self.isComplete(node)) { return Ok(node); }
                if (isWhole) { return Ok(self.add(Kind.Block, start, self.ast.addList([node]), 0, 0, 0)); }
                self.at = at;
            }
            node = self.simple()?;
            const statement = self.ast.get(node);
            if (statement.kind == Kind.Evaluate) { return Ok(statement.a); }
        }
        const items = [node];
        return Ok(self.add(Kind.Block, start, self.ast.addList(&items), 0, 0, 0));
    }

    function pattern(self: &mut Parser): Parsed {
        const start = self.start();
        self.enter()?;
        let items = Vector<u32>.new();
        while (true) {
            items.push(self.patternOperand()?);
            if (!self.take(Tok.Pipe)) { break; }
        }
        self.depth -= 1;
        if (items.length == 1) { return Ok(items[0]); }
        return Ok(self.add(Kind.OrPattern, start, self.ast.addList(&items), 0, 0, 0));
    }

    // Patterns up to the closing parenthesis.
    function patterns(self: &mut Parser): Parsed {
        let items = Vector<u32>.new();
        while (self.kind() != Tok.RightParen) {
            if (self.kind() == Tok.DotDot && (self.ahead(1) == Tok.RightParen || self.ahead(1) == Tok.Comma)) {
                return Err(self.fail("write '_' for each value instead of '..'"));
            }
            items.push(self.pattern()?);
            if (!self.take(Tok.Comma)) { break; }
        }
        self.expect(Tok.RightParen)?;
        return Ok(self.ast.addList(&items));
    }

    // `[first, .., last]`, where `..rest` names the elements between others.
    // Only patterns that compare can name them, and have lists of any length.
    private function listPattern(self: &mut Parser, start: u32, compares: bool): Parsed {
        let items = Vector<u32>.new();
        let hasRest = false;
        while (self.kind() != Tok.RightBracket) {
            const start = self.start();
            if (self.take(Tok.DotDot)) {
                if (hasRest) { return Err(self.fail("a pattern can have one '..' only")); }
                hasRest = true;
                const place = self.start();
                if (!compares && self.isName(0)) { return Err(self.fail("the elements of '..' can only have a name in 'match' and after 'is'")); }
                const name = self.isName(0) ? self.ident()? : UNDERSCORE;
                const pattern = name == UNDERSCORE ? 0 : self.add(Kind.BindPattern, place, name, 0, 0, 0);
                items.push(self.add(Kind.RestPattern, start, pattern, 0, 0, 0));
            } else {
                items.push(compares ? self.pattern()? : self.bindingPattern()?);
            }
            if (!self.take(Tok.Comma)) { break; }
        }
        self.expect(Tok.RightBracket)?;
        return Ok(self.add(Kind.ListPattern, start, self.ast.addList(&items), 0, 0, 0));
    }

    function patternOperand(self: &mut Parser): Parsed {
        const start = self.start();
        if (self.take(Tok.LeftParen)) {
            const items = self.patterns()?;
            return Ok(self.add(Kind.TuplePattern, start, items, 0, 0, 0));
        }
        if (self.take(Tok.LeftBrace)) { return self.structPattern(start, true); }
        if (self.take(Tok.LeftBracket)) { return self.listPattern(start, true); }
        const isRange = self.ahead(1) == Tok.DotDot || self.ahead(1) == Tok.DotDotEqual;
        if (!self.isName(0) || isRange) {
            let value = self.unary()?;
            if (self.kind() == Tok.DotDot || self.kind() == Tok.DotDotEqual) {
                const inclusive: u32 = self.bump().kind == Tok.DotDotEqual ? 1 : 0;
                const end = self.unary()?;
                value = self.add(Kind.Range, start, value, end, inclusive, 0);
            }
            return Ok(self.add(Kind.LiteralPattern, start, value, 0, 0, 0));
        }
        let name = self.ident()?;
        let owner: u32 = 0;
        if (name == UNDERSCORE) { return Ok(self.add(Kind.AnyPattern, start, 0, 0, 0, 0)); }
        if (self.take(Tok.Dot)) {
            owner = name;
            name = self.ident()?;
        }
        if (self.take(Tok.LeftParen)) {
            const items = self.patterns()?;
            return Ok(self.add(Kind.VariantPattern, start, owner, name, items, 0));
        }
        if (owner != 0) { return Ok(self.add(Kind.VariantPattern, start, owner, name, 0, 0)); }
        self.withoutType(name)?;
        return Ok(self.add(Kind.BindPattern, start, name, 0, 0, 0));
    }
}

// Parse a registered file and return its declarations. Syntax errors are
// reported to `sources` and parsing resumes at the next declaration.
export function parse(ast: &mut Ast, sources: &mut Sources, symbols: &mut Symbols, file: usize): Vector<u32> {
    return match (lex(sources, symbols, file)) {
        Ok(tokens) => parseTokens(ast, sources, symbols, tokens),
        Err(_) => Vector.new(),
    };
}

export function parseTokens(ast: &mut Ast, sources: &mut Sources, symbols: &mut Symbols, tokens: Vector<Token>): Vector<u32> {
    let parser = Parser { ast: ast, sources: sources, symbols: symbols, tokens: tokens, at: 0, depth: 0, variadic: false, beforeArrow: false, isChoice: false, awaits: 0 };
    return parser.module();
}

// Parse a registered file that contains only functions.
export function parseMethods(ast: &mut Ast, sources: &mut Sources, symbols: &mut Symbols, file: usize): Vector<u32> {
    let methods = Vector<u32>.new();
    const tokens = lex(sources, symbols, file).ok() ?? Vector<Token>.new();
    if (tokens.length == 0) { return methods; }
    let parser = Parser { ast: ast, sources: sources, symbols: symbols, tokens: tokens, at: 0, depth: 0, variadic: false, beforeArrow: false, isChoice: false, awaits: 0 };
    while (parser.take(Tok.Function)) {
        const method = parser.function(parser.start(), 0, true).ok();
        if (method == null) { break; }
        methods.push(method!);
    }
    return methods;
}

// The side with the fill and the notation, the width, and the number of decimal
// places plus one.
function readFormat(text: str): (u32, u32, u32) | null {
    // `08x` is a width and a notation for integers.
    const notation = match (text.bytes().last().cloned() ?? return null) { 'x' => 1 as u32, 'X' => 2, 'b' => 3, 'o' => 4, 'c' => 5, _ => 0 };
    if (notation != 0) {
        const front = text[0..text.length - 1];
        if (front.isEmpty()) { return (notation << NOTATION, 0, 0); }
        const (style, width, places) = readFormat(front)?;
        return places == 0 && style >> NOTATION == 0 && !front.endsWith(".") ? (style | notation << NOTATION, width, 0) : null;
    }
    const side = match (text.bytes().first().cloned() ?? return null) { '<' => ALIGN_LEFT, '>' => ALIGN_RIGHT, '^' => ALIGN_CENTER, _ => 0 };
    const rest = side == 0 ? text : text[1..];
    const (before, after) = rest.splitOnce(".") ?? (rest, "");
    const isZero = before.startsWith("0");
    const width = before.isEmpty() ? 0 as u64 : before.parseU64() ?? return null;
    const places = after.isEmpty() ? 0 as u64 : (after.parseU64() ?? return null) + 1;
    const isEmpty = before.isEmpty() && (side != 0 || after.isEmpty()) || text.endsWith(".");
    if (isEmpty || width > 1000 || places > 101) { return null; }
    return (side | (isZero ? FILL_ZERO : 0), width as u32, places as u32);
}
