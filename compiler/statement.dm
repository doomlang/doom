// Lowering of statements.
import { Kind, Node, PRIVATE } from "./ast.dm";
import { search } from "./expr.dm";
import { Binding, Cleanup, CleanupKind, Compiler, Loop, Method } from "./compiler.dm";
import { Tok } from "./lexer.dm";
import { Value, nothing } from "./lower.dm";
import { Op, OperandKind, Projection } from "./mir.dm";
import { AS_MUT_SLICE, AT, EMPTY, FUTURE, INTO_ITERATOR, ITERATE, NEXT, NEXT_ASYNC, PUSH, RESULT, SELF, SET } from "./symbols.dm";
import { ANY, BOOL, ERROR, NEVER, NULL, STR, TypeKind, USIZE, VOID } from "./types.dm";
import { replace } from "std/memory";

extend Compiler {
    // Lower a block. A block that wants no value discards its last expression.
    function block(self: &mut Compiler, node: u32, want: u32): Value {
        const n = self.ast.get(node);
        const mark = self.frame.cleanups.length;
        const names = self.frame.bindings.length;
        // Only the variable around a block is decided, not those inside.
        self.frame.decided = false;
        for (const i of 0..self.ast.count(n.a)) {
            const item = self.ast.item(n.a, i);
            const first = self.ast.get(item);
            const canWait = !self.frame.trial && (first.kind == Kind.Let && first.b == 0 && first.c != 0 || self.opensNumbers && self.countsNumbers(first));
            if (canWait) { self.lateDeclaration(item, n, i + 1, want); } else { self.statement(item); }
        }
        let result = nothing(VOID);
        if (n.b != 0) {
            if (want == VOID) {
                result = self.frame.ending == node ? self.lastValue(n.b) : self.discard(n.b);
            } else {
                const dest = self.joined(want, n.b);
                const inner = self.frame.cleanups.length;
                const type = self.branchValue(n.b, dest, want);
                const kept = Vector<Cleanup>.from(self.frame.cleanups[inner..]);
                self.frame.cleanups.truncate(inner);
                self.closeScope(mark, node);
                self.frame.cleanups.append(&kept);
                self.frame.bindings.truncate(names);
                if (!self.frame.live) { return nothing(NEVER); }
                return self.joinedValue(dest, type);
            }
        }
        self.closeScope(mark, node);
        self.frame.bindings.truncate(names);
        if (!self.frame.live) { return nothing(NEVER); }
        return result;
    }

    // Lower the end of a function. A `match` or an `if` there that has the value
    // of the function needs a `return`, which is clearer than every mistake that
    // follows from ignoring its value.
    private function lastValue(self: &mut Compiler, node: u32): Value {
        const wanted = self.frame.wanted;
        const kind = self.ast.get(node).kind;
        if (kind != Kind.Match && kind != Kind.If || wanted == VOID || wanted == ERROR || wanted == ANY || self.frame.trial) { return self.discard(node); }
        const state = self.snapshot();
        const names = self.frame.bindings.length;
        const value = self.discard(node);
        const canEnd = self.isDeclared(wanted, RESULT) && self.types.argument(wanted, 0) == VOID;
        if (!self.frame.live || canEnd && self.sources.errors == state.errors) { return value; }
        const mistakes = self.sources.errors;
        self.rollback(state);
        self.frame.bindings.truncate(names);
        self.expr(node, wanted);
        // Other mistakes inside stay, as long as the value explains the rest.
        if (self.sources.errors != state.errors && self.sources.errors >= mistakes) {
            self.rollback(state);
            self.frame.bindings.truncate(names);
            return self.discard(node);
        }
        self.wantReturn(node, "function");
        self.frame.live = false;
        return nothing(ERROR);
    }

    // Lower an expression for its effects.
    function discard(self: &mut Compiler, node: u32): Value {
        const mark = self.frame.cleanups.length;
        const n = self.ast.get(node);
        let value = nothing(VOID);
        if (n.kind == Kind.Match) {
            value = self.matching(node, n, ANY, true);
        } else if (n.kind == Kind.Block) {
            value = self.block(node, VOID);
        } else if (n.kind == Kind.If) {
            self.conditional(node, n);
            value = nothing(self.frame.live ? VOID : NEVER);
        } else {
            value = self.raw(node, ANY);
        }
        self.checkUsed(node, value);
        self.closeScope(mark, node);
        return nothing(value.type);
    }

    // Report results that must not be ignored.
    private function checkUsed(self: &mut Compiler, node: u32, value: Value): void {
        if (value.type != ERROR && value.type != VOID && self.isDeclared(value.type, RESULT)) {
            self.errorAt(node, "this Result is not used, handle it or write 'const _ = ...'");
        }
        if (self.types.kind(value.type) == TypeKind.Struct && self.types.get(value.type).data == self.preludeType(FUTURE)) {
            self.errorAt(node, "this Future never runs, write 'await' before it");
        }
    }

    // Lower a condition and destroy its temporaries before branching.
    function condition(self: &mut Compiler, node: u32): u32 {
        const mark = self.frame.cleanups.length;
        const value = self.expr(node, BOOL);
        const operand = self.use(value, node);
        if (value.place == 0) {
            self.closeScope(mark, node);
            return operand;
        }
        const dest = self.local(EMPTY, BOOL, true, node);
        self.emit(Op.Assign, 0, dest, operand, 0, 0, node);
        self.closeScope(mark, node);
        return self.frame.body.addOperand(OperandKind.Copy, BOOL, dest as u64);
    }

    // Give optional names their value type where a condition proves that they
    // are not null. Only names that cannot change are narrowed.
    function narrow(self: &mut Compiler, node: u32, holds: bool): void {
        const n = self.ast.get(node);
        if (n.kind == Kind.Unary && n.b == Tok.Bang as u32) {
            self.narrow(n.a, !holds);
            return;
        }
        if (n.kind == Kind.Is && holds) { self.showNames(node); }
        if (n.kind != Kind.Binary) { return; }
        if (n.c == (holds ? Tok.AmpAmp : Tok.PipePipe) as u32) {
            self.narrow(n.a, holds);
            self.narrow(n.b, holds);
            return;
        }
        if (n.c != (holds ? Tok.BangEqual : Tok.EqualEqual) as u32) { return; }
        const leftNull = self.ast.get(n.a).kind == Kind.Null;
        if (!leftNull && self.ast.get(n.b).kind != Kind.Null) { return; }
        const name = self.ast.get(leftNull ? n.b : n.a);
        if (name.kind == Kind.Member) { self.narrowPath(leftNull ? n.b : n.a); }
        if (name.kind != Kind.Name) { return; }
        const found = self.findBinding(name.a);
        if (found == null) { return; }
        const place = self.frame.body.place(found!);
        if (place.count != 0 || place.isGlobal || self.frame.body.locals[place.local as usize].mutable) { return; }
        if (!self.isOption(place.type)) { return; }
        const inner = self.types.argument(place.type, 0);
        const payload = self.project(found!, Projection.Payload, 0, 1, inner);
        self.frame.bindings.push(Binding { name: name.a, place: payload, type: inner, narrowed: true, node: self.declarationOf(name.a) });
    }

    // Remember that a field such as `node.next` is not null. That holds until
    // the end of the block if nothing can change the field.
    private function narrowPath(self: &mut Compiler, node: u32): void {
        if (!self.isStable(node) || !self.isOption(self.typeOf(node, ANY))) { return; }
        self.frame.hasPaths = true;
        self.frame.bindings.push(Binding { name: EMPTY, place: 0, type: ERROR, narrowed: true, node: node });
    }

    // Whether a path of fields starts at a constant or a shared reference, and
    // goes through nothing that could lead to another value the next time.
    private function isStable(self: &mut Compiler, node: u32): bool {
        const n = self.ast.get(node);
        if (n.kind == Kind.Unwrap) { return self.isStable(n.a); }
        if (n.kind == Kind.Name) {
            const place = self.frame.body.place(search(&self.frame.bindings, n.a) ?? return false);
            return !place.isGlobal && !self.frame.body.locals[place.local].mutable
                && (0..place.count).every((i) => self.frame.body.step(place, i).kind == Projection.Payload);
        }
        if (n.kind != Kind.Member || !self.isStable(n.a)) { return false; }
        let type = self.typeOf(n.a, ANY);
        while (true) {
            while (self.types.kind(type) == TypeKind.Reference) {
                if (self.types.isMutable(type)) { return false; }
                type = self.types.argument(type, 0);
            }
            if (self.types.kind(type) != TypeKind.Struct) { return false; }
            const module = self.owner(self.types.get(type).data);
            const field = self.findField(type, n.b);
            if (field != null && (module == self.frame.module || (field.flags & PRIVATE) == 0)) { return !self.isUnion(type); }
            // Holders of the library always lend the same value.
            if (!self.modules[module].path.startsWith(self.standard.asStr())) { return false; }
            type = self.heldBy(type);
        }
    }

    // Whether a check around this place proved that a field is not null.
    function isNarrowedPath(self: &Compiler, node: u32): bool {
        if (!self.frame.hasPaths) { return false; }
        let root = self.ast.get(node);
        while (root.kind == Kind.Member || root.kind == Kind.Unwrap) { root = self.ast.get(root.a); }
        if (root.kind != Kind.Name) { return false; }
        for (const binding of self.frame.bindings.iterate().reverse()) {
            if (binding.name == root.a) { return false; }
            if (binding.name == EMPTY && binding.narrowed && self.isSamePath(binding.node, node)) { return true; }
        }
        return false;
    }

    private function isSamePath(self: &Compiler, left: u32, right: u32): bool {
        const (a, b) = (self.ast.get(left), self.ast.get(right));
        if (a.kind == Kind.Unwrap) { return self.isSamePath(a.a, right); }
        if (b.kind == Kind.Unwrap) { return self.isSamePath(left, b.a); }
        if (a.kind == Kind.Name) { return b.kind == Kind.Name && a.a == b.a; }
        return a.kind == Kind.Member && b.kind == Kind.Member && a.b == b.b && self.isSamePath(a.a, b.a);
    }

    function statement(self: &mut Compiler, node: u32): void {
        if (self.frame.trial && self.isSettled) { return; }
        const n = self.ast.get(node);
        match (n.kind) {
            Block => { self.block(node, VOID); },
            Unsafe => {
                self.frame.unsafeDepth += 1;
                self.block(n.a, VOID);
                self.frame.unsafeDepth -= 1;
            },
            Let => { self.declaration(node, n); },
            Assign => { self.assignment(node, n); },
            Evaluate => { self.discard(n.a); },
            If => { self.conditional(node, n); },
            While => { self.whileLoop(node, n); },
            For => { self.countedLoop(node, n); },
            ForOf => { self.forOf(node, n); },
            Return => { self.returning(node, n); },
            Break | Continue => {
                if (self.frame.loops.length == 0) {
                    const word = n.kind == Kind.Break ? "break" : "continue";
                    self.errorAt(node, `'${word}' is only allowed inside a loop`);
                    return;
                }
                let at = self.frame.loops.length - 1;
                while (n.a != 0 && self.frame.loops[at].label != n.a) {
                    if (at == 0) {
                        self.errorAt(node, `no loop around this statement is labeled '${self.text(n.a)}'`);
                        return;
                    }
                    at -= 1;
                }
                const loop = self.frame.loops[at];
                self.unwind(loop.cleanups, node);
                self.jump(n.kind == Kind.Break ? loop.exit : loop.next, node);
            },
            Labeled => {
                self.frame.label = n.a;
                self.statement(n.b);
            },
            Defer => {
                const bindings = self.frame.bindings.length;
                self.frame.cleanups.push(Cleanup { kind: CleanupKind.Defer, id: n.a, bindings: bindings });
            },
            _ => { self.errorAt(node, "expected a statement"); },
        }
    }

    private function returning(self: &mut Compiler, node: u32, n: Node): void {
        if (self.frame.deferDepth > 0) {
            self.errorAt(node, "'return' is not allowed in a deferred statement");
            return;
        }
        const infer = self.frame.inferResult;
        const result = self.returnType();
        if (n.a == 0) {
            if (infer) { self.setResult(VOID); }
            const done = infer ? null : self.success(result, node);
            if (done != null) { return self.returnValue(done!, node); }
            if (!infer && result != VOID && result != ERROR) {
                self.errorAt(node, `expected a value of type ${self.describe(result)}`);
            }
            self.returnValue(nothing(VOID), node);
            return;
        }
        if (result == VOID) {
            const value = self.raw(n.a, ANY);
            if (value.type != VOID && value.type != NEVER && value.type != ERROR) {
                self.errorAt(n.a, "this function does not return a value");
            }
            self.returnValue(nothing(VOID), node);
            return;
        }
        if (result == NULL && self.frame.isClosure) {
            const later = self.typeOf(n.a, ANY);
            if (later != NULL && later != ERROR && later != NEVER) {
                // The closure is lowered again with this result.
                if (self.frame.laterResult == ANY) { self.frame.laterResult = self.isOption(later) ? later : self.optionOf(later); }
                self.returnValue(nothing(ERROR), node);
                return;
            }
        }
        const value = self.expr(n.a, infer ? ANY : result);
        if (infer && value.type != NEVER && value.type != ERROR) { self.setResult(value.type); }
        self.returnValue(value, node);
    }

    private function declaration(self: &mut Compiler, node: u32, n: Node): void {
        const mark = self.frame.cleanups.length;
        const want = n.b == 0 ? ANY : self.resolveValue(n.b);
        const pattern = self.ast.get(n.a);
        if (n.c == 0) {
            const place = self.local(pattern.a, want, true, n.a);
            self.emit(Op.Empty, 0, place, 0, 0, 0, node);
            self.schedule(place);
            self.frame.bindings.push(Binding { name: pattern.a, place: place, type: want, narrowed: false, node: n.a });
            return;
        }
        const waiting = self.frame.waiting;
        self.frame.waiting = n.b == 0 && !self.frame.decided;
        const number = n.b == 0 && pattern.kind == Kind.BindPattern ? self.startType(n.c) : ANY;
        const isUnknown = replace(&mut self.frame.isUnknown, n.b != 0 && want == ERROR);
        let value = self.types.kind(number) == TypeKind.Open ? self.placeValue(self.local(EMPTY, number, true, node)) : self.expr(n.c, number == ANY ? want : number);
        self.frame.isUnknown = isUnknown;
        if (value.type == NULL && pattern.kind == Kind.BindPattern) {
            const later = self.laterType(n.c, 0);
            if (later != null) { value = self.coerce(n.c, value, self.isOption(later!) ? later! : self.optionOf(later!)); }
        }
        self.frame.waiting = waiting;
        if (value.type == NEVER || value.type == ERROR || !self.checkInitializer(n, pattern, value.type)) {
            // Declare the names anyway to avoid follow-up errors.
            self.declareNames(n.a, value.type == NEVER && want != ANY ? want : ERROR);
            return;
        }
        if (pattern.kind == Kind.AnyPattern || value.type == VOID) {
            self.closeScope(mark, node);
            if (value.type == VOID && pattern.kind == Kind.BindPattern) {
                self.frame.bindings.push(Binding { name: pattern.a, place: 0, type: VOID, narrowed: false, node: n.a });
            }
            return;
        }
        // Temporaries live as long as a variable that can borrow from them.
        const extended = self.holdsBorrow(value.type);
        if (hasParts(pattern.kind)) {
            const source = self.types.kind(value.type) == TypeKind.Reference ? self.follow(value, n.c) : value;
            const borrowed = source.type != value.type;
            let place = self.materialize(source, n.c);
            // Names for plain parts copy those, and the value stays whole.
            const isKept = !borrowed && !self.isTemporary(value) && !self.isCopyable(value.type)
                && !self.hasList(n.a) && !self.patternMoves(n.a, value.type);
            if (isKept) {
                self.destructure(n.a, place, 0, n.d == 1);
                return;
            }
            if (!borrowed) {
                const operand = self.use(value, n.c);
                place = self.local(EMPTY, value.type, true, n.a);
                self.initialize(place, operand, n.c);
            }
            if (!extended) { self.closeScope(mark, node); }
            if (!borrowed) { self.schedule(place); }
            const mode: u32 = !borrowed ? 0 : self.types.isMutable(value.type) ? 2 : 1;
            self.destructure(n.a, place, mode, n.d == 1);
            return;
        }
        const operand = self.use(value, n.c);
        const place = self.local(pattern.a, value.type, n.d == 1, n.a);
        self.initialize(place, operand, node);
        if (!extended) { self.closeScope(mark, node); }
        self.schedule(place);
        self.observeName(n.a, pattern.a, value.type, 0);
        self.frame.bindings.push(Binding { name: pattern.a, place: place, type: value.type, narrowed: false, node: n.a });
    }

    private function checkInitializer(self: &mut Compiler, n: Node, pattern: Node, type: u32): bool {
        // Generic code can name a result whose type happens to be void.
        const nameable = pattern.kind == Kind.AnyPattern || pattern.kind == Kind.BindPattern && !self.frame.env.isEmpty();
        return type == VOID && nameable || self.requireValue(n.c, type);
    }

    private function declareNames(self: &mut Compiler, pattern: u32, type: u32): void {
        const p = self.ast.get(pattern);
        if (p.kind == Kind.TuplePattern || p.kind == Kind.ListPattern) {
            for (const i of 0..self.ast.count(p.a)) { self.declareNames(self.ast.item(p.a, i), ERROR); }
        } else if (p.kind == Kind.StructPattern) {
            for (const i of 0..self.ast.count(p.a)) { self.declareNames(self.ast.get(self.ast.item(p.a, i)).b, ERROR); }
        } else if (p.kind == Kind.BindPattern) {
            const place = self.local(p.a, type, true, pattern);
            self.frame.bindings.push(Binding { name: p.a, place: place, type: type, narrowed: false, node: pattern });
        }
    }

    // Whether a value has no place of its own.
    private function isTemporary(self: &Compiler, value: Value): bool {
        if (value.place == 0) { return true; }
        const place = self.frame.body.place(value.place);
        return !place.isGlobal && place.count == 0 && self.frame.body.locals[place.local].temporary;
    }

    private function hasList(self: &Compiler, pattern: u32): bool {
        const p = self.ast.get(pattern);
        return match (p.kind) {
            ListPattern => true,
            TuplePattern | StructPattern => self.ast.itemsOf(p.a).iterate().some((item) => self.hasList(*item)),
            FieldPattern => self.hasList(p.b),
            _ => false,
        };
    }

    // Bind the parts of a tuple or struct in a place. Mode 0 moves them, and modes 1 and
    // 2 borrow them.
    private function destructure(self: &mut Compiler, pattern: u32, place: u32, mode: u32, mutable: bool): void {
        const p = self.ast.get(pattern);
        const type = self.frame.body.place(place).type;
        if (p.kind == Kind.AnyPattern) { return; }
        if (hasParts(p.kind) && self.types.kind(type) == TypeKind.Reference) {
            const target = self.dereference(self.placeValue(place), pattern);
            const inner: u32 = mode == 1 || !self.types.isMutable(type) ? 1 : 2;
            self.destructure(pattern, target.place, inner, mutable);
            return;
        }
        if (p.kind == Kind.StructPattern) {
            if (!self.checkFields(pattern, p, type)) {
                self.declareNames(pattern, ERROR);
                return;
            }
            for (const (field, inner) of &self.patternFields(p, type)) {
                const part = self.project(place, Projection.Field, field.index, 0, field.type);
                self.destructure(*inner, part, mode, mutable);
            }
            return;
        }
        if (p.kind == Kind.TuplePattern) {
            const ty = self.types.get(type);
            if (ty.kind != TypeKind.Tuple || ty.count != self.ast.count(p.a)) {
                self.errorAt(pattern, `this pattern does not match ${self.describe(type)}`);
                self.declareNames(pattern, ERROR);
                return;
            }
            for (const i of 0..ty.count) {
                const part = self.project(place, Projection.Field, i, 0, self.types.argument(type, i));
                self.destructure(self.ast.item(p.a, i), part, mode, mutable);
            }
            return;
        }
        if (p.kind == Kind.ListPattern) { return self.destructureList(pattern, p, place, mode, mutable); }
        const source = mode == 0 ? self.placeValue(place) : self.borrow(place, mode == 2, pattern);
        const operand = self.use(source, pattern);
        const local = self.local(p.a, source.type, mutable, pattern);
        self.initialize(local, operand, pattern);
        self.schedule(local);
        self.observeName(pattern, p.a, source.type, 0);
        self.frame.bindings.push(Binding { name: p.a, place: local, type: source.type, narrowed: false, node: pattern });
    }

    // Bind elements of an array, whose length is part of its type.
    private function destructureList(self: &mut Compiler, pattern: u32, p: Node, place: u32, mode: u32, mutable: bool): void {
        const type = self.frame.body.place(place).type;
        const ty = self.types.get(type);
        const (before, after, isOpen) = self.listShape(p);
        const needed = before + after;
        if (ty.kind != TypeKind.Array || needed > ty.data || !isOpen && needed != ty.data) {
            if (ty.kind != TypeKind.Array && self.elementType(type) != null) {
                self.errorAt(pattern, `${self.describe(type)} can have any length, compare it with 'is' or 'match'`);
            } else {
                self.listMismatch(pattern, p, type);
            }
            self.declareNames(pattern, ERROR);
            return;
        }
        const element = self.types.argument(type, 0);
        // Elements of an array cannot move out one by one, but the fields of a
        // tuple can, which has the same layout.
        let fields: u32 = 0;
        if (mode == 0 && !self.isCopyable(element)) {
            let types = Vector<u32>.new();
            types.resize(ty.data as usize, element);
            const tuple = self.types.add(TypeKind.Tuple, 0, &types);
            const operand = self.use(self.placeValue(place), pattern);
            const from = self.frame.body.addList([type, tuple]);
            const moved = self.compute(Op.Intrinsic, 1, tuple, self.symbols.add("bitCast"), self.frame.body.addList([operand]), from, pattern);
            fields = self.local(EMPTY, tuple, true, pattern);
            self.initialize(fields, self.use(moved, pattern), pattern);
            self.schedule(fields);
        }
        for (const i of 0..self.ast.count(p.a)) {
            const item = self.ast.item(p.a, i);
            if (self.ast.get(item).kind == Kind.RestPattern) { continue; }
            const at = i < before ? i : ty.data as u32 - (self.ast.count(p.a) - i);
            const part = fields != 0
                ? self.project(fields, Projection.Field, at, 0, element)
                : self.project(place, Projection.Index, self.integer(USIZE, at as u64).operand, 0, element);
            self.destructure(item, part, mode, mutable);
        }
    }

    private function assignment(self: &mut Compiler, node: u32, n: Node): void {
        const mark = self.frame.cleanups.length;
        self.assign(node, n);
        self.closeScope(mark, node);
    }

    // `(a, b) = (b, a);` computes the whole value first.
    private function assignTuple(self: &mut Compiler, node: u32, n: Node): void {
        const items = self.ast.get(n.a).a;
        const count = self.ast.count(items);
        let types = Vector<u32>.new();
        for (const i of 0..count) {
            const item = self.ast.item(items, i);
            const type = self.typeOfTarget(item);
            if (type == ERROR) { const _ = self.target(item); }
            if (type == ERROR) { return; }
            types.push(type);
        }
        const whole = self.types.add(TypeKind.Tuple, 0, &types);
        const value = self.expr(n.b, whole);
        if (value.type == ERROR || value.type == NEVER) { return; }
        const operand = self.use(value, n.b);
        const source = self.temporary(whole, n.b);
        self.initialize(source, operand, n.b);
        for (const i of 0..count) {
            const item = self.ast.item(items, i);
            const target = self.target(item);
            if (target.type == ERROR || !self.requireMutable(target.place, item)) { return; }
            const part = self.placeValue(self.project(source, Projection.Field, i, 0, types[i as usize]));
            self.store(target.place, self.use(part, node), node);
        }
    }

    private function assign(self: &mut Compiler, node: u32, n: Node): void {
        if (n.c == 0 && self.ast.get(n.a).kind == Kind.Tuple) {
            self.assignTuple(node, n);
            return;
        }
        const first = self.ast.get(n.a);
        if (first.kind == Kind.Name && self.text(first.a) == "_" && self.findBinding(first.a) == null) {
            self.errorAt(n.a, "write 'const _ = ...' to ignore a value");
            self.sources.suggest(first.start, first.start, first.start, "const ".toString());
            self.raw(n.b, ANY);
            return;
        }
        if (n.c == 0 && self.setItem(node, n)) { return; }
        if (n.c == Tok.QuestionQuestion as u32) { self.fill(node, n); return; }
        if (n.c == Tok.Plus as u32 && self.append(node, n)) { return; }
        const simple = self.isSimple(n.a);
        let target = nothing(ERROR);
        let type = ERROR;
        if (simple) {
            target = self.target(n.a);
            type = target.type;
        } else {
            type = self.typeOfTarget(n.a);
        }
        if (type == ERROR && simple) { return; }
        const shift = n.c == Tok.LessLess as u32 || n.c == Tok.GreaterGreater as u32;
        const isScaled = n.c == Tok.Star as u32 && self.isLiteral(n.b) && self.types.kind(type) == TypeKind.Struct;
        let value = self.raw(n.b, shift && !self.isLiteral(n.b) || isScaled ? ANY : type);
        if (n.c != 0 && !shift && self.frame.trial && value.type != ERROR && (self.types.isOpen(type) || self.types.isOpen(value.type))) {
            const _ = self.coerceOpen(n.b, n.c == 0 ? value : self.follow(value, n.b), type);
        }
        if (isScaled) { value = self.factor(type, n.b, value); }
        value = n.c == 0 ? self.coerce(n.b, value, type) : self.follow(value, n.b);
        if (value.type == ERROR) { return; }
        if (!simple) {
            // The value is computed first because it may move what the target
            // refers to.
            const operand = self.use(value, n.b);
            const kind = self.frame.body.operand(operand).kind;
            if (kind == OperandKind.Copy || kind == OperandKind.Move) {
                value = self.compute(Op.Assign, 0, value.type, operand, 0, 0, n.b);
            }
            target = self.target(n.a);
            if (target.type == ERROR) { return; }
        }
        if (!self.requireMutable(target.place, n.a)) { return; }
        if (n.c != 0) {
            value = self.arithmetic(node, n.c, self.placeValue(target.place), value);
            if (value.type == ERROR) { return; }
        }
        if (value.type == NEVER) { return; }
        const operand = self.use(value, n.b);
        self.store(target.place, operand, node);
    }

    // `name ??= value;` only computes the value and assigns it if `name` is null.
    private function fill(self: &mut Compiler, node: u32, n: Node): void {
        const target = self.target(n.a);
        if (target.type == ERROR || !self.requireMutable(target.place, n.a)) { return; }
        if (!self.isOption(target.type)) {
            const item = self.ast.get(n.a);
            const isEntry = item.kind == Kind.Index && self.findMethod(self.types.stripReferences(self.typeOfTarget(item.a)), self.symbols.add("getOrSet")) != null;
            self.errorAt(n.a, `operator '??=' needs an optional value, found ${self.describe(target.type)}${isEntry ? ", call 'getOrSet(key, value)' to add what is missing" : ""}`);
            return;
        }
        const missing = self.label();
        const end = self.label();
        self.branch(self.isPresent(target.place, node), missing, node);
        self.jump(end, node);
        self.place(missing, node);
        const mark = self.frame.cleanups.length;
        const value = self.expr(n.b, target.type);
        if (value.type != ERROR && value.type != NEVER) { self.store(target.place, self.use(value, n.b), node); }
        self.closeScope(mark, node);
        self.place(end, node);
    }

    // `text += more;` calls `text.push(more);`. Returns whether the target is a `String`.
    private function append(self: &mut Compiler, node: u32, n: Node): bool {
        if (self.types.stripReferences(self.typeOfTarget(n.a)) != self.stringType()) { return false; }
        // As with numbers, the added value is computed first.
        const value = self.expr(n.b, STR);
        if (value.type == ERROR || value.type == NEVER) { return true; }
        const more = self.compute(Op.Assign, 0, STR, self.use(value, n.b), 0, 0, n.b);
        const target = self.follow(self.target(n.a), n.a);
        if (target.type == ERROR) { return true; }
        const _ = self.callWith(node, self.findMethod(target.type, PUSH)!, target, [more]);
        return true;
    }

    // `map[key] = value;` calls `map.set(key, value);`. Returns whether the
    // type has such a method.
    private function setItem(self: &mut Compiler, node: u32, n: Node): bool {
        const target = self.ast.get(n.a);
        if (target.kind != Kind.Index || self.ast.get(target.b).kind == Kind.Range) { return false; }
        const type = self.types.stripReferences(self.typeOfTarget(target.a));
        if (type == ERROR) { return false; }
        const method = self.findMethod(type, SET);
        if (method == null || self.findMethod(type, AS_MUT_SLICE) != null) { return false; }
        const declaration = self.ast.get(method!.node);
        const takesItem = self.ast.count(declaration.c) == 3 && self.ast.get(self.ast.item(declaration.c, 0)).a == SELF;
        // Types that only give access to their items keep doing that.
        if (!takesItem || self.findMethod(type, AT) == null) { return false; }
        const base = self.placeOf(target.a, true, ANY);
        if (base.type == ERROR) { return true; }
        const result = self.methodCall(node, base, SET, [target.b, n.b], [], ANY);
        self.checkUsed(node, result);
        return true;
    }

    // Replace the value of an initialized place.
    function store(self: &mut Compiler, dest: u32, operand: u32, node: u32): void {
        const place = self.frame.body.place(dest);
        const needsDrop = self.needsDrop(place.type);
        if (needsDrop) {
            self.requireDrop(place.type);
            // Keep the new value alive while the old one is destroyed.
            const isLocal = place.count == 0 && !place.isGlobal;
            self.emit(isLocal ? Op.Drop : Op.DropValue, 1, dest, 0, 0, 0, node);
        }
        self.initialize(dest, operand, node);
    }

    private function target(self: &mut Compiler, node: u32): Value {
        const raw = self.placeOf(node, true, ANY);
        if (raw.type == ERROR) { return raw; }
        const kind = self.ast.get(node).kind;
        const isPlace = kind == Kind.Name || kind == Kind.Member || kind == Kind.Index || kind == Kind.Deref || kind == Kind.Unwrap;
        if (raw.place == 0 || !isPlace) {
            self.errorAt(node, "this expression cannot be assigned");
            return nothing(ERROR);
        }
        return raw;
    }

    private function typeOfTarget(self: &mut Compiler, node: u32): u32 {
        const state = self.snapshot();
        const type = self.placeOf(node, true, ANY).type;
        const failed = self.sources.errors != state.errors;
        self.rollback(state);
        return failed ? ERROR : type;
    }

    private function conditional(self: &mut Compiler, node: u32, n: Node): void {
        const mark = self.frame.cleanups.length;
        const other = self.label();
        const end = self.label();
        const names = self.frame.bindings.length;
        if (self.bindsNames(n.a)) {
            self.decide(n.a, true, other);
        } else {
            const condition = self.condition(n.a);
            self.branch(condition, other, node);
        }
        self.narrow(n.a, true);
        self.block(n.b, VOID);
        self.frame.bindings.truncate(names);
        const returns = !self.frame.live;
        self.jump(end, node);
        self.place(other, node);
        let otherReturns = false;
        if (n.c != 0) {
            self.narrow(n.a, false);
            self.statement(n.c);
            self.frame.bindings.truncate(names);
            otherReturns = !self.frame.live;
        }
        self.jump(end, node);
        self.place(end, node);
        if (!returns && !otherReturns) { self.closeScope(mark, node); }
        // Code after the statement runs only when the other branch was taken.
        if (returns) { self.narrow(n.a, false); }
        if (otherReturns) { self.narrow(n.a, true); }
    }

    // Lower a loop body between its labels.
    private function body(self: &mut Compiler, node: u32, exit: u32, next: u32): void {
        self.frame.loops.push(Loop { label: replace(&mut self.frame.label, 0), exit: exit, next: next, cleanups: self.frame.cleanups.length });
        self.block(node, VOID);
        self.frame.loops.pop();
        self.jump(next, node);
    }

    // Lower the body of a loop whose condition opened the scopes above `mark`.
    private function scopedBody(self: &mut Compiler, node: u32, exit: u32, next: u32, mark: usize): void {
        self.frame.loops.push(Loop { label: replace(&mut self.frame.label, 0), exit: exit, next: next, cleanups: mark });
        self.block(node, VOID);
        self.frame.loops.pop();
        self.closeScope(mark, node);
        self.jump(next, node);
    }

    private function whileLoop(self: &mut Compiler, node: u32, n: Node): void {
        const exit = self.label();
        const next = self.label();
        const names = self.frame.bindings.length;
        self.jump(next, node);
        self.place(next, node);
        const mark = self.frame.cleanups.length;
        self.pass(n.a, exit, mark);
        self.narrow(n.a, true);
        self.scopedBody(n.b, exit, next, mark);
        self.frame.bindings.truncate(names);
        self.place(exit, node);
    }

    private function countedLoop(self: &mut Compiler, node: u32, n: Node): void {
        const mark = self.frame.cleanups.length;
        const names = self.frame.bindings.length;
        const exit = self.label();
        const next = self.label();
        const start = self.label();
        if (n.a != 0) { self.statement(n.a); }
        self.jump(start, node);
        self.place(start, node);
        const inner = self.frame.cleanups.length;
        const outer = self.frame.bindings.length;
        if (n.b != 0) {
            self.pass(n.b, exit, inner);
            self.narrow(n.b, true);
        }
        self.scopedBody(n.d, exit, next, inner);
        self.frame.bindings.truncate(outer);
        self.place(next, node);
        if (n.c != 0) { self.statement(n.c); }
        self.jump(start, node);
        self.place(exit, node);
        self.closeScope(mark, node);
        self.frame.bindings.truncate(names);
    }

    private function forOf(self: &mut Compiler, node: u32, n: Node): void {
        const mark = self.frame.cleanups.length;
        const names = self.frame.bindings.length;
        const items = self.ast.get(n.b);
        if (items.kind == Kind.Range && (n.d & 2) != 0) {
            self.errorAt(n.b, "the numbers of a range are there at once, write 'for' without 'await'");
            self.declareNames(n.a, ERROR);
        } else if (items.kind == Kind.Range) {
            self.rangeLoop(node, n, items);
        } else {
            self.itemLoop(node, n);
        }
        self.closeScope(mark, node);
        self.frame.bindings.truncate(names);
    }

    private function rangeLoop(self: &mut Compiler, node: u32, n: Node, range: Node): void {
        if (range.a == 0 || range.b == 0) {
            self.errorAt(n.b, "a loop range needs a start and an end");
            return;
        }
        const number = self.isLiteral(range.b) ? self.startType(range.a) : ANY;
        if (self.types.kind(number) == TypeKind.Open) {
            const local = self.local(EMPTY, number, true, node);
            self.frame.bindings.push(Binding { name: self.ast.get(n.a).a, place: local, type: number, narrowed: false, node: n.a });
            self.body(n.c, self.label(), self.label());
            self.frame.live = true;
            return;
        }
        const (first, last) = number == ANY ? self.pair(range.a, range.b, ANY) : (self.expr(range.a, number), self.expr(range.b, number));
        if (first.type == ERROR || last.type == ERROR || first.type == NEVER || last.type == NEVER) { return; }
        if (first.type != last.type || !self.types.isInteger(first.type)) {
            const types = `${self.describe(first.type)} and ${self.describe(last.type)}`;
            self.errorAt(n.b, `a loop range needs two integers of one type, found ${types}`);
            return;
        }
        const type = first.type;
        const start = self.hold(first, true, n.b);
        const stop = self.hold(last, true, n.b);
        const counter = self.local(EMPTY, type, true, node);
        self.emit(Op.Assign, 0, counter, start, 0, 0, node);
        const exit = self.label();
        const next = self.label();
        const top = self.label();
        self.jump(top, node);
        self.place(top, node);
        const inclusive = range.c == 1;
        const operator = inclusive ? Tok.LessEqual : Tok.Less;
        self.compareBranch(node, counter, operator, stop, exit);
        const mark = self.frame.cleanups.length;
        const pattern = self.ast.get(n.a);
        const current = self.frame.body.addOperand(OperandKind.Copy, type, counter as u64);
        if (pattern.kind == Kind.BindPattern) {
            const local = self.local(pattern.a, type, n.d == 1, n.a);
            self.emit(Op.Assign, 0, local, current, 0, 0, node);
            self.schedule(local);
            self.observeName(n.a, pattern.a, type, 0);
            self.frame.bindings.push(Binding { name: pattern.a, place: local, type: type, narrowed: false, node: n.a });
        } else if (pattern.kind != Kind.AnyPattern) {
            self.errorAt(n.a, "a range yields single numbers");
        }
        self.body(n.c, exit, next);
        self.place(next, node);
        self.closeScope(mark, node);
        // The last value of an inclusive range may be the largest of its type.
        if (inclusive) { self.compareBranch(node, counter, Tok.Less, stop, exit); }
        const one = self.integer(type, 1).operand;
        const step = self.frame.body.addOperand(OperandKind.Copy, type, counter as u64);
        self.emit(Op.Binary, Tok.Plus as u32, counter, step, one, 0, node);
        self.jump(top, node);
        self.place(exit, node);
    }

    private function compareBranch(self: &mut Compiler, node: u32, left: u32, operator: Tok, right: u32, otherwise: u32): void {
        const type = self.frame.body.place(left).type;
        const operand = self.frame.body.addOperand(OperandKind.Copy, type, left as u64);
        const test = self.local(EMPTY, BOOL, true, node);
        self.emit(Op.Binary, operator as u32, test, operand, right, 0, node);
        self.branch(self.frame.body.addOperand(OperandKind.Copy, BOOL, test as u64), otherwise, node);
    }

    private function itemLoop(self: &mut Compiler, node: u32, n: Node): void {
        let raw = self.raw(n.b, ANY);
        if (raw.type == ERROR || raw.type == NEVER) {
            self.declareNames(n.a, ERROR);
            return;
        }
        if ((n.d & 2) != 0) { return self.awaitLoop(node, n, raw); }
        const mutableSlice = self.types.kind(raw.type) == TypeKind.Reference && self.types.isMutable(raw.type)
            || self.types.kind(raw.type) == TypeKind.Slice && self.types.isMutable(raw.type);
        while (true) {
            const type = self.types.stripReferences(raw.type);
            if (self.heldBy(type) == ERROR || self.findMethod(type, NEXT) != null || self.findMethod(type, ITERATE) != null) { break; }
            raw = self.lend(n.b, raw, mutableSlice)!;
            if (raw.type == ERROR) { return self.declareNames(n.a, ERROR); }
        }
        if (self.types.kind(raw.type) == TypeKind.Struct && self.findMethod(raw.type, INTO_ITERATOR) != null) {
            self.frame.lenders.set(n.a, n.b);
        }
        const slice = self.sliceOf(raw, mutableSlice, n.b);
        if (slice != null) {
            const (exit, next) = (self.label(), self.label());
            const place = self.materialize(slice!, n.b);
            const counter = self.local(EMPTY, USIZE, true, node);
            self.emit(Op.Assign, 0, counter, self.integer(USIZE, 0).operand, 0, 0, node);
            const top = self.label();
            self.jump(top, node);
            self.place(top, node);
            const length = self.placeValue(self.project(place, Projection.Field, 1, 0, USIZE));
            self.compareBranch(node, counter, Tok.Less, self.use(length, node), exit);
            const mark = self.frame.cleanups.length;
            const at = self.frame.body.addOperand(OperandKind.Copy, USIZE, counter as u64);
            const element = self.types.argument(slice!.type, 0);
            const item = self.project(place, Projection.Index, at, 0, element);
            self.destructure(n.a, item, self.types.isMutable(slice!.type) ? 2 : 1, (n.d & 1) == 1);
            self.body(n.c, exit, next);
            self.place(next, node);
            self.closeScope(mark, node);
            const step = self.frame.body.addOperand(OperandKind.Copy, USIZE, counter as u64);
            self.emit(Op.Binary, Tok.Plus as u32, counter, step, self.integer(USIZE, 1).operand, 0, node);
            self.jump(top, node);
            self.place(exit, node);
            return;
        }
        let found = self.findMethod(self.types.stripReferences(raw.type), NEXT);
        const collection = self.findMethod(self.types.stripReferences(raw.type), ITERATE);
        if (found == null && collection != null) {
            // Collections such as maps create an iterator that borrows them.
            raw = self.callMethod(n.b, collection!, self.follow(raw, n.b));
            if (raw.type == ERROR) {
                self.declareNames(n.a, ERROR);
                return;
            }
            found = self.findMethod(raw.type, NEXT);
        }
        if (found == null) {
            const isAsync = self.findMethod(self.types.stripReferences(raw.type), NEXT_ASYNC) != null;
            const isText = self.types.stripReferences(raw.type) == STR || self.types.stripReferences(raw.type) == self.stringType();
            const hint = isAsync ? " without waiting, write 'for await'" : isText ? ", call 'chars()' for its characters or 'bytes()' for its bytes" : "";
            self.errorAt(n.b, `${self.describe(raw.type)} cannot be iterated${hint}`);
            if (isText && !isAsync) {
                const list = self.ast.get(n.b);
                self.sources.suggest(list.start, list.end, list.end, `.chars()`);
            }
            self.declareNames(n.a, ERROR);
            return;
        }
        self.visitItems(node, n, raw, found!);
    }

    // Lower `for await (const item of source)`. The type of the source has a
    // method `nextAsync` whose future ends with the next item.
    private function awaitLoop(self: &mut Compiler, node: u32, n: Node, source: Value): void {
        let raw = source;
        while (true) {
            const type = self.types.stripReferences(raw.type);
            const found = self.findMethod(type, NEXT_ASYNC);
            if (found != null) { return self.visitItems(node, n, raw, found!); }
            if (self.heldBy(type) == ERROR) { break; }
            raw = self.lend(n.b, raw, true)!;
            if (raw.type == ERROR) { return self.declareNames(n.a, ERROR); }
        }
        const type = self.types.stripReferences(source.type);
        const isPlain = self.sliceOf(source, false, n.b) != null || self.findMethod(type, NEXT) != null || self.findMethod(type, ITERATE) != null;
        const hint = isPlain ? "has its items at once, write 'for' without 'await'" : "has no method 'nextAsync' to wait for";
        self.errorAt(n.b, `${self.describe(source.type)} ${hint}`);
        self.declareNames(n.a, ERROR);
    }

    // Run the body of a loop for what a method of an iterator returns until it
    // is null.
    private function visitItems(self: &mut Compiler, node: u32, n: Node, raw: Value, found: Method): void {
        const (exit, next) = (self.label(), self.label());
        // The loop owns an iterator that is not borrowed.
        let iterator = self.follow(raw, n.b);
        if (iterator.type == raw.type) {
            const operand = self.use(raw, n.b);
            const owned = self.local(EMPTY, raw.type, true, n.b);
            self.initialize(owned, operand, n.b);
            self.schedule(owned);
            iterator = self.placeValue(owned);
        }
        self.jump(next, node);
        self.place(next, node);
        const mark = self.frame.cleanups.length;
        let item = self.callMethod(n.b, found, iterator);
        if ((n.d & 2) != 0) { item = self.awaitValue(node, n.b, item); }
        if (item.type == ERROR || item.type == NEVER) { return self.declareNames(n.a, ERROR); }
        const present = self.isPresent(item.place, node);
        self.branch(present, exit, node);
        const inner = self.types.argument(item.type, 0);
        const payload = self.project(item.place, Projection.Payload, 0, 1, inner);
        self.destructure(n.a, payload, 0, (n.d & 1) == 1);
        self.frame.loops.push(Loop { label: replace(&mut self.frame.label, 0), exit: exit, next: next, cleanups: mark });
        self.block(n.c, VOID);
        self.frame.loops.pop();
        self.unwind(mark, node);
        self.jump(next, node);
        self.place(exit, node);
        // The item is null here, so only its names go out of scope.
        self.frame.cleanups.truncate(mark);
    }
}

// Whether a pattern consists of others.
function hasParts(kind: Kind): bool {
    return kind == Kind.TuplePattern || kind == Kind.StructPattern || kind == Kind.ListPattern;
}
