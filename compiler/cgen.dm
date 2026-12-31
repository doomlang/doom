// C11 output. The text does not depend on the target, because everything
// that differs between systems lives in the C runtime.
import { EXTERN_C, Kind, UNION, VARIADIC } from "./ast.dm";
import { Compiler, InstanceKind, NO_METHOD } from "./compiler.dm";
import { floatOf } from "./comptime.dm";
import { KernelText } from "./kernel.dm";
import { Lent } from "./share.dm";
import { Tok } from "./lexer.dm";
import { Body, Instruction, Op, OperandKind, Place, Projection } from "./mir.dm";
import { EMPTY } from "./symbols.dm";
import { BOOL, ERROR, F32, I128, I32, NEVER, STR, TypeKind, U128, U8, VOID } from "./types.dm";
import { Piece, splitProgram, Symbol, symbolKey } from "./units.dm";
import { replace } from "std/memory";
import { parallelMap } from "std/thread";

// Instructions of the functions that one task writes.
const RANGE_SIZE: usize = 5000;

// What a task wrote and requested.
struct Written {
    pieces: Vector<Piece>;
    destroyed: Vector<u32>;
    wrapped: Vector<u32>;
    declarations: Vector<Piece>;
    releases: Vector<Piece>;
    problems: Vector<(u32, String)>;
}

struct Emitter {
    compiler: &Compiler;
    // Errors with the nodes they belong to.
    problems: Vector<(u32, String)>;
    out: String;
    // Progress of type definitions: 0 new, 1 started, 2 done.
    defined: Vector<u8>;
    // Types whose destructor is needed, in order of discovery.
    destroyed: Vector<u32>;
    destroys: Map<u32, bool>;
    // Functions that need a wrapper with an environment parameter.
    wrapped: Vector<u32>;
    wraps: Map<u32, bool>;
    // Methods with a wrapper for dynamic calls.
    receivers: Map<u32, bool>;
    // Types and prototypes in an order that C accepts.
    declarations: Vector<Piece>;
    // Definitions of values computed at compile time, and the element types
    // of the memory blocks they use.
    constants: Vector<String>;
    blockTypes: Map<u64, u32>;
    releases: Vector<Piece>;
    // Places moved out of a local of the current function.
    moved: Vector<u32>;
    // Prefix of the flags that track ownership in the current function.
    flags: str;
    // Whether failures of the current function belong to its caller.
    tracked: bool;
    // Resume points of the current async function.
    resumes: u32;
    // Names of the locals of the current function.
    names: Vector<String>;
    // Whether to describe source lines for debuggers.
    debug: bool;
    lastLine: u32;
    lastFile: u32;
    // Whether the program consists of several C files.
    split: bool;
    // Linkage of names that other programs cannot see.
    scope: str;

    function new(compiler: &Compiler, debug: bool, split: bool): Emitter {
        return Emitter {
            compiler: compiler,
            problems: Vector.new(),
            out: String.new(),
            defined: Vector.new(),
            destroyed: Vector.new(),
            destroys: Map.new(),
            wrapped: Vector.new(),
            wraps: Map.new(),
            receivers: Map.new(),
            declarations: Vector.new(),
            constants: Vector.new(),
            blockTypes: Map.new(),
            releases: Vector.new(),
            moved: Vector.new(),
            names: Vector.new(),
            flags: "",
            tracked: false,
            resumes: 0,
            debug: debug,
            lastLine: 0,
            lastFile: NO_FILE,
            split: split,
            scope: split ? "DOOM_HIDDEN " : "static ",
        };
    }

    // Types

    function typeName(self: &Emitter, id: u32): String {
        const ty = self.compiler.types.get(id);
        const simple = match (ty.kind) {
            Void | Never | Error | Null => "void",
            Bool => "bool",
            I8 => "int8_t",
            I16 => "int16_t",
            I32 => "int32_t",
            I64 => "int64_t",
            Isize => "intptr_t",
            U8 => "uint8_t",
            U16 => "uint16_t",
            U32 => "uint32_t",
            U64 => "uint64_t",
            Usize => "uintptr_t",
            F32 => "float",
            F64 => "double",
            Str => "doom_str",
            I128 => "__int128",
            U128 => "unsigned __int128",
            Slice => "doom_slice",
            Function => "doom_closure",
            Dyn => "doom_dyn",
            _ => "",
        };
        if (simple.length > 0) { return String.from(simple); }
        if (ty.kind == TypeKind.Reference || ty.kind == TypeKind.Pointer) {
            const inner = self.compiler.types.argument(id, 0);
            if (self.compiler.types.kind(inner) == TypeKind.Dyn) { return String.from("doom_dyn"); }
            const name = self.typeName(inner);
            return `${name}*`;
        }
        return self.definedName(id);
    }

    // Name of a type with a C definition. Debuggers show the source name.
    private function definedName(self: &Emitter, id: u32): String {
        const kind = self.compiler.types.kind(id);
        let name = `T${id}`;
        if (!self.debug || kind != TypeKind.Struct && kind != TypeKind.Enum) { return name; }
        name.push("_");
        pushPlain(&mut name, &self.compiler.describe(id));
        return name;
    }

    private function fieldName(self: &Emitter, type: u32, index: u32): String {
        if (!self.debug || self.compiler.types.kind(type) != TypeKind.Struct) { return `p${index}`; }
        const fields = self.compiler.ast.get(self.compiler.types.get(type).data).c;
        const name = self.compiler.text(self.compiler.ast.get(self.compiler.ast.item(fields, index)).a);
        return isSafeName(name) ? String.from(name) : `${name}_`;
    }

    // Define the types a type contains by value, then the type itself.
    function define(self: &mut Emitter, id: u32): void {
        self.defined.resize(self.compiler.types.list.length, 0);
        const state = self.defined[id as usize];
        const ty = self.compiler.types.get(id);
        if (state == 2) { return; }
        if (state == 1) {
            const name = self.compiler.describe(id);
            self.problems.push((ty.data, `${name} contains itself, store it behind a Box`));
            return;
        }
        const named = ty.kind == TypeKind.Array || ty.kind == TypeKind.Tuple || ty.kind == TypeKind.Struct
            || ty.kind == TypeKind.Enum || ty.kind == TypeKind.ForeignFunction || ty.kind == TypeKind.Simd;
        if (!named) {
            self.defined[id as usize] = 2;
            return;
        }
        self.defined[id as usize] = 1;
        let text = String.new();
        match (ty.kind) {
            Array => {
                const element = self.compiler.types.argument(id, 0);
                self.define(element);
                text = `struct ${self.definedName(id)} { ${self.typeName(element)} at[${ty.data}]; };\n`;
            },
            Simd => {
                // The alignment of one lane allows vectors anywhere in memory.
                const element = self.typeName(self.compiler.types.argument(id, 0));
                const size = `${ty.data} * sizeof(${element})`;
                text = `typedef ${element} T${id} __attribute__((vector_size(${size}), aligned(sizeof(${element}))));\n`;
            },
            ForeignFunction => {
                const list = self.compiler.types.argumentList(id);
                let params = String.new();
                for (const i of 0..list.length - 1) {
                    self.define(list[i]);
                    if (i > 0) { params.push(", "); }
                    params.push(self.typeName(list[i]));
                }
                const result = list[list.length - 1];
                self.define(result);
                text = `typedef ${self.typeName(result)} (*T${id})(${params.length == 0 ? "void" : params.asStr()});\n`;
            },
            Enum => {
                let variants = String.new();
                for (const v of 0..self.compiler.fieldCount(id)) {
                    const payload = self.compiler.shapes.partsOf(id, v);
                    if (payload.length == 0) { continue; }
                    variants.push(`struct { ${self.fields(payload, ERROR)}} v${v}; `);
                }
                const union_ = variants.length == 0 ? String.new() : `union { ${variants}} u; `;
                text = `struct ${self.definedName(id)} { ${self.compiler.shapes.tagType(id)} tag; ${union_}};\n`;
            },
            _ => {
                const items = self.compiler.shapes.partsOf(id, 0);
                text = self.compiler.isUnion(id)
                    ? `struct ${self.definedName(id)} { union { ${self.fields(items, id)}}; };\n` : `struct ${self.definedName(id)} { ${self.fields(items, id)}};\n`;
            },
        }
        self.declare(Symbol.Type, id, text);
        self.defined.resize(self.compiler.types.list.length, 0);
        self.defined[id as usize] = 2;
    }

    private function fields(self: &mut Emitter, items: []u32, owner: u32): String {
        let text = String.new();
        for (const i of 0..items.length) {
            self.define(items[i]);
            text.push(`${self.typeName(items[i])} ${self.fieldName(owner, i as u32)}; `);
        }
        return text;
    }

    // Functions

    function functionName(self: &Emitter, id: u32): String {
        const instance = &self.compiler.instances[id as usize];
        const node = self.compiler.ast.get(instance.node);
        if (instance.exported) { return self.compiler.text(node.a).toString(); }
        let name = `f${id}_`;
        pushPlain(&mut name, &instance.name);
        return name;
    }

    private function signature(self: &Emitter, id: u32, name: str, environment: bool, names: []String): String {
        const params = self.compiler.instances[id as usize].parameters.clone();
        const isGlobal = self.compiler.instances[id as usize].kind == InstanceKind.Global;
        const result = isGlobal ? VOID : self.compiler.instances[id as usize].result;
        let text = String.new();
        if (environment) { text.push("void *env"); }
        for (const i of 0..params.length) {
            if (text.length > 0) { text.push(", "); }
            const name = names.length > 0 ? names[i + 1].asStr() : "";
            if (name.length > 0) {
                text.push(`${self.typeName(params[i])} ${name}`);
            } else {
                text.push(`${self.typeName(params[i])} l${i + 1}`);
            }
        }
        if (text.length == 0 && (environment || !self.compiler.isTracked(id))) { text.push("void"); }
        const declaration = self.compiler.ast.get(self.compiler.instances[id as usize].node);
        if (declaration.kind == Kind.Function && (self.compiler.ast.functionInfo(declaration).flags & VARIADIC) != 0) {
            text.push(", ...");
        }
        if (!environment && self.compiler.isTracked(id)) { text.push(params.length == 0 ? "const char *place$" : ", const char *place$"); }
        return `${self.typeName(result)} ${name}(${text})`;
    }

    private function prototype(self: &Emitter, id: u32, names: []String): String {
        const kind = self.compiler.instances[id as usize].kind;
        const exported = self.compiler.instances[id as usize].exported;
        const name = self.functionName(id);
        const text = self.signature(id, &name, kind == InstanceKind.Closure, names);
        return kind == InstanceKind.Foreign ? `extern ${text}` : exported ? `DOOM_EXPORT ${text}` : `${self.scope}${text}`;
    }

    // "file:line:column" as a C string.
    private function location(self: &Emitter, node: u32): String {
        return self.tracked ? String.from("place$") : self.written(node);
    }

    // The arguments of a call of a function. Some also take a location.
    private function call(self: &Emitter, id: u32, arguments: str, place: str): String {
        const separator = arguments.isEmpty() ? "" : ", ";
        return self.compiler.isTracked(id) ? `${self.functionName(id)}(${arguments}${separator}${place})` : `${self.functionName(id)}(${arguments})`;
    }

    private function written(self: &Emitter, node: u32): String {
        return quoted(&self.compiler.sources.place(self.compiler.ast.get(node).start));
    }

    // Places and operands

    private function place(self: &Emitter, body: &Body, id: u32): String {
        const place = body.place(id);
        return self.partial(body, place, place.count);
    }

    // Text of a place without its last steps.
    private function partial(self: &Emitter, body: &Body, place: Place, count: u32): String {
        let text = place.isGlobal ? `g${place.local}` : self.names[place.local as usize].clone();
        let type = place.isGlobal
            ? self.compiler.instances[place.local as usize].result
            : body.locals[place.local as usize].type;
        for (const i of 0..count) {
            const step = body.step(place, i);
            const kind = self.compiler.types.kind(type);
            text = match (step.kind) {
                Capture => `(*(${self.typeName(step.type)}*)((void**)env)[${step.index}])`,
                // References to dynamic values are already fat pointers.
                Dereference => self.compiler.types.kind(step.type) == TypeKind.Dyn ? text : `(*${text})`,
                Field => {
                    if (kind == TypeKind.Slice || kind == TypeKind.Str) {
                        step.index == 1 ? `${text}.len` : `((${self.typeName(step.type)})${text}.ptr)`
                    } else {
                        `${text}.${self.fieldName(type, step.index)}`
                    }
                },
                Payload => `${text}.u.v${step.variant}.p${step.index}`,
                Index => {
                    const at = self.operand(body, step.index);
                    if (kind == TypeKind.Slice) {
                        `((${self.typeName(step.type)}*)${text}.ptr)[${at}]`
                    } else if (kind == TypeKind.Array) {
                        `${text}.at[${at}]`
                    } else if (kind == TypeKind.Str) {
                        `${text}.ptr[${at}]`
                    } else {
                        `${text}[${at}]`
                    }
                },
            };
            type = step.type;
        }
        return text;
    }

    private function operand(self: &Emitter, body: &Body, id: u32): String {
        const operand = body.operand(id);
        const name = self.typeName(operand.type);
        return match (operand.kind) {
            None => String.from("0"),
            Copy | Move => self.place(body, operand.value as u32),
            Integer => {
                if (operand.type == I128) { return `((__int128)(int64_t)${operand.value}u)`; }
                if (operand.type == BOOL) { return String.from(operand.value == 0 ? "false" : "true"); }
                `((${name})${operand.value}${operand.value > 0xFFFFFFFF ? "ull" : "u"})`
            },
            Float => {
                const text = self.compiler.text(operand.value as u32);
                `((${name})${text}${operand.type == F32 ? "f" : ""})`
            },
            Text => {
                const text = self.compiler.text(operand.value as u32);
                `DOOM_STR(${quoted(text)}, ${text.length})`
            },
            CText => `((uint8_t*)${quoted(self.compiler.text(operand.value as u32))})`,
            Zero => {
                const kind = self.compiler.types.kind(operand.type);
                if (kind == TypeKind.Pointer || kind == TypeKind.ForeignFunction) { return `((${name})0)`; }
                kind == TypeKind.Void || kind == TypeKind.Never ? String.from("0") : `((${name}){0})`
            },
        };
    }

    private function line(self: &mut Emitter, text: str): void {
        if (!self.debug) { self.out.push("    "); }
        self.out.push(text);
        // A new line in C would count as the next source line.
        self.out.push(self.debug ? " " : "\n");
    }

    // Destruction

    // Request the destructor of a type and return its name.
    private function destructor(self: &mut Emitter, type: u32): String {
        if (!self.destroys.has(type)) {
            self.destroys.set(type, true);
            self.destroyed.push(type);
        }
        return `d${type}`;
    }

    // Request a wrapper of a function that is used as a closure.
    private function wrap(self: &mut Emitter, id: u32): void {
        if (self.wraps.set(id, true) == null) { self.wrapped.push(id); }
    }

    // Destroy the parts of a local that were not moved out of it.
    private function destroy(self: &mut Emitter, body: &Body, place: Place, count: u32, text: str, type: u32): void {
        if (!self.compiler.shapes.needsDrop(type)) { return; }
        let exact: usize = self.moved.length;
        let inside = false;
        for (const i of 0..self.moved.length) {
            const other = body.place(self.moved[i]);
            if (!body.isPrefix(place, count, other)) { continue; }
            if (other.count == count) { exact = i; } else { inside = true; }
        }
        const guarded = exact < self.moved.length;
        if (guarded) { self.line(`if (!${self.flags}m${exact}) {`); }
        if (!inside) {
            const name = self.destructor(type);
            self.line(`${name}(&${text});`);
        } else {
            self.destroyParts(body, place, count, text, type);
        }
        if (guarded) { self.line("}"); }
    }

    private function destroyParts(self: &mut Emitter, body: &Body, place: Place, count: u32, text: str, type: u32): void {
        // Paths below this place are described by extending it.
        const kind = self.compiler.types.kind(type);
        if (kind == TypeKind.Enum) {
            for (const v of 0..self.compiler.fieldCount(type)) {
                const payload = self.compiler.shapes.partsOf(type, v);
                if (payload.length == 0) { continue; }
                self.line(`if (${text}.tag == ${self.compiler.shapes.tag(type, v)}) {`);
                for (const i of 0..payload.length) {
                    const part = `${text}.u.v${v}.p${i}`;
                    self.destroyPart(body, place, count, Projection.Payload, i as u32, v, &part, payload[i]);
                }
                self.line("}");
            }
            return;
        }
        const total = kind == TypeKind.Tuple ? self.compiler.types.get(type).count : self.compiler.fieldCount(type);
        for (const i of 0..total) {
            const part = `${text}.${self.fieldName(type, i)}`;
            const inner = kind == TypeKind.Tuple ? self.compiler.types.argument(type, i) : self.compiler.shapes.partsOf(type, 0)[i];
            self.destroyPart(body, place, count, Projection.Field, i, 0, &part, inner);
        }
    }

    private function destroyPart(
        self: &mut Emitter, body: &Body, place: Place, count: u32, kind: Projection, index: u32, variant: u32, text: str, type: u32,
    ): void {
        // Continue along a moved path that takes this step, if there is one.
        for (const i of 0..self.moved.length) {
            const other = body.place(self.moved[i]);
            if (other.count <= count || !body.isPrefix(place, count, other)) { continue; }
            const step = body.step(other, count);
            if (step.kind == kind && step.index == index && step.variant == variant) {
                self.destroy(body, other, count + 1, text, type);
                return;
            }
        }
        if (self.compiler.shapes.needsDrop(type)) {
            const name = self.destructor(type);
            self.line(`${name}(&${text});`);
        }
    }

    private function findMoves(self: &mut Emitter, body: &Body): void {
        self.moved.clear();
        for (const operand of &body.operands) {
            if (operand.kind != OperandKind.Move) { continue; }
            const id = operand.value as u32;
            const place = body.place(id);
            if (place.count == 0 || !body.isOwned(place)) { continue; }
            if (!self.compiler.shapes.needsDrop(place.type)) { continue; }
            if (self.movedIndex(body, place) == self.moved.length) { self.moved.push(id); }
        }
    }

    private function movedIndex(self: &Emitter, body: &Body, place: Place): usize {
        for (const i of 0..self.moved.length) {
            const other = body.place(self.moved[i]);
            if (other.count == place.count && body.isPrefix(place, place.count, other)) { return i; }
        }
        return self.moved.length;
    }

    // Clear the ownership of a moved operand.
    private function released(self: &mut Emitter, body: &Body, id: u32): void {
        const operand = body.operand(id);
        if (operand.kind != OperandKind.Move) { return; }
        const place = body.place(operand.value as u32);
        if (!self.compiler.shapes.needsDrop(place.type) || !body.isOwned(place)) { return; }
        if (place.count == 0) {
            self.line(`${self.flags}v${place.local} = 0;`);
        } else {
            self.line(`${self.flags}m${self.movedIndex(body, place)} = 1;`);
        }
    }

    // A place received a new value, so nothing below it is moved.
    private function restored(self: &mut Emitter, body: &Body, place: Place): void {
        for (const i of 0..self.moved.length) {
            if (body.isPrefix(place, place.count, body.place(self.moved[i]))) { self.line(`${self.flags}m${i} = 0;`); }
        }
    }

    // Bodies

    function function(self: &mut Emitter, id: u32, body: &Body): void {
        self.tracked = self.compiler.isTracked(id);
        self.findMoves(body);
        self.nameLocals(body);
        const names = replace(&mut self.names, Vector.new());
        const text = self.prototype(id, &names);
        self.names = names;
        if (body.resumable) {
            self.resumableFunction(id, body, &text);
            return;
        }
        self.lastFile = NO_FILE;
        self.mark(self.compiler.instances[id as usize].node);
        self.line(`${text} {`);
        for (const i of 0..body.locals.length) {
            const local = body.locals[i];
            const isParameter = i > 0 && i <= body.parameters as usize;
            if (!isParameter && local.type != VOID && local.type != NEVER && local.type != ERROR) {
                self.line(`${self.typeName(local.type)} ${self.names[i]};`);
            }
            if (local.needsDrop) { self.line(`bool v${i} = 0;`); }
        }
        for (const i of 0..self.moved.length) { self.line(`bool m${i} = 0;`); }
        for (const instruction of &body.code) {
            self.mark(instruction.node);
            self.instruction(body, *instruction);
        }
        self.out.push("}\n");
        const kernel = self.compiler.kernels.get(&id);
        if (kernel != null) { self.dispatcher(id, kernel!); }
    }

    // A function that calls a kernel for a range of indices. The runtime gets
    // the text for graphics cards and a function that does the same here.
    private function dispatcher(self: &mut Emitter, id: u32, kernel: &KernelText): void {
        const parameters = &self.compiler.instances[id].parameters;
        const (name, place) = (self.functionName(id), self.written(self.compiler.instances[id].node));
        let (head, fields, names, passed, items) = (String.new(), String.new(), String.new(), String.new(), String.new());
        for (const i of 1..parameters.length) {
            const type = parameters[i];
            const isSlice = self.compiler.types.kind(type) == TypeKind.Slice;
            head.push(`, ${self.typeName(type)} a${i}`);
            fields.push(`${self.typeName(type)} a${i}; `);
            names.push(`a${i}, `);
            passed.push(`, p->a${i}`);
            if (isSlice) {
                const inner = self.compiler.types.argument(type, 0);
                // Atomic numbers change through shared slices too.
                const isShared = !self.compiler.types.isMutable(type) && !self.compiler.isAtomic(inner);
                items.push(`{a${i}.ptr, a${i}.len, a${i}.len * sizeof(${self.typeName(inner)}), ${isShared ? 1 : 2}}, `);
            } else {
                items.push(`{&a${i}, 0, sizeof a${i}, 0}, `);
            }
        }
        const isTracked = self.compiler.isTracked(id);
        self.declare(Symbol.Block, id, `${self.scope}void x${id}(uintptr_t count${head}, const char *place);\n`);
        self.line(`typedef struct { ${fields}char end; } B${id};`);
        self.line(`static void b${id}(void *env, uintptr_t from, uintptr_t to) {`);
        self.line(`B${id} *p = env; (void)p;`);
        self.line(`for (uintptr_t i = from; i < to; i++) ${name}(i${passed}${isTracked ? `, ${place}` : String.new()});`);
        self.line("}");
        self.line(`${self.scope}void x${id}(uintptr_t count${head}, const char *place) {`);
        let failures = String.new();
        for (const failure of &kernel.failures) { failures.push(`{${quoted(&failure.0)}, ${quoted(&failure.1)}}, `); }
        self.line(`static const doom_kernel_failure failures[] = {{0, 0}, ${failures}};`);
        self.line(`static doom_kernel kernel = {${quoted(&kernel.source)}, failures, ${kernel.usesDouble}, 0, 0, 0, 0};`);
        self.line(`doom_kernel_argument arguments[] = {${items}{0, 0, 0, 0}};`);
        self.line(`B${id} own = {${names}0};`);
        self.line(`doom_rt_dispatch(&kernel, count, arguments, ${parameters.length - 1}, b${id}, &own, place);`);
        self.out.push("}\n");
    }

    // The locals of an async function live in the heap block of its closure.
    // Each call continues at the point where the last one left.
    private function resumableFunction(self: &mut Emitter, id: u32, body: &Body, prototype: str): void {
        let fields = String.new();
        for (const i of 0..body.locals.length) {
            const local = body.locals[i];
            if (local.needsDrop) { fields.push(`bool v${i}; `); }
            if (i == 1 || local.type == VOID || local.type == NEVER || local.type == ERROR) { continue; }
            fields.push(`${self.typeName(local.type)} ${self.names[i]}; `);
            self.names[i] = `F->${self.names[i]}`;
        }
        for (const i of 0..self.moved.length) { fields.push(`bool m${i}; `); }
        self.declare(Symbol.Frame, id, `typedef struct { ${fields}uint32_t s0; } R${id};\n${self.scope}void y${id}(R${id} *F);\n`);

        self.flags = "F->";
        self.resumes = 0;
        self.lastFile = NO_FILE;
        const before = self.take();
        for (const instruction of &body.code) {
            self.mark(instruction.node);
            self.instruction(body, *instruction);
        }
        const code = self.take();
        // Dropping an unfinished future destroys what is live at that point.
        for (const n of 0..body.locals.length) {
            const local = body.locals.length - 1 - n;
            if (!body.locals[local].needsDrop) { continue; }
            const type = body.locals[local].type;
            self.line(`if (F->v${local}) {`);
            self.destroy(body, Place { local: local as u32, isGlobal: false, type: type, first: 0, count: 0 }, 0, &self.names[local].clone(), type);
            self.line("}");
        }
        const drops = self.take();
        self.release(Symbol.Frame, id, `${self.scope}void y${id}(R${id} *F) {\n${drops}}\n`);
        self.flags = "";

        self.out = before;
        self.mark(self.compiler.instances[id as usize].node);
        self.line(`${prototype} {`);
        self.line(`R${id} *F = &((E${id} *)((doom_block *)env - 1))->frame;`);
        self.line("switch (F->s0) {");
        for (const i of 1..self.resumes + 1) { self.line(`case ${i}: goto S${i};`); }
        self.line("default: F->s0 = UINT32_MAX;");
        self.line("}");
        self.out.push(&code);
        self.out.push("}\n");
    }

    // Start a source line for debuggers.
    private function mark(self: &mut Emitter, node: u32): void {
        if (!self.debug || node == 0) { return; }
        const hint = self.lastFile == NO_FILE ? (0 as usize, 0 as u32) : (self.lastFile as usize, self.lastLine);
        const (file, line) = self.compiler.sources.lineAt(self.compiler.ast.get(node).start, hint);
        if (line == self.lastLine && file as u32 == self.lastFile) { return; }
        self.lastLine = line;
        self.out.push(`\n#line ${line}`);
        if (file as u32 != self.lastFile) {
            self.lastFile = file as u32;
            self.out.push(` ${quoted(&self.compiler.sources.files[file].path)}`);
        }
        self.out.push("\n");
    }

    // Keep source names in debug builds when they are unique and safe in C.
    private function nameLocals(self: &mut Emitter, body: &Body): void {
        self.names.clear();
        let seen = Map<u32, bool>.new();
        for (const i of 0..body.locals.length) {
            const local = body.locals[i];
            if (!self.debug || local.name == EMPTY) {
                self.names.push(`l${i}`);
                continue;
            }
            const text = self.compiler.text(local.name);
            const unique = seen.set(local.name, true) == null && isSafeName(text);
            self.names.push(unique ? String.from(text) : `${text}_${i}`);
        }
    }

    private function list(self: &Emitter, body: &Body, id: u32, first: str): String {
        let text = String.from(first);
        for (const i of 0..body.count(id)) {
            if (text.length > 0) { text.push(", "); }
            text.push(self.operand(body, body.item(id, i)));
        }
        return text;
    }

    private function releasedList(self: &mut Emitter, body: &Body, id: u32): void {
        for (const i of 0..body.count(id)) { self.released(body, body.item(id, i)); }
    }

    // Function pointer type for a call with an extra first argument.
    private function callType(self: &Emitter, body: &Body, result: u32, id: u32): String {
        let text = `${self.typeName(result)}(*)(void*`;
        for (const i of 0..body.count(id)) { text.push(`, ${self.typeName(body.operand(body.item(id, i)).type)}`); }
        text.push(")");
        return text;
    }

    private function instruction(self: &mut Emitter, body: &Body, i: Instruction): void {
        const dest = i.dest == 0 ? String.new() : self.place(body, i.dest);
        const type = body.place(i.dest).type;
        const store = i.dest == 0 ? String.new() : `${dest} = `;
        match (i.op) {
            Assign => {
                self.line(`${store}${self.operand(body, i.a)};`);
                self.released(body, i.a);
                const place = body.place(i.dest);
                if (place.count > 0 && body.isOwned(place)) { self.restored(body, place); }
            },
            Unary => {
                const value = self.operand(body, i.a);
                if (i.kind == Tok.Bang as u32) {
                    self.line(`${store}!${value};`);
                } else if (i.kind == Tok.Tilde as u32) {
                    self.line(`${store}(${self.typeName(type)})~${value};`);
                } else if (self.compiler.types.isFloat(type) || self.compiler.types.kind(type) == TypeKind.Simd) {
                    self.line(`${store}-${value};`);
                } else {
                    self.checked("sub", `((${self.typeName(type)})0)`, value, &dest, type, i.node);
                }
            },
            Binary => { self.binary(body, i, &dest, type); },
            Cast => { self.cast(body, i, &dest, type); },
            Borrow => {
                const place = body.place(i.a);
                const text = self.place(body, i.a);
                const isDynamic = self.compiler.types.kind(place.type) == TypeKind.Dyn;
                self.line(isDynamic ? `${store}${text};` : `${store}(${self.typeName(type)})&${text};`);
            },
            Aggregate => { self.aggregate(body, i, &dest, type); },
            Slice => {
                const base = self.operand(body, i.a);
                const from = self.operand(body, i.b);
                const to = self.operand(body, i.c);
                const place = self.location(i.node);
                if (type == STR) {
                    self.line(`${store}doom_rt_str_range(${base}, ${from}, ${to}, ${place});`);
                } else {
                    const element = self.typeName(self.compiler.types.argument(type, 0));
                    self.line(`${store}doom_rt_slice_range(${base}, ${from}, ${to}, sizeof(${element}), ${place});`);
                }
            },
            Tag => { self.line(`${store}${self.place(body, i.a)}.tag;`); },
            Call => {
                const arguments = self.list(body, i.b, "");
                if (i.kind == 1) {
                    self.line(`x${i.a}(${arguments}, ${self.location(i.node)});`);
                    return;
                }
                self.line(`${store}${self.call(i.a, &arguments, &self.location(i.node))};`);
                self.releasedList(body, i.b);
            },
            CallValue => {
                const callee = self.operand(body, i.a);
                const foreign = self.compiler.types.kind(body.operand(i.a).type) == TypeKind.ForeignFunction;
                if (foreign) {
                    self.line(`${store}${callee}(${self.list(body, i.b, "")});`);
                } else {
                    const arguments = self.list(body, i.b, `${callee}.env`);
                    self.line(`${store}((${self.callType(body, type, i.b)})${callee}.code)(${arguments});`);
                }
                self.releasedList(body, i.b);
            },
            CallMethod => {
                const callee = self.operand(body, i.a);
                const arguments = self.list(body, i.b, `${callee}.data`);
                self.line(`${store}((${self.callType(body, type, i.b)})${callee}.table[${i.c}])(${arguments});`);
                self.releasedList(body, i.b);
            },
            Intrinsic => {
                self.intrinsic(body, i, &dest, type);
                self.releasedList(body, i.b);
            },
            MakeClosure => {
                const kind = self.compiler.instances[i.a as usize].kind;
                const name = self.functionName(i.a);
                if (self.compiler.types.kind(type) == TypeKind.ForeignFunction) {
                    self.line(`${store}(${self.definedName(type)})${name};`);
                } else if (kind == InstanceKind.Closure && i.kind == 1) {
                    self.ownedClosure(body, i, &dest, &name);
                } else if (kind == InstanceKind.Closure) {
                    const environment = i.b == 0 ? String.from("0") : self.operand(body, i.b);
                    self.line(`${store}(doom_closure){(void*)${name}, ${environment}};`);
                } else {
                    self.wrap(i.a);
                    self.line(`${store}(doom_closure){(void*)w${i.a}, 0};`);
                }
            },
            MakeDyn => { self.line(`${store}(doom_dyn){(void*)${self.operand(body, i.a)}, table${i.b}};`); },
            CheckIndex => {
                self.line(`doom_rt_index(${self.operand(body, i.a)}, ${self.operand(body, i.b)}, ${self.location(i.node)});`);
            },
            Trap => { self.line(`doom_rt_trap(${quoted(self.compiler.text(i.a))}, ${self.location(i.node)});`); },
            TrapUnless => {
                const test = self.operand(body, i.a);
                self.line(`if (!${test}) doom_rt_trap(${quoted(self.compiler.text(i.b))}, ${self.location(i.node)});`);
            },
            Empty => {},
            Live => {
                const place = body.place(i.dest);
                self.line(`${self.flags}v${place.local} = 1;`);
                self.restored(body, place);
            },
            Drop => {
                const place = body.place(i.dest);
                self.line(`if (${self.flags}v${place.local}) {`);
                self.line(`${self.flags}v${place.local} = 0;`);
                self.destroy(body, place, 0, &dest, type);
                self.line("}");
            },
            DropValue => {
                const place = body.place(i.dest);
                if (body.isOwned(place)) {
                    self.destroy(body, place, place.count, &dest, type);
                } else {
                    const name = self.destructor(type);
                    self.line(`${name}(&${dest});`);
                }
            },
            End => {},
            Label => { if (body.labels[i.a as usize]) { self.out.push(`L${i.a}:;\n`); } },
            Jump => { self.line(`goto L${i.a};`); },
            Branch => { self.line(`if (!${self.operand(body, i.a)}) goto L${i.b};`); },
            Suspend => {
                self.resumes += 1;
                self.line(`F->s0 = ${self.resumes}; return (${self.typeName(body.result)}){0};`);
                self.out.push(`S${self.resumes}:;\n`);
            },
            Return if (body.resumable) => { self.line("return F->l0;"); },
            Return => { self.line(body.result == VOID || body.result == NEVER ? "return;" : "return l0;"); },
            Unreachable => { self.line("__builtin_unreachable();"); },
        }
    }

    // Async bodies are lowered before the functions that create them are emitted.
    private function isResumable(self: &Emitter, id: u32): bool {
        return match (&self.compiler.instances[id as usize].body) {
            Some(body) => body.resumable,
            None => false,
        };
    }

    // Move captures into a block on the heap. Its slots point to the values,
    // so the body does not depend on how they were captured.
    private function ownedClosure(self: &mut Emitter, body: &Body, i: Instruction, dest: str, name: str): void {
        const count = body.count(i.c);
        const resumable = self.isResumable(i.a);
        if (count == 0 && !resumable) {
            self.line(`${dest} = (doom_closure){(void*)${name}, 0};`);
            return;
        }
        let fields = String.new();
        let drops = String.new();
        for (const n of 0..count) {
            const type = body.operand(body.item(i.c, n)).type;
            fields.push(`${self.typeName(type)} p${n}; `);
            if (self.compiler.shapes.needsDrop(type)) { drops.push(` ${self.destructor(type)}(&p->p${n});`); }
        }
        const block = `E${i.a}`;
        self.declare(Symbol.Block, i.a, `typedef struct { doom_block head; void *slots[${count.max(1)}]; ${fields}${resumable ? `R${i.a} frame; ` : String.new()}} ${block};\n${self.scope}void x${i.a}(void *env);\n`);
        // The first call moves the captures into the frame.
        const release = resumable ? ` if (p->frame.s0) y${i.a}(&p->frame); else {${drops} }` : drops;
        self.release(Symbol.Block, i.a, `${self.scope}void x${i.a}(void *env) { ${block} *p = env;${release} doom_rt_release(p, sizeof *p, _Alignof(${block})); }\n`);
        self.line(`{ ${block} *block = doom_rt_allocate(sizeof(${block}), _Alignof(${block}));`);
        self.line(`if (!block) doom_rt_trap("out of memory", ${self.location(i.node)});`);
        self.line(`block->head.destroy = x${i.a};`);
        if (resumable) { self.line("__builtin_memset(&block->frame, 0, sizeof block->frame);"); }
        for (const n of 0..count) {
            self.line(`block->p${n} = ${self.operand(body, body.item(i.c, n))}; block->slots[${n}] = &block->p${n};`);
        }
        self.line(`${dest} = (doom_closure){(void*)${name}, block->slots}; }`);
        self.releasedList(body, i.c);
    }

    // Arithmetic that traps on overflow.
    private function checked(self: &mut Emitter, name: str, left: str, right: str, dest: str, type: u32, node: u32): void {
        const place = self.location(node);
        if (name == "mul" && type == I128) {
            // Clang calls a helper that GCC's runtime library lacks.
            self.line(`if (DOOM_UNLIKELY(doom_rt_mul_i128(${left}, ${right}, &${dest}))) doom_rt_trap("integer overflow", ${place});`);
            return;
        }
        self.line(`if (DOOM_UNLIKELY(__builtin_${name}_overflow(${left}, ${right}, &${dest}))) doom_rt_trap("integer overflow", ${place});`);
    }

    private function binary(self: &mut Emitter, body: &Body, i: Instruction, dest: str, type: u32): void {
        const operator = operatorOf(i.kind);
        const a = self.operand(body, i.a);
        const b = self.operand(body, i.b);
        const inner = body.operand(i.a).type;
        const symbol = operator.text();
        const name = self.typeName(type);
        const comparison = type == BOOL && inner != BOOL || operator == Tok.EqualEqual || operator == Tok.BangEqual;
        if (comparison) {
            if (inner != STR) {
                self.line(`${dest} = ${a} ${symbol} ${b};`);
            } else if (operator == Tok.EqualEqual || operator == Tok.BangEqual) {
                self.line(`${dest} = ${operator == Tok.BangEqual ? "!" : ""}doom_rt_str_equal(${a}, ${b});`);
            } else {
                self.line(`${dest} = doom_rt_str_compare(${a}, ${b}) ${symbol} 0;`);
            }
            return;
        }
        if (self.compiler.types.kind(type) == TypeKind.Simd) {
            // The lanes of integer vectors wrap around.
            self.line(`${dest} = ${a} ${symbol} ${b};`);
            return;
        }
        if (self.compiler.types.isFloat(type)) {
            if (operator == Tok.Percent) {
                self.line(`${dest} = __builtin_fmod${type == F32 ? "f" : ""}(${a}, ${b});`);
            } else {
                self.line(`${dest} = ${a} ${symbol} ${b};`);
            }
            return;
        }
        const place = self.location(i.node);
        match (operator) {
            Plus => { self.checked("add", &a, &b, dest, type, i.node); },
            Minus => { self.checked("sub", &a, &b, dest, type, i.node); },
            Star => { self.checked("mul", &a, &b, dest, type, i.node); },
            Slash | Percent => {
                self.line(`if (DOOM_UNLIKELY(${b} == 0)) doom_rt_trap("division by zero", ${place});`);
                if (!self.compiler.types.isSigned(type)) {
                    self.line(`${dest} = (${name})(${a} ${symbol} ${b});`);
                } else if (operator == Tok.Slash) {
                    self.line(`if (${b} == -1) {`);
                    self.checked("sub", `((${name})0)`, &a, dest, type, i.node);
                    self.line(`} else ${dest} = (${name})(${a} / ${b});`);
                } else {
                    self.line(`${dest} = ${b} == -1 ? 0 : (${name})(${a} % ${b});`);
                }
            },
            LessLess => {
                self.line(`${dest} = (${name})((${type == I128 || type == U128 ? "unsigned __int128" : "uint64_t"})${a} << doom_rt_shift((uint64_t)${b}, 8 * sizeof(${name}), ${place}));`);
            },
            GreaterGreater => {
                self.line(`${dest} = (${name})(${a} >> doom_rt_shift((uint64_t)${b}, 8 * sizeof(${name}), ${place}));`);
            },
            _ => { self.line(`${dest} = (${name})(${a} ${symbol} ${b});`); },
        }
    }

    // Whether every value of one integer type fits another on all targets.
    private function widens(self: &Emitter, from: u32, to: u32): bool {
        const types = &self.compiler.types;
        if (from == to) { return true; }
        const least = pointerSized(types.kind(to)) ? 32 : types.bits(to);
        const most = types.bits(from);
        if (types.isSigned(from) != types.isSigned(to)) { return !types.isSigned(from) && most < least; }
        return most <= least;
    }

    private function cast(self: &mut Emitter, body: &Body, i: Instruction, dest: str, to: u32): void {
        const value = self.operand(body, i.a);
        const from = body.operand(i.a).type;
        const name = self.typeName(to);
        const place = self.location(i.node);
        const isInteger = self.compiler.types.isInteger(to);
        if (isInteger && self.compiler.types.isInteger(from)) {
            if (self.widens(from, to)) {
                self.line(`${dest} = (${name})${value};`);
            } else {
                self.line(`if (DOOM_UNLIKELY(__builtin_add_overflow(${value}, 0, &${dest}))) doom_rt_trap("integer cast out of range", ${place});`);
            }
            return;
        }
        if (isInteger && self.compiler.types.isFloat(from)) {
            const signed = self.compiler.types.isSigned(to);
            const wide = `(sizeof(${name}) == 8 ? ${signed ? "9223372036854775808.0" : "18446744073709551616.0"} : ${signed ? "2147483648.0" : "4294967296.0"})`;
            const (low, high) = match (self.compiler.types.kind(to)) {
                I8 => ("-129.0", "128.0"),
                U8 => ("-1.0", "256.0"),
                I16 => ("-32769.0", "32768.0"),
                U16 => ("-1.0", "65536.0"),
                I32 => ("-2147483649.0", "2147483648.0"),
                U32 => ("-1.0", "4294967296.0"),
                I64 => ("-9223372036854777856.0", "9223372036854775808.0"),
                U64 => ("-1.0", "18446744073709551616.0"),
                I128 => ("-170141183460469269510619166673045815296.0", "170141183460469231731687303715884105728.0"),
                U128 => ("-1.0", "340282366920938463463374607431768211456.0"),
                Isize => ("(sizeof(intptr_t) == 8 ? -9223372036854777856.0 : -2147483649.0)", wide.asStr()),
                _ => ("-1.0", wide.asStr()),
            };
            self.line(`${dest} = DOOM_FLOAT_TO_INT(${name}, ${value}, ${low}, ${high}, ${place});`);
            return;
        }
        const plain = match (self.compiler.types.kind(to)) { Slice | Str | Function | Struct | Enum => true, _ => false };
        const isPointer = self.compiler.types.kind(to) == TypeKind.Pointer && self.compiler.types.isInteger(from);
        const isDynamic = name == "doom_dyn";
        if (self.compiler.types.kind(to) == TypeKind.Function && self.compiler.types.kind(from) == TypeKind.Reference) {
            self.line(`${dest} = *${value};`);
            return;
        }
        self.line(`${dest} = ${plain || isDynamic ? "" : `(${name})`.asStr()}${isPointer ? "(uintptr_t)" : ""}${value};`);
    }

    private function aggregate(self: &mut Emitter, body: &Body, i: Instruction, dest: str, type: u32): void {
        const kind = self.compiler.types.kind(type);
        const name = self.typeName(type);
        const count = body.count(i.a);
        if (i.c == 1) {
            const item = body.item(i.a, 0);
            const operand = body.operand(item);
            const isZero = operand.kind == OperandKind.Integer && operand.value == 0 || operand.kind == OperandKind.Zero;
            if (isZero) {
                self.line(`${dest} = (${name}){0};`);
            } else {
                const text = self.operand(body, item);
                const length = self.compiler.types.get(type).data;
                self.line(`for (uintptr_t i = 0; i < ${length}; i++) ${dest}.at[i] = ${text};`);
            }
            self.released(body, item);
            return;
        }
        let text = String.new();
        if (i.kind == UNION) {
            text = `{.${self.fieldName(type, i.b)} = ${self.list(body, i.a, "")}}`;
        } else if (kind == TypeKind.Slice) {
            text = `{(void*)${self.list(body, i.a, "")}}`;
        } else if (kind == TypeKind.Enum) {
            const variant = i.kind - 1;
            text = `{.tag = ${self.compiler.shapes.tag(type, variant)}`;
            if (count > 0) { text.push(`, .u.v${variant} = {${self.list(body, i.a, "")}}`); }
            text.push("}");
        } else if (kind == TypeKind.Array && count > 0) {
            text = `{{${self.list(body, i.a, "")}}}`;
        } else {
            text = `{${self.list(body, i.a, "")}}`;
        }
        self.line(`${dest} = (${name})${text};`);
        self.releasedList(body, i.a);
    }

    private function intrinsic(self: &mut Emitter, body: &Body, i: Instruction, dest: str, type: u32): void {
        const name = self.compiler.text(i.a).toString();
        let args = Vector<String>.new();
        for (const n of 0..body.count(i.b)) { args.push(self.operand(body, body.item(i.b, n))); }
        const inner = body.count(i.c) > 0 ? body.item(i.c, 0) : VOID;
        const element = self.typeName(inner);
        const target = self.typeName(type);
        const place = self.location(i.node);
        const isWide = inner == I128 || inner == U128;
        const bits = isWide ? "unsigned __int128" : "uint64_t";
        const text = match (name.asStr()) {
            "panic" => {
                self.line(`doom_rt_panic(${args[0]}, ${place});`);
                return;
            },
            "forget" | "requireStatic" => { return; },
            "sizeOf" => `sizeof(${element})`,
            "alignOf" => `_Alignof(${element})`,
            "minValue" => {
                if (self.compiler.types.isFloat(inner)) {
                    `-(${element})${inner == F32 ? "__FLT_MAX__" : "__DBL_MAX__"}`
                } else if (self.compiler.types.isSigned(inner)) {
                    `(${element})(-(${element})((${inner == I128 ? "unsigned __int128" : "uint64_t"})-1 >> (${inner == I128 ? 129 : 65} - 8 * sizeof(${element}))) - 1)`
                } else {
                    String.from("0")
                }
            },
            "maxValue" => {
                if (self.compiler.types.isFloat(inner)) {
                    String.from(inner == F32 ? "__FLT_MAX__" : "__DBL_MAX__")
                } else if (self.compiler.types.isSigned(inner)) {
                    `(${element})((${inner == I128 ? "unsigned __int128" : "uint64_t"})-1 >> (${inner == I128 ? 129 : 65} - 8 * sizeof(${element})))`
                } else {
                    `(${element})-1`
                }
            },
            "pointerAdd" => `${args[0]} + ${args[1]}`,
            "volatileRead" => `*(volatile ${element}*)${args[0]}`,
            "volatileWrite" => {
                self.line(`*(volatile ${element}*)${args[0]} = ${args[1]};`);
                return;
            },
            "sliceFrom" | "mutSliceFrom" => `(doom_slice){(void*)${args[0]}, ${args[1]}}`,
            "strFrom" => `(doom_str){${args[0]}, ${args[1]}}`,
            "bitCast" => {
                self.line(`{ ${element} from = ${args[0]}; _Static_assert(sizeof(from) == sizeof(${dest}), "bitCast needs types of one size"); __builtin_memcpy(&${dest}, &from, sizeof(from)); }`);
                return;
            },
            // Subtracting zero converts a number to a vector and keeps -0.0.
            "simdSplat" => `${args[0]} - (${target}){0}`,
            "simdEqual" => `(${target})(${args[0]} == ${args[1]})`,
            "simdLess" => `(${target})(${args[0]} < ${args[1]})`,
            "simdAtMost" => `(${target})(${args[0]} <= ${args[1]})`,
            "simdAnd" | "simdOr" | "simdSelect" | "simdNot" => {
                // Comparing vectors gives an integer vector of the same shape.
                self.line(`{ typedef __typeof__(${args[0]} == ${args[0]}) mask;`);
                const result = match (name.asStr()) {
                    "simdAnd" => `${dest} = (${target})((mask)${args[0]} & (mask)${args[1]}); }`,
                    "simdOr" => `${dest} = (${target})((mask)${args[0]} | (mask)${args[1]}); }`,
                    "simdNot" => `${dest} = (${target})~(mask)${args[0]}; }`,
                    _ => `${dest} = (${target})(((mask)${args[0]} & (mask)${args[1]}) | (~(mask)${args[0]} & (mask)${args[2]})); }`,
                };
                self.line(&result);
                return;
            },
            "simdShiftLeft" => `${args[0]} << (${self.typeName(self.compiler.types.laneOf(type))})${args[1]}`,
            "simdShiftRight" => `${args[0]} >> (${self.typeName(self.compiler.types.laneOf(type))})${args[1]}`,
            "truncate" => `(${target})${args[0]}`,
            "wrappingAdd" => `(${target})((${bits})${args[0]} + (${bits})${args[1]})`,
            "wrappingSub" => `(${target})((${bits})${args[0]} - (${bits})${args[1]})`,
            "wrappingMul" => `(${target})((${bits})${args[0]} * (${bits})${args[1]})`,
            "multiplyHigh" => `(uint64_t)(((unsigned __int128)${args[0]} * ${args[1]}) >> 64)`,
            "addOverflow" => `__builtin_add_overflow(${args[0]}, ${args[1]}, ${args[2]})`,
            "subOverflow" => `__builtin_sub_overflow(${args[0]}, ${args[1]}, ${args[2]})`,
            "mulOverflow" => `${inner == I128 ? "doom_rt_mul_i128" : "__builtin_mul_overflow"}(${args[0]}, ${args[1]}, ${args[2]})`,
            "countOnes" | "leadingZeros" | "trailingZeros" if (isWide) => {
                const high = `(uint64_t)((unsigned __int128)${args[0]} >> 64)`;
                const low = `(uint64_t)${args[0]}`;
                match (name.asStr()) {
                    "countOnes" => `__builtin_popcountll(${high}) + __builtin_popcountll(${low})`,
                    "leadingZeros" => `${high} ? __builtin_clzll(${high}) : ${low} ? 64 + __builtin_clzll(${low}) : 128`,
                    _ => `${low} ? __builtin_ctzll(${low}) : ${high} ? 64 + __builtin_ctzll(${high}) : 128`,
                }
            },
            "countOnes" => `__builtin_popcountll(${self.widened(inner, &args[0])})`,
            "leadingZeros" => {
                `${args[0]} == 0 ? 8 * sizeof(${element}) : __builtin_clzll(${self.widened(inner, &args[0])}) - (64 - 8 * sizeof(${element}))`
            },
            "trailingZeros" => `${args[0]} == 0 ? 8 * sizeof(${element}) : __builtin_ctzll(${self.widened(inner, &args[0])})`,
            "atomicLoad" => `__atomic_load_n(${args[0]}, __ATOMIC_SEQ_CST)`,
            "atomicStore" => {
                self.line(`__atomic_store_n(${args[0]}, ${args[1]}, __ATOMIC_SEQ_CST);`);
                return;
            },
            "atomicSwap" => `__atomic_exchange_n(${args[0]}, ${args[1]}, __ATOMIC_SEQ_CST)`,
            "atomicAdd" => `__atomic_fetch_add(${args[0]}, ${args[1]}, __ATOMIC_SEQ_CST)`,
            "atomicSub" => `__atomic_fetch_sub(${args[0]}, ${args[1]}, __ATOMIC_SEQ_CST)`,
            "atomicAnd" => `__atomic_fetch_and(${args[0]}, ${args[1]}, __ATOMIC_SEQ_CST)`,
            "atomicOr" => `__atomic_fetch_or(${args[0]}, ${args[1]}, __ATOMIC_SEQ_CST)`,
            "atomicCompareSwap" => {
                self.line(`{ ${element} expected = ${args[1]}; __atomic_compare_exchange_n(${args[0]}, &expected, ${args[2]}, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST); ${dest} = expected; }`);
                return;
            },
            "atomicFence" => {
                self.line("__atomic_thread_fence(__ATOMIC_SEQ_CST);");
                return;
            },
            _ => {
                self.problems.push((i.node, `unknown intrinsic '${name}'`));
                return;
            },
        };
        self.line(`${dest} = ${text};`);
    }

    // Zero-extend an integer to 64 bits.
    private function widened(self: &Emitter, type: u32, value: str): String {
        return `((uint64_t)${value} & ((uint64_t)-1 >> (64 - 8 * sizeof(${self.typeName(type)}))))`;
    }

    // Program

    // Write the bodies of a range of instances.
    private function range(self: &mut Emitter, first: usize, end: usize): Vector<Piece> {
        let pieces = Vector<Piece>.new();
        for (const id of first..end) {
            const instance = &self.compiler.instances[id];
            if (self.isComputed(id as u32)) { continue; }
            match (&instance.body) {
                Some(body) => {
                    self.function(id as u32, body);
                    const types = self.split ? self.usedTypes(body) : Vector<u32>.new();
                    pieces.push(self.piece(Symbol.Function, id as u32, instance.module, types));
                },
                None => {},
            }
        }
        return pieces;
    }

    // Write all bodies, with several threads when there are many. The result
    // does not depend on how the work is divided.
    private function functions(self: &mut Emitter, pieces: &mut Vector<Piece>): void {
        let ranges = Vector<(usize, usize)>.new();
        let first: usize = 0;
        let work: usize = 0;
        for (const id of 0..self.compiler.instances.length) {
            work += match (&self.compiler.instances[id].body) { Some(body) => body.code.length, None => 0 };
            if (work < RANGE_SIZE) { continue; }
            ranges.push((first, id + 1));
            first = id + 1;
            work = 0;
        }
        ranges.push((first, self.compiler.instances.length));
        const lent = Lent.new(self.compiler);
        const (debug, split) = (self.debug, self.split);
        const parts = parallelMap(&ranges, (range) => {
            let emitter = Emitter.new(lent.get(), debug, split);
            const pieces = emitter.range(range.0, range.1);
            return Written {
                pieces: pieces, destroyed: emitter.destroyed, wrapped: emitter.wrapped, declarations: emitter.declarations,
                releases: emitter.releases, problems: emitter.problems,
            };
        });
        for (const part of parts.intoIterator()) {
            pieces.pushAll(part.pieces);
            self.declarations.pushAll(part.declarations);
            self.releases.pushAll(part.releases);
            self.problems.pushAll(part.problems);
            for (const type of &part.destroyed) { self.destructor(*type); }
            for (const id of &part.wrapped) { self.wrap(*id); }
        }
    }

    function program(self: &mut Emitter, main: u32 | null, tests: bool): Vector<String> {
        // Bodies first, because they request types, wrappers, and destructors.
        let pieces = Vector<Piece>.new();
        self.functions(&mut pieces);
        let destructors = Vector<Piece>.new();
        let at: usize = 0;
        while (at < self.destroyed.length) {
            const type = self.destroyed[at];
            self.destructorBody(type);
            const ty = self.compiler.types.get(type);
            const isNominal = ty.kind == TypeKind.Struct || ty.kind == TypeKind.Enum;
            const module = isNominal ? self.compiler.owner(ty.data) : 0;
            destructors.push(self.piece(Symbol.Destructor, type, module, Vector.from([type])));
            at += 1;
        }
        self.declareAll();
        for (const id of 0..self.destroyed.length) {
            const type = self.destroyed[id];
            self.declare(Symbol.Destructor, type, `${self.scope}void d${type}(${self.typeName(type)} *p);\n`);
        }
        if (self.split) {
            for (const id of 0..self.compiler.tables.length) {
                self.declare(Symbol.Table, id as u32, `extern ${self.scope}const void *const table${id}[];\n`);
            }
            for (const n of 0..self.wrapped.length) {
                const id = self.wrapped[n];
                self.declare(Symbol.Wrapper, id, `${self.scope}${self.signature(id, `w${id}`, true, [])};\n`);
            }
        }

        for (const text of &self.constants) { self.out.push(text); }
        if (!self.split) { for (const piece of &self.releases) { self.out.push(&piece.text); } }
        for (const id of 0..self.compiler.tables.length) { self.methodTable(id); }
        for (const id of 0..self.wrapped.length) { self.wrapper(self.wrapped[id]); }
        if (!self.split) {
            for (const piece of &destructors) { self.out.push(&piece.text); }
            for (const piece of &pieces) { self.out.push(&piece.text); }
        }
        if (self.debug) { self.out.push("\n#line 1 \"generated\"\n"); }
        if (tests) { self.testEntry(); } else { self.entry(main); }
        const tail = self.take();
        if (self.split) {
            for (const piece of destructors.intoIterator()) { pieces.push(piece); }
            for (const piece of replace(&mut self.releases, Vector.new()).intoIterator()) { pieces.push(piece); }
            return splitProgram(self.compiler, &self.declarations, &pieces, &tail);
        }
        let shared = String.from("// Generated by the DOOM compiler.\n#include \"doom_rt.h\"\n\n");
        for (const item of &self.declarations) {
            if (item.key >> 32 != Symbol.Frame as u64 && item.key >> 32 != Symbol.Block as u64) { shared.push(&item.text); }
        }
        shared.push("\n");
        for (const kind of [Symbol.Frame, Symbol.Block]) {
            for (const item of &self.declarations) { if (item.key >> 32 == *kind as u64) { shared.push(&item.text); } }
        }
        shared.push(&tail);
        return Vector.from([shared]);
    }

    private function piece(self: &mut Emitter, kind: Symbol, id: u32, module: u32, types: Vector<u32>): Piece {
        return Piece { key: symbolKey(kind, id), text: self.take(), module: module, types: types };
    }

    private function declare(self: &mut Emitter, kind: Symbol, id: u32, text: String): void {
        self.declarations.push(Piece { key: symbolKey(kind, id), text: text, module: 0, types: Vector.new() });
    }

    // Types whose fields a function uses. They need a definition even when
    // the text only names a pointer to them.
    private function usedTypes(self: &Emitter, body: &Body): Vector<u32> {
        let seen = Vector<bool>.new();
        seen.resize(self.compiler.types.list.length, false);
        let out = Vector<u32>.new();
        for (const step of &body.steps) {
            if (!seen[step.type]) {
                seen[step.type] = true;
                out.push(step.type);
            }
        }
        // Kernels measure the elements of their slices.
        for (const local of &body.locals) {
            if (self.compiler.types.kind(local.type) != TypeKind.Slice) { continue; }
            const inner = self.compiler.types.argument(local.type, 0);
            if (!seen[inner]) {
                seen[inner] = true;
                out.push(inner);
            }
        }
        for (const operand of &body.operands) {
            // Pointer arithmetic depends on the size of the elements.
            if (self.compiler.types.kind(operand.type) != TypeKind.Pointer) { continue; }
            const inner = self.compiler.types.argument(operand.type, 0);
            if (!seen[inner]) {
                seen[inner] = true;
                out.push(inner);
            }
        }
        return out;
    }

    private function take(self: &mut Emitter): String {
        return replace(&mut self.out, String.new());
    }

    // Types, globals, and prototypes.
    private function declareAll(self: &mut Emitter): void {
        let id: u32 = 0;
        // Defining one type can create others.
        const functions = replace(&mut self.declarations, Vector.new());
        while ((id as usize) < self.compiler.types.list.length) {
            if (self.isComplete(id)) { self.define(id); }
            id += 1;
        }
        const definitions = replace(&mut self.declarations, functions);
        for (const id of 0..self.compiler.types.list.length as u32) {
            const kind = self.compiler.types.kind(id);
            if (kind == TypeKind.Array || kind == TypeKind.Tuple || kind == TypeKind.Struct || kind == TypeKind.Enum) {
                const name = self.definedName(id);
                self.declare(Symbol.TypeName, id, `typedef struct ${name} ${name};\n`);
            }
        }
        for (const item of definitions.intoIterator()) { self.declarations.push(item); }
        for (const id of 0..self.compiler.instances.length as u32) {
            if (self.compiler.instances[id].kind == InstanceKind.Global) {
                const type = self.compiler.instances[id].result;
                const declaration = self.compiler.ast.get(self.compiler.instances[id].node);
                if (declaration.kind == Kind.Global && (declaration.d & EXTERN_C) != 0) {
                    // The own name keeps it apart from what headers of C declare.
                    const symbol = self.compiler.text(declaration.a);
                    self.declare(Symbol.Global, id, `extern ${self.typeName(type)} g${id} DOOM_SYMBOL("${symbol}");\n`);
                    continue;
                }
                const address = self.isComputed(id) ? *self.compiler.machine.computed.get(id)! : 0;
                if (address != 0) {
                    const value = self.constantText(id, type, address);
                    self.constants.push(`${self.dataScope()}${self.typeName(type)} g${id} = ${value};\n`);
                } else if (self.split) {
                    self.constants.push(`${self.typeName(type)} g${id};\n`);
                }
                if (self.split || address == 0) { self.declareData(Symbol.Global, id, `${self.typeName(type)} g${id}`); }
            }
            self.declare(Symbol.Function, id, `${self.prototype(id, [])};\n`);
        }
    }

    private function dataScope(self: &Emitter): str {
        return self.split ? "" : "static ";
    }

    private function release(self: &mut Emitter, kind: Symbol, id: u32, text: String): void {
        const module = self.compiler.instances[id].module;
        self.releases.push(Piece { key: symbolKey(kind, id), text: text, module: module, types: Vector.new() });
    }

    private function declareData(self: &mut Emitter, kind: Symbol, id: u32, text: str): void {
        self.declare(kind, id, `${self.split ? `extern ${self.scope}` : String.from("static ")}${text};\n`);
    }

    // Values computed at compile time

    private function isComputed(self: &Emitter, id: u32): bool {
        return self.compiler.comptimes.contains(&id) && self.compiler.machine.computed.has(id);
    }

    // A C initializer for a value in the memory of the interpreter.
    private function constantText(self: &mut Emitter, owner: u32, type: u32, address: u64): String {
        const size = self.compiler.knownLayout(type).size;
        const bytes = self.compiler.machine.view(address, size);
        const ty = self.compiler.types.get(type);
        const compound = ty.kind == TypeKind.Array || ty.kind == TypeKind.Tuple || ty.kind == TypeKind.Struct
            || ty.kind == TypeKind.Enum;
        let isZero = true;
        for (const byte of bytes) { if (*byte != 0) { isZero = false; } }
        if (isZero) { return String.from(compound || size > 8 ? "{0}" : "0"); }
        const first = self.compiler.machine.word(address, size.min(8));
        if (self.compiler.types.isFloat(type)) {
            const value = floatOf(type, first);
            if (value.isNaN()) { return String.from("__builtin_nan(\"\")"); }
            if (!value.isFinite()) { return String.from(value > 0.0 ? "__builtin_inf()" : "-__builtin_inf()"); }
            const text = `${value}`;
            return text.contains(".") || text.contains("e") ? text : `${text}.0`;
        }
        match (ty.kind) {
            Bool | I8 | I16 | I32 | I64 | Isize | U8 | U16 | U32 | U64 | Usize => {
                return `(${self.typeName(type)})${first}ull`;
            },
            Str => {
                const length = self.compiler.machine.word(address + 8, 8);
                const text = self.compiler.machine.view(first, length as usize);
                return `{(uint8_t*)${quotedBytes(text)}, ${length}}`;
            },
            Reference | Pointer | Slice => {
                const inner = self.compiler.types.argument(type, 0);
                const kind = self.compiler.types.kind(inner);
                if (kind != TypeKind.Dyn && kind != TypeKind.Void) {
                    const place = self.staticBlock(owner, inner, first);
                    if (ty.kind != TypeKind.Slice) { return `(${self.typeName(type)})${place}`; }
                    return `{(void*)${place}, ${self.compiler.machine.word(address + 8, 8)}}`;
                }
            },
            Array => {
                const inner = self.compiler.types.argument(type, 0);
                const step = self.compiler.knownLayout(inner).size as u64;
                let items = String.new();
                for (const i of 0..ty.data) { items.push(`${self.constantText(owner, inner, address + i as u64 * step)}, `); }
                return `{{${items}}}`;
            },
            Tuple | Struct | Enum => {
                const isEnum = ty.kind == TypeKind.Enum;
                const variant = isEnum ? self.compiler.knownVariant(address, type) : 0;
                const parts = self.compiler.shapes.partsOf(type, variant);
                let items = String.new();
                for (const i of 0..parts.length) {
                    const at = self.compiler.knownPart(address, type, variant, i as u32);
                    items.push(`${self.constantText(owner, parts[i], at)}, `);
                }
                if (!isEnum) { return `{${items}}`; }
                const tag = self.compiler.shapes.tag(type, variant);
                return parts.length == 0 ? `{.tag = ${tag}}` : `{.tag = ${tag}, .u.v${variant} = {${items}}}`;
            },
            _ => {},
        }
        const message = `a value of type ${self.compiler.describe(type)} cannot be stored at compile time`;
        self.problems.push((self.compiler.instances[owner].node, message));
        return String.from("0");
    }

    // Store a block of the interpreter in static memory and point into it.
    private function staticBlock(self: &mut Emitter, owner: u32, type: u32, address: u64): String {
        const start = address >> 32 << 32;
        const size = self.compiler.knownLayout(type).size;
        const extent = self.compiler.machine.extent(address);
        const offset = (address - start) as usize;
        if (extent == 0 || size == 0) { return String.from("0"); }
        const known = self.blockTypes.get(start);
        const isSame = known == null || *known! == type;
        if (!isSame || offset % size != 0 || extent % size != 0) {
            const message = "this compile-time value points into the middle of another value";
            self.problems.push((self.compiler.instances[owner].node, String.from(message)));
            return String.from("0");
        }
        const name = `c${start >> 32}`;
        if (known == null) {
            self.blockTypes.set(start, type);
            const count = extent / size;
            // Values can refer to each other, so every block is declared first.
            self.declareData(Symbol.Constant, (start >> 32) as u32, `${self.typeName(type)} ${name}[${count}]`);
            let items = String.new();
            if (type == U8) {
                const bytes = self.compiler.machine.view(start, extent);
                items = quotedBytes(bytes);
            } else {
                for (const i of 0..count) { items.push(`${self.constantText(owner, type, start + (i * size) as u64)}, `); }
                items = `{${items}}`;
            }
            self.constants.push(`${self.dataScope()}${self.typeName(type)} ${name}[${count}] = ${items};\n`);
        }
        return `(${name} + ${offset / size})`;
    }

    // Types with errors or without values have no C definition.
    private function isComplete(self: &Emitter, id: u32): bool {
        const ty = self.compiler.types.get(id);
        const isFunction = ty.kind == TypeKind.ForeignFunction;
        for (const i of 0..ty.count) {
            const inner = self.compiler.types.argument(id, i);
            const kind = self.compiler.types.kind(inner);
            const isVoid = kind == TypeKind.Void || kind == TypeKind.Never;
            if (kind == TypeKind.Error || kind == TypeKind.Null) { return false; }
            if (isVoid && ty.kind != TypeKind.Enum && ty.kind != TypeKind.Struct && !isFunction) { return false; }
        }
        return true;
    }

    private function methodTable(self: &mut Emitter, id: usize): void {
        let text = `${self.split ? "" : "static "}const void *const table${id}[] = {`;
        for (const method of self.compiler.tables[id].methods.clone().intoIterator()) {
            if (method == NO_METHOD) {
                text.push("0, ");
                continue;
            }
            // Callers do not know the type of the receiver.
            if (self.receivers.set(method, true) == null) { self.receiverWrapper(method); }
            text.push(`(void*)t${method}, `);
        }
        text.push("0};\n");
        self.out.push(&text);
    }

    // A method that takes its receiver as an untyped pointer.
    private function receiverWrapper(self: &mut Emitter, id: u32): void {
        const params = self.compiler.instances[id as usize].parameters.clone();
        const result = self.compiler.instances[id as usize].result;
        let list = String.from("void *l1");
        let arguments = String.from("l1");
        for (const i of 1..params.length) {
            list.push(`, ${self.typeName(params[i])} l${i + 1}`);
            arguments.push(`, l${i + 1}`);
        }
        const keyword = result == VOID || result == NEVER ? "" : "return ";
        self.out.push(`${self.scope}${self.typeName(result)} t${id}(${list}) { ${keyword}${self.call(id, &arguments, &self.written(self.compiler.instances[id as usize].node))}; }\n`);
    }

    // A named function used as a closure ignores its environment.
    private function wrapper(self: &mut Emitter, id: u32): void {
        const text = self.signature(id, `w${id}`, true, []);
        const count = self.compiler.instances[id as usize].parameters.length;
        let arguments = String.new();
        for (const i of 0..count) { arguments.push(`${i > 0 ? ", " : ""}l${i + 1}`); }
        const result = self.compiler.instances[id as usize].result;
        const keyword = result == VOID || result == NEVER ? "" : "return ";
        self.out.push(`${self.scope}${text} { ${keyword}${self.call(id, &arguments, &self.written(self.compiler.instances[id as usize].node))}; }\n`);
    }

    private function destructorBody(self: &mut Emitter, type: u32): void {
        self.out.push(`${self.scope}void d${type}(${self.typeName(type)} *p) {\n`);
        const method = self.compiler.shapes.dropMethod(type);
        if (method != null) {
            const found = method!;
            const instance = self.compiler.knownInstance(found.node, &found.env);
            const place = self.written(found.node);
            self.line(`${self.call(instance, "p", &place)};`);
        }
        const ty = self.compiler.types.get(type);
        match (ty.kind) {
            Function => { self.line("doom_rt_destroy_closure(*p);"); },
            Array => {
                const inner = self.destructor(self.compiler.types.argument(type, 0));
                self.line(`for (uintptr_t i = 0; i < ${ty.data}; i++) ${inner}(&p->at[i]);`);
            },
            Enum => {
                for (const v of 0..self.compiler.fieldCount(type)) {
                    const payload = self.compiler.shapes.partsOf(type, v);
                    let text = String.new();
                    for (const i of 0..payload.length) {
                        if (!self.compiler.shapes.needsDrop(payload[i])) { continue; }
                        text.push(` ${self.destructor(payload[i])}(&p->u.v${v}.p${i});`);
                    }
                    if (text.length == 0) { continue; }
                    self.line(`if (p->tag == ${self.compiler.shapes.tag(type, v)}) {${text} }`);
                }
            },
            Tuple | Struct => {
                const isTuple = ty.kind == TypeKind.Tuple;
                for (const i of 0..(isTuple ? ty.count : self.compiler.fieldCount(type))) {
                    const inner = isTuple ? self.compiler.types.argument(type, i) : self.compiler.shapes.partsOf(type, 0)[i];
                    if (self.compiler.shapes.needsDrop(inner)) { self.line(`${self.destructor(inner)}(&p->${self.fieldName(type, i)});`); }
                }
            },
            _ => {},
        }
        self.out.push("}\n");
    }

    private function globals(self: &mut Emitter): void {
        self.out.push("\nstatic void doom_globals(void) {\n");
        for (const id of self.globalOrder().intoIterator()) {
            if (!self.isComputed(id)) { self.line(`${self.functionName(id)}();`); }
        }
        self.out.push("}\n");
    }

    // A program that runs every test.
    private function testEntry(self: &mut Emitter): void {
        self.globals();
        self.out.push("\nstatic const doom_test tests[] = {\n");
        let count: usize = 0;
        for (const id of 0..self.compiler.instances.length) {
            if (self.compiler.instances[id].kind != InstanceKind.Test) { continue; }
            const name = self.compiler.text(self.compiler.ast.get(self.compiler.instances[id].node).a);
            self.line(`{${quoted(name)}, ${self.functionName(id as u32)}},`);
            count += 1;
        }
        self.out.push("    {0, 0},\n};\n\nint main(int argc, char **argv) {\n");
        self.line("doom_rt_start(argc, argv);");
        self.line("doom_globals();");
        self.line(`return doom_rt_run_tests(tests, ${count});`);
        self.out.push("}\n");
    }

    private function entry(self: &mut Emitter, main: u32 | null): void {
        self.globals();
        if (main == null) {
            self.out.push("\nDOOM_EXPORT void doom_initialize(void) { doom_globals(); }\n");
            return;
        }
        const result = self.compiler.instances[main! as usize].result;
        const name = self.functionName(main!);
        self.out.push("\nint main(int argc, char **argv) {\n");
        self.line("doom_rt_start(argc, argv);");
        self.line("doom_globals();");
        if (self.compiler.finisher != 0) {
            self.line(`return doom_rt_finish(${self.functionName(self.compiler.finisher)}(${name}()));`);
        } else if (result == I32) {
            self.line(`return doom_rt_finish(${name}());`);
        } else {
            self.line(`${name}();`);
            self.line("return doom_rt_finish(0);");
        }
        self.out.push("}\n");
    }

    // Globals ordered so that each one follows those it uses.
    private function globalOrder(self: &Emitter): Vector<u32> {
        let order = Vector<u32>.new();
        let seen = Vector<bool>.new();
        seen.resize(self.compiler.instances.length, false);
        for (const id of &self.compiler.initializers) { self.visitGlobal(*id, &mut seen, &mut order); }
        return order;
    }

    private function visitGlobal(self: &Emitter, id: u32, seen: &mut Vector<bool>, order: &mut Vector<u32>): void {
        if (seen[id as usize]) { return; }
        seen[id as usize] = true;
        const instance = &self.compiler.instances[id as usize];
        match (&instance.body) {
            Some(body) => {
                for (const place of &body.places) {
                    if (place.isGlobal) { self.visitGlobal(place.local, seen, order); }
                }
                for (const instruction of &body.code) {
                    if (instruction.op == Op.Call || instruction.op == Op.MakeClosure) {
                        self.visitGlobal(instruction.a, seen, order);
                    }
                }
            },
            None => {},
        }
        // Variables of C have no initializer here.
        if (instance.kind == InstanceKind.Global && instance.body != null) { order.push(id); }
    }
}

// Append a source name with other characters than letters and digits reduced
// to single underscores.
function pushPlain(out: &mut String, text: str): void {
    for (const byte of text.bytes()) {
        const plain = byte >= '0' && byte <= '9' || byte >= 'a' && byte <= 'z' || byte >= 'A' && byte <= 'Z';
        if (plain) { out.pushAscii(*byte); } else if (!out.endsWith("_")) { out.push("_"); }
    }
}

function pointerSized(kind: TypeKind): bool {
    return kind == TypeKind.Isize || kind == TypeKind.Usize;
}

const NO_FILE: u32 = 0xFFFFFFFF;

// Words that C or the runtime header use.
const TAKEN = [
    "auto", "break", "case", "char", "const", "continue", "default", "do", "double", "else", "enum", "extern", "float",
    "for", "goto", "if", "inline", "int", "long", "register", "restrict", "return", "short", "signed", "sizeof",
    "static", "struct", "switch", "typedef", "typeof", "union", "unsigned", "void", "volatile", "while", "asm", "bool",
    "true", "false", "main", "env", "tests", "unix", "linux", "offsetof", "alignas", "alignof", "constexpr", "nullptr",
    "static_assert", "thread_local", "from", "expected", "i",
];

function isSafeName(name: str): bool {
    for (const word of TAKEN) {
        if (*word == name) { return false; }
    }
    // Generated names are one letter and digits.
    const bytes = name.bytes();
    let digits = bytes.length > 1;
    for (const byte of bytes[1..]) {
        if (*byte < '0' || *byte > '9') { digits = false; }
    }
    return !digits && !name.startsWith("doom_") && !name.startsWith("DOOM_") && !name.startsWith("_") && !name.endsWith("_t");
}

function operatorOf(value: u32): Tok {
    const all = [
        Tok.Plus, Tok.Minus, Tok.Star, Tok.Slash, Tok.Percent, Tok.LessLess, Tok.GreaterGreater, Tok.Amp, Tok.Pipe,
        Tok.Caret, Tok.EqualEqual, Tok.BangEqual, Tok.Less, Tok.LessEqual, Tok.Greater, Tok.GreaterEqual,
    ];
    for (const item of all) {
        if (*item as u32 == value) { return *item; }
    }
    return Tok.None;
}

// A C string literal. Octal escapes cannot absorb the characters after them.
function quoted(text: str): String {
    return quotedBytes(text.bytes());
}

function quotedBytes(bytes: []u8): String {
    let out = String.from("\"");
    for (const item of bytes) {
        const byte = *item;
        if (byte >= ' ' && byte < 127 && byte != '"' && byte != '\\' && byte != '?') {
            out.pushAscii(byte);
            continue;
        }
        out.push("\\");
        out.pushAscii('0' + (byte >> 6));
        out.pushAscii('0' + ((byte >> 3) & 7));
        out.pushAscii('0' + (byte & 7));
    }
    out.push("\"");
    return out;
}

// Translate every lowered function to C. A split program consists of
// several files, and otherwise of one.
export function emitC(compiler: &mut Compiler, main: u32 | null, tests: bool, debug: bool, split: bool): Vector<String> {
    compiler.describeShapes();
    let emitter = Emitter.new(compiler, debug, split);
    const files = emitter.program(main, tests);
    for (const (node, message) of emitter.problems.intoIterator()) { compiler.errorAt(node, &message); }
    return files;
}

// A value from compile time as an initializer for kernels.
export function constantInitializer(compiler: &Compiler, id: u32, type: u32): String | null {
    let emitter = Emitter.new(compiler, false, false);
    if (!emitter.isComputed(id)) { return null; }
    const address = *compiler.machine.computed.get(&id)!;
    const text = emitter.constantText(id, type, address);
    return emitter.problems.length > 0 || emitter.constants.length > 0 ? null : Some(text.replace("ull", "ul"));
}
