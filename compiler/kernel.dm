// OpenCL C for kernels, the functions that run on graphics cards.
//
// A kernel and everything it calls becomes one program of its own. The checks
// of the language stay: a check that fails stops this call of the kernel, and
// leaves its number behind, so the host can stop with the usual message.
//
// OpenCL has separate types for pointers to memory of the host and to that of
// one call. Slices always refer to the host. Where references refer to is
// followed through each function, which has a version for each combination.
import { EXTERN_C, KERNEL, Kind, MUTABLE } from "./ast.dm";
import { constantInitializer } from "./cgen.dm";
import { Compiler, InstanceKind } from "./compiler.dm";
import { Tok } from "./lexer.dm";
import { Body, Instruction, Op, OperandKind, Projection } from "./mir.dm";
import { ERROR, F32, F64, I32, NEVER, STR, TypeKind, U32, VOID } from "./types.dm";
import { replace } from "std/memory";

// A finished kernel.
export struct KernelText {
    source: String;
    // What went wrong for each number, starting with one, and where.
    failures: Vector<(String, String)>;
    usesDouble: bool;
}

// Where a pointer leads.
const UNKNOWN: u8 = 0;
const OWN: u8 = 1;
const HOST: u8 = 2;

// The number of a version of a function, and where its result leads.
struct Version implements Clone {
    id: u32;
    result: u8;
}

struct Problem {
    node: u32;
    message: String;
    // The function of the standard library that was called, or empty.
    name: String;
}

struct Writer {
    compiler: &Compiler;
    types: String;
    defined: Map<u32, bool>;
    globals: Map<u32, bool>;
    constants: String;
    functions: String;
    versions: Map<String, Version>;
    count: u32;
    // The functions that are being written, from the kernel on.
    active: Vector<u32>;
    failures: Vector<(String, String)>;
    usesDouble: bool;
    // Text and pointers of the current function.
    out: String;
    spaces: Vector<u8>;
    stop: str;
}

function isKernel(compiler: &Compiler, id: usize): bool {
    const node = compiler.ast.get(compiler.instances[id].node);
    return node.kind == Kind.Function && (compiler.ast.functionInfo(node).flags & KERNEL) != 0 && compiler.instances[id].body != null;
}

// Constants that kernels use become part of their text, so their values must
// be known while compiling.
export function requestConstants(compiler: &mut Compiler): void {
    let queue = Vector<u32>.new();
    for (const id of 0..compiler.instances.length) { if (isKernel(compiler, id)) { queue.push(id as u32); } }
    let seen = Map<u32, bool>.new();
    let wanted = Vector<u32>.new();
    while (true) {
        const id = queue.pop();
        if (id == null) { break; }
        if (seen.set(id, true) != null) { continue; }
        match (&compiler.instances[id].body) {
            Some(body) => {
                for (const i of &body.code) { if (i.op == Op.Call) { queue.push(i.a); } }
                for (const place of &body.places) { if (place.isGlobal) { wanted.push(place.local); } }
            },
            None => {},
        }
    }
    for (const id of wanted.intoIterator()) {
        const node = compiler.ast.get(compiler.instances[id].node);
        const isConstant = node.kind != Kind.Global || (node.d & (MUTABLE | EXTERN_C)) == 0;
        if (!isConstant || compiler.comptimes.contains(&id) || !compiler.isPlain(compiler.instances[id].result)) { continue; }
        compiler.comptimes.push(id);
    }
}

export function writeKernels(compiler: &mut Compiler): void {
    let isReady = false;
    for (const id of 0..compiler.instances.length) {
        if (!isKernel(compiler, id)) { continue; }
        if (!isReady) { compiler.describeShapes(); }
        isReady = true;
        let writer = Writer {
            compiler: compiler, types: String.new(), defined: Map.new(), globals: Map.new(), constants: String.new(), functions: String.new(),
            versions: Map.new(), count: 0, active: Vector.new(), failures: Vector.new(), usesDouble: false, out: String.new(), spaces: Vector.new(), stop: "",
        };
        const result = writer.kernel(id as u32);
        match (result) {
            Ok(text) => { compiler.kernels.set(id as u32, text); },
            Err(problem) => {
                const what = problem.name.isEmpty() ? String.from("this") : `'${problem.name}'`;
                compiler.errorAt(problem.node, `kernels cannot run ${what}, ${problem.message}`);
            },
        }
    }
}

function fail<T>(node: u32, message: str): Result<T, Problem> {
    return Err(Problem { node: node, message: String.from(message), name: String.new() });
}

extend Writer {
    function kernel(self: &mut Writer, id: u32): Result<KernelText, Problem> {
        const instance = &self.compiler.instances[id];
        const node = instance.node;
        let (outer, inner) = (String.new(), String.from("&stop, get_global_id(0)"));
        let spaces = Vector<u8>.new();
        for (const i of 0..instance.parameters.length) {
            const type = instance.parameters[i];
            spaces.push(HOST);
            if (i == 0) { continue; }
            if (self.compiler.types.kind(type) == TypeKind.Slice) {
                outer.push(`global uchar *a${i}, ulong n${i}, `);
                inner.push(`, (doom_slice){a${i}, n${i}}`);
            } else {
                outer.push(`${self.typeName(type, HOST, node)?} a${i}, `);
                inner.push(`, a${i}`);
            }
        }
        const version = self.version(id, &spaces, node)?;
        let source = String.from(PRELUDE);
        if (self.usesDouble) { source.push(PRELUDE_DOUBLE); }
        source.push(&self.types);
        source.push(&self.constants);
        source.push(&self.functions);
        source.push(`kernel void doom_kernel(${outer}volatile global int *failure) {\n    int stop = 0;\n    k${version.id}(${inner});\n`);
        source.push("    if (stop) atomic_cmpxchg(failure, 0, stop);\n}\n");
        return Ok(KernelText { source: source, failures: replace(&mut self.failures, Vector.new()), usesDouble: self.usesDouble });
    }

    // Types

    function typeName(self: &mut Writer, id: u32, space: u8, node: u32): Result<String, Problem> {
        const ty = self.compiler.types.get(id);
        const name = match (ty.kind) {
            Void | Never | Error | Null | Open => "void",
            Bool => "uchar",
            I8 => "char",
            I16 => "short",
            I32 => "int",
            I64 | Isize => "long",
            U8 => "uchar",
            U16 => "ushort",
            U32 => "uint",
            U64 | Usize => "ulong",
            F32 => "float",
            F64 => "double",
            Slice => "doom_slice",
            _ => "",
        };
        if (ty.kind == TypeKind.F64) { self.usesDouble = true; }
        if (ty.kind == TypeKind.Slice) { self.typeName(self.compiler.types.argument(id, 0), HOST, node)?; }
        if (!name.isEmpty()) { return Ok(String.from(name)); }
        if (ty.kind == TypeKind.Reference || ty.kind == TypeKind.Pointer) {
            const inner = self.typeName(self.compiler.types.argument(id, 0), HOST, node)?;
            return Ok(space == OWN ? `${inner}*` : `global ${inner}*`);
        }
        match (ty.kind) {
            Array | Tuple | Struct | Enum => {},
            _ => { return fail(node, `it uses a value of type ${self.compiler.describe(id)}`); },
        }
        if (self.compiler.shapes.needsDrop(id) && !self.compiler.isAtomic(id)) { return fail(node, `it uses ${self.compiler.describe(id)}, which needs the heap`); }
        const name = `K${id}`;
        if (self.defined.set(id, true) != null) { return Ok(name); }
        let text = String.new();
        if (ty.kind == TypeKind.Array) {
            text = `${self.typeName(self.compiler.types.argument(id, 0), HOST, node)?} at[${ty.data}]; `;
        } else if (ty.kind == TypeKind.Enum) {
            let variants = String.new();
            for (const v of 0..self.compiler.fieldCount(id)) {
                const fields = self.fields(&Vector.from(self.compiler.shapes.partsOf(id, v)), node)?;
                if (!fields.isEmpty()) { variants.push(`struct { ${fields}} v${v}; `); }
            }
            text = `${self.compiler.shapes.tagType(id)} tag; ${variants.isEmpty() ? String.new() : `union { ${variants}} u; `}`;
        } else {
            if (self.compiler.isUnion(id)) { return fail(node, "it uses a union"); }
            text = self.fields(&Vector.from(self.compiler.shapes.partsOf(id, 0)), node)?;
        }
        // Empty structs have no size in DOOM either way.
        self.types.push(`typedef struct { ${text}} ${name};\n`);
        return Ok(name);
    }

    private function fields(self: &mut Writer, items: &Vector<u32>, node: u32): Result<String, Problem> {
        let text = String.new();
        for (const i of 0..items.length) { text.push(`${self.typeName(items[i], HOST, node)?} p${i}; `); }
        return Ok(text);
    }

    private function isPointer(self: &Writer, type: u32): bool {
        const kind = self.compiler.types.kind(type);
        return kind == TypeKind.Reference || kind == TypeKind.Pointer;
    }

    // Functions

    private function version(self: &mut Writer, id: u32, spaces: &Vector<u8>, node: u32): Result<Version, Problem> {
        let key = `${id}`;
        for (const space of spaces) { key.push(`,${space}`); }
        const known = self.versions.get(&key);
        if (known != null) { return Ok(known!.clone()); }
        if (self.active.contains(&id)) { return fail(node, "it calls a function that calls itself"); }
        const instance = &self.compiler.instances[id];
        const body = match (&instance.body) {
            Some(body) => body,
            None => { return fail(node, `it calls the C function '${instance.name}'`); },
        };
        if (instance.kind != InstanceKind.Function || body.resumable) { return fail(node, "it calls a closure or an async function"); }
        const outerOut = replace(&mut self.out, String.new());
        const outerSpaces = replace(&mut self.spaces, Vector.new());
        const outerStop = self.stop;
        self.active.push(id);

        for (const i of 0..body.locals.length) {
            const isParameter = i > 0 && i <= body.parameters as usize;
            self.spaces.push(isParameter ? spaces[i - 1] : UNKNOWN);
        }
        // References move from one local to another, so repeat until nothing
        // is new.
        while (self.follow(body)?) {}
        const result = self.spaces[0];
        const number = self.count;
        self.count += 1;
        const isVoid = instance.result == VOID || instance.result == NEVER;
        let head = `static ${self.typeName(instance.result, result, instance.node)?} k${number}(int *stop`;
        for (const i of 1..body.parameters as usize + 1) {
            head.push(`, ${self.typeName(body.locals[i].type, self.spaces[i], instance.node)?} l${i}`);
        }
        head.push(") {\n");
        self.stop = "return;";
        const simple = self.simpleMath(id, body);
        for (const i of 0..body.locals.length) {
            const local = body.locals[i];
            if (!simple.isEmpty() || local.type == VOID || local.type == NEVER || local.type == ERROR) { continue; }
            const name = self.typeName(local.type, self.spaces[i], local.node == 0 ? instance.node : local.node)?;
            if (i == 0) { self.stop = "return l0;"; }
            if (i == 0 || i > body.parameters as usize) { head.push(`    ${name} l${i};\n`); }
        }
        if (isVoid) { self.stop = "return;"; }
        if (simple.isEmpty()) {
            for (const instruction of &body.code) { self.instruction(body, *instruction)?; }
        } else {
            self.out.push(`    return ${simple};\n`);
        }
        self.functions.push(&head);
        self.functions.push(&self.out);
        self.functions.push("}\n");

        self.active.pop();
        self.out = outerOut;
        self.spaces = outerSpaces;
        self.stop = outerStop;
        const made = Version { id: number, result: result };
        self.versions.set(key, made.clone());
        return Ok(made);
    }

    // The functions of `f32` compute with 64 bits, which many graphics cards
    // lack. OpenCL has the same functions for 32 bits.
    private function simpleMath(self: &Writer, id: u32, body: &Body): String {
        const instance = &self.compiler.instances[id];
        if (!self.isStandard(id) || instance.result != F32 || instance.parameters.iterate().some((type) => *type != F32)) { return String.new(); }
        let name = "";
        for (const i of &body.code) {
            if (i.op != Op.Call) { continue; }
            const callee = &self.compiler.instances[i.a];
            if (callee.kind != InstanceKind.Foreign || !name.isEmpty()) { return String.new(); }
            name = mathName(&callee.name);
            if (name.isEmpty()) { return String.new(); }
        }
        if (name.isEmpty()) { return String.new(); }
        return body.parameters == 1 ? `${name}(l1)` : `${name}(l1, l2)`;
    }

    // Find out where references lead. Returns whether something was new.
    private function follow(self: &mut Writer, body: &Body): Result<bool, Problem> {
        let changed = false;
        for (const instruction of &body.code) {
            const i = *instruction;
            if (i.dest == 0) { continue; }
            const target = body.place(i.dest);
            if (!self.isPointer(target.type)) { continue; }
            let space = UNKNOWN;
            match (i.op) {
                Assign | Cast => { space = self.operandSpace(body, i.a); },
                Borrow => { space = self.placeSpace(body, i.a); },
                Intrinsic => { if (body.count(i.b) > 0) { space = self.operandSpace(body, body.item(i.b, 0)); } },
                Call => {
                    const spaces = self.argumentSpaces(body, i.b);
                    if (spaces != null) { space = self.called(&spaces!, i)?.result; }
                },
                _ => { space = HOST; },
            }
            if (space == UNKNOWN) { continue; }
            if (target.count > 0 || target.isGlobal) {
                if (space == OWN) { return fail(i.node, "it keeps a reference to a local value in another value"); }
                continue;
            }
            const known = self.spaces[target.local];
            if (known == UNKNOWN) {
                self.spaces[target.local] = space;
                changed = true;
            } else if (known != space) {
                return fail(i.node, "it uses one reference for local values and for slices");
            }
        }
        return Ok(changed);
    }

    // The version that a call needs. Problems inside the standard library are
    // those of the call.
    private function called(self: &mut Writer, spaces: &Vector<u8>, i: Instruction): Result<Version, Problem> {
        const isOwn = !self.isStandard(self.active[self.active.length - 1]);
        const result = self.version(i.a, spaces, i.node);
        if (!isOwn || !self.isStandard(i.a)) { return result; }
        match (result) {
            Ok(version) => { return Ok(version); },
            Err(problem) => {
                return Err(Problem { node: i.node, message: problem.message, name: self.compiler.instances[i.a].name.clone() });
            },
        }
    }

    private function isStandard(self: &Writer, id: u32): bool {
        return self.compiler.modules[self.compiler.instances[id].module].path.startsWith(self.compiler.standard.asStr());
    }

    private function argumentSpaces(self: &Writer, body: &Body, list: u32): Vector<u8> | null {
        let out = Vector<u8>.new();
        for (const n of 0..body.count(list)) {
            const item = body.item(list, n);
            const isPointer = self.isPointer(body.operand(item).type);
            const space = isPointer ? self.operandSpace(body, item) : HOST;
            if (space == UNKNOWN) { return null; }
            out.push(space);
        }
        return Some(out);
    }

    private function operandSpace(self: &Writer, body: &Body, id: u32): u8 {
        const operand = body.operand(id);
        return match (operand.kind) {
            Copy | Move => {
                const place = body.place(operand.value as u32);
                place.count == 0 && !place.isGlobal ? self.spaces[place.local] : HOST
            },
            _ => UNKNOWN,
        };
    }

    // Where a place is.
    private function placeSpace(self: &Writer, body: &Body, id: u32): u8 {
        const place = body.place(id);
        if (place.isGlobal) { return HOST; }
        let space = OWN;
        let type = body.locals[place.local].type;
        for (const i of 0..place.count) {
            const step = body.step(place, i);
            if (step.kind == Projection.Dereference) { space = i == 0 ? self.spaces[place.local] : HOST; }
            if (step.kind == Projection.Index && self.compiler.types.kind(type) == TypeKind.Slice) { space = HOST; }
            type = step.type;
        }
        return space;
    }

    // Places and operands

    private function place(self: &mut Writer, body: &Body, id: u32, node: u32): Result<String, Problem> {
        const place = body.place(id);
        let text = `l${place.local}`;
        let type: u32 = 0;
        if (place.isGlobal) {
            type = self.compiler.instances[place.local].result;
            self.global(place.local, type, node)?;
            text = `g${place.local}`;
        } else {
            type = body.locals[place.local].type;
        }
        for (const i of 0..place.count) {
            const step = body.step(place, i);
            const kind = self.compiler.types.kind(type);
            text = match (step.kind) {
                Capture => { return fail(node, "it uses a closure"); },
                Dereference => `(*${text})`,
                Payload => `${text}.u.v${step.variant}.p${step.index}`,
                Field => {
                    if (kind == TypeKind.Slice) {
                        step.index == 1 ? `${text}.len` : `((${self.typeName(step.type, HOST, node)?})${text}.ptr)`
                    } else if (kind == TypeKind.Str) {
                        return fail(node, "it uses text");
                    } else {
                        `${text}.p${step.index}`
                    }
                },
                Index => {
                    const at = self.operand(body, step.index, node)?;
                    if (kind == TypeKind.Slice) {
                        // Slices have fewer than 2^32 elements here. The compiler
                        // of Apple reads wrong bytes for some longer indices.
                        `((global ${self.typeName(step.type, HOST, node)?}*)${text}.ptr)[(uint)${at}]`
                    } else if (kind == TypeKind.Array) {
                        `${text}.at[${at}]`
                    } else {
                        return fail(node, "it uses text or a vector for SIMD");
                    }
                },
            };
            type = step.type;
        }
        return Ok(text);
    }

    // Values from compile time become part of the program.
    private function global(self: &mut Writer, id: u32, type: u32, node: u32): Result<void, Problem> {
        if (self.globals.set(id, true) != null) { return Ok(); }
        const text = constantInitializer(self.compiler, id, type);
        if (text == null) { return fail(node, "it uses a global variable"); }
        const name = self.typeName(type, HOST, node)?;
        self.constants.push(`constant ${name} g${id} = ${text!};\n`);
        return Ok();
    }

    private function operand(self: &mut Writer, body: &Body, id: u32, node: u32): Result<String, Problem> {
        const operand = body.operand(id);
        return match (operand.kind) {
            None => Ok(String.from("0")),
            Copy | Move => self.place(body, operand.value as u32, node),
            Integer => {
                const name = self.typeName(operand.type, HOST, node)?;
                Ok(`((${name})${operand.value}${operand.value > 0xFFFFFFFF ? "ul" : "u"})`)
            },
            Float => {
                const name = self.typeName(operand.type, HOST, node)?;
                Ok(`((${name})${self.compiler.text(operand.value as u32)}${operand.type == F32 ? "f" : ""})`)
            },
            Text | CText => fail(node, "it uses text"),
            Zero => {
                const name = self.typeName(operand.type, HOST, node)?;
                if (self.isPointer(operand.type)) { return Ok(String.from("0")); }
                Ok(`((${name}){0})`)
            },
        };
    }

    private function list(self: &mut Writer, body: &Body, id: u32, node: u32): Result<String, Problem> {
        let text = String.new();
        for (const i of 0..body.count(id)) {
            if (i > 0) { text.push(", "); }
            text.push(&self.operand(body, body.item(id, i), node)?);
        }
        return Ok(text);
    }

    private function line(self: &mut Writer, text: str): void {
        self.out.push("    ");
        self.out.push(text);
        self.out.push("\n");
    }

    // The statement that ends this call of the kernel.
    private function trap(self: &mut Writer, message: str, node: u32): String {
        const place = self.compiler.sources.place(self.compiler.ast.get(node).start);
        let number = self.failures.length;
        for (const i of 0..self.failures.length) { if (self.failures[i].0 == message && self.failures[i].1 == place) { number = i; } }
        if (number == self.failures.length) { self.failures.push((String.from(message), place)); }
        return `{ *stop = ${number + 1}; ${self.stop} }`;
    }

    // Instructions

    private function instruction(self: &mut Writer, body: &Body, i: Instruction): Result<void, Problem> {
        const node = i.node;
        const dest = i.dest == 0 || i.op == Op.Live || i.op == Op.Empty ? String.new() : self.place(body, i.dest, node)?;
        const type = body.place(i.dest).type;
        const store = i.dest == 0 ? String.new() : `${dest} = `;
        match (i.op) {
            Assign => { self.line(`${store}${self.operand(body, i.a, node)?};`); },
            Unary => {
                const value = self.operand(body, i.a, node)?;
                if (i.kind == Tok.Bang as u32) {
                    self.line(`${store}!${value};`);
                } else if (i.kind == Tok.Tilde as u32) {
                    self.line(`${store}~${value};`);
                } else if (self.compiler.types.isFloat(type)) {
                    self.line(`${store}-${value};`);
                } else {
                    self.checked("sub", "0", &value, &dest, type, node)?;
                }
            },
            Binary => { self.binary(body, i, &dest, type)?; },
            Cast => { self.cast(body, i, &dest, type)?; },
            Borrow => {
                if (body.place(i.a).isGlobal) { return fail(node, "it refers to a constant instead of copying it"); }
                self.line(`${store}&${self.place(body, i.a, node)?};`);
            },
            Aggregate => { self.aggregate(body, i, &dest, type)?; },
            Slice => {
                if (type == STR) { return fail(node, "it uses text"); }
                const (base, from, to) = (self.operand(body, i.a, node)?, self.operand(body, i.b, node)?, self.operand(body, i.c, node)?);
                const element = self.typeName(self.compiler.types.argument(type, 0), HOST, node)?;
                self.line(`if (${from} > ${to} || ${to} > ${base}.len) ${self.trap("slice range out of bounds", node)}`);
                self.line(`${store}(doom_slice){${base}.ptr + (ulong)(uint)${from} * sizeof(${element}), ${to} - ${from}};`);
            },
            Tag => { self.line(`${store}${self.place(body, i.a, node)?}.tag;`); },
            Call if (i.kind == 1) => { return fail(node, "it starts another kernel"); },
            Call => { self.call(body, i, &store)?; },
            CallValue | MakeClosure => { return fail(node, "it uses a closure"); },
            CallMethod | MakeDyn => { return fail(node, "it uses a dynamic value"); },
            Intrinsic => { self.intrinsic(body, i, &dest, type)?; },
            CheckIndex => {
                self.line(`if (${self.operand(body, i.a, node)?} >= ${self.operand(body, i.b, node)?}) ${self.trap("index out of bounds", node)}`);
            },
            Trap => { self.line(&self.trap(&self.compiler.text(i.a).toString(), node)); },
            TrapUnless => {
                const test = self.operand(body, i.a, node)?;
                self.line(`if (!${test}) ${self.trap(&self.compiler.text(i.b).toString(), node)}`);
            },
            Live | Empty | End => {},
            // The types of all values need no destruction.
            Drop | DropValue => {},
            Label => { if (body.labels[i.a]) { self.out.push(`L${i.a}:;\n`); } },
            Jump => { self.line(`goto L${i.a};`); },
            Branch => { self.line(`if (!${self.operand(body, i.a, node)?}) goto L${i.b};`); },
            Suspend => { return fail(node, "it waits"); },
            Return | Unreachable => { self.line(self.stop); },
        }
        return Ok();
    }

    private function call(self: &mut Writer, body: &Body, i: Instruction, store: str): Result<void, Problem> {
        const instance = &self.compiler.instances[i.a];
        const arguments = self.list(body, i.b, i.node)?;
        if (instance.kind == InstanceKind.Foreign) {
            const name = mathName(&instance.name);
            if (name.isEmpty()) { return fail(i.node, `it calls the C function '${instance.name}'`); }
            self.usesDouble = true;
            self.line(`${store}${name}(${arguments});`);
            return Ok();
        }
        const spaces = self.argumentSpaces(body, i.b);
        if (spaces == null) { return fail(i.node, "it passes a reference to nothing"); }
        const version = self.called(&spaces!, i)?;
        self.line(`${store}k${version.id}(stop${arguments.isEmpty() ? "" : ", "}${arguments});`);
        self.line(`if (*stop) ${self.stop}`);
        return Ok();
    }

    private function checked(self: &mut Writer, name: str, left: str, right: str, dest: str, type: u32, node: u32): Result<void, Problem> {
        const own = self.typeName(type, HOST, node)?;
        self.line(`{ ${own} r; if (doom_${name}_${own}(${left}, ${right}, &r)) ${self.trap("integer overflow", node)} ${dest} = r; }`);
        return Ok();
    }

    private function binary(self: &mut Writer, body: &Body, i: Instruction, dest: str, type: u32): Result<void, Problem> {
        const node = i.node;
        const (a, b) = (self.operand(body, i.a, node)?, self.operand(body, i.b, node)?);
        const inner = body.operand(i.a).type;
        const operator = match (i.kind) {
            _ if (i.kind == Tok.Plus as u32) => "+",
            _ if (i.kind == Tok.Minus as u32) => "-",
            _ if (i.kind == Tok.Star as u32) => "*",
            _ if (i.kind == Tok.Slash as u32) => "/",
            _ if (i.kind == Tok.Percent as u32) => "%",
            _ if (i.kind == Tok.LessLess as u32) => "<<",
            _ if (i.kind == Tok.GreaterGreater as u32) => ">>",
            _ => "",
        };
        if (inner == STR) { return fail(node, "it uses text"); }
        const name = self.typeName(type, HOST, node)?;
        const bits = self.compiler.types.isInteger(type) ? self.compiler.types.bits(type) : 0;
        if (self.compiler.types.isFloat(type)) {
            self.line(operator == "%" ? `${dest} = fmod(${a}, ${b});` : `${dest} = ${a} ${operator} ${b};`);
            return Ok();
        }
        match (operator) {
            "+" => { return self.checked("add", &a, &b, dest, type, node); },
            "-" => { return self.checked("sub", &a, &b, dest, type, node); },
            "*" => { return self.checked("mul", &a, &b, dest, type, node); },
            "/" | "%" => {
                self.line(`if (${b} == 0) ${self.trap("division by zero", node)}`);
                if (!self.compiler.types.isSigned(type)) {
                    self.line(`${dest} = ${a} ${operator} ${b};`);
                } else if (operator == "/") {
                    self.line(`if (${b} == -1) {`);
                    self.checked("sub", "0", &a, dest, type, node)?;
                    self.line(`} else ${dest} = ${a} / ${b};`);
                } else {
                    self.line(`${dest} = ${b} == -1 ? 0 : ${a} % ${b};`);
                }
            },
            "<<" | ">>" => {
                self.line(`if ((ulong)${b} >= ${bits}) ${self.trap("shift count out of range", node)}`);
                self.line(operator == "<<" ? `${dest} = (${name})((ulong)${a} << (uint)${b});` : `${dest} = (${name})(${a} >> (uint)${b});`);
            },
            _ => {
                const symbol = tokenText(i.kind);
                self.line(`${dest} = (${name})(${a} ${symbol} ${b});`);
            },
        }
        return Ok();
    }

    private function cast(self: &mut Writer, body: &Body, i: Instruction, dest: str, to: u32): Result<void, Problem> {
        const node = i.node;
        const types = &self.compiler.types;
        const from = body.operand(i.a).type;
        const value = self.operand(body, i.a, node)?;
        if (self.isPointer(to)) {
            if (!self.isPointer(from)) { return fail(node, "it makes a pointer from a number"); }
            const space = self.operandSpace(body, i.a);
            self.line(`${dest} = (${self.typeName(to, space, node)?})${value};`);
            return Ok();
        }
        const (target, source) = (self.typeName(to, HOST, node)?, self.typeName(from, HOST, node)?);
        if (types.isInteger(to) && types.isInteger(from)) {
            const trap = self.trap("integer cast out of range", node);
            self.line(`{ ${source} v = ${value}; ${target} r = (${target})v; if ((${source})r != v || (r < 0) != (v < 0)) ${trap} ${dest} = r; }`);
            return Ok();
        }
        if (types.isInteger(to) && types.isFloat(from)) {
            const (low, high) = match (target.asStr()) {
                "char" => ("> -129", "128"),
                "uchar" => ("> -1", "256"),
                "short" => ("> -32769", "32768"),
                "ushort" => ("> -1", "65536"),
                "int" => (from == F32 ? ">= -2147483648" : "> -2147483649", "2147483648"),
                "uint" => ("> -1", "4294967296"),
                "long" => (">= -9223372036854775808", "9223372036854775808"),
                _ => ("> -1", "18446744073709551616"),
            };
            const suffix = from == F32 ? ".0f" : ".0";
            const trap = self.trap("float cast out of range", node);
            self.line(`{ ${source} v = ${value}; if (!(v ${low}${suffix} && v < ${high}${suffix})) ${trap} ${dest} = (${target})v; }`);
            return Ok();
        }
        const isPlain = match (types.kind(to)) { Slice | Struct | Enum | Tuple | Array => true, _ => false };
        self.line(isPlain ? `${dest} = ${value};` : `${dest} = (${target})${value};`);
        return Ok();
    }

    private function aggregate(self: &mut Writer, body: &Body, i: Instruction, dest: str, type: u32): Result<void, Problem> {
        const node = i.node;
        const kind = self.compiler.types.kind(type);
        const name = self.typeName(type, HOST, node)?;
        const count = body.count(i.a);
        for (const n of 0..count) {
            const item = body.item(i.a, n);
            if (self.isPointer(body.operand(item).type) && self.operandSpace(body, item) == OWN) {
                return fail(node, kind == TypeKind.Slice ? "it makes a slice of a local value" : "it keeps a reference to a local value in another value");
            }
        }
        if (i.c == 1) {
            const item = self.operand(body, body.item(i.a, 0), node)?;
            self.line(`{ for (ulong i = 0; i < ${self.compiler.types.get(type).data}; i++) ${dest}.at[i] = ${item}; }`);
            return Ok();
        }
        const items = self.list(body, i.a, node)?;
        const text = match (kind) {
            Slice => `{(global uchar *)${items}}`,
            Enum => {
                const variant = i.kind - 1;
                const tag = self.compiler.shapes.tag(type, variant);
                count > 0 ? `{.tag = ${tag}, .u.v${variant} = {${items}}}` : `{.tag = ${tag}}`
            },
            Array if (count > 0) => `{{${items}}}`,
            _ => `{${items}}`,
        };
        self.line(`${dest} = (${name})${text};`);
        return Ok();
    }

    private function intrinsic(self: &mut Writer, body: &Body, i: Instruction, dest: str, type: u32): Result<void, Problem> {
        const node = i.node;
        const name = self.compiler.text(i.a).toString();
        if (name == "panic") {
            const message = body.operand(body.item(i.b, 0));
            const text = message.kind == OperandKind.Text ? self.compiler.text(message.value as u32).toString() : String.from("a kernel failed");
            self.line(&self.trap(&text, node));
            return Ok();
        }
        if (name == "forget" || name == "requireStatic" || name == "requireApart") { return Ok(); }
        let args = Vector<String>.new();
        for (const n of 0..body.count(i.b)) { args.push(self.operand(body, body.item(i.b, n), node)?); }
        const inner = body.count(i.c) > 0 ? body.item(i.c, 0) : VOID;
        const element = self.typeName(inner, HOST, node)?;
        const target = self.typeName(type, HOST, node)?;
        const isSmall = inner == I32 || inner == U32;
        const text = match (name.asStr()) {
            "sizeOf" => `sizeof(${element})`,
            "minValue" => {
                if (inner == F32) { String.from("-FLT_MAX") } else if (inner == F64) { String.from("-DBL_MAX") } else if (!self.compiler.types.isSigned(inner)) { String.from("0") } else { `${limitName(&element)}_MIN` }
            },
            "maxValue" => {
                if (inner == F32) { String.from("FLT_MAX") } else if (inner == F64) { String.from("DBL_MAX") } else { `${limitName(&element)}_MAX` }
            },
            "pointerAdd" => `${args[0]} + ${args[1]}`,
            "sliceFrom" | "mutSliceFrom" => {
                if (self.operandSpace(body, body.item(i.b, 0)) == OWN) { return fail(node, "it makes a slice of a local value"); }
                `(doom_slice){(global uchar *)${args[0]}, ${args[1]}}`
            },
            "bitCast" => `as_${target}(${args[0]})`,
            "truncate" => `(${target})${args[0]}`,
            "wrappingAdd" => `(${target})((ulong)${args[0]} + (ulong)${args[1]})`,
            "wrappingSub" => `(${target})((ulong)${args[0]} - (ulong)${args[1]})`,
            "wrappingMul" => `(${target})((ulong)${args[0]} * (ulong)${args[1]})`,
            "multiplyHigh" => `mul_hi(${args[0]}, ${args[1]})`,
            "addOverflow" | "subOverflow" | "mulOverflow" => {
                if (self.operandSpace(body, body.item(i.b, 2)) != OWN) { return fail(node, "it stores a checked result in memory of the host"); }
                `doom_${name[..3]}_${element}(${args[0]}, ${args[1]}, ${args[2]})`
            },
            "countOnes" => `popcount(${args[0]})`,
            "leadingZeros" => `clz(${args[0]})`,
            "trailingZeros" => `popcount((${element})(~${args[0]} & (${args[0]} - 1)))`,
            "atomicLoad" if (isSmall) => `atomic_or((volatile global ${element} *)${args[0]}, 0)`,
            "atomicStore" if (isSmall) => {
                self.line(`atomic_xchg((volatile global ${element} *)${args[0]}, ${args[1]});`);
                return Ok();
            },
            "atomicSwap" if (isSmall) => `atomic_xchg((volatile global ${element} *)${args[0]}, ${args[1]})`,
            "atomicAdd" if (isSmall) => `atomic_add((volatile global ${element} *)${args[0]}, ${args[1]})`,
            "atomicSub" if (isSmall) => `atomic_sub((volatile global ${element} *)${args[0]}, ${args[1]})`,
            "atomicAnd" if (isSmall) => `atomic_and((volatile global ${element} *)${args[0]}, ${args[1]})`,
            "atomicOr" if (isSmall) => `atomic_or((volatile global ${element} *)${args[0]}, ${args[1]})`,
            "atomicCompareSwap" if (isSmall) => `atomic_cmpxchg((volatile global ${element} *)${args[0]}, ${args[1]}, ${args[2]})`,
            _ => { return fail(node, `it uses '${name}' of ${self.compiler.describe(inner)}`); },
        };
        self.line(`${dest} = ${text};`);
        return Ok();
    }
}

function limitName(type: str): str {
    return match (type) {
        "char" => "CHAR", "uchar" => "UCHAR", "short" => "SHRT", "ushort" => "USHRT", "int" => "INT", "uint" => "UINT", "long" => "LONG", _ => "ULONG",
    };
}

function tokenText(kind: u32): str {
    return match (kind) {
        _ if (kind == Tok.EqualEqual as u32) => "==",
        _ if (kind == Tok.BangEqual as u32) => "!=",
        _ if (kind == Tok.Less as u32) => "<",
        _ if (kind == Tok.LessEqual as u32) => "<=",
        _ if (kind == Tok.Greater as u32) => ">",
        _ if (kind == Tok.GreaterEqual as u32) => ">=",
        _ if (kind == Tok.Amp as u32) => "&",
        _ if (kind == Tok.Pipe as u32) => "|",
        _ => "^",
    };
}

// The function of OpenCL for one of C.
function mathName(name: str): str {
    return match (name) {
        "sqrt" | "pow" | "floor" | "ceil" | "round" | "trunc" | "fabs" | "sin" | "cos" | "tan" | "asin" | "acos" | "atan" | "atan2" | "exp" | "log"
            | "log2" | "log10" | "hypot" | "cbrt" => name,
        _ => "",
    };
}

const PRELUDE: str = `#pragma OPENCL FP_CONTRACT OFF
#define uint8_t uchar
#define uint16_t ushort
#define uint32_t uint
#define uint64_t ulong
#define uintptr_t ulong
#define int8_t char
#define int16_t short
#define int32_t int
#define int64_t long
#define intptr_t long
#define __builtin_inf() INFINITY
#define __builtin_nan(text) NAN
typedef struct { global uchar *ptr; ulong len; } doom_slice;
#define DOOM_SMALL(T, W) \\
static int doom_add_##T(T a, T b, T *r) { long v = (long)a + (long)b; *r = (T)v; return (long)*r != v; } \\
static int doom_sub_##T(T a, T b, T *r) { long v = (long)a - (long)b; *r = (T)v; return (long)*r != v; } \\
static int doom_mul_##T(T a, T b, T *r) { W v = (W)a * (W)b; *r = (T)v; return (W)*r != v; }
DOOM_SMALL(char, long)
DOOM_SMALL(uchar, long)
DOOM_SMALL(short, long)
DOOM_SMALL(ushort, long)
DOOM_SMALL(int, long)
DOOM_SMALL(uint, ulong)
static int doom_add_ulong(ulong a, ulong b, ulong *r) { *r = a + b; return *r < a; }
static int doom_sub_ulong(ulong a, ulong b, ulong *r) { *r = a - b; return a < b; }
static int doom_mul_ulong(ulong a, ulong b, ulong *r) { *r = a * b; return mul_hi(a, b) != 0; }
static int doom_add_long(long a, long b, long *r) { *r = (long)((ulong)a + (ulong)b); return ((a ^ *r) & (b ^ *r)) < 0; }
static int doom_sub_long(long a, long b, long *r) { *r = (long)((ulong)a - (ulong)b); return ((a ^ b) & (a ^ *r)) < 0; }
static int doom_mul_long(long a, long b, long *r) { *r = (long)((ulong)a * (ulong)b); return mul_hi(a, b) != (*r >> 63); }
`;

const PRELUDE_DOUBLE: str = `#pragma OPENCL EXTENSION cl_khr_fp64 : enable
`;
