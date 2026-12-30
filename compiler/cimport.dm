// Translates C headers for `import c "header.h";`. Clang reads the headers and
// describes their declarations as JSON. Declarations without an equivalent in
// DOOM are left out.
import { isContextual, keywordOf, Tok } from "./lexer.dm";
import { Json } from "std/json";
import { Command, Stream } from "std/process";

// How to run Clang for the target of the program.
export struct HeaderReader implements Clone {
    // Program and its first arguments.
    command: Vector<String>;
    windows: bool;
    // Translations by the headers and directory they were made for.
    known: Map<String, String>;

    function new(): HeaderReader {
        let command = Vector<String>.new();
        command.push(String.from("clang"));
        return HeaderReader { command: command, windows: false, known: Map.new() };
    }

    // DOOM source that declares the contents of some headers.
    function read(self: &mut HeaderReader, headers: []String, directory: str): Result<String, String> {
        let source = String.new();
        for (const header of headers) {
            const local = header.startsWith("./") || header.startsWith("../");
            source.push(local ? `#include "${header}"\n` : `#include <${header}>\n`);
        }
        const key = `${directory}\n${source}`;
        const known = self.known.get(&key);
        if (known != null) { return Ok(known!.clone()); }
        const json = self.run(&source, directory, ["-fsyntax-only", "-Xclang", "-ast-dump=json"])?;
        const macros = self.run(&source, directory, ["-E", "-dM"])?;
        const tree = match (Json.parse(&json)) {
            Ok(tree) => tree,
            Err(_) => { return Err(`'${self.command[0]}' cannot describe C headers, use Clang`); },
        };
        const text = translate(&tree, &macros, self.windows);
        self.known.set(key, text.clone());
        return Ok(text);
    }

    private function run(self: &HeaderReader, source: str, directory: str, arguments: []str): Result<String, String> {
        const first = self.start(source, directory, arguments, false)?;
        if (first.0 == 0) { return Ok(first.1); }
        const (_, errors) = self.start(source, directory, ["-fsyntax-only"], true)?;
        for (const line of errors.lines()) {
            const at = line.indexOf("error: ");
            if (at != null) { return Err(String.from(line[at! + 7..])); }
        }
        return Err(`'${self.command[0]}' cannot read the headers`);
    }

    // Returns the exit status and the chosen output.
    private function start(self: &HeaderReader, source: str, directory: str, arguments: []str, errors: bool): Result<(i32, String), String> {
        let command = Command.new(&self.command[0]);
        for (const argument of self.command[1..]) { command.arg(argument); }
        for (const argument of arguments) { command.arg(*argument); }
        command.arg(`-I${directory.isEmpty() ? "." : directory}`);
        for (const argument of ["-w", "-x", "c", "-"]) { command.arg(*argument); }
        command.stdin(Stream.Pipe);
        command.stdout(errors ? Stream.Discard : Stream.Pipe);
        command.stderr(errors ? Stream.Pipe : Stream.Discard);
        let child = match (command.spawn()) {
            Ok(child) => child,
            Err(error) => { return Err(`cannot run ${self.command[0]}: ${error}`); },
        };
        const written = child.write(source.bytes());
        child.closeInput();
        let output = Vector<u8>.new();
        while (true) {
            const count = errors ? child.readError(65536, &mut output) : child.read(65536, &mut output);
            if ((count.ok() ?? 0) == 0) { break; }
        }
        const status = child.wait().ok() ?? 1;
        if (written.isErr() && status == 0) { return Err(String.from("cannot send the headers to the C compiler")); }
        return Ok((status, String.fromUtf8(&output) ?? String.new()));
    }
}

// The meaning of a C type.
enum Shape implements Clone {
    // Values can be passed and stored.
    Value,
    // Only pointers to it are possible.
    Hidden,
    Void,
    Function,
}

struct CType implements Clone {
    text: String;
    shape: Shape;
    constant: bool;

    function new(text: str, shape: Shape): CType {
        return CType { text: String.from(text), shape: shape, constant: false };
    }

    function pointer(self: &CType): CType {
        // A pointer to a function is a function value.
        if (self.shape == Shape.Function) { return CType.new(&self.text, Shape.Value); }
        const shape = Shape.Value;
        return CType.new(`*${self.constant ? "const" : "mut"} ${self.text}`, shape);
    }
}

struct Binder {
    out: String;
    functions: String;
    windows: bool;
    // Every name in use.
    names: Map<String, bool>;
    typedefs: Map<String, CType>;
    // Types by "struct name", "union name", or "enum name".
    tags: Map<String, CType>;
    // Types without a name by their position in the headers.
    places: Map<String, CType>;
    // Names from typedefs for tags without a name, by identifier.
    owners: Map<String, String>;
    constants: Map<String, i64>;
    counter: u32;

    function declare(self: &mut Binder, name: str): bool {
        return self.names.set(String.from(name), true) == null;
    }

    // Find names for all tags before types refer to them.
    function collect(self: &mut Binder, items: []Json): void {
        for (const item of items) {
            const kind = fieldText(item, "kind");
            if (kind == "FunctionDecl" || kind == "VarDecl") { self.names.set(String.from(fieldText(item, "name")), true); }
        }
        for (const item of items) {
            if (fieldText(item, "kind") != "TypedefDecl") { continue; }
            const owner = unnamedOwner(item);
            if (owner == null) { continue; }
            const name = fieldText(item, "name");
            const direct = !qualified(item).contains("*") && !qualified(item).contains("[");
            self.owners.set(owner!, direct ? String.from(name) : `${name}_value`);
        }
        for (const item of items) {
            const kind = fieldText(item, "kind");
            if (kind != "RecordDecl" && kind != "EnumDecl") { continue; }
            const name = fieldText(item, "name");
            if (name.isEmpty()) { continue; }
            const tag = kind == "EnumDecl" ? "enum" : fieldText(item, "tagUsed");
            const key = `${tag} ${name}`;
            const known = self.tags.getMut(&key);
            const complete = isComplete(item);
            if (known != null) {
                if (complete) { known!.shape = Shape.Value; }
                continue;
            }
            const label = self.names.has(name) || isReserved(name) ? `${tag}_${name}` : String.from(name);
            self.names.set(label.clone(), true);
            self.tags.set(key, CType.new(&label, complete || tag == "enum" ? Shape.Value : Shape.Hidden));
        }
    }

    function item(self: &mut Binder, item: &Json): void {
        const name = fieldText(item, "name");
        match (fieldText(item, "kind")) {
            "RecordDecl" => { self.record(item); },
            "EnumDecl" => { self.enumeration(item); },
            "TypedefDecl" => { self.alias(name, item); },
            "FunctionDecl" => { self.function(name, item); },
            "VarDecl" => { self.variable(name, item); },
            _ => {},
        }
    }

    private function record(self: &mut Binder, item: &Json): void {
        const name = fieldText(item, "name");
        const tag = fieldText(item, "tagUsed");
        if (name.isEmpty()) {
            // The typedef that follows gives the name.
            const owner = self.owners.get(fieldText(item, "id"));
            if (owner == null) { return; }
            const label = owner!.clone();
            self.names.set(label.clone(), true);
            const type = CType.new(&label, isComplete(item) ? Shape.Value : Shape.Hidden);
            self.tags.set(`${tag} ${label}`, type.clone());
            self.define(item, &label, tag, type.shape == Shape.Value);
            return;
        }
        const type = self.tags.get(`${tag} ${name}`)!.clone();
        if (type.shape == Shape.Hidden) {
            const key = `opaque ${type.text}`;
            if (self.names.set(key, true) == null) { self.define(item, &type.text, tag, false); }
        } else if (fieldBool(item, "completeDefinition") || isComplete(item)) {
            self.define(item, &type.text, tag, true);
        }
    }

    // Write a struct or union. A type that cannot be described is opaque.
    private function define(self: &mut Binder, item: &Json, label: str, tag: str, complete: bool): void {
        let fields = String.new();
        let pending: CType | null = null;
        let unnamed = 0;
        let valid = complete;
        const parts = inner(item);
        for (const i of 0..parts.length) {
            const part = &parts[i];
            const kind = fieldText(part, "kind");
            if (kind == "RecordDecl" || kind == "EnumDecl") {
                if (!fieldText(part, "name").isEmpty()) {
                    // C declares nested tags for the whole file.
                    self.collect([part.clone()]);
                    self.item(part);
                    continue;
                }
                if (kind == "EnumDecl") {
                    self.enumeration(part);
                    pending = CType.new("u32", Shape.Value);
                    continue;
                }
                self.counter += 1;
                const inside = `${label}_${self.counter}`;
                self.define(part, &inside, fieldText(part, "tagUsed"), isComplete(part));
                pending = CType.new(&inside, isComplete(part) ? Shape.Value : Shape.Hidden);
                continue;
            }
            if (kind != "FieldDecl") { continue; }
            const text = qualified(part);
            const place = placeOf(text);
            if (place != null && pending.isSome()) { self.places.set(place!, pending!.clone()); }
            // An array without a length takes no space in the struct.
            if (text.endsWith("[]")) { continue; }
            const type = self.type(text);
            if (type == null || type!.shape != Shape.Value || fieldBool(part, "isBitfield")) {
                valid = false;
                continue;
            }
            let name = String.from(fieldText(part, "name"));
            if (name.isEmpty()) {
                unnamed += 1;
                name = `unnamed${unnamed}`;
            }
            fields.push(`    ${name}${isReserved(&name) ? "_" : ""}: ${type!.text};\n`);
        }
        if (!valid || fields.isEmpty()) {
            const keys = self.tags.keys().map((key) => key.clone()).collect();
            for (const key of &keys) {
                const type = self.tags.getMut(key)!;
                if (type.text == label) { type.shape = Shape.Hidden; }
            }
            self.out.push(`export struct ${label} {\n    private hidden: u8;\n}\n`);
            return;
        }
        self.out.push(tag == "union" ? `export extern "C" union ${label} {\n` : `@repr("C")\nexport struct ${label} {\n`);
        self.out.push(`${fields}}\n`);
    }

    private function enumeration(self: &mut Binder, item: &Json): void {
        let name = String.from(fieldText(item, "name"));
        let signed = false;
        let next: i64 = 0;
        let values = Vector<(String, i64)>.new();
        for (const part of inner(item)) {
            if (fieldText(part, "kind") != "EnumConstantDecl") { continue; }
            const parts = inner(part);
            const given = parts.isEmpty() ? null : fieldText(&parts[0], "value").parseI64();
            if (given != null) { next = given!; }
            if (next < 0) { signed = true; }
            values.push((String.from(fieldText(part, "name")), next));
            next += 1;
        }
        // Clang and GCC only use signed enums for negative values.
        let type = String.from(signed ? "i32" : "u32");
        if (name.isEmpty()) {
            const owner = self.owners.get(fieldText(item, "id"));
            if (owner == null) { type = String.from("i32"); } else { name = owner!.clone(); }
        } else {
            name = self.tags.get(`enum ${name}`)!.text.clone();
        }
        if (!name.isEmpty()) {
            if (values.isEmpty()) { return; }
            self.names.set(name.clone(), true);
            self.tags.set(`enum ${name}`, CType.new(&name, Shape.Value));
            self.out.push(`export type ${name} = ${type};\n`);
            type = name.clone();
        }
        for (const (constant, value) of &values) {
            self.constants.set(constant.clone(), *value);
            if (isReserved(constant) || !self.declare(constant)) { continue; }
            self.out.push(`export const ${constant}: ${type} = ${value};\n`);
        }
    }

    private function alias(self: &mut Binder, name: str, item: &Json): void {
        if (self.typedefs.has(name)) { return; }
        // The header might define these with a type of the same size only.
        const fixed = match (name) {
            "size_t" | "uintptr_t" => "usize",
            "ssize_t" | "ptrdiff_t" | "intptr_t" => "isize",
            "int8_t" => "i8", "int16_t" => "i16", "int32_t" => "i32", "int64_t" => "i64",
            "uint8_t" => "u8", "uint16_t" => "u16", "uint32_t" => "u32", "uint64_t" => "u64",
            _ => "",
        };
        const type = fixed.isEmpty() ? self.type(qualified(item)) : Some(CType.new(fixed, Shape.Value));
        if (type == null) { return; }
        const found = type!.clone();
        const hasName = found.shape == Shape.Value || found.shape == Shape.Hidden;
        if (!hasName || found.constant || found.text == name || isReserved(name) || !self.declare(name)) {
            self.typedefs.set(String.from(name), found);
            return;
        }
        self.out.push(`export type ${name} = ${found.text};\n`);
        self.typedefs.set(String.from(name), CType.new(name, found.shape));
    }

    private function function(self: &mut Binder, name: str, item: &Json): void {
        const storage = fieldText(item, "storageClass");
        // Inline functions have no symbol to link with.
        if (storage == "static" || fieldBool(item, "inline") || isReserved(name)) { return; }
        if (self.names.set(`function ${name}`, true) != null) { return; }
        let reader = TypeReader { binder: self, text: qualified(item), at: 0 };
        const parsed = reader.signature();
        if (parsed == null) { return; }
        const (types, result, variadic) = parsed!;
        let list = String.new();
        let names = Vector<str>.new();
        for (const part of inner(item)) {
            if (fieldText(part, "kind") == "ParmVarDecl") { names.push(fieldText(part, "name")); }
        }
        for (const i of 0..types.length) {
            const given = i < names.length ? names[i] : "";
            const repeated = i < names.length && names.asSlice()[..i].contains(&given);
            const label = given.isEmpty() || isReserved(given) || repeated ? `parameter${i + 1}` : String.from(given);
            list.push(`${i > 0 ? ", " : ""}${label}: ${types[i].text}`);
        }
        if (variadic) { list.push(list.isEmpty() ? "..." : ", ..."); }
        self.functions.push(`    function ${name}(${list}): ${result.text};\n`);
    }

    private function variable(self: &mut Binder, name: str, item: &Json): void {
        // Variables of one thread or one file have no symbol to link with.
        const isPlain = fieldText(item, "storageClass") != "static" && fieldText(item, "tls").isEmpty();
        if (!isPlain || isReserved(name) || self.names.has(`variable ${name}`)) { return; }
        const type = self.type(qualified(item));
        if (type == null || type!.shape != Shape.Value) { return; }
        self.names.set(`variable ${name}`, true);
        self.functions.push(`    ${type!.constant ? "const" : "let"} ${name}: ${type!.text};\n`);
    }

    function type(self: &Binder, text: str): CType | null {
        let reader = TypeReader { binder: self, text: text, at: 0 };
        const type = reader.type();
        reader.space();
        return reader.at == text.length ? type : null;
    }

    // Constants from macros with a simple value.
    function macros(self: &mut Binder, text: str): void {
        let bodies = Map<String, String>.new();
        for (const line of text.lines()) {
            const rest = line.stripPrefix("#define ") ?? "";
            const space = rest.indexOf(" ") ?? 0;
            if (space == 0 || rest[..space].contains("(")) { continue; }
            bodies.set(String.from(rest[..space]), String.from(rest[space + 1..].trim()));
        }
        let names = bodies.keys().map((name) => name.clone()).collect();
        names.sort();
        for (const name of &names) {
            if (name.startsWith("_") || isReserved(name) || self.names.has(name)) { continue; }
            const body = bodies.get(name)!.asStr();
            let value = String.new();
            let type = "";
            if (body.startsWith("\"") && body.length > 1 && !body[1..body.length - 1].contains("\"") && !body.contains("\\")) {
                value = `c${body}`;
                type = "*const u8";
            } else {
                let evaluator = Evaluator { bodies: &bodies, constants: &self.constants, text: body, at: 0, depth: 0, unsigned: false };
                const number = evaluator.whole();
                if (number != null) {
                    value = `${number!}`;
                    type = number! >= -2147483648 && number! <= 2147483647 && !evaluator.unsigned
                        ? "i32"
                        : number! >= 0 && number! <= 4294967295 ? "u32" : "i64";
                } else {
                    const plain = body.stripPrefix("(") ?? body;
                    const digits = plain.stripSuffix(")") ?? plain;
                    const isPlain = digits.contains(".") && !digits.startsWith(".") && !digits.endsWith(".");
                    const real = isPlain ? digits.parseF64() : null;
                    if (real == null) { continue; }
                    value = String.from(digits);
                    type = "f64";
                }
            }
            if (self.declare(name)) { self.out.push(`export const ${name}: ${type} = ${value};\n`); }
        }
    }
}

// Parses types such as "const char *(*)(int, struct point [4])".
struct TypeReader {
    binder: &Binder;
    text: str;
    at: usize;

    function space(self: &mut TypeReader): void {
        while (self.at < self.text.length && self.text[self.at] == ' ') { self.at += 1; }
    }

    private function peek(self: &mut TypeReader): u8 {
        self.space();
        return self.at < self.text.length ? self.text[self.at] : 0;
    }

    private function take(self: &mut TypeReader, text: str): bool {
        self.space();
        if (!self.text[self.at..].startsWith(text)) { return false; }
        self.at += text.length;
        return true;
    }

    private function word(self: &mut TypeReader): str {
        self.space();
        const start = self.at;
        while (self.at < self.text.length && isWord(self.text[self.at])) { self.at += 1; }
        return self.text[start..self.at];
    }

    function type(self: &mut TypeReader): CType | null {
        const base = self.specifier();
        return base == null ? null : self.declarator(base!);
    }

    // Parameters, result, and whether more arguments can follow.
    function signature(self: &mut TypeReader): (Vector<CType>, CType, bool) | null {
        const base = self.specifier();
        if (base == null) { return null; }
        const result = self.pointers(base!);
        if (!self.take("(")) { return null; }
        return self.parameters(result);
    }

    private function parameters(self: &mut TypeReader, result: CType): (Vector<CType>, CType, bool) | null {
        if (result.shape != Shape.Value && result.shape != Shape.Void) { return null; }
        let items = Vector<CType>.new();
        let variadic = false;
        while (!self.take(")")) {
            if (self.take("...")) {
                variadic = true;
                continue;
            }
            const item = self.type();
            if (item == null) { return null; }
            if (item!.shape == Shape.Void && items.isEmpty() && self.peek() == ')') { continue; }
            if (item!.shape != Shape.Value) { return null; }
            items.push(item!);
            const _ = self.take(",");
        }
        // The type of old functions without parameters says nothing.
        return Some((items, result, variadic));
    }

    private function specifier(self: &mut TypeReader): CType | null {
        let constant = false;
        let words = Vector<str>.new();
        let found: CType | null = null;
        while (true) {
            const start = self.at;
            const word = self.word();
            if (word.isEmpty()) { break; }
            match (word) {
                "const" => { constant = true; },
                "volatile" | "restrict" | "__restrict" | "register" => {},
                "struct" | "union" | "enum" => { found = self.tagged(word); },
                "unsigned" | "signed" | "long" | "short" | "int" | "char" | "float" | "double" | "void" | "_Bool"
                    | "bool" | "__int128" => { words.push(word); },
                _ => {
                    if (found.isSome() || !words.isEmpty()) {
                        self.at = start;
                        break;
                    }
                    // Names that newer versions of Clang give to its own types.
                    const builtin = match (word) {
                        "__size_t" => "usize",
                        "__signed_size_t" | "__ptrdiff_t" => "isize",
                        _ => "",
                    };
                    if (!builtin.isEmpty()) {
                        found = CType.new(builtin, Shape.Value);
                        continue;
                    }
                    // Clang can leave out the keyword of an unnamed type.
                    const known = self.binder.typedefs.get(word);
                    if (known != null) { found = known!.clone(); } else { found = self.binder.untagged(word); }
                    if (found.isNone()) { return null; }
                },
            }
        }
        if (found.isNone()) {
            const text = self.basic(&words);
            if (text.isEmpty()) { return null; }
            found = CType.new(text, text == "void" ? Shape.Void : Shape.Value);
        }
        let result = found!;
        result.constant = result.constant || constant;
        return result;
    }

    private function tagged(self: &mut TypeReader, tag: str): CType | null {
        self.space();
        // "struct (unnamed struct at file.h:1:2)" or "struct Outer::(anonymous at file.h:1:2)"
        const rest = self.text[self.at..];
        const place = placeOf(rest);
        const open = rest.indexOf("(");
        if (place != null && open != null && (open! == 0 || rest[..open!].endsWith("::"))) {
            self.at += rest.indexOf(")")! + 1;
            const known = self.binder.places.get(&place!);
            return known == null ? null : Some(known!.clone());
        }
        const name = self.word();
        const known = self.binder.tags.get(`${tag} ${name}`);
        return known == null ? null : Some(known!.clone());
    }

    private function basic(self: &TypeReader, words: []str): str {
        let longs = 0;
        for (const word of words) { if (word == "long") { longs += 1; } }
        const unsigned = words.contains(&"unsigned");
        if (words.isEmpty()) { return ""; }
        if (words.contains(&"void")) { return "void"; }
        if (words.contains(&"_Bool") || words.contains(&"bool")) { return "bool"; }
        if (words.contains(&"float")) { return "f32"; }
        // There is no type for `long double`.
        if (words.contains(&"double")) { return longs == 0 ? "f64" : ""; }
        if (words.contains(&"char")) { return words.contains(&"signed") ? "i8" : "u8"; }
        if (words.contains(&"short")) { return unsigned ? "u16" : "i16"; }
        if (words.contains(&"__int128")) { return unsigned ? "u128" : "i128"; }
        if (longs == 2) { return unsigned ? "u64" : "i64"; }
        if (longs == 1 && !self.binder.windows) { return unsigned ? "usize" : "isize"; }
        return unsigned ? "u32" : "i32";
    }

    private function pointers(self: &mut TypeReader, base: CType): CType {
        let type = base;
        while (self.take("*")) {
            type = type.pointer();
            while (true) {
                const start = self.at;
                const word = self.word();
                if (word == "const") { type.constant = true; }
                const known = word == "const" || word == "restrict" || word == "volatile" || word == "__restrict"
                    || word.startsWith("_N");
                if (!known) {
                    self.at = start;
                    break;
                }
            }
        }
        return type;
    }

    private function declarator(self: &mut TypeReader, base: CType): CType | null {
        let type = self.pointers(base);
        // "(*...)" binds before the parameters or lengths that follow it.
        let group: usize | null = null;
        if (self.peek() == '(' && self.text[self.at + 1..].trimStart().startsWith("*")) {
            group = self.at + 1;
            let depth = 0;
            while (self.at < self.text.length) {
                if (self.text[self.at] == '(') { depth += 1; }
                if (self.text[self.at] == ')') { depth -= 1; }
                self.at += 1;
                if (depth == 0) { break; }
            }
        }
        const suffixed = self.suffix(type);
        if (suffixed == null || group == null) { return suffixed; }
        const end = self.at;
        self.at = group!;
        const result = self.declarator(suffixed!);
        const closed = self.take(")");
        self.at = end;
        return closed ? result : null;
    }

    private function suffix(self: &mut TypeReader, base: CType): CType | null {
        if (self.take("(")) {
            const parsed = self.parameters(base);
            if (parsed == null) { return null; }
            const (items, result, variadic) = parsed!;
            if (variadic) { return null; }
            const list = items.iterate().map((item) => item.text.clone()).collect().join(", ");
            return CType.new(`extern "C" (${list}) => ${result.text}`, Shape.Function);
        }
        if (!self.take("[")) { return base; }
        const length = self.word().parseU64();
        if (length == null || length! == 0 || !self.take("]")) { return null; }
        const item = self.suffix(base);
        if (item == null || item!.shape != Shape.Value) { return null; }
        return CType.new(`[${item!.text}; ${length!}]`, Shape.Value);
    }
}

extend Binder {
    // A tag that is written without its keyword.
    function untagged(self: &Binder, name: str): CType | null {
        for (const tag of ["struct", "union", "enum"]) {
            const known = self.tags.get(`${tag} ${name}`);
            if (known != null) { return known!.clone(); }
        }
        return null;
    }
}

// Computes integer constants from the bodies of macros.
struct Evaluator {
    bodies: &Map<String, String>;
    constants: &Map<String, i64>;
    text: str;
    at: usize;
    depth: u32;
    unsigned: bool;

    function whole(self: &mut Evaluator): i64 | null {
        const value = self.binary(0);
        self.space();
        return self.at == self.text.length ? value : null;
    }

    private function space(self: &mut Evaluator): void {
        while (self.at < self.text.length && self.text[self.at] == ' ') { self.at += 1; }
    }

    private function binary(self: &mut Evaluator, level: u32): i64 | null {
        let left = self.operand();
        while (left != null) {
            self.space();
            const rest = self.text[self.at..];
            const (operator, strength): (str, u32) = rest.startsWith("|") ? ("|", 1)
                : rest.startsWith("^") ? ("^", 2)
                : rest.startsWith("&") ? ("&", 3)
                : rest.startsWith("<<") ? ("<<", 4)
                : rest.startsWith(">>") ? (">>", 4)
                : rest.startsWith("+") ? ("+", 5)
                : rest.startsWith("-") ? ("-", 5)
                : rest.startsWith("*") ? ("*", 6)
                : rest.startsWith("/") ? ("/", 6)
                : ("", 0);
            if (strength <= level) { break; }
            self.at += operator.length;
            const right = self.binary(strength);
            if (right == null) { return null; }
            const (a, b) = (left!, right!);
            left = match (operator) {
                "|" => Some(a | b),
                "^" => Some(a ^ b),
                "&" => Some(a & b),
                "<<" => a >= 0 && b >= 0 && b < 63 ? a.checkedMul(1 << b) : null,
                ">>" => b >= 0 && b < 64 ? Some(a >> b) : null,
                "+" => a.checkedAdd(b),
                "-" => a.checkedSub(b),
                "*" => a.checkedMul(b),
                _ => b == 0 ? null : Some(a / b),
            };
        }
        return left;
    }

    private function operand(self: &mut Evaluator): i64 | null {
        self.space();
        if (self.at == self.text.length || self.depth > 32) { return null; }
        const first = self.text[self.at];
        if (first == '(' || first == '-' || first == '~') {
            self.at += 1;
            self.depth += 1;
            const value = first == '(' ? self.binary(0) : self.operand();
            self.depth -= 1;
            if (value == null) { return null; }
            if (first == '-') { return (0 as i64).checkedSub(value!); }
            if (first == '~') { return ~value!; }
            self.space();
            if (self.at == self.text.length || self.text[self.at] != ')') { return null; }
            self.at += 1;
            return value;
        }
        if (first == '\'' && self.at + 2 < self.text.length && self.text[self.at + 2] == '\'') {
            self.at += 3;
            return self.text[self.at - 2] as i64;
        }
        const start = self.at;
        while (self.at < self.text.length && isWord(self.text[self.at])) { self.at += 1; }
        const word = self.text[start..self.at];
        if (word.isEmpty()) { return null; }
        if (first >= '0' && first <= '9') { return self.number(word); }
        const known = self.constants.get(word);
        if (known != null) { return *known!; }
        const body = self.bodies.get(word);
        if (body == null) { return null; }
        let nested = Evaluator {
            bodies: self.bodies, constants: self.constants, text: body!.asStr(), at: 0, depth: self.depth + 1, unsigned: false,
        };
        const value = nested.whole();
        if (nested.unsigned) { self.unsigned = true; }
        return value;
    }

    private function number(self: &mut Evaluator, word: str): i64 | null {
        let end = word.length;
        const isHex = word.startsWith("0x") || word.startsWith("0X");
        while (end > 1) {
            const last = word[end - 1];
            if (last != 'u' && last != 'U' && last != 'l' && last != 'L') { break; }
            if (last == 'u' || last == 'U') { self.unsigned = true; }
            end -= 1;
        }
        const digits = word[..end];
        const value = isHex
            ? digits[2..].parseU64Base(16)
            : digits.startsWith("0") && digits.length > 1 ? digits[1..].parseU64Base(8) : digits.parseU64();
        if (value == null || value! > 9223372036854775807) { return null; }
        return value! as i64;
    }
}

function isWord(byte: u8): bool {
    return byte >= 'a' && byte <= 'z' || byte >= 'A' && byte <= 'Z' || byte >= '0' && byte <= '9' || byte == '_';
}

// Names that cannot be declared in DOOM.
function isReserved(name: str): bool {
    const keyword = keywordOf(name);
    return keyword != Tok.Ident && !isContextual(keyword) || name == "self" || name == "_" || name == "simd";
}

function fieldText(item: &Json, name: str): str {
    const value = item.get(name);
    return value == null ? "" : value!.asText() ?? "";
}

function fieldBool(item: &Json, name: str): bool {
    const value = item.get(name);
    return value != null && (value!.asBool() ?? false);
}

function inner(item: &Json): []Json {
    const value = item.get("inner");
    return value == null ? [] : value!.asArray();
}

// The type of a declaration as it was written.
function qualified(item: &Json): str {
    const type = item.get("type");
    return type == null ? "" : fieldText(type!, "qualType");
}

// Position inside "(unnamed struct at file.h:1:2)".
function placeOf(text: str): String | null {
    if (!text.contains("(unnamed") && !text.contains("(anonymous")) { return null; }
    const at = text.indexOf(" at ");
    if (at == null) { return null; }
    const rest = text[at! + 4..];
    return String.from(rest[..rest.indexOf(")") ?? rest.length]);
}

// Whether a record has a definition whose layout DOOM can reproduce.
function isComplete(item: &Json): bool {
    if (!fieldBool(item, "completeDefinition")) { return false; }
    for (const part of inner(item)) {
        const kind = fieldText(part, "kind");
        if (kind == "PackedAttr" || kind == "AlignedAttr" || kind == "MaxFieldAlignmentAttr") { return false; }
        if (fieldBool(part, "isBitfield")) { return false; }
    }
    return true;
}

// The identifier of an unnamed tag that a typedef declares.
function unnamedOwner(item: &Json): String | null {
    for (const key of ["ownedTagDecl", "decl"]) {
        const tag = item.get(*key);
        const kind = tag == null ? "" : fieldText(tag!, "kind");
        if ((kind == "RecordDecl" || kind == "EnumDecl") && fieldText(tag!, "name").isEmpty()) {
            return String.from(fieldText(tag!, "id"));
        }
    }
    for (const part of inner(item)) {
        const found = unnamedOwner(part);
        if (found != null) { return found; }
    }
    return null;
}

function translate(tree: &Json, macros: str, windows: bool): String {
    let binder = Binder {
        out: String.new(), functions: String.new(), windows: windows, names: Map.new(), typedefs: Map.new(), tags: Map.new(), places: Map.new(),
        owners: Map.new(), constants: Map.new(), counter: 0,
    };
    const items = inner(tree);
    binder.collect(items);
    for (const item of items) { binder.item(item); }
    binder.macros(macros);
    if (!binder.functions.isEmpty()) { binder.out.push(`export extern "C" {\n${binder.functions}}\n`); }
    return binder.out;
}
