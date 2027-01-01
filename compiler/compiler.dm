// Shared state of one compilation, module loading, and name collection.
import { ASYNC, Ast, CALLER, EXPORTED, Kind } from "./ast.dm";
import { HeaderReader } from "./cimport.dm";
import { Probe } from "./complete.dm";
import { Machine } from "./comptime.dm";
import { KernelText } from "./kernel.dm";
import { Inside, Opening } from "./infer.dm";
import { Graph } from "./package.dm";
import { derive, importJson } from "./derive.dm";
import { parse, parseTokens } from "./parser.dm";
import { Prepared, prepareAll } from "./reading.dm";
import { Shapes } from "./shapes.dm";
import { Severity, Sources } from "./source.dm";
import { MAIN, SELF_TYPE, Symbols } from "./symbols.dm";
import { Timings } from "./timings.dm";
import { ANY, Types, VOID } from "./types.dm";
import { Body, Operand, Projection } from "./mir.dm";
import { canonicalPath, currentDirectory, exists, readDirectory, readText } from "std/fs";
import { replace } from "std/memory";
import { IoError } from "std/os";
import { isAbsolute, relative } from "std/path";

export enum EntityKind { Function, Type, Global, Module }

export struct Entity {
    kind: EntityKind;
    // Declaration node or module index.
    id: u32;
}

export struct Module {
    path: String;
    // Position in `sources`.
    file: u32;
    // Range of the nodes that the file consists of.
    firstNode: u32;
    endNode: u32;
    items: Vector<u32>;
    scope: Map<u32, Entity>;
    exports: Map<u32, Entity>;
    // Import nodes and the modules they load.
    links: Vector<(u32, u32)>;
    // Checked completely, including functions nothing calls.
    root: bool;
    // Index in the package graph.
    package: u32;
}

export struct Bound {
    name: u32;
    type: u32;
}

// Type parameter bindings of one instance.
export struct Env implements Clone {
    items: Vector<Bound>;

    function new(): Env {
        return Env { items: Vector.new() };
    }

    function get(self: &Env, name: u32): u32 | null {
        let i = self.items.length;
        while (i > 0) {
            i -= 1;
            if (self.items[i].name == name) { return self.items[i].type; }
        }
        return null;
    }

    function isEmpty(self: &Env): bool {
        return self.items.length == 0;
    }

    function add(self: &mut Env, name: u32, type: u32): void {
        self.items.push(Bound { name: name, type: type });
    }
}

export enum InstanceKind { Function, Foreign, Closure, Global, Test }

export struct Instance {
    kind: InstanceKind;
    node: u32;
    module: u32;
    env: Env;
    // Readable name used in C output.
    name: String;
    parameters: Vector<u32>;
    result: u32;
    exported: bool;
    // Set once the body has been lowered.
    body: Body | null;
}

export struct Constant {
    type: u32;
    // Instance that stores the value, or none for an inlined operand.
    instance: u32 | null;
    inlined: Operand;
}

export struct Method implements Clone {
    node: u32;
    module: u32;
    env: Env;
}

// What the compiler learned about a piece of source text, kept for editors.
export struct Fact {
    start: u32;
    end: u32;
    // Type of the expression, or 0.
    type: u32;
    // Declaration the text refers to, or 0.
    target: u32;
}

// The start of a type that would fill the screen.
function shortened(type: String): String {
    return type.length <= 100 ? type : `${type[0..80]}…`;
}

export struct Compiler {
    ast: Ast;
    sources: Sources;
    findings: Vector<Finding>;
    symbols: Symbols;
    types: Types;
    modules: Vector<Module>;
    moduleIds: Map<String, u32>;
    // Files that were read before their modules are added.
    prepared: Map<String, Prepared>;
    standard: String;
    // Pointers of the target have 32 bits.
    narrow: bool;
    packages: Graph;
    headers: HeaderReader;
    // Declaring module of methods and declarations.
    owners: Map<u32, u32>;
    extensions: Vector<u32>;
    // Results of earlier searches for a type and a name.
    methods: Map<u64, Method | null>;
    instances: Vector<Instance>;
    instanceKeys: Map<String, u32>;
    // Where generic instances were first needed: a node, and the instance
    // that contains it.
    uses: Map<u32, (u32, u32)>;
    // A type and the interface it lacked for the last extension.
    failedBound: (u32, u32) | null;
    // Files and directories that calls of std/embed made part of the program.
    embedded: Vector<String>;
    // Extensions that are being compared with a type, which ends the search
    // when two of them ask for each other.
    matching: Vector<(u32, u32)>;
    // The instance whose body is being lowered.
    current: u32;
    foreign: Map<u32, u32>;
    constants: Map<u32, Constant>;
    // Globals with enum cases that references point to.
    cases: Map<u64, u32>;
    // Globals in initialization order.
    initializers: Vector<u32>;
    // Method tables of dynamic interface values: (type, interface type, first instance).
    tables: Vector<MethodTable>;
    // Number of instances whose bodies were lowered in order.
    lowered: usize;
    // Function that reports the Result of `main`, or zero.
    finisher: u32;
    // The module std/async when `main` or a test is async, and the function
    // that runs `main`, or zero.
    executor: u32;
    starter: u32;
    // Global instances whose values must be computed at compile time.
    comptimes: Vector<u32>;
    machine: Machine;
    // Memoized answers per type: 0 unknown, 1 yes, 2 no.
    copyable: Vector<u8>;
    shareable: Vector<u8>;
    // Types and interfaces whose implementation is being looked up.
    searching: Vector<(u32, u32)>;
    droppable: Vector<u8>;
    shapes: Shapes;
    borrowing: Vector<u8>;
    // Types whose destructors have been requested.
    dropped: Map<u32, bool>;
    frame: Frame;
    outer: Vector<Frame>;
    openings: Vector<Opening>;
    openingIds: Map<u64, u32>;
    // Variables whose types were not found, and where the one starts that is
    // declared right now.
    unsolved: Vector<Unsolved>;
    // Whether the function that is looked up is called with a byte.
    takesByte: bool;
    // What an operator such as `?` takes out of the result of a call.
    inside: Inside;
    // Whether closures can give away what they own because their parameter is unknown.
    isLenient: bool;
    // Functions that build variants, by the expressions that name them.
    builders: Map<u32, u32>;
    // Uses of iterators that move them although they could be copied.
    advanced: Map<u32, bool>;
    // The name of the function whose argument is lowered next.
    callee: u32;
    // Structs that stand for type parameters by their names, see `checkGenerics`.
    standIns: Map<u32, u32>;
    // The unfinished word in an editor, see `complete.dm`.
    probe: Probe;
    declaring: u32;
    // How many of them are known in any case, and whether these are all.
    certain: usize;
    // How often a holder such as `Box` lent its value for a field or an item.
    loans: u32;
    isSettled: bool;
    // The current function has variables that start with plain numbers, and
    // whether later uses decide their types.
    hasNumbers: bool;
    opensNumbers: bool;
    // Whether a call got two types of numbers where one is usual.
    hasDoubts: bool;
    // Whether such calls are final.
    keepsNumbers: bool;
    // Unsaved files by path.
    overlays: Map<String, String>;
    // A program that imports the root file and has extensions for it, or
    // nothing. Its files are checked too.
    companion: String;
    // Whether to collect facts.
    observing: bool;
    timings: Timings;
    // Line numbers of the root file start over after this many lines.
    period: u32;
    // Modules of the standard library by the names that they export.
    exported: Map<String, Vector<String>>;
    facts: Vector<Fact>;
    // Text for graphics cards by instance.
    kernels: Map<u32, KernelText>;

    function new(standard: String): Compiler {
        return Compiler {
            ast: Ast.new(),
            sources: Sources.new(),
            findings: Vector.new(),
            symbols: Symbols.new(),
            types: Types.new(),
            modules: Vector.new(),
            moduleIds: Map.new(),
            prepared: Map.new(),
            standard: normalize(&standard),
            narrow: false,
            packages: Graph.new(),
            headers: HeaderReader.new(),
            owners: Map.new(),
            extensions: Vector.new(),
            methods: Map.new(),
            instances: Vector.new(),
            instanceKeys: Map.new(),
            uses: Map.new(),
            failedBound: null,
            embedded: Vector.new(),
            matching: Vector.new(),
            current: 0xFFFFFFFF,
            foreign: Map.new(),
            constants: Map.new(),
            cases: Map.new(),
            initializers: Vector.new(),
            tables: Vector.new(),
            lowered: 0,
            finisher: 0,
            executor: 0,
            starter: 0,
            comptimes: Vector.new(),
            machine: Machine.new(),
            copyable: Vector.new(),
            shareable: Vector.new(),
            searching: Vector.new(),
            droppable: Vector.new(),
            shapes: Shapes.new(),
            borrowing: Vector.new(),
            dropped: Map.new(),
            frame: Frame.new(0, Env.new(), 0),
            outer: Vector.new(),
            openings: Vector.new(),
            openingIds: Map.new(),
            unsolved: Vector.new(),
            takesByte: false,
            inside: Inside { node: 0, type: ANY, other: 0, isWhole: false },
            isLenient: false,
            builders: Map.new(),
            advanced: Map.new(),
            callee: 0,
            standIns: Map.new(),
            probe: Probe.new(),
            declaring: 0,
            certain: 0,
            loans: 0,
            isSettled: false,
            hasNumbers: false,
            opensNumbers: false,
            hasDoubts: false,
            keepsNumbers: false,
            overlays: Map.new(),
            companion: String.new(),
            observing: false,
            timings: Timings.new(false),
            period: 0,
            exported: Map.new(),
            facts: Vector.new(),
            kernels: Map.new(),
        };
    }

    // Record what a node means. `name` narrows the text to the end of the node.
    function observe(self: &mut Compiler, node: u32, name: u32, type: u32, target: u32): void {
        if (!self.observing || self.frame.trial) { return; }
        const at = self.ast.get(node);
        const start = name == 0 ? at.start : at.end - self.text(name).length.min((at.end - at.start) as usize) as u32;
        self.facts.push(Fact { start: start, end: at.end, type: type, target: target });
    }

    // Record what the name at the start of a node means.
    function observeName(self: &mut Compiler, node: u32, name: u32, type: u32, target: u32): void {
        if (!self.observing || self.frame.trial) { return; }
        const start = self.ast.get(node).start;
        self.facts.push(Fact { start: start, end: start + self.text(name).length as u32, type: type, target: target });
    }

    // Record a variant that an expression or a pattern names, maybe after the
    // name of its enum.
    function observeVariant(self: &mut Compiler, node: u32, type: u32, variant: u32): void {
        if (!self.observing || self.frame.trial) { return; }
        const target = self.ast.item(self.ast.get(self.types.get(type).data).c, variant);
        const name = self.text(self.ast.get(target).a);
        const text = self.sourceText(node);
        const end = text.indexOf("(") ?? text.length;
        const dot = text[..end].lastIndexOf(".");
        const rest = text[dot.map((at) => at + 1) ?? 0..end];
        const inside = rest.indexOf(name) ?? return;
        const start = self.ast.get(node).start + (dot.map((at) => at + 1) ?? 0) as u32 + inside as u32;
        self.facts.push(Fact { start: start, end: start + name.length as u32, type: 0, target: target });
    }

    function sourceText(self: &Compiler, node: u32): str {
        const n = self.ast.get(node);
        return self.sources.textOf(n.start, n.end);
    }

    function errorAt(self: &mut Compiler, node: u32, message: str): void {
        const at = self.ast.get(node);
        self.sources.error(at.start, at.end, String.from(message));
    }

    // A generic function of a library that does not work with some types is a
    // mistake of the program that calls it. Report the errors since an index
    // there, unless some of them are in the program itself.
    function blameCaller(self: &mut Compiler, instance: u32, first: usize): bool {
        if (self.isInProgram(self.ast.get(self.instances[instance].node).start)) { return false; }
        for (const i of first..self.sources.diagnostics.length) {
            if (self.isInProgram(self.sources.diagnostics[i].start)) { return false; }
        }
        let id = instance;
        for (const _ of 0..20) {
            const (node, origin) = *(self.uses.get(id) ?? return false);
            const at = self.ast.get(node);
            if (!self.isInProgram(at.start)) { id = origin; continue; }
            const item = &self.instances[id];
            const name = self.text(self.ast.get(item.node).a);
            const problem = &self.sources.diagnostics[first];
            const (start, end) = (problem.start, problem.end);
            const hint = name == "from" && item.name.startsWith("Vector") ? ", 'of' moves the values instead" : "";
            // Moving the values needs no declaration.
            const shown = hint.isEmpty() ? null : problem.message.indexOf(", declare");
            const reason = problem.message[..shown ?? problem.message.length];
            const message = `'${name}' does not work with ${self.typesOf(id)}: ${reason}${hint}`;
            while (self.sources.diagnostics.length > first) {
                const last = self.sources.diagnostics.pop()!;
                if (last.severity == Severity.Error) { self.sources.errors -= 1; }
            }
            self.sources.error(at.start, at.end, message);
            self.sources.report(Severity.Note, start, end, String.from("this part of the library needs it"));
            return true;
        }
        return false;
    }

    private function isInProgram(self: &Compiler, position: u32): bool {
        const file = self.sources.fileOf(position);
        return self.modules.iterate().some((module) => module.root && module.file as usize == file);
    }

    // The type arguments of an instance, such as "T = i32".
    private function typesOf(self: &Compiler, instance: u32): String {
        const item = &self.instances[instance];
        let types = Vector<String>.new();
        for (const entry of &item.env.items) {
            if (entry.name != SELF_TYPE) { types.push(`${self.text(entry.name)} = ${shortened(self.describe(entry.type))}`); }
        }
        return types.isEmpty() ? item.name.clone() : types.join(", ");
    }

    // Tell how a program got to an error inside of a generic function.
    function explainUse(self: &mut Compiler, instance: u32): void {
        let id = instance;
        let last: u32 = 0;
        for (const _ of 0..5) {
            const use = self.uses.get(id).map((use) => *use);
            if (use == null) { return; }
            const (node, origin) = use!;
            // A function that calls itself is mentioned once.
            if (node == last) { id = origin; continue; }
            last = node;
            const item = &self.instances[id];
            const message = `'${self.text(self.ast.get(item.node).a)}' is used here with ${self.typesOf(id)}`;
            const at = self.ast.get(node);
            self.sources.report(Severity.Note, at.start, at.end, message);
            id = origin;
        }
    }

    // Whether failures in a function are reported where it was called.
    function isTracked(self: &Compiler, instance: u32): bool {
        const item = &self.instances[instance];
        if (item.kind != InstanceKind.Function || item.exported) { return false; }
        const node = self.ast.get(item.node);
        if (node.kind != Kind.Function) { return false; }
        return (self.ast.functionInfo(node).flags & (CALLER | ASYNC)) == CALLER;
    }

    // Report a name that the standard library has but the file does not import.
    function missingImport(self: &mut Compiler, node: u32, name: str, what: str): bool {
        const module = self.standardModule(name, self.takesByte);
        if (module == null) { return false; }
        self.errorAt(node, `unknown ${what} '${name}', import it from "${module!}"`);
        const at = self.ast.get(node).start;
        const (place, text) = self.importEdit(at, &module!, name);
        self.sources.suggest(at, place, place, text);
        return true;
    }

    // The modules of the standard library by the names that they export.
    function standardNames(self: &mut Compiler): &Map<String, Vector<String>> {
        if (!self.exported.isEmpty()) { return &self.exported; }
        let files = readDirectory(&self.standard).ok() ?? Vector.new();
        // Systems list files in different orders.
        files.sort();
        for (const file of &files) {
            const module = file.stripSuffix(".dm") ?? continue;
            if (module == "prelude") { continue; }
            const text = readText(`${self.standard}/${file}`).ok() ?? String.new();
            const add = (name: str): void => {
                self.exported.getOrSet(name.toString(), Vector.new()).push(`std/${module}`);
            };
            for (const line of text.lines()) {
                if (line.startsWith("export { ")) {
                    for (const word of line[9..].split(" ").takeWhile((word) => *word != "}")) { add(word.stripSuffix(",") ?? word); }
                }
                const name = exportedName(line);
                if (name != null) { add(name!); }
            }
        }
        return &self.exported;
    }

    // The module of the standard library that exports a name. Some names exist
    // for threads and for async code, or for bytes and for characters.
    function standardModule(self: &mut Compiler, name: str, isByte: bool = false): String | null {
        const waits = self.frame.context != 0;
        const isUnlikely = (module: str): bool => match (module) {
            "std/async" => !waits,
            "std/thread" | "std/time" => waits,
            "std/unicode" => isByte,
            "std/ascii" => !isByte,
            _ => false,
        };
        const modules = self.standardNames().get(name) ?? return null;
        const best = modules.iterate().find((module) => !isUnlikely(module));
        return (best ?? &modules[0]).clone();
    }

    // The text that imports a name into the file around a position, and where it
    // belongs.
    function importEdit(self: &Compiler, position: u32, module: str, name: str): (u32, String) {
        const file = &self.sources.files[self.sources.fileOf(position)];
        const end = file.text.indexOf(`from "${module}"`) ?? 0;
        const before = file.text[..end].trimEnd();
        const open = before.lastIndexOf("{") ?? 0;
        if (before.endsWith("}") && before[..open].trimEnd().endsWith("import")) {
            const inside = before[..before.length - 1].trimEnd();
            const text = inside.endsWith(",") ? ` ${name},` : inside.length == open + 1 ? ` ${name}` : `, ${name}`;
            return (file.base + inside.length as u32, text);
        }
        return (self.importPlace(position), `import { ${name} } from "${module}";\n`);
    }

    // Where a new import belongs in the file around a position.
    private function importPlace(self: &Compiler, position: u32): u32 {
        const file = &self.sources.files[self.sources.fileOf(position)];
        let at = file.base;
        for (const line of file.text.lines()) {
            if (line.startsWith("import ")) { return at; }
            if (!line.startsWith("//") && !line.trim().isEmpty()) { break; }
            at += line.length as u32 + 1;
        }
        return at.min(file.base + file.text.length as u32);
    }

    // Offer to declare a local with `let`.
    function suggestLet(self: &mut Compiler, error: u32, declaration: u32): void {
        if (declaration == 0) { return; }
        const start = self.ast.get(declaration).start;
        const file = &self.sources.files[self.sources.fileOf(start)];
        const before = file.text[..(start - file.base) as usize].trimEnd();
        if (!before.endsWith("const")) { return; }
        const at = file.base + before.length as u32 - 5;
        self.sources.suggest(self.ast.get(error).start, at, at + 5, String.from("let"));
    }

    function text(self: &Compiler, symbol: u32): str {
        return self.symbols.text(symbol);
    }

    // Load the prelude, a root file, and everything they import.
    function load(self: &mut Compiler, path: str): bool {
        const prelude = `${self.standard}/prelude.dm`;
        if (!self.addModule(prelude.clone(), 0, false, 0)) { return false; }
        const own = self.standardPath(path) ?? String.from(path);
        if (own == prelude) {
            self.modules[0].root = true;
        } else if (!self.addModule(own, 0, true, 0)) {
            return false;
        }
        if (!self.companion.isEmpty() && !self.addModule(self.companion.clone(), 0, true, 0)) { return false; }
        let first: usize = 0;
        while (first < self.modules.length) {
            const end = self.modules.length;
            self.prepareImports(first, end);
            for (const index of first..end) { self.loadImports(index); }
            first = end;
        }
        self.timings.mark("read and parse");
        if (self.sources.errors > 0) { return false; }
        self.collect();
        return self.sources.errors == 0;
    }

    // The path by which imports find a file of the standard library, because a
    // file under two names would define its types twice.
    private function standardPath(self: &Compiler, path: str): String | null {
        if (self.overlays.has(path)) { return null; }
        const full = canonicalPath(path).ok()?;
        const inside = full.stripPrefix(&`${canonicalPath(&self.standard).ok()?}/`)?;
        return Some(`${self.standard}/${inside}`);
    }

    private function addModule(self: &mut Compiler, path: String, position: u32, root: bool, package: u32): bool {
        const unsaved = self.overlays.get(&path);
        let prepared = self.prepared.remove(&path);
        const text: Result<String, IoError> = unsaved != null ? Ok(unsaved!.clone())
            : prepared != null ? replace(&mut prepared!.text, Ok(String.new())) : readText(path);
        const problem = match (&text) {
            Ok(_) => String.new(),
            Err(error) => `cannot read '${path}': ${error}`,
        };
        if (problem.length > 0) {
            if (position == 0) {
                const file = self.sources.add(path.clone(), path.clone(), String.new());
                const at = self.sources.files[file].base;
                self.sources.error(at, at + 1, problem);
            } else {
                self.sources.error(position, position + 1, problem);
            }
            return false;
        }
        const label = self.labelOf(&path, package);
        const file = self.sources.files.length as u32;
        const firstNode = self.ast.nodes.length as u32;
        let items = Vector<u32>.new();
        if (prepared != null && !prepared!.tokens.isEmpty()) {
            let ready = prepared!;
            self.sources.addWithLines(path.clone(), label, text.expect("read"), replace(&mut ready.lines, Vector.new()));
            const tokens = ready.adopt(&mut self.symbols, self.sources.files[file].base);
            items = parseTokens(&mut self.ast, &mut self.sources, &mut self.symbols, tokens);
        } else {
            self.sources.add(path.clone(), label, text.expect("read"));
            if (root && position == 0) { self.sources.files[file].period = self.period; }
            items = parse(&mut self.ast, &mut self.sources, &mut self.symbols, file as usize);
        }
        for (const item of &items) {
            importJson(&mut self.ast, &mut self.symbols, *item);
            derive(&mut self.ast, &mut self.sources, &mut self.symbols, &path, *item);
        }
        self.moduleIds.set(path.clone(), self.modules.length as u32);
        self.modules.push(Module {
            path: path,
            file: file,
            firstNode: firstNode,
            endNode: self.ast.nodes.length as u32,
            items: items,
            scope: Map.new(),
            exports: Map.new(),
            links: Vector.new(),
            root: root,
            package: package,
        });
        return true;
    }

    // How messages name a file. Programs contain these names, so they say
    // nothing about the directories of whoever builds them.
    private function labelOf(self: &Compiler, path: str, package: u32): String {
        const library = path.stripPrefix(self.standard.asStr());
        if (library != null) { return `std${library!}`; }
        if (!isAbsolute(path) || package as usize >= self.packages.packages.length) { return path.toString(); }
        const from = &self.packages.packages[package];
        const inside = path.stripPrefix(from.root.asStr());
        if (inside == null) { return path.toString(); }
        const isDownloaded = match (&from.source) { Local => false, _ => true };
        if (isDownloaded) { return `pkg/${from.name}${inside!}`; }
        const here = currentDirectory();
        return here.isOk() ? relative(&here!, path) : path.toString();
    }

    // Read the files that a range of modules imports for the first time.
    private function prepareImports(self: &mut Compiler, first: usize, end: usize): void {
        let paths = Vector<String>.new();
        let seen = Map<String, bool>.new();
        for (const index of first..end) {
            for (const item of &self.modules[index].items) {
                const node = self.ast.get(*item);
                if (node.kind != Kind.Import || node.d == 2) { continue; }
                const target = self.targetOf(index, self.text(node.a));
                if (target == null || self.moduleIds.has(&target!.0) || self.overlays.has(&target!.0)) { continue; }
                if (seen.set(target!.0.clone(), true) == null) { paths.push(target!.0.clone()); }
            }
        }
        let at: usize = 0;
        for (const file of prepareAll(&paths).intoIterator()) {
            self.prepared.set(paths[at].clone(), file);
            at += 1;
        }
    }

    // File and package of an import.
    private function targetOf(self: &Compiler, index: usize, specifier: str): (String, u32) | null {
        return specifier.startsWith("pkg/") ? self.locatePackage(index, specifier) : Some(self.resolveImport(index, specifier));
    }

    private function loadImports(self: &mut Compiler, index: usize): void {
        for (const i of 0..self.modules[index].items.length) {
            const item = self.modules[index].items[i];
            const node = self.ast.get(item);
            if (node.kind != Kind.Import) { continue; }
            if (node.d == 2) {
                const module = self.loadHeaders(index, node.start, node.end);
                if (module == null) { return; }
                self.modules[index].links.push((item, module!));
                continue;
            }
            const specifier = self.text(node.a).toString();
            const isPackage = specifier.startsWith("pkg/");
            const target = self.targetOf(index, &specifier);
            if (target == null) {
                self.sources.error(node.start, node.end, `no dependency provides '${specifier}', see [dependencies] in doom.toml`);
                continue;
            }
            let found = self.moduleIds.get(&target!.0).map((id) => *id);
            if (found == null && !isPackage && !specifier.startsWith(".") && !specifier.startsWith("std/") && !self.overlays.has(&target!.0) && !exists(&target!.0)) {
                // Other package managers import dependencies by their names alone.
                const path = `pkg/${specifier}`;
                const isKnown = self.locatePackage(index, &path) != null;
                const advice = isKnown ? `the package is '${path}'` : `write './${specifier}' for a file, or 'pkg/${specifier}' for a package`;
                self.sources.error(node.start, node.end, `nothing is called '${specifier}', ${advice}`);
                continue;
            }
            if (found == null && specifier.startsWith("std/") && !self.overlays.has(&target!.0) && !exists(&target!.0)) {
                self.unknownModule(node, specifier);
                continue;
            }
            if (found == null) {
                // Files belong to the root when they are reached by relative paths from it.
                const root = self.modules[index].root && !specifier.startsWith("std/") && !isPackage;
                if (!self.addModule(target!.0.clone(), node.start, root, target!.1)) { continue; }
                found = self.modules.length as u32 - 1;
            }
            self.modules[index].links.push((item, found!));
        }
        if (self.modules[index].root && self.executor == 0) { self.loadExecutor(index); }
    }

    // An async `main` and tests that await run with `run` of std/async, which
    // the file need not import.
    private function loadExecutor(self: &mut Compiler, index: usize): void {
        const isAsync = self.modules[index].items.iterate().some((item) => {
            const node = self.ast.get(*item);
            if (node.kind == Kind.Test) { return node.c != 0; }
            return index == 1 && node.kind == Kind.Function && node.a == MAIN && (self.ast.functionInfo(node).flags & ASYNC) != 0;
        });
        if (!isAsync) { return; }
        const (path, package) = self.targetOf(index, "std/async") ?? return;
        if (!self.moduleIds.has(&path) && !self.addModule(path.clone(), 0, false, package)) { return; }
        self.executor = self.moduleIds.get(&path) ?? 0;
    }

    // The module with the contents of all C headers that a module imports.
    private function loadHeaders(self: &mut Compiler, index: usize, start: u32, end: u32): u32 | null {
        const importer = self.modules[index].path.clone();
        const path = `${importer}.h`;
        const known = self.moduleIds.get(&path);
        if (known != null) { return *known!; }
        let names = Vector<String>.new();
        for (const item of &self.modules[index].items) {
            const node = self.ast.get(*item);
            if (node.kind == Kind.Import && node.d == 2) { names.push(self.text(node.a).toString()); }
        }
        const directory = String.from(importer[..importer.lastIndexOf("/") ?? 0]);
        const text = match (self.headers.read(&names, &directory)) {
            Ok(text) => text,
            Err(message) => {
                self.sources.error(start, end, message);
                return null;
            },
        };
        self.overlays.set(path.clone(), text);
        const package = self.modules[index].package;
        return self.addModule(path, start, false, package) ? Some(self.modules.length as u32 - 1) : null;
    }

    // File and package of an import such as "pkg/shapes/circle".
    private function locatePackage(self: &Compiler, index: usize, specifier: str): (String, u32) | null {
        const name = specifier[4..];
        return self.packages.locate(self.modules[index].package, name.stripSuffix(".dm") ?? name);
    }

    private function resolveImport(self: &Compiler, index: usize, specifier: str): (String, u32) {
        const suffix = specifier.endsWith(".dm") ? "" : ".dm";
        const library = specifier.stripPrefix("std/");
        if (library != null) { return (normalize(`${self.standard}/${library!}${suffix}`), 0); }
        const importer = self.modules[index].path.asStr();
        const slash = importer.lastIndexOf("/");
        const parent = slash == null ? "" : importer[..slash! + 1];
        return (normalize(`${parent}${specifier}${suffix}`), self.modules[index].package);
    }

    function collect(self: &mut Compiler): void {
        for (const module of 0..self.modules.length) {
            for (const i of 0..self.modules[module].items.length) {
                self.declare(module, self.modules[module].items[i]);
            }
        }
        // Exports can pass through several modules.
        let changed = true;
        while (changed) {
            changed = false;
            for (const module of 0..self.modules.length) {
                if (self.reexport(module)) { changed = true; }
            }
        }
        for (const module of 0..self.modules.length) { self.bindImports(module); }
    }

    private function declare(self: &mut Compiler, module: usize, item: u32): void {
        const node = self.ast.get(item);
        self.owners.set(item, module as u32);
        let kind = EntityKind.Type;
        let flags = node.d;
        match (node.kind) {
            Function => {
                kind = EntityKind.Function;
                flags = self.ast.functionInfo(node).flags;
            },
            Struct | Enum => {
                const info = self.ast.typeInfo(node);
                flags = info.flags;
                self.own(info.methods, module);
            },
            Interface => { self.own(node.c, module); },
            Global => { kind = EntityKind.Global; },
            Alias => {},
            Extend => {
                self.own(node.c, module);
                self.extensions.push(item);
                return;
            },
            _ => { return; },
        }
        const entity = Entity { kind: kind, id: item };
        if (self.modules[module].scope.set(node.a, entity) != null) {
            self.errorAt(item, `'${self.text(node.a)}' is declared more than once`);
        }
        if ((flags & EXPORTED) != 0) { self.modules[module].exports.set(node.a, entity); }
    }

    private function own(self: &mut Compiler, methods: u32, module: usize): void {
        for (const i of 0..self.ast.count(methods)) { self.owners.set(self.ast.item(methods, i), module as u32); }
    }

    private function reexport(self: &mut Compiler, module: usize): bool {
        let changed = false;
        for (const i of 0..self.modules[module].links.length) {
            const (item, target) = self.modules[module].links[i];
            const node = self.ast.get(item);
            if (node.d == 0) { continue; }
            for (const n of 0..self.ast.count(node.b) / 3) {
                const name = self.ast.item(node.b, n * 3);
                const alias = self.ast.item(node.b, n * 3 + 1);
                const found = self.modules[target as usize].exports.get(name);
                if (found == null) { continue; }
                const entity = *found!;
                if (self.modules[module].exports.has(alias)) { continue; }
                self.modules[module].exports.set(alias, entity);
                changed = true;
            }
        }
        return changed;
    }

    private function bindImports(self: &mut Compiler, module: usize): void {
        for (const i of 0..self.modules[module].links.length) {
            const (item, target) = self.modules[module].links[i];
            const node = self.ast.get(item);
            if (node.c != 0) {
                self.modules[module].scope.set(node.c, Entity { kind: EntityKind.Module, id: target });
            }
            for (const n of 0..self.ast.count(node.b) / 3) {
                const name = self.ast.item(node.b, n * 3);
                const alias = self.ast.item(node.b, n * 3 + 1);
                const position = self.ast.item(node.b, n * 3 + 2);
                const found = self.modules[target as usize].exports.get(name);
                if (found == null) {
                    self.notExported(position, node.a, target, name);
                    continue;
                }
                const entity = *found!;
                if (node.d == 1) { continue; }
                if (self.modules[module].scope.set(alias, entity) != null) {
                    const message = `'${self.text(alias)}' is declared more than once`;
                    self.sources.error(position, position + self.text(alias).length as u32, message);
                }
            }
        }
    }

    // Find a name in a module or the prelude.
    function lookupIn(self: &Compiler, module: u32, name: u32): Entity | null {
        const found = self.modules[module as usize].scope.get(name);
        if (found != null) { return *found!; }
        const shared = self.modules[0].exports.get(name);
        if (shared != null) { return *shared!; }
        return null;
    }

    function lookup(self: &Compiler, name: u32): Entity | null {
        return self.lookupIn(self.frame.module, name);
    }

    function exported(self: &Compiler, module: u32, name: u32): Entity | null {
        const found = self.modules[module as usize].exports.get(name);
        if (found == null) { return null; }
        return *found!;
    }

    // A type every program can rely on, such as Option.
    function preludeType(self: &Compiler, name: u32): u32 {
        return self.exported(0, name).expect("the prelude lacks a required type").id;
    }

    function owner(self: &Compiler, node: u32): u32 {
        return *self.owners.get(node).expect("declaration has no module");
    }
}

// The name that a line of a library file exports, if any.
function exportedName(line: str): str | null {
    const rest = line.stripPrefix("export ");
    if (rest == null) { return null; }
    let previous = "";
    for (const word of rest!.split(" ")) {
        if (["function", "struct", "enum", "interface", "type", "const", "let", "union"].contains(&previous)) {
            let end: usize = 0;
            for (const byte of word.bytes()) {
                const isPart = *byte >= 'a' && *byte <= 'z' || *byte >= 'A' && *byte <= 'Z' || *byte >= '0' && *byte <= '9' || *byte == '_';
                if (!isPart) { break; }
                end += 1;
            }
            return end == 0 ? null : Some(word[..end]);
        }
        previous = word;
    }
    return null;
}

// Marks the slot of a method that dynamic calls cannot reach.
export const NO_METHOD: u32 = 4294967295;

export struct MethodTable {
    type: u32;
    contract: u32;
    methods: Vector<u32>;
}

// Remove `.` and resolvable `..` segments.
// "1 argument" or "2 arguments".
export function plural(count: u32, noun: str): String {
    return `${count} ${noun}${count == 1 ? "" : "s"}`;
}

export function normalize(path: str): String {
    let parts = Vector<str>.new();
    for (const part of path.split("/")) {
        if (part == "." || part == "" && parts.length > 0) { continue; }
        if (part == ".." && parts.length > 0) {
            const last = parts[parts.length - 1];
            if (last != ".." && last != "") {
                parts.pop();
                continue;
            }
        }
        parts.push(part);
    }
    return parts.join("/");
}

// A warning that is reported when the whole program was checked.
export struct Finding {
    start: u32;
    end: u32;
    message: String;
}

export struct Binding {
    name: u32;
    place: u32;
    type: u32;
    // Whether a check already proved that an optional value is not null.
    narrowed: bool;
    // The pattern or parameter that introduced the name.
    node: u32;
}

// The names that `value is pattern` gives where it holds.
export struct Matched {
    node: u32;
    names: Vector<Binding>;
}

export enum CleanupKind { Drop, Defer, End }

export struct Cleanup {
    kind: CleanupKind;
    // Local or deferred statement.
    id: u32;
    // Number of names a deferred statement can see.
    bindings: usize;
}

export struct Loop {
    label: u32;
    exit: u32;
    next: u32;
    cleanups: usize;
}

export struct Capture {
    // Binding in the enclosing frame.
    place: u32;
    type: u32;
    name: u32;
    // Whether the closure changes the variable.
    changed: bool;
}

// A variable whose type no use decides.
export struct Unsolved {
    variable: u32;
    // Where the message about it is.
    start: u32;
    // Another mistake is the reason.
    isExcused: bool;
}

// Lowering state of the function being compiled.
export struct Frame {
    module: u32;
    env: Env;
    body: Body;
    bindings: Vector<Binding>;
    // Names of the `is` patterns so far.
    matches: Vector<Matched>;
    cleanups: Vector<Cleanup>;
    loops: Vector<Loop>;
    // Label of the loop that starts next.
    label: u32;
    captures: Vector<Capture>;
    // Whether the current position can execute.
    live: bool;
    unsafeDepth: u32;
    isClosure: bool;
    // The closure runs once, so it can give away what it captured, and whether
    // it does.
    isOnce: bool;
    // The closure would be allowed to give away what it owned.
    couldOwn: bool;
    takes: bool;
    // Place of the context that async functions pass to the futures they await.
    context: u32;
    // The result type is still being inferred from a closure body.
    inferResult: bool;
    // An optional type that a closure returns after its first result was null.
    laterResult: u32;
    deferDepth: u32;
    // Whether the expression is a part of a global, so that what it borrows
    // is stored for good.
    lasting: bool;
    // The same for the variant that a call might build.
    building: bool;
    // Whether the value of a variable without a type is being lowered, whose
    // type later code may decide.
    waiting: bool;
    // Whether the type that a value should have is a mistake.
    isUnknown: bool;
    // Nothing more can be learned about the current variable.
    decided: bool;
    // The code is only lowered to learn types, see `infer.dm`.
    trial: bool;
    // The outermost block of a function, and the type of its result.
    ending: u32;
    wanted: u32;
    learned: Map<u64, u32>;
    // Temporary variables with the value of a holder that cannot change, such
    // as `Rc`, and the type of the holder.
    readers: Map<u32, u32>;
    // Patterns of loops that borrow from a value of their own, and the value.
    lenders: Map<u32, u32>;
    // Whether checks proved that fields are not null.
    hasPaths: bool;

    function new(module: u32, env: Env, result: u32): Frame {
        return Frame {
            module: module,
            env: env,
            body: Body.new(result),
            bindings: Vector.new(),
            matches: Vector.new(),
            cleanups: Vector.new(),
            loops: Vector.new(),
            label: 0,
            captures: Vector.new(),
            live: true,
            unsafeDepth: 0,
            isClosure: false,
            isOnce: false,
            couldOwn: false,
            takes: false,
            context: 0,
            inferResult: false,
            laterResult: ANY,
            deferDepth: 0,
            lasting: false,
            building: false,
            waiting: false,
            isUnknown: false,
            readers: Map.new(),
            lenders: Map.new(),
            hasPaths: false,
            decided: false,
            trial: false,
            ending: 0,
            wanted: VOID,
            learned: Map.new(),
        };
    }

    // Reach a place of the enclosing frame through the closure environment.
    function capture(self: &mut Frame, place: u32, type: u32, name: u32): u32 {
        let index = self.captures.length;
        for (const i of 0..self.captures.length) {
            if (self.captures[i].place == place) { index = i; }
        }
        if (index == self.captures.length) {
            self.captures.push(Capture { place: place, type: type, name: name, changed: false });
        }
        return self.body.project(0, Projection.Capture, index as u32, 0, type);
    }
}
