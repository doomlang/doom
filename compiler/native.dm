// Machine code for the processors that the compiler knows itself. Debug builds
// use it, because it takes a fraction of the time that a C compiler needs.
//
// Every local lives in memory or in one register for the whole function, and
// instructions only keep values in registers while they run. Calls follow the
// rules of C, so functions of both kinds can call each other.
import { Arm64 } from "./arm64.dm";
import {
    Address, at, Atomic, BitCount, Condition, FloatOperation, FRAME, inStack, Machine, Operation, opposite, Platform, Roles, STACK, ZERO,
} from "./machine.dm";
import { Abi, X64 } from "./x64.dm";
import { TESTS } from "./assemble.dm";
import { EXTERN_C, Kind, UNION, VARIADIC } from "./ast.dm";
import { Compiler, InstanceKind } from "./compiler.dm";
import { Described, Distance, Location, Notes, Step, Unwinding, Variable } from "./dwarf.dm";
import { operatorOf } from "./cgen.dm";
import { Tok } from "./lexer.dm";
import { Body, Instruction, Local, Op, OperandKind, Place, Projection } from "./mir.dm";
import { EMPTY } from "./symbols.dm";
import { BOOL, F32, NEVER, STR, TypeKind, U128, VOID } from "./types.dm";
import { Symbol, symbolKey } from "./units.dm";
import { Owned } from "std/box";
import { bitCast, truncate } from "std/core/intrinsics";
import { Processor, System } from "std/os";

// Layouts

// How values of a type are held while an instruction works with them.
export enum Form {
    Empty,
    // In a general register, extended to 64 bits.
    Integer,
    // In a vector register.
    Float,
    // Only in memory.
    Wide,
    Memory,
}

// How C passes values of a type.
export enum Passing { Nothing, General, Floats, Indirect }

export struct Shape {
    form: Form;
    isSigned: bool;
    size: usize;
    align: usize;
    passing: Passing;
    // How many floats it consists of when it is passed as floats, and the
    // size of each.
    floats: u32;
    unit: usize;
    // One bit for each word that belongs in a vector register, when it is
    // passed as words.
    vectors: u32;
}

// The layouts of all types, in a form that threads can read quickly.
export struct Layouts {
    private shapes: Vector<Shape>;
    // Offsets of the parts that `Shapes` lists, and tag sizes.
    private offsets: Vector<u32>;
    private tags: Vector<u8>;

    function of(self: &Layouts, type: u32): Shape { return self.shapes[type]; }

    function size(self: &Layouts, type: u32): usize { return self.shapes[type].size; }

    function tagSize(self: &Layouts, type: u32): usize { return self.tags[type] as usize; }

    // Distance of a part from the start of a value.
    function part(self: &Layouts, compiler: &Compiler, type: u32, variant: u32, index: u32): usize {
        return self.offsets[compiler.shapes.firstPart(type, variant) + index as usize] as usize;
    }
}

extend Compiler {
    // Compute the layout of every type that values can have.
    function layouts(self: &mut Compiler, platform: Platform): Layouts {
        const convention = conventionOf(platform);
        let out = Layouts { shapes: Vector.new(), offsets: Vector.new(), tags: Vector.new() };
        out.offsets.resize(self.shapes.partCount(), 0);
        for (const id of 0..self.types.list.length as u32) {
            const ty = self.types.get(id);
            const empty = Shape { form: Form.Empty, isSigned: false, size: 0, align: 1, passing: Passing.Nothing, floats: 0, unit: 0, vectors: 0 };
            out.tags.push(0);
            if (!self.isComplete(id)) {
                out.shapes.push(empty);
                continue;
            }
            const layout = self.layout(id);
            out.tags[id] = layout.tag as u8;
            if (ty.kind == TypeKind.Tuple || ty.kind == TypeKind.Struct || ty.kind == TypeKind.Enum) {
                for (const variant of 0..(ty.kind == TypeKind.Enum ? self.fieldCount(id) : 1)) {
                    const first = self.shapes.firstPart(id, variant);
                    for (const index of 0..self.shapes.partsOf(id, variant).length) {
                        out.offsets[first + index] = self.partAddress(0, id, variant, index as u32) as u32;
                    }
                }
            }
            const isPointer = ty.kind == TypeKind.Pointer || ty.kind == TypeKind.ForeignFunction || ty.kind == TypeKind.Reference && layout.size == 8;
            const isInteger = self.types.isInteger(id) && layout.size <= 8;
            const form = layout.size == 0 ? Form.Empty
                : isInteger || isPointer || ty.kind == TypeKind.Bool ? Form.Integer
                : self.types.isFloat(id) ? Form.Float
                : self.types.isInteger(id) ? Form.Wide : Form.Memory;
            const (floats, unit) = self.floatsIn(id);
            const size = layout.size;
            const passing = size == 0 ? Passing.Nothing : match (convention) {
                SystemV => floats == 1 ? Passing.Floats : size <= 16 ? Passing.General : Passing.Indirect,
                Windows => form == Form.Float ? Passing.Floats : size <= 8 && size.isPowerOfTwo() ? Passing.General : Passing.Indirect,
                _ => floats > 0 && floats <= 4 ? Passing.Floats : size <= 16 ? Passing.General : Passing.Indirect,
            };
            let vectors: u32 = 0;
            if (convention == Convention.SystemV && passing == Passing.General && form == Form.Memory) {
                let integers: u32 = 0;
                self.findIntegers(id, 0, &mut integers);
                vectors = ~integers & (size > 8 ? 3 : 1);
            }
            out.shapes.push(Shape {
                form: form, isSigned: self.types.isSigned(id), size: layout.size, align: layout.align, passing: passing, floats: floats, unit: unit,
                vectors: vectors,
            });
        }
        return out;
    }

    // How many floats of one size a value consists of. Zero stands for a
    // value with something else in it.
    private function floatsIn(self: &mut Compiler, id: u32): (u32, usize) {
        const ty = self.types.get(id);
        if (self.types.isFloat(id)) { return (1, id == F32 ? 4 : 8); }
        // C passes short vectors in one register.
        if (ty.kind == TypeKind.Simd) {
            const size = self.layout(id).size;
            return size == 8 || size == 16 ? (1, size) : (0, 0);
        }
        if (ty.kind != TypeKind.Array && ty.kind != TypeKind.Struct && ty.kind != TypeKind.Tuple) { return (0, 0); }
        if (ty.kind == TypeKind.Array) {
            const (count, unit) = self.floatsIn(self.types.argument(id, 0));
            return ty.data > 4 ? (0, 0) : (count * ty.data, unit);
        }
        let (total, size) = (0 as u32, 0 as usize);
        const isUnion = self.isUnion(id);
        for (const part of self.partsOf(id, 0).intoIterator()) {
            if (self.layout(part).size == 0) { continue; }
            const (count, unit) = self.floatsIn(part);
            if (count == 0 || size != 0 && size != unit) { return (0, 0); }
            size = unit;
            total = isUnion ? total.max(count) : total + count;
        }
        return (total, size);
    }

    // Mark the words of a value with something else than floats in them.
    private function findIntegers(self: &mut Compiler, id: u32, offset: usize, words: &mut u32): void {
        const layout = self.layout(id);
        if (layout.size == 0 || self.types.isFloat(id)) { return; }
        const ty = self.types.get(id);
        match (ty.kind) {
            Simd if (layout.size == 8 || layout.size == 16) => {},
            Array => {
                const inner = self.types.argument(id, 0);
                const step = self.layout(inner).size;
                for (const n of 0..ty.data as usize) { self.findIntegers(inner, offset + n * step, words); }
            },
            Tuple | Struct | Enum => {
                if (layout.tag > 0) { *words |= 1 << (offset / 8) as u32; }
                for (const variant of 0..(ty.kind == TypeKind.Enum ? self.fieldCount(id) : 1)) {
                    const parts = self.partsOf(id, variant);
                    for (const n of 0..parts.length) { self.findIntegers(parts[n], offset + self.partAddress(0, id, variant, n as u32) as usize, words); }
                }
            },
            _ => { for (const n of offset / 8..(offset + layout.size + 7) / 8) { *words |= 1 << n as u32; } },
        }
    }

    // Whether values of a type can exist.
    private function isComplete(self: &Compiler, id: u32): bool {
        if (self.types.isOpen(id) || self.types.hasError(id)) { return false; }
        const ty = self.types.get(id);
        const isPlain = ty.kind == TypeKind.Array || ty.kind == TypeKind.Tuple || ty.kind == TypeKind.Simd;
        for (const i of 0..ty.count) {
            const inner = self.types.argument(id, i);
            if (inner == TypeKind.Null as u32) { return false; }
            if (isPlain && (inner == VOID || inner == NEVER)) { return false; }
        }
        return true;
    }
}

extend Compiler {
    // Whether a variable belongs to C.
    function isForeignGlobal(self: &Compiler, id: u32): bool {
        const node = self.ast.get(self.instances[id].node);
        return node.kind == Kind.Global && (node.d & EXTERN_C) != 0;
    }

    // Whether a variable got its value at compile time.
    function isComputed(self: &Compiler, id: u32): bool {
        return self.instances[id].kind == InstanceKind.Global && self.machine.computed.has(id) && self.comptimes.contains(&id);
    }
}

// Functions of the runtime that machine code calls. The order matches HELPERS.
export enum Helper {
    Trap, Index, TextEqual, TextCompare, TextRange, DestroyClosure, Wide, WideShift, WideCount, WideToDouble, WideToFloat,
    WideFromDouble, Allocate, Release, Panic, Start, Finish, RunTests, Remainder, RemainderSingle,
}

export const HELPERS: []str = [
    "doom_rtn_trap", "doom_rtn_index", "doom_rtn_text_equal", "doom_rtn_text_compare", "doom_rtn_text_range", "doom_rtn_destroy_closure",
    "doom_rtn_wide", "doom_rtn_wide_shift", "doom_rtn_wide_count", "doom_rtn_wide_to_double", "doom_rtn_wide_to_float",
    "doom_rtn_wide_from_double", "doom_rt_allocate", "doom_rt_release", "doom_rtn_panic", "doom_rt_start", "doom_rt_finish",
    "doom_rt_run_tests", "fmod", "fmodf",
];

// Operations of `doom_rtn_wide`, together with `SIGNED`.
export enum WideOperation { Add, Subtract, Multiply, Divide, Remainder, WrappingAdd, WrappingSubtract, WrappingMultiply }

export const SIGNED: u64 = 256;

// How an instruction refers to something that has no address yet.
export enum LinkKind {
    Call,
    // Two instructions that compute an address.
    Address,
    // The same for functions of other libraries, whose address is loaded.
    Loaded,
}

export struct Link {
    // Distance from the start of the code in bytes.
    at: u32;
    kind: LinkKind;
    key: u64;
}

// A finished function.
export struct Routine {
    key: u64;
    // Distance from the start of the code in bytes.
    start: u32;
}

// Use of a text that is stored behind the code.
struct TextUse {
    at: u32;
    offset: u32;
}

// A failure that ends the program, written after the rest of its function.
struct Failure {
    label: u32;
    message: str;
    node: u32;
    // Registers with an index and a length, when it is about them.
    index: u32;
    length: u32;
    // The instruction that can fail.
    position: usize;
}

// Where a local is.
enum Home {
    Nothing,
    // A general register or a vector register.
    Register,
    Vector,
    // At a distance from the stack pointer.
    Stack,
    // The stack holds its address.
    Far,
    // In the heap block of an async function.
    Frame,
}

struct Slot {
    home: Home;
    at: u32;
}

// A place during one instruction: a register or an address.
struct Spot {
    home: Home;
    register: u32;
    address: Address;
}

function inMemory(address: Address): Spot {
    return Spot { home: Home.Stack, register: 0, address: address };
}

// One argument of a call.
export struct Argument {
    passing: Passing;
    // First register, unless it lies on the stack.
    register: u32;
    // First vector register of a value whose words are in both kinds.
    vector: u32;
    inStack: bool;
    offset: usize;
    // C does not know its type.
    isExtra: bool;
}

// The rules for calls of each system.
export enum Convention {
    // Systems of Apple pack small arguments on the stack, and pass those
    // without a declared type there only.
    Apple,
    Arm,
    // The same, but functions with a variable number of arguments take floats
    // in general registers.
    ArmWindows,
    // Everything except Windows on x86-64.
    SystemV,
    // Each argument has a number, which selects one register of either kind.
    Windows,
}

export function conventionOf(platform: Platform): Convention {
    const isWindows = platform.system == System.Windows;
    if (platform.processor == Processor.X86_64) { return isWindows ? Convention.Windows : Convention.SystemV; }
    return isWindows ? Convention.ArmWindows : platform.system == System.MacOs ? Convention.Apple : Convention.Arm;
}

// Distributes arguments to registers and the stack.
export struct Assignment {
    convention: Convention;
    general: u32;
    floats: u32;
    stack: usize;
    isVariadic: bool;

    function new(convention: Convention, first: u32, isVariadic: bool): Assignment {
        return Assignment { convention: convention, general: first, floats: 0, stack: 0, isVariadic: isVariadic };
    }

    function add(self: &mut Assignment, shape: Shape, isExtra: bool): Argument {
        if (shape.passing == Passing.Nothing) {
            return Argument { passing: Passing.Nothing, register: 0, vector: 0, inStack: false, offset: 0, isExtra: false };
        }
        let argument = match (self.convention) {
            SystemV => self.addSystemV(shape),
            Windows => self.addNumbered(shape),
            _ => self.addArm(shape, isExtra && self.convention == Convention.Apple),
        };
        argument.isExtra = isExtra;
        return argument;
    }

    private function addSystemV(self: &mut Assignment, shape: Shape): Argument {
        const words = (shape.size as u32 + 7) / 8;
        const isFloat = shape.passing == Passing.Floats;
        const vectors = isFloat ? 1 : shape.vectors.countOnes();
        const general = isFloat ? 0 as u32 : words - vectors;
        const argument = Argument {
            passing: shape.passing, register: isFloat ? self.floats : self.general, vector: self.floats, inStack: false, offset: 0, isExtra: false,
        };
        // Large values lie between the arguments on the stack.
        if (shape.passing == Passing.Indirect || self.general + general > 6 || self.floats + vectors > 8) {
            const offset = aligned(self.stack, shape.align.max(8));
            self.stack = offset + aligned(shape.size, 8);
            const passing = isFloat ? Passing.Floats : Passing.General;
            return Argument { passing: passing, register: 0, vector: 0, inStack: true, offset: offset, isExtra: false };
        }
        self.general += general;
        self.floats += vectors;
        return argument;
    }

    private function addNumbered(self: &mut Assignment, shape: Shape): Argument {
        const number = self.general;
        self.general += 1;
        // The first four also have a place on the stack, for the function.
        self.stack = self.general as usize * 8;
        return Argument {
            passing: shape.passing, register: number, vector: number, inStack: number >= 4, offset: number as usize * 8, isExtra: false,
        };
    }

    private function addArm(self: &mut Assignment, shape: Shape, onStack: bool): Argument {
        const isWord = self.isVariadic && self.convention == Convention.ArmWindows;
        if (shape.passing == Passing.Floats && !isWord) {
            if (!onStack && self.floats + shape.floats <= 8) {
                self.floats += shape.floats;
                return Argument { passing: Passing.Floats, register: self.floats - shape.floats, vector: 0, inStack: false, offset: 0, isExtra: false };
            }
            self.floats = 8;
            return self.push(shape, shape.size, shape.align, onStack);
        }
        const size = shape.passing == Passing.Indirect ? 8 as usize : shape.size;
        const align = shape.passing == Passing.Indirect ? 8 as usize : shape.align;
        const count = (size as u32 + 7) / 8;
        if (!onStack) {
            if (align == 16 && self.convention != Convention.Apple) { self.general += self.general % 2; }
            if (self.general + count <= 8) {
                self.general += count;
                const passing = isWord && shape.passing == Passing.Floats ? Passing.General : shape.passing;
                return Argument { passing: passing, register: self.general - count, vector: 0, inStack: false, offset: 0, isExtra: false };
            }
            self.general = 8;
        }
        return self.push(shape, size, align, onStack);
    }

    private function push(self: &mut Assignment, shape: Shape, size: usize, align: usize, isExtra: bool): Argument {
        const isPacked = self.convention == Convention.Apple && !isExtra && (shape.form == Form.Integer || shape.form == Form.Float || shape.passing == Passing.Floats);
        const unit = isPacked ? align : align.max(8);
        const offset = (self.stack + unit - 1) / unit * unit;
        self.stack = offset + (isPacked ? size : (size + 7) / 8 * 8);
        return Argument { passing: shape.passing, register: 0, vector: 0, inStack: true, offset: offset, isExtra: false };
    }
}

// Registers that instructions use while they run. Functions may change them.
const A: u32 = 9;
const B: u32 = 10;
const C: u32 = 11;
// Addresses of destinations.
const D: u32 = 12;
// Addresses of whatever is read.
const S: u32 = 13;
const E: u32 = 8;
// The frame of an async function. The registers up to 28 hold locals.
const ASYNC_FRAME: u32 = 19;
const FIRST_SAVED: u32 = 19;
const FIRST_VECTOR: u32 = 8;
// Vector registers that instructions use.
const V: u32 = 18;
const W: u32 = 19;
const NONE: u32 = 0xFFFFFFFF;

// What `Symbol.Entry` stands for.
export const PROBE: u32 = 0;
export const GLOBALS: u32 = 1;
export const MAIN: u32 = 2;
export const RUN: u32 = 3;

export const POINTER = Shape {
    form: Form.Integer, isSigned: false, size: 8, align: 8, passing: Passing.General, floats: 0, unit: 0, vectors: 0,
};
// Uses inside a loop count this many times.
const LOOP_WEIGHT: u32 = 8;

// What a function looks like to its callers.
export struct Signature {
    // An environment comes first.
    isClosure: bool;
    // The location of the call comes last.
    isTracked: bool;
}

// The heap block of a closure that owns its captures. It starts with the
// function that destroys it.
export struct BlockLayout {
    size: usize;
    align: usize;
    captures: Vector<usize>;
    frame: usize;
}

// The second word is the address of the frame of an async function.
export const SLOTS: usize = 16;

// A closure whose block needs a function that destroys it. Offsets that are
// zero stand for parts that it does not have.
struct Block {
    instance: u32;
    size: usize;
    align: usize;
    // Captures that need to be destroyed, with their types.
    drops: Vector<(usize, u32)>;
    frame: usize;
    state: usize;
    taken: usize;
}

export struct FrameLayout {
    size: usize;
    align: usize;
    locals: Vector<usize>;
    flags: usize;
    moved: usize;
    state: usize;
}

// Where everything is in the block of a closure, which a function creates with
// an instruction. `target` is the code of the closure.
export function blockLayout(layouts: &Layouts, body: &Body, i: Instruction, target: &Body): BlockLayout {
    const count = body.count(i.c) as usize;
    let end = SLOTS + (count.max(1) + (target.taken > 0 ? 1 : 0)) * 8;
    let align: usize = 16;
    let captures = Vector<usize>.new();
    for (const n of 0..count) {
        const shape = layouts.of(body.operand(body.item(i.c, n as u32)).type);
        end = aligned(end, shape.align);
        captures.push(end);
        end += shape.size;
        align = align.max(shape.align);
    }
    let frame: usize = 0;
    if (target.resumable) {
        const inner = frameLayout(layouts, target);
        frame = aligned(end, inner.align);
        end = frame + inner.size;
        align = align.max(inner.align);
    }
    return BlockLayout { size: aligned(end, align), align: align, captures: captures, frame: frame };
}

// Everything that an async function keeps between two calls.
export function frameLayout(layouts: &Layouts, body: &Body): FrameLayout {
    let end: usize = 0;
    let align: usize = 8;
    let locals = Vector<usize>.new();
    for (const local of &body.locals) {
        const shape = layouts.of(local.type);
        end = aligned(end, shape.align);
        locals.push(end);
        end += shape.size;
        align = align.max(shape.align);
    }
    const state = aligned(end, 4);
    const flags = state + 4;
    const moved = flags + body.locals.length;
    // Every operand that moves could need a flag.
    const moves = body.operands.iterate().filter((operand) => operand.kind == OperandKind.Move).count();
    return FrameLayout { size: aligned(moved + moves, align), align: align, locals: locals, flags: flags, moved: moved, state: state };
}

export function aligned(value: usize, align: usize): usize { return (value + align - 1) / align * align; }

// Writes functions one after another.
export struct Writer {
    private compiler: &Compiler;
    private layouts: &Layouts;
    private convention: Convention;
    // Whether the system loads libraries at addresses that only it knows.
    // Linkers for Windows put a function of the program in front of theirs.
    private hasLibraries: bool;
    asm: Owned<dyn Machine>;
    private roles: Roles;
    links: Vector<Link>;
    routines: Vector<Routine>;
    // Texts that the code points to. They end with a zero.
    texts: Vector<u8>;
    private textUses: Vector<TextUse>;
    private textOffsets: Map<u32, u32>;
    private messageOffsets: Map<str, u32>;
    private placeOffsets: Map<u32, u32>;
    // Destructors and wrappers that the code needs.
    wanted: Vector<u64>;
    private isWanted: Map<u64, bool>;
    // What only the C compiler can translate so far.
    problem: String;

    // The current function.
    private slots: Vector<Slot>;
    private signature: Signature;
    private failures: Vector<Failure>;
    private moved: Vector<u32>;
    private flags: usize;
    private movedFlags: usize;
    private isAsync: bool;
    private state: usize;
    private resumes: Vector<u32>;
    private resumed: u32;
    // Distances from the stack pointer of the environment, the location of the
    // caller, and the address for the result.
    private environment: usize;
    private callerPlace: usize;
    private resultPlace: usize;
    private frameSize: usize;
    // The start of temporary places, which end with each instruction.
    private temporaries: usize;
    private nextTemporary: usize;
    // Locals whose address something knows, and how often each one is used.
    private borrowed: Vector<bool>;
    private uses: Vector<u32>;
    private labels: Vector<u32>;
    private leave: u32;
    private out: u32;
    private position: usize;
    // The next instruction is already part of the current one.
    private isFused: bool;
    private blocks: Vector<Block>;

    // Whether debuggers should understand the program, and what they need.
    private isDescribed: bool;
    notes: Notes;
    private begun: u32;
    private steps: Vector<Step>;
    // Where the code of each instruction starts.
    private starts: Vector<u32>;
    // The instruction that each failure belongs to, and where its code starts.
    private failureStarts: Vector<(u32, u32)>;

    function new(compiler: &Compiler, layouts: &Layouts, platform: Platform, isDescribed: bool): Writer {
        const convention = conventionOf(platform);
        const asm = platform.processor != Processor.X86_64 ? Owned<dyn Machine>.from(Arm64.new())
            : Owned<dyn Machine>.from(X64.new(convention == Convention.Windows ? Abi.Windows : Abi.SystemV));
        const roles = asm.get().roles();
        return Writer {
            compiler: compiler, layouts: layouts, convention: convention,
            hasLibraries: platform.system == System.MacOs || platform.system == System.Linux, asm: asm, roles: roles, links: Vector.new(), routines: Vector.new(),
            texts: Vector.new(), textUses: Vector.new(), textOffsets: Map.new(), messageOffsets: Map.new(), placeOffsets: Map.new(),
            wanted: Vector.new(), isWanted: Map.new(), problem: String.new(), slots: Vector.new(),
            signature: Signature { isClosure: false, isTracked: false }, failures: Vector.new(), moved: Vector.new(), flags: 0, movedFlags: 0,
            isAsync: false, state: 0, resumes: Vector.new(), resumed: 0, environment: 0, callerPlace: 0, resultPlace: 0, frameSize: 0,
            temporaries: 0, nextTemporary: 0, borrowed: Vector.new(), uses: Vector.new(), labels: Vector.new(), leave: 0, out: 0,
            position: 0, isFused: false, blocks: Vector.new(), isDescribed: isDescribed,
            notes: Notes.new(compiler, layouts, platform.processor == Processor.X86_64), begun: 0, steps: Vector.new(), starts: Vector.new(), failureStarts: Vector.new(),
        };
    }

    function refuse(self: &mut Writer, what: str): void {
        if (self.problem.isEmpty()) { self.problem = what.toString(); }
    }

    private function shape(self: &Writer, type: u32): Shape { return self.layouts.of(type); }

    function want(self: &mut Writer, kind: u32, id: u32): u64 {
        const key = kind as u64 << 32 | id as u64;
        if (self.isWanted.set(key, true) == null) { self.wanted.push(key); }
        return key;
    }

    // References to other parts of the program

    function callKey(self: &mut Writer, key: u64): void {
        const at = self.asm.callLater();
        self.links.push(Link { at: at as u32, kind: LinkKind.Call, key: key });
    }

    private function callHelper(self: &mut Writer, helper: Helper): void {
        self.callKey(symbolKey(Symbol.Helper, helper as u32));
    }

    function addressOfKey(self: &mut Writer, to: u32, key: u64, isForeign: bool): void {
        const isLoaded = isForeign && self.hasLibraries;
        const at = self.asm.addressLater(to, isLoaded);
        self.links.push(Link { at: at as u32, kind: isLoaded ? LinkKind.Loaded : LinkKind.Address, key: key });
    }

    private function functionAddress(self: &mut Writer, to: u32, instance: u32): void {
        self.addressOfKey(to, symbolKey(Symbol.Function, instance), self.compiler.instances[instance].body == null);
    }

    private function addText(self: &mut Writer, text: str): u32 {
        const offset = self.texts.length as u32;
        self.texts.append(text.bytes());
        self.texts.push(0);
        return offset;
    }

    private function textAddress(self: &mut Writer, to: u32, offset: u32): void {
        const at = self.asm.textLater(to);
        self.textUses.push(TextUse { at: at as u32, offset: offset });
    }

    function symbolText(self: &mut Writer, to: u32, symbol: u32): void {
        const known = self.textOffsets.get(symbol);
        if (known != null) { self.textAddress(to, *known!); return; }
        const text = self.compiler.text(symbol);
        const offset = self.addText(text);
        self.textOffsets.set(symbol, offset);
        self.textAddress(to, offset);
    }

    function messageText(self: &mut Writer, to: u32, message: str): void {
        const known = self.messageOffsets.get(message);
        if (known != null) { self.textAddress(to, *known!); return; }
        const offset = self.addText(message);
        self.messageOffsets.set(message, offset);
        self.textAddress(to, offset);
    }

    // "file:line:column" of a syntax node.
    function written(self: &mut Writer, to: u32, node: u32): void {
        const start = self.compiler.ast.get(node).start;
        const known = self.placeOffsets.get(start);
        if (known != null) { self.textAddress(to, *known!); return; }
        const offset = self.addText(&self.compiler.sources.place(start));
        self.placeOffsets.set(start, offset);
        self.textAddress(to, offset);
    }

    private function location(self: &mut Writer, to: u32, node: u32): void {
        if (self.signature.isTracked) {
            self.asm.load(to, inStack(self.callerPlace), 8, false);
        } else {
            self.written(to, node);
        }
    }

    // Resolve the texts after the last function.
    function finish(self: &mut Writer): void {
        const end = self.asm.position();
        for (const use of &self.textUses) { self.asm.fillText(use.at as usize, end + use.offset as usize); }
        if (self.asm.isTooFar()) { self.refuse("a function with more than a megabyte of code"); }
    }

    // Failures

    private function failure(self: &mut Writer, message: str, node: u32): u32 {
        if (self.failures.length > 0) {
            const last = &self.failures[self.failures.length - 1];
            if (last.node == node && last.index == NONE && last.message == message) { return last.label; }
        }
        const label = self.asm.label();
        self.failures.push(Failure { label: label, message: message, node: node, index: NONE, length: 0, position: self.position });
        return label;
    }

    private function failIf(self: &mut Writer, condition: Condition, message: str, node: u32): void {
        const label = self.failure(message, node);
        self.asm.jumpIf(condition, label);
    }

    private function writeFailures(self: &mut Writer, first: u32): void {
        self.failureStarts.clear();
        for (const i of 0..self.failures.length) {
            const item = &self.failures[i];
            const (label, message, node, index, length) = (item.label, item.message, item.node, item.index, item.length);
            const at = self.asm.position() as u32 - first;
            self.failureStarts.push((item.position as u32, at));
            self.steps.push(Step { at: at, source: self.compiler.ast.get(node).start });
            self.asm.place(label);
            if (index == NONE) {
                self.messageText(0, message);
                self.location(1, node);
                self.callHelper(Helper.Trap);
            } else {
                self.asm.move(1, length);
                self.asm.move(0, index);
                self.location(2, node);
                self.callHelper(Helper.Index);
            }
        }
        self.failures.clear();
    }

    // Debuggers

    private function returnSize(self: &Writer): u32 { return self.roles.isX64 ? 1 : 4; }

    // The position in the source that stands for an instruction. Values that
    // are destroyed at the end of a block belong to its last line.
    private function sourceOf(self: &Writer, i: Instruction): u32 {
        const node = self.compiler.ast.get(i.node);
        return i.op == Op.Drop && node.kind == Kind.Block ? node.end - 1 : node.start;
    }

    // Describe the function that was just written. Its instructions stop at
    // `end`, where the code that returns starts.
    private function describe(self: &mut Writer, body: &Body, id: u32, first: u32, end: u32): void {
        const instance = &self.compiler.instances[id];
        const node = self.compiler.ast.get(instance.node);
        const content = match (node.kind) {
            Function => self.compiler.ast.functionInfo(node).body,
            Closure => node.c,
            Test => node.b,
            _ => 0,
        };
        const last = (content == 0 ? node : self.compiler.ast.get(content)).end.max(1) - 1;
        let steps = Vector<Step>.from([Step { at: 0, source: node.start }]);
        let isEnd = false;
        for (const step of &self.steps) {
            if (!isEnd && step.at >= end - first) {
                steps.push(Step { at: end - first, source: last });
                isEnd = true;
            }
            steps.push(*step);
        }
        if (!isEnd) { steps.push(Step { at: end - first, source: last }); }
        const stop = self.asm.position() as u32;
        const variables = self.variables(body, stop - first);
        self.notes.describe(&Described {
            name: &instance.name, source: node.start, result: self.layouts.size(body.result) == 0 ? 0 : body.result, start: first, end: stop,
            steps: steps, variables: variables,
        });
    }

    private function variables(self: &Writer, body: &Body, size: u32): Vector<Variable> {
        let out = Vector<Variable>.new();
        const stack = self.asm.debugNumber(STACK);
        const environment = Distance { register: stack, offset: self.environment };
        for (const n of 0..body.captures.length) {
            const (name, type) = body.captures[n];
            if (name == EMPTY || self.layouts.size(type) == 0) { continue; }
            out.push(Variable {
                name: name, type: type, source: 0, isParameter: false, location: Location.Captured(environment, n), ranges: Vector.new(),
            });
        }
        // Names that several variables share, and the instructions between the
        // first use of each variable and the end of its scope.
        let counts = Map<u32, u32>.new();
        for (const local of &body.locals) { if (local.name != EMPTY) { *counts.getOrSet(local.name, 0) += 1; } }
        let scopes = Vector<(u32, u32)>.new();
        if (counts.values().some((count) => *count > 1)) {
            scopes.resize(body.locals.length, (NONE, 0));
            for (const n of 0..body.code.length as u32) {
                const i = body.code[n];
                const place = body.place(i.dest);
                if (i.op == Op.End) {
                    scopes[i.a].1 = n;
                } else if (i.dest != 0 && !place.isGlobal && scopes[place.local].0 == NONE) {
                    scopes[place.local] = (n, n);
                }
            }
        }
        for (const n of 1..body.locals.length) {
            const local = body.locals[n];
            const slot = self.slots[n];
            const isParameter = n <= body.parameters as usize;
            const place = Distance { register: slot.home == Home.Frame ? self.asm.debugNumber(ASYNC_FRAME) : stack, offset: slot.at as usize };
            if (local.name == EMPTY || slot.home == Home.Nothing) { continue; }
            const location = match (slot.home) {
                Register => Location.Register(self.asm.debugNumber(slot.at)),
                Vector => Location.Register(self.asm.debugNumber(slot.at + 32)),
                Far => Location.Behind(place),
                _ => Location.Memory(place),
            };
            let ranges = Vector<(u32, u32)>.new();
            if (!isParameter && *counts.get(local.name)! > 1) {
                const (from, to) = scopes[n];
                if (from == NONE) { continue; }
                ranges.push((self.starts[from], self.starts[to + 1]));
                for (const k of 0..self.failureStarts.length) {
                    const (position, at) = self.failureStarts[k];
                    if (position < from || position > to) { continue; }
                    const next = k + 1 < self.failureStarts.length ? self.failureStarts[k + 1].1 : size;
                    const last = ranges.length - 1;
                    if (ranges[last].1 == at) { ranges[last].1 = next; } else { ranges.push((at, next)); }
                }
            }
            out.push(Variable {
                name: local.name, type: local.type, source: self.compiler.ast.get(local.node).start, isParameter: isParameter, location: location,
                ranges: ranges,
            });
        }
        return out;
    }

    // Places

    private function temporary(self: &mut Writer, size: usize): Address {
        const start = aligned(self.nextTemporary, 16);
        self.nextTemporary = start + size;
        self.frameSize = self.frameSize.max(self.nextTemporary);
        return inStack(start);
    }

    private function inFrame(self: &Writer, offset: usize): Address {
        return self.isAsync ? at(ASYNC_FRAME).plus(offset) : inStack(offset);
    }

    private function local(self: &mut Writer, local: u32, scratch: u32): Spot {
        const slot = self.slots[local];
        match (slot.home) {
            Nothing => { return Spot { home: Home.Nothing, register: 0, address: inStack(0) }; },
            Register | Vector => { return Spot { home: slot.home, register: slot.at, address: inStack(0) }; },
            Stack => { return inMemory(inStack(slot.at as usize)); },
            Frame => { return inMemory(at(ASYNC_FRAME).plus(slot.at as usize)); },
            Far => {
                self.asm.load(scratch, inStack(slot.at as usize), 8, false);
                return inMemory(at(scratch));
            },
        }
    }

    // Find a place. Its address can use the scratch register as a base.
    private function spot(self: &mut Writer, body: &Body, id: u32, scratch: u32): Spot {
        return self.spotAt(body, id, scratch, 16);
    }

    private function spotAt(self: &mut Writer, body: &Body, id: u32, scratch: u32, spare: u32): Spot {
        const place = body.place(id);
        let spot = inMemory(at(scratch));
        let type = place.type;
        if (place.isGlobal) {
            type = self.compiler.instances[place.local].result;
            const isForeign = self.compiler.isForeignGlobal(place.local);
            self.addressOfKey(scratch, symbolKey(Symbol.Global, place.local), isForeign);
        } else {
            type = body.locals[place.local].type;
            const isCapture = place.count > 0 && body.step(place, 0).kind == Projection.Capture;
            if (!isCapture) { spot = self.local(place.local, scratch); }
        }
        for (const i of 0..place.count) {
            const step = body.step(place, i);
            const kind = self.compiler.types.kind(type);
            match (step.kind) {
                Capture => {
                    self.asm.load(scratch, inStack(self.environment), 8, false);
                    self.asm.load(scratch, at(scratch).plus(step.index as usize * 8), 8, false);
                    spot = inMemory(at(scratch));
                },
                Dereference => {
                    if (self.compiler.types.kind(step.type) != TypeKind.Dyn) { spot = self.follow(spot, scratch); }
                },
                Field => {
                    const isPair = kind == TypeKind.Slice || kind == TypeKind.Str;
                    const offset = isPair ? step.index as usize * 8 : self.layouts.part(self.compiler, type, 0, step.index);
                    spot.address = spot.address.plus(offset);
                },
                Payload => { spot.address = spot.address.plus(self.layouts.part(self.compiler, type, step.variant, step.index)); },
                Index => {
                    if (kind != TypeKind.Array) { spot = self.follow(spot, scratch); }
                    const operand = body.operand(step.index);
                    const size = self.layouts.size(step.type);
                    if (operand.kind == OperandKind.Integer && operand.value < 65536) {
                        spot.address = spot.address.plus(operand.value as usize * size);
                    } else {
                        if (spare < self.roles.lastSpare) { self.refuse("an index that depends on many others"); return spot; }
                        const index = self.integerAt(body, step.index, spare, spare - 1);
                        self.asm.addressOf(scratch, spot.address);
                        self.asm.addScaled(scratch, scratch, index, size);
                        spot = inMemory(at(scratch));
                    }
                },
            }
            type = step.type;
        }
        return spot;
    }

    // Go to what a pointer points to.
    private function follow(self: &mut Writer, spot: Spot, scratch: u32): Spot {
        if (spot.home == Home.Register) { return inMemory(at(spot.register)); }
        self.asm.load(scratch, spot.address, 8, false);
        return inMemory(at(scratch));
    }

    // Operands

    private function constantBits(self: &Writer, body: &Body, id: u32): u64 {
        const operand = body.operand(id);
        if (operand.kind != OperandKind.Integer) { return 0; }
        const shape = self.shape(operand.type);
        if (shape.size >= 8 || shape.size == 0) { return operand.value; }
        const shift = 64 - shape.size as u64 * 8;
        const high = operand.value << shift;
        return shape.isSigned ? truncate<u64, i64>(truncate<i64, u64>(high) >> shift as i64) : high >> shift;
    }

    // Put an integer into a register and return it, or return the one that
    // holds it anyway.
    private function integer(self: &mut Writer, body: &Body, id: u32, spare: u32): u32 {
        return self.integerAt(body, id, spare, 16);
    }

    private function integerAt(self: &mut Writer, body: &Body, id: u32, to: u32, spare: u32): u32 {
        const operand = body.operand(id);
        match (operand.kind) {
            Copy | Move => {
                const spot = self.spotAt(body, operand.value as u32, to, spare);
                if (spot.home == Home.Register) { return spot.register; }
                const shape = self.shape(operand.type);
                if (spot.home == Home.Nothing || shape.size == 0) { self.asm.constant(to, 0); return to; }
                self.asm.load(to, spot.address, shape.size, shape.isSigned);
                return to;
            },
            CText => { self.symbolText(to, operand.value as u32); },
            Integer => {
                const bits = self.constantBits(body, id);
                if (bits == 0) { return ZERO; }
                self.asm.constant(to, bits);
            },
            _ => { return ZERO; },
        }
        return to;
    }

    // The same with a register of its own, for instructions that change it or
    // cannot use the zero register.
    private function ownInteger(self: &mut Writer, body: &Body, id: u32, to: u32): void {
        const register = self.integer(body, id, to);
        self.asm.move(to, register);
    }

    private function float(self: &mut Writer, body: &Body, id: u32, spare: u32): u32 {
        const operand = body.operand(id);
        const isSingle = operand.type == F32;
        match (operand.kind) {
            Copy | Move => {
                const spot = self.spot(body, operand.value as u32, S);
                if (spot.home == Home.Vector) { return spot.register; }
                self.asm.loadFloat(spare, spot.address, isSingle ? 4 : 8);
            },
            Float => {
                const value = self.compiler.text(operand.value as u32).parseF64() ?? 0.0;
                self.floatConstant(spare, value, isSingle);
            },
            _ => { self.floatConstant(spare, 0.0, isSingle); },
        }
        return spare;
    }

    private function floatConstant(self: &mut Writer, to: u32, value: f64, isSingle: bool): void {
        const bits = isSingle ? unsafe { bitCast<f32, u32>(value as f32) } as u64 : unsafe { bitCast<f64, u64>(value) };
        const register = bits == 0 ? ZERO : S;
        if (bits != 0) { self.asm.constant(S, bits); }
        self.asm.floatFromBits(to, register, isSingle);
    }

    // Write an operand to memory.
    private function storeOperand(self: &mut Writer, body: &Body, id: u32, to: Address): void {
        const operand = body.operand(id);
        const shape = self.shape(operand.type);
        if (shape.size == 0) { return; }
        match (operand.kind) {
            Copy | Move => {
                const spot = self.spot(body, operand.value as u32, S);
                match (spot.home) {
                    Nothing => {},
                    Register => { self.asm.store(spot.register, to, shape.size); },
                    Vector => { self.asm.storeFloat(spot.register, to, shape.size); },
                    _ => { self.asm.copy(to, spot.address, shape.size); },
                }
            },
            Text => {
                const text = self.compiler.text(operand.value as u32);
                self.symbolText(S, operand.value as u32);
                self.asm.store(S, to, 8);
                self.asm.constant(S, text.length as u64);
                self.asm.store(S, to.plus(8), 8);
            },
            Zero => { self.asm.clear(to, shape.size); },
            Integer if (shape.form == Form.Wide) => {
                self.storeConstant(operand.value, to);
                const isNegative = operand.type != U128 && operand.value >> 63 == 1;
                self.storeConstant(isNegative ? 0xFFFFFFFFFFFFFFFF : 0, to.plus(8));
            },
            Float => {
                const register = self.float(body, id, V);
                self.asm.storeFloat(register, to, shape.size);
            },
            _ => {
                const register = self.integer(body, id, S);
                self.asm.store(register, to, shape.size);
            },
        }
    }

    private function storeConstant(self: &mut Writer, value: u64, to: Address): void {
        if (value != 0) { self.asm.constant(S, value); }
        self.asm.store(value == 0 ? ZERO : S, to, 8);
    }

    // The address of a value in memory, which is stored there first if it is
    // not in memory yet.
    private function operandAddress(self: &mut Writer, body: &Body, id: u32, scratch: u32): Address {
        const operand = body.operand(id);
        if (operand.kind == OperandKind.Copy || operand.kind == OperandKind.Move) {
            const spot = self.spot(body, operand.value as u32, scratch);
            if (spot.home == Home.Stack) { return spot.address; }
        }
        const holder = self.temporary(self.shape(operand.type).size);
        self.storeOperand(body, id, holder);
        return holder;
    }

    // Register for the result of an instruction.
    private function target(self: &Writer, body: &Body, dest: u32, spare: u32): u32 {
        const place = body.place(dest);
        if (place.isGlobal || place.count > 0) { return spare; }
        const slot = self.slots[place.local];
        return slot.home == Home.Register || slot.home == Home.Vector ? slot.at : spare;
    }

    // Store a result that an instruction left in a register.
    private function keep(self: &mut Writer, body: &Body, dest: u32, register: u32): void {
        if (dest == 0) { return; }
        const spot = self.spot(body, dest, D);
        match (spot.home) {
            Nothing => {},
            Register => { self.asm.move(spot.register, register); },
            _ => { self.asm.store(register, spot.address, self.layouts.size(body.place(dest).type)); },
        }
    }

    private function keepFloat(self: &mut Writer, body: &Body, dest: u32, register: u32): void {
        if (dest == 0) { return; }
        const spot = self.spot(body, dest, D);
        match (spot.home) {
            Nothing => {},
            Vector => { self.asm.moveFloat(spot.register, register); },
            _ => { self.asm.storeFloat(register, spot.address, self.layouts.size(body.place(dest).type)); },
        }
    }

    // Put a value from memory into a place.
    private function keepFrom(self: &mut Writer, body: &Body, dest: u32, from: Address): void {
        if (dest == 0) { return; }
        const shape = self.shape(body.place(dest).type);
        const spot = self.spot(body, dest, D);
        match (spot.home) {
            Nothing => {},
            Register => { self.asm.load(spot.register, from, shape.size, shape.isSigned); },
            Vector => { self.asm.loadFloat(spot.register, from, shape.size); },
            _ => { self.asm.copy(spot.address, from, shape.size); },
        }
    }

    // Whether an instruction can write to a place while it still reads its
    // operands or runs a function.
    private function isSeparate(self: &Writer, body: &Body, dest: u32, list: u32): bool {
        const place = body.place(dest);
        if (place.isGlobal || !body.isOwned(place) || self.borrowed[place.local]) { return false; }
        for (const i of 0..body.count(list)) {
            const operand = body.operand(body.item(list, i));
            if (operand.kind != OperandKind.Copy && operand.kind != OperandKind.Move) { continue; }
            const other = body.place(operand.value as u32);
            if (!other.isGlobal && other.local == place.local) { return false; }
            for (const n of 0..other.count) {
                const step = body.step(other, n);
                if (step.kind != Projection.Index) { continue; }
                const index = body.operand(step.index);
                if (index.kind != OperandKind.Copy && index.kind != OperandKind.Move) { continue; }
                if (body.place(index.value as u32).local == place.local) { return false; }
            }
        }
        return true;
    }

    // Functions

    // Write a function of the program, or what the compiler adds to it.
    function compile(self: &mut Writer, key: u64, body: &Body, signature: Signature): void {
        self.signature = signature;
        self.isAsync = body.resumable;
        self.findMoves(body);
        const outgoing = self.survey(body);
        self.labels.clear();
        for (const _ of 0..body.labels.length) { self.labels.push(self.asm.label()); }
        self.leave = self.asm.label();
        self.out = self.asm.label();
        const saved = self.arrange(body, outgoing);

        const first = self.asm.position() as u32;
        self.routines.push(Routine { key: key, start: first });
        const start = self.asm.enter();
        self.saveRegisters(&saved, false);
        const ready = self.asm.position() as u32;
        self.receive(body);
        if (body.taken > 0) {
            self.asm.load(A, inStack(self.environment), 8, false);
            self.asm.store(ZERO, at(A).plus(body.taken as usize * 8), 8);
        }
        if (self.isAsync) { self.resume(body); }
        const isDescribed = self.isDescribed && key >> 32 == Symbol.Function as u64;
        self.position = 0;
        self.steps.clear();
        self.starts.clear();
        while (self.position < body.code.length) {
            self.nextTemporary = self.temporaries;
            self.isFused = false;
            const before = self.asm.position();
            const i = body.code[self.position];
            self.instruction(body, i);
            if (isDescribed) {
                self.starts.push(before as u32 - first);
                if (self.isFused) { self.starts.push(before as u32 - first); }
                // A jump still belongs to the line before it.
                if (i.node != 0 && i.op != Op.Jump && self.asm.position() != before) { self.steps.push(Step { at: before as u32 - first, source: self.sourceOf(i) }); }
            }
            self.position += self.isFused ? 2 : 1;
        }
        const end = self.asm.position() as u32;
        self.asm.place(self.leave);
        self.giveBack(body);
        self.asm.place(self.out);
        self.saveRegisters(&saved, true);
        self.asm.leave();
        const left = self.asm.position() as u32 - self.returnSize();
        self.starts.push(end - first);
        self.writeFailures(first);
        self.asm.finish();
        if (self.isDescribed) {
            let registers = Vector<(u32, u32)>.new();
            for (const n of 0..saved.length) { registers.push((self.asm.debugNumber(saved[n]), n as u32 + 3)); }
            self.notes.unwinding(&Unwinding { start: first, end: self.asm.position() as u32, ready: ready, left: left, saved: registers, size: 16 });
        }
        if (isDescribed) { self.describe(body, (key & 0xFFFFFFFF) as u32, first, end); }
        // Large frames touch every page, so an overflow always meets the page
        // that guards the stack.
        const size = aligned(self.frameSize, 16) + aligned(saved.length * 8, 16);
        const probed = self.asm.reserve(start, size);
        if (probed != null) { self.links.push(Link { at: probed! as u32, kind: LinkKind.Call, key: self.want(Symbol.Entry as u32, PROBE) }); }
    }

    // Registers below 32 are general, and the others hold floats.
    private function saveRegisters(self: &mut Writer, saved: &Vector<u32>, isLoad: bool): void {
        for (const i of 0..saved.length) {
            const place = Address { base: FRAME, offset: 0 - (i as i64 + 1) * 8 };
            const register = saved[i];
            if (register >= 32) {
                if (isLoad) { self.asm.loadFloat(register - 32, place, 8); } else { self.asm.storeFloat(register - 32, place, 8); }
            } else if (isLoad) {
                self.asm.load(register, place, 8, false);
            } else {
                self.asm.store(register, place, 8);
            }
        }
    }

    // Count how often locals are used, and find those with an address. The
    // result is the space for arguments on the stack.
    private function survey(self: &mut Writer, body: &Body): usize {
        self.borrowed.clear();
        self.borrowed.resize(body.locals.length, false);
        self.uses.clear();
        self.uses.resize(body.locals.length, 0);
        let outgoing: usize = 0;
        for (const i of &body.code) {
            if (i.dest != 0) { self.usePlace(body, i.dest); }
            match (i.op) {
                Borrow => {
                    self.usePlace(body, i.a);
                    const place = body.place(i.a);
                    const isInside = (0..place.count).every((n) => {
                        const kind = body.step(place, n).kind;
                        return kind != Projection.Dereference && kind != Projection.Capture;
                    });
                    if (!place.isGlobal && isInside) { self.borrowed[place.local] = true; }
                },
                Tag => { self.usePlace(body, i.a); },
                Assign | Unary | Cast | MakeDyn | TrapUnless | Branch => { self.useOperand(body, i.a); },
                Binary | CheckIndex => {
                    self.useOperand(body, i.a);
                    self.useOperand(body, i.b);
                },
                Slice => { for (const id of [i.a, i.b, i.c]) { self.useOperand(body, *id); } },
                Aggregate => { self.useList(body, i.a); },
                Call | Intrinsic => { self.useList(body, i.b); },
                CallValue | CallMethod => {
                    self.useOperand(body, i.a);
                    self.useList(body, i.b);
                },
                MakeClosure => {
                    self.useOperand(body, i.b);
                    self.useList(body, i.c);
                },
                _ => {},
            }
            if ((i.op == Op.Call || i.op == Op.CallValue || i.op == Op.CallMethod) && (body.count(i.b) > 2 || self.roles.isX64)) {
                outgoing = outgoing.max(self.assign(body, *i).0.stack);
            }
        }
        // Functions of Windows can always use four words of their caller.
        return aligned(self.convention == Convention.Windows ? outgoing.max(32) : outgoing, 16);
    }

    // Whether a function gets the address of a large argument.
    private function isLent(self: &Writer, shape: Shape): bool {
        return shape.passing == Passing.Indirect && self.convention != Convention.SystemV;
    }

    // Processors without a register for the address of the result take it as
    // the first argument.
    private function hiddenArguments(self: &Writer, result: Shape): u32 { return self.roles.isX64 && result.passing == Passing.Indirect ? 1 : 0; }

    private function usePlace(self: &mut Writer, body: &Body, id: u32): void {
        const place = body.place(id);
        if (!place.isGlobal) { self.uses[place.local] += 1; }
        for (const n of 0..place.count) {
            const step = body.step(place, n);
            if (step.kind == Projection.Index) { self.useOperand(body, step.index); }
        }
    }

    private function useOperand(self: &mut Writer, body: &Body, id: u32): void {
        const operand = body.operand(id);
        if (operand.kind == OperandKind.Copy || operand.kind == OperandKind.Move) { self.usePlace(body, operand.value as u32); }
    }

    private function useList(self: &mut Writer, body: &Body, list: u32): void {
        for (const n of 0..body.count(list)) { self.useOperand(body, body.item(list, n)); }
    }

    // How often each instruction runs, as a guess from the loops around it.
    private function weights(self: &Writer, body: &Body): Vector<u32> {
        let starts = Vector<usize>.new();
        starts.resize(body.labels.length, 0);
        let changes = Vector<i32>.new();
        changes.resize(body.code.length + 1, 0);
        for (const n of 0..body.code.length) {
            const i = body.code[n];
            if (i.op == Op.Label) { starts[i.a] = n + 1; }
            if (i.op != Op.Jump && i.op != Op.Branch) { continue; }
            const target = i.op == Op.Jump ? i.a : i.b;
            if (starts[target] == 0) { continue; }
            changes[starts[target] - 1] += 1;
            changes[n + 1] -= 1;
        }
        let out = Vector<u32>.withCapacity(body.code.length);
        let depth: i32 = 0;
        for (const n of 0..body.code.length) {
            depth += changes[n];
            out.push(match (depth) { 0 => 1, 1 => LOOP_WEIGHT, 2 => LOOP_WEIGHT * LOOP_WEIGHT, _ => LOOP_WEIGHT * LOOP_WEIGHT * LOOP_WEIGHT });
        }
        return out;
    }

    // Give every local a place. The result lists the registers that this
    // function has to preserve.
    private function arrange(self: &mut Writer, body: &Body, outgoing: usize): Vector<u32> {
        let saved = Vector<u32>.new();
        self.slots.clear();
        self.slots.resize(body.locals.length, Slot { home: Home.Nothing, at: 0 });
        self.environment = outgoing;
        self.callerPlace = outgoing + 8;
        self.resultPlace = outgoing + 16;
        let end = outgoing + 24;
        if (self.isAsync) { saved.push(ASYNC_FRAME); } else { self.chooseRegisters(body, &mut saved); }
        const frame = self.isAsync ? Some(frameLayout(self.layouts, body)) : null;
        for (const n of 0..body.locals.length) {
            const local = body.locals[n];
            const shape = self.shape(local.type);
            if (shape.size == 0 || self.slots[n].home != Home.Nothing) { continue; }
            const isParameter = n > 0 && n <= body.parameters as usize;
            if (frame != null && !isParameter) {
                self.slots[n] = Slot { home: Home.Frame, at: frame!.locals[n] as u32 };
                continue;
            }
            if (n == 0 && shape.passing == Passing.Indirect || isParameter && self.isLent(shape)) {
                const place = n == 0 ? self.resultPlace : aligned(end, 8);
                if (n != 0) { end = place + 8; }
                self.slots[n] = Slot { home: Home.Far, at: place as u32 };
                continue;
            }
            end = aligned(end, shape.align.max(isParameter ? 8 : 1));
            self.slots[n] = Slot { home: Home.Stack, at: end as u32 };
            // Registers store whole words.
            end += isParameter ? aligned(shape.size, 8) : shape.size;
        }
        if (frame == null) {
            self.flags = end;
            self.movedFlags = end + body.locals.length;
            end = self.movedFlags + self.moved.length;
        } else {
            self.flags = frame!.flags;
            self.movedFlags = frame!.moved;
            self.state = frame!.state;
        }
        self.temporaries = aligned(end, 16);
        self.frameSize = self.temporaries;
        return saved;
    }

    // Keep the busiest numbers and pointers in registers.
    private function chooseRegisters(self: &mut Writer, body: &Body, saved: &mut Vector<u32>): void {
        const weights = self.weights(body);
        let scores = Vector<u32>.new();
        scores.resize(body.locals.length, 0);
        const counted = self.uses.clone();
        for (const n of 1..body.parameters as usize + 1) { scores[n] = 1; }
        for (const n of 0..body.code.length) {
            const weight = weights[n];
            if (weight == 1) { continue; }
            // Counting again with a fresh list gives the uses of one instruction.
            self.countUses(body, body.code[n], weight - 1, &mut scores);
        }
        let candidates = Vector<(u32, u32)>.new();
        for (const n of 0..body.locals.length) {
            const form = self.shape(body.locals[n].type).form;
            const score = scores[n] + counted[n];
            if (self.borrowed[n] || form != Form.Integer && form != Form.Float || score < 3) { continue; }
            candidates.push((score, n as u32));
        }
        candidates.sortBy((a, b) => a.0 == b.0 ? a.1.compare(&b.1) : b.0.compare(&a.0));
        let (general, vectors) = (0 as u32, 0 as u32);
        for (const (_, local) of &candidates) {
            if (self.shape(body.locals[*local].type).form == Form.Float) {
                if (vectors == self.roles.savedVectors) { continue; }
                self.slots[*local] = Slot { home: Home.Vector, at: FIRST_VECTOR + vectors };
                saved.push(32 + FIRST_VECTOR + vectors);
                vectors += 1;
            } else if (general < self.roles.saved) {
                self.slots[*local] = Slot { home: Home.Register, at: FIRST_SAVED + general };
                saved.push(FIRST_SAVED + general);
                general += 1;
            }
        }
    }

    // Add the uses of one instruction that are not part of a list.
    private function countUses(self: &Writer, body: &Body, i: Instruction, weight: u32, scores: &mut Vector<u32>): void {
        if (i.dest != 0) { self.countPlace(body, i.dest, weight, scores); }
        match (i.op) {
            Borrow | Tag => { self.countPlace(body, i.a, weight, scores); },
            Assign | Unary | Cast | MakeDyn | TrapUnless | Branch | CallValue | CallMethod => { self.countOperand(body, i.a, weight, scores); },
            Binary | CheckIndex => {
                self.countOperand(body, i.a, weight, scores);
                self.countOperand(body, i.b, weight, scores);
            },
            Slice => { for (const id of [i.a, i.b, i.c]) { self.countOperand(body, *id, weight, scores); } },
            _ => {},
        }
        const list = match (i.op) { Aggregate => i.a, Call | CallValue | CallMethod | Intrinsic => i.b, MakeClosure => i.c, _ => 0 };
        for (const n of 0..body.count(list)) { self.countOperand(body, body.item(list, n), weight, scores); }
    }

    private function countPlace(self: &Writer, body: &Body, id: u32, weight: u32, scores: &mut Vector<u32>): void {
        const place = body.place(id);
        if (!place.isGlobal) { scores[place.local] += weight; }
        for (const n of 0..place.count) {
            const step = body.step(place, n);
            if (step.kind == Projection.Index) { self.countOperand(body, step.index, weight, scores); }
        }
    }

    private function countOperand(self: &Writer, body: &Body, id: u32, weight: u32, scores: &mut Vector<u32>): void {
        const operand = body.operand(id);
        if (operand.kind == OperandKind.Copy || operand.kind == OperandKind.Move) { self.countPlace(body, operand.value as u32, weight, scores); }
    }

    // Take the arguments from where C puts them.
    private function receive(self: &mut Writer, body: &Body): void {
        const result = self.shape(body.result);
        if (result.passing == Passing.Indirect) { self.asm.store(self.roles.indirect, inStack(self.resultPlace), 8); }
        const hidden = self.hiddenArguments(result);
        if (self.signature.isClosure) {
            self.asm.store(hidden, inStack(self.environment), 8);
            if (self.isAsync) { self.asm.load(ASYNC_FRAME, Address { base: hidden, offset: -8 }, 8, false); }
        }
        let assignment = Assignment.new(self.convention, hidden + (self.signature.isClosure ? 1 : 0), false);
        for (const n of 1..body.parameters + 1) {
            const shape = self.shape(body.locals[n].type);
            const argument = assignment.add(shape, false);
            const slot = self.slots[n];
            if (argument.passing == Passing.Nothing || slot.home == Home.Nothing) { continue; }
            const incoming = Address { base: FRAME, offset: 16 + argument.offset as i64 };
            const home = inStack(slot.at as usize);
            if (slot.home == Home.Register) {
                if (argument.inStack) {
                    self.asm.load(slot.at, incoming, shape.size, shape.isSigned);
                } else {
                    self.asm.extend(slot.at, argument.register, shape.size, shape.isSigned);
                }
            } else if (slot.home == Home.Vector) {
                if (argument.inStack) {
                    self.asm.loadFloat(slot.at, incoming, shape.size);
                } else {
                    self.asm.moveFloat(slot.at, argument.register);
                }
            } else if (argument.inStack) {
                self.asm.copy(home, incoming, slot.home == Home.Far ? 8 : shape.size);
            } else if (argument.passing == Passing.Floats) {
                for (const k of 0..shape.floats) { self.asm.storeFloat(argument.register + k, home.plus(k as usize * shape.unit), shape.unit); }
            } else {
                self.storeWords(argument.register, argument.vector, home, slot.home == Home.Far ? POINTER : shape);
            }
        }
        if (self.signature.isTracked) {
            const argument = assignment.add(POINTER, false);
            const incoming = Address { base: FRAME, offset: 16 + argument.offset as i64 };
            if (argument.inStack) { self.asm.load(A, incoming, 8, false); }
            self.asm.store(argument.inStack ? A : argument.register, inStack(self.callerPlace), 8);
        }
        if (!self.isAsync) {
            // Nothing owns a value yet.
            const count = body.locals.length + self.moved.length;
            const isUsed = self.moved.length > 0 || body.locals.iterate().some((local) => local.needsDrop);
            if (isUsed) { self.asm.clear(inStack(self.flags), count); }
        }
    }

    // Continue an async function where it stopped.
    private function resume(self: &mut Writer, body: &Body): void {
        self.resumes.clear();
        self.resumed = 0;
        const state = at(ASYNC_FRAME).plus(self.state);
        self.asm.load(A, state, 4, false);
        for (const i of &body.code) {
            if (i.op != Op.Suspend) { continue; }
            const label = self.asm.label();
            self.resumes.push(label);
            self.asm.compareConstant(A, self.resumes.length as u64);
            self.asm.jumpIf(Condition.Equal, label);
        }
        self.asm.constant(A, 0xFFFFFFFF);
        self.asm.store(A, state, 4);
    }

    // Put the result where C expects it.
    private function giveBack(self: &mut Writer, body: &Body): void {
        const shape = self.shape(body.result);
        if (shape.passing == Passing.Nothing) { return; }
        const spot = self.local(0, S);
        match (spot.home) {
            Nothing => { return; },
            Register => { self.asm.move(self.roles.result, spot.register); return; },
            Vector => { self.asm.moveFloat(0, spot.register); return; },
            _ => {},
        }
        match (shape.passing) {
            Floats => { for (const k of 0..shape.floats) { self.asm.loadFloat(k, spot.address.plus(k as usize * shape.unit), shape.unit); } },
            General => { self.loadWords(self.roles.result, 0, spot.address, shape); },
            Indirect => {
                // Other functions wrote it there directly.
                if (self.isAsync) {
                    self.asm.load(D, inStack(self.resultPlace), 8, false);
                    self.asm.copy(at(D), spot.address, shape.size);
                }
                if (self.roles.isX64) { self.asm.load(self.roles.result, inStack(self.resultPlace), 8, false); }
            },
            Nothing => {},
        }
    }

    // Load a value of at most sixteen bytes into one or two registers.
    private function loadWords(self: &mut Writer, general: u32, vector: u32, from: Address, shape: Shape): void {
        if (shape.form == Form.Integer) { self.asm.load(general, from, shape.size, shape.isSigned); return; }
        let place = from;
        if (shape.size % 8 != 0) {
            // Nothing behind the value may be read.
            place = self.temporary(16);
            self.asm.copy(place, from, shape.size);
        }
        let (register, float) = (general, vector);
        for (const k of 0..(shape.size + 7) / 8) {
            if ((shape.vectors >> k as u32 & 1) != 0) {
                self.asm.loadFloat(float, place.plus(k * 8), 8);
                float += 1;
            } else {
                self.asm.load(register, place.plus(k * 8), 8, false);
                register += 1;
            }
        }
    }

    // Store whole words, which can be more than the size of the value.
    private function storeWords(self: &mut Writer, general: u32, vector: u32, to: Address, shape: Shape): void {
        let (register, float) = (general, vector);
        for (const k of 0..(shape.size + 7) / 8) {
            if ((shape.vectors >> k as u32 & 1) != 0) {
                self.asm.storeFloat(float, to.plus(k * 8), 8);
                float += 1;
            } else {
                self.asm.store(register, to.plus(k * 8), 8);
                register += 1;
            }
        }
    }

    // Calls

    private function resultShape(self: &Writer, body: &Body, i: Instruction): Shape {
        return self.shape(i.op == Op.Call && i.dest == 0 ? self.resultOf(i.a) : body.place(i.dest).type);
    }

    private function assign(self: &Writer, body: &Body, i: Instruction): (Assignment, Vector<Argument>) {
        const isForeign = i.op == Op.CallValue && self.compiler.types.kind(body.operand(i.a).type) == TypeKind.ForeignFunction;
        const isFunction = i.op == Op.Call;
        const isVariadic = isFunction && self.isVariadic(i.a);
        const first = self.hiddenArguments(self.resultShape(body, i)) + (isFunction || isForeign ? 0 : 1);
        let assignment = Assignment.new(self.convention, first, isVariadic);
        let out = Vector<Argument>.withCapacity(body.count(i.b) as usize + 1);
        const fixed = isVariadic ? self.compiler.instances[i.a].parameters.length as u32 : NONE;
        for (const n of 0..body.count(i.b)) {
            out.push(assignment.add(self.shape(body.operand(body.item(i.b, n)).type), n >= fixed));
        }
        if (isFunction && self.compiler.isTracked(i.a)) { out.push(assignment.add(POINTER, false)); }
        return (assignment, out);
    }

    private function isVariadic(self: &Writer, instance: u32): bool {
        const node = self.compiler.ast.get(self.compiler.instances[instance].node);
        return node.kind == Kind.Function && (self.compiler.ast.functionInfo(node).flags & VARIADIC) != 0;
    }

    private function call(self: &mut Writer, body: &Body, i: Instruction): void {
        const count = body.count(i.b);
        const (assignment, arguments) = self.assign(body, i);
        const result = self.resultShape(body, i);
        const hidden = self.hiddenArguments(result);

        // Large values are passed by their address. A value that moves away
        // can stay where it is, and others need a copy.
        let copies = Vector<Address | null>.new();
        for (const n of 0..count) {
            const id = body.item(i.b, n);
            if (arguments[n].passing != Passing.Indirect || self.canLend(body, id, i.dest)) { copies.push(null); continue; }
            const holder = self.temporary(self.shape(body.operand(id).type).size);
            self.storeOperand(body, id, holder);
            copies.push(holder);
        }
        for (const n of 0..count) {
            const argument = arguments[n];
            if (!argument.inStack) { continue; }
            const id = body.item(i.b, n);
            const shape = self.shape(body.operand(id).type);
            const to = inStack(argument.offset);
            if (argument.passing == Passing.Indirect) {
                self.lend(body, id, copies[n], A);
                self.asm.store(A, to, 8);
            } else if (shape.form == Form.Integer) {
                const register = self.integer(body, id, A);
                self.asm.store(register, to, self.convention == Convention.Apple && !argument.isExtra ? shape.size : 8);
            } else if (argument.isExtra && shape.form == Form.Float) {
                self.asm.storeFloat(self.extraFloat(body, id), to, 8);
            } else {
                self.storeOperand(body, id, to);
            }
        }
        for (const n of 0..count) {
            const argument = arguments[n];
            if (argument.inStack || argument.passing == Passing.Nothing) { continue; }
            const id = body.item(i.b, n);
            const operand = body.operand(id);
            const shape = self.shape(operand.type);
            if (argument.passing == Passing.Indirect) {
                self.lend(body, id, copies[n], argument.register);
            } else if (shape.form == Form.Integer) {
                self.ownInteger(body, id, argument.register);
            } else if (shape.form == Form.Float && assignment.isVariadic) {
                const register = argument.isExtra ? self.extraFloat(body, id) : self.float(body, id, V);
                if (argument.passing == Passing.Floats) { self.asm.moveFloat(argument.register, register); }
                if (self.convention == Convention.Windows || self.convention == Convention.ArmWindows) {
                    const holder = self.temporary(8);
                    self.asm.storeFloat(register, holder, 8);
                    self.asm.load(argument.register, holder, 8, false);
                }
            } else if (shape.form == Form.Float) {
                const register = self.float(body, id, argument.register);
                self.asm.moveFloat(argument.register, register);
            } else if (operand.kind == OperandKind.Text) {
                self.symbolText(argument.register, operand.value as u32);
                self.asm.constant(argument.register + 1, self.compiler.text(operand.value as u32).length as u64);
            } else {
                const from = self.operandAddress(body, id, S);
                if (argument.passing == Passing.Floats) {
                    for (const k of 0..shape.floats) { self.asm.loadFloat(argument.register + k, from.plus(k as usize * shape.unit), shape.unit); }
                } else {
                    self.loadWords(argument.register, argument.vector, from, shape);
                }
            }
        }
        if (arguments.length > count as usize) {
            const argument = arguments[count];
            self.location(argument.inStack ? A : argument.register, i.node);
            if (argument.inStack) { self.asm.store(A, inStack(argument.offset), 8); }
        }

        let holder: Address | null = null;
        if (result.passing == Passing.Indirect) {
            if (i.dest != 0 && self.isSeparate(body, i.dest, i.b)) {
                const spot = self.spot(body, i.dest, self.roles.indirect);
                self.asm.addressOf(self.roles.indirect, spot.address);
            } else {
                holder = self.temporary(result.size);
                self.asm.addressOf(self.roles.indirect, holder!);
            }
        }
        match (i.op) {
            Call => {
                // C wants to know how many vector registers hold arguments.
                if (assignment.isVariadic && self.convention == Convention.SystemV) { self.asm.constant(A, assignment.floats as u64); }
                self.callKey(symbolKey(Symbol.Function, i.a));
            },
            CallMethod => {
                const callee = self.operandAddress(body, i.a, S);
                self.asm.load(hidden, callee, 8, false);
                self.asm.load(16, callee.plus(8), 8, false);
                self.asm.load(16, at(16).plus(i.c as usize * 8), 8, false);
                self.asm.call(16);
            },
            _ => {
                if (self.shape(body.operand(i.a).type).form == Form.Integer) {
                    const register = self.integer(body, i.a, S);
                    self.asm.call(register);
                } else {
                    const callee = self.operandAddress(body, i.a, S);
                    self.asm.load(16, callee, 8, false);
                    self.asm.load(hidden, callee.plus(8), 8, false);
                    self.asm.call(16);
                }
            },
        }
        if (i.dest != 0) { self.takeResult(body, i.dest, result, holder); }
        self.releasedList(body, i.b);
    }

    // C widens floats without a declared type.
    private function extraFloat(self: &mut Writer, body: &Body, id: u32): u32 {
        const value = self.float(body, id, V);
        if (body.operand(id).type != F32) { return value; }
        self.asm.convertFloat(V, value, false);
        return V;
    }

    private function resultOf(self: &Writer, instance: u32): u32 {
        const item = &self.compiler.instances[instance];
        return item.kind == InstanceKind.Global ? VOID : item.result;
    }

    private function takeResult(self: &mut Writer, body: &Body, dest: u32, shape: Shape, holder: Address | null): void {
        match (shape.passing) {
            Nothing => {},
            Indirect => { if (holder != null) { self.keepFrom(body, dest, holder!); } },
            _ if (shape.form == Form.Integer) => {
                const register = self.target(body, dest, self.roles.result);
                self.asm.extend(register, self.roles.result, shape.size, shape.isSigned);
                self.keep(body, dest, register);
            },
            _ if (shape.form == Form.Float) => { self.keepFloat(body, dest, 0); },
            Floats => {
                const spot = self.spot(body, dest, D);
                if (spot.home == Home.Nothing) { return; }
                for (const k of 0..shape.floats) { self.asm.storeFloat(k, spot.address.plus(k as usize * shape.unit), shape.unit); }
            },
            General => {
                // Results can be where other addresses of destinations go.
                const spot = self.spot(body, dest, S);
                if (spot.home == Home.Nothing) { return; }
                const isWhole = shape.size % 8 == 0;
                const to = isWhole ? spot.address : self.temporary(16);
                self.storeWords(self.roles.result, 0, to, shape);
                if (!isWhole) { self.asm.copy(spot.address, to, shape.size); }
            },
        }
    }

    // Whether a function can use the place of an argument as its own.
    private function canLend(self: &Writer, body: &Body, id: u32, dest: u32): bool {
        const operand = body.operand(id);
        if (operand.kind != OperandKind.Move) { return false; }
        const place = body.place(operand.value as u32);
        return body.isOwned(place) && (dest == 0 || body.place(dest).local != place.local);
    }

    private function lend(self: &mut Writer, body: &Body, id: u32, copy: Address | null, to: u32): void {
        if (copy != null) { self.asm.addressOf(to, copy!); return; }
        const spot = self.spot(body, body.operand(id).value as u32, to);
        self.asm.addressOf(to, spot.address);
    }

    // Ownership

    private function findMoves(self: &mut Writer, body: &Body): void {
        self.moved.clear();
        for (const operand of &body.operands) {
            if (operand.kind != OperandKind.Move) { continue; }
            const id = operand.value as u32;
            const place = body.place(id);
            if (place.count == 0 || !body.isOwned(place) || !self.compiler.shapes.needsDrop(place.type)) { continue; }
            if (self.movedIndex(body, place) == self.moved.length) { self.moved.push(id); }
        }
    }

    private function movedIndex(self: &Writer, body: &Body, place: Place): usize {
        for (const i of 0..self.moved.length) {
            const other = body.place(self.moved[i]);
            if (other.count == place.count && body.isPrefix(place, place.count, other)) { return i; }
        }
        return self.moved.length;
    }

    private function setFlag(self: &mut Writer, offset: usize, isSet: bool): void {
        if (isSet) { self.asm.constant(S, 1); }
        self.asm.store(isSet ? S : ZERO, self.inFrame(offset), 1);
    }

    private function released(self: &mut Writer, body: &Body, id: u32): void {
        const operand = body.operand(id);
        if (operand.kind != OperandKind.Move) { return; }
        const place = body.place(operand.value as u32);
        if (!self.compiler.shapes.needsDrop(place.type) || !body.isOwned(place)) { return; }
        if (place.count == 0) {
            self.setFlag(self.flags + place.local as usize, false);
        } else {
            self.setFlag(self.movedFlags + self.movedIndex(body, place), true);
        }
    }

    private function releasedList(self: &mut Writer, body: &Body, list: u32): void {
        for (const n of 0..body.count(list)) { self.released(body, body.item(list, n)); }
    }

    private function restored(self: &mut Writer, body: &Body, place: Place): void {
        for (const i of 0..self.moved.length) {
            if (body.isPrefix(place, place.count, body.place(self.moved[i]))) { self.setFlag(self.movedFlags + i, false); }
        }
    }

    private function callDestructor(self: &mut Writer, local: u32, offset: usize, type: u32): void {
        const spot = self.local(local, 0);
        self.asm.addressOf(0, spot.address.plus(offset));
        const key = self.want(Symbol.Destructor as u32, type);
        self.callKey(key);
    }

    // Destroy the parts of a local that were not moved out of it.
    private function destroy(self: &mut Writer, body: &Body, place: Place, count: u32, offset: usize, type: u32): void {
        if (!self.compiler.shapes.needsDrop(type)) { return; }
        let exact = self.moved.length;
        let inside = false;
        for (const i of 0..self.moved.length) {
            const other = body.place(self.moved[i]);
            if (!body.isPrefix(place, count, other)) { continue; }
            if (other.count == count) { exact = i; } else { inside = true; }
        }
        const end = self.asm.label();
        if (exact < self.moved.length) {
            self.asm.load(A, self.inFrame(self.movedFlags + exact), 1, false);
            self.asm.jumpIfNotZero(A, end);
        }
        if (inside) { self.destroyParts(body, place, count, offset, type); } else { self.callDestructor(place.local, offset, type); }
        self.asm.place(end);
    }

    private function destroyParts(self: &mut Writer, body: &Body, place: Place, count: u32, offset: usize, type: u32): void {
        const isEnum = self.compiler.types.kind(type) == TypeKind.Enum;
        for (const variant of 0..(isEnum ? self.compiler.fieldCount(type) : 1)) {
            const parts = self.compiler.shapes.partsOf(type, variant);
            if (parts.length == 0) { continue; }
            const end = self.asm.label();
            if (isEnum) {
                const spot = self.local(place.local, A);
                self.jumpUnlessVariant(spot.address.plus(offset), type, variant, end);
            }
            for (const n of 0..parts.length) {
                const at = offset + self.layouts.part(self.compiler, type, variant, n as u32);
                self.destroyPart(body, place, count, isEnum ? Projection.Payload : Projection.Field, n as u32, variant, at, parts[n]);
            }
            self.asm.place(end);
        }
    }

    private function jumpUnlessVariant(self: &mut Writer, value: Address, type: u32, variant: u32, label: u32): void {
        const size = self.layouts.tagSize(type);
        self.asm.load(A, value, size, size >= 4);
        self.asm.compareConstant(A, truncate<u64, i64>(self.compiler.shapes.tag(type, variant)));
        self.asm.jumpIf(Condition.NotEqual, label);
    }

    private function destroyPart(
        self: &mut Writer, body: &Body, place: Place, count: u32, kind: Projection, index: u32, variant: u32, offset: usize, type: u32,
    ): void {
        for (const i of 0..self.moved.length) {
            const other = body.place(self.moved[i]);
            if (other.count <= count || !body.isPrefix(place, count, other)) { continue; }
            const step = body.step(other, count);
            if (step.kind == kind && step.index == index && step.variant == variant) {
                self.destroy(body, other, count + 1, offset, type);
                return;
            }
        }
        if (self.compiler.shapes.needsDrop(type)) { self.callDestructor(place.local, offset, type); }
    }

    // Distance of an owned place from the start of its local.
    private function offsetOf(self: &Writer, body: &Body, place: Place): usize {
        let offset: usize = 0;
        let type = body.locals[place.local].type;
        for (const n of 0..place.count) {
            const step = body.step(place, n);
            offset += self.layouts.part(self.compiler, type, step.kind == Projection.Payload ? step.variant : 0, step.index);
            type = step.type;
        }
        return offset;
    }

    // Instructions

    private function instruction(self: &mut Writer, body: &Body, i: Instruction): void {
        const type = body.place(i.dest).type;
        match (i.op) {
            Assign => {
                self.assignValue(body, i.dest, i.a);
                self.released(body, i.a);
                const place = body.place(i.dest);
                if (place.count > 0 && body.isOwned(place)) { self.restored(body, place); }
            },
            Unary => { self.unary(body, i, type); },
            Binary => { self.binary(body, i, type); },
            Cast => { self.cast(body, i, type); },
            Borrow => { self.borrow(body, i); },
            Aggregate => { self.aggregate(body, i, type); },
            Slice => { self.slice(body, i, type); },
            Tag => {
                const spot = self.spot(body, i.a, S);
                const size = self.layouts.tagSize(body.place(i.a).type);
                const register = self.target(body, i.dest, A);
                self.asm.load(register, spot.address, size, size >= 4);
                self.keep(body, i.dest, register);
            },
            Call if (i.kind == 1) => { self.refuse("functions for graphics cards"); },
            Call | CallValue | CallMethod => { self.call(body, i); },
            Intrinsic => {
                self.intrinsic(body, i, type);
                self.releasedList(body, i.b);
            },
            MakeClosure => { self.closure(body, i, type); },
            MakeDyn => {
                const data = self.integer(body, i.a, A);
                self.addressOfKey(B, symbolKey(Symbol.Table, i.b), false);
                self.keepPair(body, i.dest, data, B);
            },
            CheckIndex => {
                const (index, length) = (self.integer(body, i.a, A), self.integer(body, i.b, B));
                self.asm.compare(index, length);
                const label = self.asm.label();
                self.failures.push(Failure { label: label, message: "", node: i.node, index: index, length: length, position: self.position });
                self.asm.jumpIf(Condition.AboveEqual, label);
            },
            Trap => {
                const label = self.failure(self.compiler.text(i.a), i.node);
                self.asm.jump(label);
            },
            TrapUnless => {
                const test = self.integer(body, i.a, A);
                const label = self.failure(self.compiler.text(i.b), i.node);
                self.asm.jumpIfZero(test, label);
            },
            Empty | End => {},
            Live => {
                const place = body.place(i.dest);
                self.setFlag(self.flags + place.local as usize, true);
                self.restored(body, place);
            },
            Drop => {
                const place = body.place(i.dest);
                const end = self.asm.label();
                const flag = self.inFrame(self.flags + place.local as usize);
                self.asm.load(A, flag, 1, false);
                self.asm.jumpIfZero(A, end);
                self.asm.store(ZERO, flag, 1);
                self.destroy(body, place, 0, 0, type);
                self.asm.place(end);
            },
            DropValue => {
                const place = body.place(i.dest);
                if (body.isOwned(place)) {
                    self.destroy(body, place, place.count, self.offsetOf(body, place), type);
                } else {
                    const spot = self.spot(body, i.dest, 0);
                    self.asm.addressOf(0, spot.address);
                    const key = self.want(Symbol.Destructor as u32, type);
                    self.callKey(key);
                }
            },
            Label => { self.asm.place(self.labels[i.a]); },
            Jump => { self.asm.jump(self.labels[i.a]); },
            Branch => {
                const test = self.integer(body, i.a, A);
                self.asm.jumpIfZero(test, self.labels[i.b]);
            },
            Suspend => { self.suspend(body); },
            Return => { if (self.position + 1 < body.code.length) { self.asm.jump(self.leave); } },
            Unreachable => { self.asm.stop(); },
        }
    }

    private function suspend(self: &mut Writer, body: &Body): void {
        self.resumed += 1;
        self.asm.constant(A, self.resumed as u64);
        self.asm.store(A, at(ASYNC_FRAME).plus(self.state), 4);
        const shape = self.shape(body.result);
        if (shape.passing == Passing.Indirect) {
            self.asm.load(D, inStack(self.resultPlace), 8, false);
            self.asm.clear(at(D), shape.size);
        } else {
            self.asm.constant(self.roles.result, 0);
            self.asm.constant(self.roles.result + 1, 0);
            for (const k of 0..shape.floats) { self.asm.floatFromBits(k, ZERO, false); }
        }
        self.asm.jump(self.out);
        self.asm.place(self.resumes[self.resumed - 1]);
    }

    private function assignValue(self: &mut Writer, body: &Body, dest: u32, id: u32): void {
        if (dest == 0) { return; }
        const spot = self.spot(body, dest, D);
        match (spot.home) {
            Nothing => {},
            Register => { self.ownInteger(body, id, spot.register); },
            Vector => {
                const register = self.float(body, id, spot.register);
                self.asm.moveFloat(spot.register, register);
            },
            _ => { self.storeOperand(body, id, spot.address); },
        }
    }

    private function borrow(self: &mut Writer, body: &Body, i: Instruction): void {
        const type = body.place(i.a).type;
        if (self.compiler.types.kind(type) == TypeKind.Dyn) {
            // References to dynamic values are pairs that can be copied.
            const spot = self.spot(body, i.a, S);
            self.keepFrom(body, i.dest, spot.address);
            return;
        }
        const register = self.target(body, i.dest, A);
        if (self.shape(type).size == 0) {
            // Nothing is stored for it, but references are never null.
            self.asm.constant(register, 16);
        } else {
            const spot = self.spot(body, i.a, register);
            if (spot.home == Home.Register || spot.home == Home.Vector) { self.refuse("the address of a register"); }
            self.asm.addressOf(register, spot.address);
        }
        self.keep(body, i.dest, register);
    }

    private function keepPair(self: &mut Writer, body: &Body, dest: u32, first: u32, second: u32): void {
        const spot = self.spot(body, dest, D);
        if (spot.home == Home.Nothing) { return; }
        self.asm.store(first, spot.address, 8);
        self.asm.store(second, spot.address.plus(8), 8);
    }

    private function slice(self: &mut Writer, body: &Body, i: Instruction, type: u32): void {
        const base = self.operandAddress(body, i.a, S);
        if (type == STR) {
            // The runtime looks at the characters.
            const holder = self.temporary(16);
            self.asm.copy(holder, base, 16);
            self.ownInteger(body, i.b, 1);
            self.ownInteger(body, i.c, 2);
            self.location(3, i.node);
            self.asm.addressOf(0, holder);
            self.callHelper(Helper.TextRange);
            self.keepFrom(body, i.dest, holder);
            return;
        }
        self.asm.load(A, base, 8, false);
        self.asm.load(B, base.plus(8), 8, false);
        const from = self.integer(body, i.b, C);
        const to = self.integer(body, i.c, E);
        self.asm.compare(from, to);
        self.failIf(Condition.Above, "slice range out of bounds", i.node);
        self.asm.compare(to, B);
        self.failIf(Condition.Above, "slice range out of bounds", i.node);
        self.asm.compute(Operation.Subtract, B, to, from);
        self.asm.addScaled(A, A, from, self.layouts.size(self.compiler.types.argument(type, 0)));
        self.keepPair(body, i.dest, A, B);
    }

    private function aggregate(self: &mut Writer, body: &Body, i: Instruction, type: u32): void {
        const shape = self.shape(type);
        if (i.dest == 0 || shape.size == 0) { self.releasedList(body, i.a); return; }
        const isDirect = self.isSeparate(body, i.dest, i.a);
        const to = isDirect ? self.spot(body, i.dest, D).address : self.temporary(shape.size);
        self.fill(body, i, type, to);
        if (!isDirect) { self.keepFrom(body, i.dest, to); }
        self.releasedList(body, i.a);
    }

    private function fill(self: &mut Writer, body: &Body, i: Instruction, type: u32, to: Address): void {
        const ty = self.compiler.types.get(type);
        const count = body.count(i.a);
        const size = self.layouts.size(type);
        const isList = ty.kind == TypeKind.Array || ty.kind == TypeKind.Simd;
        const unit = isList ? self.layouts.size(self.compiler.types.argument(type, 0)) : 0;
        if (i.c == 1) {
            const item = body.item(i.a, 0);
            const operand = body.operand(item);
            if (operand.kind == OperandKind.Integer && operand.value == 0 || operand.kind == OperandKind.Zero) {
                self.asm.clear(to, size);
                return;
            }
            if (ty.data == 0) { return; }
            // Repeat the first item.
            self.storeOperand(body, item, to);
            self.asm.addressOf(A, to);
            self.asm.constant(B, ty.data as u64 - 1);
            const (again, end) = (self.asm.label(), self.asm.label());
            self.asm.jumpIfZero(B, end);
            self.asm.place(again);
            self.asm.copy(at(A).plus(unit), at(A), unit);
            self.asm.add(A, A, unit as i64);
            self.asm.decrement(B);
            self.asm.jumpIf(Condition.NotEqual, again);
            self.asm.place(end);
            return;
        }
        if (i.kind == UNION) {
            self.asm.clear(to, size);
            if (count > 0) { self.storeOperand(body, body.item(i.a, 0), to); }
            return;
        }
        if (isList) {
            if (count < ty.data) { self.asm.clear(to, size); }
            for (const n of 0..count) { self.storeOperand(body, body.item(i.a, n), to.plus(n as usize * unit)); }
            return;
        }
        if (ty.kind == TypeKind.Slice || ty.kind == TypeKind.Str || ty.kind == TypeKind.Function || ty.kind == TypeKind.Reference) {
            for (const n of 0..count) { self.storeOperand(body, body.item(i.a, n), to.plus(n as usize * 8)); }
            return;
        }
        const variant = ty.kind == TypeKind.Enum ? i.kind - 1 : 0;
        if (ty.kind == TypeKind.Enum) {
            const tag = truncate<u64, i64>(self.compiler.shapes.tag(type, variant));
            if (tag != 0) { self.asm.constant(S, tag); }
            self.asm.store(tag == 0 ? ZERO : S, to, self.layouts.tagSize(type));
        } else if ((count as usize) < self.compiler.shapes.partsOf(type, 0).length) {
            self.asm.clear(to, size);
        }
        for (const n of 0..count) {
            self.storeOperand(body, body.item(i.a, n), to.plus(self.layouts.part(self.compiler, type, variant, n)));
        }
    }

    private function closure(self: &mut Writer, body: &Body, i: Instruction, type: u32): void {
        const kind = self.compiler.instances[i.a].kind;
        if (self.compiler.types.kind(type) == TypeKind.ForeignFunction) {
            const register = self.target(body, i.dest, A);
            self.functionAddress(register, i.a);
            self.keep(body, i.dest, register);
            return;
        }
        if (kind == InstanceKind.Closure && i.kind == 1) { self.ownedClosure(body, i); return; }
        if (kind == InstanceKind.Closure) {
            const environment = i.b == 0 ? ZERO : self.integer(body, i.b, B);
            self.functionAddress(A, i.a);
            self.keepPair(body, i.dest, A, environment);
            return;
        }
        const key = self.want(Symbol.Wrapper as u32, i.a);
        self.addressOfKey(A, key, false);
        self.keepPair(body, i.dest, A, ZERO);
    }

    // Move captures into a block on the heap. Its slots point to the values,
    // so the body does not depend on how they were captured.
    private function ownedClosure(self: &mut Writer, body: &Body, i: Instruction): void {
        const count = body.count(i.c);
        const compiler = self.compiler;
        const target = match (&compiler.instances[i.a].body) { Some(found) => found, None => { self.refuse("a closure without a body"); return; } };
        if (count == 0 && !target.resumable) {
            self.functionAddress(A, i.a);
            self.keepPair(body, i.dest, A, ZERO);
            return;
        }
        const layout = blockLayout(self.layouts, body, i, target);
        self.asm.constant(0, layout.size as u64);
        self.asm.constant(1, layout.align as u64);
        self.callHelper(Helper.Allocate);
        const label = self.failure("out of memory", i.node);
        self.asm.jumpIfZero(self.roles.result, label);
        // Storing operands leaves this register alone.
        self.asm.move(D, self.roles.result);
        self.addressOfKey(A, symbolKey(Symbol.Block, i.a), false);
        self.asm.store(A, at(D), 8);
        if (target.resumable) {
            self.asm.clear(at(D).plus(layout.frame), frameLayout(self.layouts, target).size);
            self.asm.addressOf(A, at(D).plus(layout.frame));
            self.asm.store(A, at(D).plus(8), 8);
        }
        for (const n of 0..count) {
            const place = at(D).plus(layout.captures[n]);
            self.storeOperand(body, body.item(i.c, n), place);
            self.asm.addressOf(A, place);
            self.asm.store(A, at(D).plus(SLOTS + n as usize * 8), 8);
        }
        if (target.taken > 0) { self.asm.store(D, at(D).plus(SLOTS + count as usize * 8), 8); }
        self.asm.addressOf(B, at(D).plus(SLOTS));
        self.functionAddress(A, i.a);
        self.keepPair(body, i.dest, A, B);
        self.releasedList(body, i.c);

        let drops = Vector<(usize, u32)>.new();
        for (const n of 0..count) {
            const type = body.operand(body.item(i.c, n)).type;
            if (self.compiler.shapes.needsDrop(type)) { drops.push((layout.captures[n], type)); }
        }
        self.blocks.push(Block {
            instance: i.a, size: layout.size, align: layout.align, drops: drops,
            frame: target.resumable ? layout.frame : 0,
            state: target.resumable ? layout.frame + frameLayout(self.layouts, target).state : 0,
            taken: target.taken > 0 ? SLOTS + count as usize * 8 : 0,
        });
    }

    // Small functions that the compiler adds. They keep their argument in
    // the first saved register.

    private function open(self: &mut Writer, key: u64): void {
        self.signature = Signature { isClosure: false, isTracked: false };
        self.begun = self.asm.position() as u32;
        self.routines.push(Routine { key: key, start: self.begun });
        self.asm.enterSmall();
        self.asm.move(19, 0);
    }

    private function close(self: &mut Writer): void {
        self.asm.leaveSmall();
        self.asm.finish();
        if (!self.isDescribed) { return; }
        const saved: [(u32, u32); 2] = self.roles.isX64 ? [(3, 3), (12, 4)] : [(19, 2), (20, 1)];
        const end = self.asm.position() as u32;
        const ready = self.begun + (self.roles.isX64 ? 7 : 12);
        self.notes.unwinding(&Unwinding {
            start: self.begun, end: end, ready: ready, left: end - self.returnSize(), saved: Vector.from(&saved), size: self.roles.isX64 ? 16 : 32,
        });
    }

    private function destroyAt(self: &mut Writer, offset: usize, type: u32): void {
        self.asm.addressOf(0, at(19).plus(offset));
        const key = self.want(Symbol.Destructor as u32, type);
        self.callKey(key);
    }

    // Write the functions that destroy the closures of the last function.
    function finishBlocks(self: &mut Writer): void {
        while (self.blocks.pop() is Some(block)) {
            self.open(symbolKey(Symbol.Block, block.instance));
            const (end, captures) = (self.asm.label(), self.asm.label());
            if (block.frame != 0) {
                self.asm.load(A, at(19).plus(block.state), 4, false);
                self.asm.jumpIfZero(A, captures);
                self.asm.addressOf(0, at(19).plus(block.frame));
                self.callKey(symbolKey(Symbol.Frame, block.instance));
                self.asm.jump(end);
            } else if (block.taken != 0) {
                self.asm.load(A, at(19).plus(block.taken), 8, false);
                self.asm.jumpIfZero(A, end);
            }
            self.asm.place(captures);
            for (const (offset, type) of &block.drops) { self.destroyAt(*offset, *type); }
            self.asm.place(end);
            self.asm.move(0, 19);
            self.asm.constant(1, block.size as u64);
            self.asm.constant(2, block.align as u64);
            self.callHelper(Helper.Release);
            self.close();
        }
    }

    // Destroy what an async function holds that never finished. It follows
    // the function, whose layout is still known.
    function dropFrame(self: &mut Writer, body: &Body, instance: u32): void {
        self.open(symbolKey(Symbol.Frame, instance));
        for (const n of 0..body.locals.length) {
            const local = body.locals.length - 1 - n;
            if (!body.locals[local].needsDrop) { continue; }
            const type = body.locals[local].type;
            const end = self.asm.label();
            self.asm.load(A, self.inFrame(self.flags + local), 1, false);
            self.asm.jumpIfZero(A, end);
            self.destroy(body, Place { local: local as u32, isGlobal: false, type: type, first: 0, count: 0 }, 0, 0, type);
            self.asm.place(end);
        }
        self.close();
    }

    function destructor(self: &mut Writer, type: u32): void {
        self.open(symbolKey(Symbol.Destructor, type));
        const method = self.compiler.shapes.dropMethod(type);
        if (method != null) {
            const instance = self.compiler.knownInstance(method!.node, &method!.env);
            self.asm.move(0, 19);
            if (self.compiler.isTracked(instance)) { self.written(1, method!.node); }
            self.callKey(symbolKey(Symbol.Function, instance));
        }
        const ty = self.compiler.types.get(type);
        match (ty.kind) {
            Function => {
                self.asm.move(0, 19);
                self.callHelper(Helper.DestroyClosure);
            },
            Array if (ty.data > 0) => {
                const inner = self.compiler.types.argument(type, 0);
                self.asm.constant(20, ty.data as u64);
                const again = self.asm.label();
                self.asm.place(again);
                self.destroyAt(0, inner);
                self.asm.add(19, 19, self.layouts.size(inner) as i64);
                self.asm.decrement(20);
                self.asm.jumpIf(Condition.NotEqual, again);
            },
            Enum | Tuple | Struct => {
                const isEnum = ty.kind == TypeKind.Enum;
                for (const variant of 0..(isEnum ? self.compiler.fieldCount(type) : 1)) {
                    const parts = self.compiler.shapes.partsOf(type, variant);
                    if (!parts.some((part) => self.compiler.shapes.needsDrop(*part))) { continue; }
                    const end = self.asm.label();
                    if (isEnum) { self.jumpUnlessVariant(at(19), type, variant, end); }
                    for (const n of 0..parts.length) {
                        if (!self.compiler.shapes.needsDrop(parts[n])) { continue; }
                        self.destroyAt(self.layouts.part(self.compiler, type, variant, n as u32), parts[n]);
                    }
                    self.asm.place(end);
                }
            },
            _ => {},
        }
        self.close();
    }

    // A function that calls others without arguments.
    function callAll(self: &mut Writer, key: u64, instances: []u32): void {
        self.open(key);
        for (const id of instances) { self.callKey(symbolKey(Symbol.Function, *id)); }
        self.close();
    }

    // Where the system starts the program.
    function main(self: &mut Writer, tests: bool, count: usize): void {
        self.open(symbolKey(Symbol.Entry, MAIN));
        self.callHelper(Helper.Start);
        self.callKey(symbolKey(Symbol.Entry, GLOBALS));
        if (tests) {
            self.addressOfKey(0, symbolKey(Symbol.Entry, TESTS), false);
            self.asm.constant(1, count as u64);
            self.callHelper(Helper.RunTests);
        } else {
            self.callKey(symbolKey(Symbol.Entry, RUN));
            self.asm.move(0, self.roles.result);
            self.callHelper(Helper.Finish);
        }
        self.close();
    }

    // The function that makes room for large frames.
    function probe(self: &mut Writer): void {
        self.routines.push(Routine { key: symbolKey(Symbol.Entry, PROBE), start: self.asm.position() as u32 });
        self.asm.probe();
        self.asm.finish();
    }

    // A function that only calls another one, with an environment that it
    // ignores, or without the location that the other one expects.
    function forward(self: &mut Writer, key: u64, instance: u32, isClosure: bool): void {
        const item = &self.compiler.instances[instance];
        const result = self.resultOf(instance);
        let body = Body.new(result);
        let all = Vector.from([result]);
        all.append(&item.parameters);
        let list = Vector<u32>.new();
        for (const n of 0..all.length) {
            body.locals.push(Local { name: EMPTY, type: all[n], node: item.node, mutable: false, temporary: false, needsDrop: false });
            body.places.push(Place { local: n as u32, first: 0, count: 0, type: all[n], isGlobal: false });
            if (n > 0) { list.push(body.addOperand(OperandKind.Move, all[n], n as u64 + 1)); }
        }
        body.parameters = item.parameters.length as u32;
        const arguments = body.addList(&list);
        const dest: u32 = result == VOID || result == NEVER ? 0 : 1;
        body.code.push(Instruction { op: Op.Call, kind: 0, dest: dest, a: instance, b: arguments, c: 0, node: item.node });
        body.code.push(Instruction { op: Op.Return, kind: 0, dest: 0, a: 0, b: 0, c: 0, node: item.node });
        self.compile(key, &body, Signature { isClosure: isClosure, isTracked: false });
    }

    // Arithmetic

    // Use the flags of a comparison: for the jump that follows, or as a value.
    private function decide(self: &mut Writer, body: &Body, dest: u32, condition: Condition): void {
        const place = body.place(dest);
        const next = self.position + 1;
        if (next < body.code.length && !place.isGlobal && place.count == 0 && self.uses[place.local] == 2) {
            const i = body.code[next];
            const isTest = i.op == Op.Branch || i.op == Op.TrapUnless;
            const operand = body.operand(isTest ? i.a : 0);
            const isSame = operand.kind == OperandKind.Copy || operand.kind == OperandKind.Move;
            if (isSame && body.place(operand.value as u32).local == place.local && body.place(operand.value as u32).count == 0
                && !body.place(operand.value as u32).isGlobal) {
                const label = i.op == Op.Branch ? self.labels[i.b] : self.failure(self.compiler.text(i.b), i.node);
                self.asm.jumpIf(opposite(condition), label);
                self.isFused = true;
                return;
            }
        }
        const register = self.target(body, dest, A);
        self.asm.set(register, condition);
        self.keep(body, dest, register);
    }

    private function unary(self: &mut Writer, body: &Body, i: Instruction, type: u32): void {
        const shape = self.shape(type);
        const kind = i.kind;
        if (self.compiler.types.kind(type) == TypeKind.Simd) { self.vectorNegate(body, i, type); return; }
        if (shape.form == Form.Float) {
            const value = self.float(body, i.a, V);
            self.asm.negateFloat(V, value, type == F32);
            self.keepFloat(body, i.dest, V);
            return;
        }
        if (shape.form == Form.Wide) {
            const from = self.operandAddress(body, i.a, C);
            const holder = self.temporary(16);
            if (kind == Tok.Tilde as u32) {
                for (const k of 0..2) {
                    self.asm.load(A, from.plus(k * 8), 8, false);
                    self.asm.invert(A, A);
                    self.asm.store(A, holder.plus(k * 8), 8);
                }
            } else {
                const zero = self.temporary(16);
                self.asm.clear(zero, 16);
                self.wide(WideOperation.Subtract, holder, zero, from, shape.isSigned, i.node);
            }
            self.keepFrom(body, i.dest, holder);
            return;
        }
        const value = self.integer(body, i.a, A);
        if (kind == Tok.Bang as u32) {
            self.asm.compare(value, ZERO);
            self.decide(body, i.dest, Condition.Equal);
            return;
        }
        if (kind == Tok.Tilde as u32) {
            self.asm.invert(A, value);
            self.asm.extend(A, A, shape.size, shape.isSigned);
        } else {
            self.arithmetic(Operation.Subtract, A, ZERO, value, shape, i.node);
        }
        self.keep(body, i.dest, A);
    }

    // Calculate with two registers and stop when the result does not fit.
    private function arithmetic(self: &mut Writer, operation: Operation, to: u32, left: u32, right: u32, shape: Shape, node: u32): void {
        const condition = self.asm.checked(operation, to, left, right, shape.size, shape.isSigned);
        self.failIf(condition, "integer overflow", node);
    }

    private function binary(self: &mut Writer, body: &Body, i: Instruction, type: u32): void {
        const operator = operatorOf(i.kind);
        const inner = body.operand(i.a).type;
        const isEquality = operator == Tok.EqualEqual || operator == Tok.BangEqual;
        if (type == BOOL && inner != BOOL || isEquality) { self.comparison(body, i, operator, inner); return; }
        if (self.compiler.types.kind(type) == TypeKind.Simd) { self.vectorBinary(body, i, operator, type); return; }
        const shape = self.shape(type);
        if (shape.form == Form.Float) {
            if (operator == Tok.Percent) {
                const left = self.float(body, i.a, 0);
                self.asm.moveFloat(0, left);
                const right = self.float(body, i.b, 1);
                self.asm.moveFloat(1, right);
                self.callHelper(type == F32 ? Helper.RemainderSingle : Helper.Remainder);
                self.keepFloat(body, i.dest, 0);
                return;
            }
            const (left, right) = (self.float(body, i.a, V), self.float(body, i.b, W));
            const to = self.target(body, i.dest, V);
            self.asm.computeFloats(floatOperation(operator), to, left, right, type == F32);
            self.keepFloat(body, i.dest, to);
            return;
        }
        if (shape.form == Form.Wide) { self.wideBinary(body, i, operator, shape); return; }
        const (left, right) = (self.integer(body, i.a, A), self.integer(body, i.b, B));
        match (operator) {
            Plus | Minus | Star => {
                // A failure never returns, so the result can go to its place.
                const to = operator == Tok.Star ? A : self.target(body, i.dest, A);
                self.arithmetic(operationOf(operator, shape.isSigned), to, left, right, shape, i.node);
                self.keep(body, i.dest, to);
            },
            Slash | Percent => {
                const label = self.failure("division by zero", i.node);
                self.asm.jumpIfZero(right, label);
                if (operator == Tok.Percent) {
                    self.asm.remainder(A, left, right, shape.isSigned);
                    self.keep(body, i.dest, A);
                    return;
                }
                if (shape.isSigned && shape.size == 8) {
                    // The smallest number has no counterpart.
                    const fine = self.asm.label();
                    self.asm.compareConstant(right, 0xFFFFFFFFFFFFFFFF);
                    self.asm.jumpIf(Condition.NotEqual, fine);
                    self.asm.compareConstant(left, 0x8000000000000000);
                    self.failIf(Condition.Equal, "integer overflow", i.node);
                    self.asm.place(fine);
                }
                self.asm.divide(A, left, right, shape.isSigned);
                if (shape.isSigned && shape.size < 8) {
                    self.asm.compareReduced(A, shape.size, true);
                    self.failIf(Condition.NotEqual, "integer overflow", i.node);
                }
                self.keep(body, i.dest, A);
            },
            LessLess | GreaterGreater => {
                self.asm.compareConstant(right, shape.size as u64 * 8);
                self.failIf(Condition.AboveEqual, "shift count out of range", i.node);
                self.asm.compute(operationOf(operator, shape.isSigned), A, left, right);
                if (operator == Tok.LessLess) { self.asm.extend(A, A, shape.size, shape.isSigned); }
                self.keep(body, i.dest, A);
            },
            _ => {
                const to = self.target(body, i.dest, A);
                self.asm.compute(operationOf(operator, shape.isSigned), to, left, right);
                self.keep(body, i.dest, to);
            },
        }
    }

    private function comparison(self: &mut Writer, body: &Body, i: Instruction, operator: Tok, inner: u32): void {
        const shape = self.shape(inner);
        if (inner == STR) {
            for (const (id, register) of [(i.a, 0 as u32), (i.b, 2 as u32)]) {
                const from = self.operandAddress(body, *id, S);
                self.asm.load(*register, from, 8, false);
                self.asm.load(*register + 1, from.plus(8), 8, false);
            }
            const isEquality = operator == Tok.EqualEqual || operator == Tok.BangEqual;
            self.callHelper(isEquality ? Helper.TextEqual : Helper.TextCompare);
            if (isEquality) {
                self.asm.extend(A, self.roles.result, 1, false);
                self.asm.compare(A, ZERO);
                self.decide(body, i.dest, operator == Tok.EqualEqual ? Condition.NotEqual : Condition.Equal);
            } else {
                self.asm.extend(A, self.roles.result, 4, true);
                self.asm.compare(A, ZERO);
                self.decide(body, i.dest, conditionOf(operator, true));
            }
            return;
        }
        if (shape.form == Form.Float) {
            const (left, right) = (self.float(body, i.a, V), self.float(body, i.b, W));
            const condition = self.asm.compareFloats(conditionOf(operator, true), left, right, inner == F32);
            self.decide(body, i.dest, condition);
            return;
        }
        if (shape.form == Form.Wide) {
            // "Greater" is "less" with the sides exchanged.
            const isSwapped = operator == Tok.Greater || operator == Tok.LessEqual;
            const left = self.operandAddress(body, isSwapped ? i.b : i.a, C);
            const right = self.operandAddress(body, isSwapped ? i.a : i.b, E);
            self.asm.load(A, left, 8, false);
            self.asm.load(B, left.plus(8), 8, false);
            self.asm.load(S, right, 8, false);
            self.asm.load(D, right.plus(8), 8, false);
            const isEquality = operator == Tok.EqualEqual || operator == Tok.BangEqual;
            self.asm.compareWide(A, B, S, D, isEquality);
            const order = operator == Tok.Less || operator == Tok.Greater ? Tok.Less : Tok.GreaterEqual;
            self.decide(body, i.dest, conditionOf(isEquality ? operator : order, shape.isSigned));
            return;
        }
        if (shape.form == Form.Memory) { self.refuse("a comparison of values in memory"); return; }
        const (left, right) = (self.integer(body, i.a, A), self.integer(body, i.b, B));
        self.asm.compare(left, right);
        self.decide(body, i.dest, conditionOf(operator, shape.isSigned));
    }

    // Numbers with 128 bits

    private function wide(
        self: &mut Writer, operation: WideOperation, out: Address, left: Address, right: Address, isSigned: bool, node: u32,
    ): void {
        // In this order, no address changes before its use.
        self.asm.addressOf(1, out);
        self.asm.addressOf(2, left);
        self.asm.addressOf(3, right);
        self.asm.constant(0, operation as u64 | (isSigned ? SIGNED : 0));
        self.callHelper(Helper.Wide);
        if (node == 0) { return; }
        if (operation == WideOperation.Divide || operation == WideOperation.Remainder) {
            self.asm.compareShort(self.roles.result, 2);
            self.failIf(Condition.Equal, "division by zero", node);
        }
        self.asm.compareShort(self.roles.result, 0);
        self.failIf(Condition.NotEqual, "integer overflow", node);
    }

    private function wideBinary(self: &mut Writer, body: &Body, i: Instruction, operator: Tok, shape: Shape): void {
        const left = self.operandAddress(body, i.a, C);
        const holder = self.temporary(16);
        if (operator == Tok.LessLess || operator == Tok.GreaterGreater) {
            let count = E;
            if (self.shape(body.operand(i.b).type).form == Form.Wide) {
                const place = self.operandAddress(body, i.b, E);
                self.asm.load(E, place, 8, false);
            } else {
                count = self.integer(body, i.b, E);
            }
            self.asm.addressOf(1, left);
            self.asm.move(2, count);
            self.asm.addressOf(0, holder);
            self.asm.constant(3, (operator == Tok.LessLess ? 1 as u64 : 0) | (shape.isSigned ? SIGNED : 0));
            self.callHelper(Helper.WideShift);
            self.asm.compareShort(self.roles.result, 0);
            self.failIf(Condition.NotEqual, "shift count out of range", i.node);
            self.keepFrom(body, i.dest, holder);
            return;
        }
        const right = self.operandAddress(body, i.b, E);
        if (operator == Tok.Amp || operator == Tok.Pipe || operator == Tok.Caret) {
            for (const k of 0..2) {
                self.asm.load(A, left.plus(k * 8), 8, false);
                self.asm.load(B, right.plus(k * 8), 8, false);
                self.asm.compute(operationOf(operator, false), A, A, B);
                self.asm.store(A, holder.plus(k * 8), 8);
            }
        } else {
            const operation = match (operator) {
                Plus => WideOperation.Add,
                Minus => WideOperation.Subtract,
                Star => WideOperation.Multiply,
                Slash => WideOperation.Divide,
                _ => WideOperation.Remainder,
            };
            self.wide(operation, holder, left, right, shape.isSigned, i.node);
        }
        self.keepFrom(body, i.dest, holder);
    }

    // Casts

    private function cast(self: &mut Writer, body: &Body, i: Instruction, to: u32): void {
        const types = &self.compiler.types;
        const from = body.operand(i.a).type;
        const (source, result) = (self.shape(from), self.shape(to));
        const isInteger = types.isInteger(to);
        if (isInteger && types.isInteger(from)) { self.castInteger(body, i, source, result); return; }
        if (isInteger && source.form == Form.Float) { self.castFloat(body, i, from, to, result); return; }
        if (result.form == Form.Float) {
            if (source.form == Form.Float) {
                const value = self.float(body, i.a, V);
                if (from == to) { self.keepFloat(body, i.dest, value); return; }
                self.asm.convertFloat(V, value, to == F32);
                self.keepFloat(body, i.dest, V);
            } else if (source.form == Form.Wide) {
                const value = self.operandAddress(body, i.a, C);
                self.asm.addressOf(0, value);
                self.asm.constant(1, source.isSigned ? 1 : 0);
                self.callHelper(to == F32 ? Helper.WideToFloat : Helper.WideToDouble);
                self.keepFloat(body, i.dest, 0);
            } else {
                const value = self.integer(body, i.a, A);
                self.asm.floatFromInteger(V, value, source.isSigned, to == F32);
                self.keepFloat(body, i.dest, V);
            }
            return;
        }
        if (types.kind(to) == TypeKind.Function && types.kind(from) == TypeKind.Reference) {
            const pointer = self.integer(body, i.a, C);
            self.keepFrom(body, i.dest, at(pointer));
            return;
        }
        if (result.form == Form.Empty) { return; }
        if (result.form == Form.Integer && source.form == Form.Integer) {
            const value = self.integer(body, i.a, A);
            if (result.size < source.size) { self.asm.extend(A, value, result.size, result.isSigned); }
            self.keep(body, i.dest, result.size < source.size ? A : value);
            return;
        }
        if (types.kind(from) != types.kind(to) && source.size != result.size || types.kind(to) == TypeKind.Simd) {
            self.refuse("a cast between values in memory");
            return;
        }
        self.assignValue(body, i.dest, i.a);
    }

    private function castInteger(self: &mut Writer, body: &Body, i: Instruction, source: Shape, result: Shape): void {
        const message = "integer cast out of range";
        if (source.form == Form.Wide) {
            const from = self.operandAddress(body, i.a, C);
            self.asm.load(A, from, 8, false);
            self.asm.load(B, from.plus(8), 8, false);
            if (result.form == Form.Wide) {
                if (source.isSigned != result.isSigned) {
                    self.asm.compare(B, ZERO);
                    self.failIf(Condition.Less, message, i.node);
                }
                self.keepPair(body, i.dest, A, B);
                return;
            }
            const isSigned = source.isSigned && result.isSigned;
            if (isSigned) { self.asm.shiftRight(S, A, 63, true); }
            self.asm.compare(B, isSigned ? S : ZERO);
            self.failIf(Condition.NotEqual, message, i.node);
            self.narrow(A, isSigned, 8, result, i.node);
            self.keep(body, i.dest, A);
            return;
        }
        const value = self.integer(body, i.a, A);
        if (result.form == Form.Wide) {
            if (source.isSigned && !result.isSigned) {
                self.asm.compare(value, ZERO);
                self.failIf(Condition.Less, message, i.node);
            }
            if (source.isSigned) { self.asm.shiftRight(B, value, 63, true); }
            self.keepPair(body, i.dest, value, source.isSigned ? B : ZERO);
            return;
        }
        self.narrow(value, source.isSigned, source.size, result, i.node);
        self.keep(body, i.dest, value);
    }

    // Stop unless a number that fits `size` bytes also fits another type.
    private function narrow(self: &mut Writer, value: u32, isSigned: bool, size: usize, result: Shape, node: u32): void {
        const fits = isSigned == result.isSigned ? result.size >= size : !isSigned && result.size > size;
        if (fits || value == ZERO) { return; }
        if (isSigned && !result.isSigned && result.size >= size) {
            // Only the sign matters.
            self.asm.compare(value, ZERO);
            self.failIf(Condition.Less, "integer cast out of range", node);
        } else if (!isSigned && result.isSigned) {
            self.asm.shiftRight(S, value, result.size as u32 * 8 - 1, false);
            self.asm.compare(S, ZERO);
            self.failIf(Condition.NotEqual, "integer cast out of range", node);
        } else {
            self.asm.compareReduced(value, result.size, result.isSigned);
            self.failIf(Condition.NotEqual, "integer cast out of range", node);
        }
    }

    private function castFloat(self: &mut Writer, body: &Body, i: Instruction, from: u32, to: u32, result: Shape): void {
        const message = "float cast out of range";
        const given = self.float(body, i.a, V);
        let value = given;
        if (from == F32) {
            self.asm.convertFloat(V, given, false);
            value = V;
        }
        if (result.form == Form.Wide) {
            // The runtime replaces the float with the integer.
            const holder = self.temporary(16);
            self.asm.storeFloat(value, holder, 8);
            self.asm.addressOf(0, holder);
            self.asm.constant(1, result.isSigned ? 1 : 0);
            self.callHelper(Helper.WideFromDouble);
            self.asm.extend(A, self.roles.result, 1, false);
            const label = self.failure(message, i.node);
            self.asm.jumpIfZero(A, label);
            self.keepFrom(body, i.dest, holder);
            return;
        }
        // The bounds are exact powers of two, or the next whole number below.
        const bits = result.size as u32 * 8;
        let power = 1.0;
        for (const _ of 0..(result.isSigned ? bits - 1 : bits)) { power *= 2.0; }
        // Numbers with 64 bits have no float between the lowest one and the next.
        const isInclusive = result.isSigned && bits == 64;
        self.floatConstant(W, result.isSigned ? (isInclusive ? -power : -power - 1.0) : -1.0, false);
        const above = self.asm.compareFloats(isInclusive ? Condition.GreaterEqual : Condition.Greater, value, W, false);
        self.failIf(opposite(above), message, i.node);
        self.floatConstant(W, power, false);
        const below = self.asm.compareFloats(Condition.Less, value, W, false);
        self.failIf(opposite(below), message, i.node);
        self.asm.floatToInteger(A, value, result.isSigned);
        self.keep(body, i.dest, A);
    }

    // Intrinsics

    private function intrinsic(self: &mut Writer, body: &Body, i: Instruction, type: u32): void {
        const name = self.compiler.text(i.a);
        const inner = body.count(i.c) > 0 ? body.item(i.c, 0) : VOID;
        const shape = self.shape(inner);
        const arg = (n: u32): u32 => body.item(i.b, n);
        match (name) {
            "panic" => {
                const text = self.operandAddress(body, arg(0), S);
                self.asm.load(0, text, 8, false);
                self.asm.load(1, text.plus(8), 8, false);
                self.location(2, i.node);
                self.callHelper(Helper.Panic);
            },
            "forget" | "requireStatic" | "requireApart" => {},
            "sizeOf" | "alignOf" => {
                self.asm.constant(A, name == "sizeOf" ? shape.size as u64 : shape.align as u64);
                self.keep(body, i.dest, A);
            },
            "minValue" | "maxValue" => { self.limit(body, i, inner, shape, name == "maxValue"); },
            "pointerAdd" => {
                const size = self.layouts.size(self.compiler.types.argument(type, 0));
                const (base, count) = (self.integer(body, arg(0), A), self.integer(body, arg(1), B));
                self.asm.addScaled(A, base, count, size);
                self.keep(body, i.dest, A);
            },
            "volatileRead" => {
                const pointer = self.integer(body, arg(0), C);
                self.keepFrom(body, i.dest, at(pointer));
            },
            "volatileWrite" => {
                const pointer = self.integer(body, arg(0), C);
                self.storeOperand(body, arg(1), at(pointer));
            },
            "sliceFrom" | "mutSliceFrom" | "strFrom" => {
                const (pointer, length) = (self.integer(body, arg(0), A), self.integer(body, arg(1), B));
                self.keepPair(body, i.dest, pointer, length);
            },
            "bitCast" => {
                if (shape.size != self.layouts.size(type)) { self.refuse("bitCast needs types of one size"); return; }
                const holder = self.temporary(shape.size);
                self.storeOperand(body, arg(0), holder);
                self.keepFrom(body, i.dest, holder);
            },
            "truncate" => { self.truncate(body, i, type); },
            "wrappingAdd" | "wrappingSub" | "wrappingMul" => {
                if (shape.form == Form.Wide) {
                    const (left, right) = (self.operandAddress(body, arg(0), C), self.operandAddress(body, arg(1), E));
                    const holder = self.temporary(16);
                    const operation = match (name) {
                        "wrappingAdd" => WideOperation.WrappingAdd,
                        "wrappingSub" => WideOperation.WrappingSubtract,
                        _ => WideOperation.WrappingMultiply,
                    };
                    self.wide(operation, holder, left, right, false, 0);
                    self.keepFrom(body, i.dest, holder);
                    return;
                }
                const (left, right) = (self.integer(body, arg(0), A), self.integer(body, arg(1), B));
                const operation = match (name) { "wrappingAdd" => Operation.Add, "wrappingSub" => Operation.Subtract, _ => Operation.Multiply };
                const to = self.target(body, i.dest, A);
                self.asm.compute(operation, to, left, right);
                if (shape.size < 8) { self.asm.extend(to, to, shape.size, shape.isSigned); }
                self.keep(body, i.dest, to);
            },
            "multiplyHigh" => {
                const (left, right) = (self.integer(body, arg(0), A), self.integer(body, arg(1), B));
                self.asm.compute(Operation.MultiplyHigh, A, left, right);
                self.keep(body, i.dest, A);
            },
            "addOverflow" | "subOverflow" | "mulOverflow" => { self.overflow(body, i, name, shape); },
            "countOnes" | "leadingZeros" | "trailingZeros" => { self.count(body, i, name, shape); },
            _ if (name.startsWith("atomic")) => { self.atomic(body, i, name, shape); },
            _ if (name.startsWith("simd")) => { self.vector(body, i, name, type); },
            _ => { self.refuse(name); },
        }
    }

    private function limit(self: &mut Writer, body: &Body, i: Instruction, type: u32, shape: Shape, isMaximum: bool): void {
        if (shape.form == Form.Float) {
            // The sign is the highest bit.
            const bits: u64 = type == F32 ? 0x7F7FFFFF : 0x7FEFFFFFFFFFFFFF;
            const sign: u64 = type == F32 ? 0x80000000 : 0x8000000000000000;
            self.asm.constant(A, isMaximum ? bits : bits | sign);
            self.asm.floatFromBits(V, A, type == F32);
            self.keepFloat(body, i.dest, V);
            return;
        }
        const all: u64 = 0xFFFFFFFFFFFFFFFF;
        if (shape.form == Form.Wide) {
            const top: u64 = shape.isSigned ? 0x7FFFFFFFFFFFFFFF : all;
            self.asm.constant(A, isMaximum ? all : 0);
            self.asm.constant(B, isMaximum ? top : shape.isSigned ? top + 1 : 0);
            self.keepPair(body, i.dest, A, B);
            return;
        }
        const top = all >> (64 - shape.size as u64 * 8);
        const largest = shape.isSigned ? top >> 1 : top;
        self.asm.constant(A, isMaximum ? largest : shape.isSigned ? ~largest : 0);
        self.keep(body, i.dest, A);
    }

    private function truncate(self: &mut Writer, body: &Body, i: Instruction, type: u32): void {
        const id = body.item(i.b, 0);
        const (source, result) = (self.shape(body.operand(id).type), self.shape(type));
        if (source.form == Form.Wide) {
            const from = self.operandAddress(body, id, C);
            if (result.form == Form.Wide) { self.keepFrom(body, i.dest, from); return; }
            self.asm.load(A, from, 8, false);
            self.asm.extend(A, A, result.size, result.isSigned);
            self.keep(body, i.dest, A);
            return;
        }
        const value = self.integer(body, id, A);
        if (result.form == Form.Wide) {
            if (source.isSigned) { self.asm.shiftRight(B, value, 63, true); }
            self.keepPair(body, i.dest, value, source.isSigned ? B : ZERO);
            return;
        }
        self.asm.extend(A, value, result.size, result.isSigned);
        self.keep(body, i.dest, A);
    }

    // Store the wrapped result and tell whether it is wrong.
    private function overflow(self: &mut Writer, body: &Body, i: Instruction, name: str, shape: Shape): void {
        const (left, right, out) = (body.item(i.b, 0), body.item(i.b, 1), body.item(i.b, 2));
        if (shape.form == Form.Wide) {
            const (first, second) = (self.operandAddress(body, left, C), self.operandAddress(body, right, E));
            const pointer = self.integer(body, out, D);
            const operation = match (name) {
                "addOverflow" => WideOperation.Add,
                "subOverflow" => WideOperation.Subtract,
                _ => WideOperation.Multiply,
            };
            self.wide(operation, at(pointer), first, second, shape.isSigned, 0);
            self.asm.extend(A, self.roles.result, 4, false);
            self.keep(body, i.dest, A);
            return;
        }
        const (first, second) = (self.integer(body, left, A), self.integer(body, right, B));
        const pointer = self.integer(body, out, C);
        const operation = match (name) { "addOverflow" => Operation.Add, "subOverflow" => Operation.Subtract, _ => Operation.Multiply };
        const condition = self.asm.checked(operation, A, first, second, shape.size, shape.isSigned);
        self.asm.store(A, at(pointer), shape.size);
        self.decide(body, i.dest, condition);
    }

    private function count(self: &mut Writer, body: &Body, i: Instruction, name: str, shape: Shape): void {
        const id = body.item(i.b, 0);
        if (shape.form == Form.Wide) {
            const from = self.operandAddress(body, id, C);
            self.asm.addressOf(0, from);
            self.asm.constant(1, match (name) { "countOnes" => 0, "leadingZeros" => 1, _ => 2 });
            self.callHelper(Helper.WideCount);
            self.keep(body, i.dest, self.roles.result);
            return;
        }
        const value = self.integer(body, id, A);
        self.asm.extend(A, value, shape.size, false);
        const what = match (name) { "countOnes" => BitCount.Ones, "leadingZeros" => BitCount.Leading, _ => BitCount.Trailing };
        self.asm.countBits(what, A, A, shape.size);
        self.keep(body, i.dest, A);
    }

    private function atomic(self: &mut Writer, body: &Body, i: Instruction, name: str, shape: Shape): void {
        if (name == "atomicFence") { self.asm.fence(); return; }
        if (shape.form != Form.Integer) { self.refuse("an atomic value that is not a number"); return; }
        const operation = match (name) {
            "atomicLoad" => Atomic.Load,
            "atomicStore" => Atomic.Store,
            "atomicSwap" => Atomic.Swap,
            "atomicAdd" => Atomic.Add,
            "atomicSub" => Atomic.Subtract,
            "atomicAnd" => Atomic.And,
            "atomicOr" => Atomic.Or,
            _ => Atomic.CompareSwap,
        };
        const pointer = self.integer(body, body.item(i.b, 0), C);
        const value = operation == Atomic.Load ? ZERO : self.integer(body, body.item(i.b, 1), B);
        const other = operation == Atomic.CompareSwap ? self.integer(body, body.item(i.b, 2), E) : ZERO;
        self.asm.atomic(operation, pointer, value, other, shape.size, shape.isSigned);
        if (operation != Atomic.Store) { self.keep(body, i.dest, A); }
    }

    // Vectors, one lane after another.

    private function vectorNegate(self: &mut Writer, body: &Body, i: Instruction, type: u32): void {
        const lane = self.compiler.types.laneOf(type);
        const shape = self.shape(lane);
        const from = self.operandAddress(body, i.a, C);
        const to = self.spot(body, i.dest, S).address;
        for (const n of 0..self.compiler.types.get(type).data as usize) {
            if (shape.form == Form.Float) {
                self.asm.loadFloat(V, from.plus(n * shape.size), shape.size);
                self.asm.negateFloat(V, V, lane == F32);
                self.asm.storeFloat(V, to.plus(n * shape.size), shape.size);
            } else {
                self.asm.load(A, from.plus(n * shape.size), shape.size, false);
                if (i.kind == Tok.Tilde as u32) { self.asm.invert(A, A); } else { self.asm.compute(Operation.Subtract, A, ZERO, A); }
                self.asm.store(A, to.plus(n * shape.size), shape.size);
            }
        }
    }

    private function vectorBinary(self: &mut Writer, body: &Body, i: Instruction, operator: Tok, type: u32): void {
        const lane = self.compiler.types.laneOf(type);
        const shape = self.shape(lane);
        const (left, right) = (self.operandAddress(body, i.a, C), self.operandAddress(body, i.b, E));
        const to = self.spot(body, i.dest, S).address;
        for (const n of 0..self.compiler.types.get(type).data as usize) {
            const at = n * shape.size;
            if (shape.form == Form.Float) {
                self.asm.loadFloat(V, left.plus(at), shape.size);
                self.asm.loadFloat(W, right.plus(at), shape.size);
                self.asm.computeFloats(floatOperation(operator), V, V, W, lane == F32);
                self.asm.storeFloat(V, to.plus(at), shape.size);
                continue;
            }
            self.asm.load(A, left.plus(at), shape.size, shape.isSigned);
            self.asm.load(B, right.plus(at), shape.size, shape.isSigned);
            if (operator == Tok.Percent) { self.refuse("a remainder of vectors"); return; }
            if (operator == Tok.Slash) {
                self.asm.divide(A, A, B, shape.isSigned);
            } else {
                self.asm.compute(operationOf(operator, shape.isSigned), A, A, B);
            }
            self.asm.store(A, to.plus(at), shape.size);
        }
    }

    private function vector(self: &mut Writer, body: &Body, i: Instruction, name: str, type: u32): void {
        const lane = self.compiler.types.laneOf(type);
        const shape = self.shape(lane);
        const count = self.compiler.types.get(type).data as usize;
        if (name == "simdSplat") {
            const holder = self.temporary(shape.size);
            self.storeOperand(body, body.item(i.b, 0), holder);
            const to = self.spot(body, i.dest, D).address;
            self.asm.load(A, holder, shape.size, false);
            for (const n of 0..count) { self.asm.store(A, to.plus(n * shape.size), shape.size); }
            return;
        }
        const first = self.operandAddress(body, body.item(i.b, 0), C);
        const isShift = name.startsWith("simdShift");
        const total = body.count(i.b);
        if (isShift) { self.ownInteger(body, body.item(i.b, 1), B); }
        const second = total > 1 && !isShift ? self.operandAddress(body, body.item(i.b, 1), E) : first;
        const third = total > 2 ? self.operandAddress(body, body.item(i.b, 2), D) : first;
        const to = self.spot(body, i.dest, S).address;
        const isComparison = name == "simdEqual" || name == "simdLess" || name == "simdAtMost";
        for (const n of 0..count) {
            const at = n * shape.size;
            if (isComparison) {
                const relation = match (name) { "simdEqual" => Tok.EqualEqual, "simdLess" => Tok.Less, _ => Tok.LessEqual };
                let condition = conditionOf(relation, shape.isSigned);
                if (shape.form == Form.Float) {
                    self.asm.loadFloat(V, first.plus(at), shape.size);
                    self.asm.loadFloat(W, second.plus(at), shape.size);
                    condition = self.asm.compareFloats(conditionOf(relation, true), V, W, lane == F32);
                } else {
                    self.asm.load(A, first.plus(at), shape.size, shape.isSigned);
                    self.asm.load(B, second.plus(at), shape.size, shape.isSigned);
                    self.asm.compare(A, B);
                }
                self.asm.set(A, condition);
                self.asm.compute(Operation.Subtract, A, ZERO, A);
                self.asm.store(A, to.plus(at), shape.size);
                continue;
            }
            self.asm.load(A, first.plus(at), shape.size, shape.isSigned);
            if (total > 1 && !isShift) { self.asm.load(B, second.plus(at), shape.size, false); }
            match (name) {
                "simdAnd" => { self.asm.compute(Operation.And, A, A, B); },
                "simdOr" => { self.asm.compute(Operation.Or, A, A, B); },
                "simdNot" => { self.asm.invert(A, A); },
                "simdSelect" => {
                    // Bits of the third one where the mask has none.
                    self.asm.load(16, third.plus(at), shape.size, false);
                    self.asm.compute(Operation.Xor, B, B, 16);
                    self.asm.compute(Operation.And, B, B, A);
                    self.asm.compute(Operation.Xor, A, B, 16);
                },
                "simdShiftLeft" => { self.asm.compute(Operation.ShiftLeft, A, A, B); },
                "simdShiftRight" => { self.asm.compute(shape.isSigned ? Operation.ShiftRight : Operation.ShiftRightUnsigned, A, A, B); },
                _ => { self.refuse(name); return; },
            }
            self.asm.store(A, to.plus(at), shape.size);
        }
    }
}

export function conditionOf(operator: Tok, isSigned: bool): Condition {
    return match (operator) {
        EqualEqual => Condition.Equal,
        BangEqual => Condition.NotEqual,
        Less => isSigned ? Condition.Less : Condition.Below,
        LessEqual => isSigned ? Condition.LessEqual : Condition.BelowEqual,
        Greater => isSigned ? Condition.Greater : Condition.Above,
        _ => isSigned ? Condition.GreaterEqual : Condition.AboveEqual,
    };
}

export function operationOf(operator: Tok, isSigned: bool): Operation {
    return match (operator) {
        Plus => Operation.Add,
        Minus => Operation.Subtract,
        Star => Operation.Multiply,
        Amp => Operation.And,
        Pipe => Operation.Or,
        Caret => Operation.Xor,
        LessLess => Operation.ShiftLeft,
        _ => isSigned ? Operation.ShiftRight : Operation.ShiftRightUnsigned,
    };
}

export function floatOperation(operator: Tok): FloatOperation {
    return match (operator) {
        Plus => FloatOperation.Add,
        Minus => FloatOperation.Subtract,
        Star => FloatOperation.Multiply,
        _ => FloatOperation.Divide,
    };
}
