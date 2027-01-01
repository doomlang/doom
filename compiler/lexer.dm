import { Sources } from "./source.dm";
import { Symbols } from "./symbols.dm";

export enum Tok {
    None, Eof, Ident, Int, Float, Char, Str, CStr,
    // A template chunk that is followed by an expression, and the final one.
    TemplateHead, TemplateTail,
    // A width with the notation of an integer, as `08x` in `${value:08x}`.
    Notation,

    Import, Export, From, As, Function, Let, Const, Comptime, Struct, Enum, Interface, Extend,
    Implements, Extends, If, Else, While, For, Of, Match, Return, Break, Continue, Defer, Unsafe,
    Extern, True, False, Null, Private, Readonly, Type, Dyn, Async, Await, Kernel, Mut,

    LeftParen, RightParen, LeftBrace, RightBrace, LeftBracket, RightBracket, Semicolon, Comma, Colon,
    Dot, DotDot, DotDotEqual, Question, QuestionQuestion, Arrow, At,
    Equal, EqualEqual, BangEqual, Less, LessEqual, Greater, GreaterEqual,
    Plus, Minus, Star, Slash, Percent, Amp, Pipe, Caret, Tilde, Bang, LessLess, GreaterGreater,
    AmpAmp, PipePipe, PlusPlus, MinusMinus,
    PlusEqual, MinusEqual, StarEqual, SlashEqual, PercentEqual, AmpEqual, PipeEqual, CaretEqual,
    LessLessEqual, GreaterGreaterEqual, QuestionQuestionEqual,

    // The spelling used in messages and C output.
    function text(self: Tok): str {
        for (const item of KEYWORDS) {
            if (item.1 == self) { return item.0; }
        }
        for (const item of OPERATORS) {
            if (item.1 == self) { return item.0; }
        }
        return match (self) {
            Eof => "end of file",
            Ident => "identifier",
            Str => "string",
            Int => "integer",
            _ => "token",
        };
    }
}

const KEYWORDS = [
    ("import", Tok.Import), ("export", Tok.Export), ("from", Tok.From), ("as", Tok.As),
    ("function", Tok.Function), ("let", Tok.Let), ("const", Tok.Const), ("comptime", Tok.Comptime),
    ("struct", Tok.Struct), ("enum", Tok.Enum), ("interface", Tok.Interface), ("extend", Tok.Extend),
    ("implements", Tok.Implements), ("extends", Tok.Extends), ("if", Tok.If), ("else", Tok.Else),
    ("while", Tok.While), ("for", Tok.For), ("of", Tok.Of), ("match", Tok.Match), ("return", Tok.Return),
    ("break", Tok.Break), ("continue", Tok.Continue), ("defer", Tok.Defer), ("unsafe", Tok.Unsafe),
    ("extern", Tok.Extern), ("true", Tok.True), ("false", Tok.False), ("null", Tok.Null),
    ("private", Tok.Private), ("readonly", Tok.Readonly), ("type", Tok.Type), ("dyn", Tok.Dyn),
    ("async", Tok.Async), ("await", Tok.Await), ("kernel", Tok.Kernel), ("mut", Tok.Mut),
];

// The token of a word, which is an identifier unless it is a keyword.
export function keywordOf(word: str): Tok {
    for (const item of KEYWORDS) { if (item.0 == word) { return item.1; } }
    return Tok.Ident;
}

const NUMBER_TYPES = ["i8", "i16", "i32", "i64", "isize", "u8", "u16", "u32", "u64", "usize", "f32", "f64"];

// Longer operators come before their prefixes.
const OPERATORS = [
    ("<<=", Tok.LessLessEqual), (">>=", Tok.GreaterGreaterEqual), ("..=", Tok.DotDotEqual),
    ("??=", Tok.QuestionQuestionEqual),
    ("=>", Tok.Arrow), ("==", Tok.EqualEqual), ("!=", Tok.BangEqual), ("<=", Tok.LessEqual),
    (">=", Tok.GreaterEqual), ("&&", Tok.AmpAmp), ("||", Tok.PipePipe), ("??", Tok.QuestionQuestion),
    ("++", Tok.PlusPlus), ("--", Tok.MinusMinus), ("+=", Tok.PlusEqual), ("-=", Tok.MinusEqual),
    ("*=", Tok.StarEqual), ("/=", Tok.SlashEqual), ("%=", Tok.PercentEqual), ("&=", Tok.AmpEqual),
    ("|=", Tok.PipeEqual), ("^=", Tok.CaretEqual), ("<<", Tok.LessLess), (">>", Tok.GreaterGreater),
    ("..", Tok.DotDot), ("(", Tok.LeftParen), (")", Tok.RightParen), ("{", Tok.LeftBrace),
    ("}", Tok.RightBrace), ("[", Tok.LeftBracket), ("]", Tok.RightBracket), (";", Tok.Semicolon),
    (",", Tok.Comma), (":", Tok.Colon), (".", Tok.Dot), ("?", Tok.Question), ("=", Tok.Equal),
    ("<", Tok.Less), (">", Tok.Greater), ("+", Tok.Plus), ("-", Tok.Minus), ("*", Tok.Star),
    ("/", Tok.Slash), ("%", Tok.Percent), ("&", Tok.Amp), ("|", Tok.Pipe), ("^", Tok.Caret),
    ("~", Tok.Tilde), ("!", Tok.Bang), ("@", Tok.At),
];

// Words that name language features only in specific positions.
export function isContextual(kind: Tok): bool {
    return match (kind) {
        From | Of | Type | Kernel | Await | Async => true,
        _ => false,
    };
}

export struct Token {
    kind: Tok;
    // Interned text of identifiers and literals.
    symbol: u32;
    // Integer value. Template chunks store 1 when they resume after an expression.
    value: u64;
    start: u32;
    end: u32;
}

export struct Failure {}

function isWord(byte: u8): bool {
    return byte >= 'a' && byte <= 'z' || byte >= 'A' && byte <= 'Z' || byte >= '0' && byte <= '9' || byte == '_';
}

struct Lexer {
    sources: &mut Sources;
    symbols: &mut Symbols;
    text: String;
    base: u32;
    at: usize;
    tokens: Vector<Token>;
    // Keyword and operator lookup tables indexed by first byte would also
    // work, but a map of interned symbols keeps the lists above in one place.
    keywords: Map<u32, Tok>;
    // Unclosed brace counts of nested template expressions.
    templates: Vector<u32>;

    function peek(self: &Lexer, ahead: usize): u8 {
        const at = self.at + ahead;
        return at < self.text.length ? self.text[at] : 0;
    }

    function fail(self: &mut Lexer, at: usize, message: str): Result<void, Failure> {
        const start = self.base + at as u32;
        self.sources.error(start, start + 1, String.from(message));
        return Err(Failure {});
    }

    function push(self: &mut Lexer, kind: Tok, symbol: u32, value: u64, start: usize): void {
        self.tokens.push(Token {
            kind: kind,
            symbol: symbol,
            value: value,
            start: self.base + start as u32,
            end: self.base + self.at as u32,
        });
    }

    function skipTrivia(self: &mut Lexer): Result<void, Failure> {
        while (self.at < self.text.length) {
            const byte = self.peek(0);
            if (byte == ' ' || byte >= 9 && byte <= 13) {
                self.at += 1;
            } else if (byte == '/' && self.peek(1) == '/') {
                while (self.at < self.text.length && self.peek(0) != '\n') { self.at += 1; }
            } else if (byte == '/' && self.peek(1) == '*') {
                const start = self.at;
                self.at += 2;
                while (self.peek(0) != '*' || self.peek(1) != '/') {
                    if (self.at >= self.text.length) { return self.fail(start, "unterminated block comment"); }
                    self.at += 1;
                }
                self.at += 2;
            } else {
                break;
            }
        }
        return Ok();
    }

    function token(self: &mut Lexer): Result<bool, Failure> {
        self.skipTrivia()?;
        const start = self.at;
        if (start >= self.text.length) {
            self.push(Tok.Eof, 0, 0, start);
            return Ok(false);
        }
        const byte = self.peek(0);
        if (byte == 'c' && self.peek(1) == '"') {
            self.at += 1;
            const symbol = self.quoted('"', true)?;
            self.push(Tok.CStr, symbol, 0, start);
        } else if (isWord(byte) && !(byte >= '0' && byte <= '9')) {
            while (isWord(self.peek(0))) { self.at += 1; }
            const symbol = self.symbols.add(self.text[start..self.at]);
            const kind = self.keywords.get(symbol);
            self.push(kind == null ? Tok.Ident : *kind!, symbol, 0, start);
        } else if (byte >= '0' && byte <= '9') {
            self.number(start)?;
        } else if (byte == '"') {
            const symbol = self.quoted('"', false)?;
            self.push(Tok.Str, symbol, 0, start);
        } else if (byte == '\'') {
            const symbol = self.quoted('\'', false)?;
            let scalars = self.symbols.text(symbol).chars();
            const first = scalars.next();
            if (first == null || scalars.next() != null) {
                self.fail(start, "a character literal contains exactly one character")?;
            }
            self.push(Tok.Char, symbol, first! as u64, start);
        } else if (byte == '`') {
            self.at += 1;
            self.template(start, 0)?;
        } else if (byte == '}' && self.templates.length > 0 && self.templates[self.templates.length - 1] == 0) {
            self.templates.pop();
            self.at += 1;
            self.template(start, 1)?;
        } else {
            self.operator(start)?;
        }
        return Ok(true);
    }

    function operator(self: &mut Lexer, start: usize): Result<void, Failure> {
        const first = self.peek(0);
        const second = self.peek(1);
        const third = self.peek(2);
        for (const item of OPERATORS) {
            const text = item.0;
            if (text[0] != first || text.length > 1 && text[1] != second || text.length > 2 && text[2] != third) {
                continue;
            }
            if (self.templates.length > 0) {
                const last = self.templates.length - 1;
                if (item.1 == Tok.LeftBrace) { self.templates[last] += 1; }
                if (item.1 == Tok.RightBrace) { self.templates[last] -= 1; }
            }
            self.at += text.length;
            self.push(item.1, 0, 0, start);
            return Ok();
        }
        if (first == '#' && !self.templates.isEmpty() && self.tokens.last() is Some(before) && before.kind == Tok.Colon) {
            // The parser explains the format in `${value:#x}`.
            self.at += 1;
            self.push(Tok.Notation, 0, 0, start);
            return Ok();
        }
        if (first == '\\' && self.tokens.last() is Some(before) && before.kind == Tok.Slash) {
            return self.fail(start, "a regular expression is written as text, as in 'Regex.parse(\"\\\\s+\")?'");
        }
        return self.fail(start, first == '#' ? wrongHash(self.text[start + 1..]) : "unexpected character");
    }

    function number(self: &mut Lexer, start: usize): Result<void, Failure> {
        // Tuple members such as `pair.0.1` are not floats.
        const member = self.tokens.length > 0 && self.tokens[self.tokens.length - 1].kind == Tok.Dot;
        let base: u32 = 10;
        if (self.peek(0) == '0') {
            const mark = self.peek(1);
            base = mark == 'x' ? 16 : mark == 'b' ? 2 : mark == 'o' ? 8 : 10;
            if (base != 10) { self.at += 2; }
        }
        let float = false;
        let digits = String.new();
        while (true) {
            const byte = self.peek(0);
            if (isWord(byte)) {
                if (byte != '_') { digits.pushAscii(byte); }
                self.at += 1;
                if (base == 10 && !member && (byte == 'e' || byte == 'E')) {
                    float = true;
                    const sign = self.peek(0);
                    if (sign == '+' || sign == '-') {
                        digits.pushAscii(sign);
                        self.at += 1;
                    }
                }
            } else if (byte == '.' && base == 10 && !float && !member && self.peek(1) >= '0' && self.peek(1) <= '9') {
                float = true;
                digits.pushAscii('.');
                self.at += 1;
            } else {
                break;
            }
        }
        const symbol = self.symbols.add(&digits);
        if (float) {
            if (digits.parseF64() == null) { return self.fail(start, &self.wrongNumber(start, "malformed float literal")); }
            self.push(Tok.Float, symbol, 0, start);
            return Ok();
        }
        const value = digits.parseU64Base(base);
        if (value == null) {
            if (self.peek(0) == '}' && !self.templates.isEmpty() && isNotation(&digits)) {
                self.push(Tok.Notation, 0, 0, start);
                return Ok();
            }
            return self.fail(start, &self.wrongNumber(start, "malformed or out-of-range integer literal"));
        }
        self.push(Tok.Int, symbol, value!, start);
        return Ok();
    }

    // Name the way to write a number such as `10u8`, which has its type at the end in other languages.
    function wrongNumber(self: &Lexer, start: usize, otherwise: str): String {
        const text = self.text[start..self.at];
        for (const name of NUMBER_TYPES) {
            if (!text.endsWith(name) || text.length == name.length) { continue; }
            let end = text.length - name.length;
            if (text[end - 1] == '_') { end -= 1; }
            return `a number has no type at its end, write '${text[0..end]} as ${name}'`;
        }
        return String.from(otherwise);
    }

    function escape(self: &mut Lexer, out: &mut String): Result<void, Failure> {
        const start = self.at;
        const byte = self.peek(1);
        self.at += 2;
        match (byte) {
            'n' => out.pushAscii('\n'),
            't' => out.pushAscii('\t'),
            'r' => out.pushAscii('\r'),
            '0' => out.pushAscii(0),
            '\\' | '"' | '\'' | '`' | '$' => out.pushAscii(byte),
            'x' => {
                if (self.at + 2 > self.text.length) { return self.fail(start, "malformed hex escape"); }
                const value = self.text[self.at..self.at + 2].parseU64Base(16);
                if (value == null || value! > 127) {
                    return self.fail(start, "a hex escape needs two digits up to 7F");
                }
                out.pushAscii(value! as u8);
                self.at += 2;
            },
            'u' => {
                const end = self.text.indexOfFrom("}", self.at);
                if (self.peek(0) != '{' || end == null) { return self.fail(start, "malformed Unicode escape"); }
                const value = self.text[self.at + 1..end!].parseU64Base(16);
                if (value == null || value! > 0x10FFFF || value! >= 0xD800 && value! < 0xE000) {
                    return self.fail(start, "malformed Unicode escape");
                }
                out.pushChar(value! as u32);
                self.at = end! + 1;
            },
            _ => { return self.fail(start, "unknown escape sequence"); },
        }
        return Ok();
    }

    // Copy one possibly multibyte character.
    function character(self: &mut Lexer, out: &mut String): void {
        const start = self.at;
        self.at += 1;
        while ((self.peek(0) & 0xC0) == 0x80) { self.at += 1; }
        out.push(self.text[start..self.at]);
    }

    function quoted(self: &mut Lexer, quote: u8, forC: bool): Result<u32, Failure> {
        const start = self.at;
        self.at += 1;
        let out = String.new();
        while (true) {
            const byte = self.peek(0);
            if (self.at >= self.text.length || byte == '\n') { self.fail(start, "unterminated string literal")?; }
            if (byte == quote) { break; }
            if (byte == '\\') { self.escape(&mut out)?; } else { self.character(&mut out); }
        }
        self.at += 1;
        if (forC && out.contains("\0")) { self.fail(start, "a C string cannot contain a NUL character")?; }
        return Ok(self.symbols.add(&out));
    }

    function template(self: &mut Lexer, start: usize, resumed: u64): Result<void, Failure> {
        let out = String.new();
        while (true) {
            if (self.at >= self.text.length) { return self.fail(start, "unterminated template literal"); }
            const byte = self.peek(0);
            const last = byte == '`';
            if (last || byte == '$' && self.peek(1) == '{') {
                self.at += last ? 1 : 2;
                const symbol = self.symbols.add(&out);
                self.push(last ? Tok.TemplateTail : Tok.TemplateHead, symbol, resumed, start);
                if (!last) { self.templates.push(0); }
                return Ok();
            }
            if (byte == '\\') { self.escape(&mut out)?; } else { self.character(&mut out); }
        }
        return Ok();
    }
}

// Split one file into tokens ending with Eof. Errors are reported to `sources`.
export function lex(sources: &mut Sources, symbols: &mut Symbols, file: usize): Result<Vector<Token>, Failure> {
    let keywords = Map<u32, Tok>.new();
    for (const item of KEYWORDS) { keywords.set(symbols.add(item.0), item.1); }
    const text = sources.files[file].text.clone();
    const base = sources.files[file].base;
    // Editors on Windows can mark a file as UTF-8 with a byte order mark.
    const mark: usize = text.startsWith("\u{FEFF}") ? 3 : 0;
    let lexer = Lexer {
        sources: sources,
        symbols: symbols,
        text: text,
        base: base,
        at: mark,
        tokens: Vector.new(),
        keywords: keywords,
        templates: Vector.new(),
    };
    while (lexer.token()?) {}
    if (lexer.templates.length > 0) { lexer.fail(lexer.text.length, "unterminated template literal")?; }
    return Ok(lexer.tokens);
}

// Whether the text is a width with the notation of an integer.
function isNotation(text: str): bool {
    const last = text.bytes().last().cloned() ?? return false;
    return "xXboc".bytes().contains(&last) && text[0..text.length - 1].parseU64() != null;
}

// What to write for a line that begins with `#` in other languages.
function wrongHash(rest: str): str {
    if (rest.startsWith("[derive")) { return "name the interfaces at the type, as in 'struct Item implements Clone'"; }
    if (rest.startsWith("[")) { return "attributes begin with '@', as in '@repr(\"C\")'"; }
    if (rest.startsWith("include")) { return "write 'import c \"stdio.h\";' to use a C header"; }
    if (rest.startsWith("define")) { return "write 'const name = value;' for a constant"; }
    return "a comment begins with '//'";
}
