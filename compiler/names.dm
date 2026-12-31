// Finds every place of the source that means the same declaration.
import { Kind, Node } from "./ast.dm";
import { Compiler } from "./compiler.dm";
import { lex, Tok } from "./lexer.dm";

// A name in the source.
export struct Place {
    start: u32;
    end: u32;
    // `{ name }` in a pattern names a field and a new variable at once.
    part: Part;
}

export enum Part { Whole, Field, Variable }

// A declaration in an outline.
export struct Symbol {
    name: String;
    // A number of the editor protocol.
    kind: i64;
    // The whole declaration, and where its name starts.
    start: u32;
    end: u32;
    place: u32;
}

struct Spot {
    start: u32;
    end: u32;
    target: u32;
    size: u32;
    // The variable that a short field pattern introduces.
    variable: u32;
}

const FAR: u32 = 4294967295;
// More than one type.
const MIXED: u32 = 4294967295;
// Bytes of a type that fit between names.
const LONGEST: usize = 48;

export function isWord(byte: u8): bool {
    return byte >= 'a' && byte <= 'z' || byte >= 'A' && byte <= 'Z' || byte >= '0' && byte <= '9' || byte == '_';
}

extend Compiler {
    // The places in the program itself where a name means a declaration, and
    // one where its meaning is not known, or zero. That happens in generic
    // functions that nothing calls, because those are not checked.
    function placesOf(self: &mut Compiler, target: u32, word: str): (Vector<Place>, u32) {
        let spots = Vector<Spot>.new();
        let byStart = Map<u32, usize>.new();
        let byEnd = Map<u32, usize>.new();
        for (const m of 1..self.modules.length) {
            if (!self.modules[m].root) { continue; }
            const file = self.modules[m].file as usize;
            if (!self.sources.files[file].text.contains(word)) { continue; }
            const tokens = lex(&mut self.sources, &mut self.symbols, file).ok() ?? continue;
            for (const token of &tokens) {
                if (token.kind != Tok.Ident || self.text(token.symbol) != word) { continue; }
                byStart.set(token.start, spots.length);
                byEnd.set(token.end, spots.length);
                spots.push(Spot { start: token.start, end: token.end, target: 0, size: FAR, variable: 0 });
            }
        }
        for (const fact of &self.facts) {
            if (fact.target == 0) { continue; }
            // Types can have arguments after their name, members a value before it.
            for (const at of [byStart.get(fact.start), byEnd.get(fact.end)]) {
                const spot = &mut spots[*(at ?? continue)];
                if (fact.start > spot.start || fact.end < spot.end || fact.end - fact.start >= spot.size) { continue; }
                spot.target = fact.target;
                spot.size = fact.end - fact.start;
            }
        }
        self.resolveImports(word, &byStart, &mut spots);
        for (const id of 1..self.ast.nodes.length) {
            const node = self.ast.nodes[id];
            if (node.kind == Kind.FieldPattern && self.ast.get(node.b).start == node.start) {
                const at = byStart.get(node.start) ?? continue;
                spots[*at].variable = node.b;
                continue;
            }
            const start = self.introduced(&node, word) ?? continue;
            const at = byStart.get(start) ?? continue;
            if (spots[*at].target == 0) { spots[*at].target = id as u32; }
        }
        let places = Vector<Place>.new();
        let unknown: u32 = 0;
        for (const spot of &spots) {
            if (spot.target == target || spot.variable == target) {
                const part = spot.variable == 0 ? Part.Whole : spot.variable == target ? Part.Variable : Part.Field;
                places.push(Place { start: spot.start, end: spot.end, part: part });
            } else if (spot.target == 0 && unknown == 0) {
                unknown = spot.start;
            }
        }
        return (places, unknown);
    }

    // The module whose file contains a node.
    function moduleOf(self: &Compiler, node: u32): usize {
        const found = self.modules.iterate().findIndex((module) => node >= module.firstNode && node < module.endNode);
        return found ?? 0;
    }

    // Where a node introduces a name.
    private function introduced(self: &Compiler, node: &Node, word: str): u32 | null {
        const isName = match (node.kind) {
            BindPattern | Param | Field | TypeParam | Variant | Function | Struct | Enum | Interface | Alias | Global => true,
            _ => false,
        };
        if (!isName || node.a == 0 || self.text(node.a) != word) { return null; }
        return self.nameStart(node);
    }

    // Names in the braces of imports.
    private function resolveImports(self: &Compiler, word: str, byStart: &Map<u32, usize>, spots: &mut Vector<Spot>): void {
        for (const module of &self.modules) {
            for (const (item, source) of &module.links) {
                const node = self.ast.get(*item);
                for (const n of 0..self.ast.count(node.b) / 3) {
                    const name = self.ast.item(node.b, n * 3);
                    if (self.text(name) != word) { continue; }
                    const at = byStart.get(self.ast.item(node.b, n * 3 + 2)) ?? continue;
                    const entity = self.exported(*source, name) ?? continue;
                    spots[*at].target = entity.id;
                }
            }
        }
    }

    // Where the name of a declaration starts, or null if its text has none.
    function nameStart(self: &Compiler, node: &Node): u32 | null {
        const file = &self.sources.files[self.sources.fileOf(node.start)];
        const text = file.text[(node.start - file.base) as usize..(node.end - file.base) as usize];
        const name = self.text(node.a);
        if (name.isEmpty()) { return null; }
        let at: usize = 0;
        while (true) {
            const start = at + (text[at..].indexOf(name) ?? return null);
            const end = start + name.length;
            if ((start == 0 || !isWord(text[start - 1])) && (end == text.length || !isWord(text[end]))) {
                return node.start + start as u32;
            }
            at = end;
        }
        return null;
    }

    // Whether an interface in the program or a library has a method.
    function isInInterface(self: &Compiler, name: u32): bool {
        for (const node of &self.ast.nodes) {
            if (node.kind != Kind.Interface) { continue; }
            if ((0..self.ast.count(node.c)).some((i) => self.ast.get(self.ast.item(node.c, i)).a == name)) { return true; }
        }
        return false;
    }

    // A declaration of a file and what is inside of it.
    function symbolsOf(self: &Compiler, item: u32): Vector<Symbol> {
        let out = Vector<Symbol>.new();
        const node = self.ast.get(item);
        const kind: i64 = match (node.kind) { Function | Test => 12, Struct => 23, Enum => 10, Interface => 11, Alias => 26, Global => 14, _ => 0 };
        if (kind != 0) { self.addSymbol(&node, kind, &mut out); }
        const (inner, methods) = match (node.kind) {
            Struct | Enum => (node.c, self.ast.typeInfo(node).methods),
            Interface | Extend => (0, node.c),
            _ => (0, 0),
        };
        for (const i of 0..self.ast.count(inner)) { self.addSymbol(&self.ast.get(self.ast.item(inner, i)), node.kind == Kind.Enum ? 22 : 8, &mut out); }
        for (const i of 0..self.ast.count(methods)) {
            const method = self.ast.get(self.ast.item(methods, i));
            if (method.start >= node.start && method.end <= node.end) { self.addSymbol(&method, 6, &mut out); }
        }
        return out;
    }

    private function addSymbol(self: &Compiler, node: &Node, kind: i64, out: &mut Vector<Symbol>): void {
        const place = node.kind == Kind.Test ? Some(node.start) : self.nameStart(node);
        const symbol = Symbol { name: String.from(self.text(node.a)), kind: kind, start: node.start, end: node.end, place: place ?? return };
        out.push(symbol);
    }

    // Variables without a written type in a range, as the end of their name
    // and their type. Types that differ between uses of a generic function,
    // or that the value names anyway, are left out.
    function openTypes(self: &Compiler, first: u32, last: u32): Vector<(u32, String)> {
        let spans = Vector<(u32, u32)>.new();
        for (const node of &self.ast.nodes) {
            if (node.end < first || node.start > last) { continue; }
            if (node.kind == Kind.Let && node.b == 0) {
                const pattern = self.ast.get(node.a);
                spans.push((pattern.start, pattern.end));
            } else if (node.kind == Kind.ForOf) {
                const pattern = self.ast.get(node.a);
                spans.push((pattern.start, pattern.end));
            } else if (node.kind == Kind.Closure) {
                for (const i of 0..self.ast.count(node.a)) {
                    const param = self.ast.get(self.ast.item(node.a, i));
                    if (param.b == 0) { spans.push((param.start, param.start + self.text(param.a).length as u32)); }
                }
            }
        }
        let types = Map<u32, (u32, u32)>.new();
        for (const node of &self.ast.nodes) {
            const isName = node.kind == Kind.BindPattern || node.kind == Kind.Param;
            if (!isName || !spans.iterate().some((span) => span.0 <= node.start && node.end <= span.1)) { continue; }
            types.set(node.start, (node.start + self.text(node.a).length as u32, 0));
        }
        for (const fact of &self.facts) {
            if (fact.target != 0 || fact.type == 0) { continue; }
            const known = types.getMut(&fact.start) ?? continue;
            if (known.0 == fact.end) { known.1 = known.1 == 0 || known.1 == fact.type ? fact.type : MIXED; }
        }
        let out = Vector<(u32, String)>.new();
        for (const (_, (end, type)) of &types) {
            if (*type == 0 || *type == MIXED) { continue; }
            const name = self.describe(*type);
            const start = *end;
            const file = &self.sources.files[self.sources.fileOf(start)];
            const value = file.text[(start - file.base) as usize..].trimStart().stripPrefix("=").map((rest) => rest.trimStart());
            const isPlain = value != null && (value!.startsWith(&name) || value!.startsWith("\"") || value!.startsWith("true") || value!.startsWith("false"));
            if (!isPlain) { out.push((start, name.length > LONGEST ? `${name[..LONGEST]}…` : name)); }
        }
        out.sortBy((left, right) => left.0.compare(&right.0));
        return out;
    }
}
