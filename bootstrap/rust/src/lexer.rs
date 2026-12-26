use crate::source::{Diagnostic, Source, Span};

macro_rules! token_kinds {
    ($($kind:ident),+ $(,)?) => {
        #[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
        #[repr(u8)]
        pub enum Kind { $($kind),+ }

        impl Kind {
            pub(crate) fn from_cache(code: u8) -> Option<Self> {
                const KINDS: &[Kind] = &[$(Kind::$kind),+];
                KINDS.get(usize::from(code)).copied()
            }
        }
    };
}

token_kinds! {
    Eof,
    Ident,
    Int,
    StringLiteral,
    Extern,
    Export,
    Import,
    From,
    Unsafe,
    Function,
    Let,
    Const,
    Return,
    If,
    Else,
    While,
    Break,
    Continue,
    Struct,
    Dot,
    OpenBracket,
    CloseBracket,
    As,
    True,
    False,
    Reserved,
    Unsupported,
    OpenParen,
    CloseParen,
    OpenBrace,
    CloseBrace,
    Colon,
    Semicolon,
    Comma,
    Plus,
    Minus,
    Star,
    Slash,
    Percent,
    Equal,
    EqualEqual,
    Bang,
    BangEqual,
    Less,
    LessEqual,
    Greater,
    GreaterEqual,
    Amp,
    AndAnd,
    OrOr,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Token {
    pub kind: Kind,
    pub span: Span,
}

#[derive(Default)]
pub(crate) enum Device {
    #[default]
    Cpu,
    #[cfg(feature = "gpu")]
    Gpu(crate::gpu::Classifier),
    #[cfg(feature = "gpu")]
    Auto(crate::gpu_schedule::Adaptive),
}

impl Device {
    pub(crate) fn new(mode: &str) -> Result<Self, String> {
        match mode {
            "cpu" => Ok(Self::Cpu),
            #[cfg(feature = "gpu")]
            "auto" => Ok(crate::gpu_schedule::Adaptive::new()?.map_or(Self::Cpu, Self::Auto)),
            #[cfg(not(feature = "gpu"))]
            "auto" => Ok(Self::Cpu),
            #[cfg(feature = "gpu")]
            "gpu" => crate::gpu::Classifier::new().map(Self::Gpu),
            #[cfg(not(feature = "gpu"))]
            "gpu" => Err("GPU compiler mode requires building with --features gpu".into()),
            _ => Err("expected compiler device auto, cpu, or gpu".into()),
        }
    }

    pub(crate) fn lex(&self, source: &Source) -> Result<Vec<Token>, Diagnostic> {
        match self {
            Self::Cpu => lex(source),
            #[cfg(feature = "gpu")]
            Self::Auto(scheduler) => scheduler.lex(source),
            #[cfg(feature = "gpu")]
            Self::Gpu(device) => {
                let flags = device
                    .classify(source.text().as_bytes())
                    .map_err(|error| Diagnostic::new(source.span(0, 0), error))?;
                lex_classified(source, &flags)
            }
        }
    }
}

pub fn lex(source: &Source) -> Result<Vec<Token>, Diagnostic> {
    lex_with::<{ !cfg!(feature = "scalar-lexer") }>(source, None)
}

#[cfg(feature = "gpu")]
pub(crate) fn lex_classified(source: &Source, flags: &[u8]) -> Result<Vec<Token>, Diagnostic> {
    if flags.len() != source.text().len() {
        return Err(Diagnostic::new(
            source.span(0, 0),
            "invalid GPU classification length",
        ));
    }
    lex_with::<true>(source, Some(flags))
}

fn lex_with<const FAST: bool>(
    source: &Source,
    flags: Option<&[u8]>,
) -> Result<Vec<Token>, Diagnostic> {
    use Kind::*;
    let text = source.text();
    let bytes = text.as_bytes();
    let mut tokens = Vec::new();
    let mut cursor = 0;
    while let Some(&byte) = bytes.get(cursor) {
        if flags.is_some_and(|flags| flags[cursor] & 1 != 0) {
            cursor += 1;
            continue;
        }
        let start = cursor;
        cursor += 1;
        let next = bytes.get(cursor).copied();
        let kind = match (byte, next) {
            (b' ', _) | (b'\t', _) | (b'\r', _) | (b'\n', _) if flags.is_none() => continue,
            (b'/', Some(b'/')) => {
                let rest = &bytes[cursor..];
                cursor += if let Some(flags) = flags {
                    flags[cursor..]
                        .iter()
                        .take_while(|&&tag| tag & 2 == 0)
                        .count()
                } else if FAST {
                    let prefix = rest.len().min(64);
                    rest[..prefix]
                        .iter()
                        .position(|&byte| byte == b'\n')
                        .or_else(|| {
                            memchr::memchr(b'\n', &rest[prefix..]).map(|offset| prefix + offset)
                        })
                        .unwrap_or(rest.len())
                } else {
                    rest.iter().take_while(|&&byte| byte != b'\n').count()
                };
                continue;
            }
            (b'/', Some(b'*')) => {
                cursor += 1;
                let rest = &bytes[cursor..];
                let end = if let Some(flags) = flags {
                    flags[cursor..].iter().position(|&tag| tag & 4 != 0)
                } else if FAST {
                    // Preserve a candidate beginning at the prefix boundary.
                    let prefix = rest.len().min(65);
                    rest[..prefix]
                        .windows(2)
                        .position(|pair| pair == b"*/")
                        .or_else(|| {
                            let start = prefix.saturating_sub(1);
                            memchr::memmem::find(&rest[start..], b"*/").map(|offset| start + offset)
                        })
                } else {
                    rest.windows(2).position(|pair| pair == b"*/")
                };
                let Some(end) = end else {
                    return Err(Diagnostic::new(
                        source.span(start, bytes.len()),
                        "unterminated block comment",
                    ));
                };
                cursor += end + 2;
                continue;
            }
            (b'a'..=b'z' | b'A'..=b'Z' | b'_', _) => {
                while bytes
                    .get(cursor)
                    .is_some_and(|b| b.is_ascii_alphanumeric() || *b == b'_')
                {
                    cursor += 1;
                }
                match &text[start..cursor] {
                    "function" => Function,
                    "let" => Let,
                    "const" => Const,
                    "return" => Return,
                    "if" => If,
                    "else" => Else,
                    "while" => While,
                    "break" => Break,
                    "continue" => Continue,
                    "as" => As,
                    "true" => True,
                    "false" => False,
                    "export" => Export,
                    "extern" => Extern,
                    "unsafe" => Unsafe,
                    "import" => Import,
                    "from" => From,
                    "struct" => Struct,
                    "enum" | "interface" | "implements" | "extends" | "for" | "of" | "match"
                    | "null" | "comptime" => Reserved,
                    _ => Ident,
                }
            }
            (b'0'..=b'9', _) => {
                while bytes.get(cursor).is_some_and(u8::is_ascii_digit) {
                    cursor += 1;
                }
                if bytes
                    .get(cursor)
                    .is_some_and(|b| b.is_ascii_alphabetic() || *b == b'_')
                {
                    return Err(Diagnostic::new(
                        source.span(start, cursor + 1),
                        "only plain decimal integer literals are supported",
                    ));
                }
                if text[start..cursor].parse::<u64>().is_err() {
                    return Err(Diagnostic::new(
                        source.span(start, cursor),
                        "integer literal exceeds the bootstrap magnitude limit",
                    ));
                }
                Int
            }
            (b'=', Some(b'=')) => {
                cursor += 1;
                EqualEqual
            }
            (b'!', Some(b'=')) => {
                cursor += 1;
                BangEqual
            }
            (b'<', Some(b'=')) => {
                cursor += 1;
                LessEqual
            }
            (b'>', Some(b'=')) => {
                cursor += 1;
                GreaterEqual
            }
            (b'&', Some(b'&')) => {
                cursor += 1;
                AndAnd
            }
            (b'|', Some(b'|')) => {
                cursor += 1;
                OrOr
            }
            (b'+', Some(b'+'))
            | (b'-', Some(b'-'))
            | (b'=', Some(b'>'))
            | (b'<', Some(b'<'))
            | (b'>', Some(b'>')) => {
                cursor += 1;
                Unsupported
            }
            (b'(', _) => OpenParen,
            (b')', _) => CloseParen,
            (b'{', _) => OpenBrace,
            (b'}', _) => CloseBrace,
            (b':', _) => Colon,
            (b';', _) => Semicolon,
            (b',', _) => Comma,
            (b'+', _) => Plus,
            (b'-', _) => Minus,
            (b'*', _) => Star,
            (b'/', _) => Slash,
            (b'%', _) => Percent,
            (b'=', _) => Equal,
            (b'!', _) => Bang,
            (b'<', _) => Less,
            (b'>', _) => Greater,
            (b'"', _) => {
                while let Some(&next) = bytes.get(cursor) {
                    if matches!(next, b'"' | b'\n' | b'\r' | b'\\' | 0) {
                        break;
                    }
                    cursor += 1;
                }
                if bytes.get(cursor) != Some(&b'"') {
                    return Err(Diagnostic::new(
                        source.span(start, cursor),
                        "expected closing quote in string without escapes",
                    ));
                }
                cursor += 1;
                StringLiteral
            }
            (b'.', _) => Dot,
            (b'[', _) => OpenBracket,
            (b']', _) => CloseBracket,
            (b'&', _) => Amp,
            (b'?' | b'|' | b'^' | b'@', _) => {
                return Err(Diagnostic::new(
                    source.span(start, cursor),
                    "unsupported syntax in the bootstrap subset",
                ));
            }
            _ => {
                let character = text[start..].chars().next().unwrap();
                return Err(Diagnostic::new(
                    source.span(start, start + character.len_utf8()),
                    format!("unexpected character {character:?}"),
                ));
            }
        };
        tokens.push(Token {
            kind,
            span: source.span(start, cursor),
        });
    }
    tokens.push(Token {
        kind: Eof,
        span: source.span(cursor, cursor),
    });
    Ok(tokens)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::source::Sources;
    use std::path::Path;

    fn scan(text: &str) -> Result<Vec<Token>, Diagnostic> {
        lex(Sources::default()
            .add(Path::new("lexer.dm"), text.into())
            .unwrap())
    }

    #[test]
    fn comment_search_matches_scalar_tokens_and_diagnostics() {
        for length in 0..=160 {
            let filler = "x".repeat(length);
            for input in [
                format!("//{filler}雪\nfunction main(): i32 {{ return 42; }}"),
                format!("/*{filler}雪****/const sample = 17;"),
                format!("/*{filler}雪**"),
                format!("//{filler}雪"),
                format!("/*{filler}*/ @"),
            ] {
                let mut sources = Sources::default();
                let source = sources.add(Path::new("comments.dm"), input).unwrap();
                match (
                    lex_with::<true>(source, None),
                    lex_with::<false>(source, None),
                ) {
                    (Ok(fast), Ok(scalar)) => assert_eq!(fast, scalar),
                    (Err(fast), Err(scalar)) => {
                        assert_eq!(fast.span, scalar.span);
                        assert_eq!(fast.message, scalar.message);
                    }
                    pair => panic!("scanner disagreement: {pair:?}"),
                }
            }
        }
    }

    #[test]
    fn recognizes_keywords_comments_and_longest_operators() {
        use Kind::*;
        let tokens = scan("if /* ö */ (name <= 0 && name != 1) // ignore\n return;").unwrap();
        assert_eq!(
            tokens.iter().map(|token| token.kind).collect::<Vec<_>>(),
            [
                If, OpenParen, Ident, LessEqual, Int, AndAnd, Ident, BangEqual, Int, CloseParen,
                Return, Semicolon, Eof
            ]
        );
        assert_eq!(scan("").unwrap()[0].kind, Eof);
    }

    #[test]
    fn rejects_invalid_input() {
        for input in [
            "/*",
            "😐",
            "123suffix",
            "18446744073709551616",
            "\"unterminated",
        ] {
            assert!(scan(input).is_err(), "{input}");
        }
    }
}
