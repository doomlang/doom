// Facts about types that later phases ask for all the time. They are computed
// before threads start, which can then read them without locks.
import { Compiler, Method } from "./compiler.dm";
import { ERROR, NULL, TypeKind } from "./types.dm";

// A variant of an enum, or the only case of another type.
struct Case {
    // Range in `parts`.
    first: u32;
    end: u32;
    // Number that tells variants apart.
    tag: i64;
}

// What values of a type can do.
struct Traits implements Equal {
    // They need to be destroyed.
    drops: bool;
    // They can hold references that must not outlive their target.
    borrows: bool;
    // Destroying them runs code that can use those references.
    dropUses: bool;
    // They contain mutable references.
    changes: bool;
    // Guards can change their contents through a shared reference.
    opens: bool;

    function equals(self: &Traits, other: &Traits): bool {
        return self.drops == other.drops && self.borrows == other.borrows && self.dropUses == other.dropUses
            && self.changes == other.changes && self.opens == other.opens;
    }

    function add(self: &mut Traits, other: Traits): void {
        self.drops = self.drops || other.drops;
        self.borrows = self.borrows || other.borrows;
        self.dropUses = self.dropUses || other.dropUses;
        self.changes = self.changes || other.changes;
        self.opens = self.opens || other.opens;
    }
}

export struct Shapes {
    private traits: Vector<Traits>;
    // First case of each type. The next type ends the range.
    private starts: Vector<u32>;
    private cases: Vector<Case>;
    // Types that the cases contain by value.
    private parts: Vector<u32>;
    private tagTypes: Vector<str>;
    private dropMethods: Map<u32, Method>;

    function new(): Shapes {
        return Shapes {
            traits: Vector.new(), starts: Vector.from([0]), cases: Vector.new(), parts: Vector.new(),
            tagTypes: Vector.new(), dropMethods: Map.new(),
        };
    }

    // Whether values need to be destroyed.
    function needsDrop(self: &Shapes, type: u32): bool {
        return self.traits[type].drops;
    }

    // Whether values can hold references that must not outlive their target.
    function holdsBorrow(self: &Shapes, type: u32): bool {
        return self.traits[type].borrows;
    }

    // Whether destroying a value runs code that can use its references.
    function dropUses(self: &Shapes, type: u32): bool {
        const traits = self.traits[type];
        return traits.dropUses && traits.drops && traits.borrows;
    }

    // Whether a type contains mutable references.
    function canChange(self: &Shapes, type: u32): bool {
        return self.traits[type].changes;
    }

    // Whether guards can change what values hold through a shared reference.
    function opens(self: &Shapes, type: u32): bool {
        return self.traits[type].opens;
    }

    private function caseOf(self: &Shapes, type: u32, variant: u32): Case {
        return self.cases[self.starts[type] + variant];
    }

    // Types of the fields of a tuple or struct, or of the payload of a variant.
    function partsOf(self: &Shapes, type: u32, variant: u32): []u32 {
        const case = self.caseOf(type, variant);
        return self.parts[case.first..case.end];
    }

    // Where the parts of a variant start among the parts of all types.
    function firstPart(self: &Shapes, type: u32, variant: u32): usize {
        return self.caseOf(type, variant).first as usize;
    }

    function partCount(self: &Shapes): usize {
        return self.parts.length;
    }

    // Everything that values contain, over all variants.
    function allParts(self: &Shapes, type: u32): []u32 {
        const (first, end) = (self.starts[type], self.starts[type + 1]);
        return first == end ? self.parts[0..0] : self.parts[self.cases[first].first..self.cases[end - 1].end];
    }

    function tag(self: &Shapes, type: u32, variant: u32): i64 {
        return self.caseOf(type, variant).tag;
    }

    // C type of the tags of an enum.
    function tagType(self: &Shapes, type: u32): str {
        return self.tagTypes[type];
    }

    function dropMethod(self: &Shapes, type: u32): &Method | null {
        return self.dropMethods.get(type);
    }
}

extend Compiler {
    // Describe the types that were added since the last call.
    function describeShapes(self: &mut Compiler): void {
        const first = self.shapes.traits.length;
        while (self.shapes.traits.length < self.types.list.length) {
            const id = self.shapes.traits.length as u32;
            // Looking at a type can add others.
            self.addCases(id);
            const method = self.dropMethod(id);
            const kind = self.types.kind(id);
            const isOwned = self.types.isOwnedFunction(id);
            // Collections only destroy their elements.
            const isForeign = method != null && !self.modules[method!.module].path.startsWith(self.standard.asStr());
            const isReference = kind == TypeKind.Reference || kind == TypeKind.Slice;
            // Functions for other threads cannot capture borrows.
            const captures = kind == TypeKind.Function && !self.types.isDetached(id);
            self.shapes.traits.push(Traits {
                drops: method != null || isOwned,
                borrows: isReference || kind == TypeKind.Str || kind == TypeKind.Dyn || captures,
                dropUses: isOwned || isForeign,
                changes: isReference && self.types.isMutable(id) || kind == TypeKind.Dyn || kind == TypeKind.Function,
                opens: false,
            });
            if (method != null) { self.shapes.dropMethods.set(id, method!); }
            self.shapes.starts.push(self.shapes.cases.length as u32);
        }
        self.spreadTraits(first);
    }

    // Remember types that guards can change, and those that contain them.
    function openShapes(self: &mut Compiler, types: []u32): void {
        if (types.isEmpty()) { return; }
        for (const type of types) { self.shapes.traits[*type].opens = true; }
        self.spreadTraits(0);
    }

    // Types can contain each other through pointers, so facts spread until
    // nothing changes.
    private function spreadTraits(self: &mut Compiler, first: usize): void {
        let changed = true;
        while (changed) {
            changed = false;
            for (const id of first as u32..self.shapes.traits.length as u32) {
                const known = self.shapes.traits[id];
                const next = self.combined(id, known);
                if (next == known) { continue; }
                self.shapes.traits[id] = next;
                changed = true;
            }
        }
    }

    // The traits of a type together with those of its contents.
    private function combined(self: &Compiler, id: u32, known: Traits): Traits {
        const ty = self.types.get(id);
        const isCompound = ty.kind == TypeKind.Array || ty.kind == TypeKind.Tuple || ty.kind == TypeKind.Struct || ty.kind == TypeKind.Enum;
        const isReference = ty.kind == TypeKind.Reference || ty.kind == TypeKind.Slice;
        if (!isCompound && !isReference) { return known; }
        let all = known;
        for (const part of self.shapes.allParts(id)) {
            let inner = self.shapes.traits[*part];
            inner.dropUses = self.shapes.dropUses(*part);
            all.add(inner);
        }
        const hasMethod = self.shapes.dropMethod(id) != null;
        // A method that destroys the contents decides whether it uses them.
        if (hasMethod) { all.dropUses = known.dropUses; }
        // Containers hide their elements behind raw pointers.
        for (const i of 0..ty.count) {
            const inner = self.shapes.traits[self.types.argument(id, i)];
            all.changes = all.changes || inner.changes;
            all.opens = all.opens || inner.opens;
            if (!isCompound) { continue; }
            all.borrows = all.borrows || inner.borrows;
            if (hasMethod) { all.dropUses = all.dropUses || self.shapes.dropUses(self.types.argument(id, i)); }
        }
        return all;
    }

    private function addCases(self: &mut Compiler, id: u32): void {
        const ty = self.types.get(id);
        const isEnum = ty.kind == TypeKind.Enum;
        let tagType = "";
        // Types that come from mistakes have no contents.
        const isBroken = (0..ty.count).some((i) => {
            const inner = self.types.argument(id, i);
            return inner == ERROR || inner == NULL;
        });
        if (!isBroken && (isEnum || ty.kind == TypeKind.Struct || ty.kind == TypeKind.Tuple || ty.kind == TypeKind.Array)) {
            if (isEnum) { tagType = self.tagType(id); }
            for (const variant of 0..(isEnum ? self.fieldCount(id) : 1)) {
                const parts = ty.kind == TypeKind.Array ? self.types.argumentList(id) : self.partsOf(id, variant);
                const first = self.shapes.parts.length as u32;
                self.shapes.parts.append(&parts);
                const tag = isEnum ? self.discriminant(ty.data, variant) : 0;
                self.shapes.cases.push(Case { first: first, end: first + parts.length as u32, tag: tag });
            }
        }
        self.shapes.tagTypes.push(tagType);
    }
}
