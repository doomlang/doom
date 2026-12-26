//! Conservative source formatting over verified token boundaries.
use crate::{
    lexer::{Kind, lex},
    parser::parse_tokens,
    source::{Diagnostic, Source},
    syntax::Tree,
};

pub(crate) fn format(source: &Source, indent: &str) -> Result<String, Vec<Diagnostic>> {
    let tokens = lex(source).map_err(|error| vec![error])?;
    parse_tokens(source, &mut Tree::default(), tokens.clone())?;
    let text = source.text();
    let mut formatted = String::with_capacity(text.len());
    let mut first = 0;
    let mut depth = 0usize;
    let mut offset = 0;
    for line in text.split_inclusive('\n') {
        let end = offset + line.len();
        let start = first;
        while tokens[first].kind != Kind::Eof && (tokens[first].span.start as usize) < end {
            first += 1;
        }
        let line_tokens = &tokens[start..first];
        if let Some(token) = line_tokens.first() {
            let prefix = token.span.start as usize - offset;
            if line[..prefix]
                .bytes()
                .all(|byte| matches!(byte, b' ' | b'\t'))
            {
                let closing = line_tokens
                    .iter()
                    .take_while(|token| token.kind == Kind::CloseBrace)
                    .count();
                for _ in 0..depth.saturating_sub(closing) {
                    formatted.push_str(indent);
                }
                formatted.push_str(&line[prefix..]);
            } else {
                formatted.push_str(line);
            }
        } else {
            // Comment-only lines and multiline comment interiors are trivia.
            formatted.push_str(line);
        }
        for token in line_tokens {
            match token.kind {
                Kind::OpenBrace => depth += 1,
                Kind::CloseBrace => depth = depth.saturating_sub(1),
                _ => {}
            }
        }
        offset = end;
    }
    if !formatted.is_empty() && !formatted.ends_with('\n') {
        formatted.push_str(if text.contains("\r\n") { "\r\n" } else { "\n" });
    }
    Ok(formatted)
}
