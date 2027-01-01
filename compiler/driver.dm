// Compile a program from its root file to C.
import { EXTERN_C, INTRINSIC, Kind, Node, UNION } from "./ast.dm";
import { assemble, ObjectFile } from "./assemble.dm";
import { emitC } from "./cgen.dm";
import { requestConstants, writeKernels } from "./kernel.dm";
import { Compiler, Env, Frame, Instance, InstanceKind, Method, plural } from "./compiler.dm";
import * as interpreter from "./comptime.dm";
import * as async_ from "./async.dm";
import * as contents from "./contents.dm";
import { emitHeader } from "./header.dm";
import { Platform } from "./machine.dm";
import { checkOwnership } from "./ownership.dm";
import * as typing from "./typing.dm";
import * as lower from "./lower.dm";
import * as expr from "./expr.dm";
import * as call from "./call.dm";
import * as embed from "./embed.dm";
import * as pattern from "./pattern.dm";
import { DOUBTFUL, Severity } from "./source.dm";
import * as statement from "./statement.dm";
import * as suggest from "./suggest.dm";
import { DISPLAY, FINISH_MAIN, MAIN, RESULT, SELF_TYPE, UNDERSCORE } from "./symbols.dm";
import { ERROR, I32, TypeKind, VOID } from "./types.dm";

// What the finished program starts with.
export enum Entry { Main, Tests, Library }

extend Compiler {
    // Lower everything the root modules need and return `main`.
    private function lowerProgram(self: &mut Compiler, entry: Entry): u32 | null {
        let main: u32 | null = null;
        for (const module of 0..self.modules.length) {
            if (!self.modules[module].root) { continue; }
            for (const i of 0..self.modules[module].items.length) {
                const item = self.modules[module].items[i];
                const instance = self.rootItem(item, module as u32, entry);
                if (instance != null && self.ast.get(item).a == MAIN && module == 1) { main = instance; }
            }
        }
        self.lowerInstances();
        if (entry != Entry.Main) { return null; }
        if (main != null) {
            const instance = &self.instances[main! as usize];
            const (node, given, count) = (instance.node, instance.result, instance.parameters.length);
            const result = self.isFuture(given) && self.executor != 0 ? self.types.argument(given, 0) : given;
            const reports = self.isDeclared(result, RESULT);
            if (result != ERROR && (count != 0 || result != I32 && result != VOID && !reports)) {
                const hint = self.isFuture(result) ? ", start a Future with 'run' of std/async"
                    : count != 0 ? ", read the arguments with 'args()' of std/process" : "";
                self.errorAt(node, `'main' takes no parameters and returns i32, a Result, or nothing${hint}`);
            }
            if (result != given) { self.starter = self.startMain(result); }
            if (reports) { self.finisher = self.finishMain(node, result); }
        } else if (self.sources.errors == 0) {
            const base = self.sources.files[1].base;
            self.sources.error(base, base + 1, String.from("this program has no 'main' function"));
        }
        return main;
    }

    // Lower only the code around a position, where an editor put the probe. The
    // rest of a program could only tell about generic functions.
    function analyzeAround(self: &mut Compiler, position: u32): void {
        self.checkMethods();
        self.checkInterfaces();
        for (const module of 0..self.modules.length) {
            if (!self.modules[module].root) { continue; }
            for (const item of self.modules[module].items.clone()) {
                if (self.covers(item, position)) { const _ = self.rootItem(item, module as u32, Entry.Tests); }
            }
        }
        for (const id of 0..self.instances.length) {
            const (node, kind) = (self.instances[id].node, self.instances[id].kind);
            const isCode = kind == InstanceKind.Function || kind == InstanceKind.Test;
            if (isCode && self.covers(node, position) && self.instances[id].body == null) { self.lowerInstance(id as u32); }
        }
        if (self.probe.spot == Unknown) { const _ = self.lowerProgram(Entry.Tests); }
    }

    private function covers(self: &Compiler, node: u32, position: u32): bool {
        const at = self.ast.get(node);
        // A function ends with its signature for messages.
        const body = at.kind == Kind.Function ? self.ast.functionInfo(at).body : 0;
        return at.start <= position && position <= (body == 0 ? at : self.ast.get(body)).end;
    }

    // Lower functions until no new ones are needed.
    private function lowerInstances(self: &mut Compiler): void {
        while (self.lowered < self.instances.length) {
            const kind = self.instances[self.lowered].kind;
            const lowered = self.instances[self.lowered].body != null;
            if (!lowered && (kind == InstanceKind.Function || kind == InstanceKind.Test)) {
                self.lowerInstance(self.lowered as u32);
            }
            self.lowered += 1;
        }
    }

    // `run` of std/async for a type of result.
    function runMethod(self: &mut Compiler, result: u32): Method | null {
        const run = self.modules[self.executor].items.iterate().find((item) => {
            const node = self.ast.get(**item);
            return node.kind == Kind.Function && self.text(node.a) == "run";
        }) ?? return null;
        const env = self.bindParams(self.ast.get(*run).b, &[result]);
        return Method { node: *run, module: self.executor, env: env };
    }

    // The function that runs an async `main`.
    private function startMain(self: &mut Compiler, result: u32): u32 {
        const run = self.runMethod(result) ?? return 0;
        const instance = self.instance(run.node, run.module, run.env);
        self.lowerInstances();
        return instance;
    }

    // The function that turns the Result of `main` into an exit code.
    private function finishMain(self: &mut Compiler, node: u32, result: u32): u32 {
        const error = self.types.argument(result, 1);
        if (!self.implementsInterface(error, self.preludeType(DISPLAY), [])) {
            self.errorAt(node, `the error of 'main' must implement Display, found ${self.describe(error)}`);
            return 0;
        }
        const id = self.preludeType(FINISH_MAIN);
        const params = self.ast.get(id).b;
        const env = self.bindParams(params, &self.types.argumentList(result));
        const instance = self.instance(id, self.owner(id), env);
        self.lowerInstances();
        return instance;
    }

    // Functions of the program itself are checked even when nothing calls
    // them. Generic functions are checked for each use.
    private function rootItem(self: &mut Compiler, item: u32, module: u32, entry: Entry): u32 | null {
        const node = self.ast.get(item);
        match (node.kind) {
            Function => {
                const info = self.ast.functionInfo(node);
                if (node.b != 0 || (info.flags & INTRINSIC) != 0) { return null; }
                if ((info.flags & EXTERN_C) != 0 && info.body == 0) { return null; }
                return self.instance(item, module, Env.new());
            },
            Struct | Enum => {
                if (node.b != 0) { return null; }
                const type = self.apply(item, item, []);
                const methods = self.ast.typeInfo(node).methods;
                for (const i of 0..self.ast.count(methods)) {
                    const method = self.ast.item(methods, i);
                    if (self.ast.get(method).b != 0) { continue; }
                    self.instance(method, module, self.typeEnv(type));
                }
            },
            Extend => {
                if (node.b != 0) { return null; }
                self.begin(Frame.new(module, Env.new(), VOID));
                const type = self.resolve(node.a);
                self.finish();
                if (type == ERROR) { return null; }
                for (const i of 0..self.ast.count(node.c)) {
                    const method = self.ast.item(node.c, i);
                    if (self.ast.get(method).b != 0) { continue; }
                    let env = Env.new();
                    env.add(SELF_TYPE, type);
                    self.instance(method, module, env);
                }
            },
            Global => { self.global(item, item); },
            Test => {
                if (entry != Entry.Tests) { return null; }
                self.instances.push(Instance {
                    kind: InstanceKind.Test,
                    node: item,
                    module: module,
                    env: Env.new(),
                    name: String.from("test"),
                    parameters: Vector.new(),
                    result: VOID,
                    exported: false,
                    body: null,
                });
            },
            _ => {},
        }
        return null;
    }

    // Check generic functions of the program that nothing calls. Empty structs
    // stand for their type parameters. Messages that mention one are dropped,
    // so only what is wrong for every type remains. This must come last,
    // because these functions are no part of the program.
    function checkGenerics(self: &mut Compiler): void {
        let seen = Map<u32, bool>.new();
        for (const instance of &self.instances) { seen.set(instance.node, true); }
        const first = self.instances.length;
        for (const module of 1..self.modules.length) {
            if (!self.modules[module].root) { continue; }
            for (const item of self.modules[module].items.clone()) {
                const node = self.ast.get(item);
                const isGeneric = match (node.kind) { Function | Struct | Enum | Extend => true, _ => false };
                const env = self.unknownTypes(isGeneric ? node.b : 0);
                match (node.kind) {
                    Function => { self.checkGeneric(item, module as u32, env, &seen); },
                    Struct | Enum => {
                        let inner = env.clone();
                        inner.add(SELF_TYPE, self.types.add(node.kind == Kind.Enum ? TypeKind.Enum : TypeKind.Struct, item, self.argumentsOf(node.b, &env)));
                        for (const method of self.ast.itemsOf(self.ast.typeInfo(node).methods)) { self.checkGeneric(method, module as u32, inner.clone(), &seen); }
                    },
                    Extend => {
                        let inner = env.clone();
                        // The length in `[T; _]`.
                        inner.add(UNDERSCORE, self.numberType(16));
                        const saved = self.enter(module as u32, inner.clone());
                        const type = self.resolve(node.a);
                        self.leave(saved);
                        inner.add(SELF_TYPE, type);
                        for (const method of self.ast.itemsOf(node.c)) { self.checkGeneric(method, module as u32, inner.clone(), &seen); }
                    },
                    _ => {},
                }
            }
        }
        for (const id of first..self.instances.length) {
            if (self.instances[id].kind == InstanceKind.Function && self.instances[id].body == null) { self.lowerInstance(id as u32); }
        }
    }

    function argumentsOf(self: &Compiler, params: u32, env: &Env): Vector<u32> {
        return self.ast.itemsOf(params).iterate().map((id) => env.get(self.ast.get(*id).a) ?? ERROR).collect();
    }

    // The type that stands for a type parameter.
    private function standIn(self: &mut Compiler, name: u32): u32 {
        const symbol = self.symbols.add(`${DOUBTFUL}${self.text(name)}`);
        const known = self.standIns.get(&symbol);
        if (known != null) { return *known!; }
        const record = self.ast.addRecord(0, 0, 0);
        const node = self.ast.add(Node { kind: Kind.Struct, start: 1, end: 1, a: symbol, b: 0, c: 0, d: record });
        self.owners.set(node, 0);
        const type = self.types.add(TypeKind.Struct, node, []);
        self.standIns.set(symbol, type);
        return type;
    }

    function unknownTypes(self: &mut Compiler, params: u32): Env {
        let env = Env.new();
        for (const id of self.ast.itemsOf(params)) {
            const param = self.ast.get(id);
            env.add(param.a, param.c != 0 ? self.numberType(16) : self.standIn(param.a));
        }
        return env;
    }

    private function checkGeneric(self: &mut Compiler, node: u32, module: u32, env: Env, seen: &Map<u32, bool>): void {
        const n = self.ast.get(node);
        const info = self.ast.functionInfo(n);
        if (seen.has(&node) || info.body == 0 || (info.flags & (INTRINSIC | EXTERN_C)) != 0) { return; }
        let all = env;
        for (const bound of &self.unknownTypes(n.b).items) { all.add(bound.name, bound.type); }
        self.instance(node, module, all);
    }

    // Verify that types provide what their interfaces require. Signatures of
    // generic types are compared by shape only.
    private function checkInterfaces(self: &mut Compiler): void {
        for (const module of 0..self.modules.length) {
            for (const i of 0..self.modules[module].items.length) {
                const item = self.modules[module].items[i];
                const node = self.ast.get(item);
                match (node.kind) {
                    Struct | Enum => {
                        const info = self.ast.typeInfo(node);
                        if ((info.flags & UNION) != 0) { self.checkUnion(item, node.b); }
                        if (node.kind == Kind.Struct && node.b == 0) { self.checkFieldDefaults(item, module as u32); }
                        if (info.interfaces == 0) { continue; }
                        const type = node.b == 0 ? self.apply(item, item, []) : ERROR;
                        self.checkImplements(item, module as u32, info.interfaces, info.methods, type);
                    },
                    Extend => {
                        if (node.d == 0) { continue; }
                        let type = ERROR;
                        if (node.b == 0) {
                            self.begin(Frame.new(module as u32, Env.new(), VOID));
                            type = self.resolve(node.a);
                            self.finish();
                        }
                        self.checkImplements(item, module as u32, node.d, node.c, type);
                    },
                    _ => {},
                }
            }
        }
    }

    // Methods of a type that hide each other. Extensions of generic types
    // count when they apply to every form of the type.
    private function checkMethods(self: &mut Compiler): void {
        let seen = Map<u64, u32>.new();
        for (const module of 0..self.modules.length) {
            for (const i of 0..self.modules[module].items.length) {
                const item = self.modules[module].items[i];
                const node = self.ast.get(item);
                let owner: u64 = 0;
                let methods: u32 = 0;
                if (node.kind == Kind.Struct || node.kind == Kind.Enum) {
                    owner = item as u64;
                    methods = self.ast.typeInfo(node).methods;
                } else if (node.kind == Kind.Extend) {
                    self.begin(Frame.new(module as u32, Env.new(), VOID));
                    owner = self.extendedType(node);
                    self.finish();
                    methods = node.c;
                }
                if (owner == 0) { continue; }
                for (const m of 0..self.ast.count(methods)) {
                    const method = self.ast.item(methods, m);
                    const name = self.ast.get(method).a;
                    const known = seen.set(owner << 32 | name as u64, method);
                    if (known == null) { continue; }
                    self.errorAt(method, `this type already has a method '${self.text(name)}'`);
                    const other = self.ast.get(known!);
                    self.sources.report(Severity.Note, other.start, other.end, String.from("it is declared here"));
                }
            }
        }
    }

    // The declaration an extension applies to, or zero when it depends on
    // type arguments. Types without a declaration are marked by a high bit.
    private function extendedType(self: &mut Compiler, node: Node): u64 {
        if (node.b == 0) {
            const type = self.resolve(node.a);
            const ty = self.types.get(type);
            const isNamed = ty.kind == TypeKind.Struct || ty.kind == TypeKind.Enum;
            return isNamed && ty.count == 0 ? ty.data as u64 : 1 << 31 | type as u64;
        }
        const target = self.ast.get(node.a);
        if (target.kind != Kind.TypeName || self.ast.count(target.c) != self.ast.count(node.b)) { return 0; }
        for (const i of 0..self.ast.count(node.b)) {
            const param = self.ast.get(self.ast.item(node.b, i));
            const argument = self.ast.get(self.ast.item(target.c, i));
            if (param.b != 0 && self.ast.count(param.b) > 0 || argument.kind != Kind.TypeName || argument.b != param.a) { return 0; }
        }
        return self.namedEntity(target).map((id) => id as u64) ?? 0;
    }

    // Report mistakes in the default values of fields, even if no literal uses
    // them.
    private function checkFieldDefaults(self: &mut Compiler, item: u32, module: u32): void {
        const fields = self.ast.get(item).c;
        for (const i of 0..self.ast.count(fields)) {
            const field = self.ast.get(self.ast.item(fields, i));
            if (field.d == 0) { continue; }
            self.begin(Frame.new(module, Env.new(), VOID));
            const type = self.resolveValue(field.b);
            if (type != ERROR) { self.expr(field.d, type); }
            self.finish();
        }
    }

    // Nothing knows which field of a union to destroy or to look for borrows.
    private function checkUnion(self: &mut Compiler, item: u32, params: u32): void {
        if (params != 0) {
            self.errorAt(item, "a union cannot have type parameters");
            return;
        }
        const type = self.apply(item, item, []);
        for (const i of 0..self.fieldCount(type)) {
            const inner = self.fieldType(type, i);
            const field = self.ast.get(self.ast.item(self.ast.get(item).c, i));
            if (field.d != 0) { self.errorAt(field.d, "fields of a union have no default values"); }
            if (self.isCopyable(inner) && !self.holdsBorrow(inner)) { continue; }
            self.errorAt(self.ast.item(self.ast.get(item).c, i), "union fields must be plain values or pointers");
        }
    }

    private function checkImplements(self: &mut Compiler, item: u32, module: u32, interfaces: u32, methods: u32, type: u32): void {
        for (const i of 0..self.ast.count(interfaces)) {
            const id = self.ast.item(interfaces, i);
            const name = self.ast.get(id);
            let env = Env.new();
            if (type != ERROR) { env.add(SELF_TYPE, type); }
            self.begin(Frame.new(module, env, VOID));
            const entity = self.namedEntity(name);
            const isInterface = entity != null && self.ast.get(entity!).kind == Kind.Interface;
            const items = type != ERROR ? self.resolveList(name.c) : Vector<u32>.new();
            self.finish();
            if (!isInterface) {
                const word = self.text(name.b).toString();
                if (!self.missingImport(id, &word, "interface")) { self.errorAt(id, `unknown interface '${word}'`); }
                continue;
            }
            const declaration = self.ast.get(entity!);
            if (self.ast.count(name.c) != self.ast.count(declaration.b)) {
                self.errorAt(id, `'${self.text(declaration.a)}' expects ${plural(self.ast.count(declaration.b), "type argument")}, found ${self.ast.count(name.c)}`);
                continue;
            }
            let own = self.bindParams(declaration.b, &items);
            own.add(SELF_TYPE, type);
            for (const m of 0..self.ast.count(declaration.c)) {
                const wanted = self.ast.item(declaration.c, m);
                const method = self.ast.get(wanted);
                let found = self.namedMethod(methods, method.a);
                if (found == 0 && type != ERROR) {
                    const other = self.findMethod(type, method.a);
                    if (other != null) { found = other!.node; }
                }
                if (found == 0) {
                    if (self.ast.functionInfo(method).body != 0) { continue; }
                    self.errorAt(item, `missing method '${self.text(method.a)}' of ${self.text(declaration.a)}, which is ${self.signature(method).replace(";", "")}`);
                    continue;
                }
                if (found == wanted) { continue; }
                const given = self.ast.get(found);
                let same = self.ast.count(given.c) == self.ast.count(method.c) && self.ast.count(given.b) == self.ast.count(method.b);
                if (same && type != ERROR && method.b == 0) {
                    let context = Env.new();
                    context.add(SELF_TYPE, type);
                    same = self.shape(found, self.owner(found), context) == self.shape(wanted, self.owner(entity!), own.clone());
                }
                if (!same) {
                    const message = `'${self.text(method.a)}' does not match its declaration in ${self.text(declaration.a)}: ${self.signature(method)}`;
                    self.errorAt(found, message);
                }
            }
        }
    }

    // The head of a function as it was written, on one line.
    private function signature(self: &Compiler, node: Node): String {
        let words = Vector<str>.new();
        for (const line of self.sources.textOf(node.start, node.end).lines()) { words.push(line.trim()); }
        return words.join(" ");
    }

    // The function type of a method.
    private function shape(self: &mut Compiler, method: u32, module: u32, env: Env): u32 {
        const n = self.ast.get(method);
        self.begin(Frame.new(module, env, VOID));
        let types = Vector<u32>.new();
        for (const i of 0..self.ast.count(n.c)) { types.push(self.resolve(self.ast.get(self.ast.item(n.c, i)).b)); }
        types.push(self.resolve(self.ast.functionInfo(n).result));
        self.finish();
        return self.types.add(TypeKind.Function, 0, &types);
    }

    // Two cases of an enum need different numbers.
    private function checkDiscriminants(self: &mut Compiler): void {
        for (const module of 0..self.modules.length) {
            for (const i of 0..self.modules[module].items.length) {
                const item = self.modules[module].items[i];
                const node = self.ast.get(item);
                if (node.kind != Kind.Enum) { continue; }
                const count = self.ast.count(node.c);
                const isExplicit = (0..count).some((v) => self.ast.get(self.ast.item(node.c, v)).c != 0);
                if (!isExplicit) { continue; }
                let known = Map<i64, u32>.new();
                for (const v of 0..count) {
                    const variant = self.ast.item(node.c, v);
                    const other = known.set(self.discriminant(item, v), variant);
                    if (other == null) { continue; }
                    const name = self.text(self.ast.get(other!).a).toString();
                    self.errorAt(variant, `this case has the same number as '${name}'`);
                }
            }
        }
    }

    // Find every error and return the main function.
    function analyze(self: &mut Compiler, entry: Entry): u32 | null {
        self.checkMethods();
        self.checkInterfaces();
        self.checkDiscriminants();
        const areFinite = self.checkContents();
        self.timings.mark("check declarations");
        if (!areFinite) { return null; }
        const main = self.lowerProgram(entry);
        self.timings.mark("check types");
        if (self.sources.errors == 0) { checkOwnership(self); }
        self.timings.mark("check borrows");
        if (self.sources.errors == 0) { requestConstants(self); }
        self.evaluateConstants();
        self.timings.mark("evaluate constants");
        if (self.sources.errors == 0) { writeKernels(self); }
        return main;
    }

    // Instances of the tests in the root modules.
    function tests(self: &Compiler): Vector<u32> {
        let out = Vector<u32>.new();
        for (const id of 0..self.instances.length) { if (self.instances[id].kind == InstanceKind.Test) { out.push(id as u32); } }
        return out;
    }

    // Describe the exported functions of a library for C programs.
    function describeLibrary(self: &mut Compiler): String | null {
        const _ = self.analyze(Entry.Library);
        if (self.sources.errors > 0) { return null; }
        const text = emitHeader(self);
        return self.sources.errors > 0 ? null : Some(text);
    }

    // Produce an object file with machine code for a program without errors.
    // The error names what only a C compiler can translate.
    function writeMachineCode(self: &mut Compiler, platform: Platform, main: u32 | null, entry: Entry, isDescribed: bool, isOptimized: bool): Result<ObjectFile, String> {
        const object = assemble(self, platform, main, entry == Entry.Tests, isDescribed, isOptimized);
        self.timings.mark("generate code");
        return object;
    }

    // Produce C files, or null when there are errors.
    function translate(self: &mut Compiler, entry: Entry, debug: bool, split: bool): Vector<String> | null {
        const main = self.analyze(entry);
        return self.sources.errors > 0 ? null : self.writeC(main, entry, debug, split);
    }

    function writeC(self: &mut Compiler, main: u32 | null, entry: Entry, debug: bool, split: bool): Vector<String> | null {
        const text = emitC(self, main, entry == Entry.Tests, debug, split);
        self.timings.mark("generate C");
        return self.sources.errors > 0 ? null : Some(text);
    }
}
