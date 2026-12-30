// Warnings about code that has no effect. The checks compare names in the
// token stream, so they can miss problems but do not report used names.
import { Ast, EXPORTED, EXTERN_C, INTRINSIC, Kind } from "./ast.dm";
import { Compiler } from "./compiler.dm";
import { isContextual, lex, Tok, Token } from "./lexer.dm";
import { Severity } from "./source.dm";
import { MAIN } from "./symbols.dm";

// Where a name occurs in one file, in order.
type Occurrences = Map<u32, Vector<u32>>;

function occurrences(tokens: []Token): Occurrences {
    let found = Occurrences.new();
    for (const token of tokens) {
        if (token.kind != Tok.Ident && !isContextual(token.kind)) { continue; }
        const known = found.getMut(token.symbol);
        if (known != null) {
            known!.push(token.start);
        } else {
            let places = Vector<u32>.new();
            places.push(token.start);
            found.set(token.symbol, places);
        }
    }
    return found;
}

// Whether a name occurs after a position and before another.
function usedWithin(found: &Occurrences, name: u32, after: u32, end: u32): bool {
    const places = found.get(name);
    if (places == null) { return false; }
    for (const place of places!) { if (*place > after && *place < end) { return true; } }
    return false;
}

function count(found: &Occurrences, name: u32): usize {
    const places = found.get(name);
    return places == null ? 0 : places!.length;
}

struct Finding {
    start: u32;
    end: u32;
    message: String;
}

extend Compiler {
    // Report unused names in the files of the program itself.
    function lint(self: &mut Compiler): void {
        let findings = Vector<Finding>.new();
        for (const module of 1..self.modules.length) {
            if (!self.modules[module].root) { continue; }
            const file = self.moduleFile(module);
            const tokens = lex(&mut self.sources, &mut self.symbols, file).ok() ?? Vector<Token>.new();
            const found = occurrences(&tokens);
            self.lintImports(module, &found, &mut findings);
            self.lintDeclarations(module, &found, &mut findings);
            self.lintLocals(file, &found, &mut findings);
        }
        for (const finding of &findings) {
            self.sources.report(Severity.Warning, finding.start, finding.end, finding.message.clone());
        }
    }

    private function moduleFile(self: &Compiler, module: usize): usize {
        const path = &self.modules[module].path;
        for (const i of 0..self.sources.files.length) {
            if (self.sources.files[i].path == *path) { return i; }
        }
        return 0;
    }

    private function named(self: &Compiler, start: u32, name: u32, message: String): Finding {
        return Finding { start: start, end: start + self.text(name).length as u32, message: message };
    }

    private function lintImports(self: &Compiler, module: usize, found: &Occurrences, out: &mut Vector<Finding>): void {
        for (const link of &self.modules[module].links) {
            const node = self.ast.get(link.0);
            if (node.d == 1) { continue; }
            for (const n of 0..self.ast.count(node.b) / 3) {
                const name = self.ast.item(node.b, n * 3);
                const alias = self.ast.item(node.b, n * 3 + 1);
                // `{ a as a }` is never written, so an unused name occurs once.
                if (count(found, alias) > 1) { continue; }
                const position = self.ast.item(node.b, n * 3 + 2);
                out.push(self.named(position, name, `unused import '${self.text(alias)}'`));
            }
            // A module can also be imported for the methods it adds to types.
            let hasExtensions = false;
            for (const item of &self.modules[link.1 as usize].items) {
                if (self.ast.get(*item).kind == Kind.Extend) { hasExtensions = true; }
            }
            if (node.c != 0 && !hasExtensions && count(found, node.c) == 1) {
                out.push(Finding { start: node.start, end: node.end, message: `unused import '${self.text(node.c)}'` });
            }
        }
    }

    private function lintDeclarations(self: &Compiler, module: usize, found: &Occurrences, out: &mut Vector<Finding>): void {
        for (const item of &self.modules[module].items) {
            const node = self.ast.get(*item);
            const (what, flags) = match (node.kind) {
                Function => ("function", self.ast.functionInfo(node).flags),
                Struct => ("struct", self.ast.typeInfo(node).flags),
                Enum => ("enum", self.ast.typeInfo(node).flags),
                Interface => ("interface", node.d),
                Alias => ("type", node.d),
                Global => ("constant", node.d),
                _ => ("", EXPORTED),
            };
            if ((flags & (EXPORTED | EXTERN_C | INTRINSIC)) != 0 || node.a == MAIN) { continue; }
            if (self.text(node.a).startsWith("_") || count(found, node.a) != 1) { continue; }
            const start = found.get(node.a)![0];
            out.push(self.named(start, node.a, `unused ${what} '${self.text(node.a)}'`));
        }
    }

    private function lintLocals(self: &Compiler, file: usize, found: &Occurrences, out: &mut Vector<Finding>): void {
        const low = self.sources.files[file].base;
        const high = low + self.sources.files[file].text.length as u32;
        // Children precede their parents, so the first function that contains
        // a binding is the innermost one.
        let waiting = Vector<u32>.new();
        for (const id of 1..self.ast.nodes.length) {
            const node = self.ast.get(id as u32);
            if (node.start < low || node.start > high) { continue; }
            if (node.kind == Kind.Let || node.kind == Kind.ForOf) {
                bindings(&self.ast, node.a, &mut waiting);
                continue;
            }
            if (node.kind != Kind.Function && node.kind != Kind.Test) { continue; }
            const body = node.kind == Kind.Test ? node.b : self.ast.functionInfo(node).body;
            if (body == 0) { continue; }
            const end = self.ast.get(body).end;
            for (const pattern of &waiting) {
                const binding = self.ast.get(*pattern);
                if (self.text(binding.a).startsWith("_") || usedWithin(found, binding.a, binding.start, end)) { continue; }
                out.push(self.named(
                    binding.start,
                    binding.a,
                    `unused variable '${self.text(binding.a)}', write '_' to ignore the value`,
                ));
            }
            waiting.clear();
        }
    }
}

function bindings(ast: &Ast, pattern: u32, out: &mut Vector<u32>): void {
    const node = ast.get(pattern);
    if (node.kind == Kind.BindPattern) { out.push(pattern); }
    if (node.kind == Kind.TuplePattern) {
        for (const i of 0..ast.count(node.a)) { bindings(ast, ast.item(node.a, i), out); }
    }
}
