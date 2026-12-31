// The language server: JSON-RPC over standard input and output. Every request
// works on a fresh analysis of the open file, which takes a fraction of a second.
import { Kind } from "./ast.dm";
import { HeaderReader } from "./cimport.dm";
import { Compiler, EntityKind, Fact } from "./compiler.dm";
import * as driver from "./driver.dm";
import { Entry } from "./driver.dm";
import { format } from "./format.dm";
import { lex, Tok } from "./lexer.dm";
import * as lint from "./lint.dm";
import * as packages from "./package.dm";
import { isWord } from "./names.dm";
import { parse } from "./parser.dm";
import { containsWord, Project } from "./project.dm";
import { Sources } from "./source.dm";
import { Symbols } from "./symbols.dm";
import { readSome, writeAll } from "std/io";
import { system } from "std/os";
import { fileName } from "std/path";
import { Json } from "std/json";
import { decodeComponent, encodeComponent } from "std/uri";

const PARSE_ERROR: i64 = -32700;
const UNKNOWN_METHOD: i64 = -32601;
const REQUEST_FAILED: i64 = -32803;

const MOST_SYMBOLS: usize = 500;

const WORDS = [
    "import", "export", "from", "as", "function", "let", "const", "struct", "enum", "interface", "extend", "implements",
    "extends", "if", "else", "while", "for", "of", "match", "return", "break", "continue", "defer", "unsafe", "extern",
    "true", "false", "null", "private", "readonly", "type", "dyn", "mut", "i8", "i16", "i32", "i64", "i128", "u8", "u16",
    "u32", "u64", "u128", "isize", "usize", "f32", "f64", "bool", "char", "str", "void", "never",
];

// Build an object from pairs.
function object(fields: [](str, Json)): Json {
    let out = Json.object();
    for (const (key, value) of fields) { out.set(*key, value.clone()); }
    return out;
}

function listOf(items: []Json): Json {
    let out = Json.array();
    for (const item of items) { out.push(item.clone()); }
    return out;
}

function number(value: usize): Json {
    return Json.Int(value as i64);
}

// Follow a path of object fields.
function find(from: &Json, path: []str): Json {
    let at = from;
    for (const name of path) {
        const next = at.get(*name);
        if (next == null) { return Json.Null; }
        at = next!;
    }
    return at.clone();
}

function textOf(value: &Json): String {
    return (value.asText() ?? "").toString();
}

function pathOf(uri: str): String {
    const path = decodeComponent(uri.stripPrefix("file://") ?? uri) ?? String.from(uri);
    // "/C:/x" names a file on a Windows drive.
    return path.length > 2 && path[0] == '/' && path[2] == ':' ? String.from(path[1..]) : path;
}

function uriOf(path: str): String {
    const encoded = encodeComponent(path).replace("%2F", "/").replace("%5C", "/").replace("%3A", ":");
    return encoded.startsWith("/") ? `file://${encoded}` : `file:///${encoded}`;
}

// Editors count UTF-16 units within a line.
function positionOf(text: str, offset: usize): Json {
    const before = text[..offset];
    let line: usize = 0;
    let start: usize = 0;
    for (const i of 0..before.length) {
        if (before[i] == '\n') {
            line += 1;
            start = i + 1;
        }
    }
    let units: usize = 0;
    for (const scalar of before[start..].chars()) { units += scalar > 0xFFFF ? 2 : 1; }
    return object([("line", number(line)), ("character", number(units))]);
}

function offsetOf(text: str, position: &Json): usize {
    const line = find(position, ["line"]).asInt() ?? 0;
    let units = find(position, ["character"]).asInt() ?? 0;
    let at: usize = 0;
    let current: i64 = 0;
    while (current < line && at < text.length) {
        if (text[at] == '\n') { current += 1; }
        at += 1;
    }
    for (const scalar of text[at..].chars()) {
        if (units <= 0 || scalar == '\n') { break; }
        units -= scalar > 0xFFFF ? 2 : 1;
        at += scalar < 0x80 ? 1 : scalar < 0x800 ? 2 : scalar < 0x10000 ? 3 : 4;
    }
    return at;
}

function rangeOf(sources: &Sources, start: u32, end: u32): Json {
    const file = &sources.files[sources.fileOf(start)];
    const from = ((start - file.base) as usize).min(file.text.length);
    const to = ((end - file.base) as usize).min(file.text.length).max(from);
    return object([("start", positionOf(&file.text, from)), ("end", positionOf(&file.text, to))]);
}

function locationOf(sources: &Sources, start: u32, end: u32): Json {
    const file = &sources.files[sources.fileOf(start)];
    return object([("uri", Json.Text(uriOf(&file.path))), ("range", rangeOf(sources, start, end))]);
}

// The text of a declaration and the comment above it.
function declarationText(sources: &Sources, start: u32, end: u32): (String, String) {
    const at = sources.locate(start);
    const file = &sources.files[at.file];
    const stop = ((end - file.base) as usize).min(file.text.length).max(at.lineStart);
    let code = file.text[at.lineStart..stop].trim();
    const block = code.indexOf("{\n");
    if (block != null) { code = code[..block!].trimEnd(); }
    let comment = Vector<str>.new();
    let line = at.line as usize - 1;
    while (line > 0) {
        const above = file.text[file.lines[line - 1]..file.lines[line]].trim();
        if (!above.startsWith("//")) { break; }
        comment.push(above[2..].trim());
        line -= 1;
    }
    comment.reverse();
    return (String.from(code), comment.join("\n"));
}

struct Server {
    home: String;
    documents: Map<String, String>;
    // Files that currently show diagnostics, by the document that caused them.
    shown: Map<String, Vector<String>>;
    stopping: bool;
    // For open files, the program that they are a part of.
    programs: Map<String, String>;
    // The directories that the editor shows.
    folders: Vector<String>;
    // Remembers the contents of C headers.
    headers: HeaderReader;

    function send(self: &Server, message: Json): void {
        const text = `${message}`;
        const _ = writeAll(1, `Content-Length: ${text.length}\r\n\r\n${text}`.bytes());
    }

    function analyze(self: &Server, path: str, replaced: String | null): Compiler {
        let texts = Map<String, String>.new();
        if (replaced != null) { texts.set(String.from(path), replaced!); }
        return self.analyzeFrom(path, path, &texts);
    }

    // Analyze the program that starts with a file, in the package of another
    // file, with some texts that differ from those in the editor.
    private function analyzeFrom(self: &Server, path: str, start: str, texts: &Map<String, String>): Compiler {
        const root = packages.findRoot(path);
        const graph = root == null ? null : packages.resolve(&root!, false, true).ok();
        const own = graph == null ? null : graph!.home().ok() ?? null;
        let compiler = Compiler.new(`${own ?? self.home.clone()}/std`);
        compiler.observing = true;
        compiler.headers = self.headers.clone();
        for (const (name, text) of &self.documents) { compiler.overlays.set(name.clone(), text.clone()); }
        for (const (name, text) of texts) { compiler.overlays.set(name.clone(), text.clone()); }
        if (graph != null) {
            for (const package of &graph!.packages) {
                compiler.headers.command.append(&package.inputsFor(system()).flags);
            }
            compiler.packages = graph!;
        }
        // Go on after syntax errors, so that editors know the rest of the file.
        if (start == path && self.programs.get(path) is Some(program)) { compiler.companion = program.clone(); }
        const loaded = compiler.load(start);
        if (loaded || compiler.modules.length > 1) {
            if (!loaded) { compiler.collectAgain(); }
            const _ = compiler.analyze(Entry.Tests);
        }
        return compiler;
    }

    function publish(self: &mut Server, path: str): void {
        let compiler = self.analyze(path, null);
        self.headers.known = compiler.headers.known.clone();
        if (compiler.sources.errors == 0) { compiler.lint(); }
        let groups = Map<String, Json>.new();
        groups.set(String.from(path), Json.array());
        const before = self.shown.remove(path);
        if (before != null) { for (const name of &before!) { groups.set(name.clone(), Json.array()); } }
        let touched = Vector<String>.new();
        for (const item of &compiler.sources.diagnostics) {
            const file = compiler.sources.files[compiler.sources.fileOf(item.start)].path.clone();
            const severity: i64 = match (item.severity) { Error => 1, Warning => 2, Note => 3 };
            if (!groups.has(&file)) { groups.set(file.clone(), Json.array()); }
            groups.getMut(&file)!.push(object([
                ("range", rangeOf(&compiler.sources, item.start, item.end)),
                ("severity", Json.Int(severity)),
                ("source", Json.from("doom")),
                ("message", Json.from(&item.message)),
            ]));
            if (file != path) { touched.push(file); }
        }
        self.shown.set(String.from(path), touched);
        for (const (name, items) of &groups) {
            self.send(object([
                ("jsonrpc", Json.from("2.0")),
                ("method", Json.from("textDocument/publishDiagnostics")),
                ("params", object([("uri", Json.Text(uriOf(name))), ("diagnostics", items.clone())])),
            ]));
        }
    }

    function hover(self: &Server, path: str, position: &Json): Json {
        const compiler = self.analyze(path, null);
        const at = compiler.positionIn(path, position);
        const fact = compiler.factAt(at, false);
        if (fact == null) { return Json.Null; }
        let out = String.new();
        const meaning = compiler.factAt(at, true);
        if (meaning != null && meaning!.end - meaning!.start <= fact!.end - fact!.start) {
            const node = compiler.ast.get(meaning!.target);
            const (code, comment) = declarationText(&compiler.sources, node.start, node.end);
            out.push(`\`\`\`doom\n${code}\n\`\`\`\n`);
            if (comment.length > 0) { out.push(`${comment}\n`); }
        }
        if (fact!.type > 0) { out.push(`\`${compiler.describe(fact!.type)}\`\n`); }
        return object([
            ("contents", object([("kind", Json.from("markdown")), ("value", Json.Text(out))])),
            ("range", rangeOf(&compiler.sources, fact!.start, fact!.end)),
        ]);
    }

    function definition(self: &Server, path: str, position: &Json): Json {
        const compiler = self.analyze(path, null);
        const target = compiler.targetAt(compiler.positionIn(path, position));
        if (target == 0) { return Json.Null; }
        const node = compiler.ast.get(target);
        // The declarations of C headers are not in a file.
        const file = &compiler.sources.files[compiler.sources.fileOf(node.start)];
        if (file.path.endsWith(".dm.h")) { return Json.Null; }
        return locationOf(&compiler.sources, node.start, node.end);
    }

    // A program of the files in the project that contain a word: where it
    // starts, and the text of that file if it does not exist. Without a
    // project, that is only the file itself.
    private function projectWith(self: &Server, path: str, word: str): (String, Map<String, String>) {
        let texts = Map<String, String>.new();
        const project = Project.around(path, &self.folders, &self.documents) ?? return (String.from(path), texts);
        let files = project.filesWith(word);
        for (const file of &files.clone()) {
            const program = project.programOf(file) ?? continue;
            if (!files.contains(&program)) { files.push(program); }
        }
        if (files.length < 2) { return (String.from(path), texts); }
        let imports = String.new();
        for (const (index, file) of files.iterate().enumerate()) {
            imports.push(`import * as file${index} from ${Json.from(`.${file[project.root.length..]}`)};\n`);
        }
        const start = `${project.root}/.project.dm`;
        texts.set(start.clone(), imports);
        return (start, texts);
    }

    function references(self: &Server, path: str, position: &Json, isLocal: bool): Vector<(String, Json)> {
        let out = Vector<(String, Json)>.new();
        const word = self.wordAt(path, position) ?? return out;
        const (start, texts) = self.projectWith(path, &word);
        let compiler = isLocal ? self.analyze(path, null) : self.analyzeFrom(path, &start, &texts);
        const target = compiler.targetAt(compiler.positionIn(path, position));
        if (target == 0) { return out; }
        for (const place of &compiler.placesOf(target, &word).0) {
            const file = &compiler.sources.files[compiler.sources.fileOf(place.start)].path;
            if (isLocal && file != path) { continue; }
            out.push((file.clone(), rangeOf(&compiler.sources, place.start, place.end)));
        }
        return out;
    }

    private function wordAt(self: &Server, path: str, position: &Json): String | null {
        const text = self.documents.get(path)?.asStr();
        let start = offsetOf(text, position);
        let end = start;
        while (start > 0 && isWord(text[start - 1])) { start -= 1; }
        while (end < text.length && isWord(text[end])) { end += 1; }
        return start == end ? null : Some(String.from(text[start..end]));
    }

    // Rename a declaration everywhere in the project. Returns why that is not
    // possible when it could change the meaning of the program.
    function rename(self: &Server, path: str, position: &Json, name: str): Result<Json, String> {
        if (!isIdentifier(name)) { return Err(`'${name}' is not a valid name`); }
        const nothing = "there is no name to rename here";
        const old = self.wordAt(path, position) ?? return Err(String.from(nothing));
        const (start, texts) = self.projectWith(path, &old);
        let compiler = self.analyzeFrom(path, &start, &texts);
        const before = compiler.sources.errors;
        const target = compiler.targetAt(compiler.positionIn(path, position));
        if (target == 0) { return Err(String.from(nothing)); }
        const node = compiler.ast.get(target);
        const owner = compiler.moduleOf(target);
        if (!compiler.modules[owner].root) { return Err(`'${old}' belongs to a library`); }
        if (compiler.text(node.a) != &old) { return Err(`'${old}' is another name for '${compiler.text(node.a)}'`); }
        const isLocal = node.kind == Kind.BindPattern || node.kind == Kind.Param;
        const isItem = compiler.modules[owner].items.contains(&target);
        if (isItem && old == "main") { return Err(String.from("the program starts with 'main', so it keeps its name")); }
        if (node.kind == Kind.Function && !isItem && compiler.isInInterface(node.a)) {
            return Err(`an interface has a method '${old}', so it keeps its name`);
        }
        const (places, unknown) = compiler.placesOf(target, &old);
        // Locals only matter inside their function.
        let (first, last) = (0 as u32, 4294967295 as u32);
        if (isLocal) {
            for (const item of &compiler.modules[owner].items) {
                const around = compiler.ast.get(*item);
                if (around.start <= node.start && around.end >= node.end) { (first, last) = (around.start, around.end); }
            }
        }
        if (unknown >= first.max(1) && unknown <= last) {
            const at = compiler.sources.locate(unknown);
            return Err(`the meaning of '${old}' in line ${at.line} of ${fileName(&compiler.sources.files[at.file].path)} is not known`);
        }
        let changes = Json.object();
        let changed = texts.clone();
        for (const index of 1..compiler.sources.files.length) {
            const file = &compiler.sources.files[index];
            const end = file.base + file.text.length as u32;
            const own = places.filter((place) => place.start >= file.base && place.start < end);
            if (own.isEmpty()) { continue; }
            // Another meaning of the new name could take over.
            const isMember = node.kind == Kind.Field || node.kind == Kind.Variant || node.kind == Kind.Function && !isItem;
            const from = (first.max(file.base) - file.base) as usize;
            const to = (last.min(end) - file.base) as usize;
            if (!isMember && containsWord(&file.text[from..to], name)) {
                return Err(`'${name}' is already used in ${fileName(&file.path)}`);
            }
            let text = String.new();
            let at: usize = 0;
            let edits = Json.array();
            for (const place of &own) {
                const start = (place.start - file.base) as usize;
                const word = match (place.part) { Whole => String.from(name), Field => `${name}: ${old}`, Variable => `${old}: ${name}` };
                text.push(file.text[at..start]);
                text.push(&word);
                at = start + old.length;
                edits.push(object([("range", rangeOf(&compiler.sources, place.start, place.end)), ("newText", Json.Text(word))]));
            }
            text.push(file.text[at..]);
            changed.set(file.path.clone(), text);
            changes.set(&uriOf(&file.path), edits);
        }
        if (self.analyzeFrom(path, &start, &changed).sources.errors > before) {
            return Err(`'${name}' does not work as the new name`);
        }
        return Ok(object([("changes", changes)]));
    }

    // Corrections for the problems in a range.
    function actions(self: &Server, path: str, range: &Json): Json {
        let out = Json.array();
        let compiler = self.analyze(path, null);
        if (compiler.sources.errors == 0) { compiler.lint(); }
        const first = compiler.positionIn(path, &find(range, ["start"]));
        const last = compiler.positionIn(path, &find(range, ["end"]));
        for (const item of &compiler.sources.diagnostics) {
            if (item.fix == null) { continue; }
            const fix = &item.fix!;
            const file = &compiler.sources.files[compiler.sources.fileOf(item.start)];
            if (file.path != path || item.end < first || item.start > last) { continue; }
            const old = compiler.sources.textOf(fix.start, fix.end);
            const text = fix.text.trim();
            const title = text.isEmpty() ? `Remove '${old.trim()}'` : old.isEmpty() ? `Add '${text}'` : `Change to '${text}'`;
            const edit = object([("range", rangeOf(&compiler.sources, fix.start, fix.end)), ("newText", Json.from(&fix.text))]);
            out.push(object([
                ("title", Json.Text(title)),
                ("kind", Json.from("quickfix")),
                ("isPreferred", Json.Bool(true)),
                ("edit", object([("changes", object([(uriOf(path).asStr(), listOf([edit]))]))])),
            ]));
        }
        return out;
    }

    // The types of variables that the source leaves out.
    function hints(self: &Server, path: str, range: &Json): Json {
        let out = Json.array();
        const compiler = self.analyze(path, null);
        const first = compiler.positionIn(path, &find(range, ["start"]));
        const last = compiler.positionIn(path, &find(range, ["end"]));
        for (const (place, type) of &compiler.openTypes(first, last)) {
            const at = rangeOf(&compiler.sources, *place, *place);
            out.push(object([
                ("position", find(&at, ["start"])), ("label", Json.Text(`: ${type}`)), ("kind", Json.Int(1)),
            ]));
        }
        return out;
    }

    // Declarations of the project whose name contains a text.
    function projectSymbols(self: &Server, query: str): Json {
        let out = Json.array();
        const wanted = query.toLowerAscii();
        for (const folder of &self.folders) {
            for (const source of Project.read(folder.clone(), &self.documents).files.intoIterator()) {
                const (path, text) = (source.path.clone(), source.text.clone());
                if (!text.toLowerAscii().contains(&wanted)) { continue; }
                let compiler = Compiler.new(String.new());
                const file = compiler.sources.add(path.clone(), path, text);
                const items = parse(&mut compiler.ast, &mut compiler.sources, &mut compiler.symbols, file as usize);
                for (const item of &items) {
                    for (const symbol of &compiler.symbolsOf(*item)) {
                        if (out.count() >= MOST_SYMBOLS) { return out; }
                        if (!symbol.name.toLowerAscii().contains(&wanted)) { continue; }
                        out.push(object([
                            ("name", Json.from(&symbol.name)), ("kind", Json.Int(symbol.kind)),
                            ("location", locationOf(&compiler.sources, symbol.place, symbol.place + symbol.name.length as u32)),
                        ]));
                    }
                }
            }
        }
        return out;
    }

    // The parameters of the call around a position.
    function signature(self: &Server, path: str, position: &Json): Json {
        const known = self.documents.get(path);
        if (known == null) { return Json.Null; }
        const text = known!.asStr();
        const offset = offsetOf(text, position);
        let open = offset;
        let depth = 0;
        let argument: i64 = 0;
        while (true) {
            if (open == 0 || text[open - 1] == ';') { return Json.Null; }
            open -= 1;
            match (text[open]) {
                ')' | ']' | '}' => { depth += 1; },
                '(' if (depth == 0) => { break; },
                '(' | '[' | '{' => {
                    if (depth == 0) { return Json.Null; }
                    depth -= 1;
                },
                ',' if (depth == 0) => { argument += 1; },
                _ => {},
            }
        }
        // Analyze the function without its unfinished arguments.
        const rest = text[offset..];
        const line = rest.indexOf("\n") ?? rest.length;
        // Close what the statement opened before the call.
        let closers = String.new();
        let nested = 0;
        for (const i of (0..open).reverse()) {
            const byte = text[i];
            if (nested == 0 && (byte == ';' || byte == '{' || byte == '}')) { break; }
            if (byte == ')' || byte == ']') { nested += 1; }
            if (byte != '(' && byte != '[') { continue; }
            if (nested == 0) { closers.push(byte == '(' ? ")" : "]"); } else { nested -= 1; }
        }
        const compiler = self.analyze(path, `${text[..open]}${closers};${rest[line..]}`);
        const base = compiler.positionIn(path, &positionOf(text, 0));
        const target = open == 0 ? 0 : compiler.targetAt(base + (open - 1) as u32);
        if (target == 0) { return Json.Null; }
        const node = compiler.ast.get(target);
        if (node.kind != Kind.Function) { return Json.Null; }
        const (code, comment) = declarationText(&compiler.sources, node.start, node.end);
        let parameters = Json.array();
        const count = compiler.ast.count(node.c);
        for (const i of 0..count) {
            const parameter = compiler.ast.item(node.c, i);
            // Method calls pass the first parameter before the dot.
            if (i == 0 && compiler.text(compiler.ast.get(parameter).a) == "self") {
                argument += 1;
            }
            parameters.push(object([("label", Json.from(compiler.sourceText(parameter)))]));
        }
        const header = code.lastIndexOf(" {");
        const label = header == null ? code.asStr() : code[..header!];
        let signatures = Json.array();
        signatures.push(object([
            ("label", Json.from(label)), ("documentation", Json.Text(comment)), ("parameters", parameters),
        ]));
        return object([
            ("signatures", signatures), ("activeSignature", Json.Int(0)), ("activeParameter", Json.Int(argument)),
        ]);
    }

    function symbols(self: &Server, path: str): Json {
        const compiler = self.analyze(path, null);
        let out = Json.array();
        if (compiler.modules.length < 2) { return out; }
        for (const item of &compiler.modules[1].items) {
            for (const symbol of &compiler.symbolsOf(*item)) {
                const range = rangeOf(&compiler.sources, symbol.start, symbol.end);
                const place = rangeOf(&compiler.sources, symbol.place, symbol.place + symbol.name.length as u32);
                out.push(object([
                    ("name", Json.from(&symbol.name)), ("kind", Json.Int(symbol.kind)), ("range", range), ("selectionRange", place),
                ]));
            }
        }
        return out;
    }

    function formatting(self: &Server, path: str): Json {
        const known = self.documents.get(path);
        if (known == null) { return Json.Null; }
        let sources = Sources.new();
        const result = format(&mut sources, path, known!);
        let edits = Json.array();
        if (result == null || result! == *known!) { return edits; }
        const start = positionOf(known!, 0);
        const end = positionOf(known!, known!.length);
        edits.push(object([("range", object([("start", start), ("end", end)])), ("newText", Json.Text(result!))]));
        return edits;
    }

    function completion(self: &Server, path: str, position: &Json): Json {
        const known = self.documents.get(path);
        if (known == null) { return Json.Null; }
        const text = known!.asStr();
        const offset = offsetOf(text, position);
        let start = offset;
        while (start > 0 && isWord(text[start - 1])) { start -= 1; }
        let names = Map<String, i64>.new();
        if (start > 0 && text[start - 1] == '.') {
            // Analyze the value before the dot without the unfinished member.
            const rest = text[offset..];
            const line = rest[..rest.indexOf("\n") ?? rest.length].trim();
            const end = line.length == 0 ? ";" : "";
            let compiler = self.analyze(path, `${text[..start - 1]}${end}${rest}`);
            const base = compiler.sources.files.length > 1 ? compiler.sources.files[1].base : 0;
            compiler.members(base + (start - 1) as u32, &mut names);
        } else {
            for (const word of WORDS) { names.set(String.from(word), 14); }
            const compiler = self.analyze(path, null);
            compiler.visibleNames(&mut names);
        }
        let items = Json.array();
        for (const (name, kind) of &names) {
            items.push(object([("label", Json.from(name)), ("kind", Json.Int(*kind))]));
        }
        return items;
    }

    function initialize(self: &Server): Json {
        const yes = Json.Bool(true);
        let triggers = Json.array();
        triggers.push(Json.from("."));
        const completion = object([("triggerCharacters", triggers)]);
        let openers = Json.array();
        openers.push(Json.from("("));
        openers.push(Json.from(","));
        return object([
            ("capabilities", object([
                ("textDocumentSync", Json.Int(1)),
                ("hoverProvider", yes.clone()),
                ("definitionProvider", yes.clone()),
                ("referencesProvider", yes.clone()),
                ("documentHighlightProvider", yes.clone()),
                ("codeActionProvider", yes.clone()),
                ("inlayHintProvider", yes.clone()),
                ("workspaceSymbolProvider", yes.clone()),
                ("documentSymbolProvider", yes.clone()),
                ("documentFormattingProvider", yes.clone()),
                ("completionProvider", completion),
                ("renameProvider", yes.clone()),
                ("signatureHelpProvider", object([("triggerCharacters", openers)])),
            ])),
            ("serverInfo", object([("name", Json.from("doom"))])),
        ]);
    }

    // Handle a request, or return null for unknown methods.
    function answer(self: &mut Server, method: str, params: &Json): Json | null {
        const path = pathOf(&textOf(&find(params, ["textDocument", "uri"])));
        const position = find(params, ["position"]);
        return match (method) {
            "initialize" => {
                for (const folder of find(params, ["workspaceFolders"]).asArray()) {
                    self.folders.push(pathOf(&textOf(&find(folder, ["uri"]))));
                }
                const root = textOf(&find(params, ["rootUri"]));
                if (self.folders.isEmpty() && !root.isEmpty()) { self.folders.push(pathOf(&root)); }
                Some(self.initialize())
            },
            "shutdown" => {
                self.stopping = true;
                Some(Json.Null)
            },
            "textDocument/hover" => Some(self.hover(&path, &position)),
            "textDocument/definition" => Some(self.definition(&path, &position)),
            "textDocument/references" => Some(listOf(&self.references(&path, &position, false).map(
                (place) => object([("uri", Json.Text(uriOf(&place.0))), ("range", place.1.clone())]),
            ))),
            "textDocument/documentHighlight" => Some(listOf(&self.references(&path, &position, true).map(
                (place) => object([("range", place.1.clone())]),
            ))),
            "textDocument/codeAction" => Some(self.actions(&path, &find(params, ["range"]))),
            "textDocument/inlayHint" => Some(self.hints(&path, &find(params, ["range"]))),
            "workspace/symbol" => Some(self.projectSymbols(&textOf(&find(params, ["query"])))),
            "textDocument/documentSymbol" => Some(self.symbols(&path)),
            "textDocument/formatting" => Some(self.formatting(&path)),
            "textDocument/completion" => Some(self.completion(&path, &position)),
            "textDocument/signatureHelp" => Some(self.signature(&path, &position)),
            _ => null,
        };
    }

    function notice(self: &mut Server, method: str, params: &Json): void {
        const path = pathOf(&textOf(&find(params, ["textDocument", "uri"])));
        match (method) {
            "textDocument/didOpen" => {
                self.documents.set(path.clone(), textOf(&find(params, ["textDocument", "text"])));
                self.findProgram(&path);
                self.publish(&path);
            },
            "textDocument/didSave" => {
                // Imports of other files can have changed.
                self.findProgram(&path);
                self.publish(&path);
            },
            "textDocument/didChange" => {
                const changes = find(params, ["contentChanges"]);
                const last = changes.asArray().last();
                if (last == null) { return; }
                self.documents.set(path.clone(), textOf(&find(last!, ["text"])));
                self.publish(&path);
            },
            "textDocument/didClose" => { self.documents.remove(path.asStr()); },
            _ => {},
        }
    }

    private function findProgram(self: &mut Server, path: str): void {
        const project = Project.around(path, &self.folders, &self.documents);
        const program = project == null ? null : project!.programOf(path);
        if (program == null) { self.programs.remove(path); } else { self.programs.set(String.from(path), program!); }
    }

    function handle(self: &mut Server, message: &Json): void {
        const method = textOf(&find(message, ["method"]));
        const params = find(message, ["params"]);
        const id = message.get("id");
        if (id == null) {
            self.notice(&method, &params);
            return;
        }
        // Answers to the server have no method.
        if (method.length == 0) { return; }
        let failure = (UNKNOWN_METHOD, `unknown method '${method}'`);
        let result: Json | null = null;
        if (method == "textDocument/rename") {
            const path = pathOf(&textOf(&find(&params, ["textDocument", "uri"])));
            match (self.rename(&path, &find(&params, ["position"]), &textOf(&find(&params, ["newName"])))) {
                Ok(edit) => { result = edit; },
                Err(reason) => { failure = (REQUEST_FAILED, reason); },
            }
        } else {
            result = self.answer(&method, &params);
        }
        const outcome = result != null ? ("result", result!) : ("error", object([
            ("code", Json.Int(failure.0)),
            ("message", Json.Text(failure.1)),
        ]));
        self.send(object([("jsonrpc", Json.from("2.0")), ("id", id!.clone()), outcome]));
    }
}

function isIdentifier(name: str): bool {
    let sources = Sources.new();
    const file = sources.add(String.from("name"), String.from("name"), String.from(name));
    const tokens = lex(&mut sources, &mut Symbols.new(), file as usize).ok();
    return tokens != null && tokens!.length > 0 && tokens![0].kind == Tok.Ident && (tokens![0].end - tokens![0].start) as usize == name.length;
}

extend Compiler {
    // Declare names even though some files have syntax errors.
    function collectAgain(self: &mut Compiler): void {
        self.collect();
    }

    function positionIn(self: &Compiler, path: str, position: &Json): u32 {
        for (const file of &self.sources.files) {
            if (file.path == path) { return file.base + offsetOf(&file.text, position) as u32; }
        }
        return 0;
    }

    // The smallest fact around a position, optionally only those with a target.
    function factAt(self: &Compiler, at: u32, named: bool): Fact | null {
        let best: Fact | null = null;
        for (const fact of &self.facts) {
            if (at < fact.start || at > fact.end || named && fact.target == 0) { continue; }
            if (!named && fact.type == 0 && fact.target == 0) { continue; }
            if (best == null || fact.end - fact.start < best!.end - best!.start) { best = *fact; }
        }
        return best;
    }

    // The declaration a position refers to, including names in imports.
    function targetAt(self: &Compiler, at: u32): u32 {
        const fact = self.factAt(at, true);
        if (fact != null) { return fact!.target; }
        for (const module of &self.modules) {
            for (const link of &module.links) {
                const node = self.ast.get(link.0);
                if (at < node.start || at > node.end) { continue; }
                for (const n of 0..self.ast.count(node.b) / 3) {
                    const name = self.ast.item(node.b, n * 3);
                    const start = self.ast.item(node.b, n * 3 + 2);
                    if (at < start || at > start + self.text(name).length as u32) { continue; }
                    const entity = self.exported(link.1, name);
                    return entity != null && entity!.kind != EntityKind.Module ? entity!.id : 0;
                }
            }
        }
        // A declaration refers to itself.
        const file = &self.sources.files[self.sources.fileOf(at)];
        const text = file.text.asStr();
        let start = (at - file.base) as usize;
        let end = start;
        while (start > 0 && isWord(text[start - 1])) { start -= 1; }
        while (end < text.length && isWord(text[end])) { end += 1; }
        return start == end ? 0 : self.meaningOf(file.base + start as u32, file.base + end as u32);
    }

    // The declaration that a name in the source refers to. A name that
    // introduces something refers to itself.
    function meaningOf(self: &Compiler, start: u32, end: u32): u32 {
        let best: u32 = 0;
        let size: u32 = 4294967295;
        for (const fact of &self.facts) {
            // Types can have arguments after their name, members a value before it.
            if (fact.target == 0 || fact.start != start && fact.end != end) { continue; }
            if (fact.start <= start && fact.end >= end && fact.end - fact.start < size) {
                best = fact.target;
                size = fact.end - fact.start;
            }
        }
        if (best != 0) { return best; }
        for (const id of 1..self.ast.nodes.length) {
            const node = &self.ast.nodes[id];
            if (node.start > start || node.end < end || node.a == 0) { continue; }
            const first = match (node.kind) {
                BindPattern | Param | Field | TypeParam | FieldInit | Variant => node.start == start,
                Function | Struct | Enum | Interface | Alias | Global => {
                    self.text(node.a).length as u32 == end - start && self.nameStart(node) == start
                },
                _ => false,
            };
            if (first) { return id as u32; }
        }
        return 0;
    }

    // Fields and methods of the value that ends at a position.
    function members(self: &mut Compiler, end: u32, out: &mut Map<String, i64>): void {
        let type: u32 = 0;
        let size: u32 = 0;
        for (const fact of &self.facts) {
            if (fact.end == end && fact.type != 0 && fact.end - fact.start >= size) {
                type = fact.type;
                size = fact.end - fact.start;
            }
        }
        if (type == 0) { return; }
        type = self.types.stripReferences(type);
        while (type != 0) {
            for (const name of self.fieldNames(type).intoIterator()) { out.set(name, 5); }
            for (const name of self.methodNames(type).intoIterator()) { out.set(name, 2); }
            type = self.heldBy(type);
        }
    }

    // Names of declarations and of local variables in the main file.
    function visibleNames(self: &Compiler, out: &mut Map<String, i64>): void {
        for (const name of self.modules[0].exports.keys()) { out.set(self.text(*name).toString(), 7); }
        if (self.modules.length < 2) { return; }
        for (const (name, entity) of &self.modules[1].scope) {
            const kind: i64 = match (entity.kind) { Function => 3, Type => 22, Global => 21, Module => 9 };
            out.set(self.text(*name).toString(), kind);
        }
        const low = self.sources.files[1].base;
        const high = low + self.sources.files[1].text.length as u32;
        for (const node of &self.ast.nodes) {
            if (node.start < low || node.start > high) { continue; }
            if (node.kind == Kind.BindPattern || node.kind == Kind.Param) { out.set(self.text(node.a).toString(), 6); }
        }
    }
}

// Read one message, or null at the end of the input.
function receive(input: &mut Vector<u8>): String | null {
    let size: usize | null = null;
    while (true) {
        if (size == null) {
            const text = String.fromUtf8(input) ?? String.new();
            const end = text.indexOf("\r\n\r\n");
            if (end != null) {
                for (const line of text[..end!].split("\r\n")) {
                    const value = line.stripPrefix("Content-Length:");
                    if (value != null) { size = value!.trim().parseU64().map((count) => count as usize); }
                }
                input.removeRange(0, end! + 4);
                if (size == null) { return null; }
            }
        }
        if (size != null && input.length >= size!) {
            const text = String.fromUtf8(input[..size!]) ?? String.new();
            input.removeRange(0, size!);
            return text;
        }
        if ((readSome(0, 65536, input).ok() ?? 0) == 0) { return null; }
    }
    return null;
}

export function serve(home: str): i32 {
    let server = Server { home: String.from(home), documents: Map.new(), shown: Map.new(), stopping: false, programs: Map.new(), folders: Vector.new(), headers: HeaderReader.new() };
    let input = Vector<u8>.new();
    while (true) {
        const text = receive(&mut input);
        if (text == null) { return server.stopping ? 0 : 1; }
        match (Json.parse(&text!)) {
            Ok(message) => {
                if (textOf(&find(&message, ["method"])) == "exit") { return server.stopping ? 0 : 1; }
                server.handle(&message);
            },
            Err(error) => {
                const reason = object([("code", Json.Int(PARSE_ERROR)), ("message", Json.Text(`${error}`))]);
                server.send(object([("jsonrpc", Json.from("2.0")), ("id", Json.Null), ("error", reason)]));
            },
        }
    }
    return 0;
}
