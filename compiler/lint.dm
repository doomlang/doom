// Warnings about code that has no effect. The checks compare names in the
// token stream, so they can miss problems but do not report used names.
import { JSON_ALIAS } from "./derive.dm";
import { Ast, EXPORTED, EXTERN_C, INTRINSIC, Kind } from "./ast.dm";
import { Compiler, Finding } from "./compiler.dm";
import { isContextual, lex, Tok, Token } from "./lexer.dm";
import { Lent } from "./share.dm";
import { Severity, SourceFile, Sources } from "./source.dm";
import { MAIN, Symbols } from "./symbols.dm";
import { replace } from "std/memory";
import { parallelMap } from "std/thread";

// Where a name occurs in one file, in order.
type Occurrences = Map<u32, Vector<u32>>;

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

extend Compiler {
    // Report unused names in the files of the program itself.
    function lint(self: &mut Compiler): void {
        for (const finding of replace(&mut self.findings, Vector.new()).intoIterator()) {
            self.sources.report(Severity.Warning, finding.start, finding.end, finding.message);
        }
        const modules = (1..self.modules.length).filter((module) => self.modules[module].root).collect();
        const lent = Lent.new<Compiler>(self);
        for (const findings of parallelMap(&modules, (module) => lent.get().lintModule(*module)).intoIterator()) {
            for (const finding of findings.intoIterator()) {
                self.sources.report(Severity.Warning, finding.start, finding.end, finding.message);
            }
        }
    }

    private function lintModule(self: &Compiler, module: usize): Vector<Finding> {
        const found = self.occurrences(&self.sources.files[self.modules[module].file]);
        let findings = Vector<Finding>.new();
        self.lintImports(module, &found, &mut findings);
        self.lintDeclarations(module, &found, &mut findings);
        self.lintLocals(module, &found, &mut findings);
        return findings;
    }

    // Where the names of a file occur.
    private function occurrences(self: &Compiler, file: &SourceFile): Occurrences {
        let sources = Sources.new();
        let symbols = Symbols.new();
        const copy = sources.add(String.new(), String.new(), file.text.clone());
        const base = sources.files[copy].base;
        let found = Occurrences.new();
        for (const token of (lex(&mut sources, &mut symbols, copy).ok() ?? Vector<Token>.new()).iterate()) {
            if (token.kind != Tok.Ident && !isContextual(token.kind)) { continue; }
            const name = self.symbols.find(symbols.text(token.symbol));
            const place = token.start - base + file.base;
            const known = found.getMut(name);
            if (known != null) { known!.push(place); } else { found.set(name, Vector.from([place])); }
        }
        return found;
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
                if (count(found, alias) > 1 || self.text(alias) == JSON_ALIAS) { continue; }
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

    private function lintLocals(self: &Compiler, module: usize, found: &Occurrences, out: &mut Vector<Finding>): void {
        const (first, end) = (self.modules[module].firstNode, self.modules[module].endNode);
        const file = &self.sources.files[self.modules[module].file];
        const low = file.base;
        const high = low + file.text.length as u32;
        // Children precede their parents, so the first function that contains
        // a binding is the innermost one.
        let waiting = Vector<u32>.new();
        for (const id of first..end) {
            const node = self.ast.get(id);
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
    if (node.kind == Kind.TuplePattern || node.kind == Kind.ListPattern) {
        for (const i of 0..ast.count(node.a)) { bindings(ast, ast.item(node.a, i), out); }
    }
    if (node.kind == Kind.StructPattern) {
        for (const i of 0..ast.count(node.a)) { bindings(ast, ast.get(ast.item(node.a, i)).b, out); }
    }
}
