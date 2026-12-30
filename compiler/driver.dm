// Compile a program from its root file to C.
import { EXTERN_C, INTRINSIC, Kind } from "./ast.dm";
import { emitC } from "./cgen.dm";
import { Compiler, Env, Frame, Instance, InstanceKind } from "./compiler.dm";
import * as interpreter from "./comptime.dm";
import * as async_ from "./async.dm";
import { checkOwnership } from "./ownership.dm";
import * as typing from "./typing.dm";
import * as lower from "./lower.dm";
import * as expr from "./expr.dm";
import * as call from "./call.dm";
import * as pattern from "./pattern.dm";
import * as statement from "./statement.dm";
import { MAIN, SELF_TYPE } from "./symbols.dm";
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
        let index: usize = 0;
        while (index < self.instances.length) {
            const kind = self.instances[index].kind;
            const lowered = self.instances[index].body != null;
            if (!lowered && (kind == InstanceKind.Function || kind == InstanceKind.Test)) { self.lowerInstance(index as u32); }
            index += 1;
        }
        if (entry != Entry.Main) { return null; }
        if (main != null) {
            const instance = &self.instances[main! as usize];
            if (instance.parameters.length != 0 || instance.result != I32 && instance.result != VOID) {
                const node = instance.node;
                self.errorAt(node, "'main' takes no parameters and returns i32 or nothing");
            }
        } else if (self.sources.errors == 0) {
            const base = self.sources.files[1].base;
            self.sources.error(base, base + 1, String.from("this program has no 'main' function"));
        }
        return main;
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
                self.errorAt(id, `unknown interface '${self.text(name.b)}'`);
                continue;
            }
            const declaration = self.ast.get(entity!);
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
                    self.errorAt(item, `missing method '${self.text(method.a)}' of ${self.text(declaration.a)}`);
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
                    const message = `'${self.text(method.a)}' does not match its declaration in ${self.text(declaration.a)}`;
                    self.errorAt(found, message);
                }
            }
        }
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

    // Find every error and return the main function.
    function analyze(self: &mut Compiler, entry: Entry): u32 | null {
        self.checkInterfaces();
        const main = self.lowerProgram(entry);
        if (self.sources.errors == 0) { checkOwnership(self); }
        self.evaluateConstants();
        return main;
    }

    // Produce C, or null when there are errors.
    function translate(self: &mut Compiler, entry: Entry, debug: bool): String | null {
        const main = self.analyze(entry);
        if (self.sources.errors > 0) { return null; }
        const text = emitC(self, main, entry == Entry.Tests, debug);
        if (self.sources.errors > 0) { return null; }
        return text;
    }
}
