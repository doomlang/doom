// Building blocks for lowering: locals, places, operands, coercions, and
// scope cleanup.
import { Kind, MUTABLE, READONLY } from "./ast.dm";
import { Binding, Cleanup, CleanupKind, Compiler } from "./compiler.dm";
import { Body, Instruction, Local, Op, OperandKind, Place, Projection } from "./mir.dm";
import { AS_MUT_SLICE, AS_SLICE, AS_STR, CLONE, EMPTY, NEXT, RANGE, RESULT, STRING } from "./symbols.dm";
import { CERTAIN } from "./source.dm";
import { ANY, BOOL, ERROR, NEVER, NULL, ONCE, OWNED, SHAREABLE, STR, TypeKind, U8, USIZE, VOID } from "./types.dm";

// The result of lowering an expression. A place can be read later, while an
// operand is a constant. Both are 0 for void and diverging expressions.
export struct Value {
    place: u32;
    operand: u32;
    type: u32;
}

export function nothing(type: u32): Value {
    return Value { place: 0, operand: 0, type: type };
}

export struct Snapshot {
    locals: usize;
    places: usize;
    steps: usize;
    operands: usize;
    lists: usize;
    code: usize;
    labels: usize;
    cleanups: usize;
    diagnostics: usize;
    errors: u32;
    live: bool;
}

extend Compiler {
    function emit(self: &mut Compiler, op: Op, kind: u32, dest: u32, a: u32, b: u32, c: u32, node: u32): void {
        if (!self.frame.live) { return; }
        self.frame.body.code.push(Instruction { op: op, kind: kind, dest: dest, a: a, b: b, c: c, node: node });
    }

    function label(self: &mut Compiler): u32 {
        self.frame.body.labels.push(false);
        return self.frame.body.labels.length as u32 - 1;
    }

    function jump(self: &mut Compiler, label: u32, node: u32): void {
        if (!self.frame.live) { return; }
        self.frame.body.labels[label as usize] = true;
        self.emit(Op.Jump, 0, 0, label, 0, 0, node);
        self.frame.live = false;
    }

    // Continue when the condition holds and go to the label otherwise.
    function branch(self: &mut Compiler, condition: u32, otherwise: u32, node: u32): void {
        if (!self.frame.live) { return; }
        const known = self.frame.body.operand(condition);
        if (known.kind == OperandKind.Integer) {
            if (known.value == 0) { self.jump(otherwise, node); }
            return;
        }
        self.frame.body.labels[otherwise as usize] = true;
        self.emit(Op.Branch, 0, 0, condition, otherwise, 0, node);
    }

    function place(self: &mut Compiler, label: u32, node: u32): void {
        if (self.frame.body.labels[label as usize]) { self.frame.live = true; }
        self.emit(Op.Label, 0, 0, label, 0, 0, node);
    }

    // Create a local without scheduling its destruction.
    function local(self: &mut Compiler, name: u32, type: u32, mutable: bool, node: u32): u32 {
        const needsDrop = self.needsDrop(type);
        if (needsDrop) { self.requireDrop(type); }
        self.frame.body.locals.push(Local {
            name: name,
            type: type,
            node: node,
            mutable: mutable,
            temporary: name == EMPTY,
            needsDrop: needsDrop,
        });
        const local = self.frame.body.locals.length as u32 - 1;
        self.frame.body.places.push(Place { local: local, first: 0, count: 0, type: type, isGlobal: false });
        return self.frame.body.places.length as u32 - 1;
    }

    // Compile the `drop` methods that destroying a type calls.
    function requireDrop(self: &mut Compiler, type: u32): void {
        if (self.frame.trial || self.dropped.has(type) || !self.needsDrop(type)) { return; }
        self.dropped.set(type, true);
        const method = self.dropMethod(type);
        if (method != null) { self.instance(method!.node, method!.module, method!.env); }
        for (const part of self.parts(type).intoIterator()) { self.requireDrop(part); }
    }

    function schedule(self: &mut Compiler, place: u32): void {
        const local = self.frame.body.place(place).local;
        self.frame.cleanups.push(Cleanup { kind: CleanupKind.Drop, id: local, bindings: 0 });
    }

    // A temporary that lives until the end of the statement.
    function temporary(self: &mut Compiler, type: u32, node: u32): u32 {
        const place = self.local(EMPTY, type, true, node);
        self.schedule(place);
        return place;
    }

    function project(self: &mut Compiler, base: u32, kind: Projection, index: u32, variant: u32, type: u32): u32 {
        return self.frame.body.project(base, kind, index, variant, type);
    }

    function placeValue(self: &Compiler, place: u32): Value {
        return Value { place: place, operand: 0, type: self.frame.body.place(place).type };
    }

    function constant(self: &mut Compiler, kind: OperandKind, type: u32, value: u64): Value {
        return Value { place: 0, operand: self.frame.body.addOperand(kind, type, value), type: type };
    }

    function integer(self: &mut Compiler, type: u32, value: u64): Value {
        return self.constant(OperandKind.Integer, type, value);
    }

    // Write an initialized value to an uninitialized place.
    function initialize(self: &mut Compiler, dest: u32, operand: u32, node: u32): void {
        self.emit(Op.Assign, 0, dest, operand, 0, 0, node);
        self.markLive(dest, node);
    }

    function markLive(self: &mut Compiler, dest: u32, node: u32): void {
        const place = self.frame.body.place(dest);
        if (!place.isGlobal && place.count == 0 && self.frame.body.locals[place.local as usize].needsDrop) {
            self.emit(Op.Live, 0, dest, 0, 0, 0, node);
        }
    }

    // Produce a result in a fresh temporary. The instruction names the place
    // through its `dest` field.
    function compute(self: &mut Compiler, op: Op, kind: u32, type: u32, a: u32, b: u32, c: u32, node: u32): Value {
        const dest = self.temporary(type, node);
        self.emit(op, kind, dest, a, b, c, node);
        self.markLive(dest, node);
        return self.placeValue(dest);
    }

    // Read a value for use by an instruction. Places are copied, reborrowed,
    // or moved depending on their type.
    function use(self: &mut Compiler, value: Value, node: u32): u32 {
        if (value.place == 0) {
            if (value.operand != 0) { return value.operand; }
            return self.frame.body.addOperand(OperandKind.Zero, value.type, 0);
        }
        const kind = self.types.kind(value.type);
        const isView = kind == TypeKind.Reference || kind == TypeKind.Slice;
        const advances = !isView && kind == TypeKind.Struct && self.canAdvance(self.outer.length, value.place) && self.advances(value.type);
        if (advances) { self.advanced.set(node, true); }
        if (isView || !advances && self.isCopyable(value.type)) {
            return self.frame.body.addOperand(OperandKind.Copy, value.type, value.place as u64);
        }
        self.checkMove(value.place, node);
        return self.frame.body.addOperand(OperandKind.Move, value.type, value.place as u64);
    }

    // Whether a type is an iterator, which `next` changes. Ranges are plain values.
    private function advances(self: &mut Compiler, type: u32): bool {
        const method = self.findMethod(type, NEXT) ?? return false;
        if (self.types.get(type).data == self.preludeType(RANGE)) { return false; }
        const params = self.ast.get(method.node).c;
        if (self.ast.count(params) != 1) { return false; }
        const given = self.ast.get(self.ast.get(self.ast.item(params, 0)).b);
        return given.kind == Kind.TypeReference && given.b == 1;
    }

    // Whether someone can take items out of the iterator in a place. A silent
    // copy would start over, so such an iterator moves like an owner.
    private function canAdvance(self: &Compiler, depth: usize, id: u32): bool {
        const body = self.bodyAt(depth);
        const place = body.place(id);
        if (place.isGlobal) { return false; }
        const local = &body.locals[place.local as usize];
        if (local.name == EMPTY && place.count == 0) { return false; }
        let (answer, owner) = (local.mutable, local.type);
        for (const i of 0..place.count) {
            const step = body.step(place, i);
            if (step.kind == Projection.Capture) {
                const captures = depth == self.outer.length ? &self.frame.captures : &self.outer[depth].captures;
                answer = self.canAdvance(depth - 1, captures[step.index].place);
            }
            if (step.kind == Projection.Dereference && self.types.kind(owner) == TypeKind.Reference) { answer = self.types.isMutable(owner); }
            owner = step.type;
        }
        return answer;
    }

    // Report a move out of the variable of a loop that only borrows its items.
    private function isLent(self: &mut Compiler, local: u32, node: u32, type: str): bool {
        const lender = *(self.frame.lenders.get(self.frame.body.locals[local as usize].node) ?? return false);
        const (start, end) = (self.ast.get(node).start, self.ast.get(lender).end);
        self.errorAt(node, `cannot move ${type} out of a reference, loop over '${self.sourceText(lender)}.intoIterator()' to own the items`);
        self.sources.suggest(start, end, end, ".intoIterator()".toString());
        return true;
    }

    private function checkMove(self: &mut Compiler, id: u32, node: u32): void {
        const place = self.frame.body.place(id);
        const type = self.describe(place.type);
        const clones = self.findMethod(place.type, CLONE) != null;
        const advances = !clones && self.isCopyable(place.type);
        const advice = advances ? "write '&mut' before it to take items out of it, or copy it with 'clone()'" : self.isOption(place.type) ? "borrow it with '&', or call 'asRef()' to use what is inside" : clones ? "borrow it with '&' or copy it with 'clone()'" : "borrow it with '&' or use 'replace'";
        if (place.isGlobal) {
            self.errorAt(node, `cannot move ${type} out of a global`);
            return;
        }
        let owner = self.frame.body.locals[place.local as usize].type;
        for (const i of 0..place.count) {
            const step = self.frame.body.step(place, i);
            if (step.kind == Projection.Capture && self.frame.isOnce) {
                self.frame.takes = true;
                continue;
            }
            if (step.kind == Projection.Capture) {
                if (self.frame.couldOwn) {
                    self.errorAt(node, `this function can only give away ${type} if it owns it, write 'move' before its parameters`);
                    return;
                }
                self.errorAt(node, `cannot move captured ${type} out of its scope, a closure can run more than once${clones || advances ? ", copy it with 'clone()'" : ""}`);
                if (clones) { self.suggestClone(node); }
                return;
            }
            if (step.kind == Projection.Dereference) {
                if (self.isLent(place.local, node, &type)) { return; }
                self.errorAt(node, `cannot move ${type} out of a reference, ${advice}`);
                if (clones) { self.suggestClone(node); }
                return;
            }
            if (step.kind == Projection.Index) {
                self.errorAt(node, `cannot move ${type} out of an array element, ${advice}`);
                if (clones) { self.suggestClone(node); }
                return;
            }
            if (self.dropMethod(owner) != null) {
                self.errorAt(node, `cannot move a field out of ${self.describe(owner)} because it has a 'drop' method`);
                return;
            }
            owner = step.type;
        }
    }

    // Give a value an address.
    function materialize(self: &mut Compiler, value: Value, node: u32): u32 {
        if (value.place != 0) { return value.place; }
        const dest = self.temporary(value.type, node);
        if (value.operand != 0) { self.initialize(dest, value.operand, node); }
        return dest;
    }

    // Copy a readable place so later side effects cannot change it.
    function stabilize(self: &mut Compiler, value: Value, next: u32, node: u32): Value {
        if (value.place == 0 || self.isSimple(next) || !self.isCopyable(value.type)) { return value; }
        const place = self.frame.body.place(value.place);
        if (!place.isGlobal && self.frame.body.locals[place.local as usize].temporary && place.count == 0) { return value; }
        const operand = self.use(value, node);
        return self.compute(Op.Assign, 0, value.type, operand, 0, 0, node);
    }

    // Whether an expression only reads names, members, and constants.
    function isSimple(self: &Compiler, node: u32): bool {
        const n = self.ast.get(node);
        return match (n.kind) {
            None | Int | Float | Str | CStr | Bool | Null | Name => true,
            Member | Unary | Cast | Borrow | Deref => self.isSimple(n.a),
            Binary => self.isSimple(n.a) && self.isSimple(n.b),
            _ => false,
        };
    }

    // Follow references to the place they lead to.
    function follow(self: &mut Compiler, value: Value, node: u32): Value {
        let result = value;
        while (self.types.kind(result.type) == TypeKind.Reference) { result = self.dereference(result, node); }
        return result;
    }

    function dereference(self: &mut Compiler, value: Value, node: u32): Value {
        const inner = self.types.argument(value.type, 0);
        const base = self.materialize(value, node);
        return self.placeValue(self.project(base, Projection.Dereference, 0, 0, inner));
    }

    function borrow(self: &mut Compiler, place: u32, exclusive: bool, node: u32): Value {
        const type = self.types.reference(self.frame.body.place(place).type, exclusive);
        return self.compute(Op.Borrow, exclusive ? 1 : 0, type, place, 0, 0, node);
    }

    // Report an error unless a place can be changed.
    function requireMutable(self: &mut Compiler, id: u32, node: u32): bool {
        return self.changePlace(self.outer.length, id, node);
    }

    // Check a place of the frame at a nesting depth and mark the captures it
    // goes through as changed.
    private function changePlace(self: &mut Compiler, depth: usize, id: u32, node: u32): bool {
        const place = self.bodyAt(depth).place(id);
        let index = place.count;
        while (index > 0) {
            index -= 1;
            const step = self.bodyAt(depth).step(place, index);
            if (step.kind == Projection.Capture) { return self.changeCapture(depth, step.index, node); }
            const holder = index > 0
                ? self.bodyAt(depth).step(place, index - 1).type
                : place.isGlobal ? ERROR : self.bodyAt(depth).locals[place.local as usize].type;
            if (step.kind == Projection.Field && !self.checkWritable(holder, step.index, node)) { return false; }
            const isView = (self.types.kind(holder) == TypeKind.Slice || self.types.kind(holder) == TypeKind.Pointer) && step.kind == Projection.Index;
            if (step.kind != Projection.Dereference && !isView) { continue; }
            if (holder == ERROR || self.types.isMutable(holder)) { return true; }
            const reader = depth != self.outer.length ? null : self.frame.readers.get(place.local);
            if (reader != null && !place.isGlobal && index == 0) {
                self.errorAt(node, `${self.describe(*reader!)} shares its value only for reading, put what changes in a 'Cell' or 'Mutex'`);
                return false;
            }
            const message = `cannot change data behind ${self.describe(holder)}`;
            const isLocal = depth == self.outer.length && !place.isGlobal && index == 0;
            self.readOnly(node, isLocal ? self.frame.body.locals[place.local as usize].node : 0, message);
            return false;
        }
        if (place.isGlobal) {
            const global = self.ast.get(self.instances[place.local as usize].node);
            if ((global.d & MUTABLE) != 0) { return true; }
            self.errorAt(node, `cannot change constant '${self.text(global.a)}'`);
            return false;
        }
        const local = self.bodyAt(depth).locals[place.local as usize];
        if (local.mutable) { return true; }
        if (local.name == EMPTY) {
            self.errorAt(node, "cannot change a value bound by a pattern");
        } else {
            const name = self.text(local.name);
            const isParameter = self.ast.get(local.node).kind == Kind.Param;
            const hint = isParameter ? `, begin with 'let ${name} = ${name};' to change your own` : "";
            self.errorAt(node, `cannot change '${name}' because it is not declared with 'let'${hint}`);
            self.suggestLet(node, local.node);
        }
        return false;
    }

    private function changeCapture(self: &mut Compiler, depth: usize, index: u32, node: u32): bool {
        if (depth == self.outer.length) {
            self.frame.captures[index as usize].changed = true;
            return self.changePlace(depth - 1, self.frame.captures[index as usize].place, node);
        }
        self.outer[depth].captures[index as usize].changed = true;
        return self.changePlace(depth - 1, self.outer[depth].captures[index as usize].place, node);
    }

    private function bodyAt(self: &Compiler, depth: usize): &Body {
        return depth == self.outer.length ? &self.frame.body : &self.outer[depth].body;
    }

    // Readonly fields can only change in the module that declares them.
    private function checkWritable(self: &mut Compiler, holder: u32, index: u32, node: u32): bool {
        const ty = self.types.get(holder);
        if (ty.kind != TypeKind.Struct || self.owner(ty.data) == self.frame.module) { return true; }
        const field = self.ast.get(self.ast.item(self.ast.get(ty.data).c, index));
        if ((field.c & READONLY) == 0) { return true; }
        self.errorAt(node, `field '${self.text(field.a)}' is readonly outside its module`);
        return false;
    }

    // Conversions

    function mismatch(self: &mut Compiler, node: u32, found: u32, want: u32): Value {
        // Types with a mistake inside were already reported.
        if (!self.types.hasError(found) && !self.types.hasError(want) && !self.orderMismatch(node, found, want)) {
            const hint = self.conversionHint(node, found, want);
            self.errorAt(node, `${self.neverFits(found, want) ? CERTAIN : ""}expected ${self.describe(want)}, found ${self.describe(found)}${hint.0}`);
            if (hint.1 != "") {
                const at = self.ast.get(node);
                const isWhole = hint.1.endsWith(")") && !hint.1.startsWith(".");
                const place = hint.1.startsWith(".") ? at.end : at.start;
                self.suggestChange(node, place, isWhole ? at.end : place, hint.1);
            }
        }
        return nothing(ERROR);
    }

    // Suggest a change of an expression that was just reported. `{ name }` in a
    // struct needs the name of the field then.
    function suggestChange(self: &mut Compiler, node: u32, start: u32, end: u32, text: String): void {
        const given = self.ast.get(node);
        const at = given.kind == Kind.Position ? self.ast.get(given.a) : given;
        if (at.kind != Kind.Name || at.d == 0) { return self.sources.suggest(at.start, start, end, text); }
        const name = self.text(at.a).toString();
        const isAfter = start == at.end && start == end;
        self.sources.suggest(at.start, start, end, isAfter ? `: ${name}${text}` : `${name}: ${text}`);
    }

    // Whether types differ even if their type parameters are something else.
    private function neverFits(self: &Compiler, found: u32, want: u32): bool {
        if (self.standIns.isEmpty()) { return false; }
        const (left, right) = (self.types.stripReferences(found), self.types.stripReferences(want));
        if (self.isStandIn(left) || self.isStandIn(right)) { return false; }
        const (a, b) = (self.types.get(left), self.types.get(right));
        const isNamed = a.kind == TypeKind.Struct || a.kind == TypeKind.Enum;
        return a.kind != b.kind || isNamed && a.data != b.data;
    }

    // How to convert a value, and text that does it before or after the value.
    private function conversionHint(self: &mut Compiler, node: u32, found: u32, want: u32): (String, String) {
        const n = self.ast.get(node);
        const isSimple = match (n.kind == Kind.Position ? self.ast.get(n.a).kind : n.kind) { Name | Member | Call | Index | Str | Template => true, _ => false };
        const hint = (text: String, change: str) => (text, String.from(isSimple ? change : ""));
        if (self.types.kind(found) == TypeKind.Enum && self.types.get(found).data == self.types.get(want).data && self.types.kind(want) == TypeKind.Enum) {
            // An optional reference, or a Result with one, where the value is expected.
            const (from, to) = (self.types.argumentList(found), self.types.argumentList(want));
            const isLent = from.length > 0 && self.types.kind(from[0]) == TypeKind.Reference && self.types.argument(from[0], 0) == to[0];
            const fits = isLent && from[1..] == to[1..] && self.findMethod(found, self.symbols.add("cloned")) != null;
            if (fits) { return hint(`, copy the value with 'cloned()'`, ".cloned()"); }
        }
        if (self.types.kind(want) == TypeKind.Reference && self.types.argument(want, 0) == found) {
            const sign = self.types.isMutable(want) ? "&mut " : "&";
            return hint(`, borrow it with '${sign.trim()}'`, sign);
        }
        if (self.isDeclared(found, RESULT) && self.isDeclared(want, RESULT) && self.types.argument(found, 0) == self.types.argument(want, 0)) {
            return (`, change the error with 'mapErr(...)', or pass it on with '?'`, String.new());
        }
        if (self.isDeclared(want, RESULT) && self.types.argument(want, 0) == found) {
            return (`, write 'Ok(...)'`, isSimple ? `Ok(${self.sources.textOf(n.start, n.end)})` : String.new());
        }
        const isNumber = (type: u32): bool => self.types.isInteger(type) || self.types.isFloat(type);
        if (isNumber(found) && isNumber(want)) { return (`, convert it with 'as ${self.describe(want)}'`, String.new()); }
        const inner = self.types.stripReferences(found);
        if (inner != want && isNumber(inner) && isNumber(want)) { return (`, read and convert it with '*${self.sourceText(node)} as ${self.describe(want)}'`, String.new()); }
        if (want == BOOL) {
            if (self.isOption(inner)) { return (String.from(", compare it with 'null'"), String.new()); }
            if (self.isDeclared(inner, RESULT)) { return hint(String.from(", call 'isOk()'"), ".isOk()"); }
        }
        if (self.isOption(inner) && self.types.argument(inner, 0) == want) {
            return (String.from(", use '??' for another value or '!' to stop when it is null"), String.new());
        }
        if (self.isDeclared(inner, RESULT) && self.types.argument(inner, 0) == want) {
            return (String.from(", pass the error on with '?', or stop with 'expect(\"...\")'"), String.new());
        }
        const target = self.types.get(want);
        if (want == STR && self.findMethod(inner, self.symbols.add("toString")) != null) { return hint(`, call 'toString()'`, ".toString()"); }
        if (found == STR && target.kind == TypeKind.Struct && self.text(self.ast.get(target.data).a).endsWith("Listener")) {
            return (`, write '${self.describe(want)}.bind(host, port)?'`, String.new());
        }
        if (target.kind == TypeKind.Slice && self.types.argument(want, 0) == U8 && target.data == 0 && (inner == STR || self.isDeclared(inner, STRING))) {
            return hint(String.from(", call 'bytes()'"), ".bytes()");
        }
        if (self.types.kind(found) == TypeKind.Array && target.kind == TypeKind.Struct && self.elementOf(want) == self.types.argument(found, 0)) {
            const isEmpty = self.types.get(found).data == 0;
            const type = self.text(self.ast.get(target.data).a).toString();
            const hasOf = self.findMethod(want, self.symbols.add("of")) != null;
            const text = isEmpty ? `, write '${type}.new()'` : hasOf ? `, write '${type}.of([...])'` : String.new();
            const isLiteral = n.kind == Kind.Array;
            const change = !isLiteral || text.isEmpty() ? String.new() : isEmpty ? `${type}.new()` : `${type}.of(${self.sources.textOf(n.start, n.end)})`;
            return (text, change);
        }
        if (target.kind == TypeKind.Reference) {
            if (found == STR && !self.types.isMutable(want) && self.isDeclared(self.types.argument(want, 0), STRING)) {
                return (`, write '&value.toString()', or take a 'str' where only text is read`, String.new());
            }
            // Holders such as `Box` and `Arc` lend their value.
            const name = self.types.isMutable(want) ? "getMut" : "get";
            return self.lentBy(inner, self.symbols.add(name)) == want ? hint(`, call '${name}()'`, `.${name}()`) : (String.new(), String.new());
        }
        if (target.kind != TypeKind.Struct && target.kind != TypeKind.Enum) { return (String.new(), String.new()); }
        if (found == STR && self.isDeclared(want, STRING) && self.ast.get(node).kind == Kind.Str) {
            return hint(String.from(", write it in backticks or call 'toString()'"), ".toString()");
        }
        const name = `to${self.text(self.ast.get(target.data).a)}`;
        const symbol = self.symbols.add(&name);
        const method = self.findMethod(inner, symbol);
        if (method == null || self.ast.count(self.ast.get(method!.node).c) != 1) { return (String.new(), String.new()); }
        return hint(`, call '${name}()'`, `.${name}()`);
    }

    // Convert a value to the requested type where the language does so
    // implicitly. None of these conversions allocates.
    function coerce(self: &mut Compiler, node: u32, value: Value, want: u32): Value {
        const from = value.type;
        if (want == ANY || from == want || from == ERROR) { return value; }
        if (from == NEVER) { return nothing(want); }
        if (self.frame.trial && (self.types.isOpen(from) || self.types.isOpen(want))) { return self.coerceOpen(node, value, want); }
        if (want == VOID) { return self.mismatch(node, from, want); }
        const target = self.types.get(want);
        const kind = self.types.kind(from);
        if (from == NULL && (self.isOption(want) || target.kind == TypeKind.Pointer)) {
            return self.constant(OperandKind.Zero, want, 0);
        }
        if (want == STR) {
            const text = self.textOf(value, node);
            if (text != null) { return text!; }
        }
        if (target.kind == TypeKind.Slice) {
            const slice = self.sliceOf(value, target.data == 1, node);
            if (slice != null && self.types.argument(slice!.type, 0) == self.types.argument(want, 0)) {
                if (slice!.type == want) { return slice!; }
                if (target.data == 0) { return self.retype(slice!, want, node); }
            }
        }
        if (target.kind == TypeKind.Function && from != want) {
            // A function can give up its ownership or its thread safety.
            const whole = self.types.stripReferences(from);
            const given = self.types.get(whole);
            const extra = given.kind == TypeKind.Function ? target.data & ~given.data : 1;
            // A function that runs once cannot become one that runs again.
            const fits = (extra & ~ONCE) == 0 && (given.data & ~target.data & ONCE) == 0;
            // Its result could refer to what the function owns, which then ends.
            const ends = (target.data & ~given.data & ONCE) != 0 && (given.data & OWNED) != 0;
            const isSafe = !ends || (target.data & OWNED) == 0 || !self.holdsBorrow(self.types.argument(want, self.types.get(want).count - 1));
            const same = fits && isSafe && self.types.argumentList(whole) == self.types.argumentList(want);
            const gives = (given.data & OWNED) != 0 && (target.data & OWNED) == 0;
            if (same && gives && (target.data & SHAREABLE) == 0) {
                let lent = self.follow(value, node);
                if ((given.data & ONCE) != 0) {
                    // The call uses it up, so nobody else can have it.
                    const own = self.local(EMPTY, whole, false, node);
                    self.initialize(own, self.use(lent, node), node);
                    self.schedule(own);
                    lent = self.placeValue(own);
                }
                return self.retype(self.borrowFunction(lent, node), want, node);
            }
            if (same && !gives && kind == TypeKind.Function) { return self.retype(value, want, node); }
        }
        if (target.kind == TypeKind.Pointer && (kind == TypeKind.Pointer || kind == TypeKind.Reference)) {
            const inner = self.types.argument(from, 0);
            const wanted = self.types.argument(want, 0);
            if ((inner == wanted || wanted == VOID) && (target.data == 0 || self.types.isMutable(from))) {
                return self.retype(value, want, node);
            }
        }
        if (target.kind == TypeKind.Reference && kind == TypeKind.Reference) {
            const inner = self.types.argument(from, 0);
            const wanted = self.types.argument(want, 0);
            if (inner == wanted && target.data == 0) {
                // Others can read what is behind it at the same time.
                if (value.place != 0 && self.types.isMutable(from)) { return self.borrow(self.dereference(value, node).place, false, node); }
                return self.retype(value, want, node);
            }
            if (inner != wanted && self.canLend(inner, wanted) && (target.data == 0 || self.types.isMutable(from))) {
                const lent = self.lend(node, value, target.data == 1);
                if (lent != null) {
                    const isReader = target.data == 1 && !self.types.isMutable(lent!.type) && lent!.type != ERROR;
                    if (isReader && !self.requireMutable(self.follow(lent!, node).place, node)) { return nothing(ERROR); }
                    return self.coerce(node, lent!, want);
                }
            }
            if (self.types.kind(wanted) == TypeKind.Dyn && self.types.kind(inner) != TypeKind.Dyn
                && self.types.kind(inner) != TypeKind.Reference) {
                return self.makeDynamic(node, value, want);
            }
            if (inner == wanted && self.types.kind(wanted) == TypeKind.Dyn) { return self.retype(value, want, node); }
        }
        if (kind == TypeKind.Reference && self.isOption(want)) {
            // A reference to an optional value can be a missing reference.
            const (inner, wanted) = (self.types.argument(from, 0), self.types.argument(want, 0));
            const isLent = self.types.kind(wanted) == TypeKind.Reference && self.isOption(inner)
                && self.types.argument(inner, 0) == self.types.argument(wanted, 0) && (!self.types.isMutable(wanted) || self.types.isMutable(from));
            if (isLent) {
                const method = self.findMethod(inner, self.symbols.add(self.types.isMutable(wanted) ? "asMut" : "asRef"));
                return self.callMethod(node, method!, value);
            }
        }
        if (kind == TypeKind.Reference) {
            const inner = self.types.argument(from, 0);
            // A reference to a reference can be what an optional type holds.
            const fits = self.isOption(want) && self.types.argument(want, 0) == from;
            const isReference = !fits && self.types.kind(inner) == TypeKind.Reference;
            if ((inner == want || isReference) && self.isCopyable(inner)) {
                return self.coerce(node, self.dereference(value, node), want);
            }
            if (inner == want) {
                const place = value.place == 0 ? null : Some(self.frame.body.place(value.place));
                if (place != null && !place!.isGlobal && self.isLent(place!.local, node, &self.describe(inner))) { return nothing(want); }
                self.cannotMove(node, inner);
                return nothing(want);
            }
        }
        if (self.isOption(want)) {
            const inner = self.types.argument(want, 0);
            // Two optional types with different values are compared as a whole.
            if (self.isOption(from) && !self.isOption(inner)) { return self.mismatch(node, from, want); }
            const before = self.sources.errors;
            const converted = self.coerce(node, value, inner);
            if (self.sources.errors != before || converted.type == ERROR) { return nothing(ERROR); }
            const operand = self.use(converted, node);
            return self.compute(Op.Aggregate, 2, want, self.frame.body.addList([operand]), 0, 0, node);
        }
        if (want == STR || target.kind == TypeKind.Slice) {
            // The text or the items of a value on the heap.
            const held = self.heldBy(self.types.stripReferences(from));
            const isText = held == STR || held != ERROR && self.viewMethod(held, AS_STR) != null;
            const fits = want == STR ? isText : held != ERROR && self.elementOf(held) == self.types.argument(want, 0);
            const lent = fits ? self.lend(node, value, target.data == 1) : null;
            if (lent != null) { return self.coerce(node, lent!, want); }
        }
        return self.mismatch(node, from, want);
    }

    // Whether a holder such as `Box` gives access to a value of a type.
    private function canLend(self: &mut Compiler, holder: u32, wanted: u32): bool {
        const held = self.heldBy(holder);
        if (held == ERROR) { return false; }
        if (held == wanted || self.canLend(held, wanted)) { return true; }
        const ty = self.types.get(wanted);
        if (ty.kind != TypeKind.Dyn) { return false; }
        const items = self.types.argumentList(wanted);
        return !self.implementsInterface(holder, ty.data, &items) && self.implementsInterface(held, ty.data, &items);
    }

    // Reinterpret a pointer-like value without changing its bits.
    function retype(self: &mut Compiler, value: Value, type: u32, node: u32): Value {
        const operand = self.use(value, node);
        return self.compute(Op.Cast, 0, type, operand, 0, 0, node);
    }

    // View a value as `str` when its type allows it.
    function textOf(self: &mut Compiler, value: Value, node: u32): Value | null {
        const inner = self.types.stripReferences(value.type);
        if (inner == STR) { return self.follow(value, node); }
        if (self.types.kind(inner) != TypeKind.Struct) { return null; }
        const method = self.viewMethod(inner, AS_STR);
        if (method == null) { return null; }
        const base = self.follow(value, node);
        return self.callMethod(node, method!, base);
    }

    // View arrays, slices, and containers as a slice.
    function sliceOf(self: &mut Compiler, value: Value, exclusive: bool, node: u32): Value | null {
        const inner = self.types.stripReferences(value.type);
        const ty = self.types.get(inner);
        const isReference = self.types.kind(value.type) == TypeKind.Reference;
        if (exclusive && isReference && !self.types.isMutable(value.type) && ty.kind != TypeKind.Slice) { return null; }
        match (ty.kind) {
            Slice => { return self.follow(value, node); },
            Array => {
                const base = self.follow(value, node);
                const place = self.materialize(base, node);
                if (exclusive && !isReference) { return null; }
                const element = self.types.argument(inner, 0);
                const type = self.types.slice(element, exclusive);
                const pointer = self.borrow(place, exclusive, node);
                const first = self.use(pointer, node);
                const length = self.integer(USIZE, ty.data as u64).operand;
                return self.compute(Op.Aggregate, 0, type, self.frame.body.addList([first, length]), 0, 0, node);
            },
            Struct => {
                if (exclusive && !isReference) { return null; }
                const method = self.viewMethod(inner, exclusive ? AS_MUT_SLICE : AS_SLICE);
                if (method == null) { return null; }
                const base = self.follow(value, node);
                return self.callMethod(node, method!, base);
            },
            _ => { return null; },
        }
    }

    // Scopes

    // Emit the cleanup of scopes above a mark without leaving them.
    function unwind(self: &mut Compiler, mark: usize, node: u32): void {
        let index = self.frame.cleanups.length;
        while (index > mark) {
            index -= 1;
            const cleanup = self.frame.cleanups[index];
            if (cleanup.kind == CleanupKind.Defer) {
                // Deferred code sees the scope that surrounds it.
                const hidden = self.frame.cleanups.length;
                let rest = Vector<Cleanup>.new();
                while (self.frame.cleanups.length > index) { rest.push(self.frame.cleanups.pop()!); }
                let names = Vector<Binding>.new();
                while (self.frame.bindings.length > cleanup.bindings) { names.push(self.frame.bindings.pop()!); }
                self.frame.deferDepth += 1;
                self.statement(cleanup.id);
                self.closeScope(index, node);
                self.frame.bindings.truncate(cleanup.bindings);
                self.frame.deferDepth -= 1;
                while (names.length > 0) { self.frame.bindings.push(names.pop()!); }
                while (rest.length > 0) { self.frame.cleanups.push(rest.pop()!); }
                assert(self.frame.cleanups.length == hidden, "cleanup list changed");
                continue;
            }
            const local = self.frame.body.locals[cleanup.id as usize];
            if (local.needsDrop) {
                self.frame.body.places.push(Place { local: cleanup.id, first: 0, count: 0, type: local.type, isGlobal: false });
                self.emit(Op.Drop, 0, self.frame.body.places.length as u32 - 1, 0, 0, 0, node);
            }
            self.emit(Op.End, 0, 0, cleanup.id, 0, 0, node);
        }
    }

    // Leave the scopes above a mark.
    function closeScope(self: &mut Compiler, mark: usize, node: u32): void {
        self.unwind(mark, node);
        self.frame.cleanups.truncate(mark);
    }

    // Undo lowering done only to learn a type.
    function snapshot(self: &Compiler): Snapshot {
        const body = &self.frame.body;
        return Snapshot {
            locals: body.locals.length,
            places: body.places.length,
            steps: body.steps.length,
            operands: body.operands.length,
            lists: body.lists.length,
            code: body.code.length,
            labels: body.labels.length,
            cleanups: self.frame.cleanups.length,
            diagnostics: self.sources.diagnostics.length,
            errors: self.sources.errors,
            live: self.frame.live,
        };
    }

    function rollback(self: &mut Compiler, state: Snapshot): void {
        self.frame.body.locals.truncate(state.locals);
        self.frame.body.places.truncate(state.places);
        self.frame.body.steps.truncate(state.steps);
        self.frame.body.operands.truncate(state.operands);
        self.frame.body.lists.truncate(state.lists);
        self.frame.body.code.truncate(state.code);
        self.frame.body.labels.truncate(state.labels);
        self.frame.cleanups.truncate(state.cleanups);
        self.sources.diagnostics.truncate(state.diagnostics);
        self.sources.errors = state.errors;
        self.frame.live = state.live;
    }

    // The type of an expression, without keeping its code.
    function typeOf(self: &mut Compiler, node: u32, want: u32): u32 {
        const state = self.snapshot();
        const type = self.raw(node, want).type;
        self.rollback(state);
        return type;
    }
}
