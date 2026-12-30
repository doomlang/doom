// Compile a program from its root file to C.
import { EXTERN_C, INTRINSIC, Kind } from "./ast.dm";
import { emitC } from "./cgen.dm";
import { Compiler, Env, InstanceKind } from "./compiler.dm";
import * as typing from "./typing.dm";
import * as lower from "./lower.dm";
import * as expr from "./expr.dm";
import * as call from "./call.dm";
import * as pattern from "./pattern.dm";
import * as statement from "./statement.dm";
import { MAIN } from "./symbols.dm";
import { I32, VOID } from "./types.dm";

extend Compiler {
    // Lower everything reachable from the root module and return `main`.
    function lowerProgram(self: &mut Compiler): u32 | null {
        let main: u32 | null = null;
        for (const module of 0..self.modules.length) {
            if (!self.modules[module].root) { continue; }
            for (const i of 0..self.modules[module].items.length) {
                const item = self.modules[module].items[i];
                const node = self.ast.get(item);
                if (node.kind != Kind.Function) { continue; }
                const flags = self.ast.functionInfo(node).flags;
                const isMain = node.a == MAIN && module == 1;
                if (node.b != 0 || (flags & (INTRINSIC | EXTERN_C)) != 0) { continue; }
                if (!isMain) { continue; }
                const instance = self.instance(item, module as u32, Env.new());
                main = instance;
            }
        }
        let index: usize = 0;
        while (index < self.instances.length) {
            if (self.instances[index].kind == InstanceKind.Function && self.instances[index].body == null) {
                self.lowerInstance(index as u32);
            }
            index += 1;
        }
        if (main != null) {
            const instance = &self.instances[main! as usize];
            if (instance.parameters.length != 0 || instance.result != I32 && instance.result != VOID) {
                self.errorAt(instance.node, "'main' takes no parameters and returns i32 or nothing");
            }
        } else if (self.sources.errors == 0) {
            self.sources.error(self.sources.files[1].base, self.sources.files[1].base + 1, String.from("this program has no 'main' function"));
        }
        return main;
    }

    // Produce C, or null when there are errors.
    function translate(self: &mut Compiler): String | null {
        const main = self.lowerProgram();
        if (self.sources.errors > 0) { return null; }
        const text = emitC(self, main);
        if (self.sources.errors > 0) { return null; }
        return text;
    }
}
