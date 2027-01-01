// What can be written at a place in an editor.
//
// The editor asks in the middle of a word. The word becomes the name `PROBE`,
// and the compiler notes what it expects where it finds that name.
import { Ast, Kind } from "./ast.dm";
import { Compiler, EntityKind, Env, Method } from "./compiler.dm";
import { lex, Tok } from "./lexer.dm";
import { parseTokens } from "./parser.dm";
import { Sources } from "./source.dm";
import { AS_STR, EMPTY, Symbols } from "./symbols.dm";
import { ANY, BOOL, ERROR, STR, TypeKind } from "./types.dm";
import { relative } from "std/path";

// Nobody writes this name.
export const PROBE = "doomProbe7e1f";

// Where the unfinished word stands.
export enum Spot { Unknown, Value, Member, Function, Field, Pattern, Type, Import }

export struct Local {
    name: u32;
    type: u32;
}

export struct Probe {
    // The symbol of the unfinished word, or EMPTY.
    name: u32;
    spot: Spot;
    // The module of the code, or of the import.
    module: u32;
    // The type that is expected, or the one whose parts are listed.
    type: u32;
    // The struct or enum if its type is not complete.
    declaration: u32;
    locals: Vector<Local>;
    // Fields that are already there.
    taken: Vector<u32>;

    function new(): Probe {
        return Probe { name: EMPTY, spot: Unknown, module: 0, type: ANY, declaration: 0, locals: Vector.new(), taken: Vector.new() };
    }
}

// Something to offer. Lower ranks come first.
export struct Item {
    label: String;
    kind: i64;
    rank: usize;
    detail: String;
    comment: String;
    // The module to import the name from.
    module: String;
}

// How editors call the kinds of names.
const METHOD: i64 = 2;
const FUNCTION: i64 = 3;
const FIELD: i64 = 5;
const VARIABLE: i64 = 6;
const INTERFACE: i64 = 8;
const MODULE: i64 = 9;
const ENUM: i64 = 13;
const KEYWORD: i64 = 14;
const VARIANT: i64 = 20;
const CONSTANT: i64 = 21;
const STRUCT: i64 = 22;

const KEYWORDS = [
    "as", "async", "await", "break", "comptime", "const", "continue", "defer", "dyn", "else", "enum", "export", "extend",
    "extends", "extern", "false", "for", "from", "function", "if", "implements", "import", "interface", "is", "let", "match",
    "move", "mut", "null", "of", "private", "readonly", "return", "struct", "test", "true", "type", "unsafe", "while",
];

const PRIMITIVES = [
    "i32", "usize", "str", "bool", "f64", "u8", "i64", "u32", "u64", "f32", "void", "i8", "i16", "i128", "u16", "u128",
    "isize", "never",
];

// Put the probe in the place of a word, and add what the unfinished code
// lacks. Of several ways, the one with the fewest syntax errors wins. It is
// null where no name can be, such as in a comment.
export function withProbe(text: str, start: usize, end: usize): String | null {
    const (before, after) = (text[..start], text[end..]);
    const line = after[..after.indexOf("\n") ?? after.length].trim();
    let ways = Vector.of([`${before}${PROBE}${after}`]);
    if (line.isEmpty() || line.startsWith("}")) {
        const closers = openBrackets(before);
        for (const ending of [";", ",", ": 0,", " => 0,", `${closers};`, `${closers} {}`, `${closers};}`, " = 0;", ": i32;"]) {
            ways.push(`${before}${PROBE}${ending}${after}`);
        }
    }
    let best: String | null = null;
    let least: u32 = 4294967295;
    for (const way of ways.intoIterator()) {
        let sources = Sources.new();
        let symbols = Symbols.new();
        const file = sources.add(String.from("probe"), String.from("probe"), way.clone());
        const tokens = lex(&mut sources, &mut symbols, file as usize).ok() ?? continue;
        const name = symbols.find(PROBE);
        // Text and comments have no names.
        if (!tokens.some((token) => token.kind == Tok.Ident && token.symbol == name)) { continue; }
        const _ = parseTokens(&mut Ast.new(), &mut sources, &mut symbols, tokens);
        if (sources.errors >= least) { continue; }
        least = sources.errors;
        best = way;
        if (least == 0) { break; }
    }
    return best;
}

// The brackets that close what a statement opened.
function openBrackets(before: str): String {
    let closers = String.new();
    let nested = 0;
    for (const byte of before.bytes().iterate().reverse()) {
        match (*byte) {
            ';' | '{' | '}' if (nested == 0) => { break; },
            ')' | ']' => { nested += 1; },
            '(' | '[' if (nested > 0) => { nested -= 1; },
            '(' => { closers.push(")"); },
            '[' => { closers.push("]"); },
            _ => {},
        }
    }
    return closers;
}

// The text of a declaration without its body, and the comment above it.
export function declarationText(sources: &Sources, start: u32, end: u32): (String, String) {
    const at = sources.locate(start);
    const file = &sources.files[at.file];
    const stop = ((end - file.base) as usize).min(file.text.length).max(at.lineStart);
    let code = file.text[at.lineStart..stop].trim();
    const block = code.indexOf("{\n");
    if (block != null) { code = code[..block!].trimEnd(); }
    let comment = Vector<str>.new();
    // The comment of several things in one line is about the first one.
    const before = file.text[at.lineStart..(start - file.base) as usize];
    const isFirst = !before.contains("{") && !before.contains(",");
    let line = isFirst ? at.line as usize - 1 : 0;
    while (line > 0) {
        const above = file.text[file.lines[line - 1]..file.lines[line]].trim();
        if (!above.startsWith("//")) { break; }
        comment.push(above[2..].trim());
        line -= 1;
    }
    comment.reverse();
    return (String.from(code), comment.join("\n"));
}

extend Compiler {
    // Note what is expected where the probe stands.
    function notice(self: &mut Compiler, spot: Spot, type: u32, declaration: u32): void {
        // A first look at some code does not know all types.
        if (self.probe.spot == spot && (type == ANY || type == ERROR) && self.probe.type != ANY) { return; }
        self.probe.spot = spot;
        self.probe.type = type;
        self.probe.declaration = declaration;
        self.probe.module = self.frame.module;
        self.probe.taken.clear();
        self.probe.locals.clear();
        if (spot != Value) { return; }
        let depth = self.outer.length;
        while (true) {
            const frame = depth == self.outer.length ? &self.frame : &self.outer[depth];
            for (const binding of frame.bindings.iterate().reverse()) {
                if (binding.name == EMPTY || self.probe.locals.some((local) => local.name == binding.name)) { continue; }
                self.probe.locals.push(Local { name: binding.name, type: binding.type });
            }
            if (!frame.isClosure || depth == 0) { return; }
            depth -= 1;
        }
    }

    // Look at the arguments of a call that does not have all of them yet.
    function noticeArguments(self: &mut Compiler, method: &Method, items: []u32, skip: u32): void {
        const n = self.ast.get(method.node);
        for (const i of 0..items.length) {
            const item = self.ast.get(items[i]);
            const at = i as u32 + skip;
            if (item.kind != Kind.Name || !self.isProbe(item.a) || n.b != 0 || at >= self.ast.count(n.c)) {
                const _ = self.raw(items[i], ANY);
                continue;
            }
            const saved = self.enter(method.module, method.env.clone());
            const type = self.resolve(self.ast.get(self.ast.item(n.c, at)).b);
            self.leave(saved);
            self.notice(Value, type, 0);
        }
    }

    function isProbe(self: &Compiler, name: u32): bool { return name == self.probe.name && name != EMPTY; }

    // Everything that can stand in the place of the probe. `word` is what the
    // word starts with.
    function completions(self: &mut Compiler, word: str, isMember: bool): Vector<Item> {
        let out = Offers { items: Vector.new(), names: Map.new() };
        if (self.probe.spot == Unknown && isMember) { return out.items; }
        const module = self.probe.spot == Unknown && self.modules.length > 1 ? 1 : self.probe.module;
        const saved = self.enter(module, Env.new());
        const type = self.probe.type;
        match (self.probe.spot) {
            Member => { self.offerMembers(self.types.stripReferences(type), 0, &mut out); },
            Function => {
                if (self.types.isInteger(type) || self.types.isFloat(type)) { for (const name of ["MAX", "MIN"]) { out.add(name, CONSTANT, 0); } }
                self.offerFunctions(type, self.probe.declaration, &mut out);
            },
            Field => { self.offerFields(type, &mut out); },
            Pattern => {
                self.offerVariants(type, &mut out);
                if (type == BOOL) { for (const name of ["true", "false"]) { out.add(name, KEYWORD, 0); } }
                if (self.isOption(type)) { out.add("null", KEYWORD, 0); }
            },
            Import => {
                for (const (name, entity) of self.modules[module].exports.iterate().map((entry) => (*entry.0, *entry.1)).collect()) {
                    self.offerEntity(name, entity.kind, entity.id, 0, &mut out);
                }
            },
            Type => {
                for (const name of PRIMITIVES) { out.add(name, KEYWORD, 2); }
                self.offerScope(true, &mut out);
                self.offerImports(word, true, &mut out);
            },
            Value => { self.offerValues(word, &mut out); },
            Unknown => {
                for (const name of KEYWORDS) { out.add(name, KEYWORD, 5); }
                self.offerScope(false, &mut out);
            },
        }
        self.leave(saved);
        return out.items;
    }

    private function offerValues(self: &mut Compiler, word: str, out: &mut Offers): void {
        const want = self.probe.type;
        const plain = want == ANY ? ANY : self.types.stripReferences(want);
        const inner = plain != ANY && self.isOption(plain) ? self.types.argument(plain, 0) : plain;
        if (inner != plain) { out.add("null", KEYWORD, 1); }
        if (inner == BOOL) { for (const name of ["true", "false"]) { out.add(name, KEYWORD, 1); } }
        if (inner != ANY && inner != ERROR) { self.offerVariants(inner, out); }
        for (const local of self.probe.locals.clone()) {
            const fits = want != ANY && (local.type == want || self.types.stripReferences(local.type) == inner);
            const name = self.text(local.name).toString();
            const detail = local.type == ERROR ? String.new() : self.describe(local.type);
            out.addWith(name, VARIABLE, fits ? 0 : 1, detail, String.new());
        }
        if (self.types.kind(inner) == TypeKind.Struct) {
            const declaration = self.types.get(inner).data;
            const name = self.ast.get(declaration).a;
            const entity = self.lookup(name);
            if (entity != null && entity!.id == declaration) { self.offerEntity(name, entity!.kind, entity!.id, 1, out); }
        }
        self.offerScope(false, out);
        for (const name of KEYWORDS) { out.add(name, KEYWORD, 5); }
        self.offerImports(word, false, out);
    }

    // The names of a file and those that every file knows.
    private function offerScope(self: &mut Compiler, onlyTypes: bool, out: &mut Offers): void {
        for (const (module, rank) of [(self.frame.module, 3 as usize), (0, 4)]) {
            const names = rank == 3 ? &self.modules[module].scope : &self.modules[module].exports;
            for (const (name, entity) of names.iterate().map((entry) => (*entry.0, *entry.1)).collect()) {
                if (onlyTypes && entity.kind != EntityKind.Type && entity.kind != EntityKind.Module) { continue; }
                // Interfaces are no values, and the compiler adds the call of this function.
                const isOther = !onlyTypes && entity.kind == EntityKind.Type && self.ast.get(entity.id).kind == Kind.Interface;
                if (isOther || self.text(name) == "finishMain") { continue; }
                self.offerEntity(name, entity.kind, entity.id, rank, out);
            }
        }
    }

    // Names of other modules, which come with an import.
    private function offerImports(self: &mut Compiler, word: str, onlyTypes: bool, out: &mut Offers): void {
        if (word.length < 2) { return; }
        const start = word.toLowerAscii();
        const fits = (name: str): bool => name.toLowerAscii().startsWith(&start) && (!onlyTypes || name.bytes()[0] < 'a');
        const own = &self.modules[self.frame.module];
        for (const module of &self.modules) {
            // Files of the same package find each other by their paths.
            if (module.package != own.package || module.path == own.path || module.path.startsWith(self.standard.asStr())) { continue; }
            for (const (name, _) of &module.exports) {
                if (fits(self.text(*name))) { out.addFrom(self.text(*name), pathBetween(&own.path, &module.path)); }
            }
        }
        for (const (name, modules) of self.standardNames()) {
            if (!fits(name)) { continue; }
            for (const module of modules) { out.addFrom(name, module.clone()); }
        }
    }

    private function offerEntity(self: &Compiler, name: u32, entity: EntityKind, id: u32, rank: usize, out: &mut Offers): void {
        if (entity == EntityKind.Module) { return out.add(self.text(name), MODULE, rank); }
        const kind = match (self.ast.get(id).kind) {
            Function => FUNCTION, Struct => STRUCT, Enum => ENUM, Interface => INTERFACE, Global => CONSTANT, _ => STRUCT,
        };
        self.offerNode(name, id, kind, rank, out);
    }

    private function offerNode(self: &Compiler, name: u32, id: u32, kind: i64, rank: usize, out: &mut Offers): void {
        if (out.has(self.text(name))) { return; }
        const (detail, comment) = self.summary(id);
        out.addWith(self.text(name).toString(), kind, rank, detail, comment);
    }

    // The head of a declaration in one line, and its comment.
    private function summary(self: &Compiler, id: u32): (String, String) {
        const n = self.ast.get(id);
        const body = n.kind == Kind.Function ? self.ast.functionInfo(n).body : 0;
        const (code, comment) = declarationText(&self.sources, n.start, body == 0 ? n.end : self.ast.get(body).start);
        if (n.kind == Kind.Variant) { return (self.sourceText(id).words().collect().join(" "), comment); }
        const head = n.kind == Kind.Struct || n.kind == Kind.Enum || n.kind == Kind.Interface ? code[..code.indexOf("{") ?? code.length] : code.asStr();
        const line = head.words().collect().join(" ");
        return ((line.stripPrefix("export ") ?? line).toString(), comment);
    }

    private function offerVariants(self: &mut Compiler, type: u32, out: &mut Offers): void {
        if (self.types.kind(type) != TypeKind.Enum || self.isOption(type)) { return; }
        const declaration = self.ast.get(self.types.get(type).data);
        for (const id of self.ast.itemsOf(declaration.c)) { self.offerNode(self.ast.get(id).a, id, VARIANT, 0, out); }
    }

    // What follows the name of a type and a dot.
    private function offerFunctions(self: &mut Compiler, type: u32, declaration: u32, out: &mut Offers): void {
        const n = self.ast.get(declaration);
        if (n.kind == Kind.Enum) {
            for (const id of self.ast.itemsOf(n.c)) { self.offerNode(self.ast.get(id).a, id, VARIANT, 0, out); }
        }
        for (const id of self.functionNodes(type, declaration)) { self.offerNode(self.ast.get(id).a, id, FUNCTION, 1, out); }
    }

    // Everything that can follow a dot, like `memberNames`.
    private function offerMembers(self: &mut Compiler, type: u32, depth: usize, out: &mut Offers): void {
        if (type == ERROR || depth > 4) { return; }
        for (const name of self.fieldNames(type).intoIterator()) {
            const field = self.types.kind(type) == TypeKind.Struct ? self.findField(type, self.symbols.add(&name)) : null;
            const detail = field == null ? String.from("usize") : self.describe(field!.type);
            const node = field == null ? 0 : self.ast.item(self.ast.get(self.types.get(type).data).c, field!.index);
            const comment = node == 0 ? String.new() : self.summary(node).1;
            out.addWith(name, FIELD, depth * 2, detail, comment);
        }
        let nodes = self.methodNodes(type);
        const element = self.elementOf(type);
        if (element != ERROR) {
            nodes.append(&self.methodNodes(self.types.slice(element, false)));
            nodes.append(&self.methodNodes(self.types.slice(element, true)));
        }
        if (self.types.kind(type) == TypeKind.Struct && self.viewMethod(type, AS_STR) != null) { nodes.append(&self.methodNodes(STR)); }
        for (const id of nodes) { self.offerNode(self.ast.get(id).a, id, METHOD, depth * 2 + 1, out); }
        self.offerMembers(self.types.stripReferences(self.heldBy(type)), depth + 1, out);
    }

    private function offerFields(self: &mut Compiler, type: u32, out: &mut Offers): void {
        for (const name of self.fieldNames(type).intoIterator()) {
            const symbol = self.symbols.add(&name);
            const field = self.findField(type, symbol);
            if (field == null || self.probe.taken.contains(&symbol)) { continue; }
            const node = self.ast.item(self.ast.get(self.types.get(type).data).c, field!.index);
            out.addWith(name, FIELD, 0, self.describe(field!.type), self.summary(node).1);
        }
    }
}

// The items so far. The first one of a name wins.
struct Offers {
    items: Vector<Item>;
    names: Map<String, bool>;

    function has(self: &Offers, name: str): bool { return self.names.has(name); }
    function add(self: &mut Offers, name: str, kind: i64, rank: usize): void {
        self.addWith(name.toString(), kind, rank, String.new(), String.new());
    }

    function addWith(self: &mut Offers, name: String, kind: i64, rank: usize, detail: String, comment: String): void {
        if (self.has(&name) || name == PROBE) { return; }
        self.names.set(name.clone(), true);
        self.items.push({ label: name, kind, rank, detail, comment, module: String.new() });
    }

    // The same name can come from several modules.
    function addFrom(self: &mut Offers, name: str, module: String): void {
        if (self.has(name)) { return; }
        const kind = name.bytes()[0] < 'a' ? STRUCT : FUNCTION;
        const detail = `import from "${module}"`;
        self.items.push({ label: name.toString(), kind, rank: 7, detail, comment: String.new(), module });
    }
}

// How one file imports another one.
function pathBetween(from: str, to: str): String {
    const path = relative(from[..from.lastIndexOf("/") ?? 0], to);
    return path.startsWith("../") ? path : `./${path}`;
}
