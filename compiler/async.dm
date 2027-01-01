// Lowering of async functions and `await`. Calling an async function creates a
// future that owns a resumable closure. Its locals live in the heap block of
// the closure, so they keep their addresses while the function waits.
import { Kind, Node } from "./ast.dm";
import { Binding, Capture, Compiler, Frame, Instance, InstanceKind } from "./compiler.dm";
import { nothing, Value } from "./lower.dm";
import { Op, OperandKind, Projection } from "./mir.dm";
import { EMPTY, FROM_STEP, FUTURE, FUTURE_CONTEXT, POLL } from "./symbols.dm";
import { ANY, ERROR, NEVER, OWNED, TypeKind, VOID } from "./types.dm";

// How a future has a variable from around it.
enum Hold { Value, Loan, Share }

struct Kept {
    name: u32;
    type: u32;
    place: u32;
    hold: Hold;
    isChanged: bool;
    isNarrowed: bool;
    node: u32;
}

extend Compiler {
    // Replace the body of an async function by the creation of its future.
    function asyncBody(self: &mut Compiler, block: u32, node: u32): void {
        const future = self.frame.body.result;
        if (future == ERROR) { return; }
        let kept = Vector<Kept>.new();
        for (const binding of &self.frame.bindings) {
            kept.push({ name: binding.name, type: binding.type, place: binding.place, hold: Hold.Value, isChanged: false, isNarrowed: binding.narrowed, node: binding.node });
        }
        const created = self.resumable(node, future, block, &kept);
        self.leaveFunction(created, node);
    }

    // Lower `async { }`, or the body of an async closure, to a future.
    function asyncValue(self: &mut Compiler, node: u32, n: Node, want: u32): Value {
        const inner = want == ANY || !self.isOption(want) ? want : self.types.argument(want, 0);
        const (result, captures) = self.survey(node, n.a, self.isFuture(inner) ? self.types.argument(inner, 0) : ANY) ?? return nothing(ERROR);
        const future = self.apply(node, self.preludeType(FUTURE), [result]);
        if (self.frame.trial) { return self.placeValue(self.local(EMPTY, future, true, node)); }
        const (isBody, isOwned) = (n.b == 1, n.c == 1);
        let kept = Vector<Kept>.new();
        for (const capture of &captures) {
            const place = self.frame.body.place(capture.place);
            // The parameters of a closure belong to this call.
            const isParameter = isBody && !place.isGlobal && place.count == 0;
            if (isBody && !isParameter && capture.changed && !self.frame.isOnce) {
                self.errorAt(node, `calls of this function can overlap, so they cannot change '${self.text(capture.name)}', put it in a 'Cell' or 'Mutex'`);
                return nothing(ERROR);
            }
            let hold = isParameter || isOwned ? Hold.Value : Hold.Loan;
            if (isBody && isOwned && !isParameter && !self.frame.isOnce && !self.isCopyable(capture.type)) {
                // The function can be called again, so it keeps what it owns.
                hold = Hold.Share;
                const share = self.findMethod(capture.type, self.symbols.add("share"));
                const instance = share == null ? null : self.instance(share!.node, share!.module, share!.env);
                if (instance == null || self.instances[instance!].result != capture.type) {
                    self.errorAt(node, `every call of this function uses '${self.text(capture.name)}', put it in an 'Arc' or 'Rc' to share it`);
                    return nothing(ERROR);
                }
            }
            kept.push({ name: capture.name, type: capture.type, place: capture.place, hold, isChanged: capture.changed, isNarrowed: false, node });
        }
        return self.resumable(node, future, n.a, &kept);
    }

    // Lower the body of an async value once as an ordinary function, to learn
    // its result and the variables that it uses.
    private function survey(self: &mut Compiler, node: u32, body: u32, known: u32): (u32, Vector<Capture>) | null {
        const (errors, facts, before) = (self.sources.errors, self.facts.length, self.instances.length);
        const diagnostics = self.sources.diagnostics.length;
        const trial = self.frame.trial;
        self.begin(Frame.new(self.frame.module, self.frame.env.clone(), known));
        self.frame.isClosure = true;
        // What the future can give away shows when it is lowered for good.
        self.frame.isOnce = true;
        self.frame.trial = trial;
        self.frame.inferResult = known == ANY;
        self.frame.context = self.local(EMPTY, self.contextType(node), false, node);
        if (self.ast.get(body).kind == Kind.Block) { self.functionBodyOf(body, node); } else { self.returnExpression(body, known); }
        const frame = self.finish();
        if (frame.laterResult != ANY) {
            self.sources.diagnostics.truncate(diagnostics);
            self.sources.errors = errors;
            return self.survey(node, body, frame.laterResult);
        }
        const isWrong = self.sources.errors != errors;
        if (isWrong && !trial) { return null; }
        self.facts.truncate(facts);
        if (!trial) { self.dropClosures(before, self.instances.length); }
        const result = isWrong && known == ANY ? self.laterType(node, 1)! : frame.body.result == ANY ? VOID : frame.body.result;
        return (result, frame.captures);
    }

    private function contextType(self: &mut Compiler, node: u32): u32 {
        return self.types.reference(self.apply(node, self.preludeType(FUTURE_CONTEXT), []), true);
    }

    // Create a future from a function that runs the body and can stop in
    // between. It owns or borrows the given variables.
    private function resumable(self: &mut Compiler, node: u32, future: u32, body: u32, kept: &Vector<Kept>): Value {
        const wanted = self.types.argument(future, 0);
        const result = self.optionOf(wanted);
        const context = self.contextType(node);
        const (module, env) = (self.frame.module, self.frame.env.clone());
        self.begin(Frame.new(module, env.clone(), result));
        self.frame.isClosure = true;
        self.frame.body.resumable = true;
        self.frame.context = self.local(EMPTY, context, false, node);
        self.frame.body.parameters = 1;
        for (const item of kept) {
            // The first call moves everything into locals.
            const isLoan = item.hold == Loan;
            const type = isLoan ? self.types.reference(item.type, item.isChanged) : item.type;
            const captured = self.frame.capture(item.place, type, item.name);
            const local = self.local(item.name, type, item.isChanged, node);
            const kind = self.isCopyable(type) ? OperandKind.Copy : OperandKind.Move;
            const operand = self.frame.body.addOperand(kind, type, captured as u64);
            self.initialize(local, operand, node);
            self.schedule(local);
            const place = isLoan ? self.project(local, Projection.Dereference, 0, 0, item.type) : local;
            self.frame.bindings.push(Binding { name: item.name, place: place, type: item.type, narrowed: item.isNarrowed, node: item.node });
        }
        if (self.ast.get(body).kind == Kind.Block) {
            self.endsWith(body, wanted);
            const value = self.block(body, VOID);
            const tail = self.ast.get(body).b;
            if (value.type != VOID && value.type != NEVER && value.type != ERROR && tail != 0) {
                self.wantReturn(tail, "function");
            }
            if (self.frame.live) {
                const done = self.success(wanted, node);
                if (done == null && wanted != VOID) {
                    const n = self.ast.get(node);
                    const name = n.kind == Kind.Async ? `this function` : `'${self.text(n.a)}'`;
                    self.errorAt(node, `${name} can end without returning ${self.describe(wanted)}`);
                }
                self.returnValue(done ?? nothing(VOID), node);
            }
        } else {
            const value = wanted == VOID ? self.raw(body, ANY) : self.expr(body, wanted);
            self.returnValue(wanted == VOID && value.type != ERROR && value.type != NEVER ? nothing(VOID) : value, node);
        }
        const frame = self.finish();

        self.instances.push(Instance {
            kind: InstanceKind.Closure,
            node: node,
            module: module,
            env: env,
            name: String.from("async"),
            parameters: Vector.from([context]),
            result: result,
            exported: false,
            body: frame.body,
        });
        const instance = self.instances.length as u32 - 1;
        const type = self.types.add(TypeKind.Function, OWNED, [context, result]);
        let values = Vector<u32>.new();
        for (const item of kept) {
            const value = self.placeValue(item.place);
            const held = match (item.hold) {
                Value => value,
                Loan => self.borrow(item.place, item.isChanged, node),
                Share => self.callMethod(node, self.findMethod(item.type, self.symbols.add("share"))!, value),
            };
            values.push(self.use(held, node));
        }
        const list = self.frame.body.addList(&values);
        const step = self.compute(Op.MakeClosure, 1, type, instance, 0, list, node);
        const create = self.findMethod(future, FROM_STEP).expect("the prelude lacks Future.fromStep");
        return self.callMethod(node, create, step);
    }

    // The type that `return` expects in the current function.
    function returnType(self: &Compiler): u32 {
        const result = self.frame.body.result;
        return self.frame.body.resumable ? self.types.argument(result, 0) : result;
    }

    // Leave the function with a result. Async functions wrap it, because null
    // means that they wait.
    function returnValue(self: &mut Compiler, value: Value, node: u32): void {
        if (!self.frame.body.resumable || value.type == NEVER || value.type == ERROR) {
            self.leaveFunction(value, node);
            return;
        }
        let items = Vector<u32>.new();
        if (value.type != VOID) { items.push(self.use(value, node)); }
        const list = self.frame.body.addList(&items);
        self.leaveFunction(self.compute(Op.Aggregate, 2, self.frame.body.result, list, 0, 0, node), node);
    }

    // Poll a future until it finishes, and leave the function in between.
    function awaitFuture(self: &mut Compiler, node: u32, item: u32, want: u32): Value {
        const n = self.ast.get(item);
        if (n.kind != Kind.Try) {
            const before = self.inside;
            if (before.node != item) {
                self.takeInside(item, want, 0);
                self.inside.isWhole = true;
            }
            const future = self.raw(item, ERROR);
            self.inside = before;
            return self.awaitValue(node, item, future);
        }
        // `await load()?` waits for the Result and then takes its value.
        const before = self.takeInside(n.a, want, 0);
        const first = self.raw(n.a, ERROR);
        self.inside = before;
        if (self.isFuture(first.type)) { return self.propagate(item, n.a, self.awaitValue(node, n.a, first)); }
        return self.awaitValue(node, item, self.propagate(item, n.a, first));
    }

    function isFuture(self: &Compiler, type: u32): bool {
        return self.types.kind(type) == TypeKind.Struct && self.types.get(type).data == self.preludeType(FUTURE);
    }

    function awaitValue(self: &mut Compiler, node: u32, item: u32, raw: Value): Value {
        if (raw.type == ERROR || raw.type == NEVER) { return raw; }
        if (!self.isFuture(raw.type)) {
            self.errorAt(item, `'await' needs a Future, found ${self.describe(raw.type)}`);
            return nothing(ERROR);
        }
        if (self.frame.context == 0) {
            self.errorAt(node, self.frame.isClosure ? "'await' is only allowed in async functions, write 'async' before the parameters of this closure" : "'await' is only allowed in async functions, write 'async function'");
            return nothing(ERROR);
        }
        if (self.frame.deferDepth > 0) {
            self.errorAt(node, "'await' is not allowed in a deferred statement");
            return nothing(ERROR);
        }
        // The future ends as soon as its result is there, and with it
        // everything that it borrows.
        const type = self.types.argument(raw.type, 0);
        const value = type == VOID ? 0 : self.temporary(type, node);
        const mark = self.frame.cleanups.length;
        const future = self.temporary(raw.type, node);
        self.initialize(future, self.use(raw, item), node);
        const (top, wait, done) = (self.label(), self.label(), self.label());
        self.jump(top, node);
        self.place(top, node);
        const poll = self.findMethod(raw.type, POLL).expect("the prelude lacks Future.poll");
        const context = self.frame.body.place(self.frame.context).type;
        const behind = self.project(self.frame.context, Projection.Dereference, 0, 0, self.types.argument(context, 0));
        const result = self.callWith(node, poll, self.placeValue(future), [self.borrow(behind, true, node)]);
        if (result.type == ERROR) { return result; }
        self.branch(self.isPresent(result.place, node), wait, node);
        self.jump(done, node);
        self.place(wait, node);
        self.emit(Op.Suspend, 0, 0, 0, 0, 0, node);
        self.jump(top, node);
        self.place(done, node);
        if (type != VOID) {
            const payload = self.project(result.place, Projection.Payload, 0, 1, type);
            self.initialize(value, self.use(self.placeValue(payload), node), node);
        }
        self.closeScope(mark, node);
        return type == VOID ? nothing(VOID) : self.placeValue(value);
    }
}
