// Lowering of `match` expressions and patterns.
import { Kind, MUTABLE, Node, PRIVATE } from "./ast.dm";
import { Binding, Compiler, EntityKind } from "./compiler.dm";
import { Tok } from "./lexer.dm";
import { Value, nothing } from "./lower.dm";
import { Op, Projection } from "./mir.dm";
import { EMPTY } from "./symbols.dm";
import { ANY, BOOL, ERROR, I64, NEVER, STR, TypeKind, VOID } from "./types.dm";
import { FieldInfo } from "./typing.dm";
import { truncate } from "std/core/intrinsics";

// How a scrutinee place is reached.
const BY_VALUE: u32 = 0;
const SHARED: u32 = 1;
const EXCLUSIVE: u32 = 2;

extend Compiler {
    function matching(self: &mut Compiler, node: u32, n: Node, want: u32, discard: bool): Value {
        const raw = self.raw(n.a, ANY);
        if (raw.type == ERROR || raw.type == NEVER) { return raw; }
        if (!self.requireValue(n.a, raw.type)) { return nothing(ERROR); }
        let mode = BY_VALUE;
        let type = raw.type;
        let place: u32 = 0;
        if (self.types.kind(type) == TypeKind.Reference) {
            mode = self.modeOf(raw);
            const inner = self.follow(raw, n.a);
            type = inner.type;
            place = inner.place;
        } else {
            place = self.materialize(raw, n.a);
            if (!self.isCopyable(type) && self.movesPayload(n, type)) {
                // The match consumes the value, and names alias its parts.
                const operand = self.use(self.placeValue(place), n.a);
                const owned = self.local(EMPTY, type, false, n.a);
                self.initialize(owned, operand, n.a);
                self.schedule(owned);
                place = owned;
            }
        }
        const dest = self.joined(want, node);
        const end = self.label();
        let result = want;
        if (discard) { result = VOID; }
        for (const i of 0..self.ast.count(n.b)) {
            const arm = self.ast.get(self.ast.item(n.b, i));
            const next = self.label();
            const names = self.frame.bindings.length;
            const mark = self.frame.cleanups.length;
            self.test(arm.a, place, next);
            self.bind(arm.a, place, mode);
            for (const n of names + 1..self.frame.bindings.length) {
                const name = self.frame.bindings[n].name;
                if (self.frame.bindings[names..n].iterate().every((other) => other.name != name)) { continue; }
                self.errorAt(arm.a, `'${self.text(name)}' is declared more than once`);
            }
            if (arm.b != 0) {
                const condition = self.condition(arm.b);
                self.branch(condition, next, arm.b);
            }
            if (discard) {
                self.discard(arm.c);
            } else {
                result = self.branchValue(arm.c, dest, result);
            }
            self.closeScope(mark, arm.c);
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

    private function patternMoves(self: &mut Compiler, pattern: u32, type: u32): bool {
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
            if (info == null) {
                self.unknownField(id, type, name);
                isFine = false;
                continue;
            }
            self.observe(id, name, info!.type, self.ast.item(self.ast.get(declaration).c, info!.index));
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
                    self.errorAt(pattern, `${self.describe(type)} has no variant '${self.text(p.b)}'`);
                    return;
                }
                const declaration = self.types.get(type).data;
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
                    if (self.bindsNames(item, type)) {
                        self.errorAt(item, "alternatives of a pattern cannot bind names");
                    }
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

    // The form of a value that patterns compare with `==`.
    private function comparable(self: &mut Compiler, node: u32, value: Value, what: str): Value {
        const type = value.type;
        if (self.types.isInteger(type) || self.types.isFloat(type) || type == BOOL || type == STR) { return value; }
        const text = self.textOf(value, node);
        if (text != null) { return text!; }
        self.errorAt(node, `${self.describe(type)} cannot be matched with ${what}`);
        return nothing(ERROR);
    }

    private function require(self: &mut Compiler, node: u32, value: Value, operator: Tok, expected: u32, otherwise: u32): void {
        const operand = self.use(value, node);
        const test = self.compute(Op.Binary, operator as u32, BOOL, operand, expected, 0, node);
        self.branch(self.use(test, node), otherwise, node);
    }

    private function bindsNames(self: &mut Compiler, pattern: u32, type: u32): bool {
        const p = self.ast.get(pattern);
        const inner = self.types.stripReferences(type);
        match (p.kind) {
            BindPattern => { return self.introducesName(p, inner); },
            VariantPattern => {
                const variant = self.findVariant(inner, p.b);
                if (variant == null) { return false; }
                const payload = self.payload(inner, variant!);
                for (const i of 0..payload.length.min(self.ast.count(p.c) as usize)) {
                    if (self.bindsNames(self.ast.item(p.c, i as u32), payload[i])) { return true; }
                }
            },
            TuplePattern => {
                if (self.types.kind(inner) != TypeKind.Tuple) { return false; }
                for (const i of 0..self.ast.count(p.a).min(self.types.get(inner).count)) {
                    if (self.bindsNames(self.ast.item(p.a, i), self.types.argument(inner, i))) { return true; }
                }
            },
            StructPattern => {
                for (const (field, part) of &self.patternFields(p, inner)) {
                    if (self.bindsNames(*part, field.type)) { return true; }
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
        if (kind != Kind.BindPattern && kind != Kind.VariantPattern && kind != Kind.TuplePattern && kind != Kind.StructPattern) { return; }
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
        if (variant == null || kind == Kind.BindPattern) { return; }
        const payload = self.payload(type, variant!);
        if (payload.length < self.ast.count(p.c) as usize) {
            // A void payload binds names without storage.
            for (const i of 0..self.ast.count(p.c)) {
                const item = self.ast.get(self.ast.item(p.c, i));
                if (item.kind == Kind.BindPattern) { self.frame.bindings.push(Binding { name: item.a, place: 0, type: VOID, narrowed: false }); }
            }
            return;
        }
        for (const i of 0..payload.length.min(self.ast.count(p.c) as usize)) {
            const part = self.project(value.place, Projection.Payload, i as u32, variant!, payload[i]);
            self.bind(self.ast.item(p.c, i as u32), part, inner);
        }
    }

    private function bindName(self: &mut Compiler, node: u32, name: u32, place: u32, mode: u32): void {
        const type = self.frame.body.place(place).type;
        let source = self.placeValue(place);
        if (mode != BY_VALUE) {
            source = self.borrow(place, mode == EXCLUSIVE, node);
        } else if (!self.isCopyable(type)) {
            self.frame.bindings.push(Binding { name: name, place: place, type: type, narrowed: false });
            return;
        }
        const operand = self.use(source, node);
        const local = self.local(name, source.type, false, node);
        self.initialize(local, operand, node);
        self.schedule(local);
        self.frame.bindings.push(Binding { name: name, place: local, type: source.type, narrowed: false });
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
