// Runs lowered code inside the compiler. Values live in blocks of bytes, and
// an address holds a block number and an offset, so every access is checked.
// Nothing here reads files, clocks, or other state outside the program.
import { findBytes } from "std/core/text";
import { Kind, UNION } from "./ast.dm";
import { Compiler, Constant, Env, Frame, InstanceKind } from "./compiler.dm";
import { Tok } from "./lexer.dm";
import { Value } from "./lower.dm";
import { Body, Instruction, Op, OperandKind, Place, Projection } from "./mir.dm";
import { Severity } from "./source.dm";
import { BOOL, F32, F64, I32, STR, TypeKind, VOID } from "./types.dm";
import { bitCast, countOnes, leadingZeros, trailingZeros, truncate, wrappingAdd, wrappingMul, wrappingSub } from "std/core/intrinsics";
import { Rc } from "std/box";

const MAX_STEPS: u64 = 200000000;
const MAX_MEMORY: usize = 268435456;
const MAX_DEPTH: u32 = 400;
// Programs that need more than this are faster when they are compiled.
const PROGRAM_STEPS: u64 = 5000000;
const MAX_OUTPUT: usize = 1048576;
// Addresses from here on name functions.
const FUNCTIONS: u64 = 0xFFFF000000000000;

export struct Fault {}

// What a program did that ran inside the compiler.
export struct Finished {
    status: i32;
    output: Vector<u8>;
    errors: Vector<u8>;
    steps: u64;
}

type Step<T> = Result<T, Fault>;

struct Block {
    data: Vector<u8>;
    live: bool;
}

export struct Layout {
    size: usize;
    align: usize;
    // Bytes of the tag of an enum, and where payloads start.
    tag: usize;
    payload: usize;
}

// A body with the positions of its labels and locals.
struct Code {
    body: Body;
    labels: Vector<usize>;
    offsets: Vector<usize>;
    size: usize;
    // Failures belong to the caller.
    tracked: bool;
    // Whether it is part of the standard library.
    library: bool;
}

// A captured value inside the block of an owned closure.
struct Held {
    type: u32;
    address: u64;
}

struct Call {
    code: Rc<Code>;
    base: u64;
    environment: u64;
    // Locals that own a value, and places that were moved out of them.
    live: Vector<bool>;
    moved: Vector<u32>;
}

// Effects of a program that runs inside the compiler.
export struct World {
    output: Vector<u8>;
    errors: Vector<u8>;
}

export struct Machine {
    private blocks: Vector<Block>;
    private free: Vector<u32>;
    private memory: usize;
    private steps: u64;
    private depth: u32;
    private layouts: Map<u32, Layout>;
    private offsets: Map<u64, Rc<Vector<usize>>>;
    private codes: Map<u32, Rc<Code>>;
    private closures: Map<u64, Vector<Held>>;
    // Addresses of evaluated globals by instance.
    computed: Map<u32, u64>;
    private problem: String;
    // Where it happened, and whether the program itself stopped, unlike an
    // operation that cannot be performed here.
    private at: u32;
    private isPanic: bool;
    private limit: u64;
    // What a whole program printed, or null for compile-time code.
    private world: World | null;

    function new(): Machine {
        return Machine {
            blocks: Vector.new(),
            free: Vector.new(),
            memory: 0,
            steps: 0,
            depth: 0,
            layouts: Map.new(),
            offsets: Map.new(),
            codes: Map.new(),
            closures: Map.new(),
            computed: Map.new(),
            problem: String.new(),
            at: 0,
            isPanic: false,
            limit: MAX_STEPS,
            world: null,
        };
    }

    // Memory

    function fail(self: &mut Machine, message: str): Fault {
        if (self.problem.length == 0) { self.problem = String.from(message); }
        return Fault {};
    }

    private function wide(self: &mut Machine): Fault {
        return self.fail("128-bit integers cannot be computed at compile time");
    }

    // Stop because of a mistake in the program.
    private function trap(self: &mut Machine, message: str): Fault {
        self.isPanic = true;
        return self.fail(message);
    }

    private function allocate(self: &mut Machine, size: usize): Step<u64> {
        self.memory += size;
        if (self.memory > MAX_MEMORY) { return Err(self.fail("compile-time code uses too much memory")); }
        let data = Vector<u8>.new();
        data.resize(size, 0);
        const block = Block { data: data, live: true };
        const reused = self.free.pop();
        if (reused != null) {
            self.blocks[reused!] = block;
            return Ok((reused! as u64 + 1) << 32);
        }
        self.blocks.push(block);
        return Ok(self.blocks.length as u64 << 32);
    }

    private function release(self: &mut Machine, address: u64, reuse: bool): void {
        const index = (address >> 32) as usize - 1;
        self.memory -= self.blocks[index].data.length;
        self.blocks[index] = Block { data: Vector.new(), live: false };
        if (reuse) { self.free.push(index as u32); }
    }

    // Block and offset of a range of bytes.
    private function locate(self: &mut Machine, address: u64, size: usize): Step<(usize, usize)> {
        const block = (address >> 32) as usize;
        const offset = (address & 0xFFFFFFFF) as usize;
        if (address >= FUNCTIONS || block == 0 || block > self.blocks.length) {
            return Err(self.fail("compile-time code uses an invalid address"));
        }
        if (!self.blocks[block - 1].live) { return Err(self.fail("compile-time code uses freed memory")); }
        if (offset + size > self.blocks[block - 1].data.length) {
            return Err(self.fail("compile-time code accesses memory out of bounds"));
        }
        return Ok((block - 1, offset));
    }

    // Read up to eight bytes as an unsigned number.
    function read(self: &mut Machine, address: u64, size: usize): Step<u64> {
        if (size > 8) { return Err(self.wide()); }
        const (block, offset) = self.locate(address, size)?;
        const data = &self.blocks[block].data;
        let value: u64 = 0;
        let i = size;
        while (i > 0) {
            i -= 1;
            value = (value << 8) | data[offset + i] as u64;
        }
        return Ok(value);
    }

    function write(self: &mut Machine, address: u64, size: usize, value: u64): Step<void> {
        const (block, offset) = self.locate(address, size)?;
        const data = &mut self.blocks[block].data;
        let rest = value;
        for (const i of 0..size) {
            data[offset + i] = truncate<u8, u64>(rest);
            rest >>= 8;
        }
        return Ok();
    }

    // Copy bytes that may overlap.
    private function copy(self: &mut Machine, to: u64, from: u64, size: usize): Step<void> {
        if (size == 0 || to == from) { return Ok(); }
        if (size <= 8) {
            const value = self.read(from, size)?;
            return self.write(to, size, value);
        }
        const bytes = self.bytes(from, size)?;
        const (block, offset) = self.locate(to, size)?;
        const data = &mut self.blocks[block].data;
        for (const i of 0..size) { data[offset + i] = bytes[i]; }
        return Ok();
    }

    function bytes(self: &mut Machine, from: u64, size: usize): Step<Vector<u8>> {
        if (size == 0) { return Ok(Vector.new()); }
        const (block, offset) = self.locate(from, size)?;
        return Ok(Vector<u8>.from(self.blocks[block].data[offset..offset + size]));
    }

    private function text(self: &mut Machine, bytes: []u8): Step<u64> {
        const address = self.allocate(bytes.length)?;
        const data = &mut self.blocks[(address >> 32) as usize - 1].data;
        for (const i of 0..bytes.length) { data[i] = bytes[i]; }
        return Ok(address);
    }

    // Size of the block an address points into.
    // Bytes that are known to exist, without a copy.
    function view(self: &Machine, from: u64, size: usize): []u8 {
        const offset = (from & 0xFFFFFFFF) as usize;
        return self.blocks[(from >> 32) as usize - 1].data[offset..offset + size];
    }

    // An unsigned number of up to eight bytes that are known to exist.
    function word(self: &Machine, from: u64, size: usize): u64 {
        let value: u64 = 0;
        const bytes = self.view(from, size);
        for (const i of (0..size).reverse()) { value = (value << 8) | bytes[i] as u64; }
        return value;
    }

    function extent(self: &Machine, address: u64): usize {
        const block = (address >> 32) as usize;
        if (block == 0 || block > self.blocks.length) { return 0; }
        return self.blocks[block - 1].data.length;
    }
}

extend Compiler {
    // Entry points

    // Lower an expression as the value of a hidden constant and return its instance.
    function comptimeInstance(self: &mut Compiler, node: u32, env: Env, module: u32, want: u32): u32 | null {
        self.begin(Frame.new(module, env, VOID));
        self.frame.lasting = true;
        const value = self.comptimeBody(node, want);
        if (!self.requireValue(node, value.type)) {
            self.finish();
            return null;
        }
        const instance = self.addGlobal(node, module, value.type);
        self.frame.body.places.push(Place { local: instance, first: 0, count: 0, type: value.type, isGlobal: true });
        const place = self.frame.body.places.length as u32 - 1;
        const operand = self.use(value, node);
        self.emit(Op.Assign, 0, place, operand, 0, 0, node);
        self.closeScope(0, node);
        self.emit(Op.Return, 0, 0, 0, 0, 0, node);
        const frame = self.finish();
        self.instances[instance].body = frame.body;
        self.initializers.push(instance);
        self.comptimes.push(instance);
        return instance;
    }

    // The body of `comptime` is an expression or a block.
    function comptimeBody(self: &mut Compiler, node: u32, want: u32): Value {
        const n = self.ast.get(node);
        if (n.kind == Kind.Comptime) { return self.comptimeBody(n.a, want); }
        if (n.kind != Kind.Block) { return self.expr(node, want); }
        const value = self.block(node, want);
        return self.coerce(node, value, want);
    }

    // Lower `comptime value` where a normal expression can stand.
    function comptimeExpression(self: &mut Compiler, node: u32, want: u32): Constant | null {
        const (module, env) = (self.frame.module, self.frame.env.clone());
        const instance = self.comptimeInstance(self.ast.get(node).a, env, module, want);
        if (instance == null) { return null; }
        const type = self.instances[instance!].result;
        return Constant { type: type, instance: instance, inlined: self.frame.body.operand(0) };
    }

    // Compute the constants that must be known at compile time.
    function evaluateConstants(self: &mut Compiler): void {
        if (self.sources.errors > 0) { return; }
        for (const i of 0..self.comptimes.length) { self.evaluate(self.comptimes[i]); }
        if (self.comptimes.isEmpty()) { return; }
        // Threads that write the results as C ask for the layouts.
        self.describeShapes();
        let pending = Vector<u32>.new();
        for (const id of &self.comptimes) { pending.push(self.instances[*id].result); }
        let seen = Map<u32, bool>.new();
        while (true) {
            const type = pending.pop();
            if (type == null) { break; }
            if (seen.set(type!, true) != null) { continue; }
            self.layout(type!);
            pending.append(&self.types.argumentList(type!));
            pending.append(self.shapes.allParts(type!));
        }
    }

    function knownLayout(self: &Compiler, type: u32): Layout {
        return *self.machine.layouts.get(type)!;
    }

    // Like `partAddress`, for a type whose layout is known.
    function knownPart(self: &Compiler, address: u64, type: u32, variant: u32, index: u32): u64 {
        const offset = self.machine.offsets.get(type as u64 << 32 | variant as u64)!.get()[index];
        const start = self.types.kind(type) == TypeKind.Enum ? self.knownLayout(type).payload : 0;
        return address + offset as u64 + start as u64;
    }

    // Variant of an enum value that is known to be valid.
    function knownVariant(self: &Compiler, address: u64, type: u32): u32 {
        const size = self.knownLayout(type).tag;
        const bits = self.machine.word(address, size);
        const tag = size == 4 ? bitCast32(bits) as i64 : bitCast64(bits);
        return (0..self.fieldCount(type)).find((v) => self.shapes.tag(type, v) == tag) ?? 0;
    }

    // Compute a constant now and report failures at its expression.
    function evaluate(self: &mut Compiler, instance: u32): u64 | null {
        self.machine.steps = 0;
        self.machine.depth = 0;
        self.machine.at = 0;
        self.machine.problem.clear();
        const found = self.computeGlobal(instance);
        match (found) {
            Ok(address) => { return address; },
            Err(_) => {
                const (message, at) = (self.machine.problem.clone(), self.machine.at);
                self.errorAt(self.instances[instance].node, &message);
                if (at != 0 && at != self.instances[instance].node) {
                    const node = self.ast.get(at);
                    self.sources.report(Severity.Note, node.start, node.end, String.from("compile-time execution stopped here"));
                }
                return null;
            },
        }
    }

    // The value of a compile-time expression used as an array length.
    function comptimeInteger(self: &mut Compiler, node: u32): u64 | null {
        const n = self.ast.get(node);
        if (self.sources.errors > 0 || self.outer.length > 32) { return null; }
        const constant = n.kind == Kind.Comptime ? self.comptimeExpression(node, 0) : null;
        if (constant == null || !self.types.isInteger(constant!.type)) { return null; }
        const address = self.evaluate(constant!.instance!);
        if (address == null) { return null; }
        const size = self.layout(constant!.type).size;
        const value = self.machine.read(address!, size).ok();
        return value == null ? null : Some(unsigned(self.signed(constant!.type, value!)));
    }

    private function computeGlobal(self: &mut Compiler, instance: u32): Step<u64> {
        const known = self.machine.computed.get(instance);
        if (known != null) {
            if (*known! == 0) { return Err(self.machine.fail("the value of this constant depends on itself")); }
            return Ok(*known!);
        }
        if (self.instances[instance].body == null) {
            const name = self.instances[instance].name.clone();
            if (name == "doom_rt_secret") {
                // Results of a build must not change.
                const secret = self.machine.allocate(8)?;
                self.machine.write(secret, 8, 0x243F6A8885A308D3)?;
                self.machine.computed.set(instance, secret);
                return Ok(secret);
            }
            return Err(self.machine.fail(&`the C variable '${name}' cannot be used at compile time`));
        }
        const address = self.machine.allocate(self.layout(self.instances[instance].result).size)?;
        self.machine.computed.set(instance, 0);
        const code = self.code(instance)?;
        // The initializer stores its result through the place of the global.
        self.machine.computed.set(instance, address);
        self.execute(code, 0, 0, null)?;
        return Ok(address);
    }

    // Layout. It matches 64-bit targets in size and alignment of basic types.

    function layout(self: &mut Compiler, type: u32): Layout {
        const known = self.machine.layouts.get(type);
        if (known != null) { return *known!; }
        const ty = self.types.get(type);
        const plain = (size: usize): Layout => Layout { size: size, align: size.max(1), tag: 0, payload: 0 };
        const result: Layout = match (ty.kind) {
            Bool | I8 | U8 => plain(1),
            I16 | U16 => plain(2),
            I32 | U32 | F32 => plain(4),
            I64 | U64 | Isize | Usize | F64 | Pointer | ForeignFunction => plain(8),
            I128 | U128 => plain(16),
            Str | Slice | Function => Layout { size: 16, align: 8, tag: 0, payload: 0 },
            Reference => {
                const isDynamic = self.types.kind(self.types.argument(type, 0)) == TypeKind.Dyn;
                Layout { size: isDynamic ? 16 : 8, align: 8, tag: 0, payload: 0 }
            },
            Array => {
                const inner = self.layout(self.types.argument(type, 0));
                Layout { size: inner.size * ty.data as usize, align: inner.align, tag: 0, payload: 0 }
            },
            Simd => {
                const inner = self.layout(self.types.argument(type, 0));
                Layout { size: inner.size * ty.data as usize, align: inner.align, tag: 0, payload: 0 }
            },
            Tuple | Struct => {
                const ends = self.offsetsOf(type, 0);
                Layout { size: ends.get()[ends.get().length - 2], align: ends.get()[ends.get().length - 1], tag: 0, payload: 0 }
            },
            Enum => {
                let size: usize = 0;
                let align: usize = 1;
                for (const v of 0..self.fieldCount(type)) {
                    const ends = self.offsetsOf(type, v);
                    size = size.max(ends.get()[ends.get().length - 2]);
                    align = align.max(ends.get()[ends.get().length - 1]);
                }
                const tag: usize = match (self.tagType(type)) { "uint8_t" => 1, "uint16_t" => 2, "int32_t" => 4, _ => 8 };
                const payload = (tag + align - 1) / align * align;
                const whole = align.max(tag);
                Layout { size: (payload + size + whole - 1) / whole * whole, align: whole, tag: tag, payload: payload }
            },
            _ => Layout { size: 0, align: 1, tag: 0, payload: 0 },
        };
        self.machine.layouts.set(type, result);
        return result;
    }

    // Whether the size of a type depends on the size of pointers.
    private function holdsPointers(self: &mut Compiler, type: u32): bool {
        const ty = self.types.get(type);
        return match (ty.kind) {
            Isize | Usize | Pointer | ForeignFunction | Str | Slice | Function | Reference => true,
            Array => self.holdsPointers(self.types.argument(type, 0)),
            Tuple | Struct | Enum => {
                const variants = ty.kind == TypeKind.Enum ? self.fieldCount(type) : 1;
                for (const variant of 0..variants) {
                    for (const part of self.partsOf(type, variant).intoIterator()) { if (self.holdsPointers(part)) { return true; } }
                }
                false
            },
            _ => false,
        };
    }

    // Types of the fields of a tuple or struct, or of the payload of a variant.
    function partsOf(self: &mut Compiler, type: u32, variant: u32): Vector<u32> {
        const kind = self.types.kind(type);
        if (kind == TypeKind.Tuple) { return self.types.argumentList(type); }
        if (kind == TypeKind.Enum) { return self.payload(type, variant); }
        let parts = Vector<u32>.new();
        for (const i of 0..self.fieldCount(type)) { parts.push(self.fieldType(type, i)); }
        return parts;
    }

    // Offsets of the parts, followed by the total size and alignment.
    private function offsetsOf(self: &mut Compiler, type: u32, variant: u32): Rc<Vector<usize>> {
        const key = type as u64 << 32 | variant as u64;
        const known = self.machine.offsets.get(key);
        if (known != null) { return known!.share(); }
        let out = Vector<usize>.new();
        let at: usize = 0;
        let align: usize = 1;
        const isUnion = self.isUnion(type);
        let largest: usize = 0;
        for (const part of self.partsOf(type, variant).intoIterator()) {
            const layout = self.layout(part);
            largest = largest.max(layout.size);
            if (isUnion) { at = 0; }
            at = (at + layout.align - 1) / layout.align * layout.align;
            out.push(at);
            at += layout.size;
            align = align.max(layout.align);
        }
        out.push((largest.max(at) + align - 1) / align * align);
        out.push(align);
        const shared = Rc.new(out);
        self.machine.offsets.set(key, shared.share());
        return shared;
    }

    // Address of a field, or of a payload value behind the tag.
    function partAddress(self: &mut Compiler, address: u64, type: u32, variant: u32, index: u32): u64 {
        const offset = self.offsetsOf(type, variant).get()[index];
        const start = self.types.kind(type) == TypeKind.Enum ? self.layout(type).payload : 0;
        return address + offset as u64 + start as u64;
    }

    // Number that tells the variants of an enum apart.
    private function tagAt(self: &mut Compiler, address: u64, type: u32): Step<i64> {
        const size = self.layout(type).tag;
        const bits = self.machine.read(address, size)?;
        return Ok(size == 4 ? bitCast32(bits) as i64 : bitCast64(bits));
    }

    // Variant of the enum value at an address.
    function variantAt(self: &mut Compiler, address: u64, type: u32): Step<u32> {
        const tag = self.tagAt(address, type)?;
        const declaration = self.types.get(type).data;
        for (const v of 0..self.fieldCount(type)) { if (self.discriminant(declaration, v) == tag) { return Ok(v); } }
        return Err(self.machine.fail("compile-time code uses an invalid enum value"));
    }

    // Code

    private function code(self: &mut Compiler, instance: u32): Step<Rc<Code>> {
        const known = self.machine.codes.get(instance);
        if (known != null) { return Ok(known!.share()); }
        const kind = self.instances[instance].kind;
        if (self.instances[instance].body == null && kind == InstanceKind.Function) { self.lowerInstance(instance); }
        const copied = match (&self.instances[instance].body) { Some(body) => Some(body.clone()), None => null };
        if (copied == null) {
            const name = self.instances[instance].name.clone();
            return Err(self.machine.fail(`'${name}' cannot be called at compile time`));
        }
        const body = copied!;
        let labels = Vector<usize>.new();
        labels.resize(body.labels.length, 0);
        for (const i of 0..body.code.length) { if (body.code[i].op == Op.Label) { labels[body.code[i].a] = i; } }
        let offsets = Vector<usize>.new();
        let size: usize = 0;
        for (const local of &body.locals) {
            const layout = self.layout(local.type);
            size = (size + layout.align - 1) / layout.align * layout.align;
            offsets.push(size);
            size += layout.size;
        }
        const library = self.modules[self.instances[instance].module].path.startsWith(&`${self.standard}/`);
        const tracked = self.isTracked(instance);
        const code = Rc.new(Code { body, labels, offsets, size, tracked, library });
        self.machine.codes.set(instance, code.share());
        return Ok(code);
    }

    // Run a function. `arguments` are operands of the calling frame.
    private function invokeCode(self: &mut Compiler, instance: u32, environment: u64, first: u64 | null, caller: &Call, list: u32, dest: u64): Step<void> {
        const kind = self.instances[instance].kind;
        if (kind == InstanceKind.Foreign) { return self.foreign(instance, caller, list, dest); }
        const code = self.code(instance)?;
        const base = self.machine.allocate(code.get().size)?;
        let index: usize = 1;
        if (first != null) {
            self.machine.write(base + code.get().offsets[1] as u64, 8, first!)?;
            index = 2;
        }
        const body = &caller.code.get().body;
        for (const i of 0..body.count(list)) {
            self.storeOperand(caller, body.item(list, i), base + code.get().offsets[index + i as usize] as u64)?;
        }
        self.execute(code, base, environment, dest)?;
        return Ok();
    }

    // Run code whose arguments are in place, then copy its result.
    private function execute(self: &mut Compiler, code: Rc<Code>, given: u64, environment: u64, dest: u64 | null): Step<void> {
        if (self.machine.depth >= MAX_DEPTH) { return Err(self.machine.fail("compile-time code recurses too deeply")); }
        self.machine.depth += 1;
        const base = given == 0 ? self.machine.allocate(code.get().size)? : given;
        let live = Vector<bool>.new();
        live.resize(code.get().body.locals.length, false);
        let call = Call { code: code.share(), base: base, environment: environment, live: live, moved: Vector.new() };
        const body = &code.get().body;
        // The closure no longer destroys what the body takes.
        if (body.taken > 0) { self.machine.closures.set(environment, Vector.new()); }
        let next: usize = 0;
        while (true) {
            const i = body.code[next];
            next += 1;
            self.machine.steps += 1;
            if (self.machine.steps > self.machine.limit) { return Err(self.machine.fail("compile-time code runs too long")); }
            match (i.op) {
                Jump => { next = code.get().labels[i.a]; },
                Branch => { if (self.scalar(&call, i.a)? == 0) { next = code.get().labels[i.b]; } },
                Label | End => {},
                Return => { break; },
                Suspend => { return Err(self.machine.fail("async functions cannot wait at compile time")); },
                _ => {
                    const done = self.instruction(&mut call, i);
                    if (done.isErr()) {
                        if (self.machine.at == 0 && !code.get().tracked) { self.machine.at = i.node; }
                        return done;
                    }
                },
            }
        }
        if (dest != null) { self.machine.copy(dest!, base + code.get().offsets[0] as u64, self.layout(body.result).size)?; }
        self.machine.release(base, true);
        self.machine.depth -= 1;
        return Ok();
    }

    // Places and operands

    private function address(self: &mut Compiler, call: &Call, id: u32): Step<u64> {
        const body = &call.code.get().body;
        const place = body.place(id);
        let at = place.isGlobal ? self.computeGlobal(place.local)? : call.base + call.code.get().offsets[place.local] as u64;
        let type = place.isGlobal ? self.instances[place.local].result : body.locals[place.local].type;
        for (const i of 0..place.count) {
            const step = body.step(place, i);
            const kind = self.types.kind(type);
            match (step.kind) {
                Capture => { at = self.machine.read(call.environment + step.index as u64 * 8, 8)?; },
                Dereference => { if (self.types.kind(step.type) != TypeKind.Dyn) { at = self.machine.read(at, 8)?; } },
                Field => {
                    if (kind == TypeKind.Slice || kind == TypeKind.Str) {
                        at += step.index as u64 * 8;
                    } else {
                        at = self.partAddress(at, type, 0, step.index);
                    }
                },
                Payload => { at = self.partAddress(at, type, step.variant, step.index); },
                Index => {
                    if (kind != TypeKind.Array) { at = self.machine.read(at, 8)?; }
                    const position = self.scalar(call, step.index)?;
                    at += position * self.layout(step.type).size as u64;
                },
            }
            type = step.type;
        }
        return Ok(at);
    }

    private function refuseWide(self: &mut Compiler, type: u32): Step<void> {
        return self.types.isInteger(type) && self.types.bits(type) > 64 ? Err(self.machine.wide()) : Ok();
    }

    // Bits of an operand of at most eight bytes.
    private function scalar(self: &mut Compiler, call: &Call, id: u32): Step<u64> {
        const operand = call.code.get().body.operand(id);
        self.refuseWide(operand.type)?;
        return match (operand.kind) {
            Copy | Move => {
                const at = self.address(call, operand.value as u32)?;
                const size = self.layout(operand.type).size;
                self.machine.read(at, size)
            },
            Integer => Ok(self.masked(operand.type, operand.value)),
            Float => {
                const value = self.text(operand.value as u32).parseF64() ?? 0.0;
                Ok(floatBits(operand.type, value))
            },
            CText => {
                const text = `${self.text(operand.value as u32)}\0`;
                self.machine.text(text.bytes())
            },
            _ => Ok(0),
        };
    }

    // Copy an operand into memory.
    private function storeOperand(self: &mut Compiler, call: &Call, id: u32, to: u64): Step<void> {
        const operand = call.code.get().body.operand(id);
        const size = self.layout(operand.type).size;
        if (size == 0) { return Ok(); }
        match (operand.kind) {
            Copy | Move => {
                const from = self.address(call, operand.value as u32)?;
                return self.machine.copy(to, from, size);
            },
            Text => {
                const text = self.text(operand.value as u32).toString();
                const data = self.machine.text(text.bytes())?;
                self.machine.write(to, 8, data)?;
                return self.machine.write(to + 8, 8, text.length as u64);
            },
            Zero => {
                for (const i of 0..size) { self.machine.write(to + i as u64, 1, 0)?; }
                return Ok();
            },
            _ => {
                const value = self.scalar(call, id)?;
                return self.machine.write(to, size, value);
            },
        }
    }

    // Keep the bits that belong to an integer type.
    private function masked(self: &Compiler, type: u32, value: u64): u64 {
        if (!self.types.isInteger(type)) { return value; }
        const bits = self.types.bits(type);
        return bits == 64 ? value : value & ((1 as u64 << bits) - 1);
    }

    private function signed(self: &Compiler, type: u32, value: u64): i64 {
        if (!self.types.isInteger(type) || !self.types.isSigned(type)) { return bitCast64(value); }
        const shift = 64 - self.types.bits(type);
        return bitCast64(value << shift) >> shift;
    }

    // Ownership of moved values

    private function released(self: &mut Compiler, call: &mut Call, id: u32): void {
        const operand = call.code.get().body.operand(id);
        if (operand.kind != OperandKind.Move) { return; }
        const place = call.code.get().body.place(operand.value as u32);
        if (!call.code.get().body.isOwned(place) || !self.needsDrop(place.type)) { return; }
        if (place.count == 0) { call.live[place.local] = false; } else { call.moved.push(operand.value as u32); }
    }

    private function releasedList(self: &mut Compiler, call: &mut Call, list: u32): void {
        for (const i of 0..call.code.get().body.count(list)) {
            const item = call.code.get().body.item(list, i);
            self.released(call, item);
        }
    }

    // A place received a new value, so nothing below it is moved.
    private function restored(self: &Compiler, call: &mut Call, place: Place): void {
        let i: usize = 0;
        while (i < call.moved.length) {
            const body = &call.code.get().body;
            const below = body.isPrefix(place, place.count, body.place(call.moved[i]));
            if (below) { call.moved.swapRemove(i); } else { i += 1; }
        }
    }

    // Destroy what is left of a place after moves out of it.
    private function destroyPlace(self: &mut Compiler, call: &Call, place: Place, count: u32, type: u32, address: u64): Step<void> {
        if (!self.needsDrop(type)) { return Ok(); }
        const body = &call.code.get().body;
        let inside = false;
        for (const id of &call.moved) {
            const other = body.place(*id);
            if (!body.isPrefix(place, count, other)) { continue; }
            if (other.count == count) { return Ok(); }
            inside = true;
        }
        if (!inside) { return self.destroyValue(type, address); }
        const isEnum = self.types.kind(type) == TypeKind.Enum;
        const variant = isEnum ? self.variantAt(address, type)? : 0;
        const wanted = isEnum ? Projection.Payload : Projection.Field;
        const parts = self.partsOf(type, variant);
        for (const i of 0..parts.length) {
            const part = self.partAddress(address, type, variant, i as u32);
            let path: Place | null = null;
            for (const id of &call.moved) {
                const other = body.place(*id);
                if (other.count <= count || !body.isPrefix(place, count, other)) { continue; }
                const step = body.step(other, count);
                if (step.kind == wanted && step.index == i as u32 && step.variant == variant) { path = other; }
            }
            if (path == null) {
                self.destroyValue(parts[i], part)?;
            } else {
                self.destroyPlace(call, path!, count + 1, parts[i], part)?;
            }
        }
        return Ok();
    }

    private function destroyValue(self: &mut Compiler, type: u32, address: u64): Step<void> {
        if (!self.needsDrop(type)) { return Ok(); }
        const method = self.dropMethod(type);
        if (method != null) {
            const found = method!;
            const instance = self.instance(found.node, found.module, found.env);
            const code = self.code(instance)?;
            const base = self.machine.allocate(code.get().size)?;
            self.machine.write(base + code.get().offsets[1] as u64, 8, address)?;
            self.execute(code, base, 0, null)?;
        }
        const ty = self.types.get(type);
        if (ty.kind == TypeKind.Function) {
            const environment = self.machine.read(address + 8, 8)?;
            const held = self.machine.closures.remove(environment);
            if (held != null) {
                for (const item of &held!) { self.destroyValue(item.type, item.address)?; }
                self.machine.release(environment, false);
            }
        } else if (ty.kind == TypeKind.Array) {
            const inner = self.types.argument(type, 0);
            const size = self.layout(inner).size as u64;
            for (const i of 0..ty.data) { self.destroyValue(inner, address + i as u64 * size)?; }
        } else {
            const variant = ty.kind == TypeKind.Enum ? self.variantAt(address, type)? : 0;
            const parts = self.partsOf(type, variant);
            for (const i of 0..parts.length) {
                const part = self.partAddress(address, type, variant, i as u32);
                self.destroyValue(parts[i], part)?;
            }
        }
        return Ok();
    }

    // Instructions

    private function instruction(self: &mut Compiler, call: &mut Call, i: Instruction): Step<void> {
        const shared = call.code.share();
        const body = &shared.get().body;
        const target = body.place(i.dest);
        const type = target.type;
        const dest: u64 = i.dest == 0 || i.op == Op.Live || i.op == Op.Empty ? 0 : self.address(call, i.dest)?;
        const size = i.dest == 0 ? 0 as usize : self.layout(type).size;
        match (i.op) {
            Assign => {
                if (i.dest != 0) { self.storeOperand(call, i.a, dest)?; }
                self.released(call, i.a);
                if (target.count > 0 && body.isOwned(target)) { self.restored(call, target); }
            },
            Unary => {
                if (self.types.kind(type) == TypeKind.Simd) {
                    return Err(self.machine.fail("vector operators cannot be used at compile time"));
                }
                const value = self.scalar(call, i.a)?;
                let result = value ^ 1;
                if (i.kind == Tok.Tilde as u32) {
                    result = self.masked(type, ~value);
                } else if (i.kind == Tok.Minus as u32 && self.types.isFloat(type)) {
                    result = floatBits(type, -floatOf(type, value));
                } else if (i.kind == Tok.Minus as u32) {
                    result = self.integerResult(Tok.Minus, type, 0, value)?;
                }
                self.machine.write(dest, size, result)?;
            },
            Binary => {
                const result = self.compareOrCompute(call, i, type)?;
                self.machine.write(dest, size, result)?;
            },
            Cast => { self.castValue(call, i, type, dest)?; },
            Borrow => {
                const from = self.address(call, i.a)?;
                if (self.types.kind(body.place(i.a).type) == TypeKind.Dyn) {
                    self.machine.copy(dest, from, 16)?;
                } else {
                    self.machine.write(dest, 8, from)?;
                }
            },
            Aggregate => {
                if (i.kind == UNION) { return Err(self.machine.fail("unions cannot be used at compile time")); }
                self.aggregateValue(call, i, type, dest)?;
                self.releasedList(call, i.a);
            },
            Slice => {
                const from = self.scalar(call, i.b)?;
                const to = self.scalar(call, i.c)?;
                const holder = self.machine.allocate(16)?;
                self.storeOperand(call, i.a, holder)?;
                const data = self.machine.read(holder, 8)?;
                const length = self.machine.read(holder + 8, 8)?;
                self.machine.release(holder, true);
                if (from > to || to > length) { return Err(self.machine.trap(type == STR ? "string range out of bounds" : "slice range out of bounds")); }
                if (type == STR) {
                    for (const edge of [from, to]) {
                        const first = *edge < length ? self.machine.read(data + *edge, 1)? : 0;
                        if ((first & 0xC0) == 0x80) {
                            return Err(self.machine.trap("string range splits a UTF-8 character"));
                        }
                    }
                }
                const step = type == STR ? 1 as u64 : self.layout(self.types.argument(type, 0)).size as u64;
                self.machine.write(dest, 8, data + from * step)?;
                self.machine.write(dest + 8, 8, to - from)?;
            },
            Tag => {
                const from = self.address(call, i.a)?;
                const tag = self.tagAt(from, body.place(i.a).type)?;
                self.machine.write(dest, size, unsigned(tag))?;
            },
            Call => {
                if (i.kind == 1) { return Err(self.machine.fail("compile-time code cannot use graphics cards")); }
                self.invokeCode(i.a, 0, null, call, i.b, dest)?;
                self.releasedList(call, i.b);
            },
            CallValue => {
                const callee = self.machine.allocate(16)?;
                self.storeOperand(call, i.a, callee)?;
                const target = self.machine.read(callee, 8)?;
                const foreign = self.types.kind(body.operand(i.a).type) == TypeKind.ForeignFunction;
                const environment = foreign ? 0 as u64 : self.machine.read(callee + 8, 8)?;
                self.machine.release(callee, true);
                if (target < FUNCTIONS) { return Err(self.machine.fail("compile-time code calls an invalid function")); }
                self.invokeCode((target - FUNCTIONS) as u32, environment, null, call, i.b, dest)?;
                self.releasedList(call, i.b);
            },
            CallMethod => {
                const holder = self.machine.allocate(16)?;
                self.storeOperand(call, i.a, holder)?;
                const data = self.machine.read(holder, 8)?;
                const table = self.machine.read(holder + 8, 8)? as usize;
                self.machine.release(holder, true);
                const method = self.tables[table].methods[i.c];
                self.invokeCode(method, 0, data, call, i.b, dest)?;
                self.releasedList(call, i.b);
            },
            Intrinsic => {
                self.builtin(call, i, type, dest)?;
                self.releasedList(call, i.b);
            },
            MakeClosure => {
                self.machine.write(dest, 8, FUNCTIONS + i.a as u64)?;
                if (self.types.kind(type) == TypeKind.ForeignFunction) { return Ok(); }
                let environment: u64 = 0;
                if (i.kind == 1) {
                    environment = self.ownedEnvironment(call, i)?;
                } else if (i.b != 0) {
                    environment = self.scalar(call, i.b)?;
                }
                self.machine.write(dest + 8, 8, environment)?;
            },
            MakeDyn => {
                const data = self.scalar(call, i.a)?;
                self.machine.write(dest, 8, data)?;
                self.machine.write(dest + 8, 8, i.b as u64)?;
            },
            CheckIndex => {
                const (at, length) = (self.scalar(call, i.a)?, self.scalar(call, i.b)?);
                if (at >= length) { return Err(self.machine.trap(`index ${at} is out of bounds for length ${length}`)); }
            },
            Trap => {
                const message = self.text(i.a).toString();
                return Err(self.machine.trap(&message));
            },
            TrapUnless => {
                if (self.scalar(call, i.a)? == 0) {
                    const message = self.text(i.b).toString();
                    return Err(self.machine.trap(&message));
                }
            },
            Empty => {},
            Live => {
                call.live[target.local] = true;
                self.restored(call, target);
            },
            Drop => {
                if (call.live[target.local]) {
                    call.live[target.local] = false;
                    self.destroyPlace(call, target, 0, type, dest)?;
                }
            },
            DropValue => {
                if (body.isOwned(target)) {
                    self.destroyPlace(call, target, target.count, type, dest)?;
                } else {
                    self.destroyValue(type, dest)?;
                }
            },
            _ => { return Err(self.machine.fail("compile-time code reached an unreachable place")); },
        }
        return Ok();
    }

    private function ownedEnvironment(self: &mut Compiler, call: &mut Call, i: Instruction): Step<u64> {
        const shared = call.code.share();
        const body = &shared.get().body;
        const count = body.count(i.c);
        if (count == 0) { return Ok(0); }
        // Slots first, then the captured values.
        let size = count as usize * 8;
        let places = Vector<usize>.new();
        for (const n of 0..count) {
            const layout = self.layout(body.operand(body.item(i.c, n)).type);
            size = (size + layout.align - 1) / layout.align * layout.align;
            places.push(size);
            size += layout.size;
        }
        const block = self.machine.allocate(size)?;
        let held = Vector<Held>.new();
        for (const n of 0..count) {
            const item = body.item(i.c, n);
            const at = block + places[n] as u64;
            self.storeOperand(call, item, at)?;
            self.machine.write(block + n as u64 * 8, 8, at)?;
            held.push(Held { type: body.operand(item).type, address: at });
        }
        self.machine.closures.set(block, held);
        self.releasedList(call, i.c);
        return Ok(block);
    }

    private function aggregateValue(self: &mut Compiler, call: &Call, i: Instruction, type: u32, dest: u64): Step<void> {
        const body = &call.code.get().body;
        const kind = self.types.kind(type);
        const count = body.count(i.a);
        if (i.c == 1) {
            const item = body.item(i.a, 0);
            const step = self.layout(self.types.argument(type, 0)).size as u64;
            for (const n of 0..self.types.get(type).data) { self.storeOperand(call, item, dest + n as u64 * step)?; }
            return Ok();
        }
        if (kind == TypeKind.Slice || kind == TypeKind.Str) {
            for (const n of 0..count) { self.storeOperand(call, body.item(i.a, n), dest + n as u64 * 8)?; }
            return Ok();
        }
        const variant: u32 = kind == TypeKind.Enum ? i.kind - 1 : 0;
        // Fields may read the old value of the destination.
        const size = self.layout(type).size;
        const work = self.machine.allocate(size)?;
        if (kind == TypeKind.Enum) {
            const tag = self.discriminant(self.types.get(type).data, variant);
            self.machine.write(work, self.layout(type).tag, unsigned(tag))?;
        }
        for (const n of 0..count) {
            const at = kind == TypeKind.Array
                ? work + n as u64 * self.layout(self.types.argument(type, 0)).size as u64
                : self.partAddress(work, type, variant, n);
            self.storeOperand(call, body.item(i.a, n), at)?;
        }
        self.machine.copy(dest, work, size)?;
        self.machine.release(work, true);
        return Ok();
    }

    // Numbers

    private function compareOrCompute(self: &mut Compiler, call: &Call, i: Instruction, type: u32): Step<u64> {
        const operator = tokenOf(i.kind);
        const inner = call.code.get().body.operand(i.a).type;
        if (inner == STR) {
            const (left, right) = (self.textValue(call, i.a)?, self.textValue(call, i.b)?);
            return Ok(ordered(operator, left.compare(&right)) ? 1 : 0);
        }
        if (self.types.kind(inner) == TypeKind.Simd) {
            return Err(self.machine.fail("vector operators cannot be used at compile time"));
        }
        const (a, b) = (self.scalar(call, i.a)?, self.scalar(call, i.b)?);
        if (type == BOOL) {
            if (inner == BOOL && operator != Tok.EqualEqual && operator != Tok.BangEqual) {
                return Ok(match (operator) { Amp => a & b, Pipe => a | b, _ => a ^ b });
            }
            if (self.types.isFloat(inner)) {
                const (x, y) = (floatOf(inner, a), floatOf(inner, b));
                const holds = match (operator) {
                    EqualEqual => x == y, BangEqual => x != y, Less => x < y, LessEqual => x <= y, Greater => x > y, _ => x >= y,
                };
                return Ok(holds ? 1 : 0);
            }
            let order: i32 = 0;
            if (self.types.isInteger(inner) && self.types.isSigned(inner)) {
                const (x, y) = (self.signed(inner, a), self.signed(inner, b));
                order = x < y ? -1 : x > y ? 1 : 0;
            } else {
                order = a < b ? -1 : a > b ? 1 : 0;
            }
            return Ok(ordered(operator, order) ? 1 : 0);
        }
        if (self.types.isFloat(type)) {
            const (x, y) = (floatOf(type, a), floatOf(type, b));
            const value = match (operator) { Plus => x + y, Minus => x - y, Star => x * y, Slash => x / y, _ => x % y };
            return Ok(floatBits(type, value));
        }
        if (operator == Tok.LessLess || operator == Tok.GreaterGreater) {
            const bits = self.types.bits(type) as u64;
            if (b >= bits) { return Err(self.machine.trap("shift count out of range")); }
            if (operator == Tok.LessLess) { return Ok(self.masked(type, a << b)); }
            return Ok(self.types.isSigned(type) ? self.masked(type, unsigned(self.signed(type, a) >> b)) : a >> b);
        }
        return self.integerResult(operator, type, a, b);
    }

    private function integerResult(self: &mut Compiler, operator: Tok, type: u32, a: u64, b: u64): Step<u64> {
        const isSigned = self.types.isSigned(type);
        if (operator == Tok.Slash || operator == Tok.Percent) {
            if (b == 0) { return Err(self.machine.trap("division by zero")); }
            if (!isSigned) { return Ok(operator == Tok.Slash ? a / b : a % b); }
        }
        if (operator == Tok.Amp) { return Ok(a & b); }
        if (operator == Tok.Pipe) { return Ok(a | b); }
        if (operator == Tok.Caret) { return Ok(a ^ b); }
        const bits = self.types.bits(type);
        if (isSigned) {
            const (x, y) = (self.signed(type, a), self.signed(type, b));
            if (operator == Tok.Percent) { return Ok(y == -1 ? 0 : self.masked(type, unsigned(x % y))); }
            const result = match (operator) {
                Plus => x.checkedAdd(y),
                Minus => x.checkedSub(y),
                Star => x.checkedMul(y),
                _ => y == -1 ? (0 as i64).checkedSub(x) : Some(x / y),
            };
            const limit: i64 = bits == 64 ? 0 : 1 as i64 << (bits - 1);
            if (result == null || bits < 64 && (result! < -limit || result! >= limit)) {
                return Err(self.machine.trap("integer overflow"));
            }
            return Ok(self.masked(type, unsigned(result!)));
        }
        const result = match (operator) { Plus => a.checkedAdd(b), Minus => a.checkedSub(b), _ => a.checkedMul(b) };
        if (result == null || self.masked(type, result!) != result!) { return Err(self.machine.trap("integer overflow")); }
        return Ok(result!);
    }

    private function castValue(self: &mut Compiler, call: &Call, i: Instruction, to: u32, dest: u64): Step<void> {
        const from = call.code.get().body.operand(i.a).type;
        self.refuseWide(to)?;
        const size = self.layout(to).size;
        const (fromInteger, toInteger) = (self.types.isInteger(from), self.types.isInteger(to));
        const (fromFloat, toFloat) = (self.types.isFloat(from), self.types.isFloat(to));
        if (fromInteger && toInteger) {
            const value = self.scalar(call, i.a)?;
            const wide = self.signed(from, value);
            const kept = self.masked(to, self.types.isSigned(from) ? unsigned(wide) : value);
            const negative = self.types.isSigned(from) && wide < 0;
            const back = self.signed(to, kept);
            const fits = negative
                ? self.types.isSigned(to) && back == wide
                : kept == value && (!self.types.isSigned(to) || back >= 0);
            if (!fits) { return Err(self.machine.trap("integer cast out of range")); }
            return self.machine.write(dest, size, kept);
        }
        if (fromFloat && toInteger) {
            const value = floatOf(from, self.scalar(call, i.a)?);
            const bits = self.types.bits(to);
            const isSigned = self.types.isSigned(to);
            const high = (2.0).pow((isSigned ? bits - 1 : bits) as f64);
            const fits = value < high && (isSigned ? bits == 64 ? value >= -high : value > -high - 1.0 : value > -1.0);
            if (!fits) { return Err(self.machine.trap("float cast out of range")); }
            const kept = isSigned ? self.masked(to, unsigned(value as i64)) : value as u64;
            return self.machine.write(dest, size, kept);
        }
        if (toFloat && (fromInteger || fromFloat)) {
            const value = self.scalar(call, i.a)?;
            const wide = fromFloat ? floatOf(from, value) : self.types.isSigned(from) ? self.signed(from, value) as f64 : value as f64;
            return self.machine.write(dest, size, floatBits(to, wide));
        }
        if (self.types.kind(to) == TypeKind.Function && self.types.kind(from) == TypeKind.Reference) {
            const place = self.scalar(call, i.a)?;
            return self.machine.copy(dest, place, size);
        }
        if (self.layout(from).size == size) { return self.storeOperand(call, i.a, dest); }
        const value = self.scalar(call, i.a)?;
        return self.machine.write(dest, size, value);
    }

    // Calls into the runtime

    private function textValue(self: &mut Compiler, call: &Call, id: u32): Step<String> {
        const holder = self.machine.allocate(16)?;
        self.storeOperand(call, id, holder)?;
        const (data, length) = (self.machine.read(holder, 8)?, self.machine.read(holder + 8, 8)?);
        self.machine.release(holder, true);
        const bytes = self.machine.bytes(data, length as usize)?;
        return Ok(String.fromUtf8(&bytes) ?? String.new());
    }

    private function builtin(self: &mut Compiler, call: &Call, i: Instruction, type: u32, dest: u64): Step<void> {
        const body = &call.code.get().body;
        const name = self.text(i.a).toString();
        if (name == "panic") {
            const message = self.textValue(call, body.item(i.b, 0))?;
            return Err(self.machine.trap(&message));
        }
        if (name == "forget" || name == "requireStatic" || name == "requireApart" || name == "atomicFence") { return Ok(); }
        const size = i.dest == 0 ? 0 as usize : self.layout(type).size;
        const inner = body.count(i.c) > 0 ? body.item(i.c, 0) : VOID;
        const width = self.layout(inner).size;
        if (name == "bitCast") { return self.storeOperand(call, body.item(i.b, 0), dest); }
        if (name == "volatileWrite" || name == "atomicStore") {
            const place = self.scalar(call, body.item(i.b, 0))?;
            return self.storeOperand(call, body.item(i.b, 1), place);
        }
        if (name == "volatileRead" || name == "atomicLoad") {
            const place = self.scalar(call, body.item(i.b, 0))?;
            return self.machine.copy(dest, place, size);
        }
        let args: [u64; 3] = [0; 3];
        for (const n of 0..body.count(i.b).min(3)) { args[n] = self.scalar(call, body.item(i.b, n))?; }
        if (name.startsWith("atomic")) {
            const old = self.machine.read(args[0], width)?;
            const next = match (name.asStr()) {
                "atomicSwap" => args[1],
                "atomicAdd" => self.masked(inner, wrappingAdd(old, args[1])),
                "atomicSub" => self.masked(inner, wrappingSub(old, args[1])),
                "atomicAnd" => old & args[1],
                "atomicOr" => old | args[1],
                _ => old == args[1] ? args[2] : old,
            };
            self.machine.write(args[0], width, next)?;
            return self.machine.write(dest, size, old);
        }
        if (name == "sliceFrom" || name == "mutSliceFrom" || name == "strFrom") {
            self.machine.write(dest, 8, args[0])?;
            return self.machine.write(dest + 8, 8, args[1]);
        }
        if (i.dest != 0) { self.refuseWide(type)?; }
        // Containers may work with the sizes in the memory of this machine, but
        // the program must not see them when its own sizes are different.
        const isMeasure = name == "sizeOf" || name == "alignOf";
        if (isMeasure && self.narrow && !call.code.get().library && self.holdsPointers(inner)) {
            const shown = self.describe(inner);
            return Err(self.machine.fail(&`the size of ${shown} on this target is not known at compile time`));
        }
        const bits = self.types.isInteger(inner) ? self.types.bits(inner) : 64;
        const value: u64 = match (name.asStr()) {
            "sizeOf" => width as u64,
            "alignOf" => self.layout(inner).align as u64,
            "minValue" => {
                if (self.types.isFloat(inner)) {
                    floatBits(inner, inner == F32 ? -3.4028234663852886e38 : -1.7976931348623157e308)
                } else {
                    self.types.isSigned(inner) ? 1 as u64 << (bits - 1) : 0
                }
            },
            "maxValue" => {
                if (self.types.isFloat(inner)) {
                    floatBits(inner, inner == F32 ? 3.4028234663852886e38 : 1.7976931348623157e308)
                } else {
                    self.masked(inner, self.types.isSigned(inner) ? (1 as u64 << (bits - 1)) - 1 : ~(0 as u64))
                }
            },
            "pointerAdd" => wrappingAdd(args[0], wrappingMul(args[1], width as u64)),
            "truncate" => {
                const from = body.operand(body.item(i.b, 0)).type;
                self.masked(type, unsigned(self.signed(from, args[0])))
            },
            "wrappingAdd" => self.masked(type, wrappingAdd(args[0], args[1])),
            "wrappingSub" => self.masked(type, wrappingSub(args[0], args[1])),
            "wrappingMul" => self.masked(type, wrappingMul(args[0], args[1])),
            "multiplyHigh" => (args[0] as u128 * args[1] as u128 >> 64) as u64,
            "addOverflow" | "subOverflow" | "mulOverflow" => {
                const operator = name.startsWith("add") ? Tok.Plus : name.startsWith("sub") ? Tok.Minus : Tok.Star;
                const exact = self.integerResult(operator, inner, args[0], args[1]);
                const wrapped = match (operator) {
                    Plus => wrappingAdd(args[0], args[1]),
                    Minus => wrappingSub(args[0], args[1]),
                    _ => wrappingMul(args[0], args[1]),
                };
                // Overflow is an answer here, not a failure.
                if (exact.isErr()) {
                    self.machine.problem.clear();
                    self.machine.isPanic = false;
                }
                self.machine.write(args[2], width, self.masked(inner, wrapped))?;
                exact.isErr() ? 1 : 0
            },
            "countOnes" => countOnes(args[0]) as u64,
            "leadingZeros" => leadingZeros(args[0]) as u64 - (64 - bits) as u64,
            "trailingZeros" => (trailingZeros(args[0]) as u64).min(bits as u64),
            _ => { return Err(self.machine.fail(`'${name}' cannot be used at compile time`)); },
        };
        return self.machine.write(dest, size, value);
    }

    private function foreign(self: &mut Compiler, instance: u32, call: &Call, list: u32, dest: u64): Step<void> {
        const body = &call.code.get().body;
        const name = self.instances[instance].name.clone();
        let args: [u64; 4] = [0; 4];
        for (const n of 0..body.count(list).min(4)) { args[n] = self.scalar(call, body.item(list, n))?; }
        match (name.asStr()) {
            "doom_rt_allocate" => {
                const block = self.machine.allocate(args[0] as usize)?;
                return self.machine.write(dest, 8, block);
            },
            "doom_rt_reallocate" => {
                const block = self.machine.allocate(args[2] as usize)?;
                if (args[1] > 0) {
                    self.machine.copy(block, args[0], args[1].min(args[2]) as usize)?;
                    self.machine.release(args[0], false);
                }
                return self.machine.write(dest, 8, block);
            },
            "doom_rt_release" => {
                if (args[0] != 0 && args[1] > 0) {
                    self.machine.locate(args[0], args[1] as usize)?;
                    self.machine.release(args[0], false);
                }
                return Ok();
            },
            "memmove" | "memcpy" => {
                self.machine.copy(args[0], args[1], args[2] as usize)?;
                return dest == 0 ? Ok() : self.machine.write(dest, 8, args[0]);
            },
            "doom_rt_find" => {
                const text = self.machine.bytes(args[0], args[1] as usize)?;
                const wanted = self.machine.bytes(args[2], args[3] as usize)?;
                return self.machine.write(dest, 8, findBytes(&text, &wanted) as u64);
            },
            "doom_rt_parse_f64" => {
                const bytes = self.machine.bytes(args[0], args[1] as usize)?;
                const value = (String.fromUtf8(&bytes) ?? String.new()).parseF64() ?? 0.0;
                return self.machine.write(dest, 8, value.toBits());
            },
            "doom_rt_format_f64" | "doom_rt_format_fixed" => {
                const value = floatOf(F64, args[0]);
                const text = name == "doom_rt_format_f64"
                    ? args[2] != 0 ? `${value as f32}` : `${value}`
                    : value.toFixed(args[1] as u32);
                const to = name == "doom_rt_format_f64" ? args[1] : args[2];
                const bytes = text.bytes();
                for (const n of 0..bytes.length) { self.machine.write(to + n as u64, 1, bytes[n] as u64)?; }
                return self.machine.write(dest, 4, bytes.length as u64);
            },
            _ => {},
        }
        if (self.machine.world != null && self.effect(&name, &args, dest)?) { return Ok(); }
        const (x, y) = (floatOf(F64, args[0]), floatOf(F64, args[1]));
        const value = match (name.asStr()) {
            "sqrt" => x.sqrt(), "pow" => x.pow(y), "floor" => x.floor(), "ceil" => x.ceil(), "round" => x.round(),
            "trunc" => x.trunc(), "fabs" => x.abs(), "sin" => x.sin(), "cos" => x.cos(), "tan" => x.tan(),
            "asin" => x.asin(), "acos" => x.acos(), "atan" => x.atan(), "atan2" => x.atan2(y), "exp" => x.exp(),
            "log" => x.log(), "log2" => x.log2(), "log10" => x.log10(), "hypot" => x.hypot(y), "cbrt" => x.cbrt(),
            _ => { return Err(self.machine.fail(`the C function '${name}' cannot be called at compile time`)); },
        };
        return self.machine.write(dest, 8, value.toBits());
    }

    // Whole programs

    // Runtime functions that only whole programs may call. Those that are
    // missing have effects outside the program or depend on them.
    private function effect(self: &mut Compiler, name: str, args: []u64, dest: u64): Step<bool> {
        match (name) {
            "doom_rt_write" => {
                const bytes = self.machine.bytes(args[1], args[2] as usize)?;
                const world = &mut self.machine.world!;
                if (args[0] != 1 && args[0] != 2 || world.output.length + world.errors.length + bytes.length > MAX_OUTPUT) { return Ok(false); }
                if (args[0] == 1) { world.output.append(&bytes); } else { world.errors.append(&bytes); }
                self.machine.write(dest, 8, args[2])?;
            },
            "doom_rt_mutex_new" => {
                const block = self.machine.allocate(1)?;
                self.machine.write(block, 1, 0)?;
                self.machine.write(dest, 8, block)?;
            },
            "doom_rt_mutex_free" => { self.machine.release(args[0], false); },
            // There is a single thread, which may not lock twice.
            "doom_rt_mutex_lock" => {
                const isLocked = self.machine.read(args[0], 1)?;
                self.machine.write(args[0], 1, 1)?;
                self.machine.write(dest, 1, 1 - isLocked)?;
            },
            "doom_rt_mutex_unlock" => { self.machine.write(args[0], 1, 0)?; },
            _ => { return Ok(false); },
        }
        return Ok(true);
    }

    // Run a checked program, or one of its tests. The result is null when it
    // does something that only a real process can do. Nothing outside has
    // changed then.
    function simulate(self: &mut Compiler, start: u32): Finished | null {
        self.machine = Machine.new();
        self.machine.limit = PROGRAM_STEPS;
        self.machine.world = World { output: Vector.new(), errors: Vector.new() };
        const status = self.simulated(start);
        const world = self.machine.world.take()!;
        if (status.isOk()) { return Finished { status: status.ok()!, output: world.output, errors: world.errors, steps: self.machine.steps }; }
        if (!self.machine.isPanic || self.machine.at == 0) { return null; }
        const place = self.sources.place(self.ast.get(self.machine.at).start);
        let errors = world.errors;
        errors.append(`panic: ${self.machine.problem}\n  at ${place}\n`.bytes());
        return Finished { status: 101, output: world.output, errors: errors, steps: self.machine.steps };
    }

    // Run a test, which can expect a panic.
    function simulateTest(self: &mut Compiler, test: u32): Finished | null {
        const finished = self.simulate(test) ?? return null;
        const panics = self.ast.get(self.instances[test].node).d;
        return panics == 0 ? finished : self.expectPanic(finished, test, panics - 1);
    }

    private function expectPanic(self: &Compiler, finished: Finished, test: u32, message: u32): Finished {
        if (finished.status != 0) {
            if (self.machine.problem.contains(self.text(message))) { return { ...finished, status: 0, errors: Vector.new() }; }
            let wrong = finished;
            wrong.errors.append(`  the test expects a panic with "${self.text(message)}"\n`.bytes());
            return wrong;
        }
        const place = self.sources.place(self.ast.get(self.instances[test].node).start);
        const errors = Vector.from(`panic: the test did not panic\n  at ${place}\n`.bytes());
        return { ...finished, status: 101, errors };
    }

    // Why the last program could not run here.
    function problem(self: &Compiler): str {
        return self.machine.problem.asStr();
    }

    private function simulated(self: &mut Compiler, start: u32): Step<i32> {
        if (self.starter != 0) { return Err(self.machine.fail("async functions cannot run at compile time")); }
        for (const i of 0..self.initializers.length) { self.computeGlobal(self.initializers[i])?; }
        const type = self.instances[start].result;
        const result = self.machine.allocate(self.layout(type).size.max(4))?;
        const code = self.code(start)?;
        self.execute(code, 0, 0, result)?;
        if (self.finisher == 0) { return self.machine.read(result, 4).map((bits) => type == I32 ? bitCast32(bits) : 0); }
        // The finisher takes the result of `main` and returns the status.
        const finisher = self.code(self.finisher)?;
        const base = self.machine.allocate(finisher.get().size)?;
        self.machine.copy(base + finisher.get().offsets[1] as u64, result, self.layout(type).size)?;
        const status = self.machine.allocate(4)?;
        self.execute(finisher, base, 0, status)?;
        return self.machine.read(status, 4).map(bitCast32);
    }
}

function unsigned(value: i64): u64 {
    return unsafe { bitCast<i64, u64>(value) };
}

function bitCast32(value: u64): i32 {
    return unsafe { bitCast<u32, i32>(truncate<u32, u64>(value)) };
}

function bitCast64(value: u64): i64 {
    return unsafe { bitCast<u64, i64>(value) };
}

// Floats are computed in double precision and rounded once, which gives the
// same results as single precision for these operations.
export function floatOf(type: u32, bits: u64): f64 {
    if (type == F32) { return unsafe { bitCast<u32, f32>(truncate<u32, u64>(bits)) } as f64; }
    return unsafe { bitCast<u64, f64>(bits) };
}

function floatBits(type: u32, value: f64): u64 {
    if (type == F32) { return (value as f32).toBits() as u64; }
    return value.toBits();
}

function ordered(operator: Tok, order: i32): bool {
    return match (operator) {
        EqualEqual => order == 0,
        BangEqual => order != 0,
        Less => order < 0,
        LessEqual => order <= 0,
        Greater => order > 0,
        _ => order >= 0,
    };
}

function tokenOf(value: u32): Tok {
    for (const item of [
        Tok.Plus, Tok.Minus, Tok.Star, Tok.Slash, Tok.Percent, Tok.LessLess, Tok.GreaterGreater, Tok.Amp, Tok.Pipe,
        Tok.Caret, Tok.EqualEqual, Tok.BangEqual, Tok.Less, Tok.LessEqual, Tok.Greater, Tok.GreaterEqual,
    ]) {
        if (*item as u32 == value) { return *item; }
    }
    return Tok.None;
}
