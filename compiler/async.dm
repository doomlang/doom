// Lowering of async functions and `await`. Calling an async function creates a
// future that owns a resumable closure. Its locals live in the heap block of
// the closure, so they keep their addresses while the function waits.
import { Kind } from "./ast.dm";
import { Binding, Compiler, Frame, Instance, InstanceKind } from "./compiler.dm";
import { nothing, Value } from "./lower.dm";
import { Op, OperandKind, Projection } from "./mir.dm";
import { EMPTY, FROM_STEP, FUTURE, FUTURE_CONTEXT, POLL } from "./symbols.dm";
import { ERROR, NEVER, OWNED, TypeKind, VOID } from "./types.dm";

extend Compiler {
    // Replace the body of an async function by the creation of its future.
    function asyncBody(self: &mut Compiler, block: u32, node: u32): void {
        const future = self.frame.body.result;
        if (future == ERROR) { return; }
        const result = self.optionOf(self.types.argument(future, 0));
        const context = self.types.reference(self.apply(node, self.preludeType(FUTURE_CONTEXT), []), true);
        const (module, env) = (self.frame.module, self.frame.env.clone());
        let outer = Vector<Binding>.new();
        for (const binding of &self.frame.bindings) { outer.push(*binding); }

        self.begin(Frame.new(module, env.clone(), result));
        self.frame.isClosure = true;
        self.frame.body.resumable = true;
        self.frame.context = self.local(EMPTY, context, false, node);
        self.frame.body.parameters = 1;
        for (const binding of &outer) {
            // The first call moves the parameters into locals.
            const captured = self.frame.capture(binding.place, binding.type, binding.name);
            const local = self.local(binding.name, binding.type, false, node);
            const kind = self.isCopyable(binding.type) ? OperandKind.Copy : OperandKind.Move;
            const operand = self.frame.body.addOperand(kind, binding.type, captured as u64);
            self.initialize(local, operand, node);
            self.schedule(local);
            self.frame.bindings.push(Binding { name: binding.name, place: local, type: binding.type, narrowed: binding.narrowed, node: binding.node });
        }
        const value = self.block(block, VOID);
        const tail = self.ast.get(block).b;
        if (value.type != VOID && value.type != NEVER && value.type != ERROR && tail != 0) {
            self.wantReturn(tail, "function");
        }
        if (self.frame.live) {
            const done = self.success(self.types.argument(future, 0), node);
            if (done == null && self.types.argument(future, 0) != VOID) {
                const name = self.text(self.ast.get(node).a);
                self.errorAt(node, `'${name}' can end without returning ${self.describe(self.types.argument(future, 0))}`);
            }
            self.returnValue(done ?? nothing(VOID), node);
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
        for (const binding of &outer) { values.push(self.use(self.placeValue(binding.place), node)); }
        const list = self.frame.body.addList(&values);
        const step = self.compute(Op.MakeClosure, 1, type, instance, 0, list, node);
        const create = self.findMethod(future, FROM_STEP).expect("the prelude lacks Future.fromStep");
        const created = self.callMethod(node, create, step);
        self.leaveFunction(created, node);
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
    function awaitFuture(self: &mut Compiler, node: u32, item: u32): Value {
        const n = self.ast.get(item);
        if (n.kind != Kind.Try) { return self.awaitValue(node, item, self.raw(item, ERROR)); }
        // `await load()?` waits for the Result and then takes its value.
        const first = self.raw(n.a, ERROR);
        if (self.isFuture(first.type)) { return self.propagate(item, n.a, self.awaitValue(node, n.a, first)); }
        return self.awaitValue(node, item, self.propagate(item, n.a, first));
    }

    function isFuture(self: &Compiler, type: u32): bool {
        return self.types.kind(type) == TypeKind.Struct && self.types.get(type).data == self.preludeType(FUTURE);
    }

    private function awaitValue(self: &mut Compiler, node: u32, item: u32, raw: Value): Value {
        if (raw.type == ERROR || raw.type == NEVER) { return raw; }
        if (!self.isFuture(raw.type)) {
            self.errorAt(item, `'await' needs a Future, found ${self.describe(raw.type)}`);
            return nothing(ERROR);
        }
        if (self.frame.context == 0) {
            self.errorAt(node, "'await' is only allowed in async functions");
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
