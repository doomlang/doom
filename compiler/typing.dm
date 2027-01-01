// Type expressions, layout properties, method lookup, and conformance.
import { JSON_ALIAS } from "./derive.dm";
import { Kind, MUTABLE, Node, UNION } from "./ast.dm";
import { Compiler, Entity, EntityKind, Env, Method, plural } from "./compiler.dm";
import { ADD, CLONE_INTERFACE, COPY, DROP, FLOAT, INTEGER, NEGATE, OPTION, SCALE, SELF_TYPE, SIMD, SIMD_TYPE, THREAD_SAFE, UNDERSCORE } from "./symbols.dm";
import { Tok } from "./lexer.dm";
import { DOUBTFUL } from "./source.dm";
import { ANY, ERROR, I32, NEVER, NULL, ONCE, OWNED, PRIMITIVES, SHAREABLE, Type, TypeKind, U32, VOID } from "./types.dm";

export struct FieldInfo {
    index: u32;
    type: u32;
    flags: u32;
}

const UNKNOWN: u8 = 0;
const YES: u8 = 1;
const NO: u8 = 2;

// Types that store their type argument, so that it cannot be an interface.
const HOLDERS = ["Box", "Rc", "Arc", "Cell", "Mutex", "Vector", "Deque", "Set", "Map"];

extend Compiler {
    // Resolve a type expression in the current module and environment.
    function resolve(self: &mut Compiler, node: u32): u32 {
        const type = self.resolveArgument(node);
        if (self.types.kind(type) != TypeKind.Number) { return type; }
        self.errorAt(node, "expected a type, found a number");
        return ERROR;
    }

    function numberType(self: &mut Compiler, value: u32): u32 {
        return self.types.add(TypeKind.Number, value, []);
    }

    // Resolve a type argument, which can also be a number.
    private function resolveArgument(self: &mut Compiler, node: u32): u32 {
        const n = self.ast.get(node);
        match (n.kind) {
            None => { return VOID; },
            TypeReference => {
                const inner = self.resolve(n.a);
                return inner == ERROR ? ERROR : self.types.reference(inner, n.b == 1);
            },
            TypePointer => {
                const inner = self.resolve(n.a);
                return inner == ERROR ? ERROR : self.types.pointer(inner, n.b == 1);
            },
            TypeSlice => {
                const inner = self.resolveValue(n.a);
                return inner == ERROR ? ERROR : self.types.slice(inner, n.b == 1);
            },
            TypeArray => {
                const inner = self.resolveValue(n.a);
                const length = self.constantInteger(n.b);
                if (length == null) {
                    self.errorAt(n.b, "an array length must be a constant integer");
                    return ERROR;
                }
                if (length! > 0xFFFFFFFF) {
                    self.errorAt(n.b, "array length is out of range");
                    return ERROR;
                }
                return self.types.add(TypeKind.Array, length! as u32, [inner]);
            },
            TypeOption => {
                const inner = self.resolve(n.a);
                return inner == ERROR ? ERROR : self.optionOf(inner);
            },
            TypeTuple => {
                let items = Vector<u32>.new();
                for (const i of 0..self.ast.count(n.a)) { items.push(self.resolveValue(self.ast.item(n.a, i))); }
                if (items.contains(&ERROR)) { return ERROR; }
                return items.length == 0 ? VOID : self.types.add(TypeKind.Tuple, 0, &items);
            },
            TypeFunction => {
                let items = Vector<u32>.new();
                for (const i of 0..self.ast.count(n.a)) {
                    const type = self.resolveParameter(self.ast.item(n.a, i));
                    if (type != VOID) { items.push(type); }
                }
                items.push(self.resolve(n.b));
                return self.types.add(n.c == 1 ? TypeKind.ForeignFunction : TypeKind.Function, n.d, &items);
            },
            TypeDyn => {
                const inner = self.ast.get(n.a);
                const entity = self.namedEntity(inner);
                if (entity == null || self.ast.get(entity!).kind != Kind.Interface) {
                    self.errorAt(node, "'dyn' requires an interface");
                    return ERROR;
                }
                const items = self.resolveList(inner.c);
                return self.types.add(TypeKind.Dyn, entity!, &items);
            },
            TypeName => { return self.resolveName(node, n); },
            _ => {
                const value = self.constantInteger(node);
                if (value != null && value! <= 0xFFFFFFFF) { return self.numberType(value! as u32); }
                const problem = value == null ? "must be a type or a constant integer" : "is out of range";
                self.errorAt(node, `a type argument ${problem}`);
                return ERROR;
            },
        }
    }

    // Resolve a type that must hold a value.
    function resolveValue(self: &mut Compiler, node: u32): u32 {
        const ty = self.resolve(node);
        const kind = self.types.kind(ty);
        if (kind == TypeKind.Void || kind == TypeKind.Never) {
            self.errorAt(node, `${self.describe(ty)} is only allowed as a result type`);
            return ERROR;
        }
        if (kind == TypeKind.Dyn) {
            self.errorAt(node, "dynamic interface values live behind a reference such as '&dyn', or in 'Owned' of std/box");
            return ERROR;
        }
        return ty;
    }

    // Resolve the type of a parameter in the type of a function. It is VOID
    // for a type parameter that stands for `void`, which passes nothing.
    function resolveParameter(self: &mut Compiler, node: u32): u32 {
        const n = self.ast.get(node);
        const isVoid = n.kind == Kind.TypeName && n.a == 0 && self.frame.env.get(n.b) == VOID;
        return isVoid ? VOID : self.resolveValue(node);
    }

    function resolveList(self: &mut Compiler, list: u32): Vector<u32> {
        let items = Vector<u32>.new();
        for (const i of 0..self.ast.count(list)) { items.push(self.resolveArgument(self.ast.item(list, i))); }
        return items;
    }

    // Declaration named by a type expression.
    function namedEntity(self: &Compiler, n: Node): u32 | null {
        if (n.kind != Kind.TypeName) { return null; }
        let module = self.frame.module;
        if (n.a != 0) {
            const space = self.lookup(n.a);
            if (space == null || space!.kind != EntityKind.Module) { return null; }
            const found = self.exported(space!.id, n.b);
            return found != null && found!.kind == EntityKind.Type ? Some(found!.id) : null;
        }
        const found = self.lookupIn(module, n.b);
        return found != null && found!.kind == EntityKind.Type ? Some(found!.id) : null;
    }

    private function resolveName(self: &mut Compiler, node: u32, n: Node): u32 {
        if (n.a == 0) {
            const bound = self.frame.env.get(n.b);
            if (bound != null) { return bound!; }
        }
        const isVector = n.a == 0 && n.b == SIMD_TYPE && self.ast.count(n.c) == 2 && self.namedEntity(n) == null;
        if (isVector) { return self.vector(node, self.ast.item(n.c, 0), self.ast.item(n.c, 1)); }
        const items = self.resolveList(n.c);
        const entity = self.namedEntity(n);
        if (entity != null) {
            self.observe(node, 0, 0, entity!);
            return self.apply(node, entity!, &items);
        }
        const builtin = n.a == 0 && items.length == 0 ? self.primitiveNamed(n.b) : null;
        if (builtin != null) { return builtin!; }
        const value = items.length == 0 ? self.constantInteger(node) : null;
        if (value != null && value! <= 0xFFFFFFFF) { return self.numberType(value! as u32); }
        const name = self.text(n.b).toString();
        // The interface of the derived method is missing, which is an error already.
        if (name == JSON_ALIAS) { return ERROR; }
        if (!self.missingImport(node, &name, "type")) { self.unknownType(node, &name); }
        return ERROR;
    }

    // The type `simd<T, N>`.
    private function vector(self: &mut Compiler, node: u32, element: u32, length: u32): u32 {
        const inner = self.resolve(element);
        if (inner == ERROR) { return ERROR; }
        const isLane = self.types.isInteger(inner) && self.types.bits(inner) <= 64 || self.types.isFloat(inner);
        if (!isLane) {
            self.errorAt(element, `${self.describe(inner)} cannot be the lane type of a vector`);
            return ERROR;
        }
        const lanes = self.constantInteger(length) ?? 0;
        if (lanes < 2 || lanes > 64 || (lanes & (lanes - 1)) != 0) {
            self.errorAt(length, "a vector has 2, 4, 8, 16, 32, or 64 lanes");
            return ERROR;
        }
        return self.types.add(TypeKind.Simd, lanes as u32, [inner]);
    }

    // The built-in type with a name.
    function primitiveNamed(self: &Compiler, symbol: u32): u32 | null {
        const name = self.text(symbol);
        if (name == "error" || name == "null") { return null; }
        for (const i of 0..PRIMITIVES.length) {
            if (PRIMITIVES[i].0 == name) { return i as u32; }
        }
        return match (name) {
            "c_char" => Some(self.primitive(TypeKind.I8)),
            "c_uchar" => Some(self.primitive(TypeKind.U8)),
            "c_short" => Some(self.primitive(TypeKind.I16)),
            "c_ushort" => Some(self.primitive(TypeKind.U16)),
            "c_int" => Some(I32),
            "c_uint" => Some(U32),
            "c_long" => Some(self.headers.windows ? I32 : self.primitive(TypeKind.Isize)),
            "c_ulong" => Some(self.headers.windows ? U32 : self.primitive(TypeKind.Usize)),
            "c_longlong" => Some(self.primitive(TypeKind.I64)),
            "c_ulonglong" => Some(self.primitive(TypeKind.U64)),
            _ => null,
        };
    }

    function primitive(self: &Compiler, kind: TypeKind): u32 {
        return kind as u32;
    }

    // Instantiate a struct, enum, or alias declaration.
    function apply(self: &mut Compiler, node: u32, declaration: u32, items: []u32): u32 {
        const n = self.ast.get(declaration);
        const total = self.ast.count(n.b);
        if (items.length < total as usize && self.ast.get(self.ast.item(n.b, items.length as u32)).d != 0) {
            const params = self.ast.itemsOf(n.b);
            let env = Env.new();
            for (const i of 0..items.length) { env.add(self.ast.get(params[i]).a, items[i]); }
            self.useDefaults(n.b, self.owner(declaration), &mut env);
            let all = Vector<u32>.new();
            for (const param of &params) { all.push(env.get(self.ast.get(*param).a) ?? ERROR); }
            return all.contains(&ERROR) ? ERROR : self.apply(node, declaration, &all);
        }
        if (total as usize != items.length) {
            const name = self.text(n.a);
            let least: u32 = 0;
            while (least < total && self.ast.get(self.ast.item(n.b, least)).d == 0) { least += 1; }
            const range = least < total ? `${least} to ` : String.new();
            self.errorAt(node, `'${name}' expects ${range}${plural(total, "type argument")}, found ${items.length}`);
            return ERROR;
        }
        // Its own error was reported, the ones it leads to would only distract.
        if (items.contains(&ERROR)) { return ERROR; }
        if (!self.checkBounds(node, n.b, declaration, items)) { return ERROR; }
        const dynamic = items.iterate().find((item) => self.types.kind(**item) == TypeKind.Dyn);
        if (dynamic != null && !self.modules[self.owner(declaration)].root && HOLDERS.contains(&self.text(n.a))) {
            const holder = `'Owned<${self.describe(*dynamic!)}>' of std/box`;
            self.errorAt(node, `'${self.text(n.a)}' needs one type of a known size, ${holder} holds any that implements the interface`);
            return ERROR;
        }
        return match (n.kind) {
            Struct => self.types.add(TypeKind.Struct, declaration, items),
            Enum => self.types.add(TypeKind.Enum, declaration, items),
            Alias => {
                const env = self.bindParams(n.b, items);
                const saved = self.enter(self.owner(declaration), env);
                const ty = self.resolve(n.c);
                self.leave(saved);
                ty
            },
            _ => {
                self.errorAt(node, "an interface is not a type, use '&dyn' or a type parameter bound");
                ERROR
            },
        };
    }

    // Give type parameters that nothing else decides their defaults.
    function useDefaults(self: &mut Compiler, params: u32, module: u32, env: &mut Env): void {
        for (const i of 0..self.ast.count(params)) {
            const param = self.ast.get(self.ast.item(params, i));
            // Two parameters can stand in for each other, as in `<T = U, U = T>`.
            if (param.d == 0 || env.get(param.a) != null || !self.isResolvable(param.d, params, env)) { continue; }
            const saved = self.enter(module, env.clone());
            const type = self.resolveValue(param.d);
            self.leave(saved);
            env.add(param.a, type);
        }
    }

    // Verify `T extends Interface` constraints.
    function checkBounds(self: &mut Compiler, node: u32, params: u32, declaration: u32, items: []u32): bool {
        if (self.ast.count(params) == 0) { return true; }
        if (!self.checkNumbers(node, params, items)) { return false; }
        let ok = true;
        const env = self.bindParams(params, items);
        const saved = self.enter(self.owner(declaration), env);
        for (const i of 0..self.ast.count(params)) {
            const param = self.ast.get(self.ast.item(params, i));
            for (const b of 0..self.ast.count(param.b)) {
                const bound = self.ast.item(param.b, b);
                if (!self.conforms(items[i as usize], bound)) {
                    const name = self.text(self.ast.get(bound).b).toString();
                    self.lacks(node, items[i as usize], &name);
                    ok = false;
                }
            }
        }
        self.leave(saved);
        return ok;
    }

    // Verify that numbers and types are where the parameters want them.
    function checkNumbers(self: &mut Compiler, node: u32, params: u32, items: []u32): bool {
        for (const i of 0..items.length) {
            const param = self.ast.get(self.ast.item(params, i as u32));
            const isNumber = self.types.kind(items[i]) == TypeKind.Number;
            if (items[i] == ERROR && param.c != 0) { return false; }
            if (items[i] == ERROR || isNumber == (param.c != 0)) { continue; }
            const wanted = isNumber ? "a type" : "a number";
            self.errorAt(node, `'${self.text(param.a)}' stands for ${wanted}, found ${self.describe(items[i])}`);
            return false;
        }
        return true;
    }

    function bindParams(self: &Compiler, params: u32, items: []u32): Env {
        let env = Env.new();
        for (const i of 0..self.ast.count(params)) {
            if (i as usize < items.length) {
                env.add(self.ast.get(self.ast.item(params, i)).a, items[i as usize]);
            }
        }
        return env;
    }

    // Switch the scope used to resolve names. Returns the previous one.
    function enter(self: &mut Compiler, module: u32, env: Env): (u32, Env) {
        const oldModule = self.frame.module;
        self.frame.module = module;
        return (oldModule, replace(&mut self.frame.env, env));
    }

    function leave(self: &mut Compiler, saved: (u32, Env)): void {
        const (module, env) = saved;
        self.frame.module = module;
        self.frame.env = env;
    }

    // Parameters of a struct or enum type, with Self.
    function typeEnv(self: &Compiler, id: u32): Env {
        const ty = self.types.get(id);
        const items = self.types.argumentList(id);
        let env = self.bindParams(self.ast.get(ty.data).b, &items);
        env.add(SELF_TYPE, id);
        return env;
    }

    function optionOf(self: &mut Compiler, inner: u32): u32 {
        return self.types.add(TypeKind.Enum, self.preludeType(OPTION), [inner]);
    }

    function isOption(self: &Compiler, id: u32): bool {
        const ty = self.types.get(id);
        return ty.kind == TypeKind.Enum && ty.data == self.preludeType(OPTION);
    }

    function isDeclared(self: &Compiler, id: u32, name: u32): bool {
        const ty = self.types.get(id);
        return (ty.kind == TypeKind.Enum || ty.kind == TypeKind.Struct) && ty.data == self.preludeType(name);
    }

    // Source spelling of a type.
    function describe(self: &Compiler, id: u32): String {
        const ty = self.types.get(id);
        const mark = ty.data == 1 ? "mut " : "";
        let out = String.new();
        match (ty.kind) {
            Reference => out.push(`&${mark}${self.describe(self.types.argument(id, 0))}`),
            Pointer => out.push(`*${ty.data == 1 ? "mut" : "const"} ${self.describe(self.types.argument(id, 0))}`),
            Slice => out.push(`[]${mark}${self.describe(self.types.argument(id, 0))}`),
            Array => out.push(`[${self.describe(self.types.argument(id, 0))}; ${ty.data}]`),
            Tuple | Function | ForeignFunction => {
                const isTuple = ty.kind == TypeKind.Tuple;
                if (ty.kind == TypeKind.ForeignFunction) { out.push("extern \"C\" "); }
                const shareable = !isTuple && (ty.data & SHAREABLE) != 0;
                if (shareable) { out.push("("); }
                if (!isTuple && (ty.data & OWNED) != 0) { out.push("move "); }
                if (!isTuple && (ty.data & ONCE) != 0) { out.push("once "); }
                out.push("(");
                for (const i of 0..(isTuple ? ty.count : ty.count - 1)) {
                    if (i > 0) { out.push(", "); }
                    out.push(self.describe(self.types.argument(id, i)));
                }
                out.push(")");
                if (!isTuple) { out.push(` => ${self.describe(self.types.argument(id, ty.count - 1))}`); }
                if (shareable) { out.push(") & ThreadSafe"); }
            },
            Number => out.push(`${ty.data}`),
            Open => out.push("_"),
            Simd => out.push(`simd<${self.describe(self.types.argument(id, 0))}, ${ty.data}>`),
            Struct | Enum | Dyn => {
                if (ty.kind == TypeKind.Dyn) { out.push("dyn "); }
                if (self.isOption(id)) {
                    const inner = self.types.argument(id, 0);
                    out.push(`${self.describe(inner)} | null`);
                    return out;
                }
                out.push(self.text(self.ast.get(ty.data).a));
                if (ty.count > 0) {
                    out.push("<");
                    for (const i of 0..ty.count) {
                        if (i > 0) { out.push(", "); }
                        out.push(self.describe(self.types.argument(id, i)));
                    }
                    out.push(">");
                }
            },
            _ => out.push(PRIMITIVES[id as usize].0),
        }
        return out;
    }

    // Structs and enums

    function fieldCount(self: &Compiler, id: u32): u32 {
        return self.ast.count(self.ast.get(self.types.get(id).data).c);
    }

    function fieldType(self: &mut Compiler, id: u32, index: u32): u32 {
        const declaration = self.types.get(id).data;
        const field = self.ast.get(self.ast.item(self.ast.get(declaration).c, index));
        const saved = self.enter(self.owner(declaration), self.typeEnv(id));
        const ty = self.resolveValue(field.b);
        self.leave(saved);
        return ty;
    }

    function findField(self: &mut Compiler, id: u32, name: u32): FieldInfo | null {
        const fields = self.ast.get(self.types.get(id).data).c;
        for (const i of 0..self.ast.count(fields)) {
            const field = self.ast.get(self.ast.item(fields, i));
            if (field.a == name) { return FieldInfo { index: i, type: self.fieldType(id, i), flags: field.c }; }
        }
        return null;
    }

    function findVariant(self: &Compiler, id: u32, name: u32): u32 | null {
        const ty = self.types.get(id);
        if (ty.kind != TypeKind.Enum) { return null; }
        const variants = self.ast.get(ty.data).c;
        for (const i of 0..self.ast.count(variants)) {
            if (self.ast.get(self.ast.item(variants, i)).a == name) { return i; }
        }
        return null;
    }

    function variantNode(self: &Compiler, id: u32, variant: u32): Node {
        return self.ast.get(self.ast.item(self.ast.get(self.types.get(id).data).c, variant));
    }

    // Payload types of a variant. A void payload takes no space or arguments.
    function payload(self: &mut Compiler, id: u32, variant: u32): Vector<u32> {
        const declaration = self.types.get(id).data;
        const params = self.variantNode(id, variant).b;
        const saved = self.enter(self.owner(declaration), self.typeEnv(id));
        let items = Vector<u32>.new();
        for (const i of 0..self.ast.count(params)) {
            const ty = self.resolve(self.ast.get(self.ast.item(params, i)).b);
            if (ty != VOID) { items.push(ty); }
        }
        self.leave(saved);
        return items;
    }

    // Stored tag of a variant, counting up from the last explicit value.
    function discriminant(self: &mut Compiler, declaration: u32, variant: u32): i64 {
        const variants = self.ast.get(declaration).c;
        let index = variant;
        while (true) {
            const node = self.ast.get(self.ast.item(variants, index));
            if (node.c != 0) {
                const saved = self.enter(self.owner(declaration), Env.new());
                const value = self.constantInteger(node.c);
                self.leave(saved);
                if (value == null) {
                    self.errorAt(node.c, "a discriminant must be a constant integer");
                    return 0;
                }
                return truncate<i64, u64>(value!) + (variant - index) as i64;
            }
            if (index == 0) { return variant as i64; }
            index -= 1;
        }
        return 0;
    }

    // Whether no variant carries a payload.
    function isUnion(self: &Compiler, id: u32): bool {
        const ty = self.types.get(id);
        return ty.kind == TypeKind.Struct && (self.ast.typeInfo(self.ast.get(ty.data)).flags & UNION) != 0;
    }

    // The C type of the tag of an enum.
    function tagType(self: &mut Compiler, id: u32): str {
        const declaration = self.types.get(id).data;
        const count = self.fieldCount(id);
        let isExplicit = false;
        let wide = false;
        for (const v of 0..count) {
            if (self.variantNode(id, v).c != 0) { isExplicit = true; }
            const value = self.discriminant(declaration, v);
            if (value > 2147483647 || value < -2147483648) { wide = true; }
        }
        if (wide) { return "int64_t"; }
        return isExplicit ? "int32_t" : count <= 256 ? "uint8_t" : "uint16_t";
    }

    function isPlainEnum(self: &Compiler, id: u32): bool {
        const ty = self.types.get(id);
        if (ty.kind != TypeKind.Enum) { return false; }
        const variants = self.ast.get(ty.data).c;
        for (const i of 0..self.ast.count(variants)) {
            if (self.ast.get(self.ast.item(variants, i)).b != 0) { return false; }
        }
        return true;
    }

    // Properties. Recursive types terminate because the provisional answer
    // is recorded first, and a type cannot contain itself by value.

    function isCopyable(self: &mut Compiler, id: u32): bool {
        self.copyable.resize(self.types.list.length, UNKNOWN);
        const known = self.copyable[id as usize];
        if (known != UNKNOWN) { return known == YES; }
        self.copyable[id as usize] = YES;
        const ty = self.types.get(id);
        const answer = match (ty.kind) {
            Reference | Slice => ty.data == 0,
            Function => (ty.data & (OWNED | ONCE)) == 0,
            Array | Tuple | Struct | Enum => {
                self.dropMethod(id) == null && self.eachPart(id, 0)
            },
            _ => true,
        };
        self.copyable.resize(self.types.list.length, UNKNOWN);
        self.copyable[id as usize] = answer ? YES : NO;
        return answer;
    }

    function needsDrop(self: &mut Compiler, id: u32): bool {
        self.droppable.resize(self.types.list.length, UNKNOWN);
        const known = self.droppable[id as usize];
        if (known != UNKNOWN) { return known == YES; }
        self.droppable[id as usize] = NO;
        const answer = match (self.types.kind(id)) {
            Array | Tuple | Struct | Enum => self.dropMethod(id) != null || self.eachPart(id, 1),
            Function => self.types.isOwnedFunction(id),
            _ => false,
        };
        self.droppable.resize(self.types.list.length, UNKNOWN);
        self.droppable[id as usize] = answer ? YES : NO;
        return answer;
    }

    // Whether values can hold references that must not outlive their target.
    function holdsBorrow(self: &mut Compiler, id: u32): bool {
        self.borrowing.resize(self.types.list.length, UNKNOWN);
        const known = self.borrowing[id as usize];
        if (known != UNKNOWN) { return known == YES; }
        self.borrowing[id as usize] = NO;
        const answer = match (self.types.kind(id)) {
            Reference | Slice | Str | Dyn => true,
            // Functions for other threads cannot capture borrows.
            Function => !self.types.isDetached(id),
            Array | Tuple | Struct | Enum => {
                // Containers hide their elements behind raw pointers.
                let any = false;
                for (const argument of self.types.argumentList(id).intoIterator()) {
                    if (self.holdsBorrow(argument)) { any = true; }
                }
                any || self.eachPart(id, 2)
            },
            _ => false,
        };
        self.borrowing.resize(self.types.list.length, UNKNOWN);
        self.borrowing[id as usize] = answer ? YES : NO;
        return answer;
    }

    // Types a compound type contains by value.
    function parts(self: &mut Compiler, id: u32): Vector<u32> {
        let parts = Vector<u32>.new();
        const kind = self.types.kind(id);
        if (kind == TypeKind.Struct) {
            for (const i of 0..self.fieldCount(id)) { parts.push(self.fieldType(id, i)); }
        } else if (kind == TypeKind.Enum) {
            for (const i of 0..self.fieldCount(id)) { parts.append(&self.payload(id, i)); }
        } else if (kind == TypeKind.Array || kind == TypeKind.Tuple) {
            parts = self.types.argumentList(id);
        }
        return parts;
    }

    // Test the parts of a compound type. Test 0 holds when every part is
    // copyable. Tests 1 and 2 hold when some part needs a drop or borrows.
    private function eachPart(self: &mut Compiler, id: u32, test: u32): bool {
        for (const part of self.parts(id).intoIterator()) {
            const answer = test == 0 ? !self.isCopyable(part) : test == 1 ? self.needsDrop(part) : self.holdsBorrow(part);
            if (answer) { return test != 0; }
        }
        return test == 0;
    }

    function dropMethod(self: &mut Compiler, id: u32): Method | null {
        const kind = self.types.kind(id);
        if (kind != TypeKind.Struct && kind != TypeKind.Enum) { return null; }
        return self.findMethod(id, DROP);
    }

    // Methods

    function findMethod(self: &mut Compiler, id: u32, name: u32): Method | null {
        const key = (id as u64) << 32 | name as u64;
        match (self.methods.get(key)) {
            Some(known) => { return known.clone(); },
            None => {},
        }
        const found = self.searchMethod(id, name);
        // Answers can be incomplete while a search for a type is running.
        if (self.searching.isEmpty()) { self.methods.set(key, found.clone()); }
        return found;
    }

    private function searchMethod(self: &mut Compiler, id: u32, name: u32): Method | null {
        const ty = self.types.get(id);
        if (ty.kind == TypeKind.Struct || ty.kind == TypeKind.Enum) {
            const info = self.ast.typeInfo(self.ast.get(ty.data));
            const node = self.namedMethod(info.methods, name);
            if (node != 0) { return Method { node: node, module: self.owner(ty.data), env: self.typeEnv(id) }; }
        }
        for (const i of 0..self.extensions.length) {
            const extension = self.extensions[i];
            const n = self.ast.get(extension);
            const node = self.namedMethod(n.c, name);
            if (node == 0) { continue; }
            const env = self.matchExtend(extension, id);
            if (env != null) { return Method { node: node, module: self.owner(extension), env: env! }; }
        }
        return self.defaultMethod(id, name);
    }

    // A method without arguments that views a value as `str` or a slice.
    function viewMethod(self: &mut Compiler, id: u32, name: u32): Method | null {
        const method = self.findMethod(id, name);
        if (method == null) { return null; }
        const n = self.ast.get(method!.node);
        return self.ast.count(n.c) == 1 && n.b == 0 ? method : null;
    }

    function namedMethod(self: &Compiler, methods: u32, name: u32): u32 {
        for (const i of 0..self.ast.count(methods)) {
            const method = self.ast.item(methods, i);
            if (self.ast.get(method).a == name) { return method; }
        }
        return 0;
    }

    // Find an interface method body for a type that implements the interface.
    private function defaultMethod(self: &mut Compiler, id: u32, name: u32): Method | null {
        const ty = self.types.get(id);
        if (ty.kind == TypeKind.Struct || ty.kind == TypeKind.Enum) {
            const info = self.ast.typeInfo(self.ast.get(ty.data));
            const found = self.defaultFrom(info.interfaces, self.owner(ty.data), self.typeEnv(id), id, name);
            if (found != null) { return found; }
        }
        for (const i of 0..self.extensions.length) {
            const extension = self.extensions[i];
            const n = self.ast.get(extension);
            if (n.d == 0) { continue; }
            const env = self.matchExtend(extension, id);
            if (env == null) { continue; }
            const found = self.defaultFrom(n.d, self.owner(extension), env!, id, name);
            if (found != null) { return found; }
        }
        return null;
    }

    private function defaultFrom(self: &mut Compiler, interfaces: u32, module: u32, env: Env, id: u32, name: u32): Method | null {
        for (const i of 0..self.ast.count(interfaces)) {
            const n = self.ast.get(self.ast.item(interfaces, i));
            const saved = self.enter(module, env.clone());
            const contract = self.namedEntity(n);
            const items = self.resolveList(n.c);
            self.leave(saved);
            if (contract == null) { continue; }
            const declaration = self.ast.get(contract!);
            if (declaration.kind != Kind.Interface) { continue; }
            const node = self.namedMethod(declaration.c, name);
            if (node == 0 || self.ast.functionInfo(self.ast.get(node)).body == 0) { continue; }
            let own = self.bindParams(declaration.b, &items);
            own.add(SELF_TYPE, id);
            return Method { node: node, module: self.owner(contract!), env: own };
        }
        return null;
    }

    // Bind the parameters of an extension to a type, or null when it does
    // not apply. Bounds are part of the match.
    function matchExtend(self: &mut Compiler, extension: u32, id: u32): Env | null {
        for (const entry of self.matching) {
            if (*entry == (extension, id)) { return null; }
        }
        self.matching.push((extension, id));
        const n = self.ast.get(extension);
        const target = self.ast.get(n.a);
        const saved = self.enter(self.owner(extension), Env.new());
        const env = self.matchTarget(target, n, id);
        self.leave(saved);
        const _ = self.matching.pop();
        return env;
    }

    private function matchTarget(self: &mut Compiler, target: Node, extension: Node, id: u32): Env | null {
        const ty = self.types.get(id);
        const params = extension.b;
        const blanket = target.kind == Kind.TypeName && self.isParam(params, target.b);
        const possible = blanket || match (target.kind) {
            TypeName => {
                const entity = self.namedEntity(target);
                if (entity != null) {
                    ty.data == entity! && (ty.kind == TypeKind.Struct || ty.kind == TypeKind.Enum)
                } else {
                    target.c == 0 && ty.count == 0 && self.text(target.b) == PRIMITIVES[(id as usize).min(PRIMITIVES.length - 1)].0
                }
            },
            TypeReference => ty.kind == TypeKind.Reference && ty.data == target.b,
            TypePointer => ty.kind == TypeKind.Pointer && ty.data == target.b,
            TypeSlice => ty.kind == TypeKind.Slice && ty.data == target.b,
            TypeArray => ty.kind == TypeKind.Array,
            TypeTuple => ty.kind == TypeKind.Tuple && ty.count == self.ast.count(target.a),
            TypeOption => self.isOption(id),
            _ => false,
        };
        if (!possible) { return null; }
        let env = Env.new();
        self.unify(extension.a, id, params, &mut env);
        self.inferBounds(params, &mut env);
        for (const i of 0..self.ast.count(params)) {
            if (env.get(self.ast.get(self.ast.item(params, i)).a) == null) { return null; }
        }
        for (const i of 0..self.ast.count(params)) {
            const param = self.ast.get(self.ast.item(params, i));
            const bound = env.get(param.a);
            for (const b of 0..self.ast.count(param.b)) {
                self.frame.env = env.clone();
                if (!self.conforms(bound!, self.ast.item(param.b, b))) {
                    self.failedBound = Some((bound!, self.ast.item(param.b, b)));
                    return null;
                }
            }
        }
        self.frame.env = env.clone();
        const isOpen = target.kind == Kind.TypeArray && self.ast.get(target.b).a == UNDERSCORE;
        if (!blanket && !isOpen && self.resolve(extension.a) != id) { return null; }
        env.add(SELF_TYPE, id);
        return env;
    }

    // Bind parameters that only appear in bounds, such as T in
    // `<I extends Iterator<T>, T>`, by the interfaces of the others.
    function inferBounds(self: &mut Compiler, params: u32, env: &mut Env): void {
        for (const i of 0..self.ast.count(params)) {
            const param = self.ast.get(self.ast.item(params, i));
            const type = env.get(param.a);
            if (type == null) { continue; }
            for (const b of 0..self.ast.count(param.b)) {
                const bound = self.ast.get(self.ast.item(param.b, b));
                if (self.allResolvable(bound.c, params, env)) { continue; }
                const contract = self.namedEntity(bound);
                if (contract == null) { continue; }
                const items = self.interfaceItems(type!, contract!);
                if (items == null) { continue; }
                for (const k of 0..self.ast.count(bound.c).min(items!.length as u32)) {
                    self.unify(self.ast.item(bound.c, k), items![k as usize], params, env);
                }
            }
        }
    }

    // The type arguments with which a type implements an interface.
    private function interfaceItems(self: &mut Compiler, id: u32, contract: u32): Vector<u32> | null {
        const ty = self.types.get(id);
        if (ty.kind == TypeKind.Reference) { return self.interfaceItems(self.types.argument(id, 0), contract); }
        if (ty.kind == TypeKind.Dyn) { return ty.data == contract ? Some(self.types.argumentList(id)) : null; }
        if (self.ast.get(contract).a == SIMD && self.isMarker(contract)) {
            return ty.kind == TypeKind.Simd ? Some(self.types.argumentList(id)) : null;
        }
        if (ty.kind == TypeKind.Struct || ty.kind == TypeKind.Enum) {
            const info = self.ast.typeInfo(self.ast.get(ty.data));
            const found = self.listedItems(info.interfaces, self.owner(ty.data), self.typeEnv(id), contract);
            if (found != null) { return found; }
        }
        // Whether an extension applies can depend on the same question.
        for (const entry of &self.searching) { if (entry.0 == id && entry.1 == contract) { return null; } }
        self.searching.push((id, contract));
        let result: Vector<u32> | null = null;
        for (const i of 0..self.extensions.length) {
            const extension = self.extensions[i];
            const interfaces = self.ast.get(extension).d;
            if (interfaces == 0) { continue; }
            const env = self.matchExtend(extension, id);
            if (env == null) { continue; }
            result = self.listedItems(interfaces, self.owner(extension), env!, contract);
            if (result.isSome()) { break; }
        }
        const _ = self.searching.pop();
        return result;
    }

    private function listedItems(self: &mut Compiler, interfaces: u32, module: u32, env: Env, contract: u32): Vector<u32> | null {
        const saved = self.enter(module, env);
        let found: Vector<u32> | null = null;
        for (const i of 0..self.ast.count(interfaces)) {
            const n = self.ast.get(self.ast.item(interfaces, i));
            const entity = self.namedEntity(n);
            if (found == null && entity != null && entity! == contract) { found = self.resolveList(n.c); }
        }
        self.leave(saved);
        return found;
    }

    function isParam(self: &Compiler, params: u32, name: u32): bool {
        for (const i of 0..self.ast.count(params)) {
            if (self.ast.get(self.ast.item(params, i)).a == name) { return true; }
        }
        return false;
    }

    // Whether a type implements an interface named in the current scope.
    function conforms(self: &mut Compiler, id: u32, interfaceNode: u32): bool {
        if (id == ERROR) { return true; }
        const n = self.ast.get(interfaceNode);
        const entity = self.namedEntity(n);
        if (entity == null) {
            const word = self.text(n.b).toString();
            if (!self.missingImport(interfaceNode, &word, "interface")) { self.errorAt(interfaceNode, `unknown interface '${word}'`); }
            return true;
        }
        const items = self.resolveList(n.c);
        return self.implementsInterface(id, entity!, &items);
    }

    // Whether the core library declares an interface, so that its name can
    // stand for a property the compiler knows.
    private function isMarker(self: &Compiler, contract: u32): bool {
        return self.owner(contract) == self.owner(self.preludeType(COPY));
    }

    // Whether a type stands for any other one, see `checkGenerics`.
    function isStandIn(self: &Compiler, id: u32): bool {
        if (self.standIns.isEmpty() || self.types.kind(id) != TypeKind.Struct) { return false; }
        return self.text(self.ast.get(self.types.get(id).data).a).startsWith(DOUBTFUL);
    }

    function implementsInterface(self: &mut Compiler, id: u32, contract: u32, items: []u32): bool {
        const name = self.ast.get(contract).a;
        if (self.types.kind(id) == TypeKind.Open || self.isStandIn(id)) { return true; }
        if (self.isMarker(contract)) {
            if (name == SIMD) {
                return self.types.kind(id) == TypeKind.Simd && (items.length == 0 || self.types.argument(id, 0) == items[0]);
            }
            if (name == INTEGER) { return self.types.isInteger(id); }
            if (name == FLOAT) { return self.types.isFloat(id); }
            if (name == COPY) { return self.isCopyable(id); }
            // Numbers have operators without methods.
            if (name >= ADD && name <= SCALE && (self.types.isInteger(id) || self.types.isFloat(id))) {
                return name == NEGATE ? self.types.isFloat(id) || self.types.isSigned(id) : name != SCALE || items == [id];
            }
            if (name == CLONE_INTERFACE && self.isCopyable(id)) { return true; }
            if (name == THREAD_SAFE) { return self.isThreadSafe(id); }
        }
        return self.declares(id, contract, items);
    }

    // Whether other threads can use a value. Raw pointers cannot vouch for
    // their target, so types that hold them need an `unsafe extend`.
    function isThreadSafe(self: &mut Compiler, id: u32): bool {
        self.shareable.resize(self.types.list.length, UNKNOWN);
        const known = self.shareable[id as usize];
        if (known != UNKNOWN) { return known == YES; }
        self.shareable[id as usize] = YES;
        const ty = self.types.get(id);
        let answer = true;
        match (ty.kind) {
            Pointer | Dyn => { answer = false; },
            Function => { answer = (ty.data & SHAREABLE) != 0; },
            Struct | Enum | Array | Tuple | Reference | Slice => {
                const isNamed = ty.kind == TypeKind.Struct || ty.kind == TypeKind.Enum;
                if (!isNamed || !self.declares(id, self.preludeType(THREAD_SAFE), [])) {
                    const isView = ty.kind == TypeKind.Reference || ty.kind == TypeKind.Slice;
                    const inner = isView ? self.types.argumentList(id) : self.parts(id);
                    for (const part of &inner) { if (!self.isThreadSafe(*part)) { answer = false; } }
                }
            },
            _ => {},
        }
        self.shareable.resize(self.types.list.length, UNKNOWN);
        self.shareable[id as usize] = answer ? YES : NO;
        return answer;
    }

    // Whether safe code can use a constant of a type from every thread. Raw
    // pointers need `unsafe` anyway, and what functions and interface values
    // refer to in a constant is a constant that was checked on its own.
    function canBeGlobal(self: &mut Compiler, id: u32, seen: &mut Vector<u32>): bool {
        if (self.isThreadSafe(id) || seen.contains(&id)) { return true; }
        seen.push(id);
        const ty = self.types.get(id);
        return match (ty.kind) {
            Pointer | Dyn => true,
            Function => !self.types.isOwnedFunction(id),
            Struct | Enum => {
                for (const part of &self.parts(id)) {
                    if (self.types.kind(*part) == TypeKind.Pointer || !self.canBeGlobal(*part, seen)) { return false; }
                }
                true
            },
            Array | Tuple | Reference | Slice => {
                const isView = ty.kind == TypeKind.Reference || ty.kind == TypeKind.Slice;
                const inner = isView ? self.types.argumentList(id) : self.parts(id);
                for (const part of &inner) { if (!self.canBeGlobal(*part, seen)) { return false; } }
                true
            },
            _ => true,
        };
    }

    private function declares(self: &mut Compiler, id: u32, contract: u32, items: []u32): bool {
        const ty = self.types.get(id);
        if (ty.kind == TypeKind.Reference) {
            return self.implementsInterface(self.types.argument(id, 0), contract, items);
        }
        if (ty.kind == TypeKind.Dyn) { return ty.data == contract; }
        if (ty.kind == TypeKind.Struct || ty.kind == TypeKind.Enum) {
            const info = self.ast.typeInfo(self.ast.get(ty.data));
            if (self.lists(info.interfaces, self.owner(ty.data), self.typeEnv(id), contract, items)) { return true; }
        }
        for (const i of 0..self.extensions.length) {
            const extension = self.extensions[i];
            const n = self.ast.get(extension);
            // The bounds of an extension can depend on the question asked
            // here, so only extensions for this interface are compared.
            if (n.d == 0 || !self.names(n.d, self.owner(extension), contract)) { continue; }
            const env = self.matchExtend(extension, id);
            if (env != null && self.lists(n.d, self.owner(extension), env!, contract, items)) { return true; }
        }
        // Mutable slices can do everything shared slices can.
        if (ty.kind == TypeKind.Slice && ty.data == 1) {
            const shared = self.types.slice(self.types.argument(id, 0), false);
            return self.implementsInterface(shared, contract, items);
        }
        return false;
    }

    // Whether a list of interfaces contains one, with any arguments.
    private function names(self: &mut Compiler, interfaces: u32, module: u32, contract: u32): bool {
        const saved = self.enter(module, Env.new());
        let found = false;
        for (const i of 0..self.ast.count(interfaces)) {
            const n = self.ast.get(self.ast.item(interfaces, i));
            const entity = self.namedEntity(n);
            found = found || entity != null && entity! == contract;
        }
        self.leave(saved);
        return found;
    }

    private function lists(self: &mut Compiler, interfaces: u32, module: u32, env: Env, contract: u32, items: []u32): bool {
        const saved = self.enter(module, env);
        let found = false;
        for (const i of 0..self.ast.count(interfaces)) {
            const n = self.ast.get(self.ast.item(interfaces, i));
            const entity = self.namedEntity(n);
            if (entity == null || entity! != contract) { continue; }
            const own = self.resolveList(n.c);
            if (own.asSlice().equals(&items)) { found = true; }
        }
        self.leave(saved);
        return found;
    }

    // Bind type parameters by comparing a type expression in the current
    // scope with an actual type. Mismatches surface when types are checked.
    function unify(self: &mut Compiler, node: u32, actual: u32, params: u32, env: &mut Env): void {
        const n = self.ast.get(node);
        const ty = self.types.get(actual);
        match (n.kind) {
            TypeName => {
                if (n.a == 0 && self.isParam(params, n.b)) {
                    if (env.get(n.b) == null && actual != ANY && actual != ERROR && actual != NULL && actual != NEVER) {
                        env.add(n.b, actual);
                    }
                    return;
                }
                const entity = self.namedEntity(n);
                if (entity == null) {
                    const isVector = n.a == 0 && n.b == SIMD_TYPE && ty.kind == TypeKind.Simd && self.ast.count(n.c) == 2;
                    if (isVector) {
                        self.unify(self.ast.item(n.c, 0), self.types.argument(actual, 0), params, env);
                        self.unify(self.ast.item(n.c, 1), self.numberType(ty.data), params, env);
                    }
                    return;
                }
                const declaration = self.ast.get(entity!);
                if (declaration.kind == Kind.Alias) {
                    // Bind the parameters of the alias first.
                    let own = Env.new();
                    const saved = self.enter(self.owner(entity!), Env.new());
                    self.unify(declaration.c, actual, declaration.b, &mut own);
                    self.leave(saved);
                    for (const i of 0..self.ast.count(n.c).min(self.ast.count(declaration.b))) {
                        const found = own.get(self.ast.get(self.ast.item(declaration.b, i)).a);
                        if (found != null) { self.unify(self.ast.item(n.c, i), found!, params, env); }
                    }
                    return;
                }
                if (ty.kind == TypeKind.Struct || ty.kind == TypeKind.Enum) {
                    if (ty.data != entity!) { return; }
                    for (const i of 0..self.ast.count(n.c)) {
                        if (i < ty.count) { self.unify(self.ast.item(n.c, i), self.types.argument(actual, i), params, env); }
                    }
                } else if (ty.kind == TypeKind.Reference) {
                    self.unify(node, self.types.argument(actual, 0), params, env);
                }
            },
            TypeReference | TypePointer => {
                if (ty.kind == TypeKind.Reference || ty.kind == TypeKind.Pointer) {
                    self.unify(n.a, self.types.argument(actual, 0), params, env);
                }
            },
            TypeArray => {
                if (ty.kind == TypeKind.Array) {
                    self.unify(n.a, self.types.argument(actual, 0), params, env);
                    self.unify(n.b, self.numberType(ty.data), params, env);
                }
            },
            Name => {
                if (self.isParam(params, n.a) && env.get(n.a) == null && actual != ERROR) { env.add(n.a, actual); }
            },
            TypeSlice => {
                if (ty.kind == TypeKind.Slice || ty.kind == TypeKind.Array) {
                    self.unify(n.a, self.types.argument(actual, 0), params, env);
                } else if (ty.kind == TypeKind.Reference) {
                    self.unify(node, self.types.argument(actual, 0), params, env);
                } else if (ty.kind == TypeKind.Struct && ty.count > 0) {
                    self.unify(n.a, self.types.argument(actual, 0), params, env);
                }
            },
            TypeOption => {
                const inner = self.isOption(actual) ? self.types.argument(actual, 0) : actual;
                self.unify(n.a, inner, params, env);
            },
            TypeTuple => {
                if (ty.kind == TypeKind.Tuple) {
                    for (const i of 0..self.ast.count(n.a).min(ty.count)) {
                        self.unify(self.ast.item(n.a, i), self.types.argument(actual, i), params, env);
                    }
                }
            },
            TypeFunction => {
                if (ty.kind == TypeKind.Function || ty.kind == TypeKind.ForeignFunction) {
                    for (const i of 0..self.ast.count(n.a).min(ty.count - 1)) {
                        self.unify(self.ast.item(n.a, i), self.types.argument(actual, i), params, env);
                    }
                    self.unify(n.b, self.types.argument(actual, ty.count - 1), params, env);
                }
            },
            _ => {},
        }
    }

    // Whether a type expression only uses parameters that are already bound.
    function isResolvable(self: &Compiler, node: u32, params: u32, env: &Env): bool {
        const n = self.ast.get(node);
        return match (n.kind) {
            TypeName => {
                if (n.a == 0 && self.isParam(params, n.b)) { return env.get(n.b) != null; }
                self.allResolvable(n.c, params, env)
            },
            // Numbers in the length of an array or in type arguments.
            Name => !self.isParam(params, n.a) || env.get(n.a) != null,
            TypeArray | Binary => self.isResolvable(n.a, params, env) && self.isResolvable(n.b, params, env),
            Unary | Cast | TypeReference | TypePointer | TypeSlice | TypeOption | TypeDyn => self.isResolvable(n.a, params, env),
            TypeTuple => self.allResolvable(n.a, params, env),
            TypeFunction => self.allResolvable(n.a, params, env) && self.isResolvable(n.b, params, env),
            _ => true,
        };
    }

    function allResolvable(self: &Compiler, list: u32, params: u32, env: &Env): bool {
        for (const i of 0..self.ast.count(list)) {
            if (!self.isResolvable(self.ast.item(list, i), params, env)) { return false; }
        }
        return true;
    }

    // Constants

    // Evaluate a constant integer to two's complement bits.
    function constantInteger(self: &mut Compiler, node: u32): u64 | null {
        const n = self.ast.get(node);
        match (n.kind) {
            Int => { return n.a as u64 | (n.b as u64 << 32); },
            Cast => { return self.constantInteger(n.a); },
            Unary => {
                const value = self.constantInteger(n.a);
                if (value == null) { return null; }
                if (n.b == Tok.Minus as u32) { return wrappingSub<u64>(0, value!); }
                return n.b == Tok.Tilde as u32 ? Some(~value!) : null;
            },
            Name | TypeName => {
                // Type arguments can name a constant.
                if (n.kind == Kind.TypeName && self.ast.count(n.c) > 0) { return null; }
                const name = n.kind == Kind.Name ? n.a : n.b;
                let entity: Entity | null = null;
                if (n.kind == Kind.TypeName && n.a != 0) {
                    const space = self.lookup(n.a);
                    if (space == null || space!.kind != EntityKind.Module) { return null; }
                    entity = self.exported(space!.id, name);
                } else {
                    const bound = self.frame.env.get(name);
                    if (bound != null) {
                        const type = self.types.get(bound!);
                        return type.kind == TypeKind.Number ? Some(type.data as u64) : null;
                    }
                    entity = self.lookup(name);
                }
                if (entity == null || entity!.kind != EntityKind.Global) { return null; }
                const global = self.ast.get(entity!.id);
                if ((global.d & MUTABLE) != 0) { return null; }
                const saved = self.enter(self.owner(entity!.id), Env.new());
                const value = self.constantInteger(global.c);
                self.leave(saved);
                return value;
            },
            Binary => {
                const left = self.constantInteger(n.a);
                const right = self.constantInteger(n.b);
                if (left == null || right == null) { return null; }
                if (n.c == Tok.Plus as u32) { return left!.checkedAdd(right!); }
                if (n.c == Tok.Minus as u32) { return left!.checkedSub(right!); }
                if (n.c == Tok.Star as u32) { return left!.checkedMul(right!); }
                if (n.c == Tok.Slash as u32) { return right! == 0 ? null : Some(left! / right!); }
                if (n.c == Tok.Percent as u32) { return right! == 0 ? null : Some(left! % right!); }
                if (n.c == Tok.LessLess as u32) { return right! < 64 ? Some(left! << right!) : null; }
                if (n.c == Tok.GreaterGreater as u32) { return right! < 64 ? Some(left! >> right!) : null; }
                if (n.c == Tok.Pipe as u32) { return left! | right!; }
                if (n.c == Tok.Amp as u32) { return left! & right!; }
                if (n.c == Tok.Caret as u32) { return left! ^ right!; }
                return null;
            },
            Comptime => { return self.comptimeInteger(node); },
            _ => { return null; },
        }
    }
}

import { replace } from "std/memory";
import { wrappingSub } from "std/core/intrinsics";
