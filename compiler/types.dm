import { mixHash } from "std/core/numbers";

// Primitive kinds come first, and their type numbers equal their position.
export enum TypeKind {
    Error, Void, Never, Null, Bool,
    I8, I16, I32, I64, Isize, U8, U16, U32, U64, Usize,
    F32, F64, Str, I128, U128,
    Reference, Pointer, Slice, Array, Simd, Tuple, Function, ForeignFunction, Dyn, Struct, Enum,
    // A type argument that is a number.
    Number,
    // Decided by code that comes later. `data` counts them.
    Open,
}

export const ERROR = 0 as u32;
export const VOID = 1 as u32;
export const NEVER = 2 as u32;
export const NULL = 3 as u32;
export const BOOL = 4 as u32;
export const I32 = 7 as u32;
export const I64 = 8 as u32;
export const U8 = 10 as u32;
export const U32 = 12 as u32;
export const U64 = 13 as u32;
export const USIZE = 14 as u32;
export const F32 = 15 as u32;
export const F64 = 16 as u32;
export const STR = 17 as u32;
export const I128 = 18 as u32;
export const U128 = 19 as u32;

// The function owns the values it captures.
export const OWNED = 1 as u32;
// Other threads can call the function.
export const SHAREABLE = 2 as u32;

// The function can be called only once. Without OWNED it may borrow.
export const ONCE = 4 as u32;

// Requests no particular type from an expression.
export const ANY = 0 as u32;

export const PRIMITIVES = [
    ("error", TypeKind.Error), ("void", TypeKind.Void), ("never", TypeKind.Never), ("null", TypeKind.Null),
    ("bool", TypeKind.Bool), ("i8", TypeKind.I8), ("i16", TypeKind.I16), ("i32", TypeKind.I32),
    ("i64", TypeKind.I64), ("isize", TypeKind.Isize), ("u8", TypeKind.U8), ("u16", TypeKind.U16),
    ("u32", TypeKind.U32), ("u64", TypeKind.U64), ("usize", TypeKind.Usize), ("f32", TypeKind.F32),
    ("f64", TypeKind.F64), ("str", TypeKind.Str), ("i128", TypeKind.I128), ("u128", TypeKind.U128),
];

export struct Type {
    kind: TypeKind;
    // 1 for mutable references, pointers, and slices. Array length, vector lanes.
    // Declaration node of structs, enums, and dynamic interfaces.
    // OWNED and SHAREABLE flags of functions. The value of numbers.
    data: u32;
    // Range in the argument buffer. Functions store their result last.
    first: u32;
    count: u32;
}

// Structurally equal types share one number.
export struct Types {
    list: Vector<Type>;
    arguments: Vector<u32>;
    // How many types are nested in each other, for every type.
    private depths: Vector<u32>;
    private open: Vector<bool>;
    private index: Map<u64, u32>;

    function new(): Types {
        let types = Types { list: Vector.new(), arguments: Vector.new(), depths: Vector.new(), open: Vector.new(), index: Map.new() };
        for (const item of PRIMITIVES) { types.add(item.1, 0, []); }
        return types;
    }

    function add(self: &mut Types, kind: TypeKind, data: u32, items: []u32): u32 {
        let hash = mixHash((kind as u64 << 32) | data as u64);
        for (const item of items) { hash = mixHash(hash ^ (item as u64)); }
        while (true) {
            const known = self.index.get(hash);
            if (known == null) { break; }
            const id = *known!;
            if (self.same(id, kind, data, items)) { return id; }
            hash = mixHash(hash);
        }
        const id = self.list.length as u32;
        const first = self.arguments.length as u32;
        let depth: u32 = 0;
        for (const item of items) { depth = depth.max(self.depths[*item as usize] + 1); }
        self.depths.push(depth);
        self.open.push(kind == TypeKind.Open || items.some((item) => self.open[*item as usize]));
        self.arguments.append(items);
        self.list.push(Type { kind: kind, data: data, first: first, count: items.length as u32 });
        self.index.set(hash, id);
        return id;
    }

    private function same(self: &Types, id: u32, kind: TypeKind, data: u32, items: []u32): bool {
        const ty = self.list[id as usize];
        if (ty.kind != kind || ty.data != data || ty.count as usize != items.length) { return false; }
        for (const i of 0..items.length) {
            if (self.arguments[ty.first as usize + i] != items[i]) { return false; }
        }
        return true;
    }

    function depth(self: &Types, id: u32): u32 { return self.depths[id as usize]; }

    // Whether a type has a part that later code decides.
    function isOpen(self: &Types, id: u32): bool { return self.open[id as usize]; }

    function get(self: &Types, id: u32): Type {
        return self.list[id as usize];
    }

    function kind(self: &Types, id: u32): TypeKind {
        return self.list[id as usize].kind;
    }

    function argument(self: &Types, id: u32, index: u32): u32 {
        return self.arguments[(self.list[id as usize].first + index) as usize];
    }

    // Whether a type is unknown, or contains one that is.
    function hasError(self: &Types, id: u32): bool {
        if (id == ERROR) { return true; }
        for (const i of 0..self.get(id).count) { if (self.hasError(self.argument(id, i))) { return true; } }
        return false;
    }

    function argumentList(self: &Types, id: u32): Vector<u32> {
        const ty = self.list[id as usize];
        return Vector<u32>.from(self.arguments[ty.first as usize..(ty.first + ty.count) as usize]);
    }

    function reference(self: &mut Types, inner: u32, exclusive: bool): u32 {
        return self.add(TypeKind.Reference, exclusive ? 1 : 0, [inner]);
    }

    function pointer(self: &mut Types, inner: u32, exclusive: bool): u32 {
        return self.add(TypeKind.Pointer, exclusive ? 1 : 0, [inner]);
    }

    function slice(self: &mut Types, inner: u32, exclusive: bool): u32 {
        return self.add(TypeKind.Slice, exclusive ? 1 : 0, [inner]);
    }

    // Whether a type is a function that owns its captures.
    function isOwnedFunction(self: &Types, id: u32): bool {
        const ty = self.list[id as usize];
        return ty.kind == TypeKind.Function && (ty.data & OWNED) != 0;
    }

    // Whether a function can run on another thread after this one went on.
    function isDetached(self: &Types, id: u32): bool {
        const ty = self.list[id as usize];
        return ty.kind == TypeKind.Function && (ty.data & (OWNED | SHAREABLE)) == (OWNED | SHAREABLE);
    }

    function isOnce(self: &Types, id: u32): bool {
        const ty = self.list[id as usize];
        return ty.kind == TypeKind.Function && (ty.data & ONCE) != 0;
    }

    function isInteger(self: &Types, id: u32): bool {
        const kind = self.kind(id);
        return kind >= TypeKind.I8 && kind <= TypeKind.Usize || id == I128 || id == U128;
    }

    function isSigned(self: &Types, id: u32): bool {
        const kind = self.kind(id);
        return kind >= TypeKind.I8 && kind <= TypeKind.Isize || id == I128;
    }

    function isFloat(self: &Types, id: u32): bool {
        const kind = self.kind(id);
        return kind == TypeKind.F32 || kind == TypeKind.F64;
    }

    // Type of the lanes of a vector, or the type itself.
    function laneOf(self: &Types, id: u32): u32 {
        return self.kind(id) == TypeKind.Simd ? self.argument(id, 0) : id;
    }

    // Integer width. Pointer-sized types report 64 because every supported
    // target that is narrower rejects larger constants in the C compiler.
    function bits(self: &Types, id: u32): u32 {
        return match (self.kind(id)) {
            I8 | U8 => 8,
            I16 | U16 => 16,
            I32 | U32 => 32,
            I128 | U128 => 128,
            _ => 64,
        };
    }

    function isMutable(self: &Types, id: u32): bool {
        return self.list[id as usize].data == 1;
    }

    // Follow references to the value they lead to.
    function stripReferences(self: &Types, id: u32): u32 {
        let ty = id;
        while (self.kind(ty) == TypeKind.Reference) { ty = self.argument(ty, 0); }
        return ty;
    }
}
