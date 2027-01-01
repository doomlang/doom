// Types that a later use decides, as in `let list = Vector.new();`.
//
// Such a variable starts with open types. The statements after it are lowered
// on trial until their uses settle the types. Then everything since the
// variable is undone and lowered again with the types that were found.
import { Kind, Node } from "./ast.dm";
import { Compiler, Env, Fact, InstanceKind, Method } from "./compiler.dm";
import { Body, Instruction, Op } from "./mir.dm";
import { Diagnostic } from "./source.dm";
import { replace } from "std/memory";
import { EMPTY, FUTURE, RESULT } from "./symbols.dm";
import { Snapshot, Value } from "./lower.dm";
import { ANY, ERROR, F64, NEVER, NULL, TypeKind, VOID } from "./types.dm";

// A type that the expression at `node` leaves open.
export struct Opening {
    key: u64;
    // The type found so far, or `ANY`.
    found: u32;
    // Only numbers without a suffix were found, which adopt other types.
    isWeak: bool;
}

// The type of the value inside of the result of the call at `node`, as in
// `const shop: Shop = parseJson(text)?`. Without a type, the expression `other`
// stands for the value when there is none, as in `text.parseInteger() ?? 0`.
export struct Inside {
    node: u32;
    type: u32;
    other: u32;
    // `await` takes the whole result of an async function.
    isWhole: bool;
}

// Expressions with several open types number them.
function keyOf(node: u32, index: u32): u64 { return node as u64 << 32 | index as u64; }

extend Compiler {
    // The type that `node` leaves open, or null when the code after it cannot
    // decide.
    function laterType(self: &mut Compiler, node: u32, index: u32): u32 | null {
        const key = keyOf(node, index);
        const known = self.frame.learned.get(&key);
        if (known != null) { return *known!; }
        if (!self.frame.waiting && !self.frame.trial) { return null; }
        self.frame.trial = true;
        const before = self.openingIds.get(&key);
        if (before != null) { return *before!; }
        const type = self.types.add(TypeKind.Open, self.openings.length as u32, []);
        self.openings.push(Opening { key: key, found: ANY, isWeak: true });
        self.openingIds.set(key, type);
        self.isSettled = false;
        return type;
    }

    // Say what an operator takes out of the result of `node`. Returns what was
    // known before, which belongs back afterwards.
    function takeInside(self: &mut Compiler, node: u32, type: u32, other: u32): Inside {
        let call = node;
        while (self.ast.get(call).kind == Kind.Await) { call = self.ast.get(call).a; }
        const isKnown = type != VOID && type != ERROR && type != NEVER && type != NULL && !self.types.isOpen(type);
        return replace(&mut self.inside, Inside { node: call, type: isKnown ? type : ANY, other, isWhole: false });
    }

    // Infer type arguments of the call at `node` from the value that is taken
    // out of its result. `T | null` and `Result<T, E>` hold one.
    function inferInside(self: &mut Compiler, node: u32, method: &Method, result: u32, params: u32, env: &mut Env): void {
        const inside = self.inside;
        if (inside.node != node) { return; }
        let held = result;
        let n = self.ast.get(held);
        const saved = self.enter(method.module, env.clone());
        // An async function returns `Future<T>`.
        if (self.namedEntity(n) == Some(self.preludeType(FUTURE)) && self.ast.count(n.c) > 0) {
            held = self.ast.item(n.c, 0);
            n = self.ast.get(held);
        }
        const isResult = self.namedEntity(n) == Some(self.preludeType(RESULT)) && self.ast.count(n.c) > 0;
        self.leave(saved);
        if (inside.isWhole) {
            if (inside.type != ANY) { self.inferResult(method, held, params, inside.type, env, true); }
            return;
        }
        if (n.kind != Kind.TypeOption && !isResult) { return; }
        const type = inside.type == ANY && inside.other != 0 ? self.typeOf(inside.other, ANY) : inside.type;
        if (type == ANY || type == ERROR || type == VOID || type == NEVER || type == NULL || self.types.isOpen(type)) { return; }
        self.inferResult(method, isResult ? self.ast.item(n.c, 0) : n.a, params, type, env, true);
    }

    // The value inside of the receiver of `expect` and of methods that change
    // only the error, or `ANY`.
    function insideReceiver(self: &mut Compiler, node: u32, name: u32, want: u32): Inside {
        const isNext = self.inside.node == node;
        return match (self.text(name)) {
            "expect" => Inside { node, type: want, other: 0, isWhole: false },
            "ok" | "okOr" | "mapErr" => {
                if (isNext) { return self.inside; }
                const holds = self.isOption(want) || self.isDeclared(want, RESULT);
                Inside { node, type: holds ? self.types.argument(want, 0) : ANY, other: 0, isWhole: false }
            },
            _ => Inside { node: 0, type: ANY, other: 0, isWhole: false },
        };
    }

    // The type of a variable that starts with the number at `node`. It is
    // `ANY` as long as the usual type of the number fits, see `lowerNumbers`.
    function startType(self: &mut Compiler, node: u32): u32 {
        if (!self.isLiteral(node) || self.ast.get(node).kind == Kind.Null) { return ANY; }
        self.hasNumbers = true;
        if (!self.opensNumbers) { return ANY; }
        const waiting = replace(&mut self.frame.waiting, !self.frame.decided);
        const later = self.laterType(node, 0);
        self.frame.waiting = waiting;
        return later ?? ANY;
    }

    // Lower a part of a value of which nothing is known. The uses of a variable
    // decide the numbers in there, as in `let (sum, count) = (0, 0);`.
    function startValue(self: &mut Compiler, node: u32): Value {
        const type = self.frame.waiting || self.frame.decided ? self.startType(node) : ANY;
        return self.types.kind(type) == TypeKind.Open ? self.placeValue(self.local(EMPTY, type, true, node)) : self.expr(node, type);
    }

    // Whether a loop counts with plain numbers.
    function countsNumbers(self: &Compiler, n: Node): bool {
        if (n.kind == Kind.Labeled) { return self.countsNumbers(self.ast.get(n.b)); }
        if (n.kind == Kind.For && n.a != 0) {
            const start = self.ast.get(n.a);
            return start.kind == Kind.Let && start.b == 0 && start.c != 0 && self.isLiteral(start.c);
        }
        if (n.kind != Kind.ForOf) { return false; }
        const range = self.ast.get(n.b);
        return range.kind == Kind.Range && range.a != 0 && range.b != 0 && self.isLiteral(range.a) && self.isLiteral(range.b);
    }

    // Numbers without a suffix are `i32` or `f64`. When a function with such
    // variables has mistakes, their uses decide the types instead, and that
    // counts if it leaves fewer mistakes. So correct functions cost nothing.
    function lowerNumbers(self: &mut Compiler, index: u32): void {
        const (hasNumbers, opensNumbers) = (self.hasNumbers, self.opensNumbers);
        const (errors, first) = (self.sources.errors, self.sources.diagnostics.length);
        const (facts, before) = (self.facts.length, self.instances.length);
        const hasDoubts = replace(&mut self.hasDoubts, false);
        self.hasNumbers = false;
        self.opensNumbers = false;
        self.lowerBody(index);
        const mistakes = self.sources.errors - errors;
        if ((mistakes != 0 || self.hasDoubts) && self.hasNumbers) {
            const after = self.instances.length;
            let kept = Vector<Diagnostic>.new();
            while (self.sources.diagnostics.length > first) { kept.push(self.sources.diagnostics.pop()!); }
            const keptFacts = Vector<Fact>.from(self.facts[facts..]);
            self.facts.truncate(facts);
            self.sources.errors = errors;
            self.opensNumbers = true;
            self.lowerBody(index);
            const left = self.sources.errors - errors;
            if (left < mistakes || self.hasDoubts && left == mistakes) {
                self.dropClosures(before, after);
            } else if (self.hasDoubts) {
                // The first attempt is not complete, so it cannot be kept.
                self.dropClosures(before, self.instances.length);
                self.sources.diagnostics.truncate(first);
                self.sources.errors = errors;
                self.facts.truncate(facts);
                self.opensNumbers = false;
                self.keepsNumbers = true;
                self.lowerBody(index);
                self.keepsNumbers = false;
            } else {
                self.sources.diagnostics.truncate(first);
                while (kept.pop() is Some(item)) { self.sources.diagnostics.push(item); }
                self.sources.errors = errors + mistakes;
                self.facts.truncate(facts);
                self.facts.append(&keptFacts);
            }
        }
        self.hasNumbers = hasNumbers;
        self.opensNumbers = opensNumbers;
        self.hasDoubts = hasDoubts;
    }

    // Nothing calls the closures of the first attempt any more.
    function dropClosures(self: &mut Compiler, start: usize, end: usize): void {
        for (const i of start..end) {
            if (self.instances[i].kind != InstanceKind.Closure) { continue; }
            let body = Body.new(VOID);
            body.code.push(Instruction { op: Op.Unreachable, kind: 0, dest: 0, a: 0, b: 0, c: 0, node: self.instances[i].node });
            self.instances[i].body = body;
            self.instances[i].parameters.clear();
            self.instances[i].result = VOID;
        }
    }

    // Lower a variable, and look ahead when its type stays open. `next` is the
    // position of the following statement in the block `n`.
    function lateDeclaration(self: &mut Compiler, node: u32, n: Node, next: u32, want: u32): void {
        const state = self.snapshot();
        const names = self.frame.bindings.length;
        self.statement(node);
        if (!self.frame.trial) { return; }
        self.lookAhead(n, next, want, state, names);
        self.frame.decided = true;
        self.declaring = self.ast.get(self.ast.get(node).a).start;
        self.statement(node);
        self.declaring = 0;
        self.frame.decided = false;
    }

    private function lookAhead(self: &mut Compiler, n: Node, next: u32, want: u32, state: Snapshot, names: usize): void {
        const matches = self.frame.matches.length;
        const label = self.frame.label;
        const (result, infers, later) = (self.frame.body.result, self.frame.inferResult, self.frame.laterResult);
        for (const i of next..self.ast.count(n.a)) { self.statement(self.ast.item(n.a, i)); }
        if (n.b != 0 && !self.isSettled) {
            if (want == VOID) { self.discard(n.b); } else { self.expr(n.b, want); }
        }
        for (const i of 0..self.openings.length) {
            const type = self.closed(self.types.add(TypeKind.Open, i as u32, []));
            if (type != ANY) { self.frame.learned.set(self.openings[i].key, type); }
        }
        self.openings.clear();
        self.openingIds.clear();
        self.certain = 0;
        self.isSettled = false;
        self.rollback(state);
        self.frame.bindings.truncate(names);
        self.frame.matches.truncate(matches);
        self.frame.label = label;
        if (self.frame.body.result != result) { self.setResult(result); }
        self.frame.inferResult = infers;
        self.frame.laterResult = later;
        self.frame.trial = false;
    }

    // Convert a value on trial. What one side knows settles the other.
    function coerceOpen(self: &mut Compiler, node: u32, value: Value, want: u32): Value {
        self.learn(value.type, want, self.adopts(node));
        return self.placeValue(self.local(EMPTY, want, true, node));
    }

    // Both sides of an operator have one type.
    function pairOpen(self: &mut Compiler, left: u32, right: u32, first: Value, second: Value): (Value, Value) {
        self.learn(first.type, second.type, self.adopts(left) || self.adopts(right));
        const type = self.types.kind(first.type) == TypeKind.Open ? second.type : first.type;
        const place = self.local(EMPTY, type, true, left);
        return (self.placeValue(place), self.placeValue(place));
    }

    // A number for `Q` gets the type of `K` if the parameter is `Q = K`, as
    // the key of a map or the other side of `assertEqual`. Returns false when
    // the two differ and a second look at the numbers of the function, which
    // `lowerNumbers` takes, can change that.
    function pairDefaults(self: &mut Compiler, params: u32, env: &Env): bool {
        for (const i of 0..self.ast.count(params)) {
            const param = self.ast.get(self.ast.item(params, i));
            if (param.d == 0 || self.ast.get(param.d).kind != Kind.TypeName) { continue; }
            const given = env.get(param.a) ?? continue;
            const other = env.get(self.ast.get(param.d).b) ?? continue;
            if (given == other || !self.isNumeric(given) || !self.isNumeric(other)) { continue; }
            if (self.frame.trial) { self.learn(given, other, false); }
            if (!self.hasNumbers || self.opensNumbers || self.keepsNumbers) { continue; }
            self.hasDoubts = true;
            return false;
        }
        return true;
    }

    // Whether a type is a number, or still open as that of a number without a
    // suffix.
    private function isNumeric(self: &Compiler, type: u32): bool {
        const known = self.knownType(type);
        const ty = self.types.get(known);
        const found = ty.kind == TypeKind.Open ? self.openings[ty.data as usize].found : known;
        return found == ANY || self.types.isInteger(found) || self.types.isFloat(found);
    }

    // Fill in what is known about the type of a value on trial, so that its
    // fields and methods are found.
    function refined(self: &mut Compiler, value: Value, node: u32): Value {
        const type = self.known(value.type);
        return type == value.type ? value : self.placeValue(self.local(EMPTY, type, true, node));
    }

    private function known(self: &mut Compiler, type: u32): u32 {
        const top = self.knownType(type);
        if (!self.types.isOpen(top)) { return top; }
        const ty = self.types.get(top);
        if (ty.kind == TypeKind.Open) { return top; }
        let items = Vector<u32>.new();
        for (const i of 0..ty.count) { items.push(self.known(self.types.argument(top, i))); }
        return self.types.add(ty.kind, ty.data, &items);
    }

    // Numbers without a suffix, and indexes, accept several types.
    private function adopts(self: &Compiler, node: u32): bool {
        return self.isLiteral(node) || self.ast.get(node).kind == Kind.Position;
    }

    private function learn(self: &mut Compiler, from: u32, to: u32, isWeak: bool): void {
        const (left, right) = (self.knownType(from), self.knownType(to));
        if (left == right || isNothing(left) || isNothing(right)) { return; }
        const (a, b) = (self.types.get(left), self.types.get(right));
        if (b.kind == TypeKind.Open) {
            self.settle(b.data as usize, left, isWeak);
        } else if (a.kind == TypeKind.Open) {
            // `T | null` also takes a plain value.
            self.settle(a.data as usize, right, isWeak || self.isOption(right));
        } else if (a.kind == b.kind && a.count == b.count && (a.data == b.data || a.kind == TypeKind.Reference || a.kind == TypeKind.Slice)) {
            for (const i of 0..a.count) { self.learn(self.types.argument(left, i), self.types.argument(right, i), isWeak); }
        } else if (self.isOption(right)) {
            self.learn(left, self.types.argument(right, 0), isWeak);
        } else if (a.kind == TypeKind.Reference) {
            self.learn(self.types.argument(left, 0), right, isWeak);
        } else if (b.kind == TypeKind.Reference) {
            self.learn(left, self.types.argument(right, 0), isWeak);
        } else if (b.kind == TypeKind.Slice && a.count > 0) {
            // Vectors and arrays can be viewed as slices.
            self.learn(self.types.argument(left, 0), self.types.argument(right, 0), isWeak);
        }
    }

    private function settle(self: &mut Compiler, at: usize, type: u32, isWeak: bool): void {
        const known = self.openings[at];
        if (known.found != ANY && isWeak && !(type == F64 && known.isWeak)) { return; }
        // A number such as `1.5` never becomes an integer.
        if (known.isWeak && known.found == F64 && self.types.isInteger(type)) { return; }
        if (self.contains(type, at)) { return; }
        self.openings[at].found = type;
        self.openings[at].isWeak = isWeak;
        self.checkSettled();
    }

    private function checkSettled(self: &mut Compiler): void {
        while (self.certain < self.openings.length) {
            const opening = self.openings[self.certain];
            if (opening.isWeak || !self.isCertain(opening.found)) { return; }
            self.certain += 1;
        }
        self.isSettled = true;
    }

    // Whether nothing can change a type any more.
    private function isCertain(self: &Compiler, type: u32): bool {
        if (!self.types.isOpen(type)) { return type != ANY; }
        const top = self.knownType(type);
        const ty = self.types.get(top);
        return ty.kind != TypeKind.Open && (0..ty.count).every((i) => self.isCertain(self.types.argument(top, i)));
    }

    // What is known for sure about an open type.
    private function knownType(self: &Compiler, type: u32): u32 {
        let known = type;
        while (self.types.kind(known) == TypeKind.Open) {
            const opening = self.openings[self.types.get(known).data as usize];
            if (opening.isWeak) { break; }
            known = opening.found;
        }
        return known;
    }

    private function contains(self: &Compiler, type: u32, at: usize): bool {
        if (!self.types.isOpen(type)) { return false; }
        const ty = self.types.get(type);
        if (ty.kind == TypeKind.Open) {
            const found = self.openings[ty.data].found;
            return ty.data as usize == at || found != ANY && self.contains(found, at);
        }
        for (const i of 0..ty.count) { if (self.contains(self.types.argument(type, i), at)) { return true; } }
        return false;
    }

    // A type with everything filled in that was found, or `ANY` when a part
    // is still open.
    private function closed(self: &mut Compiler, type: u32): u32 {
        if (type == ANY || !self.types.isOpen(type)) { return type; }
        const ty = self.types.get(type);
        if (ty.kind == TypeKind.Open) { return self.closed(self.openings[ty.data].found); }
        let items = Vector<u32>.new();
        for (const i of 0..ty.count) {
            const item = self.closed(self.types.argument(type, i));
            if (item == ANY) { return ANY; }
            items.push(item);
        }
        return self.types.add(ty.kind, ty.data, &items);
    }
}

function isNothing(type: u32): bool { return type == ERROR || type == NULL || type == NEVER || type == VOID; }
