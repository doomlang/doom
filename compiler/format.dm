// Source formatting. The formatter keeps the author's line breaks and decides
// indentation and spacing. It works on tokens, so comments always survive.
import { isContextual, lex, Tok } from "./lexer.dm";
import { Sources } from "./source.dm";
import { Symbols } from "./symbols.dm";

enum PieceKind { Token, LineComment, BlockComment }

// A token or comment with what separated it from the piece before.
struct Piece {
    kind: PieceKind;
    tok: Tok;
    start: usize;
    end: usize;
    newlines: u32;
    spaces: u32;
}

// An unclosed bracket.
struct Bracket {
    tok: Tok;
    // Indentation of the line that opened it.
    indent: u32;
    // Whether a statement or operand continues at this level.
    open: bool;
}

function gap(text: str, from: usize, to: usize, pieces: &mut Vector<Piece>): (u32, u32) {
    let newlines: u32 = 0;
    let spaces: u32 = 0;
    let at = from;
    const bytes = text.bytes();
    while (at < to) {
        if (bytes[at] != '/') {
            if (bytes[at] == '\n') {
                newlines += 1;
                spaces = 0;
            } else if (bytes[at] != '\r') {
                spaces += 1;
            }
            at += 1;
            continue;
        }
        const start = at;
        const line = bytes[at + 1] == '/';
        if (line) {
            while (at < to && bytes[at] != '\n') { at += 1; }
        } else {
            at += 2;
            while (bytes[at] != '*' || bytes[at + 1] != '/') { at += 1; }
            at += 2;
        }
        pieces.push(Piece {
            kind: line ? PieceKind.LineComment : PieceKind.BlockComment,
            tok: Tok.None,
            start: start,
            end: at,
            newlines: newlines,
            spaces: spaces,
        });
        newlines = 0;
        spaces = 0;
    }
    return (newlines, spaces);
}

function split(sources: &mut Sources, symbols: &mut Symbols, file: usize): Vector<Piece> | null {
    const tokens = match (lex(sources, symbols, file)) {
        Ok(tokens) => tokens,
        Err(_) => { return null; },
    };
    const base = sources.files[file].base;
    const text = sources.files[file].text.asStr();
    let pieces = Vector<Piece>.new();
    let end: usize = 0;
    let i: usize = 0;
    while (i < tokens.length) {
        const token = tokens[i];
        const start = (token.start - base) as usize;
        const (newlines, spaces) = gap(text, end, start, &mut pieces);
        // Templates are copied as written, including nested expressions.
        let depth: u32 = 0;
        while (true) {
            const part = tokens[i];
            if (part.kind == Tok.TemplateHead && part.value == 0) { depth += 1; }
            if (part.kind == Tok.TemplateTail && part.value == 1) { depth -= 1; }
            end = (part.end - base) as usize;
            i += 1;
            if (depth == 0) { break; }
        }
        pieces.push(Piece {
            kind: PieceKind.Token,
            tok: token.kind,
            start: start,
            end: end,
            newlines: newlines,
            spaces: spaces,
        });
    }
    return pieces;
}

// Whether a token can end an operand, which makes a following sign binary.
function endsOperand(tok: Tok): bool {
    return match (tok) {
        Ident | Int | Float | Char | Str | CStr | TemplateHead | TemplateTail | True | False | Null => true,
        RightParen | RightBracket | RightBrace | Bang | Question => true,
        From | Of | Type | Kernel | Await | Async => true,
        _ => false,
    };
}

// Tokens that end an operand in some places only, as in `[]*const T` and `a ? -b : c`.
function isUnclear(tok: Tok): bool {
    return tok == Tok.RightBracket || tok == Tok.Question || tok == Tok.Bang || isContextual(tok);
}

function isKeyword(tok: Tok): bool {
    return tok >= Tok.Import && tok <= Tok.Mut;
}

// Operators that always stand between two spaces.
function isSpaced(tok: Tok): bool {
    return match (tok) {
        Arrow | Equal | EqualEqual | BangEqual | LessEqual | GreaterEqual | AmpAmp | PipePipe => true,
        QuestionQuestion | Slash | Percent | Pipe | Caret | LessLess | LessLessEqual => true,
        PlusEqual | MinusEqual | StarEqual | SlashEqual | PercentEqual | AmpEqual | PipeEqual | CaretEqual => true,
        GreaterGreaterEqual | QuestionQuestionEqual => true,
        _ => false,
    };
}

function isSign(tok: Tok): bool {
    return tok == Tok.Plus || tok == Tok.Minus || tok == Tok.Star || tok == Tok.Amp;
}

function opens(tok: Tok): bool {
    return tok == Tok.LeftParen || tok == Tok.LeftBracket || tok == Tok.LeftBrace;
}

function closes(tok: Tok): bool {
    return tok == Tok.RightParen || tok == Tok.RightBracket || tok == Tok.RightBrace;
}

// Whether two tokens on one line are separated. `before` precedes `left`, and
// `written` tells whether the author put a space here, which decides where
// tokens alone are ambiguous: `a < b` and `Vector<T>`, `c ? a : b` and `x?`.
function separated(before: Tok, first: Tok, second: Tok, written: bool): bool {
    // Two borrows at once, as in `&&T`.
    const left = first == Tok.AmpAmp && !endsOperand(before) ? Tok.Amp : first;
    const right = second == Tok.AmpAmp && !endsOperand(first) ? Tok.Amp : second;
    if (left == Tok.LeftBrace && right == Tok.RightBrace) { return false; }
    if (right == Tok.Comma || right == Tok.Semicolon) { return false; }
    if (left == Tok.Comma || left == Tok.Semicolon) { return true; }
    if (left == Tok.LeftParen || left == Tok.LeftBracket || right == Tok.RightParen || right == Tok.RightBracket) {
        return false;
    }
    if (left == Tok.Dot || right == Tok.Dot) { return false; }
    if (left == Tok.DotDot || right == Tok.DotDot || left == Tok.DotDotEqual || right == Tok.DotDotEqual) {
        return written;
    }
    if (isSpaced(left) || isSpaced(right)) {
        // `Vector<T>=` never occurs, but `Box<Box<T>>` ends in one token.
        return true;
    }
    if (left == Tok.LeftBrace || right == Tok.RightBrace || right == Tok.LeftBrace) { return true; }
    if (left == Tok.Colon) { return true; }
    if (right == Tok.PlusPlus || right == Tok.MinusMinus) { return false; }
    if (left == Tok.Bang && !endsOperand(before) || left == Tok.Tilde || left == Tok.At) { return false; }
    if (isSign(right) && endsOperand(left) && (written || !isUnclear(left))) { return true; }
    if (left == Tok.Import && right == Tok.Star || left == Tok.Star && right == Tok.As) { return true; }
    if (isSign(left)) {
        // A sign after an operand is binary, otherwise it belongs to its operand.
        return endsOperand(before) && (written || !isUnclear(before));
    }
    if (left == Tok.Await && before == Tok.For) { return true; }
    if (right == Tok.LeftParen && isKeyword(left)) { return written || left == Tok.If || left == Tok.While || left == Tok.For; }
    if (isKeyword(left) && (isKeyword(right) || right == Tok.Ident)) { return true; }
    return written;
}

// Whether a line that follows this token starts something new.
function finishes(tok: Tok): bool {
    return tok == Tok.Semicolon || tok == Tok.RightBrace || tok == Tok.Comma || opens(tok) || tok == Tok.None;
}

function sameTokens(old: []Piece, oldText: str, now: []Piece, nowText: str): bool {
    if (old.length != now.length) { return false; }
    for (const i of 0..old.length) {
        if (old[i].kind != now[i].kind) { return false; }
        const was = oldText[old[i].start..old[i].end];
        const is = nowText[now[i].start..now[i].end];
        if (was.trimEnd() != is.trimEnd()) { return false; }
    }
    return true;
}

// Bytes between the start of the line and a position.
function columnOf(text: str, at: usize): usize {
    const line = text[..at].lastIndexOf("\n");
    return line == null ? at : at - line! - 1;
}

// The token after a position, without comments.
function nextToken(pieces: []Piece, position: usize): Tok {
    for (const piece of pieces[position + 1..]) {
        if (piece.kind == PieceKind.Token) { return piece.tok; }
    }
    return Tok.Eof;
}

function render(text: str, pieces: []Piece): String {
    let out = String.new();
    let brackets = Vector<Bracket>.new();
    // Indentation of the current line.
    let indent: u32 = 0;
    // Indentation of the line that opened the bracket closed last.
    let closed: u32 = 0;
    let before = Tok.None;
    let last = Tok.None;
    let lastKind = PieceKind.Token;
    // How many brackets surround the open attribute, such as `@repr("C")` or
    // `@caller`. A declaration follows it.
    let attribute: usize | null = null;
    let baseOpen = false;
    // Where the trailing comment of the previous line starts, here and in the source.
    let column: usize = 0;
    let oldColumn: usize = 0;
    for (const i of 0..pieces.length) {
        const piece = &pieces[i];
        if (piece.kind == PieceKind.Token && piece.tok == Tok.Eof) { break; }
        const isComment = piece.kind != PieceKind.Token;
        const breaks = i > 0 && piece.newlines > 0;
        if (breaks) {
            out.push("\n");
            // One blank line at most, and none next to a brace.
            const closing = !isComment && closes(piece.tok);
            if (piece.newlines > 1 && !closing && !(opens(last) && lastKind == PieceKind.Token)) { out.push("\n"); }
        }
        if (breaks || i == 0) {
            if (brackets.length == 0) {
                indent = baseOpen && !isComment ? 1 : 0;
            } else {
                const top = &brackets[brackets.length - 1];
                const closing = !isComment && closes(piece.tok);
                const continued = top.open && top.tok == Tok.LeftBrace && !isComment && !closing;
                indent = top.indent + (closing ? 0 : continued ? 2 : 1);
            }
            const at = columnOf(text, piece.start);
            const aligned = column > 0 && piece.newlines == 1 && piece.kind == PieceKind.LineComment && at == oldColumn;
            if (!aligned) { column = 0; }
            out.push(" ".repeat(aligned ? column : indent as usize * 4));
        } else if (isComment) {
            // Authors align trailing comments, so their distance stays.
            if (!(opens(last) && piece.spaces == 0)) { out.push(" ".repeat((piece.spaces as usize).max(1))); }
            column = columnOf(&out, out.length);
            oldColumn = columnOf(text, piece.start);
        } else if (lastKind == PieceKind.BlockComment) {
            if (piece.spaces > 0) { out.push(" "); }
        } else if (separated(before, last, piece.tok, piece.spaces > 0)) {
            out.push(" ");
        }
        const written = text[piece.start..piece.end];
        out.push(piece.kind == PieceKind.LineComment ? written.trimEnd() : written);
        lastKind = piece.kind;
        if (isComment) { continue; }
        if (closes(piece.tok)) { closed = brackets.pop().map((bracket) => bracket.indent) ?? 0; }
        if (piece.tok == Tok.At) { attribute = brackets.length; }
        const isLast = piece.tok == Tok.RightParen || last == Tok.At && nextToken(pieces, i) != Tok.LeftParen;
        const ended = isLast && attribute == brackets.length;
        if (ended) { attribute = null; }
        const open = !finishes(piece.tok) && !ended;
        if (brackets.length == 0) {
            baseOpen = open;
        } else {
            const top = brackets.length - 1;
            brackets[top].open = open;
        }
        if (opens(piece.tok)) {
            // The block after a condition of several lines belongs to the statement.
            const block = piece.tok == Tok.LeftBrace && last == Tok.RightParen;
            brackets.push(Bracket { tok: piece.tok, indent: block ? closed : indent, open: false });
        }
        before = last;
        // In `value is -1` the word is an operator, and otherwise it is a name.
        const isOperator = written == "is" && endsOperand(last) && last != Tok.RightBrace;
        last = isOperator ? Tok.Arrow : piece.tok;
    }
    if (out.length > 0) { out.push("\n"); }
    return out;
}

// Format a source text. Syntax errors are reported to `sources`.
export function format(sources: &mut Sources, path: str, given: str): String | null {
    const text = given.stripPrefix("\u{FEFF}") ?? given;
    let symbols = Symbols.new();
    const file = sources.add(String.from(path), String.from(path), String.from(text));
    const pieces = split(sources, &mut symbols, file);
    if (pieces == null) { return null; }
    let out = render(text, &pieces!);
    // The result must mean the same as the input.
    let check = Sources.new();
    const position = check.add(String.from(path), String.from(path), out.clone());
    const again = split(&mut check, &mut symbols, position);
    if (again == null || !sameTokens(&pieces!, text, &again!, &out)) {
        const base = sources.files[file].base;
        sources.error(base, base + 1, String.from("the formatter would change the meaning of this file"));
        return null;
    }
    const end = text.indexOf("\n");
    if (end == null || end! == 0 || text.bytes()[end! - 1] != '\r') { return out; }
    // Files with the line endings of Windows keep them. Templates that mix
    // both kinds would change, so such a file gets the usual ones.
    const wide = out.replace("\r\n", "\n").replace("\n", "\r\n");
    let last = Sources.new();
    const place = last.add(String.from(path), String.from(path), wide.clone());
    const pieces = split(&mut last, &mut symbols, place);
    return pieces != null && sameTokens(&again!, &out, &pieces!, &wide) ? wide : out;
}
