// Lowering of calls, closures, and dynamic dispatch.
import { ASYNC, EXTERN_C, INTRINSIC, KERNEL, Kind, Node, PRIVATE, UNSAFE, VARIADIC } from "./ast.dm";
import {
    Capture, Binding, Compiler, Entity, EntityKind, Env, Frame, Instance, InstanceKind, Method, MethodTable, NO_METHOD, Unsolved, plural,
} from "./compiler.dm";
import { Value, nothing } from "./lower.dm";
import { Diagnostic } from "./source.dm";
import { Tok } from "./lexer.dm";
import { Op, OperandKind, Projection } from "./mir.dm";
import { AS_MUT_SLICE, AS_SLICE, AS_STR, CLONE, DISPLAY, EMPTY, ERR, FIELD, FORMAT, GET, GET_MUT, HOLDER, NONE, OK, RESULT, SELF, SELF_TYPE, SOME } from "./symbols.dm";
import { ANY, BOOL, ERROR, I64, NEVER, NULL, ONCE, OWNED, SHAREABLE, STR, TypeKind, U8, USIZE, VOID } from "./types.dm";
import { bitCast } from "std/core/intrinsics";
import { replace } from "std/memory";

// How deeply types can be nested in the types a generic function is used with.
const MAX_NESTING: u32 = 100;

extend Compiler {
    function call(self: &mut Compiler, node: u32, n: Node, want: u32): Value {
        const callee = self.ast.get(n.a);
        const items = self.ast.itemsOf(n.b);
        const types = self.resolveList(n.c);
        if (callee.kind == Kind.Name && self.findBinding(callee.a) == null) {
            const entity = self.lookup(callee.a);
            if (entity != null && entity!.kind == EntityKind.Function) {
                return self.invoke(node, self.freeFunction(entity!.id), null, &items, &types, want);
            }
            if (entity == null || entity!.kind == EntityKind.Type) {
                const variant = self.bareVariant(node, callee.a, n.b, want);
                if (variant != null) { return variant!; }
            }
        }
        if (callee.kind == Kind.Member) {
            const space = self.moduleNamed(callee.a);
            if (space != null) {
                const entity = self.exported(space!, callee.b);
                if (entity != null && entity!.kind == EntityKind.Function) {
                    return self.invoke(node, self.freeFunction(entity!.id), null, &items, &types, want);
                }
            } else {
                const started = self.dispatch(node, callee, &items, &types);
                if (started != null) { return started!; }
                const owner = self.staticType(callee.a, types.length > 0 ? ANY : want);
                if (owner != null) { return self.staticCall(node, n, callee, owner!, &items, &types, want); }
                return self.memberCall(node, callee, &items, &types, want);
            }
        }
        if (callee.kind == Kind.Name && self.isMethodCall(node, callee, items)) { return nothing(ERROR); }
        self.takesByte = callee.kind == Kind.Name && items.length == 1 && self.findBinding(callee.a) == null && self.lookup(callee.a) == null
            && self.types.stripReferences(self.typeOf(items[0], ANY)) == U8;
        const value = self.raw(n.a, ANY);
        self.takesByte = false;
        return self.callValue(node, value, &items);
    }

    function freeFunction(self: &Compiler, id: u32): Method {
        return Method { node: id, module: self.owner(id), env: Env.new() };
    }

    // `Type.function(...)` or `Enum.Variant(...)`
    private function staticCall(
        self: &mut Compiler, node: u32, n: Node, callee: Node, owner: u32, items: []u32, types: []u32, want: u32,
    ): Value {
        let type = owner;
        if (type == ERROR) {
            // The type arguments were left open. Infer them from the call.
            const inner = self.openType(callee.a);
            if (inner == null) { return nothing(ERROR); }
            const declaration = self.ast.get(inner!);
            const variants = declaration.kind == Kind.Enum ? declaration.c : 0;
            if (self.namedMethod(variants, callee.b) != 0) {
                self.errorAt(node, `the type arguments of '${self.text(declaration.a)}' cannot be inferred here`);
                return nothing(ERROR);
            }
            const method = self.namedMethod(self.ast.typeInfo(declaration).methods, callee.b);
            const extension = method == 0 ? self.extensionWith(inner!, callee.b) : 0;
            if (extension != 0) {
                const place = self.ast.get(extension);
                const found = Method { node: self.namedMethod(place.c, callee.b), module: self.owner(extension), env: Env.new() };
                return self.invokeGeneric(node, found, place.b, inner!, extension, items, types, want);
            }
            if (method == 0) {
                self.unknownFunction(node, ERROR, inner!, callee.b, "function");
                return nothing(ERROR);
            }
            const found = Method { node: method, module: self.owner(inner!), env: Env.new() };
            return self.invokeGeneric(node, found, declaration.b, inner!, 0, items, types, want);
        }
        if (self.findVariant(type, callee.b) != null) { return self.construct(node, type, callee.b, n.b); }
        const method = self.findMethod(type, callee.b);
        if (method == null) {
            const ty = self.types.get(type);
            const declaration = ty.kind == TypeKind.Struct || ty.kind == TypeKind.Enum ? ty.data : 0;
            self.unknownFunction(node, type, declaration, callee.b, "function");
            return nothing(ERROR);
        }
        return self.invoke(node, method!, null, items, types, want);
    }

    // The extension of a generic type that has a function.
    private function extensionWith(self: &mut Compiler, declaration: u32, name: u32): u32 {
        for (const i of 0..self.extensions.length) {
            const extension = self.extensions[i];
            if (self.namedMethod(self.ast.get(extension).c, name) != 0 && self.extends(extension, declaration)) { return extension; }
        }
        return 0;
    }

    // Whether an extension is for a declared type, with any type arguments.
    function extends(self: &mut Compiler, extension: u32, declaration: u32): bool {
        const target = self.ast.get(self.ast.get(extension).a);
        if (target.kind != Kind.TypeName) { return false; }
        const saved = self.enter(self.owner(extension), Env.new());
        const entity = self.namedEntity(target);
        self.leave(saved);
        return entity == declaration;
    }

    private function openType(self: &mut Compiler, node: u32): u32 | null {
        const n = self.ast.get(node);
        if (n.kind == Kind.Name) { return self.lookup(n.a).map((entity) => entity.id); }
        if (n.kind == Kind.Member) {
            const space = self.moduleNamed(n.a);
            if (space != null) { return self.exported(space!, n.b).map((entity) => entity.id); }
        }
        return null;
    }

    private function memberCall(self: &mut Compiler, node: u32, callee: Node, items: []u32, types: []u32, want: u32): Value {
        const state = self.snapshot();
        const loans = self.loans;
        const held = self.insideReceiver(node, callee.b, want);
        const before = self.takeInside(callee.a, held.type, held.other);
        const base = self.placeOf(callee.a, false, ANY);
        self.inside = before;
        if (base.type == ERROR) {
            // The arguments can have mistakes of their own.
            if (self.blameArguments(callee.a, items)) { return base; }
            for (const item of items) {
                const kind = self.ast.get(*item).kind;
                const needsNothing = kind == Kind.Name || kind == Kind.Template || kind == Kind.Binary || kind == Kind.Index;
                if (needsNothing) { const _ = self.raw(*item, ANY); }
            }
            return base;
        }
        if (base.type == NEVER) { return base; }
        if ((self.hasIndex(callee.a) || self.loans != loans) && self.changesValue(base.type, callee.b)) {
            self.rollback(state);
            const exclusive = self.placeOf(callee.a, true, ANY);
            return self.methodCall(node, exclusive, callee.b, items, types, want);
        }
        return self.methodCall(node, base, callee.b, items, types, want);
    }

    private function changesValue(self: &mut Compiler, base: u32, name: u32): bool {
        return self.takesMutable(base, name) || self.takesMutableSlice(self.types.stripReferences(base), name);
    }

    // Whether a method call changes its receiver.
    private function takesMutable(self: &mut Compiler, base: u32, name: u32): bool {
        const type = self.types.stripReferences(base);
        const method = self.findMethod(type, name);
        if (method == null) {
            const held = self.heldBy(type);
            if (held != ERROR) { return self.changesValue(held, name); }
            if (self.types.kind(type) == TypeKind.Dyn) {
                const declared = self.namedMethod(self.ast.get(self.types.get(type).data).c, name);
                return declared != 0 && self.changesReceiver(declared);
            }
            // Part of a slice can be changed when the whole can.
            const isShared = self.types.kind(type) == TypeKind.Slice && !self.types.isMutable(type);
            return isShared && self.findMethod(self.types.slice(self.types.argument(type, 0), true), name) != null;
        }
        return self.changesReceiver(method!.node);
    }

    private function changesReceiver(self: &Compiler, method: u32): bool {
        const params = self.ast.get(method).c;
        if (self.ast.count(params) == 0) { return false; }
        const first = self.ast.get(self.ast.get(self.ast.item(params, 0)).b);
        return first.kind == Kind.TypeReference && first.b == 1;
    }

    function methodCall(self: &mut Compiler, node: u32, base: Value, name: u32, items: []u32, types: []u32, want: u32): Value {
        let value = base;
        while (true) {
            const kind = self.types.kind(value.type);
            const isInner = kind == TypeKind.Reference && self.borrowsSelf(self.types.argument(value.type, 0), name);
            const method = isInner ? null : self.findMethod(value.type, name);
            if (method != null) { return self.invoke(node, method!, Some(value), items, types, want); }
            if (kind == TypeKind.Dyn) { return self.dynamicCall(node, value, name, items); }
            if (kind != TypeKind.Reference) { break; }
            value = self.dereference(value, node);
        }
        if (value.type == ERROR || value.type == NEVER) { return value; }
        // A field can hold a function. Private fields of other files are not worth a mention.
        const held = self.types.kind(value.type) == TypeKind.Struct ? self.findField(value.type, name) : null;
        const isHidden = held != null && (held!.flags & PRIVATE) != 0 && self.owner(self.types.get(value.type).data) != self.frame.module;
        if (held != null && !isHidden) {
            const callee = self.field(node, value, name, false);
            return self.callValue(node, callee, items);
        }
        const mutable = self.takesMutableSlice(value.type, name);
        const kind = self.types.kind(value.type);
        const viewable = kind == TypeKind.Array || kind == TypeKind.Struct || kind == TypeKind.Slice;
        if (viewable) {
            const slice = self.viewSlice(node, value, mutable);
            if (slice != null) {
                if (slice!.type == ERROR) { return nothing(ERROR); }
                const method = self.findMethod(slice!.type, name);
                if (method != null) { return self.invoke(node, method!, slice, items, types, want); }
            }
        }
        if (value.type != STR) {
            const method = self.findMethod(STR, name);
            const text = method == null ? null : self.textOf(value, node);
            if (text != null) { return self.invoke(node, method!, text, items, types, want); }
        }
        // What is copied anyway needs no method for that.
        if (name == CLONE && items.length == 0 && self.isCopyable(value.type)) {
            return self.duplicate(self.placeValue(self.materialize(value, node)), node);
        }
        // Who copies a holder means the holder.
        const held = name == CLONE ? ERROR : self.heldBy(value.type);
        const direct = held == ERROR ? null : self.findMethod(held, name);
        if (direct != null && self.ast.count(self.ast.get(direct!.node).c) > 0) {
            // The arguments can use the holder before it lends its value.
            return self.invoke(node, direct!, Some(value), items, types, want);
        }
        const lent = held == ERROR ? null : self.lend(node, value, self.takesMutable(value.type, name));
        if (lent != null) { return self.methodCall(node, lent!, name, items, types, want); }
        self.unknownMethod(node, value.type, name);
        return nothing(ERROR);
    }

    // Whether a type has a method that only borrows its value. A reference to
    // such a value is all that it needs.
    private function borrowsSelf(self: &mut Compiler, type: u32, name: u32): bool {
        const ty = self.types.get(type);
        const isDyn = ty.kind == TypeKind.Dyn;
        const found = isDyn ? self.namedMethod(self.ast.get(ty.data).c, name) : (self.findMethod(type, name) ?? return false).node;
        if (isDyn && (found == 0 || !self.isDispatchable(self.ast.get(found)))) { return false; }
        const params = self.ast.get(found).c;
        return self.ast.count(params) > 0 && self.ast.get(self.ast.get(self.ast.item(params, 0)).b).kind == Kind.TypeReference;
    }

    // A mistake in an argument can be the reason why the type of a variable was
    // not found, as in `list.push(missing)`. Then only the mistake counts.
    private function blameArguments(self: &mut Compiler, base: u32, items: []u32): bool {
        const n = self.ast.get(base);
        if (self.unsolved.isEmpty() || self.frame.trial || n.kind != Kind.Name) { return false; }
        const start = self.ast.get(self.declarationOf(n.a)).start;
        const index = self.unsolved.findIndex((item) => item.variable == start) ?? return false;
        for (const item of items) {
            const kind = self.ast.get(*item).kind;
            if (kind == Kind.Closure || kind == Kind.Null || kind == Kind.Array) { continue; }
            if (self.raw(*item, ANY).type == ERROR) { self.unsolved[index].isExcused = true; }
        }
        return true;
    }

    // Remove the messages about types that were not found because of another
    // mistake.
    private function dropExcused(self: &mut Compiler, first: usize): void {
        let kept = Vector<Diagnostic>.new();
        while (self.sources.diagnostics.length > first) {
            const item = self.sources.diagnostics.pop()!;
            if (self.unsolved.some((it) => it.isExcused && it.start == item.start) && item.message.contains("cannot be inferred here")) {
                self.sources.errors -= 1;
            } else {
                kept.push(item);
            }
        }
        while (kept.pop() is Some(item)) { self.sources.diagnostics.push(item); }
        self.unsolved.clear();
    }

    // The type of the value that a holder such as `Box` lends, or ERROR.
    function heldBy(self: &mut Compiler, type: u32): u32 {
        const held = self.directlyHeld(type);
        // Holders that hold each other would never end.
        let inner = held;
        for (const _ of 0..16) {
            if (inner == ERROR) { return held; }
            inner = self.directlyHeld(inner);
        }
        return ERROR;
    }

    private function directlyHeld(self: &mut Compiler, type: u32): u32 {
        if (self.types.kind(type) != TypeKind.Struct) { return ERROR; }
        const lent = self.lentBy(type, GET);
        if (self.types.kind(lent) != TypeKind.Reference) { return ERROR; }
        const held = self.types.argument(lent, 0);
        return self.implementsInterface(type, self.preludeType(HOLDER), [held]) ? held : ERROR;
    }

    // The value of a holder, or null for other types. Holders that never lend
    // it for changes, such as `Rc`, lend it for reading.
    function lend(self: &mut Compiler, node: u32, value: Value, exclusive: bool): Value | null {
        const type = self.types.stripReferences(value.type);
        const held = self.heldBy(type);
        if (held == ERROR) { return null; }
        self.loans += 1;
        const canChange = exclusive && self.lentBy(type, GET_MUT) == self.types.reference(held, true);
        const method = self.findMethod(type, canChange ? GET_MUT : GET);
        const lent = self.callMethod(node, method!, self.follow(value, node));
        if (!exclusive || canChange || lent.type == ERROR) { return lent; }
        // An attempt to change the value explains why that fails.
        const place = self.materialize(lent, node);
        self.frame.readers.set(self.frame.body.place(place).local, type);
        return self.placeValue(place);
    }

    // The element type of values that can be viewed as slices.
    function elementOf(self: &mut Compiler, type: u32): u32 {
        const kind = self.types.kind(type);
        if (kind == TypeKind.Array || kind == TypeKind.Slice) { return self.types.argument(type, 0); }
        const method = self.viewMethod(type, AS_SLICE);
        if (method == null) { return ERROR; }
        const saved = self.enter(method!.module, method!.env.clone());
        const result = self.resolve(self.ast.functionInfo(self.ast.get(method!.node)).result);
        self.leave(saved);
        return self.types.kind(result) == TypeKind.Slice ? self.types.argument(result, 0) : ERROR;
    }

    // Whether only mutable slices of a container provide a method.
    private function takesMutableSlice(self: &mut Compiler, type: u32, name: u32): bool {
        const kind = self.types.kind(type);
        if (kind != TypeKind.Array && kind != TypeKind.Slice && kind != TypeKind.Struct) { return false; }
        const element = self.elementOf(type);
        if (element == ERROR) { return false; }
        const shared = self.types.slice(element, false);
        if (self.findMethod(shared, name) != null) { return false; }
        const exclusive = self.types.slice(element, true);
        return self.findMethod(exclusive, name) != null;
    }

    function viewSlice(self: &mut Compiler, node: u32, value: Value, exclusive: bool): Value | null {
        const kind = self.types.kind(value.type);
        if (kind == TypeKind.Slice) {
            if (exclusive || !self.types.isMutable(value.type)) { return value; }
            return self.retype(value, self.types.slice(self.types.argument(value.type, 0), false), node);
        }
        if (!exclusive) { return self.sliceOf(value, false, node); }
        // A borrow that leads to no slice would keep others from the value.
        const isNominal = kind == TypeKind.Struct || kind == TypeKind.Enum;
        if (isNominal && self.findMethod(value.type, AS_MUT_SLICE) == null) { return null; }
        const place = self.materialize(value, node);
        if (!self.requireMutable(place, node)) { return nothing(ERROR); }
        return self.sliceOf(self.borrow(place, true, node), true, node);
    }

    // Call a method through a method table.
    private function dynamicCall(self: &mut Compiler, node: u32, value: Value, name: u32, items: []u32): Value {
        const ty = self.types.get(value.type);
        const interface_ = self.ast.get(ty.data);
        let slot: u32 = 0;
        while (slot < self.ast.count(interface_.c)) {
            if (self.ast.get(self.ast.item(interface_.c, slot)).a == name) { break; }
            slot += 1;
        }
        if (slot == self.ast.count(interface_.c)) {
            self.errorAt(node, `${self.describe(value.type)} has no method '${self.text(name)}'`);
            return nothing(ERROR);
        }
        const id = self.ast.item(interface_.c, slot);
        const method = self.ast.get(id);
        if (!self.isDispatchable(method)) {
            self.errorAt(node, `method '${self.text(name)}' cannot be called through 'dyn'`);
            return nothing(ERROR);
        }
        const info = self.ast.functionInfo(method);
        const count = self.ast.count(method.c);
        if (count == 0 || count as usize != items.length + 1) {
            self.errorAt(node, `'${self.text(name)}' expects ${plural(count.max(1) - 1, "argument")}, found ${items.length}`);
            return nothing(ERROR);
        }
        const receiver = self.ast.get(self.ast.get(self.ast.item(method.c, 0)).b);
        const place = value.place;
        if (receiver.b == 1 && !self.requireMutable(place, node)) { return nothing(ERROR); }
        const pointer = self.use(self.borrow(place, receiver.b == 1, node), node);
        let env = self.bindParams(interface_.b, &self.types.argumentList(value.type));
        env.add(SELF_TYPE, value.type);
        const saved = self.enter(self.owner(ty.data), env);
        let params = Vector<u32>.new();
        for (const i of 1..count) { params.push(self.resolveValue(self.ast.get(self.ast.item(method.c, i)).b)); }
        const result = self.resolve(info.result);
        self.leave(saved);
        const list = self.arguments(items, &params);
        return self.finishCall(Op.CallMethod, node, pointer, list, slot, result);
    }

    // Append a value to a string if it is a `&dyn Display`.
    function formatDynamic(self: &mut Compiler, node: u32, value: Value, target: Value): bool {
        const ty = self.types.get(value.type);
        if (ty.kind != TypeKind.Dyn || ty.data != self.preludeType(DISPLAY)) { return false; }
        const interface_ = self.ast.get(ty.data);
        for (const slot of 0..self.ast.count(interface_.c)) {
            if (self.ast.get(self.ast.item(interface_.c, slot)).a != FORMAT) { continue; }
            const pointer = self.use(self.borrow(value.place, false, node), node);
            const operand = self.use(target, node);
            const list = self.frame.body.addList([operand]);
            self.finishCall(Op.CallMethod, node, pointer, list, slot, VOID);
            return true;
        }
        return false;
    }

    // Lower arguments whose parameter types are known.
    private function arguments(self: &mut Compiler, items: []u32, params: []u32): u32 {
        let operands = Vector<u32>.new();
        for (const i of 0..items.length) {
            const value = self.expr(items[i], params[i]);
            operands.push(self.hold(value, i + 1 < items.length, items[i]));
        }
        return self.frame.body.addList(&operands);
    }

    private function finishCall(self: &mut Compiler, op: Op, node: u32, a: u32, list: u32, c: u32, result: u32): Value {
        if (result == VOID || result == NEVER) {
            self.emit(op, 0, 0, a, list, c, node);
            if (result == NEVER) {
                self.emit(Op.Unreachable, 0, 0, 0, 0, 0, node);
                self.frame.live = false;
            }
            return nothing(result);
        }
        return self.compute(op, 0, result, a, list, c, node);
    }

    // Call a function value.
    function callValue(self: &mut Compiler, node: u32, callee: Value, items: []u32): Value {
        const value = self.follow(callee, node);
        if (value.type == ERROR || value.type == NEVER) { return value; }
        const kind = self.types.kind(value.type);
        if (kind != TypeKind.Function && kind != TypeKind.ForeignFunction) {
            const n = self.ast.get(node);
            const called = self.ast.get(n.kind == Kind.Call ? n.a : 0);
            const isField = n.kind == Kind.Call && called.kind == Kind.Member;
            const hint = isField ? `, '${self.text(called.b)}' is a field` : "";
            self.errorAt(node, `${self.describe(value.type)} is not callable${hint}`);
            if (isField && items.isEmpty()) { self.sources.suggest(n.start, called.end, n.end, String.new()); }
            return nothing(ERROR);
        }
        if (kind == TypeKind.ForeignFunction) { self.requireUnsafe(node, "calling a C function pointer"); }
        let params = self.types.argumentList(value.type);
        const result = params.pop()!;
        if (params.length < items.length && !self.frame.env.isEmpty()) {
            // In generic code, some values can turn out to be void.
            const given = self.withoutVoid(items);
            if (given.length < items.length) { return self.callValue(node, value, &given); }
        }
        if (params.length != items.length) {
            self.errorAt(node, `this function expects ${plural(params.length as u32, "argument")}, found ${items.length}`);
            return nothing(ERROR);
        }
        // Calling an owned function borrows it, unless it only runs once.
        let called = value;
        const ends = self.types.isOnce(value.type) && self.types.isOwnedFunction(value.type);
        if (ends) {
            called = self.placeValue(self.local(EMPTY, value.type, false, node));
            self.initialize(called.place, self.use(value, node), node);
            self.schedule(called.place);
        }
        const target = self.types.isOwnedFunction(value.type) ? self.borrowFunction(called, node) : value;
        const operand = self.hold(target, items.length > 0, node);
        const list = self.arguments(items, &params);
        return self.finishCall(Op.CallValue, node, operand, list, ends ? 1 : 0, result);
    }

    // Evaluate the arguments that have no value, and return the others.
    private function withoutVoid(self: &mut Compiler, items: []u32): Vector<u32> {
        let given = Vector<u32>.new();
        for (const item of items) {
            if (self.typeOf(*item, ANY) == VOID) { self.discard(*item); } else { given.push(*item); }
        }
        return given;
    }

    // View an owned function without its ownership.
    function borrowFunction(self: &mut Compiler, value: Value, node: u32): Value {
        const place = self.materialize(value, node);
        const reference = self.borrow(place, false, node);
        const type = self.types.add(TypeKind.Function, 0, &self.types.argumentList(value.type));
        return self.retype(reference, type, node);
    }

    // Generic calls

    // Whether an expression needs no types from outside, unlike `(x) => x`.
    private function isTyped(self: &Compiler, item: u32): bool {
        const n = self.ast.get(item);
        if (n.kind != Kind.Closure) { return n.kind != Kind.Array || self.ast.count(n.a) > 0; }
        return (0..self.ast.count(n.a)).every((i) => self.ast.get(self.ast.item(n.a, i)).b != 0);
    }

    // Call a function of a generic type whose arguments are still open.
    private function invokeGeneric(
        self: &mut Compiler, node: u32, method: Method, params: u32, declaration: u32, extension: u32, items: []u32, types: []u32, want: u32,
    ): Value {
        const n = self.ast.get(method.node);
        if (types.length > 0 && n.b == 0 && types.length == self.ast.count(params) as usize) {
            // `Map.new<K, V>()` names the arguments of the type.
            const type = self.apply(node, declaration, types);
            if (type == ERROR) { return nothing(ERROR); }
            const found = self.findMethod(type, n.a);
            return self.invoke(node, found!, null, items, [], want);
        }
        let env = Env.new();
        let broken: u32 = 0;
        for (const i of 0..items.length.min(self.ast.count(n.c) as usize)) {
            const param = self.ast.get(self.ast.item(n.c, i as u32));
            if (self.allBound(params, &env)) { break; }
            const state = self.snapshot();
            // The parameter might be a function that runs once. This is checked later.
            const isLenient = replace(&mut self.isLenient, true);
            const type = self.raw(items[i], ANY).type;
            self.isLenient = isLenient;
            if (broken == 0 && self.sources.errors != state.errors && self.isTyped(items[i])) { broken = items[i]; }
            self.rollback(state);
            const saved = self.enter(method.module, env.clone());
            self.unify(param.b, type, params, &mut env);
            self.leave(saved);
        }
        self.useDefaults(params, method.module, &mut env);
        let arguments = Vector<u32>.new();
        for (const i of 0..self.ast.count(params)) {
            const name = self.ast.get(self.ast.item(params, i)).a;
            const known = env.get(name);
            const bound = known ?? self.laterType(broken == 0 ? node : 0, i);
            if (bound == null) {
                if (broken != 0) {
                    // The mistake inside of the argument is the reason.
                    const isLenient = replace(&mut self.isLenient, true);
                    const _ = self.raw(broken, ANY);
                    self.isLenient = isLenient;
                    return nothing(ERROR);
                }
                // A wrong type is there, which was reported already.
                if (want == ERROR && self.declaring == 0) { return nothing(ERROR); }
                const owner = self.text(self.ast.get(declaration).a);
                self.errorAt(node, `the type arguments of '${owner}' cannot be inferred here, write them as in '${owner}<...>'`);
                if (self.declaring != 0) { self.unsolved.push(Unsolved { variable: self.declaring, start: self.ast.get(node).start, isExcused: false }); }
                return nothing(ERROR);
            }
            arguments.push(bound!);
            if (known == null) { env.add(name, bound!); }
        }
        let type = ERROR;
        if (extension == 0) {
            type = self.apply(node, declaration, &arguments);
        } else {
            const saved = self.enter(method.module, env.clone());
            type = self.resolve(self.ast.get(extension).a);
            self.leave(saved);
        }
        if (type == ERROR) { return nothing(ERROR); }
        const found = self.findMethod(type, n.a);
        if (found == null) {
            const (part, bound) = self.lackingInterface(type, n.a) ?? (type, 0);
            const reason = bound == 0 ? String.new() : `, ${self.describe(part)} does not implement ${self.text(self.ast.get(bound).b)}`;
            self.errorAt(node, `${self.describe(type)} has no function '${self.text(n.a)}'${reason}`);
            return nothing(ERROR);
        }
        return self.invoke(node, found, null, items, types, want);
    }

    private function allBound(self: &Compiler, params: u32, env: &Env): bool {
        for (const i of 0..self.ast.count(params)) {
            if (env.get(self.ast.get(self.ast.item(params, i)).a) == null) { return false; }
        }
        return true;
    }

    private function checkAccess(self: &mut Compiler, node: u32, method: &Method, flags: u32): void {
        const name = self.ast.get(method.node).a;
        if ((flags & PRIVATE) != 0 && method.module != self.frame.module) {
            self.errorAt(node, `'${self.text(name)}' is private`);
        }
        if ((flags & UNSAFE) != 0 && self.frame.unsafeDepth == 0) {
            self.errorAt(node, `calling unsafe function '${self.text(name)}' requires an 'unsafe' block`);
        }
    }

    // Call a function or method and infer its type arguments.
    function invoke(
        self: &mut Compiler, node: u32, method: Method, receiver: Value | null, items: []u32, types: []u32, want: u32,
    ): Value {
        const n = self.ast.get(method.node);
        const info = self.ast.functionInfo(n);
        const callee = self.ast.get(node);
        if (callee.kind == Kind.Call) { self.observe(callee.a, n.a, 0, method.node); }
        self.checkAccess(node, &method, info.flags);
        const params = n.b;
        let env = method.env.clone();
        if (types.length > self.ast.count(params) as usize) {
            self.errorAt(node, `'${self.text(n.a)}' expects ${plural(self.ast.count(params), "type argument")}, found ${types.length}${self.argumentHint(n.a)}`);
            return nothing(ERROR);
        }
        if (!self.checkNumbers(node, params, types)) { return nothing(ERROR); }
        for (const i of 0..types.length) { env.add(self.ast.get(self.ast.item(params, i as u32)).a, types[i]); }
        const skip: u32 = receiver != null ? 1 : 0;
        const total = self.ast.count(n.c);
        if (total < skip) {
            self.errorAt(node, `'${self.text(n.a)}' is not a method, call it on its type`);
            return nothing(ERROR);
        }
        // The message of an assertion defaults to its source.
        const isShort = (info.flags & INTRINSIC) != 0 && self.text(n.a) == "assert" && items.length == 1;
        const extra = (info.flags & VARIADIC) != 0 && items.length > total as usize;
        const required = self.required(n.c);
        const isFilled = items.length + skip as usize >= required as usize && items.length + (skip as usize) < total as usize;
        if ((total - skip) as usize != items.length && !isShort && !extra && !isFilled) {
            if (receiver != null && self.ast.get(self.ast.item(n.c, 0)).a != SELF) { return self.staticOnValue(node, n.a, receiver!.type); }
            if (self.probe.name != EMPTY) { self.noticeArguments(&method, items, skip); }
            const least = required.max(skip) - skip;
            const count = plural(total - skip, "argument");
            const hint = self.argumentHint(n.a);
            // The parameters, unless there are none or too many to read.
            const shown = (skip..total).map((i) => self.sourceText(self.ast.item(n.c, i))).collect();
            const takes = hint.isEmpty() && shown.length > 0 && shown.length <= 5 ? `, it takes (${shown.join(", ")})` : hint.toString();
            self.errorAt(node, `'${self.text(n.a)}' expects ${required < total ? `${least} to ` : String.new()}${count}, found ${items.length}${takes}`);
            return nothing(ERROR);
        }
        if (want != ANY && items.length == 0 && !self.allBound(params, &env)) {
            self.inferResult(&method, info.result, params, want, &mut env, true);
        }

        if (items.length > 0 && self.isFixed(want) && !self.allBound(params, &env)) {
            self.inferResult(&method, info.result, params, want, &mut env, false);
        }

        let operands = Vector<u32>.new();
        operands.resize((total as usize).max(items.length + skip as usize), 0);
        let given = Vector.from(items);
        for (const i of 0..items.length.min((total - skip) as usize)) {
            const shape = self.ast.get(self.ast.get(self.ast.item(n.c, i as u32 + skip)).b);
            if (shape.kind == Kind.TypeFunction) { given[i] = self.asFunction(items[i], self.ast.count(shape.a)); }
        }
        // Literals, closures, and variants without the name of their enum wait for
        // types inferred from other arguments.
        for (const round of 0 as u32..3) {
            if (round == 1 && self.isNumber(want) && !self.allBound(params, &env)) {
                // The literals in `const size: usize = larger(1, 2)` have no type of their own.
                self.inferResult(&method, info.result, params, want, &mut env, true);
            }
            if (round == 2 && want != ANY && self.isDeclared(want, RESULT)) {
                // Closures see the errors and values that are expected.
                self.inferResult(&method, info.result, params, want, &mut env, true);
            }
            for (const i of 0..given.length) {
                const item = given[i];
                const isLate = self.ast.get(item).kind == Kind.Closure || self.isBareVariant(item);
                const kind = self.isLiteral(item) ? 1 as u32 : isLate ? 2 : 0;
                if (kind != round) { continue; }
                if (i >= total as usize) {
                    const operand = self.variadicArgument(item);
                    if (operand == null) { return nothing(ERROR); }
                    operands[i] = operand!;
                    continue;
                }
                const param = self.ast.get(self.ast.item(n.c, i as u32 + skip));
                self.callee = n.a;
                const value = self.argument(item, param.b, params, method.module, &mut env);
                if (value.type == ERROR) { return nothing(ERROR); }
                if (value.type == NEVER) { operands[i + skip as usize] = self.use(value, item); }
                operands[i + skip as usize] = self.hold(value, skip == 1 || isFilled || i + 1 < items.length, item);
            }
        }
        if (want != ANY && !self.allBound(params, &env)) {
            self.inferResult(&method, info.result, params, want, &mut env, true);
        }
        if (!self.allBound(params, &env)) {
            self.inferInside(node, &method, info.result, params, &mut env);
            const saved = self.enter(method.module, env.clone());
            self.inferBounds(params, &mut env);
            self.leave(saved);
            self.useDefaults(params, method.module, &mut env);
        }
        let bound = Vector<u32>.new();
        for (const i of 0..self.ast.count(params)) {
            const name = self.ast.get(self.ast.item(params, i)).a;
            const type = env.get(name) ?? self.laterType(node, i);
            if (type == null) {
                self.errorAt(node, `type argument '${self.text(name)}' of '${self.text(n.a)}' cannot be inferred`);
                return nothing(ERROR);
            }
            if (env.get(name) == null) { env.add(name, type!); }
            bound.push(type!);
        }
        if (!self.pairDefaults(params, &env)) { return nothing(ERROR); }
        if (!self.checkMethodBounds(node, params, &method, &env)) { return nothing(ERROR); }

        const saved = self.enter(method.module, env.clone());
        const result = self.resolve(info.result);
        const selfType = skip == 1 ? self.resolveValue(self.ast.get(self.ast.item(n.c, 0)).b) : ERROR;
        self.leave(saved);
        if (isShort) {
            const symbol = self.symbols.add(`assertion failed: ${self.sourceText(items[0])}`);
            operands[1] = self.use(self.constant(OperandKind.Text, STR, symbol as u64), node);
        }
        if (receiver != null) {
            const value = self.adapt(node, receiver!, selfType);
            if (value.type == ERROR) { return value; }
            operands[0] = self.use(value, node);
        }
        if ((info.flags & INTRINSIC) != 0) { return self.intrinsic(node, method.node, &bound, &operands, result); }
        if (isFilled) {
            for (const i of items.length as u32 + skip..total) {
                const param = self.ast.get(self.ast.item(n.c, i));
                const value = self.defaultValue(param.b, param.c, method.module, &env);
                if (value.type == ERROR || value.type == NEVER) { return value; }
                operands[i] = self.use(value, node);
            }
        }
        const instance = self.instanceFor(node, method.node, method.module, env);
        const list = self.frame.body.addList(&operands);
        return self.finishCall(Op.Call, node, instance, list, 0, result);
    }

    // Report a call such as `response.text()` where `text` makes a new value.
    private function staticOnValue(self: &mut Compiler, node: u32, name: u32, type: u32): Value {
        const word = self.text(name).toString();
        const other = `as${word[..1].toUpperAscii()}${word[1..]}`;
        const owner = self.types.stripReferences(type);
        const isKnown = self.findMethod(owner, self.symbols.add(&other)) != null;
        const isNamed = self.types.kind(owner) == TypeKind.Struct || self.types.kind(owner) == TypeKind.Enum;
        const place = isNamed ? self.text(self.ast.get(self.types.get(owner).data).a).toString() : self.describe(owner);
        const hint = isKnown ? `, or did you mean '${other}'?` : String.new();
        self.errorAt(node, `'${word}' has no 'self', call it on the type as in '${place}.${word}(...)'${hint}`);
        return nothing(ERROR);
    }

    // How many parameters have no default value.
    private function required(self: &Compiler, params: u32): u32 {
        let count = self.ast.count(params);
        while (count > 0 && self.ast.get(self.ast.item(params, count - 1)).c != 0) { count -= 1; }
        return count;
    }

    // Lower the default value of a parameter for one call, or of a field for
    // one literal. It sees the names around the declaration, but not those
    // around its use.
    function defaultValue(self: &mut Compiler, declared: u32, node: u32, module: u32, env: &Env): Value {
        const bindings = replace(&mut self.frame.bindings, Vector.new());
        const isClosure = replace(&mut self.frame.isClosure, false);
        const depth = replace(&mut self.frame.unsafeDepth, 0);
        const saved = self.enter(module, env.clone());
        const type = self.resolveValue(declared);
        const value = type == ERROR ? nothing(ERROR) : self.expr(node, type);
        self.leave(saved);
        self.frame.unsafeDepth = depth;
        self.frame.isClosure = isClosure;
        self.frame.bindings = bindings;
        return value;
    }

    // Report mistakes in default values where they are declared, even if no
    // call uses them.
    private function checkDefaults(self: &mut Compiler, index: u32, params: u32): void {
        for (const i of self.required(params)..self.ast.count(params)) {
            const type = self.instances[index].parameters[i];
            if (type == ERROR) { continue; }
            self.begin(Frame.new(self.instances[index].module, self.instances[index].env.clone(), VOID));
            self.expr(self.ast.get(self.ast.item(params, i)).c, type);
            self.finish();
        }
    }

    // C passes extra arguments by their own type and widens small ones.
    private function variadicArgument(self: &mut Compiler, item: u32): u32 | null {
        const raw = self.raw(item, ANY);
        const value = self.follow(raw, item);
        if (value.type == ERROR) { return null; }
        const kind = self.types.kind(value.type);
        const plain = self.types.isInteger(value.type) || self.types.isFloat(value.type) || kind == TypeKind.Bool;
        if (!plain && kind != TypeKind.Pointer && kind != TypeKind.ForeignFunction) {
            const hint = value.type == STR ? ", pass a C string such as c\"text\"" : "";
            self.errorAt(item, `C functions cannot take ${self.describe(value.type)} here${hint}`);
            return null;
        }
        return self.hold(value, true, item);
    }

    // Whether only a value of exactly this type fits, such as `Vector<u32>`. Its type
    // arguments then help with the arguments. `Owned<dyn Shape>` also takes other owners.
    private function isNumber(self: &Compiler, want: u32): bool {
        if (want == ANY) { return false; }
        const inner = self.isOption(want) ? self.types.argument(want, 0) : want;
        return self.types.isInteger(inner) || self.types.isFloat(inner);
    }

    private function isFixed(self: &Compiler, want: u32): bool {
        if (want == ANY) { return false; }
        const inner = self.isOption(want) ? self.types.argument(want, 0) : want;
        const type = self.types.get(inner);
        if (type.kind != TypeKind.Struct || type.count == 0) { return false; }
        for (const i of 0..type.count) {
            if (self.types.kind(self.types.argument(inner, i)) == TypeKind.Dyn) { return false; }
        }
        return true;
    }

    // Without `isOpen`, a result that is only a type parameter reveals nothing yet, because
    // the value can still be converted.
    function inferResult(self: &mut Compiler, method: &Method, result: u32, params: u32, want: u32, env: &mut Env, isOpen: bool): void {
        if (!isOpen && self.isParamName(result, params)) { return; }
        const saved = self.enter(method.module, env.clone());
        const inner = self.ast.get(result).kind != Kind.TypeOption && self.isOption(want)
            ? self.types.argument(want, 0) : want;
        self.unify(result, inner, params, env);
        self.leave(saved);
    }

    private function checkMethodBounds(self: &mut Compiler, node: u32, params: u32, method: &Method, env: &Env): bool {
        let items = Vector<u32>.new();
        for (const i of 0..self.ast.count(params)) { items.push(env.get(self.ast.get(self.ast.item(params, i)).a)!); }
        if (!self.checkNumbers(node, params, &items)) { return false; }
        let ok = true;
        const saved = self.enter(method.module, env.clone());
        for (const i of 0..self.ast.count(params)) {
            const param = self.ast.get(self.ast.item(params, i));
            for (const b of 0..self.ast.count(param.b)) {
                const bound = self.ast.item(param.b, b);
                const type = env.get(param.a)!;
                if (self.conforms(type, bound)) { continue; }
                const name = self.text(self.ast.get(bound).b).toString();
                self.lacks(node, type, &name);
                ok = false;
            }
        }
        self.leave(saved);
        return ok;
    }

    // A variant with values is also a function that builds it: `mapErr(Broken)`
    // means `mapErr((reason) => Broken(reason))`. Returns other expressions as
    // they are.
    function asFunction(self: &mut Compiler, node: u32, count: u32): u32 {
        const n = self.ast.get(node);
        if (count == 0 || (n.kind != Kind.Name && n.kind != Kind.Member)) { return node; }
        const known = self.builders.get(&node);
        if (known != null) { return *known!; }
        return self.isVariantWith(n, count) ? self.wrapped(node, count) : node;
    }

    // `(value) => f(value)` for the name of a function or variant.
    private function wrapped(self: &mut Compiler, node: u32, count: u32): u32 {
        const known = self.builders.get(&node);
        if (known != null) { return *known!; }
        const n = self.ast.get(node);
        let params = Vector<u32>.new();
        let values = Vector<u32>.new();
        for (const i of 0..count) {
            const name = self.symbols.add(`value${i}`);
            params.push(self.ast.add({ ...n, kind: Kind.Param, a: name, b: 0, c: 0, d: 0 }));
            values.push(self.ast.add({ ...n, kind: Kind.Name, a: name, b: 0, c: 0, d: 0 }));
        }
        const body = self.ast.add({ ...n, kind: Kind.Call, a: node, b: self.ast.addList(&values), c: 0, d: 0 });
        const closure = self.ast.add({ ...n, kind: Kind.Closure, a: self.ast.addList(&params), b: 0, c: body, d: 0 });
        self.builders.set(node, closure);
        return closure;
    }

    // Whether an expression names a variant with this many values.
    private function isVariantWith(self: &mut Compiler, n: Node, count: u32): bool {
        if (n.kind == Kind.Member) {
            const base = self.ast.get(n.a);
            if (base.kind != Kind.Name || self.findBinding(base.a) != null) { return false; }
            const entity = self.lookup(base.a);
            return entity != null && entity!.kind == EntityKind.Type && self.declaresVariant(entity!.id, n.b, count);
        }
        if (self.findBinding(n.a) != null) { return false; }
        const entity = self.lookup(n.a);
        if (entity != null && entity!.kind != EntityKind.Type) { return false; }
        return self.modules.iterate().some((module) => module.items.iterate().some((item) => self.declaresVariant(*item, n.a, count)));
    }

    private function declaresVariant(self: &Compiler, declaration: u32, name: u32, count: u32): bool {
        const n = self.ast.get(declaration);
        if (n.kind != Kind.Enum) { return false; }
        return self.ast.itemsOf(n.c).iterate().some((item) => {
            const variant = self.ast.get(*item);
            return variant.a == name && self.ast.count(variant.b) == count;
        });
    }

    // Lower one argument, binding type parameters that its type reveals.
    private function argument(self: &mut Compiler, item: u32, type: u32, params: u32, module: u32, env: &mut Env): Value {
        const shape = self.ast.get(type);
        // `println(value)` borrows, although `T` alone would accept the value.
        const isOpenLoan = shape.kind == Kind.TypeReference && shape.b == 0 && self.isParamName(shape.a, params);
        if (self.isResolvable(type, params, env)) {
            const saved = self.enter(module, env.clone());
            const want = self.resolveValue(type);
            self.leave(saved);
            if (want == ERROR) { return nothing(ERROR); }
            if (!isOpenLoan) { return self.expr(item, want); }
            const value = self.raw(item, self.types.argument(want, 0));
            if (value.type == ERROR || value.type == NEVER) { return value; }
            return self.pointsToValue(value.type) ? self.coerce(item, value, want) : self.adapt(item, value, want);
        }
        const n = self.ast.get(item);
        const state = self.snapshot();
        let value = nothing(ERROR);
        if (n.kind == Kind.Closure && shape.kind == Kind.TypeFunction) {
            const saved = self.enter(module, env.clone());
            let known = Vector<u32>.new();
            for (const i of 0..self.ast.count(shape.a)) {
                const param = self.ast.item(shape.a, i);
                const type = self.isResolvable(param, params, env) ? self.resolveParameter(param) : ANY;
                if (type != VOID) { known.push(type); }
            }
            const result = self.isResolvable(shape.b, params, env) ? self.resolve(shape.b) : ANY;
            self.leave(saved);
            if (!self.takesNothing(item, n, &known)) { return nothing(ERROR); }
            value = self.closure(item, n, &known, result, shape.d);
        } else {
            // Pass on the known shape, such as `&T` for `&value`.
            const likely = self.literalFor(item, n.kind, type, params, module, env);
            value = self.raw(item, likely);
            if (value.type == NULL && likely != ANY) { value = self.coerce(item, value, likely); }
        }
        if (value.type == ERROR || value.type == NEVER) { return value; }
        if (!self.requireValue(item, value.type)) { return nothing(ERROR); }
        const borrows = isOpenLoan && !self.pointsToValue(value.type);
        const saved = self.enter(module, env.clone());
        self.unify(borrows ? shape.a : type, value.type, params, env);
        self.frame.env = env.clone();
        const complete = self.isResolvable(type, params, env);
        const want = complete ? self.resolveValue(type) : ANY;
        self.leave(saved);
        const isNamed = n.kind == Kind.Name || n.kind == Kind.Member;
        if (isNamed && complete && value.type != want && shape.kind == Kind.TypeFunction && self.types.kind(value.type) == TypeKind.Function) {
            // A declared function takes the form that is expected.
            self.rollback(state);
            return self.expr(item, want);
        }
        return borrows ? self.adapt(item, value, want) : self.coerce(item, value, want);
    }

    // The type of a plain value, such as a number or the variant of an enum,
    // that is passed for a type parameter with a default or for a reference to
    // one, or for an array of known items, or `ANY`.
    private function literalFor(self: &mut Compiler, item: u32, kind: Kind, type: u32, params: u32, module: u32, env: &Env): u32 {
        const n = self.ast.get(item);
        if (kind == Kind.Position) { return self.literalFor(n.a, self.ast.get(n.a).kind, type, params, module, env); }
        if (kind == Kind.Borrow && n.b == 0) {
            // `&5` refers to such a value.
            const given = self.ast.get(type);
            const inner = given.kind == Kind.TypeReference ? given.a : type;
            const target = self.literalFor(n.a, self.ast.get(n.a).kind, inner, params, module, env);
            return target == ANY ? ANY : self.types.reference(target, false);
        }
        const shape = self.ast.get(type);
        if (shape.kind == Kind.TypeReference && shape.b == 0) { return self.literalFor(item, kind, shape.a, params, module, env); }
        if (kind == Kind.Array && shape.kind == Kind.TypeArray && self.isResolvable(shape.a, params, env)) {
            // The items of `[T; N]` are known before their number is.
            const saved = self.enter(module, env.clone());
            const element = self.resolveValue(shape.a);
            self.leave(saved);
            return element == ERROR ? ANY : self.types.add(TypeKind.Array, self.ast.count(n.a), [element]);
        }
        const isNumber = kind != Kind.Null && self.isLiteral(item);
        const isVariant = self.isBareVariant(item);
        const isFields = kind == Kind.StructLiteral && n.a == 0;
        const isPlain = isNumber || isVariant || isFields || kind == Kind.Array || kind == Kind.Tuple || kind == Kind.Null;
        if (!isPlain || !self.isParamName(type, params)) { return ANY; }
        let filled = env.clone();
        self.useDefaults(params, module, &mut filled);
        const found = filled.get(self.ast.get(type).b) ?? ANY;
        if (kind == Kind.Null) { return self.isOption(found) ? found : ANY; }
        if (isNumber && self.isOption(found)) {
            const inner = self.types.argument(found, 0);
            return self.types.isInteger(inner) || self.types.isFloat(inner) ? inner : ANY;
        }
        if (isVariant) { return self.types.kind(found) == TypeKind.Enum ? found : ANY; }
        const fits = match (self.types.kind(found)) {
            Struct => isFields,
            Array => kind == Kind.Array,
            Tuple => kind == Kind.Tuple,
            _ => isNumber && (self.types.isInteger(found) || self.types.isFloat(found)),
        };
        return fits ? found : ANY;
    }

    // Whether an expression can only be a variant without the name of its enum.
    function isBareVariant(self: &mut Compiler, item: u32): bool {
        const n = self.ast.get(item);
        const named = n.kind == Kind.Call ? self.ast.get(n.a) : n;
        if (named.kind != Kind.Name || named.a == SOME || named.a == NONE || named.a == OK || named.a == ERR) { return false; }
        return self.findBinding(named.a) == null && self.lookup(named.a) == null;
    }

    private function isParamName(self: &Compiler, type: u32, params: u32): bool {
        const n = self.ast.get(type);
        return n.kind == Kind.TypeName && n.a == 0 && self.isParam(params, n.b);
    }

    // References to interfaces have no value that could be passed on its own.
    private function pointsToValue(self: &Compiler, type: u32): bool {
        return self.types.kind(type) == TypeKind.Reference && self.types.kind(self.types.argument(type, 0)) != TypeKind.Dyn;
    }

    // Convert a receiver to the declared type of `self`.
    private function adapt(self: &mut Compiler, node: u32, value: Value, want: u32): Value {
        const target = self.types.get(want);
        if (target.kind == TypeKind.Reference && self.types.argument(want, 0) == value.type) {
            const place = self.materialize(value, node);
            const exclusive = target.data == 1;
            if (exclusive && !self.requireMutable(place, node)) { return nothing(ERROR); }
            return self.borrow(place, exclusive, node);
        }
        if (target.kind == TypeKind.Reference) {
            const type = self.types.stripReferences(value.type);
            const wanted = self.types.argument(want, 0);
            const lent = type == wanted || self.heldBy(type) != wanted ? null : self.lend(node, value, target.data == 1);
            if (lent != null) { return self.adapt(node, target.data == 1 ? self.follow(lent!, node) : lent!, want); }
        }
        return self.coerce(node, value, want);
    }

    // Call a method whose arguments are already lowered.
    function callWith(self: &mut Compiler, node: u32, method: Method, receiver: Value, rest: []Value): Value {
        const n = self.ast.get(method.node);
        const info = self.ast.functionInfo(n);
        const saved = self.enter(method.module, method.env.clone());
        const result = self.resolve(info.result);
        let params = Vector<u32>.new();
        for (const i of 0..self.ast.count(n.c)) { params.push(self.resolveValue(self.ast.get(self.ast.item(n.c, i)).b)); }
        self.leave(saved);
        if (params.length != rest.length + 1 || !self.allBound(n.b, &method.env)) {
            self.errorAt(node, `'${self.text(n.a)}' does not have the expected signature`);
            return nothing(ERROR);
        }
        let operands = Vector<u32>.new();
        const first = self.adapt(node, receiver, params[0]);
        if (first.type == ERROR) { return first; }
        operands.push(self.use(first, node));
        for (const i of 0..rest.length) {
            const value = self.coerce(node, rest[i], params[i + 1]);
            if (value.type == ERROR) { return value; }
            operands.push(self.use(value, node));
        }
        const instance = self.instanceFor(node, method.node, method.module, method.env);
        const list = self.frame.body.addList(&operands);
        return self.finishCall(Op.Call, node, instance, list, 0, result);
    }

    function callMethod(self: &mut Compiler, node: u32, method: Method, receiver: Value): Value {
        return self.callWith(node, method, receiver, []);
    }

    // Instances

    // Text that tells instances apart.
    private function instanceKey(self: &Compiler, node: u32, env: &Env): String {
        const n = self.ast.get(node);
        const info = self.ast.functionInfo(n);
        const isForeign = (info.flags & EXTERN_C) != 0 && info.body == 0;
        let key = `${isForeign ? 0 : node}`;
        if (isForeign) { key.push(self.text(n.a)); }
        for (const item of &env.items) { key.push(`,${item.type}`); }
        return key;
    }

    // An instance that was requested before.
    function knownInstance(self: &Compiler, node: u32, env: &Env): u32 {
        return *self.instanceKeys.get(&self.instanceKey(node, env)).expect("the function was not requested");
    }

    // The compiled form of a function for one set of type arguments.
    private function instanceFor(self: &mut Compiler, use: u32, node: u32, module: u32, env: Env): u32 {
        // Code on trial calls nothing.
        if (self.frame.trial) { return 0; }
        const isGeneric = !env.isEmpty();
        const count = self.instances.length;
        const isEndless = env.items.iterate().some((item) => self.types.depth(item.type) > MAX_NESTING);
        const id = self.instance(node, module, env);
        if (isEndless && self.instances.length > count) {
            const name = self.text(self.ast.get(node).a);
            self.errorAt(use, `every call of '${name}' needs another copy of it, for a longer type each time`);
            // Without a body, the copy asks for no further ones.
            self.instances[id as usize].kind = InstanceKind.Foreign;
        }
        if (isGeneric && !isEndless && self.instances.length > count) { self.uses.set(id, (use, self.current)); }
        return id;
    }

    function instance(self: &mut Compiler, node: u32, module: u32, env: Env): u32 {
        const n = self.ast.get(node);
        const info = self.ast.functionInfo(n);
        const foreign = (info.flags & EXTERN_C) != 0;
        const key = self.instanceKey(node, &env);
        const known = self.instanceKeys.get(key.asStr());
        if (known != null) { return *known!; }
        const saved = self.enter(module, env.clone());
        let params = Vector<u32>.new();
        for (const i of 0..self.ast.count(n.c)) { params.push(self.resolveValue(self.ast.get(self.ast.item(n.c, i)).b)); }
        const result = self.resolve(info.result);
        self.leave(saved);
        let name = String.from(self.text(n.a));
        const owner = env.get(SELF_TYPE);
        if (owner != null) { name = `${self.describe(owner!)}.${name}`; }
        self.instances.push(Instance {
            kind: foreign && info.body == 0 ? InstanceKind.Foreign : InstanceKind.Function,
            node: node,
            module: module,
            env: env,
            name: name,
            parameters: params,
            result: result,
            exported: foreign,
            body: null,
        });
        const id = self.instances.length as u32 - 1;
        self.instanceKeys.set(key, id);
        return id;
    }

    function addGlobal(self: &mut Compiler, node: u32, module: u32, type: u32): u32 {
        const n = self.ast.get(node);
        self.instances.push(Instance {
            kind: InstanceKind.Global,
            node: node,
            module: module,
            env: Env.new(),
            name: String.from(n.kind == Kind.Global ? self.text(n.a) : "constant"),
            parameters: Vector.new(),
            result: type,
            exported: false,
            body: null,
        });
        return self.instances.length as u32 - 1;
    }

    // Start lowering another function. `finish` returns to the current one.
    function begin(self: &mut Compiler, frame: Frame): void {
        const current = replace(&mut self.frame, frame);
        self.outer.push(current);
        // Local 0 holds the result.
        self.local(EMPTY, self.frame.body.result, true, 0);
        self.frame.body.locals[0].needsDrop = false;
    }

    function finish(self: &mut Compiler): Frame {
        const current = self.outer.pop()!;
        let frame = replace(&mut self.frame, current);
        // A closure that runs once has locals with these names.
        if (!frame.isOnce) { for (const capture of &frame.captures) { frame.body.captures.push((capture.name, capture.type)); } }
        return frame;
    }

    // Lower the body of an instance.
    function lowerInstance(self: &mut Compiler, index: u32): void {
        const errors = self.sources.errors;
        const first = self.sources.diagnostics.length;
        const outer = replace(&mut self.current, index);
        self.lowerNumbers(index);
        self.current = outer;
        if (!self.unsolved.isEmpty()) { self.dropExcused(first); }
        if (self.sources.errors != errors && !self.blameCaller(index, first)) { self.explainUse(index); }
    }

    function lowerBody(self: &mut Compiler, index: u32): void {
        const node = self.instances[index as usize].node;
        const n = self.ast.get(node);
        const module = self.instances[index as usize].module;
        if (n.kind == Kind.Test) {
            self.begin(Frame.new(module, Env.new(), VOID));
            if (n.c == 0) { self.functionBody(n.b, node); } else { self.asyncTest(n.c, module, node); }
            const frame = self.finish();
            self.instances[index as usize].body = frame.body;
            return;
        }
        const info = self.ast.functionInfo(n);
        const result = self.instances[index as usize].result;
        if ((info.flags & KERNEL) != 0 && !self.checkKernel(index)) { return; }
        if (info.body == 0) {
            self.errorAt(node, `'${self.text(n.a)}' has no body`);
            return;
        }
        self.checkDefaults(index, n.c);
        self.begin(Frame.new(module, self.instances[index as usize].env.clone(), result));
        if ((info.flags & UNSAFE) != 0) { self.frame.unsafeDepth = 1; }
        for (const i of 0..self.ast.count(n.c)) {
            const param = self.ast.item(n.c, i);
            const type = self.instances[index as usize].parameters[i as usize];
            self.parameter(param, type);
        }
        if ((info.flags & ASYNC) != 0) { self.asyncBody(info.body, node); } else { self.functionBody(info.body, node); }
        const frame = self.finish();
        self.instances[index as usize].body = frame.body;
    }

    // Kernels take the index of a call, numbers, and slices.
    // Run the body of a test that awaits, which is a function of its own.
    private function asyncTest(self: &mut Compiler, body: u32, module: u32, node: u32): void {
        const instance = self.instance(body, module, Env.new());
        const future = self.finishCall(Op.Call, node, instance, self.frame.body.addList([]), 0, self.instances[instance].result);
        const run = self.runMethod(VOID);
        if (run != null) { self.callWith(node, run!, future, []); }
        self.unwind(0, node);
        self.emit(Op.Return, 0, 0, 0, 0, 0, node);
        self.frame.live = false;
    }

    private function checkKernel(self: &mut Compiler, index: u32): bool {
        const node = self.instances[index].node;
        const list = self.ast.get(node).c;
        const isAsync = (self.ast.functionInfo(self.ast.get(node)).flags & ASYNC) != 0;
        const params = self.instances[index].parameters.clone();
        if (isAsync || self.instances[index].result != VOID) {
            self.errorAt(node, "a kernel cannot return anything");
            return false;
        }
        if (params.length == 0 || params[0] != USIZE) {
            self.errorAt(params.length == 0 ? node : self.ast.item(list, 0), "the first parameter of a kernel is its index, a 'usize'");
            return false;
        }
        for (const i of 1..params.length) {
            const isSlice = self.types.kind(params[i]) == TypeKind.Slice;
            const inner = isSlice ? self.types.argument(params[i], 0) : params[i];
            if (inner == ERROR) { return false; }
            if (self.isPlain(inner)) { continue; }
            self.errorAt(self.ast.item(list, i as u32), `kernels take numbers, structs of numbers, and slices of them, not ${self.describe(params[i])}`);
            return false;
        }
        return true;
    }

    // Whether every pattern of bytes that threads could mix is harmless.
    function isPlain(self: &mut Compiler, type: u32): bool {
        match (self.types.kind(type)) {
            Bool | I8 | I16 | I32 | I64 | Isize | U8 | U16 | U32 | U64 | Usize | F32 | F64 => { return true; },
            Array => { return self.isPlain(self.types.argument(type, 0)); },
            Tuple | Struct => {},
            _ => { return false; },
        }
        if (self.isAtomic(type)) { return true; }
        if (self.needsDrop(type) || self.types.kind(type) == TypeKind.Struct && self.isUnion(type)) { return false; }
        if (self.types.kind(type) == TypeKind.Tuple) {
            for (const i of 0..self.types.get(type).count) { if (!self.isPlain(self.types.argument(type, i))) { return false; } }
            return true;
        }
        for (const i of 0..self.fieldCount(type)) {
            const inner = self.fieldType(type, i);
            if (!self.isPlain(inner)) { return false; }
        }
        return true;
    }

    // Whether a type is `Atomic` of the standard library. Dropping it does nothing.
    function isAtomic(self: &Compiler, type: u32): bool {
        const ty = self.types.get(type);
        if (ty.kind != TypeKind.Struct || self.text(self.ast.get(ty.data).a) != "Atomic") { return false; }
        return self.modules[self.owner(ty.data)].path.startsWith(self.standard.asStr());
    }

    // `kernel.dispatch(count, ...)` calls a kernel for every index below the count.
    private function dispatch(self: &mut Compiler, node: u32, callee: Node, items: []u32, types: []u32): Value | null {
        const name = self.ast.get(callee.a);
        if (self.text(callee.b) != "dispatch") { return null; }
        let entity: Entity | null = null;
        if (name.kind == Kind.Name && self.findBinding(name.a) == null) {
            entity = self.lookup(name.a);
        } else if (name.kind == Kind.Member) {
            const space = self.moduleNamed(name.a);
            if (space != null) { entity = self.exported(space!, name.b); }
        }
        if (entity == null || entity!.kind != EntityKind.Function) { return null; }
        const target = entity!.id;
        if ((self.ast.functionInfo(self.ast.get(target)).flags & KERNEL) == 0) { return null; }
        const errors = self.sources.errors;
        const value = self.invoke(node, self.freeFunction(target), null, items, types, ANY);
        if (self.sources.errors != errors || value.type != VOID) { return value; }
        let at = self.frame.body.code.length - 1;
        while (self.frame.body.code[at].op != Op.Call) { at -= 1; }
        self.frame.body.code[at].kind = 1;
        return value;
    }

    function parameter(self: &mut Compiler, node: u32, type: u32): void {
        const name = self.ast.get(node).a;
        const place = self.local(name, type, false, node);
        self.frame.body.parameters += 1;
        self.observeName(node, name, type, 0);
        self.markLive(place, node);
        self.schedule(place);
        self.frame.bindings.push(Binding { name: name, place: place, type: type, narrowed: false, node: node });
    }

    // Lower a block that ends its function.
    private function functionBody(self: &mut Compiler, body: u32, node: u32): void {
        const block = self.ast.get(body);
        self.endsWith(body, self.frame.body.result);
        const value = self.block(body, VOID);
        if (value.type != VOID && value.type != NEVER && value.type != ERROR && block.b != 0) {
            self.wantReturn(block.b, "function");
            return;
        }
        if (!self.frame.live) { return; }
        const result = self.frame.body.result;
        const done = self.success(result, node);
        if (done != null) { return self.leaveFunction(done!, node); }
        if (result != VOID && result != ERROR) {
            self.errorAt(node, `'${self.text(self.ast.get(node).a)}' can end without returning ${self.describe(result)}`);
        }
        self.unwind(0, node);
        self.emit(Op.Return, 0, 0, 0, 0, 0, node);
        self.frame.live = false;
    }

    // `Ok()` for functions that only report failures, which can end without it.
    function success(self: &mut Compiler, result: u32, node: u32): Value | null {
        if (!self.isDeclared(result, RESULT) || self.types.argument(result, 0) != VOID) { return null; }
        return self.construct(node, result, OK, 0);
    }

    // Return a value from the current position.
    function leaveFunction(self: &mut Compiler, value: Value, node: u32): void {
        if (value.type != VOID && value.type != NEVER && value.type != ERROR) {
            const operand = self.use(value, node);
            self.emit(Op.Assign, 0, 1, operand, 0, 0, node);
        }
        self.unwind(0, node);
        self.emit(Op.Return, 0, 0, 0, 0, 0, node);
        self.frame.live = false;
    }

    // Function values

    // Use a declared function as a value.
    function functionValue(self: &mut Compiler, node: u32, id: u32, want: u32): Value {
        const n = self.ast.get(id);
        const info = self.ast.functionInfo(n);
        const kind = self.types.kind(want);
        const foreign = kind == TypeKind.ForeignFunction;
        let env = Env.new();
        const count = self.ast.count(n.c);
        if ((foreign || kind == TypeKind.Function) && self.types.get(want).count == count + 1) {
            const saved = self.enter(self.owner(id), Env.new());
            for (const i of 0..count) {
                self.unify(self.ast.get(self.ast.item(n.c, i)).b, self.types.argument(want, i), n.b, &mut env);
            }
            self.unify(info.result, self.types.argument(want, count), n.b, &mut env);
            self.leave(saved);
        }
        if (!self.allBound(n.b, &env)) {
            self.errorAt(node, `the type arguments of '${self.text(n.a)}' cannot be inferred here`);
            return nothing(ERROR);
        }
        if ((info.flags & INTRINSIC) != 0) {
            self.errorAt(node, "a compiler intrinsic cannot be used as a value");
            return nothing(ERROR);
        }
        if ((info.flags & UNSAFE) != 0) { self.requireUnsafe(node, "using an unsafe function as a value"); }
        let ordered = Env.new();
        for (const i of 0..self.ast.count(n.b)) {
            const name = self.ast.get(self.ast.item(n.b, i)).a;
            ordered.add(name, env.get(name)!);
        }
        const instance = self.instanceFor(node, id, self.owner(id), ordered);
        let types = Vector<u32>.new();
        types.append(&self.instances[instance as usize].parameters);
        types.push(self.instances[instance as usize].result);
        // Without captures, a function can take any form.
        const flags = kind == TypeKind.Function ? self.types.get(want).data : 0;
        const type = self.types.add(foreign ? TypeKind.ForeignFunction : TypeKind.Function, flags, &types);
        if (type != want && kind == TypeKind.Function && (info.flags & UNSAFE) == 0 && self.readsThrough(&types, want)) {
            return self.expr(self.wrapped(node, count), want);
        }
        return self.compute(Op.MakeClosure, 0, type, instance, 0, 0, node);
    }

    // Whether a function takes the values that the parameters of another type
    // refer to, such as `str` for `&str` or `&String`.
    private function readsThrough(self: &mut Compiler, given: []u32, want: u32): bool {
        if (self.types.get(want).count as usize != given.length) { return false; }
        for (const i of 0..given.length) {
            const (found, wanted) = (given[i], self.types.argument(want, i as u32));
            if (found == wanted) { continue; }
            if (i == given.length - 1 || self.types.kind(wanted) != TypeKind.Reference) { return false; }
            const plain = self.types.stripReferences(wanted);
            if (plain == found && self.isCopyable(plain)) { continue; }
            if (found != STR || self.viewMethod(plain, AS_STR) == null) { return false; }
        }
        return true;
    }

    // Whether a closure has no parameters if none are wanted.
    function takesNothing(self: &mut Compiler, node: u32, n: Node, known: []u32): bool {
        const count = self.ast.count(n.a);
        if (count == 0 || known.length > 0) { return true; }
        self.errorAt(node, `this function takes ${plural(count, "parameter")}, expected none`);
        return false;
    }

    // `sortBy` compares two items, `sortByKey` takes a function of one.
    private function keyHint(self: &mut Compiler, count: u32): String {
        const name = self.text(self.callee).toString();
        const isKnown = count == 1 && ["sortBy", "minBy", "maxBy"].contains(&name.asStr());
        return isKnown ? `, use '${name}Key' to order by one value of each item` : String.new();
    }

    // Lower a closure. Unknown parameter types are ANY, and an unknown result
    // is taken from the body. The flags are those of the wanted type.
    function closure(self: &mut Compiler, node: u32, n: Node, known: []u32, wanted: u32, flags: u32): Value {
        const count = self.ast.count(n.a);
        if (known.length > 0 && known.length != count as usize) {
            self.errorAt(node, `this function takes ${plural(count, "parameter")}, expected ${known.length}${self.keyHint(count)}`);
            return nothing(ERROR);
        }
        let params = Vector<u32>.new();
        for (const i of 0..count) {
            const id = self.ast.item(n.a, i);
            const param = self.ast.get(id);
            let type = param.b != 0 ? self.resolveValue(param.b) : ERROR;
            if (param.b == 0) {
                type = known.length > 0 ? known[i as usize] : ANY;
                if (type == ANY) { type = self.laterType(id, 0) ?? ANY; }
                if (type == ANY) {
                    self.errorAt(id, `the type of '${self.text(param.a)}' cannot be inferred, add an annotation`);
                    return nothing(ERROR);
                }
            }
            params.push(type);
        }
        const result = n.b != 0 ? self.resolve(n.b) : wanted;
        const module = self.frame.module;
        const env = self.frame.env.clone();
        const (diagnostics, errors) = (self.sources.diagnostics.length, self.sources.errors);
        const trial = self.frame.trial;
        const isOnce = ((flags & ONCE) != 0 || self.isLenient) && n.d == 1;
        const (facts, before) = (self.facts.length, self.instances.length);
        let frame = self.closureBody(node, n, &params, result, isOnce, (flags & (ONCE | OWNED)) == ONCE && n.d == 0, []);
        // The closure ends with its only call, so a result must not refer to it. This
        // is checked like for any other local variable.
        const mustTake = frame.takes || isOnce && !frame.captures.isEmpty() && frame.body.result != ANY && self.holdsBorrow(frame.body.result);
        if (mustTake && !trial && frame.laterResult == ANY && self.sources.errors == errors) {
            // Now it is known which variables to move into the body.
            self.facts.truncate(facts);
            self.dropClosures(before, self.instances.length);
            const taken = frame.captures.clone();
            frame = self.closureBody(node, n, &params, result, false, false, &taken);
        }
        if (frame.laterResult != ANY) {
            self.sources.diagnostics.truncate(diagnostics);
            self.sources.errors = errors;
            return self.closure(node, n, known, frame.laterResult, flags);
        }
        // The function that takes the closure would only repeat the error.
        const failed = result == ANY && self.sources.errors != errors;
        if (failed && !trial) { return nothing(ERROR); }
        const final_ = failed && trial ? self.laterType(node, 1)! : frame.body.result == ANY ? VOID : frame.body.result;
        const captures = frame.captures;
        if (trial) {
            params.push(final_);
            const type = self.types.add(TypeKind.Function, (n.d == 1 ? OWNED : 0) | flags, &params);
            return self.placeValue(self.local(EMPTY, type, true, node));
        }
        self.instances.push(Instance {
            kind: InstanceKind.Closure,
            node: node,
            module: module,
            env: env,
            name: String.from("closure"),
            parameters: Vector.from(&params),
            result: final_,
            exported: false,
            body: frame.body,
        });
        const instance = self.instances.length as u32 - 1;
        params.push(final_);
        const owned = n.d == 1 || (flags & OWNED) != 0;
        if (owned && n.d == 0 && captures.length > 0) {
            const name = self.text(captures[0].name);
            self.errorAt(node, `this function must own '${name}', write 'move' before its parameters`);
            return nothing(ERROR);
        }
        if ((flags & SHAREABLE) != 0) {
            for (const capture of &captures) {
                const name = self.text(capture.name).toString();
                if (!self.isThreadSafe(capture.type)) {
                    self.errorAt(node, `'${name}' cannot be used by other threads because ${self.describe(capture.type)} is not ThreadSafe`);
                    return nothing(ERROR);
                }
                if (capture.changed && !owned) {
                    self.errorAt(node, `threads cannot change '${name}' together, use a Mutex or an atomic`);
                    return nothing(ERROR);
                }
            }
        }
        const type = self.types.add(TypeKind.Function, (owned ? OWNED : 0) | flags & (SHAREABLE | ONCE), &params);
        if (owned) {
            let values = Vector<u32>.new();
            for (const capture of &captures) { values.push(self.use(self.placeValue(capture.place), node)); }
            const list = self.frame.body.addList(&values);
            return self.compute(Op.MakeClosure, 1, type, instance, 0, list, node);
        }
        let environment: u32 = 0;
        let references = Vector<u32>.new();
        if (captures.length > 0) {
            const pointer = self.types.pointer(VOID, true);
            let items = Vector<u32>.new();
            for (const capture of &captures) {
                const reference = self.borrow(capture.place, capture.changed, node);
                references.push(self.use(reference, node));
                items.push(self.use(self.retype(reference, pointer, node), node));
            }
            const array = self.types.add(TypeKind.Array, items.length as u32, [pointer]);
            const list = self.frame.body.addList(&items);
            const storage = self.compute(Op.Aggregate, 0, array, list, 0, 0, node);
            const reference = self.borrow(storage.place, true, node);
            environment = self.use(self.retype(reference, pointer, node), node);
        }
        const borrowed = self.frame.body.addList(&references);
        return self.compute(Op.MakeClosure, 0, type, instance, environment, borrowed, node);
    }

    // Lower the body of a closure. It starts by moving the variables in `taken` out
    // of the closure.
    private function closureBody(self: &mut Compiler, node: u32, n: Node, params: []u32, result: u32, isOnce: bool, couldOwn: bool, taken: []Capture): Frame {
        const trial = self.frame.trial;
        self.begin(Frame.new(self.frame.module, self.frame.env.clone(), result));
        self.frame.isClosure = true;
        self.frame.isOnce = isOnce;
        self.frame.couldOwn = couldOwn;
        self.frame.trial = trial;
        self.frame.inferResult = result == ANY;
        for (const i of 0..params.length) { self.parameter(self.ast.item(n.a, i as u32), params[i]); }
        for (const item of taken) {
            const captured = self.frame.capture(item.place, item.type, item.name);
            const local = self.local(item.name, item.type, item.changed, node);
            const kind = self.isCopyable(item.type) ? OperandKind.Copy : OperandKind.Move;
            self.initialize(local, self.frame.body.addOperand(kind, item.type, captured as u64), node);
            self.schedule(local);
            // Parameters with the same name come first.
            self.frame.bindings.insert(0, Binding { name: item.name, place: local, type: item.type, narrowed: false, node });
        }
        self.frame.body.taken = taken.length as u32;
        if (self.ast.get(n.c).kind == Kind.Block) {
            self.functionBodyOf(n.c, node);
        } else {
            self.returnExpression(n.c, result);
        }
        return self.finish();
    }

    // Lower a function that consists of one expression.
    function returnExpression(self: &mut Compiler, body: u32, result: u32): void {
        const mark = self.frame.cleanups.length;
        const value = result == VOID ? self.raw(body, ANY) : self.expr(body, result);
        if (self.frame.inferResult && value.type != NEVER) { self.setResult(value.type); }
        const returned = self.frame.body.result == VOID ? nothing(VOID) : value;
        self.leaveFunction(returned, body);
        self.frame.cleanups.truncate(mark);
    }

    // Remember which block ends the function, and what it returns.
    function endsWith(self: &mut Compiler, body: u32, result: u32): void {
        self.frame.ending = body;
        self.frame.wanted = result;
    }

    // Report a last expression that has no `return`.
    function wantReturn(self: &mut Compiler, node: u32, what: str): void {
        const n = self.ast.get(node);
        self.errorAt(node, `use 'return' to return a value from a ${what}`);
        const text = self.sourceText(node);
        self.sources.suggest(n.start, n.start, n.end, `return ${text};`);
    }

    function functionBodyOf(self: &mut Compiler, body: u32, node: u32): void {
        self.endsWith(body, self.frame.inferResult ? ANY : self.frame.body.result);
        const value = self.block(body, VOID);
        const block = self.ast.get(body);
        if (value.type != VOID && value.type != NEVER && value.type != ERROR && block.b != 0) {
            self.wantReturn(block.b, "block");
            if (self.frame.inferResult) { self.setResult(value.type); }
            return;
        }
        if (!self.frame.live) { return; }
        if (self.frame.inferResult) { self.setResult(VOID); }
        const result = self.frame.body.result;
        const done = self.success(result, node);
        if (done != null) { return self.leaveFunction(done!, node); }
        if (result != VOID && result != ERROR) {
            self.errorAt(node, `this function can end without returning ${self.describe(result)}`);
        }
        self.leaveFunction(nothing(VOID), node);
    }

    // Fix the inferred result type of a closure.
    function setResult(self: &mut Compiler, type: u32): void {
        self.frame.inferResult = false;
        self.frame.body.result = type;
        self.setType(1, type);
        self.frame.body.locals[0].needsDrop = false;
    }

    // Convert `&T` to `&dyn Interface`.
    function makeDynamic(self: &mut Compiler, node: u32, value: Value, want: u32): Value {
        const type = self.types.argument(value.type, 0);
        const dynamic = self.types.argument(want, 0);
        if (self.types.isMutable(want) && !self.types.isMutable(value.type)) {
            return self.mismatch(node, value.type, want);
        }
        const interface_ = self.types.get(dynamic).data;
        const items = self.types.argumentList(dynamic);
        if (!self.implementsInterface(type, interface_, &items)) {
            const name = self.text(self.ast.get(interface_).a).toString();
            self.lacks(node, type, &name);
            return nothing(ERROR);
        }
        const table = self.methodTable(node, type, dynamic);
        const operand = self.use(value, node);
        return self.compute(Op.MakeDyn, 0, want, operand, table, 0, node);
    }

    // Method tables cannot hold generic methods and methods that take `self`
    // by value.
    private function isDispatchable(self: &Compiler, method: Node): bool {
        if (method.b != 0 || self.ast.count(method.c) == 0) { return false; }
        return self.ast.get(self.ast.get(self.ast.item(method.c, 0)).b).kind == Kind.TypeReference;
    }

    private function methodTable(self: &mut Compiler, node: u32, type: u32, dynamic: u32): u32 {
        if (self.frame.trial) { return 0; }
        for (const i of 0..self.tables.length) {
            const table = &self.tables[i];
            if (table.type == type && table.contract == dynamic) { return i as u32; }
        }
        let methods = Vector<u32>.new();
        const list = self.ast.get(self.types.get(dynamic).data).c;
        for (const i of 0..self.ast.count(list)) {
            const declared = self.ast.get(self.ast.item(list, i));
            if (!self.isDispatchable(declared)) {
                methods.push(NO_METHOD);
                continue;
            }
            const method = self.findMethod(type, declared.a);
            if (method == null) {
                methods.push(NO_METHOD);
                continue;
            }
            methods.push(self.instance(method!.node, method!.module, method!.env));
        }
        self.tables.push(MethodTable { type: type, contract: dynamic, methods: methods });
        return self.tables.length as u32 - 1;
    }

    // Copy a value, or clone it when it owns something.
    private function duplicate(self: &mut Compiler, value: Value, node: u32): Value {
        if (self.isCopyable(value.type)) {
            const operand = self.frame.body.addOperand(OperandKind.Copy, value.type, value.place as u64);
            return self.compute(Op.Assign, 0, value.type, operand, 0, 0, node);
        }
        if (self.types.kind(value.type) == TypeKind.Tuple) {
            let operands = Vector<u32>.new();
            for (const i of 0..self.types.get(value.type).count) {
                const type = self.types.argument(value.type, i);
                const part = self.placeValue(self.project(value.place, Projection.Field, i, 0, type));
                const copy = self.duplicate(part, node);
                if (copy.type == ERROR) { return copy; }
                operands.push(self.hold(copy, true, node));
            }
            return self.compute(Op.Aggregate, 0, value.type, self.frame.body.addList(&operands), 0, 0, node);
        }
        const method = self.findMethod(value.type, CLONE);
        if (method == null) {
            self.lacks(node, value.type, "Clone");
            return nothing(ERROR);
        }
        return self.callMethod(node, method!, value);
    }

    // Reflection

    // Call `visitor.field(name, &value)` for every public field, or for the
    // payload of the active variant. Each call has the type of its field.
    private function visitFields(self: &mut Compiler, node: u32, types: []u32, operands: []u32): Value {
        if (self.isUnion(types[0])) {
            self.errorAt(node, `the active field of ${self.describe(types[0])} is unknown`);
            return nothing(ERROR);
        }
        const target = self.types.get(types[0]);
        const value = self.project(self.operandPlace(operands[0], node), Projection.Dereference, 0, 0, types[0]);
        const visitor = self.placeValue(self.project(self.operandPlace(operands[1], node), Projection.Dereference, 0, 0, types[1]));
        if (target.kind == TypeKind.Struct) {
            const fields = self.ast.get(target.data).c;
            for (const i of 0..self.ast.count(fields)) {
                const field = self.ast.get(self.ast.item(fields, i));
                if ((field.c & PRIVATE) != 0) { continue; }
                const type = self.fieldType(types[0], i);
                self.visitField(node, visitor, field.a, self.project(value, Projection.Field, i, 0, type), type);
            }
        } else if (target.kind == TypeKind.Tuple) {
            for (const i of 0..target.count) {
                const type = self.types.argument(types[0], i);
                const name = self.symbols.add(`${i}`);
                self.visitField(node, visitor, name, self.project(value, Projection.Field, i, 0, type), type);
            }
        } else if (target.kind == TypeKind.Enum) {
            const end = self.label();
            for (const v of 0..self.fieldCount(types[0])) {
                const payload = self.payload(types[0], v);
                const next = self.label();
                self.branch(self.hasVariant(node, value, target.data, v), next, node);
                const names = self.variantNode(types[0], v).b;
                for (const i of 0..payload.length) {
                    const name = self.ast.get(self.ast.item(names, i as u32)).a;
                    const place = self.project(value, Projection.Payload, i as u32, v, payload[i]);
                    self.visitField(node, visitor, name, place, payload[i]);
                }
                self.jump(end, node);
                self.place(next, node);
            }
            self.place(end, node);
        } else if (target.kind == TypeKind.Array) {
            const view = self.sliceOf(self.placeValue(value), false, node);
            const place = self.materialize(view!, node);
            self.visitField(node, visitor, self.symbols.add(""), place, view!.type);
        }
        return nothing(VOID);
    }

    private function hasVariant(self: &mut Compiler, node: u32, value: u32, declaration: u32, variant: u32): u32 {
        const tag = self.use(self.compute(Op.Tag, 0, I64, value, 0, 0, node), node);
        const wanted = self.integer(I64, unsafe { bitCast<i64, u64>(self.discriminant(declaration, variant)) }).operand;
        return self.use(self.compute(Op.Binary, Tok.EqualEqual as u32, BOOL, tag, wanted, 0, node), node);
    }

    private function visitField(self: &mut Compiler, node: u32, visitor: Value, name: u32, place: u32, type: u32): void {
        const found = self.findMethod(visitor.type, FIELD);
        const declared = found == null ? 0 as u32 : self.ast.get(found!.node).b;
        if (found == null || self.ast.count(declared) != 1) {
            self.errorAt(node, `${self.describe(visitor.type)} needs a method 'field<T>(self: &mut Self, name: str, value: &T): void'`);
            return;
        }
        let method = found!;
        method.env.add(self.ast.get(self.ast.item(declared, 0)).a, type);
        const reference = self.borrow(place, false, node);
        self.callWith(node, method, visitor, [self.constant(OperandKind.Text, STR, name as u64), reference]);
    }

    private function variantName(self: &mut Compiler, node: u32, type: u32, operand: u32): Value {
        const declaration = self.types.get(type).data;
        if (self.types.kind(type) != TypeKind.Enum) {
            return self.constant(OperandKind.Text, STR, self.symbols.add("") as u64);
        }
        const value = self.project(self.operandPlace(operand, node), Projection.Dereference, 0, 0, type);
        const result = self.local(EMPTY, STR, true, node);
        const end = self.label();
        for (const v of 0..self.fieldCount(type)) {
            const next = self.label();
            self.branch(self.hasVariant(node, value, declaration, v), next, node);
            const name = self.constant(OperandKind.Text, STR, self.variantNode(type, v).a as u64).operand;
            self.emit(Op.Assign, 0, result, name, 0, 0, node);
            self.jump(end, node);
            self.place(next, node);
        }
        self.emit(Op.Unreachable, 0, 0, 0, 0, 0, node);
        self.frame.live = false;
        self.place(end, node);
        return self.placeValue(result);
    }

    // Intrinsics

    private function intrinsic(self: &mut Compiler, node: u32, declaration: u32, types: []u32, operands: []u32, result: u32): Value {
        const name = self.ast.get(declaration).a;
        const text = self.text(name).toString();
        if (text == "needsDrop") { return self.integer(BOOL, self.needsDrop(types[0]) ? 1 : 0); }
        if (text == "assert") {
            const good = self.label();
            const bad = self.label();
            self.branch(operands[0], bad, node);
            self.jump(good, node);
            self.place(bad, node);
            self.emit(Op.Intrinsic, 0, 0, self.symbols.add("panic"), self.frame.body.addList([operands[1]]), 0, node);
            self.emit(Op.Unreachable, 0, 0, 0, 0, 0, node);
            self.frame.live = false;
            self.place(good, node);
            return nothing(VOID);
        }
        if (text == "requireApart") {
            // Nothing happens to the function here, so it can still be called.
            const visitor = self.frame.body.operands[operands[0]];
            if (visitor.kind == OperandKind.Move) { self.frame.body.operands[operands[0]] = { ...visitor, kind: OperandKind.Copy }; }
        }
        if (text == "typeName") {
            const symbol = self.symbols.add(&self.describe(types[0]));
            return self.constant(OperandKind.Text, STR, symbol as u64);
        }
        if (text == "copyOf") {
            const pointer = self.operandPlace(operands[0], node);
            const place = self.project(pointer, Projection.Dereference, 0, 0, types[0]);
            return self.duplicate(self.placeValue(place), node);
        }
        if (text.startsWith("embed")) { return self.embed(node, &text, declaration, self.frame.body.operand(operands[0])); }
        if (text == "visitFields") { return self.visitFields(node, types, operands); }
        if (text == "variantName") { return self.variantName(node, types[0], operands[0]); }
        if (text == "pointerRead" || text == "pointerWrite" || text == "dropInPlace") {
            const pointer = self.operandPlace(operands[0], node);
            const place = self.project(pointer, Projection.Dereference, 0, 0, types[0]);
            if (text == "pointerRead") {
                const operand = self.frame.body.addOperand(OperandKind.Copy, types[0], place as u64);
                return self.compute(Op.Assign, 0, types[0], operand, 0, 0, node);
            }
            if (text == "pointerWrite") {
                self.emit(Op.Assign, 0, place, operands[1], 0, 0, node);
            } else if (self.needsDrop(types[0])) {
                self.requireDrop(types[0]);
                self.emit(Op.DropValue, 0, place, 0, 0, 0, node);
            }
            return nothing(VOID);
        }
        const list = self.frame.body.addList(operands);
        const arguments = self.frame.body.addList(types);
        if (result != VOID && result != NEVER) {
            return self.compute(Op.Intrinsic, 0, result, name, list, arguments, node);
        }
        self.emit(Op.Intrinsic, 0, 0, name, list, arguments, node);
        if (result == NEVER) {
            self.emit(Op.Unreachable, 0, 0, 0, 0, 0, node);
            self.frame.live = false;
        }
        return nothing(result);
    }

    // Store an operand so that a place can start from it.
    function operandPlace(self: &mut Compiler, operand: u32, node: u32): u32 {
        const type = self.frame.body.operand(operand).type;
        return self.materialize(Value { place: 0, operand: operand, type: type }, node);
    }
}
