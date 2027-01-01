// Finds types that would need an endless amount of memory.
//
// A struct that stores a value of its own type has no size, and neither has a
// generic one whose fields hold larger and larger versions of it. Nothing that
// follows the contents of types would come to an end, so this happens first.
import { Kind } from "./ast.dm";
import { Compiler } from "./compiler.dm";
import { TypeKind } from "./types.dm";

// Types of real programs do not have so many type arguments inside of each
// other.
const DEEPEST: u32 = 40;
// Enough to see everything that a declaration mentions.
const MOST: usize = 20000;

extend Compiler {
    // Report the types of the program that cannot exist. Returns whether all
    // of them can.
    function checkContents(self: &mut Compiler): bool {
        let depths = Map<u32, u32>.new();
        let declared = Vector<(u32, u32)>.new();
        for (const module of 1..self.modules.length) {
            if (self.modules[module].path.startsWith(self.standard.asStr()) && !self.modules[module].root) { continue; }
            for (const item of self.modules[module].items.clone()) {
                const node = self.ast.get(item);
                if (node.kind != Kind.Struct && node.kind != Kind.Enum) { continue; }
                const env = self.unknownTypes(node.b);
                declared.push((item, self.types.add(node.kind == Kind.Enum ? TypeKind.Enum : TypeKind.Struct, item, self.argumentsOf(node.b, &env))));
            }
        }
        const types = declared.iterate().map((entry) => entry.1).collect();
        // Nearly all programs are right, which one look at everything shows.
        if (self.contentsOf(&types, false, &mut depths) != null) {
            let states = Map<u32, bool>.new();
            if (!types.iterate().some((type) => self.leadsBack(*type, &mut states))) { return true; }
        }

        // Two types that contain each other are one mistake.
        let wrong = Vector<u32>.new();
        for (const (item, type) of &declared) {
            const node = self.ast.get(*item);
            const all = match (self.contentsOf([*type], false, &mut depths)) {
                Some(all) => all,
                None => {
                    self.errorAt(*item, `${self.text(node.a)} contains larger and larger versions of itself`);
                    return false;
                },
            };
            const inside = self.contentsOf([*type], true, &mut depths) ?? all;
            if (!inside.contains(type) || wrong.iterate().some((other) => inside.contains(other))) { continue; }
            wrong.push(*type);
            self.errorAt(self.partWith(*type, *item, &mut depths), `${self.text(node.a)} contains itself, store it behind a Box`);
        }
        return wrong.isEmpty();
    }

    // Whether a type stores one that it is part of. The states say which types
    // are around this one, and which ones are known to be right.
    private function leadsBack(self: &mut Compiler, type: u32, states: &mut Map<u32, bool>): bool {
        const isAround = states.get(&type);
        if (isAround != null) { return *isAround!; }
        states.set(type, true);
        for (const part of self.ownParts(type).intoIterator()) { if (self.leadsBack(part, states)) { return true; } }
        states.set(type, false);
        return false;
    }

    // What a type stores in its own memory.
    private function ownParts(self: &mut Compiler, type: u32): Vector<u32> {
        const kind = self.types.kind(type);
        let parts = Vector<u32>.new();
        match (kind) {
            Struct | Tuple => { parts = self.partsOf(type, 0); },
            Enum => { for (const variant of 0..self.fieldCount(type)) { parts.append(&self.partsOf(type, variant)); } },
            Array => { parts = self.types.argumentList(type); },
            _ => {},
        }
        return parts;
    }

    // The field or case of a declaration that leads back to it.
    private function partWith(self: &mut Compiler, type: u32, item: u32, depths: &mut Map<u32, u32>): u32 {
        const isEnum = self.types.kind(type) == TypeKind.Enum;
        for (const i of 0..self.fieldCount(type)) {
            const parts = isEnum ? self.partsOf(type, i) : Vector<u32>.from([self.fieldType(type, i)]);
            const inside = self.contentsOf(parts, true, depths) ?? continue;
            if (inside.contains(&type) || parts.contains(&type)) { return self.ast.item(self.ast.get(item).c, i); }
        }
        return item;
    }

    // Everything that some types store in their own memory, or all that they
    // mention, without the types themselves unless they come up again. Nothing
    // if there is no end.
    private function contentsOf(self: &mut Compiler, types: []u32, isOwn: bool, depths: &mut Map<u32, u32>): Vector<u32> | null {
        let out = Vector<u32>.new();
        let isKnown = Map<u32, bool>.new();
        let waiting = types.toVector();
        while (waiting.pop() is Some(type)) {
            if (self.depthOf(type, depths) > DEEPEST || out.length > MOST) { return null; }
            let parts = self.ownParts(type);
            if (!isOwn) { parts.append(&self.types.argumentList(type)); }
            for (const part of &parts) {
                if (isKnown.set(*part, true) != null) { continue; }
                out.push(*part);
                waiting.push(*part);
            }
        }
        return out;
    }

    // How many types are inside of each other in the name of a type.
    private function depthOf(self: &Compiler, type: u32, depths: &mut Map<u32, u32>): u32 {
        const known = depths.get(&type);
        if (known != null) { return *known!; }
        let out: u32 = 0;
        for (const inner of self.types.argumentList(type).intoIterator()) { out = out.max(self.depthOf(inner, depths) + 1); }
        depths.set(type, out);
        return out;
    }
}
