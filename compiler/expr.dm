// Lowering of expressions.
import { ALIGN_LEFT, ALIGN_RIGHT, COMPTIME, EXTERN_C, FILL_ZERO, Kind, MUTABLE, NOTATION, Node, PRIVATE, UNION } from "./ast.dm";
import { Binding, Compiler, Constant, EntityKind, Env, Finding, Frame, Method, plural } from "./compiler.dm";
import { Tok } from "./lexer.dm";
import { Value, nothing } from "./lower.dm";
import { Op, OperandKind, Place, Projection } from "./mir.dm";
import { ADD, AS_MUT_SLICE, AS_STR, AT, AT_MUT, COMPARE, DISPLAY, EMPTY, EQUALS, ERR, FAIL, FORMAT, HASH, LENGTH, NEGATE, NEW, NONE, OK, OPERATOR_METHODS, OPTION, POINTER, RANGE, RESULT, SCALE, SOME, STRING } from "./symbols.dm";
import { ANY, BOOL, ERROR, F64, I32, I64, NEVER, NULL, STR, TypeKind, U32, U8, USIZE, VOID } from "./types.dm";
import { wrappingSub } from "std/core/intrinsics";
import { replace } from "std/memory";

// The number of the type that the elements of a literal leave open.
const PART = 100 as u32;

extend Compiler {
    // Lower an expression and convert it to a type.
    function expr(self: &mut Compiler, given: u32, want: u32): Value {
        const isFunction = self.types.kind(want) == TypeKind.Function;
        const node = isFunction ? self.asFunction(given, self.types.argumentList(want).length as u32 - 1) : given;
        const value = self.raw(node, want);
        return self.coerce(node, value, want);
    }

    // The type inside an optional type, which literals adopt.
    private function hint(self: &Compiler, want: u32): u32 {
        return want != ANY && self.isOption(want) ? self.types.argument(want, 0) : want;
    }

    private function hintOf(self: &Compiler, want: u32, kind: TypeKind): u32 {
        const inner = self.hint(want);
        return self.types.kind(inner) == kind ? inner : ANY;
    }

    // Lower an expression without converting its result. The wanted type
    // only guides inference.
    function raw(self: &mut Compiler, node: u32, want: u32): Value {
        const lasting = self.frame.lasting;
        if (!lasting && !self.frame.building) {
            const value = self.lowerRaw(node, want);
            if (value.type == ERROR) { self.explainError(node); }
            if (self.frame.trial && self.types.isOpen(value.type)) { return self.refined(value, node); }
            self.observe(node, 0, value.type, 0);
            return value;
        }
        // Only the parts of a stored value store what they borrow.
        const building = self.frame.building;
        const kind = self.ast.get(node).kind;
        self.frame.lasting = lasting && isPartOfValue(kind);
        self.frame.building = lasting && kind == Kind.Call;
        const value = self.lowerRaw(node, want);
        if (value.type == ERROR) { self.explainError(node); }
        self.frame.lasting = lasting;
        self.frame.building = building;
        self.observe(node, 0, value.type, 0);
        return value;
    }

    private function lowerRaw(self: &mut Compiler, node: u32, want: u32): Value {
        const n = self.ast.get(node);
        match (n.kind) {
            Int => { return self.integerLiteral(node, n.a as u64 | (n.b as u64 << 32), false, want); },
            Float => {
                const inner = self.hint(want);
                return self.constant(OperandKind.Float, self.types.isFloat(inner) ? inner : F64, n.a as u64);
            },
            Str => { return self.constant(OperandKind.Text, STR, n.a as u64); },
            CStr => {
                const type = self.types.pointer(U8, false);
                return self.constant(OperandKind.CText, type, n.a as u64);
            },
            Bool => { return self.integer(BOOL, n.a as u64); },
            Null => { return self.constant(OperandKind.Zero, NULL, 0); },
            Name => { return self.name(node, n, want); },
            Unary => { return self.unary(node, n, want); },
            Borrow => { return self.borrowing(node, n, want); },
            Deref | Member | Index | Unwrap => { return self.placeOf(node, false, want); },
            Binary => {
                if (isComparison(n.c) && self.ast.get(n.a).kind == Kind.Deref && self.isVoidName(self.ast.get(n.a).a)) {
                    // Nothing equals nothing, in code such as `*left == *right` with `T = void`.
                    const isEqual = n.c == Tok.EqualEqual as u32 || n.c == Tok.LessEqual as u32 || n.c == Tok.GreaterEqual as u32;
                    return self.integer(BOOL, isEqual ? 1 : 0);
                }
                return self.binary(node, n, want);
            },
            Cast => { return self.cast(node, n); },
            Call => {
                if (!self.frame.env.isEmpty()) {
                    const value = self.voidCall(n);
                    if (value != null) { return value!; }
                }
                return self.call(node, n, want);
            },
            StructLiteral => { return self.structLiteral(node, n, want); },
            Array => { return self.array(node, n, want); },
            Repeat => {
                const inner = self.hint(want);
                const kind = self.types.kind(inner);
                const isList = kind == TypeKind.Array || kind == TypeKind.Slice;
                const value = isList ? self.expr(n.a, self.types.argument(inner, 0)) : self.startValue(n.a);
                const count = self.constantInteger(n.b);
                if (count == null || count! > 0xFFFFFFFF) {
                    self.errorAt(n.b, "an array length must be a constant integer");
                    return nothing(ERROR);
                }
                if (value.type == ERROR) { return value; }
                if (!self.isCopyable(value.type)) {
                    self.errorAt(n.a, `cannot repeat ${self.describe(value.type)} because it is not copyable`);
                }
                const result = self.types.add(TypeKind.Array, count! as u32, [value.type]);
                const operand = self.use(value, n.a);
                return self.compute(Op.Aggregate, 0, result, self.frame.body.addList([operand]), 0, 1, node);
            },
            Tuple => {
                const type = self.hintOf(want, TypeKind.Tuple);
                let types = Vector<u32>.new();
                let operands = Vector<u32>.new();
                const count = self.ast.count(n.a);
                const known = type != ANY && self.types.get(type).count == count;
                const isOpen = self.frame.trial && self.types.kind(want) == TypeKind.Open;
                for (const i of 0..count) {
                    const item = self.ast.item(n.a, i);
                    const value = known ? self.expr(item, self.types.argument(type, i))
                        : isOpen ? self.expr(item, self.laterType(item, PART) ?? ANY) : self.startValue(item);
                    if (!self.requireValue(item, value.type)) { return nothing(ERROR); }
                    types.push(value.type);
                    operands.push(self.hold(value, i + 1 < count, item));
                }
                const result = self.types.add(TypeKind.Tuple, 0, &types);
                return self.compute(Op.Aggregate, 0, result, self.frame.body.addList(&operands), 0, 0, node);
            },
            Ternary | If => { return self.ternary(node, n, want); },
            Match => { return self.matching(node, n, want, false); },
            Is => { return self.decided(node); },
            Try => {
                const before = self.takeInside(n.a, want, 0);
                const value = self.raw(n.a, self.triedType(n.a));
                self.inside = before;
                return self.propagate(node, n.a, value);
            },
            Template => {
                // Without values, it is as good as a plain text.
                if (want == STR && self.ast.count(n.a) == 1) { return self.raw(self.ast.item(n.a, 0), want); }
                return self.template(node, n);
            },
            Closure => {
                const type = self.hintOf(want, TypeKind.Function);
                let params = Vector<u32>.new();
                let result = ANY;
                if (type != ANY) {
                    params = self.types.argumentList(type);
                    result = params.pop()!;
                    if (!self.takesNothing(node, n, &params)) { return nothing(ERROR); }
                }
                return self.closure(node, n, &params, result, type == ANY ? 0 : self.types.get(type).data);
            },
            Block => { return self.block(node, want); },
            Unsafe => {
                self.frame.unsafeDepth += 1;
                const value = self.block(n.a, want);
                self.frame.unsafeDepth -= 1;
                return value;
            },
            Position => {
                const value = self.raw(n.a, want);
                if (want != USIZE) { return value; }
                const number = self.follow(value, node);
                return self.types.isInteger(number.type) ? self.convert(node, number, USIZE) : value;
            },
            Range => {
                return self.range(node, n, want);
            },
            Comptime => {
                const constant = self.comptimeExpression(node, want);
                return constant == null ? nothing(ERROR) : self.constantValue(constant!, 0, node);
            },
            Async => { return self.asyncValue(node, n, want); },
            Await => {
                return self.awaitFuture(node, n.a, want);
            },
            _ => {
                self.errorAt(node, "expected an expression");
                return nothing(ERROR);
            },
        }
    }

    // For `const sorted = list.sort();`, which changes the list.
    private function changeHint(self: &mut Compiler, node: u32): String {
        const n = self.ast.get(node);
        const callee = self.ast.get(n.kind == Kind.Call ? n.a : 0);
        if (n.kind != Kind.Call || callee.kind != Kind.Member || !self.modules[self.frame.module].root) { return String.new(); }
        const name = self.text(callee.b).toString();
        const changes = ["sort", "sortBy", "sortByKey", "reverse", "push", "append", "insert", "fill", "swap", "retain", "dedup", "clear", "shuffle", "set"];
        return changes.contains(&name.asStr()) ? `, '${name}' changes what it is called on` : String.new();
    }

    // Reject expressions without a value where one is stored.
    function requireValue(self: &mut Compiler, node: u32, type: u32): bool {
        if (type == VOID) { self.errorAt(node, `this expression has no value${self.changeHint(node)}`); }
        if (type == NULL) { self.errorAt(node, "the type of 'null' cannot be inferred here"); }
        return type != VOID && type != NULL && type != ERROR;
    }

    // Whether nothing is expected because the type that stands there has a
    // mistake, which was reported. `ERROR` alone does not tell, it is `ANY`.
    private function isUnknown(self: &Compiler, want: u32): bool {
        return want == ERROR && (self.frame.isUnknown || !self.frame.inferResult && self.returnType() == ERROR);
    }

    // A mistake without a message would leave code out in silence.
    function explainError(self: &mut Compiler, node: u32): void {
        if (self.sources.errors > 0 || self.probe.name != EMPTY || self.frame.trial || !self.standIns.isEmpty()) { return; }
        self.errorAt(node, "the compiler does not understand this expression, please report it");
    }

    // An operand that keeps its value while later operands are lowered.
    function hold(self: &mut Compiler, value: Value, later: bool, node: u32): u32 {
        if (!later || value.place == 0 || !self.isCopyable(value.type)) { return self.use(value, node); }
        const place = self.frame.body.place(value.place);
        const isLocal = !place.isGlobal && place.count == 0;
        if (isLocal && self.frame.body.locals[place.local as usize].temporary) { return self.use(value, node); }
        const operand = self.use(value, node);
        const copy = self.compute(Op.Assign, 0, value.type, operand, 0, 0, node);
        return self.use(copy, node);
    }

    // Literals

    private function integerLiteral(self: &mut Compiler, node: u32, bits: u64, negative: bool, want: u32): Value {
        const inner = self.hint(want);
        if (self.types.isFloat(inner)) {
            const text = `${negative ? "-" : ""}${bits}.0`;
            const symbol = self.symbols.add(&text);
            return self.constant(OperandKind.Float, inner, symbol as u64);
        }
        const isCharacter = self.ast.get(node).c == 1;
        const type = self.types.isInteger(inner) ? inner : isCharacter ? U8 : I32;
        if (!self.fits(bits, negative, type)) {
            const sign = negative ? "-" : "";
            self.errorAt(node, `${sign}${bits} does not fit into ${self.describe(type)}`);
        }
        return self.integer(type, negative ? wrappingSub<u64>(0, bits) : bits);
    }

    private function fits(self: &Compiler, bits: u64, negative: bool, type: u32): bool {
        // Literals have at most 64 bits, and i128 literals fit into i64.
        const width = self.types.bits(type).min(64);
        if (self.types.isSigned(type)) {
            const limit = 1 as u64 << (width - 1);
            return negative ? bits <= limit : bits < limit;
        }
        if (negative && bits != 0) { return false; }
        return width == 64 || bits >> width == 0;
    }

    // Whether an expression consists of literals that adopt a type.
    function isLiteral(self: &Compiler, node: u32): bool {
        const n = self.ast.get(node);
        return match (n.kind) {
            Int | Float | Null => true,
            Unary | Position => self.isLiteral(n.a),
            Binary => self.isLiteral(n.a) && self.isLiteral(n.b) && !isComparison(n.c),
            _ => false,
        };
    }

    // Names

    private function name(self: &mut Compiler, node: u32, n: Node, want: u32): Value {
        if (self.isProbe(n.a)) {
            self.notice(Value, want, 0);
            return nothing(ERROR);
        }
        const bound = self.findBinding(n.a);
        if (bound != null) {
            if (bound! == 0) { return nothing(VOID); }
            if (self.observing) { self.observe(node, 0, self.frame.body.place(bound!).type, self.declarationOf(n.a)); }
            return self.placeValue(bound!);
        }
        const number = self.frame.env.get(n.a);
        if (number != null && self.types.kind(number!) == TypeKind.Number) {
            return self.integer(USIZE, self.types.get(number!).data as u64);
        }
        const entity = self.lookup(n.a);
        if (entity == null || entity!.kind == EntityKind.Type) {
            const variant = self.bareVariant(node, n.a, 0, want);
            if (variant != null) { return variant!; }
        }
        if (entity == null) {
            self.unknownName(node, n.a);
            return nothing(ERROR);
        }
        if (entity!.kind != EntityKind.Module) { self.observe(node, 0, 0, entity!.id); }
        match (entity!.kind) {
            Global => { return self.global(entity!.id, node); },
            Function => { return self.functionValue(node, entity!.id, want); },
            Type => { self.errorAt(node, `'${self.text(n.a)}' is a type, not a value`); },
            Module => { self.errorAt(node, `'${self.text(n.a)}' is a module, not a value`); },
        }
        return nothing(ERROR);
    }

    // Whether generic code names a value that turned out to be void.
    private function isVoidName(self: &mut Compiler, node: u32): bool {
        const n = self.ast.get(node);
        return n.kind == Kind.Name && !self.frame.env.isEmpty() && self.findBinding(n.a) == 0;
    }

    // Derived methods copy, hash, and print every part of a value, also one that
    // is void.
    private function voidCall(self: &mut Compiler, n: Node): Value | null {
        const callee = self.ast.get(n.a);
        if (self.ast.count(n.b) != 1) { return null; }
        const argument = self.ast.item(n.b, 0);
        if (callee.kind == Kind.Member && (callee.b == HASH || callee.b == FORMAT) && self.isVoidName(callee.a)) {
            return callee.b == HASH ? self.expr(argument, ANY) : nothing(VOID);
        }
        return callee.kind == Kind.Name && self.text(callee.a) == "copyOf" && self.isVoidName(argument) ? Some(nothing(VOID)) : null;
    }

    // Place of a local name, capturing it from enclosing functions if needed.
    function findBinding(self: &mut Compiler, name: u32): u32 | null {
        return self.bindingAt(self.outer.length, name);
    }

    private function bindingAt(self: &mut Compiler, depth: usize, name: u32): u32 | null {
        const frame = depth == self.outer.length ? &self.frame : &self.outer[depth];
        const known = search(&frame.bindings, name);
        if (known != null) { return known; }
        if (!frame.isClosure || depth == 0) { return null; }
        const place = self.bindingAt(depth - 1, name);
        if (place == null) { return null; }
        // A closure around this one gives a new place for its capture each time.
        const around = &self.outer[depth - 1].body;
        const own = depth == self.outer.length ? &self.frame : &self.outer[depth];
        const before = own.captures.iterate().find((item) => around.isSamePlace(item.place, place!));
        const source = before == null ? place! : before!.place;
        const type = around.place(source).type;
        if (depth == self.outer.length) { return self.frame.capture(source, type, name); }
        return self.outer[depth].capture(source, type, name);
    }

    // The pattern or parameter that a local name comes from, or zero.
    function declarationOf(self: &Compiler, name: u32): u32 {
        let depth = self.outer.length;
        while (true) {
            const frame = depth == self.outer.length ? &self.frame : &self.outer[depth];
            for (const binding of frame.bindings.iterate().reverse()) { if (binding.name == name) { return binding.node; } }
            if (!frame.isClosure || depth == 0) { return 0; }
            depth -= 1;
        }
        return 0;
    }

    // Variants of the wanted enum work without its name.
    function bareVariant(self: &mut Compiler, node: u32, name: u32, arguments: u32, want: u32): Value | null {
        const type = self.isOption(want) && name != SOME && name != NONE ? self.types.argument(want, 0) : want;
        if (self.types.kind(type) == TypeKind.Enum && self.findVariant(type, name) != null) {
            return self.construct(node, type, name, arguments);
        }
        const isOption = name == SOME || name == NONE;
        if (!isOption && name != OK && name != ERR) { return null; }
        const declaration = self.preludeType(isOption ? OPTION : RESULT);
        if (want != ANY && self.types.get(want).data == declaration && self.types.kind(want) == TypeKind.Enum) {
            return self.construct(node, want, name, arguments);
        }
        if (name == SOME && self.ast.count(arguments) == 1) {
            const item = self.ast.item(arguments, 0);
            const value = self.expr(item, ANY);
            if (!self.requireValue(item, value.type)) { return nothing(ERROR); }
            const operand = self.use(value, item);
            const type = self.optionOf(value.type);
            return self.compute(Op.Aggregate, 2, type, self.frame.body.addList([operand]), 0, 0, node);
        }
        if (!self.isUnknown(want)) { self.errorAt(node, `the type of '${self.text(name)}' cannot be inferred here`); }
        return nothing(ERROR);
    }

    // Build an enum value.
    function construct(self: &mut Compiler, node: u32, type: u32, name: u32, arguments: u32): Value {
        const variant = self.findVariant(type, name);
        if (variant == null) {
            const ty = self.types.get(type);
            self.unknownFunction(node, type, ty.kind == TypeKind.Enum ? ty.data : 0, name, "variant");
            return nothing(ERROR);
        }
        if (self.observing) {
            const n = self.ast.get(node);
            self.observeVariant(n.kind == Kind.Call ? n.a : node, type, variant!);
        }
        const payload = self.payload(type, variant!);
        const slots = self.ast.count(self.variantNode(type, variant!).b);
        if (payload.length < slots as usize && self.ast.count(arguments) == slots) {
            // A void payload is evaluated but not stored.
            for (const i of 0..slots) { self.expr(self.ast.item(arguments, i), ANY); }
            return self.compute(Op.Aggregate, variant! + 1, type, 0, 0, 0, node);
        }
        if (payload.length != self.ast.count(arguments) as usize) {
            const count = self.ast.count(arguments);
            self.errorAt(node, `'${self.text(name)}' expects ${plural(payload.length as u32, "value")}, found ${count}`);
            return nothing(ERROR);
        }
        let operands = Vector<u32>.new();
        const lasting = replace(&mut self.frame.lasting, self.frame.building);
        for (const i of 0..payload.length) {
            const item = self.ast.item(arguments, i as u32);
            const value = self.expr(item, payload[i]);
            operands.push(self.hold(value, i + 1 < payload.length, item));
        }
        self.frame.lasting = lasting;
        return self.compute(Op.Aggregate, variant! + 1, type, self.frame.body.addList(&operands), 0, 0, node);
    }

    // Complete an enum name used as a value from the wanted type.
    function enumType(self: &mut Compiler, node: u32, declaration: u32, want: u32): u32 {
        if (self.ast.get(declaration).b == 0) { return self.types.add(TypeKind.Enum, declaration, []); }
        if (want != ANY && self.types.kind(want) == TypeKind.Enum && self.types.get(want).data == declaration) {
            return want;
        }
        if (!self.isUnknown(want)) { self.errorAt(node, `the type arguments of '${self.text(self.ast.get(declaration).a)}' cannot be inferred here`); }
        return ERROR;
    }

    // The value of a constant or the storage of a global variable.
    function global(self: &mut Compiler, id: u32, node: u32): Value {
        const known = self.constants.get(id);
        if (known != null) { return self.constantValue(*known!, id, node); }
        const n = self.ast.get(id);
        self.constants.set(id, Constant { type: ERROR, instance: null, inlined: self.frame.body.operand(0) });
        const module = self.owner(id);
        if ((n.d & COMPTIME) != 0 && (n.d & MUTABLE) != 0) {
            self.errorAt(id, "a compile-time value cannot change, use 'comptime const'");
        }
        self.begin(Frame.new(module, Env.new(), VOID));
        self.frame.lasting = true;
        const errors = self.sources.errors;
        const want = n.b == 0 ? ANY : self.resolveValue(n.b);
        if ((n.d & EXTERN_C) != 0) {
            // A variable of a C library, which nothing here initializes.
            self.finish();
            const instance = want == ERROR ? null : Some(self.addGlobal(id, module, want));
            const variable = Constant { type: want, instance: instance, inlined: self.frame.body.operand(0) };
            self.constants.set(id, variable);
            return self.constantValue(variable, id, node);
        }
        const value = (n.d & COMPTIME) != 0 ? self.comptimeBody(n.c, want) : self.expr(n.c, want);
        self.requireValue(n.c, value.type);
        let constant = Constant { type: value.type, instance: null, inlined: self.frame.body.operand(0) };
        if (value.place == 0 && self.frame.body.code.length == 0 && (n.d & MUTABLE) == 0) {
            constant.inlined = self.frame.body.operand(value.operand);
            self.finish();
            self.constants.set(id, constant);
            return self.constantValue(constant, id, node);
        }
        if ((n.d & MUTABLE) == 0 && self.sources.errors == errors) { self.checkShared(n.c, value.type); }
        const instance = self.addGlobal(id, module, value.type);
        self.frame.body.places.push(globalPlace(instance, value.type));
        const place = self.frame.body.places.length as u32 - 1;
        const operand = self.use(value, n.c);
        self.emit(Op.Assign, 0, place, operand, 0, 0, id);
        self.closeScope(0, id);
        self.emit(Op.Return, 0, 0, 0, 0, 0, id);
        const frame = self.finish();
        self.instances[instance as usize].body = frame.body;
        constant.instance = instance;
        self.constants.set(id, constant);
        self.initializers.push(instance);
        if ((n.d & COMPTIME) != 0) { self.comptimes.push(instance); }
        return self.constantValue(constant, id, node);
    }

    private function constantValue(self: &mut Compiler, constant: Constant, id: u32, node: u32): Value {
        if (constant.type == ERROR) {
            if (self.sources.errors == 0) { self.errorAt(id, "the value of this constant depends on itself"); }
            return nothing(ERROR);
        }
        if (constant.instance == null) {
            return self.constant(constant.inlined.kind, constant.type, constant.inlined.value);
        }
        if (id != 0 && id != node) {
            const flags = self.ast.get(id).d;
            if ((flags & EXTERN_C) != 0) {
                self.requireUnsafe(node, "using a variable of C");
            } else if ((flags & MUTABLE) != 0) {
                self.requireUnsafe(node, "using a mutable global");
            }
        }
        self.frame.body.places.push(globalPlace(constant.instance!, constant.type));
        return self.placeValue(self.frame.body.places.length as u32 - 1);
    }

    function requireUnsafe(self: &mut Compiler, node: u32, action: str): void {
        if (self.frame.unsafeDepth == 0) { self.errorAt(node, `${action} requires an 'unsafe' block`); }
    }

    // Operators

    private function unary(self: &mut Compiler, node: u32, n: Node, want: u32): Value {
        if (n.b == Tok.Bang as u32) {
            const value = self.expr(n.a, BOOL);
            const operand = self.use(value, node);
            const known = self.frame.body.operand(operand);
            if (known.kind == OperandKind.Integer) { return self.integer(BOOL, known.value ^ 1); }
            return self.compute(Op.Unary, n.b, BOOL, operand, 0, 0, node);
        }
        const inner = self.ast.get(n.a);
        const minus = n.b == Tok.Minus as u32;
        if (minus && inner.kind == Kind.Int) {
            return self.integerLiteral(n.a, inner.a as u64 | (inner.b as u64 << 32), true, want);
        }
        const raw = self.raw(n.a, self.hint(want));
        const value = self.follow(raw, node);
        if (value.type == ERROR || value.type == NEVER) { return value; }
        const allowed = minus
            ? self.types.isFloat(self.types.laneOf(value.type)) || self.types.isSigned(self.types.laneOf(value.type))
            : self.types.isInteger(self.types.laneOf(value.type));
        const own = minus && !allowed ? self.operatorMethod(value.type, NEGATE) : null;
        if (own != null) { return self.callMethod(node, own!, value); }
        const kind = self.types.kind(value.type);
        if (minus && (kind == TypeKind.Struct || kind == TypeKind.Enum && !self.isOption(value.type))) {
            self.errorAt(node, `operator '-' needs ${self.describe(value.type)} to implement Negate`);
            return nothing(ERROR);
        }
        if (!allowed) {
            self.errorAt(node, `operator '${minus ? "-" : "~"}' does not accept ${self.describe(value.type)}`);
            return nothing(ERROR);
        }
        const operand = self.use(value, node);
        const known = self.frame.body.operand(operand);
        if (known.kind == OperandKind.Float) {
            const text = `-${self.text(known.value as u32)}`;
            const symbol = self.symbols.add(&text);
            return self.constant(OperandKind.Float, value.type, symbol as u64);
        }
        return self.compute(Op.Unary, n.b, value.type, operand, 0, 0, node);
    }

    private function borrowing(self: &mut Compiler, node: u32, n: Node, want: u32): Value {
        const exclusive = n.b == 1;
        const target = self.ast.get(n.a);
        if (target.kind == Kind.Index && self.ast.get(target.b).kind == Kind.Range) {
            return self.sliceRange(n.a, target, exclusive);
        }
        const kind = self.types.kind(want);
        const inner = want == ANY ? ANY
            : kind == TypeKind.Reference || kind == TypeKind.Pointer ? self.types.argument(want, 0)
            : kind == TypeKind.Slice ? want : ANY;
        const state = self.snapshot();
        const isStored = self.frame.lasting && !exclusive && isMade(target.kind);
        let value = isStored ? self.storedValue(n.a, inner) : self.placeOf(n.a, exclusive, inner);
        if (value.type == ERROR || value.type == NEVER) { return value; }
        if (!self.requireValue(n.a, value.type)) { return nothing(ERROR); }
        const case_ = exclusive || target.kind != Kind.Member ? 0 : self.plainCase(value);
        if (case_ != 0) {
            self.rollback(state);
            value = self.caseValue(n.a, value.type, case_);
        }
        // `&value` of a reference passes the reference on when that fits.
        const nested = inner != ANY && self.types.kind(inner) == TypeKind.Reference;
        if (self.types.kind(value.type) == TypeKind.Reference && inner != ANY && !nested) { return value; }
        const place = self.materialize(value, node);
        if (exclusive && !self.requireMutable(place, node)) { return nothing(ERROR); }
        return self.borrow(place, exclusive, node);
    }

    // Lower a value that a global borrows as a hidden global of its own.
    private function storedValue(self: &mut Compiler, node: u32, want: u32): Value {
        const module = self.frame.module;
        self.begin(Frame.new(module, self.frame.env.clone(), VOID));
        self.frame.lasting = true;
        const value = self.raw(node, want);
        if (value.type == ERROR || value.type == NEVER || !self.requireValue(node, value.type)) {
            self.finish();
            return nothing(ERROR);
        }
        if (self.frame.body.code.length == 0) {
            // It is stored already, or nothing needs to be.
            const kind = self.types.kind(value.type);
            if (value.place != 0) {
                const place = self.frame.body.place(value.place);
                if (place.isGlobal && place.count == 0) {
                    self.finish();
                    self.frame.body.places.push(place);
                    return self.placeValue(self.frame.body.places.length as u32 - 1);
                }
            } else if (kind == TypeKind.Slice) {
                const known = self.frame.body.operand(value.operand);
                self.finish();
                return self.constant(known.kind, value.type, known.value);
            }
        }
        self.checkShared(node, value.type);
        const instance = self.addGlobal(node, module, value.type);
        self.storeGlobal(instance, value, node);
        self.initializers.push(instance);
        self.frame.body.places.push(globalPlace(instance, value.type));
        return self.placeValue(self.frame.body.places.length as u32 - 1);
    }

    // Every thread can use a constant without `unsafe`.
    private function checkShared(self: &mut Compiler, node: u32, type: u32): void {
        if (type == ERROR || self.canBeGlobal(type, &mut Vector.new())) { return; }
        self.errorAt(node, `every thread can use a constant, but ${self.describe(type)} is not ThreadSafe`);
    }

    // End the function that computes a global.
    private function storeGlobal(self: &mut Compiler, instance: u32, value: Value, node: u32): void {
        self.frame.body.places.push(globalPlace(instance, value.type));
        const place = self.frame.body.places.length as u32 - 1;
        const operand = self.use(value, node);
        self.emit(Op.Assign, 0, place, operand, 0, 0, node);
        self.closeScope(0, node);
        self.emit(Op.Return, 0, 0, 0, 0, 0, node);
        const frame = self.finish();
        self.instances[instance].body = frame.body;
    }

    // The number of an enum case without a payload that was just built, plus
    // one, or zero for other values.
    private function plainCase(self: &Compiler, value: Value): u32 {
        const body = &self.frame.body;
        if (value.place == 0 || self.types.kind(value.type) != TypeKind.Enum) { return 0; }
        for (const i of (0..body.code.length).reverse()) {
            const last = body.code[i];
            if (last.op == Op.Aggregate) { return last.dest == value.place && last.a == 0 ? last.kind : 0; }
            if (last.op != Op.Live) { return 0; }
        }
        return 0;
    }

    // Such a case is stored once, so that references to it last forever.
    private function caseValue(self: &mut Compiler, node: u32, type: u32, kind: u32): Value {
        const key = type as u64 << 32 | kind as u64;
        let instance = self.cases.get(key) ?? 0;
        if (instance == 0) {
            self.begin(Frame.new(self.frame.module, Env.new(), VOID));
            const made = self.compute(Op.Aggregate, kind, type, 0, 0, 0, node);
            instance = self.addGlobal(node, self.frame.module, type);
            self.storeGlobal(instance, made, node);
            self.initializers.push(instance);
            self.comptimes.push(instance);
            self.cases.set(key, instance);
        }
        self.frame.body.places.push(globalPlace(instance, type));
        return self.placeValue(self.frame.body.places.length as u32 - 1);
    }

    // Lower both operands of an operator and look through references. A
    // literal adopts the type of the other side.
    function pair(self: &mut Compiler, left: u32, right: u32, want: u32): (Value, Value) {
        if (self.isLiteral(left) && !self.isLiteral(right)) {
            const raw = self.raw(right, want);
            const second = self.follow(raw, right);
            // Structs have no literals, so this is a number next to one.
            const first = self.expr(left, self.types.kind(second.type) == TypeKind.Struct ? ANY : second.type);
            return (first, second);
        }
        const raw = self.raw(left, want);
        let first = self.follow(raw, left);
        first = self.stabilize(first, right, left);
        // Text compares as `str`, so an owned string sets no expectation.
        const inner = self.hint(first.type);
        const open = first.type == NULL || first.type == NEVER || self.types.kind(inner) == TypeKind.Struct;
        const guide = open ? ANY : self.guideFor(first.type, right);
        if (self.isLiteral(right)) {
            const second = self.expr(right, guide);
            return (first, second);
        }
        const other = self.raw(right, guide);
        const second = self.follow(other, right);
        if (self.frame.trial && (self.types.isOpen(first.type) || self.types.isOpen(second.type))) {
            return self.pairOpen(left, right, first, second);
        }
        return (first, second);
    }

    // What is expected to the right of a value. An optional reference, such as
    // `tokens.peek()`, compares with plain values, which need no `&`.
    private function guideFor(self: &mut Compiler, type: u32, right: u32): u32 {
        const inner = self.isOption(type) ? self.types.argument(type, 0) : type;
        if (inner == type || self.types.kind(inner) != TypeKind.Reference) { return type; }
        const value = self.types.argument(inner, 0);
        const n = self.ast.get(right);
        const isSome = n.kind == Kind.Call && self.ast.get(n.a).kind == Kind.Name && self.ast.get(n.a).a == SOME;
        if (isSome && self.ast.count(n.b) == 1 && self.ast.get(self.ast.item(n.b, 0)).kind != Kind.Borrow) { return self.optionOf(value); }
        return self.isLiteral(right) || self.isBareVariant(right) ? value : type;
    }

    private function binary(self: &mut Compiler, node: u32, n: Node, want: u32): Value {
        if (n.c == Tok.AmpAmp as u32 || n.c == Tok.PipePipe as u32) { return self.logical(node, n); }
        if (n.c == Tok.QuestionQuestion as u32) { return self.fallback(node, n, want); }
        if (n.c == Tok.EqualEqual as u32 || n.c == Tok.BangEqual as u32) { return self.equality(node, n); }
        if (isComparison(n.c)) { return self.ordering(node, n); }
        const shift = n.c == Tok.LessLess as u32 || n.c == Tok.GreaterGreater as u32;
        let left = nothing(ERROR);
        let right = nothing(ERROR);
        if (shift) {
            const first = self.raw(n.a, self.hint(want));
            left = self.follow(first, n.a);
            left = self.stabilize(left, n.b, n.a);
            const second = self.raw(n.b, ANY);
            right = self.follow(second, n.b);
        } else {
            const both = self.pair(n.a, n.b, self.hint(want));
            left = both.0;
            right = both.1;
            // Literals adopt the type of number that a struct is scaled by.
            if (n.c == Tok.Star as u32 && self.isLiteral(n.b) && !self.isLiteral(n.a)) { right = self.factor(left.type, n.b, right); }
            if (n.c == Tok.Star as u32 && self.isLiteral(n.a) && !self.isLiteral(n.b)) { left = self.factor(right.type, n.a, left); }
        }
        return self.arithmetic(node, n.c, left, right);
    }

    function arithmetic(self: &mut Compiler, node: u32, operator: u32, left: Value, right: Value): Value {
        if (left.type == ERROR || right.type == ERROR) { return nothing(ERROR); }
        if (left.type == NEVER) { return left; }
        if (right.type == NEVER) { return right; }
        if (self.frame.trial && self.types.kind(left.type) == TypeKind.Open) {
            return self.placeValue(self.local(EMPTY, left.type, true, node));
        }
        const shift = operator == Tok.LessLess as u32 || operator == Tok.GreaterGreater as u32;
        const bitwise = shift || operator == Tok.Amp as u32 || operator == Tok.Pipe as u32 || operator == Tok.Caret as u32;
        const symbol = operatorText(operator);
        const own = bitwise ? null : self.ownOperator(node, operator, left, right);
        if (own != null) { return own!; }
        if (shift) {
            if (!self.types.isInteger(left.type) || !self.types.isInteger(right.type)) {
                const wrong = self.types.isInteger(left.type) ? right.type : left.type;
                self.errorAt(node, `operator '${symbol}' does not accept ${self.describe(wrong)}`);
                return nothing(ERROR);
            }
        } else {
            const lane = self.types.laneOf(left.type);
            // Vectors have no remainder, and no division that could trap.
            const divides = lane != left.type && (operator == Tok.Percent as u32
                || operator == Tok.Slash as u32 && self.types.isInteger(lane));
            const accepted = !divides && (self.types.isInteger(lane) || !bitwise && self.types.isFloat(lane)
                || bitwise && left.type == BOOL);
            if (!accepted) {
                const isText = operator == Tok.Plus as u32 && (left.type == STR || self.describe(left.type) == "String");
                const target = self.types.stripReferences(left.type);
                const isReference = target != left.type && (self.types.isInteger(target) || self.types.isFloat(target));
                const isOwn = self.types.kind(target) == TypeKind.Struct || self.types.kind(target) == TypeKind.Enum;
                const contract = bitwise || !isOwn || isText || self.isOption(target) ? null : interfaceOf(operator);
                const scaled = operator == Tok.Star as u32 && left.type != right.type ? self.operatorMethod(left.type, SCALE) : null;
                if (scaled != null) {
                    const factor = self.describe(self.secondParameter(&scaled!));
                    self.errorAt(node, `${self.describe(left.type)} can be scaled by ${factor}, found ${self.describe(right.type)}`);
                    return nothing(ERROR);
                }
                if (contract != null) {
                    self.errorAt(node, `operator '${symbol}' needs ${self.describe(target)} to implement ${self.text(contract!)}${self.insideHint(target)}`);
                    return nothing(ERROR);
                }
                const isAdded = isText && self.ast.get(node).kind == Kind.Assign;
                const advice = isAdded ? ", text that grows is a 'String'" : isText ? ", join text with a template: `${a}${b}`" : isReference ? ", read the number with '*'" : self.otherOperand(node, target);
                self.errorAt(node, `operator '${symbol}' does not accept ${self.describe(left.type)}${advice}`);
                if (isAdded) { self.suggestGrowing(node, self.ast.get(node).start); }
                return nothing(ERROR);
            }
            if (left.type != right.type) {
                const types = `${self.describe(left.type)} and ${self.describe(right.type)}`;
                // `flags & 4 != 0` compares first.
                const isBits = symbol == "&" || symbol == "|" || symbol == "^";
                const advice = isBits && (left.type == BOOL || right.type == BOOL) ? ", comparisons come first, use parentheses" : self.numberHint(node, left.type, right.type);
                self.errorAt(node, `operator '${symbol}' needs operands of one type, found ${types}${advice}`);
                return nothing(ERROR);
            }
        }
        const first = self.use(left, node);
        const second = self.use(right, node);
        return self.compute(Op.Binary, operator, left.type, first, second, 0, node);
    }

    // What to write for a pointer or an enum next to an operator.
    private function otherOperand(self: &Compiler, node: u32, type: u32): String {
        const n = self.ast.get(node);
        const ty = self.types.get(type);
        if (ty.kind == TypeKind.Pointer && n.b != 0) {
            return `, '${self.sourceText(n.a)}[n]' is the value 'n' places behind it, and 'pointerAdd' of std/memory moves it`;
        }
        if (ty.kind == TypeKind.Enum && !self.isOption(type)) { return ", flags are 'const' numbers such as '1 << 2'".toString(); }
        return String.new();
    }

    // Show how the number with the smaller range becomes the other type.
    private function numberHint(self: &Compiler, operation: u32, first: u32, second: u32): String {
        const n = self.ast.get(operation);
        // The types of a generic function come from its caller.
        if (n.kind != Kind.Binary && n.kind != Kind.Assign || !self.frame.env.isEmpty()) { return String.new(); }
        const isFloat = (self.types.isFloat(first), self.types.isFloat(second));
        if (!isFloat.0 && !self.types.isInteger(first) || !isFloat.1 && !self.types.isInteger(second)) { return String.new(); }
        // The place on the left of `+=` keeps its type.
        const isLess = isFloat.0 != isFloat.1 ? isFloat.1 : self.types.bits(first) < self.types.bits(second);
        const (node, type) = isLess && n.kind == Kind.Binary ? (n.a, second) : (n.b, first);
        const kind = self.ast.get(node).kind;
        const text = self.sourceText(node);
        if (text.length > 40 || text.contains("\n")) { return `, write 'as ${self.describe(type)}' after one of them`; }
        const isPlain = kind == Kind.Name || kind == Kind.Member || kind == Kind.Call || kind == Kind.Index;
        return `, write '${isPlain ? text.toString() : `(${text})`} as ${self.describe(type)}'`;
    }

    // The method of a type for an operator, if it implements the interface.
    private function operatorMethod(self: &mut Compiler, type: u32, contract: u32): Method | null {
        const kind = self.types.kind(type);
        if (kind != TypeKind.Struct && kind != TypeKind.Enum) { return null; }
        const method = self.findMethod(type, contract + OPERATOR_METHODS);
        // A pinned standard library can be older.
        const entity = self.exported(0, contract);
        if (method == null || entity == null) { return null; }
        const factor = contract == SCALE ? self.secondParameter(&method!) : ERROR;
        const items = contract == SCALE ? Vector.from([factor]) : Vector<u32>.new();
        return self.implementsInterface(type, entity!.id, &items) ? method : null;
    }

    private function secondParameter(self: &mut Compiler, method: &Method): u32 {
        const n = self.ast.get(method.node);
        if (self.ast.count(n.c) < 2) { return ERROR; }
        const saved = self.enter(method.module, method.env.clone());
        const type = self.resolveValue(self.ast.get(self.ast.item(n.c, 1)).b);
        self.leave(saved);
        return type;
    }

    // Lower a literal again with the type by which a struct can be scaled.
    function factor(self: &mut Compiler, type: u32, literal: u32, value: Value): Value {
        const method = self.operatorMethod(type, SCALE);
        return method == null ? value : self.expr(literal, self.secondParameter(&method!));
    }

    // Use a method for an operator between structs or enums, or between one
    // of them and a number. Returns null when this is for the compiler.
    private function ownOperator(self: &mut Compiler, node: u32, operator: u32, left: Value, right: Value): Value | null {
        const contract = interfaceOf(operator);
        if (contract == null) { return null; }
        if (left.type == right.type) {
            const method = self.operatorMethod(left.type, contract!);
            if (method == null) { return null; }
            const other = self.borrow(self.materialize(right, node), false, node);
            return self.callWith(node, method!, left, [other]);
        }
        if (operator != Tok.Star as u32) { return null; }
        for (const (owner, factor) of [(left, right), (right, left)]) {
            const method = self.operatorMethod(owner.type, SCALE);
            if (method == null || self.secondParameter(&method!) != factor.type) { continue; }
            return self.callWith(node, method!, *owner, [*factor]);
        }
        return null;
    }

    private function logical(self: &mut Compiler, node: u32, n: Node): Value {
        if (self.bindsNames(node)) { return self.decided(node); }
        const isAnd = n.c == Tok.AmpAmp as u32;
        const left = self.expr(n.a, BOOL);
        const dest = self.temporary(BOOL, node);
        const end = self.label();
        const first = self.use(left, n.a);
        self.emit(Op.Assign, 0, dest, first, 0, 0, node);
        const test = self.frame.body.addOperand(OperandKind.Copy, BOOL, dest as u64);
        if (isAnd) {
            self.branch(test, end, node);
        } else {
            const more = self.label();
            self.branch(test, more, node);
            self.jump(end, node);
            self.place(more, node);
        }
        const names = self.frame.bindings.length;
        self.narrow(n.a, isAnd);
        const right = self.expr(n.b, BOOL);
        const second = self.use(right, n.b);
        self.emit(Op.Assign, 0, dest, second, 0, 0, node);
        self.frame.bindings.truncate(names);
        self.jump(end, node);
        self.place(end, node);
        return self.placeValue(dest);
    }

    // Report `a < b ?? c` and `a + b ?? c`, where the fallback is meant for the right side only.
    private function comparesFirst(self: &mut Compiler, node: u32, left: Node): bool {
        if (left.c == Tok.QuestionQuestion as u32) { return false; }
        const (whole, right) = (self.ast.get(node), self.ast.get(left.b));
        const isOpen = self.sources.textOf(right.end, whole.end).trimStart().startsWith("??");
        if (!isOpen) { return false; }
        const fixed = `(${self.sources.textOf(right.start, whole.end)})`;
        const operator = self.sources.textOf(self.ast.get(left.a).end, right.start).trim();
        self.errorAt(node, `'${operator}' comes before '??', use parentheses: '${operator} ${fixed}'`);
        self.sources.suggest(whole.start, right.start, whole.end, fixed);
        return true;
    }

    // `left ?? right`
    private function fallback(self: &mut Compiler, node: u32, n: Node, want: u32): Value {
        const before = self.ast.get(n.a);
        if (before.kind == Kind.Binary && self.comparesFirst(node, before)) { return nothing(ERROR); }
        const outer = self.takeInside(n.a, want, n.b);
        const left = self.raw(n.a, ANY);
        self.inside = outer;
        const value = self.follow(left, n.a);
        if (value.type == ERROR) { return value; }
        if (!self.isOption(value.type)) {
            const isResult = self.isDeclared(value.type, RESULT);
            self.errorAt(n.a, `operator '??' needs an optional value, found ${self.describe(value.type)}${isResult ? ", call 'ok()' to ignore the error" : ""}`);
            if (isResult) {
                const left = self.ast.get(n.a);
                self.sources.suggest(left.start, left.end, left.end, `.ok()`);
            }
            return nothing(ERROR);
        }
        const inner = self.types.argument(value.type, 0);
        if (!self.isDeclared(inner, RESULT) && self.explainFailure(node, want)) { return nothing(ERROR); }
        // `a ?? b` stays optional when `b` is.
        const result = self.staysOptional(n.b, value.type) ? value.type : self.readFallback(n.b, inner, want);
        const source = self.materialize(value, n.a);
        const dest = self.local(EMPTY, result, true, node);
        const missing = self.label();
        const end = self.label();
        const present = self.isPresent(source, node);
        self.branch(present, missing, node);
        const payload = self.placeValue(self.project(source, Projection.Payload, 0, 1, inner));
        const found = self.coerce(n.a, payload, result);
        const operand = self.use(found, n.a);
        self.initialize(dest, operand, node);
        self.jump(end, node);
        self.place(missing, node);
        const other = self.expr(n.b, result);
        const second = self.use(other, n.b);
        self.initialize(dest, second, node);
        self.jump(end, node);
        self.place(end, node);
        self.schedule(dest);
        return self.placeValue(dest);
    }

    // The type of a value that is `inner` or what another expression gives, as
    // in `list.last() ?? 0`. If only `inner` is a reference, it is read, which
    // copies plain values. Text and lists of any kind give a view next to text
    // and lists that own nothing.
    function readFallback(self: &mut Compiler, node: u32, inner: u32, want: u32): u32 {
        const plain = self.types.stripReferences(inner);
        if (self.types.isOpen(inner) || want == inner || want != ANY && self.isOption(want) && self.types.argument(want, 0) == inner) { return inner; }
        const isPlain = self.isCopyable(plain);
        if (isPlain && plain == inner) { return inner; }
        const element = isPlain ? ERROR : self.elementOf(plain);
        const isText = !isPlain && self.viewMethod(plain, AS_STR) != null;
        if (plain == inner && !isText && element == ERROR || self.canBe(node, inner)) { return inner; }
        if (isPlain) { return plain; }
        const view = isText ? STR : element == ERROR ? ERROR : self.types.slice(element, false);
        return view != ERROR && self.canBe(node, view) ? view : inner;
    }

    private function canBe(self: &mut Compiler, node: u32, type: u32): bool {
        const state = self.snapshot();
        self.expr(node, type);
        const isFine = self.sources.errors == state.errors;
        self.rollback(state);
        return isFine;
    }

    // Whether the other value of `??` can be null itself.
    private function staysOptional(self: &mut Compiler, node: u32, type: u32): bool {
        const inner = self.types.argument(type, 0);
        const branches = match (self.ast.get(node).kind) {
            Call | Name | Member | Index | Await => false,
            Ternary | If | Match => true,
            _ => { return false; },
        };
        const state = self.snapshot();
        const plain = self.raw(node, inner).type;
        const fits = self.sources.errors == state.errors;
        self.rollback(state);
        if (fits || !branches) { return plain == type; }
        // One of the branches might be null.
        self.raw(node, type);
        const isOptional = self.sources.errors == state.errors;
        self.rollback(state);
        return isOptional;
    }

    // A condition that holds when an optional place has a value.
    function isPresent(self: &mut Compiler, place: u32, node: u32): u32 {
        const tag = self.compute(Op.Tag, 0, I64, place, 0, 0, node);
        const zero = self.integer(I64, 0).operand;
        const operand = self.use(tag, node);
        const test = self.compute(Op.Binary, Tok.BangEqual as u32, BOOL, operand, zero, 0, node);
        return self.use(test, node);
    }

    private function equality(self: &mut Compiler, node: u32, n: Node): Value {
        const negated = n.c == Tok.BangEqual as u32;
        const leftNull = self.ast.get(n.a).kind == Kind.Null;
        if (leftNull || self.ast.get(n.b).kind == Kind.Null) {
            const item = leftNull ? n.b : n.a;
            const raw = self.raw(item, ANY);
            const value = self.follow(raw, item);
            if (value.type == ERROR) { return value; }
            if (self.types.kind(value.type) == TypeKind.Pointer) {
                const pointer = self.use(value, item);
                const null_ = self.frame.body.addOperand(OperandKind.Zero, value.type, 0);
                return self.compute(Op.Binary, n.c, BOOL, pointer, null_, 0, node);
            }
            if (!self.isOption(value.type)) {
                self.errorAt(node, `${self.describe(value.type)} is never null`);
                return nothing(ERROR);
            }
            const present = self.isPresent(self.materialize(value, item), node);
            if (negated) { return Value { place: 0, operand: present, type: BOOL }; }
            return self.compute(Op.Unary, Tok.Bang as u32, BOOL, present, 0, 0, node);
        }
        const (left, right) = self.sides(node, n);
        const equal = self.equal(node, left, right);
        if (!negated || equal.type == ERROR) { return equal; }
        const operand = self.use(equal, node);
        return self.compute(Op.Unary, Tok.Bang as u32, BOOL, operand, 0, 0, node);
    }

    // Lower both sides of a comparison. Array literals adopt the element type
    // of the slice or container on their left.
    private function sides(self: &mut Compiler, node: u32, n: Node): (Value, Value) {
        if (self.ast.get(n.b).kind != Kind.Array) { return self.pair(n.a, n.b, ANY); }
        const raw = self.raw(n.a, ANY);
        const left = self.stabilize(self.follow(raw, n.a), n.b, n.a);
        const element = left.type == ERROR || left.type == NEVER ? ERROR : self.elementOf(left.type);
        // Owned text compares with literals, which are not owned.
        const given = self.ast.itemsOf(self.ast.get(n.b).a);
        const isPlain = !given.isEmpty() && given.iterate().every((item) => self.ast.get(*item).kind == Kind.Str);
        const wanted = isPlain && element != ERROR && self.isText(element) ? STR : element;
        const items = self.expr(n.b, wanted == ERROR ? ANY : self.types.slice(wanted, false));
        const view = element == ERROR ? null : self.viewSlice(node, left, false);
        return (view ?? left, items);
    }

    // View both sides as `str` when one of them is.
    private function sameText(self: &mut Compiler, node: u32, left: Value, right: Value): (Value, Value) {
        if (left.type == STR && right.type != STR) {
            const text = self.textOf(right, node);
            if (text != null) { return (left, text!); }
        }
        if (right.type == STR && left.type != STR) {
            const text = self.textOf(left, node);
            if (text != null) { return (text!, right); }
        }
        return (left, right);
    }

    // Compare two values for equality.
    function equal(self: &mut Compiler, node: u32, first: Value, second: Value): Value {
        const (left, right) = self.sameText(node, first, second);
        if (left.type == ERROR || right.type == ERROR) { return nothing(ERROR); }
        if (left.type == NEVER || right.type == NEVER) { return nothing(NEVER); }
        if (left.type != right.type) {
            if (self.isOption(left.type) && self.isOption(right.type)) { return self.equalOptions(node, left, right); }
            if (self.isOption(left.type) && !self.isOption(right.type)) { return self.equalPayload(node, left, right); }
            if (self.isOption(right.type) && !self.isOption(left.type)) { return self.equalPayload(node, right, left); }
            const (element, other) = (self.elementOf(left.type), self.elementOf(right.type));
            const areTexts = element != ERROR && other != ERROR && self.isText(element) && self.isText(other);
            if (element != ERROR && element == other || areTexts) {
                const (x, y) = (self.viewSlice(node, left, false), self.viewSlice(node, right, false));
                if (x != null && y != null) { return element == other ? self.equal(node, x!, y!) : self.equalTexts(node, x!, y!); }
            }
            self.errorAt(node, `cannot compare ${self.describe(left.type)} with ${self.describe(right.type)}${self.numberHint(node, left.type, right.type)}`);
            return nothing(ERROR);
        }
        const kind = self.types.kind(left.type);
        const method = self.findMethod(left.type, EQUALS);
        if (kind == TypeKind.Tuple) {
            const (a, b) = (self.materialize(left, node), self.materialize(right, node));
            const dest = self.temporary(BOOL, node);
            self.emit(Op.Assign, 0, dest, self.integer(BOOL, 1).operand, 0, 0, node);
            for (const i of 0..self.types.get(left.type).count) {
                const type = self.types.argument(left.type, i);
                const x = self.placeValue(self.project(a, Projection.Field, i, 0, type));
                const y = self.placeValue(self.project(b, Projection.Field, i, 0, type));
                const (p, q) = (self.follow(x, node), self.follow(y, node));
                const same = self.equal(node, p, q);
                if (same.type == ERROR) { return same; }
                const operand = self.use(same, node);
                const old = self.frame.body.addOperand(OperandKind.Copy, BOOL, dest as u64);
                self.emit(Op.Binary, Tok.Amp as u32, dest, old, operand, 0, node);
            }
            return self.placeValue(dest);
        }
        if (kind == TypeKind.Array) {
            const (x, y) = (self.sliceOf(left, false, node), self.sliceOf(right, false, node));
            if (x != null && y != null) { return self.equal(node, x!, y!); }
        }
        const direct = kind < TypeKind.Reference || kind == TypeKind.Pointer || kind == TypeKind.ForeignFunction;
        if (!direct && method != null) {
            const other = self.materialize(right, node);
            const reference = self.borrow(other, false, node);
            return self.callWith(node, method!, left, [reference]);
        }
        if (self.isPlainEnum(left.type)) {
            const (a, b) = self.tags(node, left, right);
            return self.compute(Op.Binary, Tok.EqualEqual as u32, BOOL, a, b, 0, node);
        }
        if (!direct) {
            self.lacks(node, left.type, "Equal");
            return nothing(ERROR);
        }
        const a = self.use(left, node);
        const b = self.use(right, node);
        return self.compute(Op.Binary, Tok.EqualEqual as u32, BOOL, a, b, 0, node);
    }

    private function isText(self: &mut Compiler, type: u32): bool {
        const plain = self.types.stripReferences(type);
        return plain == STR || self.viewMethod(plain, AS_STR) != null;
    }

    // Compare lists with different kinds of text, such as `String` and `str`.
    private function equalTexts(self: &mut Compiler, node: u32, left: Value, right: Value): Value {
        const (a, b) = (self.materialize(left, node), self.materialize(right, node));
        const dest = self.local(EMPTY, BOOL, true, node);
        const index = self.local(EMPTY, USIZE, true, node);
        const first = self.use(self.placeValue(self.project(a, Projection.Field, 1, 0, USIZE)), node);
        const second = self.use(self.placeValue(self.project(b, Projection.Field, 1, 0, USIZE)), node);
        const (top, end) = (self.label(), self.label());
        self.emit(Op.Binary, Tok.EqualEqual as u32, dest, first, second, 0, node);
        self.branch(self.use(self.placeValue(dest), node), end, node);
        self.emit(Op.Assign, 0, index, self.integer(USIZE, 0).operand, 0, 0, node);
        self.jump(top, node);
        self.place(top, node);
        const at = self.use(self.placeValue(index), node);
        const isInside = self.compute(Op.Binary, Tok.Less as u32, BOOL, at, first, 0, node);
        self.branch(self.use(isInside, node), end, node);
        const x = self.placeValue(self.project(a, Projection.Index, at, 0, self.elementOf(left.type)));
        const y = self.placeValue(self.project(b, Projection.Index, at, 0, self.elementOf(right.type)));
        const same = self.equal(node, self.follow(x, node), self.follow(y, node));
        if (same.type == ERROR) { return same; }
        self.emit(Op.Assign, 0, dest, self.use(same, node), 0, 0, node);
        self.branch(self.use(self.placeValue(dest), node), end, node);
        self.emit(Op.Binary, Tok.Plus as u32, index, at, self.integer(USIZE, 1).operand, 0, node);
        self.jump(top, node);
        self.place(end, node);
        return self.placeValue(dest);
    }

    // Compare an optional value with a plain one. Null equals no plain value.
    private function equalPayload(self: &mut Compiler, node: u32, optional: Value, other: Value): Value {
        const holder = self.materialize(optional, node);
        const plain = self.placeValue(self.materialize(other, node));
        const dest = self.local(EMPTY, BOOL, true, node);
        self.emit(Op.Assign, 0, dest, self.integer(BOOL, 0).operand, 0, 0, node);
        const end = self.label();
        self.branch(self.isPresent(holder, node), end, node);
        const inner = self.types.argument(optional.type, 0);
        const payload = self.placeValue(self.project(holder, Projection.Payload, 0, 1, inner));
        const same = self.equal(node, self.follow(payload, node), plain);
        if (same.type == ERROR) { return same; }
        self.emit(Op.Assign, 0, dest, self.use(same, node), 0, 0, node);
        self.place(end, node);
        return self.placeValue(dest);
    }

    // Compare optional values of different types, such as a reference to an item
    // with an item. Two that are null are equal.
    private function equalOptions(self: &mut Compiler, node: u32, left: Value, right: Value): Value {
        const (a, b) = (self.materialize(left, node), self.materialize(right, node));
        const dest = self.local(EMPTY, BOOL, true, node);
        const both = self.compute(Op.Binary, Tok.EqualEqual as u32, BOOL, self.isPresent(a, node), self.isPresent(b, node), 0, node);
        self.emit(Op.Assign, 0, dest, self.use(both, node), 0, 0, node);
        const end = self.label();
        self.branch(self.isPresent(a, node), end, node);
        self.branch(self.isPresent(b, node), end, node);
        const first = self.placeValue(self.project(a, Projection.Payload, 0, 1, self.types.argument(left.type, 0)));
        const second = self.placeValue(self.project(b, Projection.Payload, 0, 1, self.types.argument(right.type, 0)));
        const same = self.equal(node, self.follow(first, node), self.follow(second, node));
        if (same.type == ERROR) { return same; }
        self.emit(Op.Assign, 0, dest, self.use(same, node), 0, 0, node);
        self.place(end, node);
        return self.placeValue(dest);
    }

    private function tags(self: &mut Compiler, node: u32, left: Value, right: Value): (u32, u32) {
        const a = self.compute(Op.Tag, 0, I64, self.materialize(left, node), 0, 0, node);
        const b = self.compute(Op.Tag, 0, I64, self.materialize(right, node), 0, 0, node);
        return (self.use(a, node), self.use(b, node));
    }

    private function ordering(self: &mut Compiler, node: u32, n: Node): Value {
        const (first, second) = self.pair(n.a, n.b, ANY);
        const (left, right) = self.sameText(node, first, second);
        if (left.type == ERROR || right.type == ERROR) { return nothing(ERROR); }
        if (left.type == NEVER || right.type == NEVER) { return nothing(NEVER); }
        if (left.type != right.type) {
            self.errorAt(node, `cannot compare ${self.describe(left.type)} with ${self.describe(right.type)}${self.numberHint(node, left.type, right.type)}`);
            return nothing(ERROR);
        }
        const kind = self.types.kind(left.type);
        if (kind >= TypeKind.I8 && kind <= TypeKind.U128 || kind == TypeKind.Pointer) {
            const a = self.use(left, node);
            const b = self.use(right, node);
            return self.compute(Op.Binary, n.c, BOOL, a, b, 0, node);
        }
        const method = self.findMethod(left.type, COMPARE);
        if (method != null) {
            const other = self.materialize(right, node);
            const reference = self.borrow(other, false, node);
            const order = self.callWith(node, method!, left, [reference]);
            const operand = self.use(order, node);
            const zero = self.integer(I32, 0).operand;
            return self.compute(Op.Binary, n.c, BOOL, operand, zero, 0, node);
        }
        if (self.isPlainEnum(left.type)) {
            const (a, b) = self.tags(node, left, right);
            return self.compute(Op.Binary, n.c, BOOL, a, b, 0, node);
        }
        self.lacks(node, left.type, "Ordered");
        return nothing(ERROR);
    }

    private function cast(self: &mut Compiler, node: u32, n: Node): Value {
        const to = self.resolveValue(n.b);
        if (to == ERROR) { return nothing(ERROR); }
        const target = self.types.kind(to);
        const numeric = self.types.isInteger(to) || self.types.isFloat(to);
        const adopts = numeric && self.isLiteral(n.a) && (self.types.isFloat(to) || self.ast.get(n.a).kind != Kind.Float);
        const isCompound = target == TypeKind.Array || target == TypeKind.Tuple || target == TypeKind.Struct
            || target == TypeKind.Enum;
        const raw = self.raw(n.a, adopts || isCompound ? to : ANY);
        if (raw.type == to || raw.type == ERROR || raw.type == NEVER) { return raw; }
        if (target == TypeKind.Pointer) {
            const kind = self.types.kind(raw.type);
            if (kind == TypeKind.Reference || kind == TypeKind.Pointer) {
                if (kind == TypeKind.Reference && self.types.isMutable(to) && !self.types.isMutable(raw.type)) {
                    self.errorAt(node, "a shared reference cannot become a mutable pointer");
                }
                return self.retype(raw, to, node);
            }
        }
        const value = self.follow(raw, n.a);
        const from = self.types.kind(value.type);
        if (from == TypeKind.Enum && self.isPlainEnum(value.type) && self.types.isInteger(to)) {
            const place = self.materialize(value, n.a);
            const tag = self.compute(Op.Tag, 0, I64, place, 0, 0, node);
            const operand = self.use(tag, node);
            return self.compute(Op.Cast, 0, to, operand, 0, 0, node);
        }
        const isNumber = self.types.isInteger(value.type) || self.types.isFloat(value.type);
        const isAddress = from == TypeKind.Pointer || from == TypeKind.ForeignFunction;
        const allowed = numeric && isNumber
            || self.types.isInteger(to) && value.type == BOOL
            || self.types.isInteger(to) && isAddress
            || target == TypeKind.Pointer && self.types.isInteger(value.type)
            || target == TypeKind.ForeignFunction && self.types.isInteger(value.type);
        if (!allowed) {
            const hint = value.type == BOOL && self.types.isFloat(to) ? ", write 'condition ? 1.0 : 0.0'" : "";
            self.errorAt(node, `cannot cast ${self.describe(value.type)} to ${self.describe(to)}${hint}`);
            if (!hint.isEmpty()) {
                const at = self.ast.get(node);
                self.sources.suggest(at.start, at.start, at.end, `(${self.sourceText(n.a)} ? 1.0 : 0.0)`);
            }
            return nothing(ERROR);
        }
        if (target == TypeKind.ForeignFunction) { self.requireUnsafe(node, "making a function from an address"); }
        return self.convert(node, value, to);
    }

    // Convert between numeric types with a check.
    private function convert(self: &mut Compiler, node: u32, value: Value, to: u32): Value {
        if (value.type == to) { return value; }
        const operand = self.use(value, node);
        const known = self.frame.body.operand(operand);
        if (known.kind == OperandKind.Integer && self.types.isInteger(to)) {
            const negative = self.types.isSigned(value.type) && known.value >> 63 == 1;
            const size = negative ? wrappingSub<u64>(0, known.value) : known.value;
            if (self.fits(size, negative, to)) { return self.integer(to, known.value); }
            self.errorAt(node, `the value does not fit into ${self.describe(to)}`);
            return nothing(ERROR);
        }
        return self.compute(Op.Cast, 0, to, operand, 0, 0, node);
    }

    // Places

    // Lower an expression that names a place. An exclusive place is about to
    // be changed, which selects `atMut` for indexing.
    function placeOf(self: &mut Compiler, node: u32, exclusive: bool, want: u32): Value {
        const n = self.ast.get(node);
        match (n.kind) {
            Deref => {
                const raw = self.placeOf(n.a, exclusive, ANY);
                const kind = self.types.kind(raw.type);
                if (raw.type == ERROR || raw.type == NEVER) { return raw; }
                if (kind != TypeKind.Reference && kind != TypeKind.Pointer) {
                    const lent = self.lend(node, raw, exclusive);
                    if (lent != null) { return lent!.type == ERROR ? lent! : self.dereference(lent!, node); }
                    const isNumber = self.types.isInteger(raw.type) || self.types.isFloat(raw.type);
                    const isPower = isNumber && self.sources.textOf(n.start - 1, n.start) == "*";
                    const hint = isPower ? ", call 'pow' for a power" : ", it is a value already, remove the '*'";
                    self.errorAt(node, `cannot dereference ${self.describe(raw.type)}${hint}`);
                    if (!isPower) { self.sources.suggest(n.start, n.start, n.start + 1, String.new()); }
                    return nothing(ERROR);
                }
                if (kind == TypeKind.Pointer) { self.requireUnsafe(node, "dereferencing a pointer"); }
                return self.dereference(raw, node);
            },
            Member => { return self.member(node, n, exclusive, want); },
            Index => { return self.index(node, n, exclusive); },
            Unwrap => {
                const before = self.takeInside(n.a, want, 0);
                const raw = self.placeOf(n.a, exclusive, ANY);
                self.inside = before;
                const value = self.follow(raw, n.a);
                if (value.type == ERROR || value.type == NEVER) { return value; }
                self.checkNarrowed(node, n.a, value.type);
                if (self.isDeclared(value.type, RESULT)) { return self.unwrapResult(value, node); }
                if (!self.isOption(value.type)) {
                    // A null check may already have narrowed the name.
                    if (self.ast.get(n.a).kind == Kind.Name || self.isNarrowedPath(n.a)) { return raw; }
                    self.errorAt(node, `operator '!' needs an optional value, found ${self.describe(value.type)}`);
                    return nothing(ERROR);
                }
                const place = self.materialize(value, node);
                const present = self.isPresent(place, node);
                const message = self.symbols.add("value is null");
                self.emit(Op.TrapUnless, 0, 0, present, message, 0, node);
                const inner = self.types.argument(value.type, 0);
                return self.placeValue(self.project(place, Projection.Payload, 0, 1, inner));
            },
            _ => { return self.raw(node, want); },
        }
    }

    // After a null check, `x!` does nothing for most types. If there is a Result
    // or another optional value inside, it unwraps that, which is easy to miss.
    private function checkNarrowed(self: &mut Compiler, node: u32, operand: u32, type: u32): void {
        const target = self.ast.get(operand);
        if (target.kind != Kind.Name || !self.modules[self.frame.module].root || !self.isNarrowed(target.a)) { return; }
        const isResult = self.isDeclared(type, RESULT);
        if (!isResult && !self.isOption(type)) { return; }
        const at = self.ast.get(node);
        // A generic function is translated once for each set of types.
        for (const known of &self.findings) { if (known.start == at.start && known.end == at.end) { return; } }
        const inside = isResult ? "Result" : "optional value";
        const message = `'${self.text(target.a)}' is not null here, so '!' unwraps the ${inside} inside and can panic`;
        self.findings.push(Finding { start: at.start, end: at.end, message: message });
    }

    // Whether the innermost binding of a name comes from a null check.
    private function isNarrowed(self: &Compiler, name: u32): bool {
        let depth = self.outer.length;
        while (true) {
            const frame = depth == self.outer.length ? &self.frame : &self.outer[depth];
            for (const i of (0..frame.bindings.length).reverse()) {
                if (frame.bindings[i].name == name) { return frame.bindings[i].narrowed; }
            }
            if (!frame.isClosure || depth == 0) { return false; }
            depth -= 1;
        }
        return false;
    }

    // The value of a Result, or a panic that shows the error if it can be printed.
    private function unwrapResult(self: &mut Compiler, value: Value, node: u32): Value {
        const place = self.materialize(value, node);
        const present = self.isPresent(place, node);
        const (good, bad) = (self.label(), self.label());
        // Err follows Ok, so its tag is not zero.
        self.branch(present, good, node);
        self.jump(bad, node);
        self.place(bad, node);
        const report = self.findMethod(value.type, FAIL);
        if (report != null) {
            const message = self.callMethod(node, report!, self.placeValue(place));
            const text = self.use(self.textOf(message, node)!, node);
            self.emit(Op.Intrinsic, 0, 0, self.symbols.add("panic"), self.frame.body.addList([text]), 0, node);
            self.emit(Op.Unreachable, 0, 0, 0, 0, 0, node);
        } else {
            self.emit(Op.Trap, 0, 0, self.symbols.add("unexpected error"), 0, 0, node);
        }
        self.frame.live = false;
        self.place(good, node);
        const inner = self.types.argument(value.type, 0);
        if (inner == VOID) { return nothing(VOID); }
        return self.placeValue(self.project(place, Projection.Payload, 0, 0, inner));
    }

    // Whether a place expression goes through an index that has a mutable form.
    function hasIndex(self: &Compiler, node: u32): bool {
        const n = self.ast.get(node);
        return match (n.kind) {
            Index => true,
            Member | Unwrap | Deref => self.hasIndex(n.a),
            _ => false,
        };
    }

    // The type or module a name refers to when it is not a value.
    function staticType(self: &mut Compiler, node: u32, want: u32): u32 | null {
        const n = self.ast.get(node);
        if (n.kind == Kind.TypeValue) { return self.resolve(n.a); }
        let entity = n.kind == Kind.Name ? self.lookup(n.a) : null;
        if (n.kind == Kind.Name) {
            if (self.findBinding(n.a) != null) { return null; }
            const bound = self.frame.env.get(n.a);
            if (bound != null) { return self.types.kind(bound!) == TypeKind.Number ? null : bound; }
            if (entity == null) { return self.primitiveNamed(n.a); }
        } else if (n.kind == Kind.Member) {
            const space = self.moduleNamed(n.a);
            if (space == null) { return null; }
            entity = self.exported(space!, n.b);
        }
        if (entity == null || entity!.kind != EntityKind.Type) { return null; }
        const declaration = self.ast.get(entity!.id);
        if (declaration.b == 0) { return self.apply(node, entity!.id, []); }
        if (want != ANY) {
            const ty = self.types.get(want);
            const nominal = ty.kind == TypeKind.Struct || ty.kind == TypeKind.Enum;
            if (nominal && ty.data == entity!.id) { return want; }
            if (self.isOption(want)) { return self.staticType(node, self.types.argument(want, 0)); }
        }
        // Leave the arguments open for inference from the call.
        return ERROR;
    }

    function moduleNamed(self: &mut Compiler, node: u32): u32 | null {
        const n = self.ast.get(node);
        if (n.kind != Kind.Name || self.findBinding(n.a) != null) { return null; }
        const entity = self.lookup(n.a);
        return entity != null && entity!.kind == EntityKind.Module ? Some(entity!.id) : null;
    }

    private function member(self: &mut Compiler, node: u32, n: Node, exclusive: bool, want: u32): Value {
        const space = self.moduleNamed(n.a);
        if (space != null) {
            const entity = self.exported(space!, n.b);
            if (entity != null && entity!.kind == EntityKind.Global) { return self.global(entity!.id, node); }
            if (entity != null && entity!.kind == EntityKind.Function) {
                return self.functionValue(node, entity!.id, want);
            }
            if (self.isProbe(n.b)) {
                self.notice(Import, ANY, 0);
                self.probe.module = space!;
            }
            const module = self.text(self.ast.get(n.a).a);
            self.errorAt(node, `module '${module}' does not export a value named '${self.text(n.b)}'`);
            return nothing(ERROR);
        }
        const owner = self.staticType(n.a, want);
        if (owner != null) {
            if (owner! == ERROR) {
                self.errorAt(node, "the type arguments cannot be inferred here");
                return nothing(ERROR);
            }
            if (self.types.isInteger(owner!) || self.types.isFloat(owner!)) { return self.numberLimit(node, owner!, n.b); }
            return self.construct(node, owner!, n.b, 0);
        }
        const base = self.placeOf(n.a, exclusive, ANY);
        const value = self.field(node, base, n.b, exclusive);
        if (!self.isNarrowedPath(node) || !self.isOption(value.type)) { return value; }
        const place = self.materialize(value, node);
        return self.placeValue(self.project(place, Projection.Payload, 0, 1, self.types.argument(value.type, 0)));
    }

    // The largest and the smallest number of a type, `i32.MAX` and `i32.MIN`.
    private function numberLimit(self: &mut Compiler, node: u32, type: u32, name: u32): Value {
        if (self.isProbe(name)) {
            self.notice(Function, type, 0);
            return nothing(ERROR);
        }
        const word = self.text(name).toString();
        if (word != "MAX" && word != "MIN") {
            self.errorAt(node, `${self.describe(type)} has no constant '${word}', it has 'MAX' and 'MIN'`);
            return nothing(ERROR);
        }
        const symbol = self.symbols.add(word == "MAX" ? "maxValue" : "minValue");
        const types = self.frame.body.addList([type]);
        return self.compute(Op.Intrinsic, 0, type, symbol, self.frame.body.addList([]), types, node);
    }

    // A field of a struct, tuple, slice, string, or array.
    function field(self: &mut Compiler, node: u32, base: Value, name: u32, exclusive: bool): Value {
        let value = self.follow(base, node);
        while (self.types.kind(value.type) == TypeKind.Pointer) {
            self.requireUnsafe(node, "dereferencing a pointer");
            value = self.dereference(value, node);
        }
        if (value.type == ERROR || value.type == NEVER) { return value; }
        const ty = self.types.get(value.type);
        const view = ty.kind == TypeKind.Slice || ty.kind == TypeKind.Str;
        if (name == LENGTH && ty.kind == TypeKind.Array) { return self.integer(USIZE, ty.data as u64); }
        if (view && (name == LENGTH || name == POINTER)) {
            const place = self.materialize(value, node);
            if (name == LENGTH) { return self.placeValue(self.project(place, Projection.Field, 1, 0, USIZE)); }
            const element = ty.kind == TypeKind.Str ? U8 : self.types.argument(value.type, 0);
            const type = self.types.pointer(element, ty.data == 1);
            return self.placeValue(self.project(place, Projection.Field, 0, 0, type));
        }
        if (ty.kind == TypeKind.Tuple) {
            const index = self.text(name).parseU64();
            if (index != null && index! < ty.count as u64) {
                const at = index! as u32;
                const place = self.materialize(value, node);
                return self.placeValue(self.project(place, Projection.Field, at, 0, self.types.argument(value.type, at)));
            }
        }
        if (ty.kind == TypeKind.Struct) {
            const info = self.findField(value.type, name);
            const isHidden = info != null && (info!.flags & PRIVATE) != 0 && self.owner(ty.data) != self.frame.module;
            if (info == null || isHidden) {
                const lent = self.lend(node, value, exclusive);
                if (lent != null) { return self.field(node, lent!, name, exclusive); }
            }
            if (info != null) {
                self.observe(node, name, info!.type, self.ast.item(self.ast.get(ty.data).c, info!.index));
                if (isHidden) { self.errorAt(node, `field '${self.text(name)}' is private`); }
                if (self.isUnion(value.type)) { self.requireUnsafe(node, "using a field of a union"); }
                const place = self.materialize(value, node);
                return self.placeValue(self.project(place, Projection.Field, info!.index, 0, info!.type));
            }
        }
        self.unknownField(node, value.type, name);
        return nothing(ERROR);
    }

    private function index(self: &mut Compiler, node: u32, n: Node, exclusive: bool): Value {
        if (self.ast.get(n.b).kind == Kind.Range) { return self.sliceRange(node, n, exclusive); }
        const raw = self.placeOf(n.a, exclusive, ANY);
        let base = self.follow(raw, n.a);
        while (self.findMethod(base.type, AT) == null) {
            const lent = self.lend(n.a, base, exclusive);
            if (lent == null) { break; }
            base = self.follow(lent!, n.a);
        }
        if (base.type == ERROR || base.type == NEVER) { return base; }
        const outer = self.types.kind(base.type);
        // The index can use a container before it is borrowed for a change.
        let early: Value | null = null;
        if (exclusive && outer == TypeKind.Struct && self.findMethod(base.type, AS_MUT_SLICE) != null) {
            const position = self.expr(n.b, USIZE);
            if (position.type == ERROR) { return position; }
            early = self.placeValue(self.operandPlace(self.hold(position, true, n.b), n.b));
        }
        if (outer == TypeKind.Struct || outer == TypeKind.Enum) {
            // Containers that are slices underneath report failures here
            // instead of inside of their methods.
            const view = self.viewSlice(node, base, exclusive);
            const mutable = exclusive ? self.findMethod(base.type, AT_MUT) : null;
            const method = view != null ? null : mutable != null ? mutable : self.findMethod(base.type, AT);
            if (view != null) { base = view!; }
            if (method != null) {
                const found = self.invoke(node, method!, Some(base), [n.b], [], ANY);
                return self.follow(found, node);
            }
            const text = view != null ? null : self.textOf(base, n.a);
            if (text != null) { base = text!; }
        }
        const kind = self.types.kind(base.type);
        const isView = kind == TypeKind.Slice || base.type == STR;
        if (!isView && kind != TypeKind.Array && kind != TypeKind.Pointer) {
            self.errorAt(node, `${self.describe(base.type)} cannot be indexed`);
            return nothing(ERROR);
        }
        const place = self.materialize(base, n.a);
        const element = base.type == STR ? U8 : self.types.argument(base.type, 0);
        const position = early ?? self.expr(n.b, USIZE);
        if (position.type == ERROR) { return position; }
        const at = self.hold(position, true, n.b);
        if (kind == TypeKind.Pointer) {
            self.requireUnsafe(node, "indexing a pointer");
        } else {
            const length = isView
                ? self.use(self.placeValue(self.project(place, Projection.Field, 1, 0, USIZE)), node)
                : self.integer(USIZE, self.types.get(base.type).data as u64).operand;
            self.emit(Op.CheckIndex, 0, 0, at, length, 0, node);
        }
        return self.placeValue(self.project(place, Projection.Index, at, 0, element));
    }

    // `base[start..end]` on arrays, slices, containers, and strings.
    private function sliceRange(self: &mut Compiler, node: u32, n: Node, exclusive: bool): Value {
        const range = self.ast.get(n.b);
        let raw = self.placeOf(n.a, exclusive, ANY);
        while (self.heldBy(self.types.stripReferences(raw.type)) != ERROR) { raw = self.lend(n.a, raw, exclusive)!; }
        if (raw.type == ERROR || raw.type == NEVER) { return raw; }
        let whole = raw;
        const kind = self.types.kind(raw.type);
        let bounds: [Value | null; 2] = [null, null];
        if (exclusive && kind == TypeKind.Struct) {
            // As with an index, they can use the container.
            for (const i of 0..2) {
                const bound = i == 0 ? range.a : range.b;
                if (bound == 0) { continue; }
                const value = self.expr(bound, USIZE);
                if (value.type == ERROR) { return value; }
                bounds[i] = self.placeValue(self.operandPlace(self.hold(value, true, bound), bound));
            }
        }
        if (exclusive && kind != TypeKind.Reference && kind != TypeKind.Slice) {
            const place = self.materialize(raw, n.a);
            if (!self.requireMutable(place, node)) { return nothing(ERROR); }
            whole = self.borrow(place, true, node);
        }
        let base = self.sliceOf(whole, exclusive, n.a);
        if (base == null) { base = self.textOf(whole, n.a); }
        if (base == null) {
            self.errorAt(node, `${self.describe(raw.type)} cannot be sliced`);
            return nothing(ERROR);
        }
        const place = self.materialize(base!, n.a);
        const start = range.a == 0 ? self.integer(USIZE, 0) : bounds[0] ?? self.expr(range.a, USIZE);
        const from = self.hold(start, range.b != 0, node);
        let end = range.b == 0
            ? self.placeValue(self.project(place, Projection.Field, 1, 0, USIZE))
            : bounds[1] ?? self.expr(range.b, USIZE);
        if (range.c == 1) { end = self.arithmetic(node, Tok.Plus as u32, end, self.integer(USIZE, 1)); }
        const to = self.use(end, node);
        const source = self.use(self.placeValue(place), node);
        return self.compute(Op.Slice, 0, base!.type, source, from, to, node);
    }

    // Compound values

    // A range outside of loops and indexes is an iterator.
    private function range(self: &mut Compiler, node: u32, n: Node, want: u32): Value {
        if (n.a == 0 || n.b == 0) {
            self.errorAt(node, "a range outside of an index needs a start and an end");
            return nothing(ERROR);
        }
        const declaration = self.preludeType(RANGE);
        const inner = self.hintOf(want, TypeKind.Struct);
        const known = inner != ANY && self.types.get(inner).data == declaration;
        const (first, last) = self.pair(n.a, n.b, known ? self.types.argument(inner, 0) : ANY);
        if (first.type == ERROR || last.type == ERROR) { return nothing(ERROR); }
        if (first.type != last.type || !self.types.isInteger(first.type)) {
            const types = `${self.describe(first.type)} and ${self.describe(last.type)}`;
            self.errorAt(node, `a range needs two integers of one type, found ${types}`);
            return nothing(ERROR);
        }
        const type = self.types.add(TypeKind.Struct, declaration, [first.type]);
        const start = self.hold(first, true, node);
        const fields = [start, self.use(last, node), self.integer(BOOL, n.c as u64).operand];
        return self.compute(Op.Aggregate, 0, type, self.frame.body.addList(fields), 0, 0, node);
    }

    private function structLiteral(self: &mut Compiler, node: u32, n: Node, want: u32): Value {
        const type = self.literalType(node, n, want);
        if (type == ERROR) { return nothing(ERROR); }
        if (self.types.kind(type) != TypeKind.Struct) {
            self.errorAt(node, `${self.describe(type)} is not a struct`);
            return nothing(ERROR);
        }
        const count = self.fieldCount(type);
        const foreign = self.owner(self.types.get(type).data) != self.frame.module;
        let operands = Vector<u32>.new();
        operands.resize(count as usize, 0);
        const given = self.ast.count(n.b);
        if (n.c != 0 && !self.takeFields(node, n, type, foreign, &mut operands)) { return nothing(ERROR); }
        let seen = Vector<u32>.new();
        for (const i of 0..given) {
            const id = self.ast.item(n.b, i);
            const init = self.ast.get(id);
            const field = self.findField(type, init.a);
            if (self.isProbe(init.a)) {
                self.notice(Field, type, 0);
                for (const other of self.ast.itemsOf(n.b)) { self.probe.taken.push(self.ast.get(other).a); }
                continue;
            }
            if (field == null) {
                self.errorAt(id, `${self.describe(type)} has no field '${self.text(init.a)}'`);
                continue;
            }
            self.observeName(id, init.a, 0, self.ast.item(self.ast.get(self.types.get(type).data).c, field!.index));
            if (foreign && (field!.flags & PRIVATE) != 0) {
                self.errorAt(id, `field '${self.text(init.a)}' is private`);
            }
            if (seen.contains(&field!.index)) {
                self.errorAt(id, `field '${self.text(init.a)}' is set more than once`);
            }
            seen.push(field!.index);
            // A field whose type has a mistake would only cause more messages.
            const value = field!.type == ERROR ? nothing(ERROR) : self.expr(init.b, field!.type);
            operands[field!.index as usize] = self.hold(value, i + 1 < given, init.b);
        }
        if (self.isUnion(type)) {
            if (given != 1) {
                self.errorAt(node, "a union value sets exactly one field");
                return nothing(ERROR);
            }
            const index = self.findField(type, self.ast.get(self.ast.item(n.b, 0)).a);
            if (index == null) { return nothing(ERROR); }
            const list = self.frame.body.addList([operands[index!.index as usize]]);
            return self.compute(Op.Aggregate, UNION, type, list, index!.index, 0, node);
        }
        let (missing, isClosed) = (String.new(), false);
        const fields = self.ast.get(self.types.get(type).data).c;
        for (const i of 0..count) {
            if (operands[i as usize] != 0) { continue; }
            const field = self.ast.get(self.ast.item(fields, i));
            if (field.d != 0) {
                const value = self.defaultValue(field.b, field.d, self.owner(self.types.get(type).data), &self.typeEnv(type));
                if (value.type == ERROR || value.type == NEVER) { return value; }
                operands[i as usize] = self.hold(value, i + 1 < count, node);
                continue;
            }
            if (missing.length > 0) { missing.push(", "); }
            missing.push(self.text(field.a));
            isClosed = isClosed || (field.c & PRIVATE) != 0 && self.owner(self.types.get(type).data) != self.frame.module;
        }
        if (isClosed && self.findMethod(type, NEW) != null) {
            const name = self.text(self.ast.get(self.types.get(type).data).a).toString();
            self.errorAt(node, `the fields of '${name}' are private, call '${name}.new(...)'`);
            return nothing(ERROR);
        }
        if (missing.length > 0) {
            self.errorAt(node, `missing fields: ${missing}`);
            return nothing(ERROR);
        }
        return self.compute(Op.Aggregate, 0, type, self.frame.body.addList(&operands), 0, 0, node);
    }

    // Take the fields that a literal does not name out of the value after
    // `...`, before the literal computes the others.
    private function takeFields(self: &mut Compiler, node: u32, n: Node, type: u32, foreign: bool, operands: &mut Vector<u32>): bool {
        const raw = self.raw(n.c, type);
        if (raw.type == ERROR || raw.type == NEVER) { return false; }
        const base = self.follow(raw, n.c);
        if (base.type != type) {
            self.errorAt(n.c, `expected ${self.describe(type)}, found ${self.describe(base.type)}`);
            return false;
        }
        if (self.isUnion(type)) {
            self.errorAt(n.c, "a union value sets exactly one field");
            return false;
        }
        const place = self.materialize(base, n.c);
        const fields = self.ast.get(self.types.get(type).data).c;
        for (const i of 0..self.fieldCount(type)) {
            const field = self.ast.get(self.ast.item(fields, i));
            if ((0..self.ast.count(n.b)).some((at) => self.ast.get(self.ast.item(n.b, at)).a == field.a)) { continue; }
            if (foreign && (field.c & PRIVATE) != 0) {
                self.errorAt(node, `field '${self.text(field.a)}' is private`);
                return false;
            }
            const part = self.placeValue(self.project(place, Projection.Field, i, 0, self.fieldType(type, i)));
            operands[i as usize] = self.hold(part, true, n.c);
        }
        return true;
    }

    private function literalType(self: &mut Compiler, node: u32, n: Node, want: u32): u32 {
        if (n.a == 0) {
            const wanted = want == ANY ? ANY : self.types.stripReferences(self.hint(want));
            if (wanted != ANY && self.types.kind(wanted) == TypeKind.Struct) { return wanted; }
            const base = n.c == 0 ? ERROR : self.types.stripReferences(self.typeOf(n.c, ANY));
            if (base != ERROR && self.types.kind(base) == TypeKind.Struct) { return base; }
            const isOther = wanted != ANY && wanted != ERROR && !self.types.isOpen(wanted);
            self.errorAt(node, isOther ? `expected ${self.describe(want)}, found the fields of a struct` : "the type of this struct is not known here, write it before the '{'".toString());
            return ERROR;
        }
        const head = self.ast.get(n.a);
        const declaration = self.namedEntity(head);
        if (declaration == null || head.c != 0) { return self.resolve(n.a); }
        const params = self.ast.get(declaration!).b;
        if (params == 0) { return self.resolve(n.a); }
        const inner = self.hint(want);
        const ty = self.types.get(inner);
        if (ty.kind == TypeKind.Struct && ty.data == declaration!) { return inner; }
        if (n.c != 0) {
            const base = self.types.stripReferences(self.typeOf(n.c, ANY));
            if (self.types.kind(base) == TypeKind.Struct && self.types.get(base).data == declaration!) { return base; }
        }
        // Infer the arguments from the field values.
        let env = Env.new();
        for (const i of 0..self.ast.count(n.b)) {
            const init = self.ast.get(self.ast.item(n.b, i));
            const fields = self.ast.get(declaration!).c;
            for (const f of 0..self.ast.count(fields)) {
                const field = self.ast.get(self.ast.item(fields, f));
                if (field.a != init.a) { continue; }
                const type = self.typeOf(init.b, ANY);
                const saved = self.enter(self.owner(declaration!), env.clone());
                self.unify(field.b, type, params, &mut env);
                self.leave(saved);
            }
        }
        self.useDefaults(params, self.owner(declaration!), &mut env);
        let items = Vector<u32>.new();
        for (const i of 0..self.ast.count(params)) {
            const bound = env.get(self.ast.get(self.ast.item(params, i)).a) ?? self.laterType(node, i);
            if (bound == null) {
                self.errorAt(node, "the type arguments of this literal cannot be inferred");
                return ERROR;
            }
            items.push(bound!);
        }
        return self.apply(node, declaration!, &items);
    }

    private function array(self: &mut Compiler, node: u32, n: Node, want: u32): Value {
        const inner = self.hint(want);
        const kind = self.types.kind(inner);
        const count = self.ast.count(n.a);
        let element = kind == TypeKind.Array || kind == TypeKind.Slice ? self.types.argument(inner, 0) : ANY;
        if (kind == TypeKind.Open) { element = self.laterType(node, PART) ?? ANY; }
        if (kind == TypeKind.Struct) { element = self.elementOf(inner); }
        if (element == ERROR) { element = ANY; }
        if (element == ANY) {
            // Literals adopt the type of the first other element.
            for (const i of 0..count) {
                const item = self.ast.item(n.a, i);
                if (i > 0 && !self.isLiteral(item) && self.isLiteral(self.ast.item(n.a, 0))) {
                    element = self.typeOf(item, ANY);
                    break;
                }
            }
        }
        if (count == 0 && kind == TypeKind.Slice) {
            // An empty slice borrows nothing.
            return self.constant(OperandKind.Zero, inner, 0);
        }
        if (!self.frame.trial && kind == TypeKind.Slice && !self.types.isMutable(inner) && self.isConstantList(n, element == STR)) {
            // Slices of literals live as long as the program.
            const type = self.types.add(TypeKind.Array, count, [element]);
            const instance = self.comptimeInstance(node, self.frame.env.clone(), self.frame.module, type);
            if (instance == null) { return nothing(ERROR); }
            const constant = Constant { type: type, instance: instance, inlined: self.frame.body.operand(0) };
            return self.constantValue(constant, 0, node);
        }
        let operands = Vector<u32>.new();
        for (const i of 0..count) {
            const item = self.ast.item(n.a, i);
            const value = element == ANY ? self.startValue(item) : self.expr(item, element);
            if (!self.requireValue(item, value.type)) { return nothing(ERROR); }
            if (element == ANY) { element = value.type; }
            operands.push(self.hold(value, i + 1 < count, item));
        }
        if (element == ANY) {
            if (!self.isUnknown(want)) {
                self.errorAt(node, `the element type of an empty array cannot be inferred here${count == 0 ? ", a list that grows starts with 'Vector.new()'" : ""}`);
                if (count == 0) { self.sources.suggest(n.start, n.start, n.end, `Vector.new()`); }
            }
            return nothing(ERROR);
        }
        const type = self.types.add(TypeKind.Array, count, [element]);
        return self.compute(Op.Aggregate, 0, type, self.frame.body.addList(&operands), 0, 0, node);
    }

    // Whether every item of an array is a number, bool, text, or a tuple or
    // struct of them. Templates count only where plain texts are wanted.
    private function isConstantList(self: &Compiler, n: Node, isText: bool): bool {
        for (const i of 0..self.ast.count(n.a)) {
            const item = self.ast.get(self.ast.item(n.a, i));
            if (isText && item.kind == Kind.Template && self.ast.count(item.a) == 1) { continue; }
            if (!self.isConstantItem(item)) { return false; }
        }
        return true;
    }

    private function isConstantItem(self: &Compiler, item: Node): bool {
        return match (item.kind) {
            Int | Float | Str | Bool => true,
            Unary => item.b == Tok.Minus as u32 && self.isConstantItem(self.ast.get(item.a)),
            Tuple => (0..self.ast.count(item.a)).every((i) => self.isConstantItem(self.ast.get(self.ast.item(item.a, i)))),
            StructLiteral => item.c == 0 && (0..self.ast.count(item.b)).every((i) => self.isConstantItem(self.ast.get(self.ast.get(self.ast.item(item.b, i)).b))),
            Array => self.isConstantList(item, false),
            Borrow => item.b == 0 && self.ast.get(item.a).kind == Kind.Array && self.isConstantItem(self.ast.get(item.a)),
            _ => false,
        };
    }

    // Declare a value that several branches assign. Its type may be fixed later.
    function joined(self: &mut Compiler, type: u32, node: u32): u32 {
        return self.local(EMPTY, type, true, node);
    }

    function setType(self: &mut Compiler, place: u32, type: u32): void {
        const local = self.frame.body.place(place).local as usize;
        const needsDrop = self.needsDrop(type);
        if (needsDrop) { self.requireDrop(type); }
        self.frame.body.places[place as usize].type = type;
        self.frame.body.locals[local].type = type;
        self.frame.body.locals[local].needsDrop = needsDrop;
    }

    // Lower one branch of a conditional value. Returns its type.
    function branchValue(self: &mut Compiler, node: u32, dest: u32, type: u32): u32 {
        const mark = self.frame.cleanups.length;
        const value = type == ANY ? self.startValue(node) : self.expr(node, type);
        let result = type;
        if (value.type != NEVER && value.type != ERROR) {
            if (type == ANY) {
                result = value.type;
                if (result != VOID) { self.setType(dest, result); }
            }
            if (result != VOID) {
                const operand = self.use(value, node);
                self.initialize(dest, operand, node);
            }
        }
        // Temporaries live on while the result can borrow from them.
        if (result == ANY || !self.holdsBorrow(result)) { self.closeScope(mark, node); }
        return result;
    }

    function joinedValue(self: &mut Compiler, dest: u32, type: u32): Value {
        if (type == ANY) { return nothing(NEVER); }
        if (type == VOID) { return nothing(VOID); }
        self.schedule(dest);
        return self.placeValue(dest);
    }

    // Whether a branch is `null`, maybe in braces.
    function isNull(self: &Compiler, node: u32): bool {
        const n = self.ast.get(node);
        return n.kind == Kind.Null || n.kind == Kind.Block && n.b != 0 && self.isNull(n.b);
    }

    // The optional form of a type that some branches have while others are
    // null. Pointers can be null anyway.
    function orNull(self: &mut Compiler, type: u32): u32 {
        const unclear = type == ERROR || type == NEVER || type == VOID || type == NULL || self.types.kind(type) == TypeKind.Pointer;
        return unclear ? ANY : self.isOption(type) ? type : self.optionOf(type);
    }

    private function ternary(self: &mut Compiler, node: u32, n: Node, want: u32): Value {
        const named = self.bindsNames(n.a);
        const start = self.snapshot();
        const matches = self.frame.matches.length;
        const condition = named ? 0 : self.condition(n.a);
        let known = want == ANY || self.types.kind(want) == TypeKind.Pointer ? ANY : want;
        if (want == ANY && self.isNull(n.b) != self.isNull(n.c)) {
            // Only one branch tells what the value is when it is not null.
            const holds = self.isNull(n.c);
            const state = self.snapshot();
            const names = self.frame.bindings.length;
            if (named) { self.decide(n.a, holds, self.label()); }
            self.narrow(n.a, holds);
            known = self.orNull(self.typeOf(holds ? n.b : n.c, ANY));
            self.rollback(state);
            self.frame.bindings.truncate(names);
        }
        // A literal branch adopts the type of the other branch.
        const swap = known == ANY && self.isLiteral(n.b) && !self.isLiteral(n.c);
        const dest = self.joined(known, node);
        const other = self.label();
        const end = self.label();
        const names = self.frame.bindings.length;
        const first = swap ? n.c : n.b;
        const second = swap ? n.b : n.c;
        if (named) {
            self.decide(n.a, !swap, other);
        } else if (swap) {
            const inside = self.label();
            self.branch(condition, inside, node);
            self.jump(other, node);
            self.place(inside, node);
        } else {
            self.branch(condition, other, node);
        }
        self.narrow(n.a, !swap);
        if (known == ANY && self.frame.bindings.length > names) {
            // The null check may have hidden that the result is optional.
            const inner = self.typeOf(first, ANY);
            const all = self.frame.bindings.length;
            const saved = Vector<Binding>.from(self.frame.bindings[names..]);
            self.frame.bindings.truncate(names);
            const state = self.snapshot();
            self.narrow(n.a, swap);
            const outer = self.typeOf(second, inner);
            self.rollback(state);
            self.frame.bindings.truncate(names);
            self.frame.bindings.append(&saved);
            assert(self.frame.bindings.length == all, "bindings changed");
            if (outer != ANY && self.isOption(outer) && self.types.argument(outer, 0) == inner) {
                known = outer;
                self.setType(dest, known);
            }
        }
        let type = self.branchValue(first, dest, known);
        if (type == NULL) {
            self.errorAt(first, "the type of 'null' cannot be inferred here");
            type = ERROR;
        }
        self.frame.bindings.truncate(names);
        self.jump(end, node);
        self.place(other, node);
        self.narrow(n.a, swap);
        if (known == ANY && type != ANY && type != VOID && type != ERROR) {
            const plain = self.readFallback(second, type, ANY);
            if (plain != type) {
                // The first branch is a reference to what the second one is.
                self.rollback(start);
                self.frame.bindings.truncate(names);
                self.frame.matches.truncate(matches);
                return self.ternary(node, n, plain);
            }
        }
        type = self.branchValue(second, dest, type);
        self.frame.bindings.truncate(names);
        self.jump(end, node);
        self.place(end, node);
        return self.joinedValue(dest, type);
    }

    // `value?` returns early with null or the error.
    function propagate(self: &mut Compiler, node: u32, item: u32, raw: Value): Value {
        if (raw.type == ERROR || raw.type == NEVER) { return raw; }
        const value = self.follow(raw, item);
        const optional = self.isOption(value.type);
        if (!optional && !self.isDeclared(value.type, RESULT)) {
            const hint = self.isFuture(value.type) ? ", write 'await' before it" : value.type == VOID ? "" : ", it cannot fail, remove the '?'";
            self.errorAt(node, `operator '?' needs an optional value or a Result, found ${self.describe(value.type)}${hint}`);
            return nothing(ERROR);
        }
        if (self.frame.deferDepth > 0) {
            self.errorAt(node, "'?' cannot leave a deferred statement");
            return nothing(ERROR);
        }
        const result = self.returnType();
        const matches = optional ? self.isOption(result) : self.isDeclared(result, RESULT);
        if (!matches) {
            const kind = optional ? "an optional value" : "a Result";
            // `user?.name` skips the rest in TypeScript, but leaves the function here.
            const isChain = optional && self.sources.textFrom(self.ast.get(node).end).startsWith(".");
            const hint = isChain ? ", write 'value.map((it) => it.name)' to go on with what is there" : "";
            if (result != ERROR) { self.errorAt(node, `operator '?' requires a function that returns ${kind}${hint}`); }
            return nothing(ERROR);
        }
        const place = self.materialize(value, item);
        const present = self.isPresent(place, node);
        const good = self.label();
        const bad = self.label();
        if (optional) {
            self.branch(present, bad, node);
            self.jump(good, node);
            self.place(bad, node);
            const empty = self.constant(OperandKind.Zero, result, 0);
            self.returnValue(empty, node);
        } else {
            // Err follows Ok, so its tag is not zero.
            self.branch(present, good, node);
            const from = self.types.argument(value.type, 1);
            const to = self.types.argument(result, 1);
            const error = self.placeValue(self.project(place, Projection.Payload, 0, 1, from));
            const converted = self.convertedError(node, error, to);
            if (converted.type == ERROR) { return converted; }
            const operand = self.use(converted, node);
            const list = self.frame.body.addList([operand]);
            const failure = self.compute(Op.Aggregate, 2, result, list, 0, 0, node);
            self.returnValue(failure, node);
        }
        self.place(good, node);
        const inner = self.types.argument(value.type, 0);
        if (inner == VOID) { return nothing(VOID); }
        return self.placeValue(self.project(place, Projection.Payload, 0, optional ? 1 : 0, inner));
    }

    private function template(self: &mut Compiler, node: u32, n: Node): Value {
        const out = self.emptyText(node);
        for (const i of 0..self.ast.count(n.a)) {
            const part = self.ast.item(n.a, i);
            const item = self.ast.get(part);
            if (item.kind == Kind.Str && item.a == EMPTY) { continue; }
            const raw = self.raw(part, ANY);
            const value = self.follow(raw, part);
            if (value.type == ERROR || value.type == NEVER) { continue; }
            const format = i + 1 < self.ast.count(n.a) ? self.ast.get(self.ast.item(n.a, i + 1)) : item;
            // Every second part is text.
            const isPlain = i % 2 == 0 || format.b == 0 && format.c == 0 && format.d == 0;
            if (isPlain) { self.appendText(part, out, value); } else { self.appendAligned(part, out, value, format); }
        }
        return self.placeValue(out);
    }

    // Append `${value:>8.2}`.
    private function appendAligned(self: &mut Compiler, node: u32, out: u32, value: Value, format: Node): void {
        const length = self.use(self.placeValue(self.project(out, Projection.Field, 1, 0, USIZE)), node);
        const start = self.compute(Op.Assign, 0, USIZE, length, 0, 0, node);
        const isFloat = self.types.isFloat(value.type);
        const isNumber = isFloat || self.types.isInteger(value.type);
        const notation = format.b >> NOTATION;
        if (notation != 0) {
            if (!self.types.isInteger(value.type)) {
                self.errorAt(node, `only integers have a notation, this is ${self.describe(value.type)}`);
                return;
            }
            const method = self.findMethod(value.type, self.symbols.add("formatAs")).expect("formatAs");
            self.callWith(node, method, value, [self.borrow(out, true, node), self.integer(U32, notation as u64)]);
        } else if (format.d == 0) {
            self.appendText(node, out, value);
        } else if (isFloat) {
            const wide = self.convert(node, value, F64);
            self.callText(node, out, "pushFixed", [wide, self.integer(U32, (format.d - 1) as u64)]);
        } else {
            self.errorAt(node, `only 'f32' and 'f64' have decimal places, this is ${self.describe(value.type)}`);
        }
        if (format.c == 0) { return; }
        const side = (format.b & 3) != 0 ? format.b & 3 : isNumber && notation != 5 ? ALIGN_RIGHT : ALIGN_LEFT;
        const style = self.integer(U32, (side | (format.b & FILL_ZERO)) as u64);
        self.callText(node, out, "fillWidth", [start, self.integer(USIZE, format.c as u64), style]);
    }

    private function callText(self: &mut Compiler, node: u32, out: u32, name: str, arguments: []Value): void {
        const method = self.findMethod(self.stringType(), self.symbols.add(name)).expect(name);
        self.callWith(node, method, self.borrow(out, true, node), arguments);
    }

    function stringType(self: &mut Compiler): u32 {
        return self.types.add(TypeKind.Struct, self.preludeType(STRING), []);
    }

    private function emptyText(self: &mut Compiler, node: u32): u32 {
        const create = self.findMethod(self.stringType(), NEW).expect("String.new");
        return self.materialize(self.invoke(node, create, null, [], [], ANY), node);
    }

    private function appendText(self: &mut Compiler, node: u32, out: u32, value: Value): void {
        const target = self.borrow(out, true, node);
        if (value.type == STR) {
            const push = self.findMethod(self.stringType(), self.symbols.add("push")).expect("String.push");
            self.callWith(node, push, target, [value]);
            return;
        }
        if (self.formatDynamic(node, value, target)) { return; }
        const method = self.displayMethod(node, value.type);
        if (method != null) { self.callWith(node, method!, value, [target]); }
    }

    // What is known about the operand of `?`: the closure in
    // `x.mapErr((error) => Syntax(error))?` makes the error of the function.
    private function triedType(self: &mut Compiler, item: u32): u32 {
        const result = self.returnType();
        if (self.ast.get(item).kind != Kind.Call || !self.isDeclared(result, RESULT)) { return ANY; }
        const error = self.types.argument(result, 1);
        if (self.types.kind(error) != TypeKind.Enum) { return ANY; }
        return self.types.add(TypeKind.Enum, self.types.get(result).data, [ANY, error]);
    }

    // The error that `?` returns. A `String` takes the text of other errors.
    private function convertedError(self: &mut Compiler, node: u32, error: Value, to: u32): Value {
        if (error.type != to && self.types.kind(to) == TypeKind.Enum) {
            const variant = self.variantFor(node, to, error.type) ?? return self.coerce(node, error, to);
            if (variant == NONE_FITS) { return nothing(ERROR); }
            const operand = self.use(error, node);
            return self.compute(Op.Aggregate, variant + 1, to, self.frame.body.addList([operand]), 0, 0, node);
        }
        const isText = to == self.stringType() && error.type != to && error.type != ERROR;
        if (!isText || !self.implementsInterface(error.type, self.preludeType(DISPLAY), [])) { return self.coerce(node, error, to); }
        const out = self.emptyText(node);
        self.appendText(node, out, self.follow(error, node));
        return self.placeValue(out);
    }

    // The only variant of an enum of errors that holds a certain error. Text
    // and numbers do not say which variant is meant.
    private function variantFor(self: &mut Compiler, node: u32, type: u32, error: u32): u32 | null {
        const kind = self.types.kind(error);
        if (kind != TypeKind.Enum && kind != TypeKind.Struct || error == self.stringType() || self.isOption(type)) { return null; }
        const variants = self.ast.get(self.types.get(type).data).c;
        let found: u32 | null = null;
        for (const i of 0..self.ast.count(variants)) {
            const payload = self.payload(type, i);
            if (payload.length != 1 || payload[0] != error) { continue; }
            if (found != null) {
                const names = [found!, i].iterate().map((at) => `'${self.text(self.variantNode(type, *at).a)}'`).collect().join(" and ");
                self.errorAt(node, `${names} of ${self.describe(type)} both hold ${self.describe(error)}, choose one with 'mapErr'`);
                return NONE_FITS;
            }
            found = i;
        }
        return found;
    }

    private function displayMethod(self: &mut Compiler, node: u32, type: u32): Method | null {
        const method = self.findMethod(type, FORMAT);
        if (method == null) { self.lacks(node, type, "Display"); }
        return method;
    }
}

// More than one variant fits.
const NONE_FITS = 0xFFFFFFFF as u32;

function globalPlace(instance: u32, type: u32): Place {
    return Place { local: instance, first: 0, count: 0, type: type, isGlobal: true };
}

export function search(bindings: &Vector<Binding>, name: u32): u32 | null {
    let i = bindings.length;
    while (i > 0) {
        i -= 1;
        if (bindings[i].name == name) { return bindings[i].place; }
    }
    return null;
}

export function isComparison(operator: u32): bool {
    return operator == Tok.EqualEqual as u32 || operator == Tok.BangEqual as u32 || operator == Tok.Less as u32
        || operator == Tok.LessEqual as u32 || operator == Tok.Greater as u32 || operator == Tok.GreaterEqual as u32;
}

// The interface that gives a type an operator.
function interfaceOf(operator: u32): u32 | null {
    const operators = [Tok.Plus, Tok.Minus, Tok.Star, Tok.Slash, Tok.Percent];
    for (const i of 0..operators.length) { if (operators[i] as u32 == operator) { return Some(ADD + i as u32); } }
    return null;
}

function operatorText(operator: u32): str {
    for (const item of OPERATORS) {
        if (item.0 as u32 == operator) { return item.1; }
    }
    return "?";
}

const OPERATORS = [
    (Tok.Plus, "+"), (Tok.Minus, "-"), (Tok.Star, "*"), (Tok.Slash, "/"), (Tok.Percent, "%"),
    (Tok.LessLess, "<<"), (Tok.GreaterGreater, ">>"), (Tok.Amp, "&"), (Tok.Pipe, "|"), (Tok.Caret, "^"),
];

// Whether the operands of an expression end up inside of its value.
function isPartOfValue(kind: Kind): bool {
    return kind == Kind.Borrow || kind == Kind.Array || kind == Kind.Tuple || kind == Kind.StructLiteral || kind == Kind.Repeat || kind == Kind.Position;
}

// Whether an expression makes a value, unlike the name of one.
function isMade(kind: Kind): bool {
    return kind != Kind.Name && kind != Kind.Member && kind != Kind.Index && kind != Kind.Deref && kind != Kind.Unwrap;
}
