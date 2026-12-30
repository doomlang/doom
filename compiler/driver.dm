// Compile a program from its root file to C.
import { EXTERN_C, INTRINSIC, Kind } from "./ast.dm";
import { emitC } from "./cgen.dm";
import { Compiler, Env, Frame, Instance, InstanceKind } from "./compiler.dm";
import * as typing from "./typing.dm";
import * as lower from "./lower.dm";
import * as expr from "./expr.dm";
import * as call from "./call.dm";
import * as pattern from "./pattern.dm";
import * as statement from "./statement.dm";
import { MAIN, SELF_TYPE } from "./symbols.dm";
import { ERROR, I32, VOID } from "./types.dm";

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

    // Produce C, or null when there are errors.
    function translate(self: &mut Compiler, entry: Entry, debug: bool): String | null {
        const main = self.lowerProgram(entry);
        if (self.sources.errors > 0) { return null; }
        const text = emitC(self, main, entry == Entry.Tests, debug);
        if (self.sources.errors > 0) { return null; }
        return text;
    }
}
