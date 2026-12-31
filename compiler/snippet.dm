// Turns pieces of code into programs. Declarations stay at the top level, and
// statements become the body of `main`. Line numbers in messages are those of
// the piece.
import { lex, Tok, Token } from "./lexer.dm";
import { Sources } from "./source.dm";
import { Symbols } from "./symbols.dm";

export struct Snippet {
    // The complete program. Its lines occur twice, once with declarations and
    // once with statements.
    text: String;
    // Lines before the numbers start over, or zero for a program that was
    // complete already.
    period: u32;
    // Whether the last statement was an expression without a semicolon.
    hasValue: bool;
}

// What to do with a final expression without a semicolon.
export enum Final { Print, Inspect, Discard }

struct Range { start: usize; end: usize; }

struct Outline {
    declarations: Vector<Range>;
    // Where the final expression starts, or the length of the text.
    value: usize;
    hasMain: bool;
    hasStatements: bool;
    awaits: bool;
}

function startsDeclaration(symbols: &Symbols, tokens: []Token, at: usize): bool {
    const next = tokens[(at + 1).min(tokens.length - 1)];
    const word = symbols.text(tokens[at].symbol);
    return match (tokens[at].kind) {
        Import | Export | Function | Struct | Enum | Interface | Extend | Extern | At => true,
        Comptime => next.kind == Tok.Const,
        Type => next.kind == Tok.Ident,
        Async => next.kind == Tok.Function,
        Unsafe => next.kind == Tok.Function || next.kind == Tok.Extern,
        // Constants in capitals belong to the whole program.
        Const => next.kind == Tok.Ident && isConstantName(symbols.text(next.symbol)),
        Ident => word == "test" && next.kind == Tok.Str || word == "union" && next.kind == Tok.Ident,
        _ => false,
    };
}

function isConstantName(name: str): bool {
    let letters: usize = 0;
    for (const byte of name.bytes()) {
        if (*byte >= 'a' && *byte <= 'z') { return false; }
        if (*byte >= 'A' && *byte <= 'Z') { letters += 1; }
    }
    return letters > 1;
}

// Whether a declaration ends with a brace instead of a semicolon.
function endsWithBrace(tokens: []Token, start: usize): bool {
    for (const at of start..tokens.length) {
        match (tokens[at].kind) {
            Function | Struct | Enum | Interface | Extend => { return true; },
            Extern => { return true; },
            Import | Const | Let | Comptime | Type | Semicolon => { return false; },
            LeftBrace | Star => { return at > start && tokens[start].kind != Tok.Export; },
            Ident if (at == start) => { return true; },
            _ => {},
        }
    }
    return false;
}

// Find the declarations of a text, or return null when it has no valid tokens.
function outline(text: str): Outline | null {
    let sources = Sources.new();
    let symbols = Symbols.new();
    const file = sources.add(String.from("snippet"), String.from("snippet"), String.from(text));
    const tokens = lex(&mut sources, &mut symbols, file).ok();
    if (tokens == null) { return null; }
    const list = tokens!.asSlice();
    const base = sources.files[file].base;
    let out = Outline { declarations: Vector.new(), value: text.length, hasMain: false, hasStatements: false, awaits: false };
    let at: usize = 0;
    while (list[at].kind != Tok.Eof) {
        const start = at;
        const isDeclaration = startsDeclaration(&symbols, list, at);
        const byBrace = isDeclaration ? endsWithBrace(list, at) : isBlock(list, at);
        let depth: usize = 0;
        let isFinished = false;
        while (!isFinished && list[at].kind != Tok.Eof) {
            match (list[at].kind) {
                LeftBrace | LeftParen | LeftBracket | TemplateHead => { if (list[at].kind != Tok.TemplateHead || list[at].value == 0) { depth += 1; } },
                RightBrace | RightParen | RightBracket | TemplateTail => {
                    if (list[at].kind != Tok.TemplateTail || list[at].value == 1) { depth = depth == 0 ? 0 : depth - 1; }
                    const closes = list[at].kind == Tok.RightBrace && depth == 0 && byBrace;
                    // `else` continues a statement.
                    isFinished = closes && list[at + 1].kind != Tok.Else;
                },
                Semicolon => { isFinished = depth == 0; },
                Await => { if (!isDeclaration) { out.awaits = true; } },
                Function if (isDeclaration && depth == 0) => {
                    const next = list[at + 1];
                    if (next.kind == Tok.Ident && symbols.text(next.symbol) == "main") { out.hasMain = true; }
                },
                _ => {},
            }
            at += 1;
            // A declaration on a new line ends an expression.
            if (depth == 0 && !isDeclaration && !isFinished && begins(list[at].kind)) { isFinished = true; }
        }
        const first = (list[start].start - base) as usize;
        const last = (list[at - 1].end - base) as usize;
        if (isDeclaration) {
            out.declarations.push(Range { start: first, end: last });
            continue;
        }
        out.hasStatements = true;
        const isMatch = list[start].kind == Tok.Match;
        out.value = list[at - 1].kind != Tok.Semicolon && (!byBrace || isMatch) ? first : text.length;
    }
    return out;
}

// Words that never continue an expression.
function begins(kind: Tok): bool {
    return match (kind) { Import | Export | Function | Struct | Enum | Interface | Extend => true, _ => false };
}

// Whether a statement ends with its last brace.
function isBlock(tokens: []Token, at: usize): bool {
    return match (tokens[at].kind) {
        If | While | For | Match | LeftBrace | Unsafe | Defer => true,
        Ident => tokens[at + 1].kind == Tok.Colon,
        _ => false,
    };
}

// Copy a range and leave everything else blank. Lines stay where they are.
function blank(text: str, out: &mut String): void {
    for (const byte of text.bytes()) { out.pushAscii(*byte == '\n' ? '\n' : ' '); }
}

export function assemble(text: str, imports: []String, last: Final): Snippet {
    const found = outline(text);
    const extra = imports.join(" ");
    if (found == null || found!.hasMain || !found!.hasStatements) {
        // Keep the lines when imports are added.
        const separator = extra.isEmpty() ? "" : " ";
        return Snippet { text: `${extra}${separator}${text}`, period: 0, hasValue: false };
    }
    const outline = found!;
    let out = String.new();
    let at: usize = 0;
    for (const range of &outline.declarations) {
        blank(text[at..range.start], &mut out);
        out.push(text[range.start..range.end]);
        at = range.end;
    }
    blank(text[at..], &mut out);
    const helper = last == Final.Inspect ? "import { inspect } from \"std/debug\"; " : "";
    out.push(`\n${helper}${extra} ${outline.awaits ? "async " : ""}function main(): void {\n`);
    const period = text.split("\n").count() as u32 + 1;
    let body = String.new();
    at = 0;
    for (const range of &outline.declarations) {
        body.push(text[at..range.start]);
        blank(text[range.start..range.end], &mut body);
        at = range.end;
    }
    body.push(text[at..]);
    const hasValue = outline.value < text.length;
    if (hasValue) {
        const (before, value) = (body[..outline.value].toString(), body[outline.value..].trimEnd().toString());
        body = match (last) {
            Print => `${before}println(${value}\n);`,
            Inspect => `${before}println(inspect(&(${value}\n)));`,
            Discard => `${before}${value}\n;`,
        };
    }
    out.push(&body);
    out.push("\n}\n");
    return Snippet { text: out, period: period, hasValue: hasValue };
}
