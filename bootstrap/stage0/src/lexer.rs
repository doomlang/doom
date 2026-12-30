//! Tokens for the DOOM language. Positions index the concatenated source space.

use std::collections::HashMap;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Tok {
    Eof,
    Ident,
    Int,
    Float,
    Char,
    Str,
    CStr,
    /// A template chunk followed by an embedded expression.
    TemplateHead,
    /// The final template chunk.
    TemplateTail,
    Punct,
}

#[derive(Clone, Copy, Debug)]
pub struct Token {
    pub tok: Tok,
    /// Interned text for identifiers, literals, and punctuation.
    pub sym: u32,
    pub int: u64,
    pub start: u32,
    pub end: u32,
}

#[derive(Default)]
pub struct Symbols {
    map: HashMap<Vec<u8>, u32>,
    list: Vec<Vec<u8>>,
}

impl Symbols {
    pub fn add(&mut self, text: &[u8]) -> u32 {
        if let Some(&id) = self.map.get(text) {
            return id;
        }
        let id = self.list.len() as u32;
        self.map.insert(text.to_vec(), id);
        self.list.push(text.to_vec());
        id
    }
    pub fn find(&self, text: &str) -> Option<u32> {
        self.map.get(text.as_bytes()).copied()
    }
    pub fn bytes(&self, id: u32) -> &[u8] {
        &self.list[id as usize]
    }
    pub fn text(&self, id: u32) -> &str {
        std::str::from_utf8(&self.list[id as usize]).unwrap_or("?")
    }
}

pub struct Error {
    pub pos: u32,
    pub message: String,
}

pub fn fail<T>(pos: u32, message: impl Into<String>) -> Result<T, Error> {
    Err(Error {
        pos,
        message: message.into(),
    })
}

const PUNCTUATION: &[&str] = &[
    "<<=", ">>=", "..=", "=>", "==", "!=", "<=", ">=", "&&", "||", "??", "++", "--", "+=", "-=",
    "*=", "/=", "%=", "&=", "|=", "^=", "<<", ">>", "..", "(", ")", "{", "}", "[", "]", ";", ",",
    ":", ".", "?", "=", "<", ">", "+", "-", "*", "/", "%", "&", "|", "^", "~", "!", "@",
];

pub struct Lexer<'a> {
    text: &'a [u8],
    at: usize,
    base: u32,
    symbols: &'a mut Symbols,
    tokens: Vec<Token>,
    /// Open brace counts for nested template expressions.
    templates: Vec<u32>,
}

pub fn lex(text: &[u8], base: u32, symbols: &mut Symbols) -> Result<Vec<Token>, Error> {
    let mut lexer = Lexer {
        text,
        at: 0,
        base,
        symbols,
        tokens: Vec::new(),
        templates: Vec::new(),
    };
    while lexer.next()? {}
    Ok(lexer.tokens)
}

fn is_word(byte: u8) -> bool {
    byte.is_ascii_alphanumeric() || byte == b'_'
}

impl Lexer<'_> {
    fn peek(&self, ahead: usize) -> u8 {
        self.text.get(self.at + ahead).copied().unwrap_or(0)
    }

    fn push(&mut self, tok: Tok, sym: u32, int: u64, start: usize) {
        self.tokens.push(Token {
            tok,
            sym,
            int,
            start: self.base + start as u32,
            end: self.base + self.at as u32,
        });
    }

    fn err<T>(&self, at: usize, message: &str) -> Result<T, Error> {
        fail(self.base + at as u32, message)
    }

    fn next(&mut self) -> Result<bool, Error> {
        loop {
            let byte = self.peek(0);
            if self.at < self.text.len() && byte.is_ascii_whitespace() {
                self.at += 1;
            } else if byte == b'/' && self.peek(1) == b'/' {
                while self.at < self.text.len() && self.peek(0) != b'\n' {
                    self.at += 1;
                }
            } else if byte == b'/' && self.peek(1) == b'*' {
                let start = self.at;
                self.at += 2;
                while !(self.peek(0) == b'*' && self.peek(1) == b'/') {
                    if self.at >= self.text.len() {
                        return self.err(start, "unterminated block comment");
                    }
                    self.at += 1;
                }
                self.at += 2;
            } else {
                break;
            }
        }
        let start = self.at;
        if start >= self.text.len() {
            self.push(Tok::Eof, 0, 0, start);
            return Ok(false);
        }
        let byte = self.peek(0);
        if byte == b'c' && self.peek(1) == b'"' {
            self.at += 1;
            let sym = self.quoted(b'"')?;
            self.push(Tok::CStr, sym, 0, start);
        } else if byte.is_ascii_alphabetic() || byte == b'_' {
            while is_word(self.peek(0)) {
                self.at += 1;
            }
            let sym = self.symbols.add(&self.text[start..self.at]);
            self.push(Tok::Ident, sym, 0, start);
        } else if byte.is_ascii_digit() {
            self.number(start)?;
        } else if byte == b'"' {
            let sym = self.quoted(b'"')?;
            self.push(Tok::Str, sym, 0, start);
        } else if byte == b'\'' {
            let sym = self.quoted(b'\'')?;
            let bytes = self.symbols.bytes(sym).to_vec();
            let text = std::str::from_utf8(&bytes).unwrap_or("");
            let mut chars = text.chars();
            let value = match (chars.next(), chars.next()) {
                (Some(value), None) => value as u64,
                _ if bytes.len() == 1 => bytes[0] as u64,
                _ => return self.err(start, "character literal requires one character"),
            };
            self.push(Tok::Char, sym, value, start);
        } else if byte == b'`' {
            self.at += 1;
            self.template(start)?;
        } else if byte == b'}' && self.templates.last() == Some(&0) {
            self.templates.pop();
            self.at += 1;
            self.template(start)?;
        } else {
            let rest = &self.text[start..];
            let Some(op) = PUNCTUATION
                .iter()
                .find(|op| rest.starts_with(op.as_bytes()))
            else {
                return self.err(start, "unexpected character");
            };
            if let Some(depth) = self.templates.last_mut() {
                if *op == "{" {
                    *depth += 1;
                } else if *op == "}" {
                    *depth -= 1;
                }
            }
            self.at += op.len();
            let sym = self.symbols.add(op.as_bytes());
            self.push(Tok::Punct, sym, 0, start);
        }
        Ok(true)
    }

    fn number(&mut self, start: usize) -> Result<(), Error> {
        let after_dot = self
            .tokens
            .last()
            .is_some_and(|token| token.tok == Tok::Punct && self.symbols.bytes(token.sym) == b".");
        let radix = match self.peek(1) {
            b'x' if self.peek(0) == b'0' => 16,
            b'b' if self.peek(0) == b'0' => 2,
            b'o' if self.peek(0) == b'0' => 8,
            _ => 10,
        };
        if radix != 10 {
            self.at += 2;
        }
        let mut float = false;
        loop {
            let byte = self.peek(0);
            if is_word(byte) {
                if radix == 10 && (byte == b'e' || byte == b'E') && !after_dot {
                    float = true;
                    if matches!(self.peek(1), b'+' | b'-') {
                        self.at += 1;
                    }
                }
                self.at += 1;
            } else if byte == b'.'
                && radix == 10
                && !float
                && !after_dot
                && self.peek(1).is_ascii_digit()
            {
                float = true;
                self.at += 1;
            } else {
                break;
            }
        }
        let digits: Vec<u8> = self.text[start..self.at]
            .iter()
            .copied()
            .filter(|&byte| byte != b'_')
            .collect();
        let text = String::from_utf8_lossy(&digits).into_owned();
        let sym = self.symbols.add(text.as_bytes());
        if float {
            if text.parse::<f64>().is_err() {
                return self.err(start, "malformed float literal");
            }
            self.push(Tok::Float, sym, 0, start);
            return Ok(());
        }
        let digits = if radix == 10 { &text[..] } else { &text[2..] };
        match u64::from_str_radix(digits, radix) {
            Ok(value) => self.push(Tok::Int, sym, value, start),
            Err(_) => return self.err(start, "malformed or out-of-range integer literal"),
        }
        Ok(())
    }

    fn escape(&mut self, out: &mut Vec<u8>) -> Result<(), Error> {
        let start = self.at;
        self.at += 1;
        let byte = self.peek(0);
        self.at += 1;
        match byte {
            b'n' => out.push(b'\n'),
            b't' => out.push(b'\t'),
            b'r' => out.push(b'\r'),
            b'0' => out.push(0),
            b'\\' | b'"' | b'\'' | b'`' | b'$' => out.push(byte),
            b'x' => {
                let digits = self.text.get(self.at..self.at + 2).unwrap_or(b"");
                let digits = std::str::from_utf8(digits).unwrap_or("");
                let Ok(value) = u8::from_str_radix(digits, 16) else {
                    return self.err(start, "malformed hex escape");
                };
                out.push(value);
                self.at += 2;
            }
            b'u' => {
                let end = self.text[self.at..].iter().position(|&byte| byte == b'}');
                let digits = end
                    .filter(|_| self.peek(0) == b'{')
                    .map_or(&b""[..], |end| &self.text[self.at + 1..self.at + end]);
                let digits = std::str::from_utf8(digits).unwrap_or("");
                let scalar = u32::from_str_radix(digits, 16)
                    .ok()
                    .and_then(char::from_u32);
                let Some(scalar) = scalar else {
                    return self.err(start, "malformed Unicode escape");
                };
                out.extend(scalar.encode_utf8(&mut [0; 4]).as_bytes());
                self.at += digits.len() + 2;
            }
            _ => return self.err(start, "unknown escape sequence"),
        }
        Ok(())
    }

    fn quoted(&mut self, quote: u8) -> Result<u32, Error> {
        let start = self.at;
        self.at += 1;
        let mut out = Vec::new();
        loop {
            if self.at >= self.text.len() || self.peek(0) == b'\n' {
                return self.err(start, "unterminated string literal");
            }
            let byte = self.peek(0);
            if byte == quote {
                self.at += 1;
                return Ok(self.symbols.add(&out));
            }
            if byte == b'\\' {
                self.escape(&mut out)?;
            } else {
                out.push(byte);
                self.at += 1;
            }
        }
    }

    fn template(&mut self, start: usize) -> Result<(), Error> {
        // A chunk that resumes after an embedded expression starts at its brace.
        let resumed = u64::from(self.text[start] == b'}');
        let mut out = Vec::new();
        loop {
            if self.at >= self.text.len() {
                return self.err(start, "unterminated template literal");
            }
            let byte = self.peek(0);
            if byte == b'`' {
                self.at += 1;
                let sym = self.symbols.add(&out);
                self.push(Tok::TemplateTail, sym, resumed, start);
                return Ok(());
            }
            if byte == b'$' && self.peek(1) == b'{' {
                self.at += 2;
                let sym = self.symbols.add(&out);
                self.push(Tok::TemplateHead, sym, resumed, start);
                self.templates.push(0);
                return Ok(());
            }
            if byte == b'\\' {
                self.escape(&mut out)?;
            } else {
                out.push(byte);
                self.at += 1;
            }
        }
    }
}
