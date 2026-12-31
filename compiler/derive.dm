// Methods the compiler writes for `implements Clone`, `Equal`, `Ordered`,
// `Hashable`, `Display`, and `FromJson` when a type leaves them out. They are created as
// source text, so they follow the same rules as methods written by hand.
import { Ast, Kind } from "./ast.dm";
import { parseMethods } from "./parser.dm";
import { Sources } from "./source.dm";
import { Symbols } from "./symbols.dm";

struct Shape {
    name: String;
    // The type with its parameters, such as "Pair<A, B>".
    full: String;
    fields: Vector<String>;
    // Variants with the number of their payload values.
    variants: Vector<(String, usize)>;
    // Names and types of the fields of a struct, or of the payload of each
    // variant, as written in the source.
    parts: Vector<Vector<(String, String)>>;
    // Default values of the fields, empty for those without one.
    defaults: Vector<String>;
}

// The name under which derived methods know `Json` from the module that
// `FromJson` comes from.
export const JSON_ALIAS = "DerivedJson";

// "a0, a1" for the payload of a variant.
function names(prefix: str, count: usize): String {
    let parts = Vector<String>.new();
    for (const i of 0..count) { parts.push(`${prefix}${i}`); }
    return count == 0 ? String.new() : `(${parts.join(", ")})`;
}

function cloneText(shape: &Shape): String {
    let parts = Vector<String>.new();
    if (shape.variants.length == 0) {
        for (const field of &shape.fields) { parts.push(`${field}: copyOf(&self.${field})`); }
        return `function clone(self: &${shape.full}): ${shape.full} { return ${shape.name} { ${parts.join(", ")} }; }`;
    }
    for (const (name, count) of &shape.variants) {
        let values = Vector<String>.new();
        for (const i of 0..*count) { values.push(`copyOf(a${i})`); }
        const payload = *count == 0 ? String.new() : `(${values.join(", ")})`;
        parts.push(`${name}${names("a", *count)} => ${shape.name}.${name}${payload}`);
    }
    return `function clone(self: &${shape.full}): ${shape.full} { return match (self) { ${parts.join(", ")} }; }`;
}

function equalText(shape: &Shape): String {
    let parts = Vector<String>.new();
    const head = `function equals(self: &${shape.full}, other: &${shape.full}): bool`;
    if (shape.variants.length == 0) {
        for (const field of &shape.fields) { parts.push(`self.${field} == other.${field}`); }
        return `${head} { return ${parts.length == 0 ? String.from("true") : parts.join(" && ")}; }`;
    }
    for (const (name, count) of &shape.variants) {
        let tests = Vector<String>.new();
        for (const i of 0..*count) { tests.push(`*a${i} == *b${i}`); }
        const test = *count == 0 ? String.from("true") : tests.join(" && ");
        const others = shape.variants.length == 1 ? "" : ", _ => false";
        parts.push(`${name}${names("a", *count)} => match (other) { ${name}${names("b", *count)} => ${test}${others} }`);
    }
    return `${head} { return match (self) { ${parts.join(", ")} }; }`;
}

function compareText(shape: &Shape): String {
    let out = `function compare(self: &${shape.full}, other: &${shape.full}): i32 { `;
    const step = (left: str, right: str): String => {
        return `if (${left} < ${right}) { return -1; } if (${right} < ${left}) { return 1; } `;
    };
    for (const field of &shape.fields) { out.push(step(`self.${field}`, `other.${field}`)); }
    if (shape.variants.length > 0) {
        let ranks = Vector<String>.new();
        for (const i of 0..shape.variants.length) {
            const (name, count) = &shape.variants[i];
            ranks.push(`${name}${*count == 0 ? String.new() : `(${"_, ".repeat(*count - 1)}_)`} => ${i}`);
        }
        const list = ranks.join(", ");
        out.push(`const left: i32 = match (self) { ${list} }; const right: i32 = match (other) { ${list} }; `);
        out.push("if (left != right) { return left - right; } match (self) { ");
        for (const (name, count) of &shape.variants) {
            out.push(`${name}${names("a", *count)} => { `);
            if (*count > 0) {
                out.push(`match (other) { ${name}${names("b", *count)} => { `);
                for (const i of 0..*count) { out.push(step(`*a${i}`, `*b${i}`)); }
                out.push(shape.variants.length == 1 ? "}, } " : "}, _ => {}, } ");
            }
            out.push("}, ");
        }
        out.push("} ");
    }
    out.push("return 0; }");
    return out;
}

function hashText(shape: &Shape): String {
    let out = `function hash(self: &${shape.full}, seed: u64): u64 { let state = seed; `;
    for (const field of &shape.fields) { out.push(`state = self.${field}.hash(state); `); }
    if (shape.variants.length > 0) {
        out.push("match (self) { ");
        for (const i of 0..shape.variants.length) {
            const (name, count) = &shape.variants[i];
            out.push(`${name}${names("a", *count)} => { state = (${i} as u64).hash(state); `);
            for (const n of 0..*count) { out.push(`state = a${n}.hash(state); `); }
            out.push("}, ");
        }
        out.push("} ");
    }
    out.push("return state; }");
    return out;
}

function displayText(shape: &Shape): String {
    let out = `function format(self: &${shape.full}, out: &mut String): void { `;
    const put = (text: str): String => `out.push("${text}"); `;
    if (shape.variants.length == 0) {
        out.push(put(shape.fields.length == 0 ? shape.name.asStr() : &`${shape.name} { `));
        for (const i of 0..shape.fields.length) {
            const field = &shape.fields[i];
            out.push(put(`${i == 0 ? "" : ", "}${field}: `));
            out.push(`self.${field}.format(out); `);
        }
        if (shape.fields.length > 0) { out.push(put(" }")); }
    } else {
        out.push("match (self) { ");
        for (const (name, count) of &shape.variants) {
            out.push(`${name}${names("a", *count)} => { ${put(*count == 0 ? name.asStr() : &`${name}(`)}`);
            for (const i of 0..*count) { out.push(`${i == 0 ? String.new() : put(", ")}a${i}.format(out); `); }
            if (*count > 0) { out.push(put(")")); }
            out.push("}, ");
        }
        out.push("} ");
    }
    out.push("}");
    return out;
}

function fromJsonText(shape: &Shape): String {
    const read = (from: str, parts: &Vector<(String, String)>): Vector<String> => {
        return parts.map((part) => `${from}.field<${part.1}>("${part.0}")?`);
    };
    let out = `function fromJson(_json: &${JSON_ALIAS}): Result<${shape.full}, String> { `;
    if (shape.variants.length == 0) {
        const values = read("_json", &shape.parts[0]);
        let fields = Vector<String>.new();
        for (const i of 0..values.length) {
            const fallback = &shape.defaults[i];
            const known = fallback.isEmpty() ? values[i].clone() : `_json.get("${shape.fields[i]}") == null ? ${fallback} : ${values[i]}`;
            fields.push(`${shape.fields[i]}: ${known}`);
        }
        out.push(`return Ok(${shape.full} { ${fields.join(", ")} }); }`);
        return out;
    }
    out.push("const (name, body) = _json.variant()?; ");
    for (const i of 0..shape.variants.length) {
        const (name, count) = &shape.variants[i];
        const payload = *count == 0 ? String.new() : `(${read("body", &shape.parts[i]).join(", ")})`;
        out.push(`if (name == "${name}") { return Ok(${shape.name}.${name}${payload}); } `);
    }
    out.push("return Err(body.unknownVariant(name)); }");
    return out;
}

function partsOf(ast: &Ast, sources: &Sources, symbols: &Symbols, list: u32): Vector<(String, String)> {
    let parts = Vector<(String, String)>.new();
    for (const i of 0..ast.count(list)) {
        const part = ast.get(ast.item(list, i));
        parts.push((symbols.text(part.a).toString(), sources.textOf(ast.get(part.b).start, ast.get(part.b).end).toString()));
    }
    return parts;
}

function shapeOf(ast: &Ast, sources: &Sources, symbols: &Symbols, item: u32): Shape {
    const node = ast.get(item);
    const name = symbols.text(node.a).toString();
    let params = Vector<str>.new();
    for (const i of 0..ast.count(node.b)) { params.push(symbols.text(ast.get(ast.item(node.b, i)).a)); }
    let shape = Shape {
        full: params.length == 0 ? name.clone() : `${name}<${params.join(", ")}>`,
        name: name,
        fields: Vector.new(),
        variants: Vector.new(),
        parts: Vector.new(),
        defaults: Vector.new(),
    };
    if (node.kind == Kind.Struct) { shape.parts.push(partsOf(ast, sources, symbols, node.c)); }
    for (const i of 0..ast.count(node.c)) {
        const part = ast.get(ast.item(node.c, i));
        const text = symbols.text(part.a).toString();
        if (node.kind == Kind.Struct) {
            shape.fields.push(text);
            const value = ast.get(part.d);
            shape.defaults.push(part.d == 0 ? String.new() : sources.textOf(value.start, value.end).toString());
        } else {
            shape.variants.push((text, ast.count(part.b) as usize));
            shape.parts.push(partsOf(ast, sources, symbols, part.b));
        }
    }
    return shape;
}

// Add the missing methods of one parsed type.
export function derive(ast: &mut Ast, sources: &mut Sources, symbols: &mut Symbols, path: str, item: u32): void {
    const node = ast.get(item);
    if (node.kind != Kind.Struct && node.kind != Kind.Enum) { return; }
    const info = ast.typeInfo(node);
    let methods = ast.itemsOf(info.methods);
    let text = String.new();
    for (const i of 0..ast.count(info.interfaces)) {
        const contract = ast.get(ast.item(info.interfaces, i));
        if (contract.a != 0) { continue; }
        const (method, write): (str, (&Shape) => String) = match (symbols.text(contract.b)) {
            "Clone" => ("clone", cloneText),
            "Equal" => ("equals", equalText),
            "Ordered" => ("compare", compareText),
            "Hashable" => ("hash", hashText),
            "Display" => ("format", displayText),
            "FromJson" => ("fromJson", fromJsonText),
            _ => { continue; },
        };
        let present = false;
        for (const id of &methods) { if (symbols.text(ast.get(*id).a) == method) { present = true; } }
        if (!present) { text.push(`${write(&shapeOf(ast, sources, symbols, item))}\n`); }
    }
    if (text.length == 0) { return; }
    const label = `${path} (derived for ${symbols.text(node.a)})`;
    const file = sources.add(label.clone(), label, text);
    for (const method of parseMethods(ast, sources, symbols, file).intoIterator()) { methods.push(method); }
    const list = ast.addList(&methods);
    ast.words[node.d] = list;
}

// Let derived methods name the type `Json` wherever a module imports
// `FromJson`.
export function importJson(ast: &mut Ast, symbols: &mut Symbols, item: u32): void {
    const node = ast.get(item);
    if (node.kind != Kind.Import || node.c != 0 || node.d != 0) { return; }
    let names = ast.itemsOf(node.b);
    for (const i of 0..names.length / 3) {
        if (symbols.text(names[i * 3]) != "FromJson") { continue; }
        const position = names[i * 3 + 2];
        names.append([symbols.add("Json"), symbols.add(JSON_ALIAS), position]);
        const list = ast.addList(&names);
        ast.nodes[item].b = list;
        return;
    }
}
