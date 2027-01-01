// Finds what was probably meant when a name does not exist.
import { Kind, Node, PRIVATE } from "./ast.dm";
import { PROBE } from "./complete.dm";
import { editDistance } from "./distance.dm";
import { Compiler, EntityKind, Env } from "./compiler.dm";
import { Tok } from "./lexer.dm";
import { isWord } from "./names.dm";
import { AS_STR, CLONE, ERR, GET, RESULT, SELF_TYPE } from "./symbols.dm";
import { ANY, ERROR, I32, STR, TypeKind, U8 } from "./types.dm";
import { CERTAIN } from "./source.dm";

// Names that other languages use for members of the standard library.
const FAMILIAR = [
    ("clone", "share"),
    ("size", "length"), ("len", "length"), ("size", "count"), ("len", "count"), ("count", "length"), ("length", "count"),
    ("includes", "contains"), ("include", "contains"), ("has", "contains"), ("contains", "has"), ("containsKey", "has"), ("contains_key", "has"),
    ("push", "add"), ("push", "pushBack"), ("append", "push"), ("push_back", "pushBack"), ("push_back", "push"),
    ("pushBack", "push"), ("add", "push"), ("push_str", "push"), ("insert", "set"), ("insert", "add"), ("put", "set"),
    ("delete", "remove"), ("shift", "popFront"), ("unshift", "pushFront"), ("pop", "popBack"), ("concat", "append"),
    ("to_string", "toString"), ("to_owned", "toString"), ("as_str", "asStr"), ("iter", "iterate"),
    ("into_iter", "intoIterator"), ("entries", "iterate"), ("json", "decode"), ("status", "new"), ("find", "indexOf"), ("unwrap", "expect"),
    ("is_empty", "isEmpty"), ("empty", "isEmpty"), ("toUpperCase", "toUpperAscii"), ("toUpper", "toUpperAscii"),
    ("toLowerCase", "toLowerAscii"), ("toLower", "toLowerAscii"), ("splice", "removeRange"), ("remove", "removeAt"),
    ("sort_by", "sortBy"), ("any", "some"), ("all", "every"), ("fold", "reduce"), ("recv", "receive"), ("parseInt", "parseI64"), ("parseU32", "parseInteger"), ("parseU8", "parseInteger"), ("parseUsize", "parseInteger"),
    ("parseFloat", "parseF64"), ("peek", "last"), ("collect", "toVector"),
    ("copied", "cloned"), ("position", "findIndex"), ("isMatch", "matches"), ("is_match", "matches"), ("test", "matches"), ("getOrDefault", "getOrSet"), ("getOrInsert", "getOrSet"), ("rev", "reverse"),
    ("toVector", "collect"), ("toArray", "collect"), ("toArray", "toVector"), ("toList", "collect"), ("to_vec", "toVector"), ("create", "new"), ("splitWhitespace", "words"), ("split_whitespace", "words"), ("compile", "parse"), ("spawn", "start"), ("unique", "dedup"),
];

// Types and values of other languages, and what to use instead.
const FOREIGN = [
    ("string", "'str' for a view of text or 'String' for text that is owned"), ("number", "'i32', 'i64', 'usize', or 'f64'"),
    ("any", "a type parameter or 'dyn' with an interface"), ("unknown", "a type parameter or 'dyn' with an interface"),
    ("Array", "'Vector<T>', or a slice '[]T' for a parameter"), ("Promise", "'async function' with the type of the value"),
    ("Option", "'T | null'"), ("Optional", "'T | null'"), ("Error", "an enum or 'String' as error of 'Result<T, E>'"),
    ("console", "'println(...)'"), ("undefined", "'null'"), ("nil", "'null'"), ("None", "'null'"), ("nullptr", "'null'"), ("this", "'self'"),
    ("True", "'true'"), ("False", "'false'"), ("printf", "'println(...)' with a template"), ("Math", "methods of numbers such as 'x.sqrt()', and 'PI' of std/math"),
    ("boolean", "'bool'"), ("int", "'i32'"), ("uint", "'u32'"), ("long", "'i64'"), ("float", "'f32'"), ("double", "'f64'"), ("byte", "'u8'"),
    ("char", "'u8' for a byte or 'u32' for a character, '${value:c}' shows it in a template"), ("Vec", "'Vector'"), ("HashMap", "'Map'"), ("Dict", "'Map'"), ("Record", "'Map'"),
    ("HashSet", "'Set'"), ("BTreeMap", "'SortedMap'"), ("BigInteger", "'BigInt'"), ("RegExp", "'Regex'"), ("setTimeout", "'sleep' of std/time or std/async"),
    ("require", "'import'"), ("fetch", "'Client' of std/http"), ("process", "the functions of std/process"),
    ("unreachable", "'panic(...)' with a reason"), ("todo", "'panic(...)' with a reason"), ("unimplemented", "'panic(...)' with a reason"),
    ("len", "'value.length'"), ("assert_eq", "'assertEqual' of std/testing"),
];

// Functions of other languages, and those of the standard library that do the same.
const ELSEWHERE = [
    ("readFile", "readText", "std/fs"), ("readFileSync", "readText", "std/fs"), ("read_to_string", "readText", "std/fs"),
    ("writeFile", "writeText", "std/fs"), ("writeFileSync", "writeText", "std/fs"), ("readdir", "readDirectory", "std/fs"),
    ("readDir", "readDirectory", "std/fs"), ("read_dir", "readDirectory", "std/fs"), ("listDirectory", "readDirectory", "std/fs"),
    ("mkdir", "createDirectories", "std/fs"), ("unlink", "removeFile", "std/fs"), ("deleteFile", "removeFile", "std/fs"),
    ("rmdir", "removeDirectory", "std/fs"), ("fileExists", "exists", "std/fs"), ("existsSync", "exists", "std/fs"),
    ("stat", "metadata", "std/fs"), ("cwd", "currentDirectory", "std/fs"), ("getcwd", "currentDirectory", "std/fs"),
    ("arguments", "args", "std/process"), ("argv", "args", "std/process"), ("getenv", "environment", "std/process"),
    ("env", "environment", "std/process"), ("isAlpha", "isLetter", "std/ascii"), ("is_alphabetic", "isLetter", "std/ascii"),
    ("isAlphaNumeric", "isLetterOrDigit", "std/ascii"), ("isAlphanumeric", "isLetterOrDigit", "std/ascii"), ("isAlnum", "isLetterOrDigit", "std/ascii"),
    ("isWhitespace", "isSpace", "std/ascii"), ("isLowerCase", "isLower", "std/ascii"), ("isUpperCase", "isUpper", "std/ascii"), ("exec", "Command", "std/process"),
    ("Process", "Command", "std/process"), ("availableParallelism", "processorCount", "std/thread"), ("available_parallelism", "processorCount", "std/thread"), ("Rand", "Random", "std/random"), ("Date", "DateTime", "std/time"),
    ("Server", "serve", "std/http"), ("createServer", "serve", "std/http"), ("HttpServer", "serve", "std/http"),
    ("sha256", "Sha256.digest", "std/hash"), ("sha512", "Sha512.digest", "std/hash"), ("hex", "encode", "std/hex"), ("toHex", "encode", "std/hex"), ("createHash", "Sha256.new", "std/hash"),
    ("malloc", "allocate", "std/memory"), ("free", "release", "std/memory"), ("dealloc", "release", "std/memory"), ("deallocate", "release", "std/memory"),
    ("realloc", "reallocate", "std/memory"), ("memcpy", "moveElements", "std/memory"), ("memmove", "moveElements", "std/memory"),
    ("Regexp", "Regex", "std/regex"), ("eprintln", "printError", "std/io"), ("eprint", "printError", "std/io"), ("input", "readLine", "std/io"), ("readline", "readLine", "std/io"), ("prompt", "readLine", "std/io"), ("stdin", "readInput", "std/io"),
];

// Whether a name such as `to_le_bytes` is about the bytes of a number.
function namesBytes(word: str): bool {
    const lower = word.toLowerAscii();
    return lower.endsWith("bytes") || lower.contains("endian");
}

// The most similar name that is close enough to be a typo.
struct Nearest {
    wanted: str;
    name: String;
    distance: usize;

    function new(wanted: str): Nearest {
        return Nearest { wanted: wanted, name: String.new(), distance: wanted.length / 3 + 1 };
    }

    function consider(self: &mut Nearest, name: str): void {
        const distance = editDistance(self.wanted, name);
        if (distance >= self.distance) { return; }
        self.distance = distance;
        self.name = String.from(name);
    }
}

extend Compiler {
    // Report a name that is not in scope.
    function unknownName(self: &mut Compiler, node: u32, name: u32): void {
        if (self.isProbe(name)) { return self.notice(Value, ANY, 0); }
        const word = self.text(name).toString();
        let nearest = Nearest.new(&word);
        for (const binding of &self.frame.bindings) { nearest.consider(self.text(binding.name)); }
        for (const known of self.modules[self.frame.module as usize].scope.keys()) { nearest.consider(self.text(*known)); }
        // Everything knows the names of the prelude. Its types are no values.
        for (const known of self.modules[0].exports.keys()) {
            const entity = self.exported(0, *known) ?? continue;
            if (entity.kind == EntityKind.Function) { nearest.consider(self.text(*known)); }
        }
        const start = self.ast.get(node).start;
        const own = self.frame.env.get(SELF_TYPE);
        if (own != null) {
            // Functions of a type need its name even inside of the type.
            const declaration = self.types.get(own!).data;
            const isMethod = self.methodNames(own!).contains(&word);
            if (isMethod || self.namesOf(&self.functionNodes(own!, declaration)).contains(&word)) {
                const before = (isMethod ? "self" : self.text(self.ast.get(declaration).a)).toString();
                self.sources.error(start, start + word.length as u32, `unknown name '${word}', write '${before}.${word}'`);
                self.sources.suggest(start, start, start, `${before}.`);
                return;
            }
        }
        if (nearest.distance > 0 && self.missingImport(node, &word, "name")) { return; }
        if ((nearest.distance > 1 || nearest.name == "println") && (self.explainName(start, "name", &word) || self.explainElsewhere(start, `unknown name '${word}'`, &word))) { return; }
        const owner = nearest.distance > 0 ? self.variantOwner(name) : String.new();
        if (!owner.isEmpty()) {
            self.sources.error(start, start + word.length as u32, `unknown name '${word}', write '${owner}.${word}'`);
            self.sources.suggest(start, start, start, `${owner}.`);
            return;
        }
        self.unknown(start, `unknown name '${word}'`, &word, &nearest.name);
    }

    // Report `toJson(value)` when `value.toJson()` is meant.
    function isMethodCall(self: &mut Compiler, node: u32, callee: Node, items: []u32): bool {
        if (items.isEmpty() || self.isProbe(callee.a) || self.findBinding(callee.a) != null || self.lookup(callee.a) != null) { return false; }
        let value = items[0];
        let n = self.ast.get(value);
        if (n.kind == Kind.Borrow) {
            value = n.a;
            n = self.ast.get(value);
        }
        if (n.kind != Kind.Name && n.kind != Kind.Member && n.kind != Kind.Index && n.kind != Kind.Call) { return false; }
        const word = self.text(callee.a).toString();
        const type = self.types.stripReferences(self.typeOf(value, ANY));
        if (type == ERROR || !self.methodNames(type).contains(&word)) { return false; }
        const others = items[1..].iterate().map((item) => self.sourceText(*item).toString()).collect().join(", ");
        const text = `${self.sourceText(value)}.${word}(${others})`;
        self.sources.error(callee.start, callee.start + word.length as u32, `unknown name '${word}', write '${text}'`);
        self.sources.suggest(callee.start, self.ast.get(node).start, self.ast.get(node).end, text);
        return true;
    }

    // Report a type that misses an interface. The compiler can write the methods
    // of some interfaces when a type only names them.
    function lacks(self: &mut Compiler, node: u32, type: u32, name: str): void {
        const message = `${self.describe(type)} does not implement ${name}`;
        const isDerived = ["Clone", "Display", "Equal", "Hashable", "Ordered", "FromJson", "ToJson"].iterate().some((known) => name == *known);
        // The items of a list decide for the list.
        let owner = self.types.stripReferences(type);
        while (isDerived && owner != ERROR && !self.isOwnType(owner)) {
            const items = self.types.argumentList(owner);
            owner = ERROR;
            for (const item of items) {
                const inner = self.types.stripReferences(*item);
                if (self.isOwnType(inner) || self.types.argumentList(inner).length > 0) { owner = inner; }
            }
        }
        if (!isDerived || owner == ERROR) { return self.errorAt(node, message); }
        const declaration = self.ast.get(self.types.get(owner).data);
        const start = declaration.start;
        const file = &self.sources.files[self.sources.fileOf(start)];
        const head = file.text[(start - file.base) as usize..];
        const header = head[..head.indexOf("{") ?? head.length].trimEnd();
        // A name that is there already needs an import.
        if (header.contains(name)) { return self.errorAt(node, message); }
        const at = start + header.length as u32;
        const text = header.contains(" implements ") ? `, ${name}` : ` implements ${name}`;
        const word = declaration.kind == Kind.Enum ? "enum" : "struct";
        self.errorAt(node, `${message}, declare '${word} ${self.text(declaration.a)} implements ${name}'`);
        self.sources.suggest(self.ast.get(node).start, at, at, text);
    }

    // Whether the program declares a type, and not the standard library.
    private function isOwnType(self: &Compiler, type: u32): bool {
        const kind = self.types.kind(type);
        if (kind != TypeKind.Struct && kind != TypeKind.Enum) { return false; }
        const start = self.ast.get(self.types.get(type).data).start;
        return !self.sources.files[self.sources.fileOf(start)].path.startsWith(&`${self.standard}/`);
    }

    // The enum in scope that has a certain variant, or an empty text.
    private function variantOwner(self: &mut Compiler, name: u32): String {
        for (const (known, entity) of self.modules[self.frame.module as usize].scope.iterate()) {
            if (entity.kind != EntityKind.Type) { continue; }
            const n = self.ast.get(entity.id);
            if (n.kind != Kind.Enum) { continue; }
            for (const i of 0..self.ast.count(n.c)) {
                if (self.ast.get(self.ast.item(n.c, i)).a == name) { return self.text(*known).toString(); }
            }
        }
        return String.new();
    }

    // Report a change of something that is only lent for reading, and name the
    // method that lends it for changes. The value can come from a variable.
    function readOnly(self: &mut Compiler, node: u32, variable: u32, message: String): void {
        let source = node;
        const declared = self.ast.get(variable);
        if (declared.kind == Kind.Param && declared.b != 0) {
            // `self: &Self`, `list: []T`, and `place: *const T` have a form that can change.
            const type = self.sourceText(declared.b).toString();
            const head = ["&", "[]", "*const "].iterate().find((head) => type.startsWith(*head) && !type[head.length..].startsWith("mut "));
            if (head != null) {
                const changed = `${head.stripSuffix("const ") ?? *head}mut `;
                self.errorAt(node, `${message}, declare '${self.text(declared.a)}: ${changed}${type[head.length..]}'`);
                const start = self.ast.get(declared.b).start;
                self.sources.suggest(self.ast.get(node).start, start, start + head.length as u32, changed);
                return;
            }
        }
        if (variable != 0) {
            let items: u32 = 0;
            for (const n of &self.ast.nodes) {
                if (n.kind == Kind.Let && n.a == variable) { source = n.c; }
                if (n.kind == Kind.ForOf && n.a == variable) { items = n.b; }
            }
            if (items != 0) {
                const start = self.ast.get(items).start;
                const isBorrow = self.ast.get(items).kind == Kind.Borrow;
                const named = isBorrow ? self.ast.get(items).a : items;
                if (self.ast.get(named).kind == Kind.Name || self.ast.get(named).kind == Kind.Member) {
                    const text = self.sourceText(named).toString();
                    self.errorAt(node, `${message}, loop over '&mut ${text}' instead`);
                    self.sources.suggest(self.ast.get(node).start, start, self.ast.get(named).start, `&mut `);
                    return;
                }
            }
        }
        while (true) {
            const n = self.ast.get(source);
            const callee = n.kind == Kind.Call ? self.ast.get(n.a) : n;
            if (n.kind == Kind.Call && callee.kind == Kind.Member) {
                const name = self.text(callee.b).toString();
                const isReader = ["get", "at", "first", "last"].iterate().some((known) => name == *known);
                if (!isReader && source != node) { break; }
                if (!isReader) {
                    // The method that changes it.
                    source = callee.a;
                    continue;
                }
                self.errorAt(node, `${message}, call '${name}Mut' instead of '${name}'`);
                self.sources.suggest(self.ast.get(node).start, callee.end, callee.end, `Mut`);
                return;
            }
            if (n.kind != Kind.Unwrap && n.kind != Kind.Try && n.kind != Kind.Member && n.kind != Kind.Index) { break; }
            source = n.a;
        }
        self.errorAt(node, message);
    }

    // Report a module that the standard library does not have. What is imported
    // from it tells which one is meant.
    function unknownModule(self: &mut Compiler, node: Node, specifier: str): void {
        const message = `there is no module '${specifier}'`;
        const names = node.b == 0 ? Vector.new() : self.ast.itemsOf(node.b);
        for (const i of 0..names.length / 3) {
            const word = self.text(names[i * 3]).toString();
            const module = self.standardModule(&word) ?? continue;
            self.sources.error(node.start, node.end, `${message}, '${word}' is in "${module}"`);
            self.sources.suggest(node.start, node.start, node.end, `"${module}"`);
            return;
        }
        let nearest = Nearest.new(specifier);
        for (const modules of self.standardNames().values()) { for (const module of modules) { nearest.consider(module); } }
        const hint = nearest.name.isEmpty() ? String.new() : `, did you mean '${nearest.name}'?`;
        self.sources.error(node.start, node.end, `${message}${hint}`);
    }

    // Report a name in an import that its module does not have.
    function notExported(self: &mut Compiler, start: u32, path: u32, module: u32, name: u32): void {
        if (self.isProbe(name)) {
            self.notice(Import, ANY, 0);
            self.probe.module = module;
            return;
        }
        const word = self.text(name).toString();
        const message = `'${self.text(path)}' does not export '${word}'`;
        const isStandard = self.text(path).startsWith("std/");
        // Others call it `parse` what is `parseJson` here.
        const longer = self.modules[module].exports.keys().map((known) => self.text(*known)).filter((known) => word.length > 3 && known.startsWith(word)).map((known) => known.toString()).collect();
        if (longer.length == 1) { return self.renamed(start, &message, &word, &longer[0]); }
        if (isStandard && word == "stringify") { return self.unknown(start, `${message}, call 'toJson()' on a value that implements ToJson`, &word, ""); }
        const place = isStandard ? self.standardModule(&word) : null;
        if (place != null) {
            self.sources.error(start, start + word.length as u32, `${message}, import it from "${place}"`);
            return;
        }
        if (isStandard && self.explainElsewhere(start, &message, &word)) { return; }
        let nearest = Nearest.new(&word);
        for (const known of self.modules[module as usize].exports.keys()) { nearest.consider(self.text(*known)); }
        let names = self.modules[module as usize].exports.keys().map((known) => `'${self.text(*known)}'`).collect();
        names.sort();
        const all = nearest.name.isEmpty() && names.length > 0 && names.length <= 8 ? `, it has ${names.join(", ")}` : String.new();
        self.renamed(start, `${message}${all}`, &word, &nearest.name);
    }

    // Report the wrong name of an import. Code that uses it keeps working with
    // the suggestion.
    private function renamed(self: &mut Compiler, start: u32, message: str, word: str, near: str): void {
        self.unknown(start, message, word, near);
        const file = &self.sources.files[self.sources.fileOf(start)];
        const isUsed = file.text[(start - file.base) as usize + word.length..].contains(word);
        if (!near.isEmpty() && isUsed) { self.sources.suggest(start, start, start + word.length as u32, `${near} as ${word}`); }
    }

    function unknownType(self: &mut Compiler, node: u32, word: str): void {
        if (word == PROBE) { self.notice(Type, ANY, 0); }
        const start = self.ast.get(node).start;
        if (!self.explainName(start, "type", word)) { self.errorAt(node, `unknown type '${word}'`); }
    }

    // Explain a name of another language.
    private function explainName(self: &mut Compiler, start: u32, what: str, word: str): bool {
        for (const (name, advice) of &FOREIGN) {
            if (*name != word) { continue; }
            const end = start + word.length as u32;
            self.sources.error(start, end, `unknown ${what} '${word}', use ${*advice}`);
            const plain = advice.trimStart()[1..advice.length - 1];
            // Only a single name can take its place.
            const isName = advice.endsWith("'") && plain.bytes().every((byte) => *byte >= '0' && *byte <= 'z' && *byte != '<');
            if (isName) { self.sources.suggest(start, start, end, String.from(plain)); }
            return true;
        }
        return false;
    }

    // Name the function of the standard library that does what one of another
    // language does.
    private function explainElsewhere(self: &mut Compiler, start: u32, message: str, word: str): bool {
        for (const (name, known, module) of &ELSEWHERE) {
            if (*name != word) { continue; }
            const end = start + word.length as u32;
            self.sources.error(start, end, `${message}, use '${*known}' of ${*module}`);
            if (!known.contains(".")) { self.sources.suggest(start, start, end, known.toString()); }
            return true;
        }
        return false;
    }

    // Report that something only lent for reading cannot be taken.
    function cannotMove(self: &mut Compiler, node: u32, type: u32): void {
        const message = `cannot move ${self.describe(type)} out of a reference`;
        if (self.findMethod(type, CLONE) == null) { return self.errorAt(node, `${message}, pass a copy instead`); }
        self.errorAt(node, `${message}, pass a copy with 'clone()'`);
        self.suggestClone(node);
    }

    // Offer to copy the value that the last message is about.
    function suggestClone(self: &mut Compiler, node: u32): void {
        let n = self.ast.get(node);
        if (n.kind == Kind.Position) { n = self.ast.get(n.a); }
        if (n.kind != Kind.Name && n.kind != Kind.Member && n.kind != Kind.Index && n.kind != Kind.Call) { return; }
        self.suggestChange(node, n.end, n.end, `.clone()`);
    }

    // Explain `value ?? Err(...)`, where the right side is no value but the
    // result of the function.
    function explainFailure(self: &mut Compiler, node: u32, want: u32): bool {
        const n = self.ast.get(node);
        const other = self.ast.get(n.b);
        if (other.kind != Kind.Call) { return false; }
        const callee = self.ast.get(other.a);
        if (callee.kind != Kind.Name || callee.a != ERR || self.findBinding(ERR) != null) { return false; }
        const isResult = want != ANY && self.isDeclared(want, RESULT);
        const advice = isResult ? "Ok(value ?? return Err(...))" : "value ?? return Err(...)";
        self.errorAt(n.b, `'??' needs a value here, write '${advice}'`);
        const failure = self.sourceText(n.b).toString();
        if (isResult) {
            self.sources.suggest(other.start, n.start, n.end, `Ok(${self.sourceText(n.a)} ?? return ${failure})`);
        } else {
            self.sources.suggest(other.start, other.start, other.start, "return ".toString());
        }
        return true;
    }

    // Report a wrong name and offer another one if there is any.
    private function unknown(self: &mut Compiler, start: u32, message: str, word: str, near: str): void {
        const end = start + word.length as u32;
        const hint = near.isEmpty() ? String.new() : `, did you mean '${near}'?`;
        self.sources.error(start, end, `${message}${hint}`);
        if (!near.isEmpty()) { self.sources.suggest(start, start, end, String.from(near)); }
    }

    // Suggest a value that can grow where the variable is declared that an
    // expression such as `list.push(1)` or `text += "a"` changes.
    function suggestGrowing(self: &mut Compiler, node: u32, error: u32): void {
        const n = self.ast.get(node);
        const callee = self.ast.get(n.a);
        const target = self.ast.get(callee.kind == Kind.Member ? callee.a : n.a);
        if (target.kind != Kind.Name) { return; }
        const binding = self.frame.bindings.iterate().reverse().find((one) => one.name == target.a) ?? return;
        const pattern = binding.node;
        const declaration = self.ast.nodes.iterate().find((one) => one.kind == Kind.Let && one.a == pattern) ?? return;
        if (declaration.b != 0 || declaration.c == 0) { return; }
        const value = self.ast.get(declaration.c);
        const text = self.sources.textOf(value.start, value.end);
        const isText = value.kind == Kind.Str;
        if (!isText && value.kind != Kind.Array) { return; }
        const change = text == "\"\"" ? `String.new()` : isText ? `${text}.toString()` : `Vector.of(${text})`;
        self.sources.suggest(error, value.start, value.end, change);
    }

    // Where a member name starts in an expression such as `value.name(...)`.
    private function memberStart(self: &Compiler, node: u32): u32 {
        const n = self.ast.get(node);
        const callee = n.kind == Kind.Call ? self.ast.get(n.a) : n;
        if (callee.kind != Kind.Member) { return n.start; }
        return callee.end - self.text(callee.b).length as u32;
    }

    // Report a function or variant that a type does not have. The type can be
    // ERROR while the arguments of its declaration are open.
    function unknownFunction(self: &mut Compiler, node: u32, type: u32, declaration: u32, name: u32, what: str): void {
        if (self.isProbe(name)) { return self.notice(Function, type, declaration); }
        const word = self.text(name).toString();
        if (self.types.isInteger(type) && namesBytes(&word)) {
            return self.unknown(self.memberStart(node), `${self.describe(type)} has no ${what} '${word}', 'ByteReader' of std/binary reads numbers from bytes`, &word, "");
        }
        const names = self.functionNames(type, declaration);
        let near = String.new();
        for (const (other, known) of &FAMILIAR) {
            if (*other == &word && names.iterate().some((one) => one == *known)) { near = known.toString(); }
        }
        if (near.isEmpty()) {
            let nearest = Nearest.new(&word);
            for (const known of &names) { nearest.consider(known); }
            near = nearest.name;
        }
        const label = type == ERROR ? `'${self.text(self.ast.get(declaration).a)}'` : self.describe(type);
        let message = `${label} has no ${what} '${word}'`;
        if (near.isEmpty() && names.length > 0 && names.length <= 6) {
            message.push(`, it has ${names.iterate().map((known) => `'${known}'`).collect().join(", ")}`);
        }
        self.unknown(self.memberStart(node), &message, &word, &near);
    }

    // The variants of a type and its functions without a receiver.
    private function functionNames(self: &mut Compiler, type: u32, declaration: u32): Vector<String> {
        const n = self.ast.get(declaration);
        let names = Vector<String>.new();
        if (n.kind == Kind.Enum) {
            for (const id of self.ast.itemsOf(n.c)) { names.push(self.text(self.ast.get(id).a).toString()); }
        }
        names.append(&self.namesOf(&self.functionNodes(type, declaration)));
        return names;
    }

    function functionNodes(self: &mut Compiler, type: u32, declaration: u32): Vector<u32> {
        let lists = Vector<u32>.new();
        const n = self.ast.get(declaration);
        if (n.kind == Kind.Enum || n.kind == Kind.Struct) { lists.push(self.ast.typeInfo(n).methods); }
        for (const i of 0..self.extensions.length) {
            const extension = self.extensions[i];
            const applies = type == ERROR ? self.extends(extension, declaration) : self.matchExtend(extension, type) != null;
            if (applies) { lists.push(self.ast.get(extension).c); }
        }
        return self.visibleFunctions(&lists, false);
    }

    private function namesOf(self: &Compiler, nodes: &Vector<u32>): Vector<String> {
        return nodes.iterate().map((id) => self.text(self.ast.get(*id).a).toString()).collect();
    }

    function unknownMethod(self: &mut Compiler, node: u32, type: u32, name: u32): void {
        if (self.isProbe(name)) { return self.notice(Member, type, 0); }
        const word = self.text(name).toString();
        const message = `${self.describe(type)} has no method '${word}'`;
        if (word == "length" && !self.memberNamed(type, "length").isEmpty()) {
            return self.unknown(self.memberStart(node), `${message}, 'length' is a field`, &word, "");
        }
        const start = self.memberStart(node);
        const closed = self.closedHint(type, &word);
        if (!closed.isEmpty()) { return self.unknown(start, `${message}, ${closed}`, &word, ""); }
        const lacking = self.lackingInterface(type, name);
        if (lacking != null) {
            const (part, bound) = lacking!;
            const interface_ = self.text(self.ast.get(bound).b).toString();
            const shares = interface_ == "Clone" && !self.memberNamed(part, "share").isEmpty();
            const hint = shares && word == "cloned" ? ", write 'map((item) => item.share())'" : shares ? ", it has 'share()'" : "";
            self.unknown(start, `'${word}' needs ${self.describe(part)} to implement ${interface_}${hint}`, &word, "");
            if (shares && word == "cloned") { self.sources.suggest(start, start, self.ast.get(node).end, "map((item) => item.share())".toString()); }
            return;
        }
        for (const (method, interface_) of [("clone", "Clone"), ("compare", "Ordered"), ("equals", "Equal"), ("hash", "Hashable"), ("toString", "Display")]) {
            if (*method == word && self.isOwnType(self.types.stripReferences(type))) { return self.lacks(node, type, *interface_); }
        }
        if (word == "entries" && self.elementOf(type) != ERROR) {
            self.unknown(start, `${message}, write 'iterate().enumerate()'`, &word, "");
            return self.sources.suggest(start, start, start + word.length as u32, `iterate().enumerate`);
        }
        if (self.types.kind(type) == TypeKind.Pointer && ["add", "sub", "offset", "plus", "read", "write"].iterate().some((name) => word == *name)) {
            const hint = word == "read" || word == "write" ? "its value is '*pointer'" : "the value 'n' places behind it is 'pointer[n]'";
            return self.unknown(start, `${message}, ${hint}`, &word, "");
        }
        if (self.types.isInteger(self.types.stripReferences(type)) && namesBytes(&word)) {
            return self.unknown(start, `${message}, 'ByteWriter' of std/binary writes the bytes of numbers`, &word, "");
        }
        const near = self.familiar(type, &word);
        const grows = ["push", "pop", "append", "insert", "remove", "shift", "unshift", "splice", "add", "clear"];
        if (near.isEmpty() && self.types.kind(type) == TypeKind.Array && grows.iterate().some((name) => word == *name)) {
            self.unknown(start, `${message}, its length is fixed, use 'Vector.of([...])'`, &word, "");
            return self.suggestGrowing(node, start);
        }
        if (near.isEmpty() && self.types.stripReferences(type) == STR && ["push", "pushChar", "pushAscii", "append", "add", "clear"].iterate().some((name) => word == *name)) {
            self.unknown(start, `${message}, text that grows is a 'String'`, &word, "");
            return self.suggestGrowing(node, start);
        }
        const isPart = ["slice", "substring", "substr", "subarray", "subslice"].iterate().some((name) => word == *name);
        const plain = self.types.stripReferences(type);
        if (near.isEmpty() && isPart && (self.elementOf(type) != ERROR || plain == STR || self.describe(plain) == "String")) {
            return self.unknown(start, `${message}, write 'value[from..to]'`, &word, "");
        }
        if (word == "parse" && (plain == STR || self.describe(plain) == "String")) {
            return self.unknown(start, `${message}, it has 'parseF64()', 'parseI64()', and 'parseInteger<T>()'`, &word, "");
        }
        // Bytes and other plain values have functions instead.
        const own = self.types.isInteger(type) ? byteFunction(&word) : word.asStr();
        const module = near.isEmpty() ? self.standardModule(own, type == U8) : null;
        if (module != null && own.bytes()[0] >= 'a') {
            self.unknown(start, `${message}, call '${own}(...)' of ${module!}`, &word, "");
            const n = self.ast.get(node);
            if (n.kind == Kind.Call && self.ast.count(n.b) == 0) {
                self.sources.suggest(start, n.start, n.end, `${own}(${self.sourceText(self.ast.get(n.a).a)})`);
            }
            return;
        }
        if (word == "entry" && !self.memberNamed(type, "getOrSet").isEmpty()) {
            return self.unknown(start, `${message}, 'getOrSet(key, value)' adds what is missing and returns a reference`, &word, "");
        }
        if (near == word) { return self.unknown(start, `'${word}' needs a slice that can change, ${self.describe(type)} is shared`, &word, ""); }
        self.unknown(start, `${message}${near.isEmpty() ? self.listed(type) : String.new()}`, &word, &near);
        // A field takes the place of the whole call.
        if (!near.isEmpty() && self.fieldNames(type).contains(&near)) { self.sources.suggest(start, start, self.ast.get(node).end, near); }
    }

    // The members of a type with few of them, for a message.
    private function listed(self: &mut Compiler, type: u32): String {
        const names = self.memberNames(type);
        if (names.isEmpty() || names.length > 6) { return String.new(); }
        return `, it has ${names.iterate().map((known) => `'${known}'`).collect().join(", ")}`;
    }

    // The interface that a part of a type misses for a method.
    function lackingInterface(self: &mut Compiler, type: u32, name: u32): (u32, u32) | null {
        const element = self.elementOf(type);
        const view = element == ERROR ? type : self.types.slice(element, false);
        for (const i of 0..self.extensions.length) {
            const extension = self.extensions[i];
            if (self.namedMethod(self.ast.get(extension).c, name) == 0) { continue; }
            for (const candidate of [type, view]) {
                self.failedBound = null;
                const _ = self.matchExtend(extension, *candidate);
                const failed = self.failedBound;
                if (failed != null && failed!.0 != type && failed!.0 != view) { return failed; }
            }
        }
        return null;
    }

    function unknownField(self: &mut Compiler, node: u32, type: u32, name: u32): void {
        if (self.isProbe(name)) { return self.notice(Member, type, 0); }
        const word = self.text(name).toString();
        // A struct has the same fields for all types.
        const isCertain = self.types.kind(type) == TypeKind.Struct && !self.isStandIn(type);
        const message = `${isCertain ? CERTAIN : ""}${self.describe(type)} has no field '${word}'`;
        if (self.findMethod(type, name) != null) {
            const (start, end) = (self.memberStart(node), self.ast.get(node).end);
            self.unknown(start, `${message}, call the method with '()'`, &word, "");
            return self.sources.suggest(start, end, end, `()`);
        }
        const closed = self.closedHint(type, &word);
        if (!closed.isEmpty()) { return self.unknown(self.memberStart(node), `${message}, ${closed}`, &word, ""); }
        const near = self.familiar(type, &word);
        self.unknown(self.memberStart(node), &message, &word, &near);
    }

    // How to get the number out of a holder that operators do not look into,
    // such as a `Cell`.
    function insideHint(self: &mut Compiler, type: u32): String {
        let calls = String.new();
        let inner = type;
        for (const _ of 0..3) {
            inner = self.types.stripReferences(self.lentBy(inner, GET));
            if (inner == ERROR) { break; }
            calls.push(".get()");
            if (self.types.isInteger(inner) || self.types.isFloat(inner)) { return `, take its value with '${calls}'`; }
        }
        return String.new();
    }

    // Functions that order things return a number below, at, or above zero.
    // Report a closure that subtracts other numbers or asks a question instead.
    function orderMismatch(self: &mut Compiler, node: u32, found: u32, want: u32): bool {
        const n = self.ast.get(node);
        if (want != I32 || !self.frame.isClosure || n.kind != Kind.Binary) { return false; }
        const isQuestion = n.c == Tok.Less as u32 || n.c == Tok.Greater as u32;
        if (!isQuestion && n.c != Tok.Minus as u32 || self.isLiteral(n.a) || self.isLiteral(n.b)) { return false; }
        const (first, second) = n.c == Tok.Greater as u32 ? (n.b, n.a) : (n.a, n.b);
        const part = (id: u32): str => {
            const at = self.ast.get(id);
            return self.sources.textOf(at.start, at.end);
        };
        const (left, right) = (part(first), part(second));
        const (own, other) = (left.stripPrefix("*") ?? left, right.stripPrefix("*") ?? right);
        const isPlain = [own, other].iterate().every((text) => text.bytes().iterate().every((byte) => isWord(*byte) || *byte == '.'));
        if (!isPlain) { return false; }
        const text = `${own}.compare(${right.startsWith("*") ? "" : "&"}${other})`;
        self.errorAt(node, `expected i32, found ${self.describe(found)}, order values with '${text}'`);
        self.sources.suggest(n.start, n.start, n.end, text);
        return true;
    }

    // What a method without arguments of a type returns, or ERROR.
    function lentBy(self: &mut Compiler, type: u32, name: u32): u32 {
        const method = self.findMethod(type, name) ?? return ERROR;
        const declaration = self.ast.get(method.node);
        if (self.ast.count(declaration.c) != 1 || declaration.b != 0) { return ERROR; }
        const saved = self.enter(method.module, method.env.clone());
        const result = self.resolve(self.ast.functionInfo(declaration).result);
        self.leave(saved);
        return result;
    }

    // The method to call when one gets arguments it does not have.
    function argumentHint(self: &Compiler, name: u32): str {
        return match (self.text(name)) {
            "print" | "println" | "printError" => ", put several values into a template such as `${a} ${b}`",
            "sort" => ", 'sortBy' takes a comparison",
            "collect" => ", 'collectResults' and 'collectMap' make other collections",
            _ => "",
        };
    }

    // How to get to a member of the value in a `Result` or in one that can be null.
    private function closedHint(self: &mut Compiler, type: u32, word: str): String {
        const isResult = self.isDeclared(type, RESULT);
        if (!isResult && !self.isOption(type)) {
            if (self.isFuture(type)) {
                const later = self.types.stripReferences(self.types.argument(type, 0));
                return String.from(self.memberNamed(later, word).isEmpty() ? "" : `wait for its value first, as in '(await ...).${word}'`);
            }
            if (self.heldBy(type) != ERROR) { return String.new(); }
            for (const (name, symbol) of [("get", GET), ("lock", self.symbols.add("lock"))]) {
                const lent = self.types.stripReferences(self.lentBy(type, symbol));
                if (lent == ERROR) { continue; }
                const held = self.heldBy(lent);
                if (!self.memberNamed(held == ERROR ? lent : held, word).isEmpty()) { return `call '${name}()' first`; }
            }
            return String.new();
        }
        if (["unwrapOr", "unwrap_or", "orElse", "valueOr"].iterate().some((name) => word == *name)) {
            return String.from(isResult ? "write 'result.ok() ?? other'" : "write 'value ?? other'");
        }
        if (isResult && ["unwrapOrElse", "unwrap_or_else", "catch", "getOrElse"].iterate().some((name) => word == *name)) {
            return "write 'match (result) { Ok(value) => value, Err(error) => ... }'".toString();
        }
        let inner = self.types.stripReferences(self.types.argument(type, 0));
        if (self.types.kind(inner) == TypeKind.Pointer) { inner = self.types.argument(inner, 0); }
        if (self.memberNamed(inner, word).isEmpty() && self.translated(inner, word).isEmpty()) { return String.new(); }
        return String.from(isResult ? "pass the error on with '?' first, or stop with 'expect(\"...\")'"
            : "check it for null first, or use '!' to stop when it is null");
    }

    // The member that a wrong name stands for, or an empty text.
    private function familiar(self: &mut Compiler, type: u32, word: str): String {
        const known = self.translated(type, word);
        if (!known.isEmpty()) { return known; }
        let nearest = Nearest.new(word);
        for (const name of self.memberNames(type).intoIterator()) { nearest.consider(&name); }
        return nearest.name;
    }

    // The member that other languages call `word`, or an empty text.
    private function translated(self: &mut Compiler, type: u32, word: str): String {
        for (const (other, name) of &FAMILIAR) {
            if (*other != word) { continue; }
            const found = self.memberNamed(type, *name);
            if (!found.isEmpty()) { return found; }
        }
        return String.new();
    }

    private function memberNamed(self: &mut Compiler, type: u32, name: str): String {
        const names = self.memberNames(type);
        return names.iterate().some((item) => *item == name) ? String.from(name) : String.new();
    }

    // Everything that can follow a dot, also through a view of the value.
    private function memberNames(self: &mut Compiler, type: u32): Vector<String> {
        let names = self.fieldNames(type);
        for (const name of self.methodNames(type).intoIterator()) { names.push(name); }
        const element = self.elementOf(type);
        if (element != ERROR) {
            for (const exclusive of [false, true]) {
                const view = self.types.slice(element, *exclusive);
                for (const name of self.methodNames(view).intoIterator()) { names.push(name); }
            }
        }
        if (self.types.kind(type) == TypeKind.Struct && self.viewMethod(type, AS_STR) != null) {
            for (const name of self.methodNames(STR).intoIterator()) { names.push(name); }
        }
        const held = self.heldBy(type);
        if (held != ERROR) {
            for (const name of self.memberNames(held).intoIterator()) { names.push(name); }
        }
        return names;
    }

    function fieldNames(self: &mut Compiler, type: u32): Vector<String> {
        const ty = self.types.get(type);
        let names = Vector<String>.new();
        if (ty.kind == TypeKind.Slice || ty.kind == TypeKind.Array || ty.kind == TypeKind.Str) { names.push(String.from("length")); }
        if (ty.kind != TypeKind.Struct) { return names; }
        const node = self.ast.get(ty.data);
        const isForeign = self.owner(ty.data) != self.frame.module;
        for (const i of 0..self.ast.count(node.c)) {
            const field = self.ast.get(self.ast.item(node.c, i));
            if (!isForeign || (field.c & PRIVATE) == 0) { names.push(self.text(field.a).toString()); }
        }
        return names;
    }

    // Methods with a receiver that belong to a type.
    private function methodNames(self: &mut Compiler, type: u32): Vector<String> { return self.namesOf(&self.methodNodes(type)); }

    function methodNodes(self: &mut Compiler, type: u32): Vector<u32> {
        const ty = self.types.get(type);
        let lists = Vector<u32>.new();
        if (ty.kind == TypeKind.Struct || ty.kind == TypeKind.Enum) {
            const info = self.ast.typeInfo(self.ast.get(ty.data));
            lists.push(info.methods);
            self.inherited(info.interfaces, self.owner(ty.data), &mut lists);
        }
        for (const i of 0..self.extensions.length) {
            const extension = self.extensions[i];
            if (self.matchExtend(extension, type) == null) { continue; }
            lists.push(self.ast.get(extension).c);
            self.inherited(self.ast.get(extension).d, self.owner(extension), &mut lists);
        }
        return self.visibleFunctions(&lists, true);
    }

    // The functions that can be called here, with or without a receiver.
    private function visibleFunctions(self: &Compiler, lists: &Vector<u32>, receiver: bool): Vector<u32> {
        let found = Vector<u32>.new();
        let names = Map<u32, bool>.new();
        for (const list of lists) {
            for (const id of self.ast.itemsOf(*list)) {
                const method = self.ast.get(id);
                const hidden = (self.ast.functionInfo(method).flags & PRIVATE) != 0;
                if (hidden && self.owner(id) != self.frame.module) { continue; }
                const first = self.ast.count(method.c) > 0 ? self.text(self.ast.get(self.ast.item(method.c, 0)).a) : "";
                if ((first == "self") != receiver || names.has(&method.a)) { continue; }
                names.set(method.a, true);
                found.push(id);
            }
        }
        return found;
    }

    // Methods that interfaces provide.
    private function inherited(self: &mut Compiler, interfaces: u32, module: u32, lists: &mut Vector<u32>): void {
        for (const i of 0..self.ast.count(interfaces)) {
            const saved = self.enter(module, Env.new());
            const contract = self.namedEntity(self.ast.get(self.ast.item(interfaces, i)));
            self.leave(saved);
            if (contract != null) { lists.push(self.ast.get(contract!).c); }
        }
    }
}

// What std/ascii calls a question about a byte.
function byteFunction(word: str): str {
    return match (word) {
        "isAlphabetic" | "isAlpha" | "is_alphabetic" | "is_ascii_alphabetic" => "isLetter",
        "isAlphanumeric" | "isAlnum" | "is_alphanumeric" | "is_ascii_alphanumeric" => "isLetterOrDigit",
        "isWhitespace" | "is_whitespace" | "is_ascii_whitespace" => "isSpace",
        "isNumeric" | "is_numeric" | "is_digit" | "is_ascii_digit" => "isDigit",
        "isUppercase" | "is_uppercase" => "isUpper",
        "isLowercase" | "is_lowercase" => "isLower",
        _ => word,
    };
}
