// Lowering of `match` expressions and patterns.
import { Kind, MUTABLE, Node, PRIVATE } from "./ast.dm";
import { Binding, Cleanup, Compiler, EntityKind, Matched, plural } from "./compiler.dm";
import { Tok } from "./lexer.dm";
import { Value, nothing } from "./lower.dm";
import { Op, OperandKind, Projection } from "./mir.dm";
import { AS_SLICE, AS_STR, EMPTY } from "./symbols.dm";
import { ANY, BOOL, ERROR, I64, NEVER, STR, TypeKind, USIZE, VOID } from "./types.dm";
import { FieldInfo } from "./typing.dm";
import { truncate } from "std/core/intrinsics";

// How a scrutinee place is reached.
const BY_VALUE: u32 = 0;
const SHARED: u32 = 1;
const EXCLUSIVE: u32 = 2;
// Combinations of alternatives with names in one pattern.
const MOST_WAYS: usize = 64;

extend Compiler {
    function matching(self: &mut Compiler, node: u32, n: Node, want: u32, discard: bool): Value {
        const arms = self.ast.itemsOf(n.b);
        const canBeNull = want == ANY && !discard && arms.iterate().some((arm) => self.isNull(self.ast.get(*arm).c));
        if (!canBeNull) { return self.matchArms(node, n, want, discard, false); }
        const state = self.snapshot();
        const names = self.frame.bindings.length;
        const inner = self.matchArms(node, n, ANY, false, true).type;
        self.rollback(state);
        self.frame.bindings.truncate(names);
        return self.matchArms(node, n, self.orNull(inner), false, false);
    }

    // With `skipsNull`, arms that are `null` do not count, which gives the type
    // of the others.
    private function matchArms(self: &mut Compiler, node: u32, n: Node, want: u32, discard: bool, skipsNull: bool): Value {
        let patterns = Vector<u32>.new();
        for (const i of 0..self.ast.count(n.b)) { patterns.push(self.ast.get(self.ast.item(n.b, i)).a); }
        const state = self.snapshot();
        const first = self.frame.bindings.length;
        const matches = self.frame.matches.length;
        const (raw, mode) = self.subject(n.a, &patterns);
        if (raw.type == ERROR || raw.type == NEVER) { return raw; }
        const place = raw.place;
        const type = raw.type;
        const dest = self.joined(want, node);
        const end = self.label();
        let result = want;
        if (discard) { result = VOID; }
        for (const i of 0..self.ast.count(n.b)) {
            const arm = self.ast.get(self.ast.item(n.b, i));
            const next = self.label();
            const names = self.frame.bindings.length;
            const mark = self.frame.cleanups.length;
            self.admit(arm.a, place, mode, next, arm.b != 0);
            self.checkNames(arm.a, names);
            if (arm.b != 0) {
                self.pass(arm.b, next, self.frame.cleanups.length);
                self.narrow(arm.b, true);
            }
            const inner = self.frame.cleanups.length;
            if (discard) {
                self.discard(arm.c);
            } else if (!skipsNull || !self.isNull(arm.c)) {
                if (want == ANY && result != ANY && result != VOID && result != ERROR) {
                    const plain = self.readFallback(arm.c, result, ANY);
                    if (plain != result) {
                        // An arm before this one is a reference to what this one is.
                        self.rollback(state);
                        self.frame.bindings.truncate(first);
                        self.frame.matches.truncate(matches);
                        return self.matchArms(node, n, plain, false, skipsNull);
                    }
                }
                result = self.branchValue(arm.c, dest, result);
            }
            // What the result borrows from lives on.
            const kept = Vector<Cleanup>.from(self.frame.cleanups[inner..]);
            self.frame.cleanups.truncate(inner);
            self.closeScope(mark, arm.c);
            self.frame.cleanups.append(&kept);
            self.frame.bindings.truncate(names);
            self.jump(end, arm.c);
            self.place(next, node);
        }
        self.checkExhaustive(node, n, type);
        self.emit(Op.Unreachable, 0, 0, 0, 0, 0, node);
        self.frame.live = false;
        self.place(end, node);
        if (discard) { return nothing(self.frame.live ? VOID : NEVER); }
        return self.joinedValue(dest, result);
    }

    // Prepare a value for patterns: the place of its parts, and how names reach
    // them.
    private function subject(self: &mut Compiler, node: u32, patterns: &Vector<u32>): (Value, u32) {
        const raw = self.raw(node, ANY);
        if (raw.type == ERROR || raw.type == NEVER) { return (raw, BY_VALUE); }
        if (!self.requireValue(node, raw.type)) { return (nothing(ERROR), BY_VALUE); }
        if (self.types.kind(raw.type) == TypeKind.Reference) { return (self.follow(raw, node), self.modeOf(raw)); }
        const type = raw.type;
        const place = self.materialize(raw, node);
        if (self.isCopyable(type) || !patterns.iterate().some((pattern) => self.patternMoves(*pattern, type))) {
            return (self.placeValue(place), BY_VALUE);
        }
        // The patterns consume the value, and names alias its parts.
        const operand = self.use(self.placeValue(place), node);
        const owned = self.local(EMPTY, type, false, node);
        self.initialize(owned, operand, node);
        self.schedule(owned);
        return (self.placeValue(owned), BY_VALUE);
    }

    // Report names that a pattern declares twice.
    private function checkNames(self: &mut Compiler, pattern: u32, first: usize): void {
        for (const n of first + 1..self.frame.bindings.length) {
            const name = self.frame.bindings[n].name;
            if (self.frame.bindings[first..n].iterate().every((other) => other.name != name)) { continue; }
            self.errorAt(pattern, `'${self.text(name)}' is declared more than once`);
        }
    }

    // Conditions with patterns

    // Whether a condition can give names to parts of a value. Its temporaries
    // live as long as the names, which can refer to them.
    function bindsNames(self: &Compiler, node: u32): bool {
        const n = self.ast.get(node);
        if (n.kind == Kind.Unary) { return n.b == Tok.Bang as u32 && self.bindsNames(n.a); }
        if (n.kind == Kind.Is) { return self.hasNames(n.b, false); }
        const isLogical = n.kind == Kind.Binary && (n.c == Tok.AmpAmp as u32 || n.c == Tok.PipePipe as u32);
        return isLogical && (self.bindsNames(n.a) || self.bindsNames(n.b));
    }

    // Whether names can be inside of a pattern. A name alone is a variant or a
    // constant.
    private function hasNames(self: &Compiler, pattern: u32, inside: bool): bool {
        const p = self.ast.get(pattern);
        return match (p.kind) {
            BindPattern => inside,
            VariantPattern => self.ast.itemsOf(p.c).iterate().some((item) => self.hasNames(*item, true)),
            TuplePattern | StructPattern | ListPattern => self.ast.itemsOf(p.a).iterate().some((item) => self.hasNames(*item, true)),
            OrPattern => self.ast.itemsOf(p.a).iterate().some((item) => self.hasNames(*item, inside)),
            FieldPattern => self.hasNames(p.b, true),
            RestPattern => p.a != 0,
            _ => false,
        };
    }

    // A condition with patterns as a value.
    function decided(self: &mut Compiler, node: u32): Value {
        const dest = self.temporary(BOOL, node);
        const no = self.label();
        const end = self.label();
        self.decide(node, true, no);
        self.emit(Op.Assign, 0, dest, self.constant(OperandKind.Integer, BOOL, 1).operand, 0, 0, node);
        self.jump(end, node);
        self.place(no, node);
        self.emit(Op.Assign, 0, dest, self.constant(OperandKind.Integer, BOOL, 0).operand, 0, 0, node);
        self.jump(end, node);
        self.place(end, node);
        return self.placeValue(dest);
    }

    // Continue when the condition is `holds`, and go to `otherwise` if not.
    // Names of patterns exist on the paths where the pattern matched, and
    // `narrow` makes them visible there.
    function decide(self: &mut Compiler, node: u32, holds: bool, otherwise: u32): void {
        const n = self.ast.get(node);
        if (n.kind == Kind.Unary && n.b == Tok.Bang as u32) {
            self.decide(n.a, !holds, otherwise);
            return;
        }
        if (n.kind == Kind.Binary && (n.c == Tok.AmpAmp as u32 || n.c == Tok.PipePipe as u32)) {
            const isAnd = n.c == Tok.AmpAmp as u32;
            const done = self.label();
            const names = self.frame.bindings.length;
            self.decide(n.a, isAnd, isAnd == holds ? otherwise : done);
            self.narrow(n.a, isAnd);
            self.decide(n.b, holds, otherwise);
            self.frame.bindings.truncate(names);
            self.jump(done, node);
            self.place(done, node);
            return;
        }
        const next = self.label();
        if (n.kind == Kind.Is) {
            self.matchOnce(node, n, holds ? otherwise : next);
        } else {
            const condition = self.use(self.expr(node, BOOL), node);
            self.branch(condition, holds ? otherwise : next, node);
        }
        if (holds) { return; }
        self.jump(otherwise, node);
        self.place(next, node);
    }

    // Go to `otherwise` unless a condition holds, and leave the scopes above
    // `mark` on the way.
    function pass(self: &mut Compiler, node: u32, otherwise: u32, mark: usize): void {
        if (!self.bindsNames(node)) {
            const condition = self.condition(node);
            self.branch(condition, otherwise, node);
            return;
        }
        const no = self.label();
        const yes = self.label();
        self.decide(node, true, no);
        self.jump(yes, node);
        self.place(no, node);
        self.unwind(mark, node);
        self.jump(otherwise, node);
        self.place(yes, node);
    }

    // `value is pattern`
    private function matchOnce(self: &mut Compiler, node: u32, n: Node, otherwise: u32): void {
        const first = self.frame.bindings.length;
        const (value, mode) = self.subject(n.a, &Vector.from([n.b]));
        if (value.type == ERROR || value.type == NEVER) {
            self.declareAll(n.b);
        } else {
            const p = self.ast.get(n.b);
            if (p.kind == Kind.AnyPattern || self.introducesName(p, value.type)) {
                const name = p.kind == Kind.AnyPattern ? "_" : self.text(p.a);
                self.errorAt(n.b, `'${name}' matches every value, compare with '==' or write a pattern`);
            }
            self.admit(n.b, value.place, mode, otherwise, false);
            self.checkNames(n.b, first);
        }
        const names = Vector<Binding>.from(self.frame.bindings[first..]);
        self.frame.bindings.truncate(first);
        self.frame.matches.push(Matched { node: node, names: names });
    }

    // Go to `otherwise` unless a value matches a pattern, and give names to its
    // parts. Alternatives with names are tried one after another. Each of them
    // stores what it found in the same variables.
    private function admit(self: &mut Compiler, pattern: u32, place: u32, mode: u32, otherwise: u32, isGuarded: bool): void {
        const ways = self.hasAlternatives(pattern) ? self.waysOf(pattern, self.frame.body.place(place).type) : Vector<u32>.new();
        if (ways.length < 2) {
            self.test(pattern, place, otherwise);
            self.bind(pattern, place, mode);
            return;
        }
        const first = self.frame.bindings.length;
        const mark = self.frame.cleanups.length;
        const found = self.label();
        let shared = Vector<Binding>.new();
        for (const i of 0..ways.length) {
            const next = i + 1 < ways.length ? self.label() : otherwise;
            self.test(ways[i], place, next);
            self.bind(ways[i], place, mode);
            self.checkNames(pattern, first);
            const names = Vector<Binding>.from(self.frame.bindings[first..]);
            self.frame.bindings.truncate(first);
            // Only references and plain values are here, which nobody destroys.
            self.frame.cleanups.truncate(mark);
            if (i == 0) {
                for (const name of &names) {
                    const isStored = name.type != VOID && name.type != ERROR;
                    shared.push(Binding { ...*name, place: isStored ? self.local(name.name, name.type, false, name.node) : name.place });
                    if (!isGuarded || !isStored || self.isCopyable(name.type)) { continue; }
                    self.errorAt(name.node, `'${self.text(name.name)}' takes its value out of one of the alternatives, which has to wait for the condition, match a reference`);
                }
            }
            for (const name of &shared) {
                const own = names.iterate().find((other) => other.name == name.name);
                if (own == null) { self.errorAt(pattern, `every alternative needs the name '${self.text(name.name)}'`); continue; }
                if (own!.type == ERROR || name.type == ERROR) { continue; }
                if (own!.type != name.type) {
                    self.errorAt(own!.node, `'${self.text(name.name)}' is ${self.describe(own!.type)} here, and ${self.describe(name.type)} in the alternative before`);
                    continue;
                }
                if (own!.type == VOID) { continue; }
                const operand = self.use(self.placeValue(own!.place), name.node);
                self.initialize(name.place, operand, name.node);
            }
            for (const name of &names) {
                if (shared.iterate().every((other) => other.name != name.name)) { self.errorAt(pattern, `every alternative needs the name '${self.text(name.name)}'`); }
            }
            self.jump(found, ways[i]);
            if (i + 1 < ways.length) { self.place(next, ways[i]); }
        }
        self.place(found, pattern);
        for (const name of &shared) { if (name.type != VOID && name.type != ERROR) { self.schedule(name.place); } }
        self.frame.bindings.append(&shared);
    }

    private function hasAlternatives(self: &Compiler, pattern: u32): bool {
        const p = self.ast.get(pattern);
        return match (p.kind) {
            OrPattern => true,
            VariantPattern => self.ast.itemsOf(p.c).iterate().some((item) => self.hasAlternatives(*item)),
            TuplePattern | StructPattern | ListPattern => self.ast.itemsOf(p.a).iterate().some((item) => self.hasAlternatives(*item)),
            FieldPattern => self.hasAlternatives(p.b),
            _ => false,
        };
    }

    // The patterns without alternatives that bind names, one of which matches
    // if this one does.
    private function waysOf(self: &mut Compiler, pattern: u32, type: u32): Vector<u32> {
        const p = self.ast.get(pattern);
        const inner = self.types.stripReferences(type);
        const one = Vector<u32>.from([pattern]);
        // The type of each part, and the list with their patterns.
        let parts = Vector<(u32, u32)>.new();
        match (p.kind) {
            OrPattern => {
                if (!self.namesParts(pattern, type)) { return one; }
                let out = Vector<u32>.new();
                for (const item of &self.ast.itemsOf(p.a)) { out.append(&self.waysOf(*item, type)); }
                return out;
            },
            VariantPattern => {
                const variant = self.findVariant(inner, p.b) ?? return one;
                parts = self.ast.itemsOf(p.c).iterate().zip(self.payload(inner, variant).iterate()).map((pair) => (*pair.0, *pair.1)).collect();
                if (parts.length != self.ast.count(p.c) as usize) { return one; }
            },
            TuplePattern => {
                if (self.types.kind(inner) != TypeKind.Tuple || self.types.get(inner).count != self.ast.count(p.a)) { return one; }
                parts = self.ast.itemsOf(p.a).iterate().zip(self.types.argumentList(inner).iterate()).map((pair) => (*pair.0, *pair.1)).collect();
            },
            StructPattern => {
                for (const item of &self.ast.itemsOf(p.a)) {
                    const info = self.types.kind(inner) == TypeKind.Struct ? self.findField(inner, self.ast.get(*item).a) : null;
                    if (info == null) { return one; }
                    parts.push((*item, info!.type));
                }
            },
            FieldPattern => {
                const ways = self.waysOf(p.b, type);
                if (ways.length == 1) { return one; }
                return ways.iterate().map((way) => self.ast.add(Node { ...p, b: *way })).collect();
            },
            ListPattern => {
                const element = self.elementType(inner) ?? return one;
                for (const item of &self.ast.itemsOf(p.a)) { parts.push((*item, element)); }
            },
            _ => { return one; },
        }
        let lists = Vector<Vector<u32>>.from([Vector<u32>.new()]);
        for (const (item, kind) of &parts) {
            const ways = self.waysOf(*item, kind);
            let next = Vector<Vector<u32>>.new();
            for (const list of &lists) {
                for (const way of &ways) {
                    let longer = list.clone();
                    longer.push(*way);
                    next.push(longer);
                }
            }
            lists = next;
            if (lists.length > MOST_WAYS) {
                self.errorAt(pattern, "this pattern has too many combinations of alternatives with names");
                return one;
            }
        }
        if (lists.length == 1) { return one; }
        let out = Vector<u32>.new();
        for (const list of &lists) {
            const items = self.ast.addList(list);
            out.push(self.ast.add(p.kind == Kind.VariantPattern ? Node { ...p, c: items } : Node { ...p, a: items }));
        }
        return out;
    }

    // Declare the names of a pattern whose value has an error.
    private function declareAll(self: &mut Compiler, pattern: u32): void {
        const p = self.ast.get(pattern);
        match (p.kind) {
            BindPattern => {
                const place = self.local(p.a, ERROR, true, pattern);
                self.frame.bindings.push(Binding { name: p.a, place: place, type: ERROR, narrowed: false, node: pattern });
            },
            VariantPattern => {
                for (const item of &self.ast.itemsOf(p.c)) { self.declareAll(*item); }
            },
            TuplePattern | StructPattern | ListPattern => {
                for (const item of &self.ast.itemsOf(p.a)) { self.declareAll(*item); }
            },
            OrPattern => { self.declareAll(self.ast.item(p.a, 0)); },
            FieldPattern => { self.declareAll(p.b); },
            RestPattern => { if (p.a != 0) { self.declareAll(p.a); } },
            _ => {},
        }
    }

    // Show the names of an `is` pattern where it holds.
    function showNames(self: &mut Compiler, node: u32): void {
        for (const i of 0..self.frame.matches.length) {
            const matched = &self.frame.matches[self.frame.matches.length - 1 - i];
            if (matched.node != node) { continue; }
            const names = matched.names.clone();
            self.frame.bindings.append(&names);
            return;
        }
    }

    private function modeOf(self: &Compiler, value: Value): u32 {
        let type = value.type;
        let mode = EXCLUSIVE;
        while (self.types.kind(type) == TypeKind.Reference) {
            if (!self.types.isMutable(type)) { mode = SHARED; }
            type = self.types.argument(type, 0);
        }
        return mode;
    }

    // Whether a name in some pattern takes ownership of a part of the value.
    private function movesPayload(self: &mut Compiler, n: Node, type: u32): bool {
        for (const i of 0..self.ast.count(n.b)) {
            if (self.patternMoves(self.ast.get(self.ast.item(n.b, i)).a, type)) { return true; }
        }
        return false;
    }

    function patternMoves(self: &mut Compiler, pattern: u32, type: u32): bool {
        const p = self.ast.get(pattern);
        match (p.kind) {
            BindPattern => { return self.introducesName(p, type) && !self.isCopyable(type); },
            OrPattern => {
                for (const i of 0..self.ast.count(p.a)) {
                    if (self.patternMoves(self.ast.item(p.a, i), type)) { return true; }
                }
            },
            VariantPattern => {
                const variant = self.findVariant(type, p.b);
                if (variant == null) { return false; }
                const payload = self.payload(type, variant!);
                for (const i of 0..payload.length.min(self.ast.count(p.c) as usize)) {
                    if (self.patternMoves(self.ast.item(p.c, i as u32), payload[i])) { return true; }
                }
            },
            TuplePattern => {
                if (self.types.kind(type) != TypeKind.Tuple) { return false; }
                for (const i of 0..self.ast.count(p.a).min(self.types.get(type).count)) {
                    if (self.patternMoves(self.ast.item(p.a, i), self.types.argument(type, i))) { return true; }
                }
            },
            StructPattern => {
                for (const (field, inner) of &self.patternFields(p, type)) {
                    if (self.patternMoves(*inner, field.type)) { return true; }
                }
            },
            _ => {},
        }
        return false;
    }

    // The fields a pattern names, with the pattern for each one. Fields that
    // do not exist are left out, `checkFields` reports them.
    function patternFields(self: &mut Compiler, p: Node, type: u32): Vector<(FieldInfo, u32)> {
        let out = Vector<(FieldInfo, u32)>.new();
        if (self.types.kind(type) != TypeKind.Struct) { return out; }
        for (const i of 0..self.ast.count(p.a)) {
            const item = self.ast.get(self.ast.item(p.a, i));
            const info = self.findField(type, item.a);
            if (info != null) { out.push((info!, item.b)); }
        }
        return out;
    }

    // Report a pattern in brackets for something else than a list.
    function listMismatch(self: &mut Compiler, pattern: u32, p: Node, type: u32): void {
        const plain = self.types.get(self.types.stripReferences(type));
        const isTuple = plain.kind == TypeKind.Tuple && plain.count == self.ast.count(p.a);
        self.errorAt(pattern, `this pattern does not match ${self.describe(type)}${isTuple ? ", the parts of a tuple stand in parentheses" : ""}`);
        if (!isTuple) { return; }
        const text = self.sources.textOf(p.start, p.end);
        self.sources.suggest(p.start, p.start, p.end, `(${text[1..text.length - 1]})`);
    }

    // Report the fields of a pattern that cannot be used.
    function checkFields(self: &mut Compiler, pattern: u32, p: Node, type: u32): bool {
        if (self.types.kind(type) != TypeKind.Struct || self.isUnion(type)) {
            self.errorAt(pattern, `this pattern does not match ${self.describe(type)}`);
            return false;
        }
        const declaration = self.types.get(type).data;
        const isForeign = self.owner(declaration) != self.frame.module;
        let isFine = true;
        for (const i of 0..self.ast.count(p.a)) {
            const id = self.ast.item(p.a, i);
            const name = self.ast.get(id).a;
            const info = self.findField(type, name);
            if (self.isProbe(name)) {
                self.notice(Field, type, 0);
                for (const other of self.ast.itemsOf(p.a)) { self.probe.taken.push(self.ast.get(other).a); }
                return false;
            }
            if (info == null) {
                self.unknownField(id, type, name);
                isFine = false;
                continue;
            }
            self.observeName(id, name, info!.type, self.ast.item(self.ast.get(declaration).c, info!.index));
            if (isForeign && (info!.flags & PRIVATE) != 0) { self.errorAt(id, `field '${self.text(name)}' is private`); }
        }
        return isFine;
    }

    // The variant a pattern names, if it is one.
    private function patternVariant(self: &Compiler, p: Node, type: u32): u32 | null {
        if (p.kind == Kind.BindPattern) { return self.findVariant(type, p.a); }
        if (p.kind == Kind.VariantPattern) { return self.findVariant(type, p.b); }
        return null;
    }

    // The constant of a module a pattern names, if it is one. Its value is
    // compared, so a name of a constant never turns into a new variable.
    private function patternConstant(self: &Compiler, p: Node, type: u32): u32 | null {
        if (p.kind != Kind.BindPattern || self.findVariant(type, p.a) != null) { return null; }
        const entity = self.lookup(p.a);
        if (entity == null || entity!.kind != EntityKind.Global) { return null; }
        return (self.ast.get(entity!.id).d & MUTABLE) == 0 ? Some(entity!.id) : null;
    }

    private function introducesName(self: &Compiler, p: Node, type: u32): bool {
        return p.kind == Kind.BindPattern
            && self.findVariant(type, p.a) == null
            && self.patternConstant(p, type) == null;
    }

    // Whether a pattern only matches some values of a type without parts.
    private function comparesValue(self: &Compiler, p: Node, type: u32): bool {
        return p.kind == Kind.LiteralPattern || self.patternConstant(p, type) != null;
    }

    // Go to `otherwise` unless the value in a place matches.
    private function test(self: &mut Compiler, pattern: u32, start: u32, otherwise: u32): void {
        const p = self.ast.get(pattern);
        if (p.kind == Kind.AnyPattern) { return; }
        const value = self.follow(self.placeValue(start), pattern);
        const place = value.place;
        const type = value.type;
        match (p.kind) {
            BindPattern | VariantPattern => {
                const variant = self.patternVariant(p, type);
                if (variant == null) {
                    const constant = self.patternConstant(p, type);
                    if (constant != null) {
                        self.observe(pattern, 0, 0, constant!);
                        const name = self.text(p.a);
                        const subject = self.comparable(pattern, value, `the constant '${name}'`);
                        if (subject.type == ERROR) { return; }
                        const known = self.global(constant!, pattern);
                        const expected = self.coerce(pattern, known, subject.type);
                        if (expected.type == ERROR) { return; }
                        self.require(pattern, subject, Tok.EqualEqual, self.use(expected, pattern), otherwise);
                        return;
                    }
                    if (p.kind == Kind.BindPattern) { return; }
                    if (self.isProbe(p.b)) { self.notice(Function, type, self.types.get(type).data); }
                    self.errorAt(pattern, `${self.describe(type)} has no variant '${self.text(p.b)}'`);
                    return;
                }
                const declaration = self.types.get(type).data;
                self.observeVariant(pattern, type, variant!);
                if (p.kind == Kind.VariantPattern && p.a != 0 && self.ast.get(declaration).a != p.a) {
                    const entity = self.lookup(p.a);
                    if (entity == null || entity!.id != declaration) {
                        self.errorAt(pattern, `expected a variant of ${self.describe(type)}`);
                    }
                }
                const payload = self.payload(type, variant!);
                const slots = self.ast.count(self.variantNode(type, variant!).b);
                let given = p.kind == Kind.VariantPattern ? self.ast.count(p.c) : 0;
                if (given == slots && payload.length < slots as usize) { given = payload.length as u32; }
                if (payload.length != given as usize) {
                    const name = self.text(self.variantNode(type, variant!).a);
                    self.errorAt(pattern, `'${name}' has ${payload.length} values, the pattern has ${given}`);
                    return;
                }
                if (self.fieldCount(type) > 1) {
                    const tag = self.compute(Op.Tag, 0, I64, place, 0, 0, pattern);
                    const expected = self.integer(I64, truncate<u64, i64>(self.discriminant(declaration, variant!))).operand;
                    self.require(pattern, tag, Tok.EqualEqual, expected, otherwise);
                }
                for (const i of 0..given) {
                    const type = payload[i as usize];
                    const part = self.project(place, Projection.Payload, i, variant!, type);
                    self.test(self.ast.item(p.c, i), part, otherwise);
                }
            },
            TuplePattern => {
                const ty = self.types.get(type);
                if (ty.kind != TypeKind.Tuple || ty.count != self.ast.count(p.a)) {
                    self.errorAt(pattern, `this pattern does not match ${self.describe(type)}`);
                    return;
                }
                for (const i of 0..ty.count) {
                    const part = self.project(place, Projection.Field, i, 0, self.types.argument(type, i));
                    self.test(self.ast.item(p.a, i), part, otherwise);
                }
            },
            StructPattern => {
                if (!self.checkFields(pattern, p, type)) { return; }
                for (const (field, inner) of &self.patternFields(p, type)) {
                    const part = self.project(place, Projection.Field, field.index, 0, field.type);
                    self.test(*inner, part, otherwise);
                }
            },
            ListPattern => {
                const element = self.elementType(type);
                const list = element == null ? null : self.sliceOf(value, false, pattern);
                if (list == null) {
                    self.listMismatch(pattern, p, type);
                    return;
                }
                const (before, after, isOpen) = self.listShape(p);
                const needed = before + after;
                const ty = self.types.get(type);
                if (ty.kind == TypeKind.Array && (needed > ty.data || !isOpen && needed != ty.data)) {
                    self.errorAt(pattern, `this pattern does not match ${self.describe(type)}`);
                    return;
                }
                const view = self.materialize(list!, pattern);
                const length = self.placeValue(self.project(view, Projection.Field, 1, 0, USIZE));
                const wanted = self.integer(USIZE, needed as u64).operand;
                if (!isOpen || needed > 0) {
                    self.require(pattern, length, isOpen ? Tok.GreaterEqual : Tok.EqualEqual, wanted, otherwise);
                }
                for (const (item, part) of &self.listParts(p, view, pattern)) { self.test(*item, *part, otherwise); }
            },
            LiteralPattern => {
                const literal = self.ast.get(p.a);
                if (literal.kind == Kind.Range) {
                    const low = self.expr(literal.a, type);
                    const high = self.expr(literal.b, type);
                    if (low.type == ERROR || high.type == ERROR) { return; }
                    if (!self.types.isInteger(type)) {
                        self.errorAt(pattern, "range patterns need integers");
                        return;
                    }
                    const first = self.use(low, pattern);
                    self.require(pattern, value, Tok.GreaterEqual, first, otherwise);
                    const last = self.use(high, pattern);
                    self.require(pattern, value, literal.c == 1 ? Tok.LessEqual : Tok.Less, last, otherwise);
                    return;
                }
                if (literal.kind == Kind.Null && self.isOption(type)) {
                    const tag = self.compute(Op.Tag, 0, I64, place, 0, 0, pattern);
                    self.require(pattern, tag, Tok.EqualEqual, self.integer(I64, 0).operand, otherwise);
                    return;
                }
                const subject = self.comparable(pattern, value, "a literal");
                if (subject.type == ERROR) { return; }
                const expected = self.expr(p.a, subject.type);
                if (expected.type == ERROR) { return; }
                self.require(pattern, subject, Tok.EqualEqual, self.use(expected, pattern), otherwise);
            },
            OrPattern => {
                const found = self.label();
                const count = self.ast.count(p.a);
                for (const i of 0..count) {
                    const item = self.ast.item(p.a, i);
                    if (i + 1 == count) {
                        self.test(item, place, otherwise);
                        break;
                    }
                    const next = self.label();
                    self.test(item, place, next);
                    self.jump(found, item);
                    self.place(next, item);
                }
                self.jump(found, pattern);
                self.place(found, pattern);
            },
            _ => { self.errorAt(pattern, "expected a pattern"); },
        }
    }

    // The type of the elements that a list pattern sees.
    function elementType(self: &mut Compiler, type: u32): u32 | null {
        const kind = self.types.kind(type);
        if (kind == TypeKind.Slice || kind == TypeKind.Array) { return self.types.argument(type, 0); }
        if (kind != TypeKind.Struct || self.viewMethod(type, AS_STR) != null) { return null; }
        const method = self.viewMethod(type, AS_SLICE) ?? return null;
        const n = self.ast.get(method.node);
        const saved = self.enter(method.module, method.env.clone());
        const result = self.resolve(self.ast.functionInfo(n).result);
        self.leave(saved);
        return self.types.kind(result) == TypeKind.Slice ? Some(self.types.argument(result, 0)) : null;
    }

    // The number of elements before and after `..`, and whether there is one.
    function listShape(self: &Compiler, p: Node): (u32, u32, bool) {
        const count = self.ast.count(p.a);
        for (const i of 0..count) {
            if (self.ast.get(self.ast.item(p.a, i)).kind == Kind.RestPattern) { return (i, count - i - 1, true); }
        }
        return (count, 0, false);
    }

    // The patterns of single elements, and their places in a slice that is
    // long enough.
    private function listParts(self: &mut Compiler, p: Node, view: u32, node: u32): Vector<(u32, u32)> {
        const (before, after, _) = self.listShape(p);
        const element = self.types.argument(self.frame.body.place(view).type, 0);
        const count = self.ast.count(p.a);
        let parts = Vector<(u32, u32)>.new();
        for (const i of 0..count) {
            if (i >= before && i < count - after) { continue; }
            const at = i < before ? self.integer(USIZE, i as u64).operand : self.fromEnd(view, count - i, node);
            parts.push((self.ast.item(p.a, i), self.project(view, Projection.Index, at, 0, element)));
        }
        return parts;
    }

    // An index that counts from the end of a slice.
    private function fromEnd(self: &mut Compiler, view: u32, count: u32, node: u32): u32 {
        const length = self.use(self.placeValue(self.project(view, Projection.Field, 1, 0, USIZE)), node);
        const distance = self.integer(USIZE, count as u64).operand;
        return self.use(self.compute(Op.Binary, Tok.Minus as u32, USIZE, length, distance, 0, node), node);
    }

    // The form of a value that patterns compare with `==`.
    private function comparable(self: &mut Compiler, node: u32, value: Value, what: str): Value {
        const type = value.type;
        if (self.types.isInteger(type) || self.types.isFloat(type) || type == BOOL || type == STR) { return value; }
        const text = self.textOf(value, node);
        if (text != null) { return text!; }
        if (type == ERROR) { return value; }
        self.errorAt(node, `${self.describe(type)} cannot be matched with ${what}`);
        return nothing(ERROR);
    }

    private function require(self: &mut Compiler, node: u32, value: Value, operator: Tok, expected: u32, otherwise: u32): void {
        const operand = self.use(value, node);
        const test = self.compute(Op.Binary, operator as u32, BOOL, operand, expected, 0, node);
        self.branch(self.use(test, node), otherwise, node);
    }

    private function namesParts(self: &mut Compiler, pattern: u32, type: u32): bool {
        const p = self.ast.get(pattern);
        const inner = self.types.stripReferences(type);
        match (p.kind) {
            BindPattern => { return self.introducesName(p, inner); },
            VariantPattern => {
                const variant = self.findVariant(inner, p.b);
                if (variant == null) { return false; }
                const payload = self.payload(inner, variant!);
                for (const i of 0..payload.length.min(self.ast.count(p.c) as usize)) {
                    if (self.namesParts(self.ast.item(p.c, i as u32), payload[i])) { return true; }
                }
            },
            TuplePattern => {
                if (self.types.kind(inner) != TypeKind.Tuple) { return false; }
                for (const i of 0..self.ast.count(p.a).min(self.types.get(inner).count)) {
                    if (self.namesParts(self.ast.item(p.a, i), self.types.argument(inner, i))) { return true; }
                }
            },
            StructPattern => {
                for (const (field, part) of &self.patternFields(p, inner)) {
                    if (self.namesParts(*part, field.type)) { return true; }
                }
            },
            OrPattern => { return self.ast.itemsOf(p.a).iterate().some((item) => self.namesParts(*item, type)); },
            ListPattern => {
                const element = self.elementType(inner) ?? return false;
                for (const item of &self.ast.itemsOf(p.a)) {
                    const part = self.ast.get(*item);
                    if (part.kind == Kind.RestPattern ? part.a != 0 : self.namesParts(*item, element)) { return true; }
                }
            },
            _ => {},
        }
        return false;
    }

    // Give names to the parts of a value that matched a pattern.
    private function bind(self: &mut Compiler, pattern: u32, start: u32, mode: u32): void {
        const p = self.ast.get(pattern);
        const kind = p.kind;
        const hasParts = match (kind) {
            BindPattern | VariantPattern | TuplePattern | StructPattern | ListPattern => true,
            _ => false,
        };
        if (!hasParts) { return; }
        const first = self.placeValue(start);
        const value = self.follow(first, pattern);
        const type = value.type;
        const variant = self.patternVariant(p, type);
        if (kind == Kind.BindPattern && variant == null) {
            if (!self.introducesName(p, type)) { return; }
            self.bindName(pattern, p.a, start, mode);
            return;
        }
        let inner = mode;
        if (self.types.kind(first.type) == TypeKind.Reference) {
            const found = self.modeOf(first);
            inner = mode == SHARED ? SHARED : found;
        }
        if (kind == Kind.TuplePattern) {
            for (const i of 0..self.ast.count(p.a).min(self.types.get(type).count)) {
                const part = self.project(value.place, Projection.Field, i, 0, self.types.argument(type, i));
                self.bind(self.ast.item(p.a, i), part, inner);
            }
            return;
        }
        if (kind == Kind.StructPattern) {
            for (const (field, name) of &self.patternFields(p, type)) {
                const part = self.project(value.place, Projection.Field, field.index, 0, field.type);
                self.bind(*name, part, inner);
            }
            return;
        }
        if (kind == Kind.ListPattern) {
            self.bindList(pattern, p, first, value, inner);
            return;
        }
        if (variant == null || kind == Kind.BindPattern) { return; }
        const payload = self.payload(type, variant!);
        if (payload.length < self.ast.count(p.c) as usize) {
            // A void payload binds names without storage.
            for (const i of 0..self.ast.count(p.c)) {
                const id = self.ast.item(p.c, i);
                const item = self.ast.get(id);
                if (item.kind == Kind.BindPattern) { self.frame.bindings.push(Binding { name: item.a, place: 0, type: VOID, narrowed: false, node: id }); }
            }
            return;
        }
        for (const i of 0..payload.length.min(self.ast.count(p.c) as usize)) {
            const part = self.project(value.place, Projection.Payload, i as u32, variant!, payload[i]);
            self.bind(self.ast.item(p.c, i as u32), part, inner);
        }
    }

    // Name elements of a list. The names are references, as in loops.
    private function bindList(self: &mut Compiler, pattern: u32, p: Node, first: Value, value: Value, mode: u32): void {
        if (self.elementType(value.type) == null) {
            self.declareAll(pattern);
            return;
        }
        if (!self.namesParts(pattern, value.type)) { return; }
        const kind = self.types.kind(value.type);
        const isView = kind == TypeKind.Slice && self.types.isMutable(value.type);
        const exclusive = isView ? mode != SHARED : mode == EXCLUSIVE;
        let source = value;
        if (exclusive && !isView) {
            source = self.types.kind(first.type) == TypeKind.Reference ? first : self.borrow(value.place, true, pattern);
        }
        const list = self.sliceOf(source, exclusive, pattern) ?? return;
        const view = self.materialize(list, pattern);
        const inner = exclusive ? EXCLUSIVE : SHARED;
        for (const (item, part) of &self.listParts(p, view, pattern)) { self.bind(*item, *part, inner); }
        const (before, after, _) = self.listShape(p);
        for (const item of &self.ast.itemsOf(p.a)) {
            const rest = self.ast.get(*item);
            if (rest.kind != Kind.RestPattern || rest.a == 0) { continue; }
            const from = self.integer(USIZE, before as u64).operand;
            const to = self.fromEnd(view, after, pattern);
            const whole = self.use(self.placeValue(view), pattern);
            const others = self.compute(Op.Slice, 0, list.type, whole, from, to, pattern);
            self.bindName(rest.a, self.ast.get(rest.a).a, others.place, BY_VALUE);
        }
    }

    private function bindName(self: &mut Compiler, node: u32, name: u32, place: u32, mode: u32): void {
        const type = self.frame.body.place(place).type;
        if (self.isProbe(name)) { self.notice(Pattern, type, 0); }
        let source = self.placeValue(place);
        self.observeName(node, name, mode == BY_VALUE ? type : 0, 0);
        if (mode != BY_VALUE) {
            source = self.borrow(place, mode == EXCLUSIVE, node);
        } else if (!self.isCopyable(type)) {
            self.frame.bindings.push(Binding { name: name, place: place, type: type, narrowed: false, node: node });
            return;
        }
        const operand = self.use(source, node);
        const local = self.local(name, source.type, false, node);
        self.initialize(local, operand, node);
        self.schedule(local);
        self.frame.bindings.push(Binding { name: name, place: local, type: source.type, narrowed: false, node: node });
    }

    // Exhaustiveness

    private function checkExhaustive(self: &mut Compiler, node: u32, n: Node, type: u32): void {
        let rows = Vector<Vector<u32>>.new();
        for (const i of 0..self.ast.count(n.b)) {
            const arm = self.ast.get(self.ast.item(n.b, i));
            if (arm.b != 0) { continue; }
            rows.push(Vector.from([arm.a]));
            const p = self.ast.get(arm.a);
            const takesAll = p.kind == Kind.AnyPattern || self.introducesName(p, self.types.stripReferences(type));
            if (takesAll && i + 1 < self.ast.count(n.b)) {
                const next = self.ast.get(self.ast.item(n.b, i + 1)).a;
                self.errorAt(next, "this pattern is never reached, the one before it matches every value");
                break;
            }
        }
        const missing = self.uncovered(&rows, &Vector.from([type]));
        if (missing != null) { self.errorAt(n.a, `this match does not cover ${missing!}`); }
    }

    // Describe a value that no row matches. A row has one pattern per type,
    // and pattern 0 matches everything.
    private function uncovered(self: &mut Compiler, rows: &Vector<Vector<u32>>, types: &Vector<u32>): String | null {
        if (types.length == 0) { return rows.length == 0 ? Some(String.from("every value")) : null; }
        if (rows.length == 0) { return String.from("every value"); }
        const type = self.types.stripReferences(types[0]);
        const flat = self.expandAlternatives(rows);
        const kind = self.types.kind(type);
        if (kind == TypeKind.Enum) {
            for (const variant of 0..self.fieldCount(type)) {
                const payload = self.payload(type, variant);
                let rest = payload.clone();
                rest.append(types[1..]);
                let matching = Vector<Vector<u32>>.new();
                for (const row of &flat) {
                    const p = self.ast.get(row[0]);
                    const found = self.patternVariant(p, type);
                    let next = Vector<u32>.new();
                    if (p.kind == Kind.LiteralPattern) {
                        if (self.ast.get(p.a).kind != Kind.Null || variant != 0) { continue; }
                    } else if (found != null && found! != variant) {
                        continue;
                    } else if (p.kind == Kind.VariantPattern) {
                        next = self.ast.itemsOf(p.c);
                    }
                    next.resize(payload.length, 0);
                    next.append(row[1..]);
                    matching.push(next);
                }
                const missing = self.uncovered(&matching, &rest);
                if (missing != null) { return `'${self.text(self.variantNode(type, variant).a)}'`; }
            }
            return null;
        }
        if (kind == TypeKind.Tuple) {
            const count = self.types.get(type).count as usize;
            let rest = self.types.argumentList(type);
            rest.append(types[1..]);
            let matching = Vector<Vector<u32>>.new();
            for (const row of &flat) {
                const p = self.ast.get(row[0]);
                let next = p.kind == Kind.TuplePattern ? self.ast.itemsOf(p.a) : Vector<u32>.new();
                next.resize(count, 0);
                next.append(row[1..]);
                matching.push(next);
            }
            return self.uncovered(&matching, &rest);
        }
        if (kind == TypeKind.Struct && flat.iterate().some((row) => self.ast.get(row[0]).kind == Kind.StructPattern)) {
            const count = self.fieldCount(type);
            let rest = Vector<u32>.new();
            for (const i of 0..count) { rest.push(self.fieldType(type, i)); }
            rest.append(types[1..]);
            let matching = Vector<Vector<u32>>.new();
            for (const row of &flat) {
                const p = self.ast.get(row[0]);
                // Text can be compared with literals, which match few values.
                if (self.comparesValue(p, type)) { continue; }
                let next = Vector<u32>.new();
                next.resize(count as usize, 0);
                if (p.kind == Kind.StructPattern) {
                    for (const (field, inner) of &self.patternFields(p, type)) { next[field.index as usize] = *inner; }
                }
                next.append(row[1..]);
                matching.push(next);
            }
            return self.uncovered(&matching, &rest);
        }
        const element = flat.iterate().some((row) => self.ast.get(row[0]).kind == Kind.ListPattern) ? self.elementType(type) : null;
        if (element != null) { return self.uncoveredList(&flat, type, element!, types[1..]); }
        let rest = Vector<u32>.from(types[1..]);
        if (type == BOOL) {
            for (const answer of 0 as u32..2) {
                let matching = Vector<Vector<u32>>.new();
                for (const row of &flat) {
                    const p = self.ast.get(row[0]);
                    if (self.patternConstant(p, type) != null) { continue; }
                    if (p.kind == Kind.LiteralPattern && self.ast.get(p.a).a != answer) { continue; }
                    matching.push(Vector<u32>.from(row[1..]));
                }
                if (self.uncovered(&matching, &rest) != null) {
                    return String.from(answer == 1 ? "'true'" : "'false'");
                }
            }
            return null;
        }
        let matching = Vector<Vector<u32>>.new();
        for (const row of &flat) {
            if (!self.comparesValue(self.ast.get(row[0]), type)) { matching.push(Vector<u32>.from(row[1..])); }
        }
        if (self.uncovered(&matching, &rest) != null) { return String.from("every value, add a '_' arm"); }
        return null;
    }

    // The same for lists: every length up to the longest pattern is a case of
    // its own, and all longer lists are one more.
    private function uncoveredList(self: &mut Compiler, rows: &Vector<Vector<u32>>, type: u32, element: u32, types: []u32): String | null {
        let longest: u32 = 0;
        for (const row of rows) {
            const p = self.ast.get(row[0]);
            if (p.kind != Kind.ListPattern) { continue; }
            const (before, after, _) = self.listShape(p);
            longest = longest.max(before + after);
        }
        const ty = self.types.get(type);
        const isArray = ty.kind == TypeKind.Array;
        const lengths = isArray ? ty.data..=ty.data : 0..=longest + 1;
        for (const length of lengths) {
            // Patterns do not look at more elements of an array than they name.
            const columns = length.min(longest + 1);
            let rest = Vector<u32>.new();
            rest.resize(columns as usize, element);
            rest.append(types);
            let matching = Vector<Vector<u32>>.new();
            for (const row of rows) {
                const p = self.ast.get(row[0]);
                let next = Vector<u32>.new();
                next.resize(columns as usize, 0);
                if (p.kind == Kind.ListPattern) {
                    const (before, after, isOpen) = self.listShape(p);
                    if (isOpen ? before + after > length : before != length) { continue; }
                    const count = self.ast.count(p.a);
                    for (const i of 0..before) { next[i as usize] = self.ast.item(p.a, i); }
                    for (const i of 0..after) { next[(columns - 1 - i) as usize] = self.ast.item(p.a, count - 1 - i); }
                } else if (self.comparesValue(p, type)) {
                    continue;
                }
                next.append(row[1..]);
                matching.push(next);
            }
            if (self.uncovered(&matching, &rest) == null) { continue; }
            if (isArray) { return String.from("every value, add a '_' arm"); }
            return length > longest ? `lists with more than ${plural(longest, "element")}` : `every list with ${plural(length, "element")}`;
        }
        return null;
    }

    // Split rows that start with alternatives.
    private function expandAlternatives(self: &Compiler, rows: &Vector<Vector<u32>>): Vector<Vector<u32>> {
        let out = Vector<Vector<u32>>.new();
        for (const row of rows) {
            const p = self.ast.get(row[0]);
            if (p.kind != Kind.OrPattern) {
                out.push(row.clone());
                continue;
            }
            let inner = Vector<Vector<u32>>.new();
            for (const item of &self.ast.itemsOf(p.a)) {
                let next = row.clone();
                next[0] = *item;
                inner.push(next);
            }
            for (const next of self.expandAlternatives(&inner).intoIterator()) { out.push(next); }
        }
        return out;
    }
}
