// Reads and lexes files with several threads before they are parsed.
import { lex, Token } from "./lexer.dm";
import { lineStarts, Sources } from "./source.dm";
import { Symbols } from "./symbols.dm";
import { readText } from "std/fs";
import { replace } from "std/memory";
import { IoError } from "std/os";
import { parallelMap } from "std/thread";

// Fewer files than this are not worth the start of threads.
const LEAST: usize = 6;

// A file whose tokens count positions from its own start and name symbols of
// its own. Files with errors have no tokens and are lexed again.
export struct Prepared {
    text: Result<String, IoError>;
    lines: Vector<usize>;
    tokens: Vector<Token>;
    symbols: Symbols;

    // Tokens with the numbers of a program.
    function adopt(self: &mut Prepared, symbols: &mut Symbols, base: u32): Vector<Token> {
        const numbers = self.symbols.addTo(symbols);
        for (const token of self.tokens.asMutSlice()) {
            token.start += base;
            token.end += base;
            token.symbol = numbers[token.symbol];
        }
        return replace(&mut self.tokens, Vector.new());
    }
}

function prepare(path: str): Prepared {
    let symbols = Symbols.new();
    let tokens = Vector<Token>.new();
    let lines = Vector<usize>.new();
    const text = readText(path);
    match (&text) {
        Ok(text) => {
            lines = lineStarts(text);
            let sources = Sources.new();
            const file = sources.add(String.new(), String.new(), text.clone());
            const base = sources.files[file].base;
            tokens = lex(&mut sources, &mut symbols, file).ok() ?? Vector.new();
            for (const token of tokens.asMutSlice()) {
                token.start -= base;
                token.end -= base;
            }
        },
        Err(_) => {},
    }
    return Prepared { text: text, lines: lines, tokens: tokens, symbols: symbols };
}

// Prepare files, or return nothing when there are few.
export function prepareAll(paths: &Vector<String>): Vector<Prepared> {
    return paths.length < LEAST ? Vector.new() : parallelMap(paths, (path) => prepare(path));
}
