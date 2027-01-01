// Translates MIR to the graphs of the optimizer. Every variable starts in a
// slot, and `promote.dm` takes out those that need no address.
//
// What this file does not know yet makes the simpler translation of
// `native.dm` write the function. Both follow the rules of C for calls.
import { Kind, UNION, VARIADIC } from "./ast.dm";
import { operatorOf } from "./cgen.dm";
import { Compiler, InstanceKind } from "./compiler.dm";
import { Do, End, FLOATS, Graph, NOTHING, onStack, Type, Value } from "./graph.dm";
import { Tok } from "./lexer.dm";
import { Atomic, BitCount, Condition, FloatOperation, LaneWork, Operation, Platform, Roles } from "./machine.dm";
import { Body, Instruction, Op, OperandKind, Place, Projection } from "./mir.dm";
import {
    Argument, Assignment, BlockLayout, blockLayout, conditionOf, Convention, conventionOf, floatOperation, Form, FrameLayout, frameLayout, Helper, Layouts,
    operationOf, Passing, POINTER, Shape, Signature, SIGNED, SLOTS, WideOperation,
} from "./native.dm";
import { BOOL, F32, STR, TypeKind, U128, VOID } from "./types.dm";
import { Symbol, symbolKey } from "./units.dm";
import { findWaiting, Waiting } from "./waiting.dm";
import { bitCast, truncate } from "std/core/intrinsics";
import { replace } from "std/memory";

// A place in memory: the value with an address, and a distance from it. Values
// without a size are nowhere.
struct Spot {
    base: u32;
    offset: usize;

    function plus(self: Spot, distance: usize): Spot { return Spot { base: self.base, offset: self.offset + distance }; }
}

// A closure that owns something, for the function that destroys it. Offsets
// that are zero stand for parts that it does not have.
struct Created {
    instance: u32;
    layout: BlockLayout;
    drops: Vector<(usize, u32)>;
    state: usize;
    taken: usize;
}

// Bytes of a local that are copied whenever an async function waits.
const MOST_COPIED: usize = 16;
// Texts of the program up to this length are compared without a call.
const LONGEST_TEXT: usize = 32;

const MINIMUM: u64 = 0x8000000000000000;
const ALL: u64 = 0xFFFFFFFFFFFFFFFF;

export struct Translator {
    private compiler: &Compiler;
    private layouts: &Layouts;
    private convention: Convention;
    private roles: Roles;
    private graph: Graph;
    private block: u32;
    // Where the locals are.
    private homes: Vector<Spot>;
    private labels: Vector<u32>;
    // Flags for locals that own a value, and for parts that moved away.
    private flags: Vector<Spot>;
    private moved: Vector<u32>;
    private movedFlags: Vector<Spot>;
    private borrowed: Vector<bool>;
    private signature: Signature;
    private environment: u32;
    // For async functions: what they keep on the heap, what they need after
    // each place where they wait, and the blocks that continue there.
    private frame: u32;
    private frameLayout: FrameLayout;
    private waiting: Waiting;
    private resumes: Vector<u32>;
    // Where the caller wants the result.
    private giving: u32;
    private suspends: usize;
    private created: Vector<Created>;
    // The text with the place of the call, when the caller passes it.
    private caller: u32;
    private node: u32;
    // Why this function needs the other translation.
    problem: String;

    function new(compiler: &Compiler, layouts: &Layouts, platform: Platform, roles: Roles): Translator {
        return Translator {
            compiler: compiler, layouts: layouts, convention: conventionOf(platform), roles: roles, graph: Graph.new(), block: 0, homes: Vector.new(),
            labels: Vector.new(), flags: Vector.new(), moved: Vector.new(), movedFlags: Vector.new(), borrowed: Vector.new(),
            signature: Signature { isClosure: false, isTracked: false }, environment: 0, caller: 0, node: 0, problem: String.new(), frame: 0,
            frameLayout: FrameLayout { size: 0, align: 0, locals: Vector.new(), flags: 0, moved: 0, state: 0 }, waiting: Waiting { isFixed: Vector.new(), needed: Vector.new() },
            resumes: Vector.new(), giving: 0, suspends: 0, created: Vector.new(),
        };
    }

    private function refuse(self: &mut Translator, what: str): void { if (self.problem.isEmpty()) { self.problem = what.toString(); } }

    private function shape(self: &Translator, type: u32): Shape { return self.layouts.of(type); }

    private function reset(self: &mut Translator, signature: Signature): void {
        self.graph = Graph.new();
        self.block = 0;
        self.signature = signature;
        self.problem = String.new();
        self.caller = 0;
        self.environment = 0;
        self.frame = 0;
        self.giving = 0;
        for (const list of [&mut self.labels, &mut self.moved, &mut self.resumes]) { list.clear(); }
        for (const list of [&mut self.flags, &mut self.movedFlags]) { list.clear(); }
        self.homes.clear();
        self.borrowed.clear();
    }

    // Values

    private function put(self: &mut Translator, value: Value): u32 {
        let own = value;
        own.node = self.node;
        return self.graph.append(self.block, own);
    }

    private function constant(self: &mut Translator, type: Type, value: u64): u32 {
        return self.put(Value { ...NOTHING, op: Do.Constant, type: type, number: type == Type.Short ? value & 0xFFFFFFFF : value });
    }

    private function long(self: &mut Translator, value: u64): u32 { return self.constant(Type.Long, value); }

    private function compute(self: &mut Translator, op: Do, type: Type, a: u32, b: u32): u32 {
        return self.put(Value { ...NOTHING, op: op, type: type, a: a, b: b });
    }

    private function compare(self: &mut Translator, condition: Condition, size: usize, a: u32, b: u32): u32 {
        return self.put(Value { ...NOTHING, op: Do.Compare, type: Type.Short, kind: condition as u8, size: size.max(4) as u8, a: a, b: b });
    }

    private function extend(self: &mut Translator, type: Type, value: u32, size: usize, isSigned: bool): u32 {
        return self.put(Value { ...NOTHING, op: Do.Extend, type: type, size: size as u8, isSigned: isSigned, a: value });
    }

    private function symbol(self: &mut Translator, key: u64, isForeign: bool): u32 {
        return self.put(Value { ...NOTHING, op: Do.Address, type: Type.Long, number: key, kind: isForeign ? 1 : 0 });
    }

    private function room(self: &mut Translator, size: usize, align: usize): Spot {
        const slot = self.graph.addSlot(size, align.max(1));
        return Spot { base: self.graph.append(0, Value { ...NOTHING, op: Do.Slot, type: Type.Long, a: slot }), offset: 0 };
    }

    private function temporary(self: &mut Translator, type: u32): Spot {
        const shape = self.shape(type);
        const spot = self.room(shape.size, shape.align);
        const slot = self.graph.slots.length - 1;
        if (self.compiler.types.kind(type) == TypeKind.Simd && shape.size % 16 == 0) { self.graph.slots[slot].hasVectors = true; }
        return spot;
    }

    private function address(self: &mut Translator, spot: Spot): u32 {
        if (spot.offset == 0) { return spot.base; }
        const distance = self.long(spot.offset as u64);
        return self.compute(Do.Add, Type.Long, spot.base, distance);
    }

    // Memory

    private function loadAs(self: &mut Translator, spot: Spot, type: Type, size: usize, isSigned: bool): u32 {
        return self.put(Value { ...NOTHING, op: Do.Load, type: type, size: size as u8, isSigned: isSigned, a: spot.base, number: spot.offset as u64 });
    }

    private function loadLong(self: &mut Translator, spot: Spot): u32 { return self.loadAs(spot, Type.Long, 8, false); }

    private function storeAs(self: &mut Translator, spot: Spot, value: u32, size: usize): void {
        self.put(Value { ...NOTHING, op: Do.Store, size: size as u8, a: spot.base, b: value, number: spot.offset as u64 });
    }

    private function copy(self: &mut Translator, to: Spot, from: Spot, size: usize): void {
        if (size == 0 || to.base == 0 || from.base == 0) { return; }
        const (target, source) = (self.address(to), self.address(from));
        self.put(Value { ...NOTHING, op: Do.Copy, a: target, b: source, number: size as u64 });
    }

    private function clear(self: &mut Translator, to: Spot, size: usize): void {
        if (size == 0 || to.base == 0) { return; }
        const target = self.address(to);
        self.put(Value { ...NOTHING, op: Do.Clear, a: target, number: size as u64 });
    }

    // The parts of a word that is not complete.
    private function partsOfWord(size: usize): []usize {
        return match (size) { 1 => [1], 2 => [2], 3 => [2, 1], 4 => [4], 5 => [4, 1], 6 => [4, 2], 7 => [4, 2, 1], _ => [8] };
    }

    // Load up to eight bytes of a larger value, without what is behind it.
    private function loadWord(self: &mut Translator, spot: Spot, size: usize): u32 {
        let (value, at) = (0 as u32, 0 as usize);
        for (const part of Translator.partsOfWord(size)) {
            let next = self.loadAs(spot.plus(at), Type.Long, *part, false);
            if (at > 0) {
                const distance = self.long(at as u64 * 8);
                next = self.compute(Do.ShiftLeft, Type.Long, next, distance);
                next = self.compute(Do.Or, Type.Long, value, next);
            }
            value = next;
            at += *part;
        }
        return value;
    }

    private function storeWord(self: &mut Translator, spot: Spot, value: u32, size: usize): void {
        let at: usize = 0;
        for (const part of Translator.partsOfWord(size)) {
            let piece = value;
            if (at > 0) {
                const distance = self.long(at as u64 * 8);
                piece = self.compute(Do.ShiftRightUnsigned, Type.Long, value, distance);
            }
            self.storeAs(spot.plus(at), piece, *part);
            at += *part;
        }
    }

    // Blocks

    private function branch(self: &mut Translator, test: u32): u32 {
        const (yes, no) = (self.graph.addBlock(), self.graph.addBlock());
        self.graph.branch(self.block, test, yes, no);
        self.block = yes;
        return no;
    }

    private function continueAt(self: &mut Translator, block: u32): void {
        if (self.graph.blocks[self.block].end == End.None) { self.graph.jump(self.block, block); }
        self.block = block;
    }

    private function message(self: &mut Translator, text: str): u64 { return self.graph.message(text); }

    private function trapIf(self: &mut Translator, test: u32, text: str): void {
        const number = self.message(text);
        self.put(Value { ...NOTHING, op: Do.TrapIf, a: test, c: self.caller, number: number });
    }

    private function trapIfCompared(self: &mut Translator, condition: Condition, size: usize, a: u32, b: u32, text: str): void {
        const test = self.compare(condition, size, a, b);
        self.trapIf(test, text);
    }

    private function stop(self: &mut Translator): void {
        self.graph.blocks[self.block].end = End.Stop;
        self.block = self.graph.addBlock();
    }

    private function location(self: &mut Translator): u32 {
        if (self.caller != 0) { return self.caller; }
        return self.put(Value { ...NOTHING, op: Do.Written, type: Type.Long, number: self.node as u64 });
    }

    // Calls of functions that the compiler knows

    private function callKey(self: &mut Translator, key: u64, arguments: []u32): u32 {
        let list = Vector<u32>.new();
        for (const n of 0..arguments.length) { list.push(n as u32); list.push(arguments[n]); }
        const id = self.graph.addList(list);
        return self.put(Value { ...NOTHING, op: Do.Call, number: key, list: id });
    }

    private function callHelper(self: &mut Translator, helper: Helper, arguments: []u32): u32 {
        return self.callKey(symbolKey(Symbol.Helper, helper as u32), arguments);
    }

    private function resultOf(self: &mut Translator, call: u32, location: u32, type: Type): u32 {
        return self.put(Value { ...NOTHING, op: Do.Result, type: type, a: call, number: location as u64 });
    }

    private function shortResult(self: &mut Translator, call: u32): u32 { return self.resultOf(call, self.roles.result, Type.Short); }

    // Places

    private function spot(self: &mut Translator, body: &Body, id: u32): Spot {
        const place = body.place(id);
        let spot = Spot { base: 0, offset: 0 };
        let type = place.type;
        if (place.isGlobal) {
            type = self.compiler.instances[place.local].result;
            spot.base = self.symbol(symbolKey(Symbol.Global, place.local), self.compiler.isForeignGlobal(place.local));
        } else {
            type = body.locals[place.local].type;
            spot = self.homes[place.local];
        }
        for (const i of 0..place.count) {
            const step = body.step(place, i);
            const kind = self.compiler.types.kind(type);
            match (step.kind) {
                Capture => {
                    spot = Spot { base: self.environment, offset: step.index as usize * 8 };
                    spot = Spot { base: self.loadLong(spot), offset: 0 };
                },
                Dereference => {
                    if (self.compiler.types.kind(step.type) != TypeKind.Dyn) { spot = Spot { base: self.loadLong(spot), offset: 0 }; }
                },
                Field => {
                    const isPair = kind == TypeKind.Slice || kind == TypeKind.Str;
                    spot.offset += isPair ? step.index as usize * 8 : self.layouts.part(self.compiler, type, 0, step.index);
                },
                Payload => { spot.offset += self.layouts.part(self.compiler, type, step.variant, step.index); },
                Index => {
                    if (kind != TypeKind.Array) { spot = Spot { base: self.loadLong(spot), offset: 0 }; }
                    const size = self.layouts.size(step.type);
                    const operand = body.operand(step.index);
                    if (operand.kind == OperandKind.Integer && operand.value < 65536) {
                        spot.offset += operand.value as usize * size;
                    } else {
                        const index = self.wideInteger(body, step.index);
                        const base = self.address(spot);
                        spot = Spot { base: self.scaled(base, index, size), offset: 0 };
                    }
                },
            }
            type = step.type;
        }
        return spot;
    }

    // base + index * size
    private function scaled(self: &mut Translator, base: u32, index: u32, size: usize): u32 {
        const factor = self.long(size as u64);
        const distance = self.compute(Do.Multiply, Type.Long, index, factor);
        return self.compute(Do.Add, Type.Long, base, distance);
    }

    // Operands

    private function classOf(self: &Translator, type: u32): Type {
        const shape = self.shape(type);
        if (shape.form == Form.Float) { return shape.size == 4 ? Type.Single : Type.Double; }
        return shape.size == 8 ? Type.Long : Type.Short;
    }

    private function isPlace(body: &Body, id: u32): bool {
        const kind = body.operand(id).kind;
        return kind == OperandKind.Copy || kind == OperandKind.Move;
    }

    // A number or a pointer.
    private function scalar(self: &mut Translator, body: &Body, id: u32): u32 {
        const operand = body.operand(id);
        const shape = self.shape(operand.type);
        const type = self.classOf(operand.type);
        match (operand.kind) {
            Copy | Move => {
                const spot = self.spot(body, operand.value as u32);
                if (shape.size == 0 || spot.base == 0) { return self.constant(Type.Short, 0); }
                return self.loadAs(spot, type, shape.size, shape.isSigned);
            },
            CText => { return self.put(Value { ...NOTHING, op: Do.Text, type: Type.Long, a: operand.value as u32 }); },
            Integer => {
                if (shape.size >= 8 || shape.size == 0) { return self.constant(type, operand.value); }
                const shift = 64 - shape.size as u64 * 8;
                const high = operand.value << shift;
                return self.constant(type, shape.isSigned ? truncate<u64, i64>(truncate<i64, u64>(high) >> shift as i64) : high >> shift);
            },
            Float => {
                const value = self.compiler.text(operand.value as u32).parseF64() ?? 0.0;
                return self.floatConstant(value, type);
            },
            _ => { return shape.form == Form.Float ? self.floatConstant(0.0, type) : self.constant(type, 0); },
        }
    }

    private function floatConstant(self: &mut Translator, value: f64, type: Type): u32 {
        const bits = type == Type.Single ? unsafe { bitCast<f32, u32>(value as f32) } as u64 : unsafe { bitCast<f64, u64>(value) };
        return self.put(Value { ...NOTHING, op: Do.Float, type: type, number: bits });
    }

    // An integer with all 64 bits.
    private function wideInteger(self: &mut Translator, body: &Body, id: u32): u32 {
        const shape = self.shape(body.operand(id).type);
        const value = self.scalar(body, id);
        return self.widened(value, shape);
    }

    private function widened(self: &mut Translator, value: u32, shape: Shape): u32 {
        return shape.size == 8 ? value : self.extend(Type.Long, value, shape.size.max(4), shape.isSigned);
    }

    private function narrowed(self: &mut Translator, value: u32, shape: Shape): u32 {
        return shape.size < 8 ? value : self.put(Value { ...NOTHING, op: Do.Narrow, type: Type.Short, a: value });
    }

    private function storeOperand(self: &mut Translator, body: &Body, id: u32, to: Spot): void {
        const operand = body.operand(id);
        const shape = self.shape(operand.type);
        if (shape.size == 0 || to.base == 0) { return; }
        match (operand.kind) {
            Copy | Move if (shape.form == Form.Memory || shape.form == Form.Wide) => {
                const from = self.spot(body, operand.value as u32);
                self.copy(to, from, shape.size);
            },
            Text => {
                const text = self.put(Value { ...NOTHING, op: Do.Text, type: Type.Long, a: operand.value as u32 });
                self.storeAs(to, text, 8);
                const length = self.long(self.compiler.text(operand.value as u32).length as u64);
                self.storeAs(to.plus(8), length, 8);
            },
            Zero if (shape.form != Form.Integer) => { self.clear(to, shape.size); },
            Integer if (shape.form == Form.Wide) => {
                const low = self.long(operand.value);
                self.storeAs(to, low, 8);
                const isNegative = operand.type != U128 && operand.value >> 63 == 1;
                const high = self.long(isNegative ? ALL : 0);
                self.storeAs(to.plus(8), high, 8);
            },
            _ => {
                const value = self.scalar(body, id);
                self.storeAs(to, value, shape.size);
            },
        }
    }

    // Where an operand is in memory, which may be a copy.
    private function operandSpot(self: &mut Translator, body: &Body, id: u32): Spot {
        if (Translator.isPlace(body, id)) {
            const spot = self.spot(body, body.operand(id).value as u32);
            if (spot.base != 0) { return spot; }
        }
        const holder = self.temporary(body.operand(id).type);
        self.storeOperand(body, id, holder);
        return holder;
    }

    private function keep(self: &mut Translator, body: &Body, dest: u32, value: u32): void {
        if (dest == 0) { return; }
        const size = self.layouts.size(body.place(dest).type);
        const spot = self.spot(body, dest);
        if (size != 0 && spot.base != 0) { self.storeAs(spot, value, size); }
    }

    private function keepFrom(self: &mut Translator, body: &Body, dest: u32, from: Spot): void {
        if (dest == 0) { return; }
        const spot = self.spot(body, dest);
        self.copy(spot, from, self.layouts.size(body.place(dest).type));
    }

    private function keepPair(self: &mut Translator, body: &Body, dest: u32, first: u32, second: u32): void {
        if (dest == 0) { return; }
        const spot = self.spot(body, dest);
        if (spot.base == 0) { return; }
        self.storeAs(spot, first, 8);
        self.storeAs(spot.plus(8), second, 8);
    }

    // Whether an instruction can write to a place while it still reads its
    // operands or runs a function.
    private function isSeparate(self: &Translator, body: &Body, dest: u32, list: u32): bool {
        const place = body.place(dest);
        if (place.isGlobal || !body.isOwned(place) || self.borrowed[place.local]) { return false; }
        for (const i of 0..body.count(list)) {
            const operand = body.operand(body.item(list, i));
            if (operand.kind != OperandKind.Copy && operand.kind != OperandKind.Move) { continue; }
            const other = body.place(operand.value as u32);
            if (!other.isGlobal && other.local == place.local) { return false; }
            for (const n of 0..other.count) {
                const step = body.step(other, n);
                if (step.kind != Projection.Index || !Translator.isPlace(body, step.index)) { continue; }
                if (body.place(body.operand(step.index).value as u32).local == place.local) { return false; }
            }
        }
        return true;
    }

    // Functions

    function translate(self: &mut Translator, body: &Body, signature: Signature): Graph | null {
        self.reset(signature);
        self.created.clear();
        self.node = body.code.isEmpty() ? 0 : body.code[0].node;
        for (const _ of 0..body.labels.length) { const block = self.graph.addBlock(); self.labels.push(block); }
        self.survey(body);
        if (body.resumable) {
            self.frameLayout = frameLayout(self.layouts, body);
            self.waiting = findWaiting(body, &self.borrowed, &body.locals.iterate().map((local) => self.layouts.size(local.type) > MOST_COPIED).collect());
        }
        self.receive(body);
        if (body.resumable) { self.resume(body); }
        for (const i of &body.code) {
            self.node = i.node;
            self.instruction(body, *i);
            if (!self.problem.isEmpty()) { return null; }
        }
        if (self.graph.blocks[self.block].end == End.None) { self.giveBack(body); }
        // Nobody continues behind a function that never returns.
        for (const block of self.graph.blocks.iterateMut()) { if (block.end == End.None) { block.end = End.Stop; } }
        self.graph.connect();
        return Some(replace(&mut self.graph, Graph.new()));
    }

    // The functions that destroy what the last one creates and keeps.
    function destructors(self: &mut Translator, body: &Body, instance: u32): Vector<(u64, Graph)> {
        let out = Vector<(u64, Graph)>.new();
        while (self.created.pop() is Some(item)) {
            out.push((symbolKey(Symbol.Block, item.instance), self.blockDestructor(item.instance, &item.layout, &item.drops, item.state, item.taken)));
        }
        if (body.resumable) { out.push((symbolKey(Symbol.Frame, instance), self.frameDestructor(body))); }
        return out;
    }

    private function survey(self: &mut Translator, body: &Body): void {
        self.borrowed.resize(body.locals.length, false);
        for (const i of &body.code) {
            if (i.op != Op.Borrow) { continue; }
            const place = body.place(i.a);
            const isInside = (0..place.count).every((n) => {
                const kind = body.step(place, n).kind;
                return kind != Projection.Dereference && kind != Projection.Capture;
            });
            if (!place.isGlobal && isInside) { self.borrowed[place.local] = true; }
        }
        for (const operand of &body.operands) {
            if (operand.kind != OperandKind.Move) { continue; }
            const id = operand.value as u32;
            const place = body.place(id);
            if (place.count == 0 || !body.isOwned(place) || !self.compiler.shapes.needsDrop(place.type)) { continue; }
            if (self.movedIndex(body, place) == self.moved.length) { self.moved.push(id); }
        }
    }

    private function parameter(self: &mut Translator, location: u32, type: Type): u32 {
        return self.graph.append(0, Value { ...NOTHING, op: Do.Parameter, type: type, number: location as u64, node: self.node });
    }

    // Processors without a register for the address of the result take it as
    // the first argument.
    private function hiddenArguments(self: &Translator, result: Shape): u32 { return self.roles.isX64 && result.passing == Passing.Indirect ? 1 : 0; }

    private function receive(self: &mut Translator, body: &Body): void {
        const result = self.shape(body.result);
        const hidden = self.hiddenArguments(result);
        if (self.signature.isClosure) { self.environment = self.parameter(hidden, Type.Long); }
        if (body.resumable) {
            const before = self.long(ALL - 7);
            const place = self.compute(Do.Add, Type.Long, self.environment, before);
            self.frame = self.loadLong(Spot { base: place, offset: 0 });
        }
        for (const n of 0..body.locals.length) {
            const shape = self.shape(body.locals[n].type);
            const isLent = n > 0 && n <= body.parameters as usize && shape.passing == Passing.Indirect && self.convention != Convention.SystemV;
            if (shape.size == 0 || isLent) { self.homes.push(Spot { base: 0, offset: 0 }); continue; }
            if (n == 0 && shape.passing == Passing.Indirect) { self.giving = self.parameter(self.roles.indirect, Type.Long); }
            if (self.isKept(n)) { self.homes.push(Spot { base: self.frame, offset: self.frameLayout.locals[n] }); continue; }
            if (self.giving != 0 && n == 0) { self.homes.push(Spot { base: self.giving, offset: 0 }); continue; }
            const home = self.temporary(body.locals[n].type);
            self.homes.push(home);
        }
        let assignment = Assignment.new(self.convention, hidden + (self.signature.isClosure ? 1 : 0), false);
        for (const n of 1..body.parameters + 1) {
            const type = body.locals[n].type;
            const shape = self.shape(type);
            const argument = assignment.add(shape, false);
            if (argument.passing == Passing.Nothing) { continue; }
            if (argument.passing == Passing.Indirect) {
                const pointer = self.parameter(argument.inStack ? onStack(argument.offset, 8) : argument.register, Type.Long);
                self.homes[n] = Spot { base: pointer, offset: 0 };
                continue;
            }
            const home = self.homes[n];
            if (shape.form == Form.Integer || shape.form == Form.Float) {
                const register = argument.register + (shape.form == Form.Float ? FLOATS : 0);
                let value = self.parameter(argument.inStack ? onStack(argument.offset, shape.size) : register, self.classOf(type));
                if (shape.form == Form.Integer && shape.size < 4) { value = self.extend(Type.Short, value, shape.size, shape.isSigned); }
                self.storeAs(home, value, shape.size);
                continue;
            }
            for (const part of self.parts(shape, argument).intoIterator()) {
                const value = self.parameter(part.location, part.type);
                if (part.type == Type.Long) { self.storeWord(home.plus(part.offset), value, part.size); } else { self.storeAs(home.plus(part.offset), value, part.size); }
            }
        }
        if (self.signature.isTracked) {
            const argument = assignment.add(POINTER, false);
            self.caller = self.parameter(argument.inStack ? onStack(argument.offset, 8) : argument.register, Type.Long);
        }
        if (body.taken > 0) {
            const zero = self.long(0);
            self.storeAs(Spot { base: self.environment, offset: body.taken as usize * 8 }, zero, 8);
        }
        for (const n of 0..body.locals.length) {
            if (!body.locals[n].needsDrop) { self.flags.push(Spot { base: 0, offset: 0 }); continue; }
            if (self.isKept(n)) { self.flags.push(Spot { base: self.frame, offset: self.frameLayout.flags + n }); continue; }
            const flag = self.flag();
            self.flags.push(flag);
        }
        for (const n of 0..self.moved.length) {
            if (self.isKept(body.place(self.moved[n]).local as usize)) { self.movedFlags.push(Spot { base: self.frame, offset: self.frameLayout.moved + n }); continue; }
            const flag = self.flag();
            self.movedFlags.push(flag);
        }
    }

    // Async functions

    // Whether a local keeps its place while the function waits.
    private function isKept(self: &Translator, local: usize): bool { return self.frame != 0 && self.waiting.isFixed[local]; }

    // Continue where the function stopped.
    private function resume(self: &mut Translator, body: &Body): void {
        const place = Spot { base: self.frame, offset: self.frameLayout.state };
        const state = self.loadAs(place, Type.Short, 4, false);
        for (const i of &body.code) {
            if (i.op != Op.Suspend) { continue; }
            const next = self.graph.addBlock();
            self.resumes.push(next);
            const number = self.constant(Type.Short, self.resumes.length as u64);
            const test = self.compare(Condition.Equal, 4, state, number);
            const other = self.graph.addBlock();
            self.graph.branch(self.block, test, next, other);
            self.block = other;
        }
        // Only a function that runs has something to destroy.
        const running = self.constant(Type.Short, 0xFFFFFFFF);
        self.storeAs(place, running, 4);
        self.suspends = 0;
    }

    private function suspend(self: &mut Translator, body: &Body): void {
        const needed = self.waiting.needed[self.suspends].clone();
        for (const local of &needed) { self.copy(Spot { base: self.frame, offset: self.frameLayout.locals[*local] }, self.homes[*local], self.layouts.size(body.locals[*local].type)); }
        self.suspends += 1;
        const number = self.constant(Type.Short, self.suspends as u64);
        self.storeAs(Spot { base: self.frame, offset: self.frameLayout.state }, number, 4);

        // Nothing is there yet.
        const shape = self.shape(body.result);
        let list = Vector<u32>.new();
        if (shape.passing == Passing.Indirect) {
            self.clear(Spot { base: self.giving, offset: 0 }, shape.size);
            if (self.roles.isX64) { list.push(self.roles.result); list.push(self.giving); }
        } else if (shape.form == Form.Integer || shape.form == Form.Float) {
            const type = self.classOf(body.result);
            list.push(shape.form == Form.Float ? FLOATS : self.roles.result);
            const nothing = shape.form == Form.Float ? self.floatConstant(0.0, type) : self.constant(type, 0);
            list.push(nothing);
        } else if (shape.size > 0) {
            for (const part of self.parts(shape, self.result(shape)).intoIterator()) {
                const nothing = part.type == Type.Long ? self.long(0) : self.floatConstant(0.0, part.type);
                list.push(part.location);
                list.push(nothing);
            }
        }
        self.leaveWith(list);

        self.block = self.resumes[self.suspends - 1];
        for (const local of &needed) { self.copy(self.homes[*local], Spot { base: self.frame, offset: self.frameLayout.locals[*local] }, self.layouts.size(body.locals[*local].type)); }
    }

    // Destroy what an async function holds that never finished.
    private function frameDestructor(self: &mut Translator, body: &Body): Graph {
        self.reset(Signature { isClosure: false, isTracked: false });
        self.survey(body);
        const layout = frameLayout(self.layouts, body);
        const frame = self.parameter(0, Type.Long);
        for (const n of 0..body.locals.length) {
            self.homes.push(Spot { base: frame, offset: layout.locals[n] });
            self.flags.push(Spot { base: frame, offset: layout.flags + n });
        }
        for (const n of 0..self.moved.length) { self.movedFlags.push(Spot { base: frame, offset: layout.moved + n }); }
        for (const n of (0..body.locals.length).reverse()) {
            if (!body.locals[n].needsDrop) { continue; }
            const isLive = self.loadFlag(self.flags[n]);
            const end = self.branch(isLive);
            const type = body.locals[n].type;
            self.destroy(body, Place { local: n as u32, isGlobal: false, type: type, first: 0, count: 0 }, 0, self.homes[n], type);
            self.continueAt(end);
        }
        return self.finish();
    }

    // Destroy a closure with everything that it owns.
    private function blockDestructor(self: &mut Translator, instance: u32, layout: &BlockLayout, drops: &Vector<(usize, u32)>, state: usize, taken: usize): Graph {
        self.reset(Signature { isClosure: false, isTracked: false });
        const block = Spot { base: self.parameter(0, Type.Long), offset: 0 };
        const end = self.graph.addBlock();
        if (state != 0) {
            const now = self.loadAs(block.plus(state), Type.Short, 4, false);
            const captures = self.branch(now);
            const frame = self.address(block.plus(layout.frame));
            self.callKey(symbolKey(Symbol.Frame, instance), [frame]);
            self.graph.jump(self.block, end);
            self.block = captures;
        } else if (taken != 0) {
            const now = self.loadLong(block.plus(taken));
            const zero = self.long(0);
            const test = self.compare(Condition.NotEqual, 8, now, zero);
            const gone = self.branch(test);
            self.graph.jump(gone, end);
        }
        for (const (offset, type) of drops) { self.destroyAt(block.plus(*offset), *type); }
        self.continueAt(end);
        const (size, align) = (self.long(layout.size as u64), self.long(layout.align as u64));
        self.callHelper(Helper.Release, [block.base, size, align]);
        return self.finish();
    }

    private function finish(self: &mut Translator): Graph {
        self.graph.blocks[self.block].end = End.Return;
        self.graph.connect();
        return replace(&mut self.graph, Graph.new());
    }

    // A variable that tells whether a value has to be destroyed.
    private function flag(self: &mut Translator): Spot {
        const flag = self.room(1, 1);
        const zero = self.constant(Type.Short, 0);
        self.storeAs(flag, zero, 1);
        return flag;
    }

    // How a value from memory is divided when a call passes it.
    private function parts(self: &Translator, shape: Shape, argument: Argument): Vector<Part> {
        let out = Vector<Part>.new();
        if (argument.passing == Passing.Floats && !argument.inStack) {
            for (const k of 0..shape.floats) {
                const type = match (shape.unit) { 4 => Type.Single, 8 => Type.Double, _ => Type.Vector };
                out.push(Part { location: FLOATS + argument.register + k, offset: k as usize * shape.unit, size: shape.unit, type: type });
            }
            return out;
        }
        let (general, vector) = (argument.register, argument.vector);
        for (let at: usize = 0; at < shape.size; at += 8) {
            const size = (shape.size - at).min(8);
            if (argument.inStack) { out.push(Part { location: onStack(argument.offset + at, 8), offset: at, size: size, type: Type.Long }); continue; }
            if ((shape.vectors >> (at / 8) as u32 & 1) != 0) {
                out.push(Part { location: FLOATS + vector, offset: at, size: size, type: size == 4 ? Type.Single : Type.Double });
                vector += 1;
            } else {
                out.push(Part { location: general, offset: at, size: size, type: Type.Long });
                general += 1;
            }
        }
        return out;
    }

    private function result(self: &Translator, shape: Shape): Argument {
        const isFloat = shape.passing == Passing.Floats;
        return Argument { passing: shape.passing, register: isFloat ? 0 : self.roles.result, vector: 0, inStack: false, offset: 0, isExtra: false };
    }

    private function giveBack(self: &mut Translator, body: &Body): void {
        const shape = self.shape(body.result);
        let list = Vector<u32>.new();
        const home = body.locals.isEmpty() ? Spot { base: 0, offset: 0 } : self.homes[0];
        if (shape.passing == Passing.Indirect) {
            const to = Spot { base: self.giving, offset: 0 };
            if (home.base != to.base) { self.copy(to, home, shape.size); }
            if (self.roles.isX64) { list.push(self.roles.result); list.push(to.base); }
        } else if (shape.form == Form.Integer || shape.form == Form.Float) {
            const value = self.loadAs(home, self.classOf(body.result), shape.size, shape.isSigned);
            list.push(shape.form == Form.Float ? FLOATS : self.roles.result);
            list.push(value);
        } else if (shape.size > 0) {
            for (const part of self.parts(shape, self.result(shape)).intoIterator()) {
                const value = self.loadPart(home, part);
                list.push(part.location);
                list.push(value);
            }
        }
        self.leaveWith(list);
    }

    private function leaveWith(self: &mut Translator, list: Vector<u32>): void {
        const id = self.graph.addList(list);
        const block = &mut self.graph.blocks[self.block];
        block.end = End.Return;
        block.list = id;
    }

    private function loadPart(self: &mut Translator, from: Spot, part: Part): u32 {
        return part.type == Type.Long ? self.loadWord(from.plus(part.offset), part.size) : self.loadAs(from.plus(part.offset), part.type, part.size, false);
    }

    // Calls

    private function resultShape(self: &Translator, body: &Body, i: Instruction): Shape {
        if (i.op != Op.Call || i.dest != 0) { return self.shape(body.place(i.dest).type); }
        const item = &self.compiler.instances[i.a];
        return self.shape(item.kind == InstanceKind.Global ? VOID : item.result);
    }

    // What C functions of this name do in one instruction.
    private function known(self: &Translator, instance: u32): Do {
        const item = &self.compiler.instances[instance];
        if (item.body != null || item.parameters.length != 1 || self.shape(item.result).form != Form.Float || self.shape(item.result).size != 8) { return Do.Nothing; }
        const isArm = !self.roles.isX64;
        return match (self.compiler.text(self.compiler.ast.get(item.node).a)) {
            "sqrt" => Do.Root,
            "fabs" => Do.Absolute,
            "floor" if (isArm) => Do.Floor,
            "ceil" if (isArm) => Do.Ceiling,
            "trunc" if (isArm) => Do.Truncate,
            "round" if (isArm) => Do.Round,
            _ => Do.Nothing,
        };
    }

    private function call(self: &mut Translator, body: &Body, i: Instruction): void {
        const count = body.count(i.b);
        const isFunction = i.op == Op.Call;
        if (isFunction) {
            const node = self.compiler.ast.get(self.compiler.instances[i.a].node);
            if (node.kind == Kind.Function && (self.compiler.ast.functionInfo(node).flags & VARIADIC) != 0) { self.refuse("a variable number of arguments"); return; }
            const known = self.known(i.a);
            if (known != Do.Nothing && count == 1) {
                const value = self.scalar(body, body.item(i.b, 0));
                const done = self.compute(known, Type.Double, value, 0);
                self.keep(body, i.dest, done);
                return;
            }
        }
        const isForeign = i.op == Op.CallValue && self.compiler.types.kind(body.operand(i.a).type) == TypeKind.ForeignFunction;
        const result = self.resultShape(body, i);
        const hidden = self.hiddenArguments(result);
        let assignment = Assignment.new(self.convention, hidden + (isFunction || isForeign ? 0 : 1), false);
        let list = Vector<u32>.new();
        for (const n of 0..count) {
            const id = body.item(i.b, n);
            const shape = self.shape(body.operand(id).type);
            const argument = assignment.add(shape, false);
            match (argument.passing) {
                Nothing => {},
                Indirect => {
                    let spot = Spot { base: 0, offset: 0 };
                    if (self.canLend(body, id, i.dest)) {
                        spot = self.spot(body, body.operand(id).value as u32);
                    } else {
                        spot = self.room(shape.size, shape.align);
                        self.storeOperand(body, id, spot);
                    }
                    list.push(argument.inStack ? onStack(argument.offset, 8) : argument.register);
                    const pointer = self.address(spot);
                    list.push(pointer);
                },
                _ if (shape.form == Form.Integer || shape.form == Form.Float) => {
                    const register = argument.register + (shape.form == Form.Float ? FLOATS : 0);
                    const size = self.convention == Convention.Apple || shape.form == Form.Float ? shape.size : 8 as usize;
                    list.push(argument.inStack ? onStack(argument.offset, size) : register);
                    const value = self.scalar(body, id);
                    list.push(value);
                },
                _ => {
                    const from = self.operandSpot(body, id);
                    for (const part of self.parts(shape, argument).intoIterator()) {
                        const value = self.loadPart(from, part);
                        list.push(part.location);
                        list.push(value);
                    }
                },
            }
        }
        if (isFunction && self.compiler.isTracked(i.a)) {
            const argument = assignment.add(POINTER, false);
            list.push(argument.inStack ? onStack(argument.offset, 8) : argument.register);
            const place = self.location();
            list.push(place);
        }

        let holder = Spot { base: 0, offset: 0 };
        let isDirect = false;
        if (result.passing == Passing.Indirect) {
            isDirect = i.dest != 0 && self.isSeparate(body, i.dest, i.b);
            holder = isDirect ? self.spot(body, i.dest) : self.room(result.size, result.align);
            const pointer = self.address(holder);
            list.push(self.roles.indirect);
            list.push(pointer);
        }
        let call = Value { ...NOTHING, op: Do.CallPointer };
        match (i.op) {
            Call => {
                call.op = Do.Call;
                call.number = symbolKey(Symbol.Function, i.a);
            },
            CallMethod => {
                const callee = self.operandSpot(body, i.a);
                const data = self.loadLong(callee);
                list.push(hidden);
                list.push(data);
                const table = self.loadLong(callee.plus(8));
                call.a = self.loadLong(Spot { base: table, offset: i.c as usize * 8 });
            },
            _ if (isForeign) => { call.a = self.scalar(body, i.a); },
            _ => {
                const callee = self.operandSpot(body, i.a);
                const environment = self.loadLong(callee.plus(8));
                list.push(hidden);
                list.push(environment);
                call.a = self.loadLong(callee);
            },
        }
        call.list = self.graph.addList(list);
        const id = self.put(call);
        if (i.dest != 0 && result.size > 0) {
            if (result.passing == Passing.Indirect) {
                if (!isDirect) { self.keepFrom(body, i.dest, holder); }
            } else if (result.form == Form.Integer || result.form == Form.Float) {
                let value = self.resultOf(id, result.form == Form.Float ? FLOATS : self.roles.result, self.classOf(body.place(i.dest).type));
                if (result.form == Form.Integer && result.size < 4) { value = self.extend(Type.Short, value, result.size, result.isSigned); }
                self.keep(body, i.dest, value);
            } else {
                let values = Vector<u32>.new();
                const parts = self.parts(result, self.result(result));
                for (const part of &parts) { const value = self.resultOf(id, part.location, part.type); values.push(value); }
                const spot = self.spot(body, i.dest);
                if (spot.base != 0) {
                    for (const n of 0..parts.length) {
                        const to = spot.plus(parts[n].offset);
                        if (parts[n].type == Type.Long) { self.storeWord(to, values[n], parts[n].size); } else { self.storeAs(to, values[n], parts[n].size); }
                    }
                }
            }
        }
        self.releasedList(body, i.b);
    }

    // Whether a function can use the place of an argument as its own.
    private function canLend(self: &Translator, body: &Body, id: u32, dest: u32): bool {
        const operand = body.operand(id);
        if (operand.kind != OperandKind.Move) { return false; }
        const place = body.place(operand.value as u32);
        return body.isOwned(place) && (dest == 0 || body.place(dest).local != place.local);
    }

    // Ownership

    private function movedIndex(self: &Translator, body: &Body, place: Place): usize {
        for (const i of 0..self.moved.length) {
            const other = body.place(self.moved[i]);
            if (other.count == place.count && body.isPrefix(place, place.count, other)) { return i; }
        }
        return self.moved.length;
    }

    private function setFlag(self: &mut Translator, flag: Spot, isSet: bool): void {
        if (flag.base == 0) { return; }
        const value = self.constant(Type.Short, isSet ? 1 : 0);
        self.storeAs(flag, value, 1);
    }

    private function loadFlag(self: &mut Translator, flag: Spot): u32 { return self.loadAs(flag, Type.Short, 1, false); }

    private function released(self: &mut Translator, body: &Body, id: u32): void {
        const operand = body.operand(id);
        if (operand.kind != OperandKind.Move) { return; }
        const place = body.place(operand.value as u32);
        if (!self.compiler.shapes.needsDrop(place.type) || !body.isOwned(place)) { return; }
        if (place.count == 0) { self.setFlag(self.flags[place.local], false); } else { self.setFlag(self.movedFlags[self.movedIndex(body, place)], true); }
    }

    private function releasedList(self: &mut Translator, body: &Body, list: u32): void {
        for (const n of 0..body.count(list)) { self.released(body, body.item(list, n)); }
    }

    private function restored(self: &mut Translator, body: &Body, place: Place): void {
        for (const i of 0..self.moved.length) {
            if (body.isPrefix(place, place.count, body.place(self.moved[i]))) { self.setFlag(self.movedFlags[i], false); }
        }
    }

    private function destroyAt(self: &mut Translator, spot: Spot, type: u32): void {
        const pointer = self.address(spot);
        self.callKey(symbolKey(Symbol.Destructor, type), [pointer]);
    }

    // Destroy the parts of a value that were not moved out of it.
    private function destroy(self: &mut Translator, body: &Body, place: Place, count: u32, spot: Spot, type: u32): void {
        if (!self.compiler.shapes.needsDrop(type)) { return; }
        let exact = self.moved.length;
        let inside = false;
        for (const i of 0..self.moved.length) {
            const other = body.place(self.moved[i]);
            if (!body.isPrefix(place, count, other)) { continue; }
            if (other.count == count) { exact = i; } else { inside = true; }
        }
        let end = self.graph.addBlock();
        if (exact < self.moved.length) {
            const isGone = self.loadFlag(self.movedFlags[exact]);
            const other = self.graph.addBlock();
            self.graph.branch(self.block, isGone, end, other);
            self.block = other;
        }
        if (inside) { self.destroyParts(body, place, count, spot, type); } else { self.destroyAt(spot, type); }
        self.continueAt(end);
    }

    private function destroyParts(self: &mut Translator, body: &Body, place: Place, count: u32, spot: Spot, type: u32): void {
        const isEnum = self.compiler.types.kind(type) == TypeKind.Enum;
        for (const variant of 0..(isEnum ? self.compiler.fieldCount(type) : 1)) {
            const parts = self.compiler.shapes.partsOf(type, variant);
            if (parts.length == 0) { continue; }
            const next = isEnum ? self.onlyVariant(spot, type, variant) : 0;
            for (const n of 0..parts.length) {
                const at = spot.plus(self.layouts.part(self.compiler, type, variant, n as u32));
                self.destroyPart(body, place, count, isEnum ? Projection.Payload : Projection.Field, n as u32, variant, at, parts[n]);
            }
            if (isEnum) { self.continueAt(next); }
        }
    }

    // Continue only with one variant. Returns the block for the others.
    private function onlyVariant(self: &mut Translator, spot: Spot, type: u32, variant: u32): u32 {
        const size = self.layouts.tagSize(type);
        const kind = size == 8 ? Type.Long : Type.Short;
        const tag = self.loadAs(spot, kind, size, size >= 4);
        const wanted = self.constant(kind, truncate<u64, i64>(self.compiler.shapes.tag(type, variant)));
        const test = self.compare(Condition.Equal, size, tag, wanted);
        return self.branch(test);
    }

    private function destroyPart(
        self: &mut Translator, body: &Body, place: Place, count: u32, kind: Projection, index: u32, variant: u32, spot: Spot, type: u32,
    ): void {
        for (const i of 0..self.moved.length) {
            const other = body.place(self.moved[i]);
            if (other.count <= count || !body.isPrefix(place, count, other)) { continue; }
            const step = body.step(other, count);
            if (step.kind == kind && step.index == index && step.variant == variant) {
                self.destroy(body, other, count + 1, spot, type);
                return;
            }
        }
        if (self.compiler.shapes.needsDrop(type)) { self.destroyAt(spot, type); }
    }

    // The function that destroys values of a type.
    function destructor(self: &mut Translator, type: u32): Graph | null {
        self.reset(Signature { isClosure: false, isTracked: false });
        const value = Spot { base: self.parameter(0, Type.Long), offset: 0 };
        const method = self.compiler.shapes.dropMethod(type);
        if (method != null) {
            const instance = self.compiler.knownInstance(method!.node, &method!.env);
            self.node = method!.node;
            if (self.compiler.isTracked(instance)) {
                const place = self.location();
                self.callKey(symbolKey(Symbol.Function, instance), [value.base, place]);
            } else {
                self.callKey(symbolKey(Symbol.Function, instance), [value.base]);
            }
        }
        const ty = self.compiler.types.get(type);
        match (ty.kind) {
            Function => { self.callHelper(Helper.DestroyClosure, [value.base]); },
            Array if (ty.data > 0) => { return null; },
            Enum | Tuple | Struct => {
                const isEnum = ty.kind == TypeKind.Enum;
                for (const variant of 0..(isEnum ? self.compiler.fieldCount(type) : 1)) {
                    const parts = self.compiler.shapes.partsOf(type, variant);
                    if (!parts.some((part) => self.compiler.shapes.needsDrop(*part))) { continue; }
                    const next = isEnum ? self.onlyVariant(value, type, variant) : 0;
                    for (const n of 0..parts.length) {
                        if (!self.compiler.shapes.needsDrop(parts[n])) { continue; }
                        self.destroyAt(value.plus(self.layouts.part(self.compiler, type, variant, n as u32)), parts[n]);
                    }
                    if (isEnum) { self.continueAt(next); }
                }
            },
            _ => {},
        }
        return Some(self.finish());
    }

    // Instructions

    private function instruction(self: &mut Translator, body: &Body, i: Instruction): void {
        const type = body.place(i.dest).type;
        match (i.op) {
            Assign => {
                if (i.dest != 0) {
                    const to = self.spot(body, i.dest);
                    self.storeOperand(body, i.a, to);
                }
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
                const size = self.layouts.tagSize(body.place(i.a).type);
                const spot = self.spot(body, i.a);
                const to = self.classOf(type);
                const tag = spot.base == 0 || size == 0 ? self.constant(to, 0) : self.loadAs(spot, size == 8 ? Type.Long : Type.Short, size, size >= 4);
                self.keep(body, i.dest, tag);
            },
            Call if (i.kind == 1) => { self.refuse("functions for graphics cards"); },
            Call | CallValue | CallMethod => { self.call(body, i); },
            Intrinsic => {
                self.intrinsic(body, i, type);
                self.releasedList(body, i.b);
            },
            MakeClosure => { self.closure(body, i, type); },
            MakeDyn => {
                const data = self.scalar(body, i.a);
                const table = self.symbol(symbolKey(Symbol.Table, i.b), false);
                self.keepPair(body, i.dest, data, table);
            },
            CheckIndex => {
                const (index, length) = (self.wideInteger(body, i.a), self.wideInteger(body, i.b));
                self.put(Value { ...NOTHING, op: Do.TrapIndex, a: index, b: length, c: self.caller });
            },
            Trap => {
                const number = self.message(self.compiler.text(i.a));
                self.put(Value { ...NOTHING, op: Do.Trap, c: self.caller, number: number });
                self.stop();
            },
            TrapUnless => {
                const test = self.scalar(body, i.a);
                const zero = self.constant(Type.Short, 0);
                self.trapIfCompared(Condition.Equal, 4, test, zero, self.compiler.text(i.b));
            },
            Empty | End => {},
            Live => {
                const place = body.place(i.dest);
                self.setFlag(self.flags[place.local], true);
                self.restored(body, place);
            },
            Drop => {
                const place = body.place(i.dest);
                const flag = self.flags[place.local];
                if (flag.base == 0) { return; }
                const isLive = self.loadFlag(flag);
                const end = self.branch(isLive);
                self.setFlag(flag, false);
                self.destroy(body, place, 0, self.homes[place.local], type);
                self.continueAt(end);
            },
            DropValue => {
                const place = body.place(i.dest);
                const spot = self.spot(body, i.dest);
                if (body.isOwned(place)) { self.destroy(body, place, place.count, spot, type); } else { self.destroyAt(spot, type); }
            },
            Label => { self.continueAt(self.labels[i.a]); },
            Jump => {
                self.graph.jump(self.block, self.labels[i.a]);
                self.block = self.graph.addBlock();
            },
            Branch => {
                const test = self.scalar(body, i.a);
                const yes = self.graph.addBlock();
                self.graph.branch(self.block, test, yes, self.labels[i.b]);
                self.block = yes;
            },
            Suspend => { self.suspend(body); },
            Return => {
                self.giveBack(body);
                self.block = self.graph.addBlock();
            },
            Unreachable => { self.stop(); },
        }
    }

    private function borrow(self: &mut Translator, body: &Body, i: Instruction): void {
        const type = body.place(i.a).type;
        if (self.compiler.types.kind(type) == TypeKind.Dyn) {
            const from = self.spot(body, i.a);
            const to = self.spot(body, i.dest);
            self.copy(to, from, 16);
            return;
        }
        if (self.shape(type).size == 0) {
            // Nothing is stored for it, but references are never null.
            const some = self.long(16);
            self.keep(body, i.dest, some);
            return;
        }
        const spot = self.spot(body, i.a);
        const pointer = self.address(spot);
        self.keep(body, i.dest, pointer);
    }

    private function slice(self: &mut Translator, body: &Body, i: Instruction, type: u32): void {
        const base = self.operandSpot(body, i.a);
        if (type == STR) {
            const (data, length) = (self.loadLong(base), self.loadLong(base.plus(8)));
            const (from, to) = (self.wideInteger(body, i.b), self.wideInteger(body, i.c));
            self.trapIfCompared(Condition.Above, 8, from, to, "string range out of bounds");
            self.trapIfCompared(Condition.Above, 8, to, length, "string range out of bounds");
            self.trapInsideCharacter(data, from, length);
            self.trapInsideCharacter(data, to, length);
            const rest = self.compute(Do.Subtract, Type.Long, to, from);
            const start = self.compute(Do.Add, Type.Long, data, from);
            self.keepPair(body, i.dest, start, rest);
            return;
        }
        const (data, length) = (self.loadLong(base), self.loadLong(base.plus(8)));
        const (from, to) = (self.wideInteger(body, i.b), self.wideInteger(body, i.c));
        self.trapIfCompared(Condition.Above, 8, from, to, "slice range out of bounds");
        self.trapIfCompared(Condition.Above, 8, to, length, "slice range out of bounds");
        const rest = self.compute(Do.Subtract, Type.Long, to, from);
        const start = self.scaled(data, from, self.layouts.size(self.compiler.types.argument(type, 0)));
        self.keepPair(body, i.dest, start, rest);
    }

    // A range of text may not begin or end inside of a character. The start of
    // the text never does.
    private function trapInsideCharacter(self: &mut Translator, data: u32, at: u32, length: u32): void {
        const value = self.graph.values[at];
        if (value.op == Do.Constant && value.number == 0) { return; }
        const isInside = self.compare(Condition.Below, 8, at, length);
        const next = self.branch(isInside);
        const address = self.compute(Do.Add, Type.Long, data, at);
        const byte = self.loadAs(Spot { base: address, offset: 0 }, Type.Short, 1, false);
        const mask = self.constant(Type.Short, 0xC0);
        const upper = self.compute(Do.And, Type.Short, byte, mask);
        const middle = self.constant(Type.Short, 0x80);
        self.trapIfCompared(Condition.Equal, 4, upper, middle, "string range splits a UTF-8 character");
        self.continueAt(next);
    }

    private function aggregate(self: &mut Translator, body: &Body, i: Instruction, type: u32): void {
        const shape = self.shape(type);
        if (i.dest == 0 || shape.size == 0) { self.releasedList(body, i.a); return; }
        const isDirect = self.isSeparate(body, i.dest, i.a);
        const to = isDirect ? self.spot(body, i.dest) : self.room(shape.size, shape.align);
        self.fill(body, i, type, to);
        if (!isDirect) { self.keepFrom(body, i.dest, to); }
        self.releasedList(body, i.a);
    }

    private function fill(self: &mut Translator, body: &Body, i: Instruction, type: u32, to: Spot): void {
        const ty = self.compiler.types.get(type);
        const count = body.count(i.a);
        const size = self.layouts.size(type);
        const isList = ty.kind == TypeKind.Array || ty.kind == TypeKind.Simd;
        const unit = isList ? self.layouts.size(self.compiler.types.argument(type, 0)) : 0;
        if (i.c == 1) {
            const item = body.item(i.a, 0);
            const operand = body.operand(item);
            if (operand.kind == OperandKind.Integer && operand.value == 0 || operand.kind == OperandKind.Zero) { self.clear(to, size); return; }
            if (ty.data == 0) { return; }
            self.repeat(body, item, to, unit, ty.data as usize);
            return;
        }
        if (i.kind == UNION) {
            self.clear(to, size);
            if (count > 0) { self.storeOperand(body, body.item(i.a, 0), to); }
            return;
        }
        if (isList) {
            if (count < ty.data) { self.clear(to, size); }
            for (const n of 0..count) { self.storeOperand(body, body.item(i.a, n), to.plus(n as usize * unit)); }
            return;
        }
        if (ty.kind == TypeKind.Slice || ty.kind == TypeKind.Str || ty.kind == TypeKind.Function || ty.kind == TypeKind.Reference) {
            for (const n of 0..count) { self.storeOperand(body, body.item(i.a, n), to.plus(n as usize * 8)); }
            return;
        }
        const variant = ty.kind == TypeKind.Enum ? i.kind - 1 : 0;
        if (ty.kind == TypeKind.Enum) {
            const tagSize = self.layouts.tagSize(type);
            if (tagSize > 0) {
                const tag = self.constant(tagSize == 8 ? Type.Long : Type.Short, truncate<u64, i64>(self.compiler.shapes.tag(type, variant)));
                self.storeAs(to, tag, tagSize);
            }
        } else if ((count as usize) < self.compiler.shapes.partsOf(type, 0).length) {
            self.clear(to, size);
        }
        for (const n of 0..count) { self.storeOperand(body, body.item(i.a, n), to.plus(self.layouts.part(self.compiler, type, variant, n))); }
    }

    // Store one value many times.
    private function repeat(self: &mut Translator, body: &Body, item: u32, to: Spot, unit: usize, count: usize): void {
        if (unit == 0) { return; }
        const source = self.room(unit, 16);
        self.storeOperand(body, item, source);
        const counter = self.room(8, 8);
        const zero = self.long(0);
        self.storeAs(counter, zero, 8);
        const start = self.address(to);
        const (again, end) = (self.graph.addBlock(), self.graph.addBlock());
        self.continueAt(again);
        const index = self.loadLong(counter);
        const place = self.scaled(start, index, unit);
        self.copy(Spot { base: place, offset: 0 }, source, unit);
        const one = self.long(1);
        const next = self.compute(Do.Add, Type.Long, index, one);
        self.storeAs(counter, next, 8);
        const limit = self.long(count as u64);
        const test = self.compare(Condition.Below, 8, next, limit);
        self.graph.branch(self.block, test, again, end);
        self.block = end;
    }

    private function closure(self: &mut Translator, body: &Body, i: Instruction, type: u32): void {
        const kind = self.compiler.instances[i.a].kind;
        if (self.compiler.types.kind(type) == TypeKind.ForeignFunction) {
            const entry = self.functionAddress(i.a);
            self.keep(body, i.dest, entry);
            return;
        }
        if (kind == InstanceKind.Closure && i.kind == 1) {
            const compiler = self.compiler;
            const target = match (&compiler.instances[i.a].body) { Some(found) => found, None => { self.refuse("a closure without a body"); return; } };
            if (body.count(i.c) > 0 || target.resumable) { self.ownedClosure(body, i, target); return; }
        }
        if (kind == InstanceKind.Closure) {
            const environment = i.b == 0 || i.kind == 1 ? self.long(0) : self.scalar(body, i.b);
            const entry = self.functionAddress(i.a);
            self.keepPair(body, i.dest, entry, environment);
            return;
        }
        const wrapper = self.symbol(symbolKey(Symbol.Wrapper, i.a), false);
        const nothing = self.long(0);
        self.keepPair(body, i.dest, wrapper, nothing);
    }

    // Move captures into a block on the heap. Its slots point to the values, so
    // the code of the closure does not depend on how they were captured.
    private function ownedClosure(self: &mut Translator, body: &Body, i: Instruction, target: &Body): void {
        const layout = blockLayout(self.layouts, body, i, target);
        const count = body.count(i.c);
        const (size, align) = (self.long(layout.size as u64), self.long(layout.align as u64));
        const call = self.callHelper(Helper.Allocate, [size, align]);
        const block = Spot { base: self.resultOf(call, self.roles.result, Type.Long), offset: 0 };
        const zero = self.long(0);
        self.trapIfCompared(Condition.Equal, 8, block.base, zero, "out of memory");
        const destroy = self.symbol(symbolKey(Symbol.Block, i.a), false);
        self.storeAs(block, destroy, 8);
        let state: usize = 0;
        if (target.resumable) {
            const inner = frameLayout(self.layouts, target);
            state = layout.frame + inner.state;
            self.clear(block.plus(layout.frame), inner.size);
            const frame = self.address(block.plus(layout.frame));
            self.storeAs(block.plus(8), frame, 8);
        }
        let drops = Vector<(usize, u32)>.new();
        for (const n of 0..count) {
            const place = block.plus(layout.captures[n]);
            const item = body.item(i.c, n);
            self.storeOperand(body, item, place);
            const pointer = self.address(place);
            self.storeAs(block.plus(SLOTS + n as usize * 8), pointer, 8);
            const type = body.operand(item).type;
            if (self.compiler.shapes.needsDrop(type)) { drops.push((layout.captures[n], type)); }
        }
        const taken = target.taken > 0 ? SLOTS + count as usize * 8 : 0;
        if (taken != 0) { self.storeAs(block.plus(taken), block.base, 8); }
        const environment = self.address(block.plus(SLOTS));
        const entry = self.functionAddress(i.a);
        self.keepPair(body, i.dest, entry, environment);
        self.releasedList(body, i.c);
        self.created.push(Created { instance: i.a, layout: layout, drops: drops, state: state, taken: taken });
    }

    private function functionAddress(self: &mut Translator, instance: u32): u32 {
        return self.symbol(symbolKey(Symbol.Function, instance), self.compiler.instances[instance].body == null);
    }

    // Arithmetic

    private function unary(self: &mut Translator, body: &Body, i: Instruction, type: u32): void {
        const shape = self.shape(type);
        if (self.compiler.types.kind(type) == TypeKind.Simd) { self.vectorNegate(body, i, type); return; }
        if (shape.form == Form.Float) {
            const value = self.scalar(body, i.a);
            const done = self.compute(Do.FloatNegate, self.classOf(type), value, 0);
            self.keep(body, i.dest, done);
            return;
        }
        if (shape.form == Form.Wide) {
            const from = self.operandSpot(body, i.a);
            const holder = self.room(16, 16);
            if (i.kind == Tok.Tilde as u32) {
                for (const k of 0..2 as usize) {
                    const word = self.loadLong(from.plus(k * 8));
                    const all = self.long(ALL);
                    const done = self.compute(Do.Xor, Type.Long, word, all);
                    self.storeAs(holder.plus(k * 8), done, 8);
                }
            } else {
                const zero = self.room(16, 16);
                self.clear(zero, 16);
                self.wide(WideOperation.Subtract, holder, zero, from, shape.isSigned, true);
            }
            self.keepFrom(body, i.dest, holder);
            return;
        }
        const value = self.scalar(body, i.a);
        const kind = self.classOf(type);
        if (i.kind == Tok.Bang as u32) {
            const zero = self.constant(Type.Short, 0);
            const done = self.compare(Condition.Equal, 4, value, zero);
            self.keep(body, i.dest, done);
        } else if (i.kind == Tok.Tilde as u32) {
            const all = self.constant(kind, ALL);
            const done = self.compute(Do.Xor, kind, value, all);
            self.keepReduced(body, i.dest, done, shape);
        } else {
            const zero = self.constant(kind, 0);
            const done = self.checked(Do.SubtractChecked, zero, value, shape);
            self.keep(body, i.dest, done);
        }
    }

    private function reduced(self: &mut Translator, value: u32, shape: Shape): u32 {
        return shape.size < 4 ? self.extend(Type.Short, value, shape.size, shape.isSigned) : value;
    }

    private function keepReduced(self: &mut Translator, body: &Body, dest: u32, value: u32, shape: Shape): void {
        const done = self.reduced(value, shape);
        self.keep(body, dest, done);
    }

    // Calculate and stop when the result does not fit.
    private function checked(self: &mut Translator, op: Do, left: u32, right: u32, shape: Shape): u32 {
        const number = self.message("integer overflow");
        return self.put(Value {
            ...NOTHING, op: op, type: shape.size == 8 ? Type.Long : Type.Short, size: shape.size as u8, isSigned: shape.isSigned, a: left, b: right,
            c: self.caller, number: number,
        });
    }

    private function binary(self: &mut Translator, body: &Body, i: Instruction, type: u32): void {
        const operator = operatorOf(i.kind);
        const inner = body.operand(i.a).type;
        const isEquality = operator == Tok.EqualEqual || operator == Tok.BangEqual;
        if (type == BOOL && inner != BOOL || isEquality) { self.comparison(body, i, operator, inner); return; }
        if (self.compiler.types.kind(type) == TypeKind.Simd) { self.vectorBinary(body, i, operator, type); return; }
        const shape = self.shape(type);
        const kind = self.classOf(type);
        if (shape.form == Form.Wide) { self.wideBinary(body, i, operator, shape); return; }
        const (left, right) = (self.scalar(body, i.a), self.scalar(body, i.b));
        if (shape.form == Form.Float) {
            if (operator == Tok.Percent) {
                const list = self.graph.addList([FLOATS, left, FLOATS + 1, right].toVector());
                const key = symbolKey(Symbol.Helper, (type == F32 ? Helper.RemainderSingle : Helper.Remainder) as u32);
                const call = self.put(Value { ...NOTHING, op: Do.Call, number: key, list: list });
                const rest = self.resultOf(call, FLOATS, kind);
                self.keep(body, i.dest, rest);
                return;
            }
            const done = self.compute(floatDo(floatOperation(operator)), kind, left, right);
            self.keep(body, i.dest, done);
            return;
        }
        match (operator) {
            Plus | Minus | Star => {
                const op = match (operator) { Plus => Do.AddChecked, Minus => Do.SubtractChecked, _ => Do.MultiplyChecked };
                const done = self.checked(op, left, right, shape);
                self.keep(body, i.dest, done);
            },
            Slash | Percent => {
                const zero = self.constant(kind, 0);
                self.trapIfCompared(Condition.Equal, shape.size, right, zero, "division by zero");
                if (shape.isSigned && operator == Tok.Slash) {
                    // The smallest number has no counterpart.
                    const (minusOne, smallest) = (self.constant(kind, ALL), self.constant(kind, truncate<u64, i64>(truncate<i64, u64>(MINIMUM) >> (64 - shape.size as i64 * 8))));
                    const isMinusOne = self.compare(Condition.Equal, shape.size, right, minusOne);
                    const isSmallest = self.compare(Condition.Equal, shape.size, left, smallest);
                    const isBoth = self.compute(Do.And, Type.Short, isMinusOne, isSmallest);
                    self.trapIf(isBoth, "integer overflow");
                }
                const done = self.put(Value {
                    ...NOTHING, op: operator == Tok.Slash ? Do.Divide : Do.Remainder, type: kind, isSigned: shape.isSigned, a: left, b: right,
                });
                self.keep(body, i.dest, done);
            },
            LessLess | GreaterGreater => {
                const other = self.shape(body.operand(i.b).type);
                const bits = self.constant(other.size == 8 ? Type.Long : Type.Short, shape.size as u64 * 8);
                self.trapIfCompared(Condition.AboveEqual, other.size, right, bits, "shift count out of range");
                const count = self.narrowed(right, other);
                const done = self.compute(integerDo(operationOf(operator, shape.isSigned)), kind, left, count);
                if (operator == Tok.LessLess) { self.keepReduced(body, i.dest, done, shape); } else { self.keep(body, i.dest, done); }
            },
            _ => {
                const done = self.compute(integerDo(operationOf(operator, shape.isSigned)), kind, left, right);
                self.keep(body, i.dest, done);
            },
        }
    }

    private function comparison(self: &mut Translator, body: &Body, i: Instruction, operator: Tok, inner: u32): void {
        const shape = self.shape(inner);
        const isEquality = operator == Tok.EqualEqual || operator == Tok.BangEqual;
        if (inner == STR && isEquality) {
            const isSame = self.sameText(body, i);
            const zero = self.constant(Type.Short, 0);
            const done = operator == Tok.EqualEqual ? isSame : self.compare(Condition.Equal, 4, isSame, zero);
            self.keep(body, i.dest, done);
            return;
        }
        if (inner == STR) {
            let arguments = Vector<u32>.new();
            for (const id of [i.a, i.b]) {
                const from = self.operandSpot(body, *id);
                for (const k of 0..2 as usize) { const word = self.loadLong(from.plus(k * 8)); arguments.push(word); }
            }
            const call = self.callHelper(Helper.TextCompare, &arguments);
            const order = self.shortResult(call);
            const zero = self.constant(Type.Short, 0);
            const done = self.compare(conditionOf(operator, true), 4, order, zero);
            self.keep(body, i.dest, done);
            return;
        }
        if (shape.form == Form.Memory) { self.refuse("a comparison of values in memory"); return; }
        if (shape.form == Form.Wide) {
            const (left, right) = (self.operandSpot(body, i.a), self.operandSpot(body, i.b));
            const (low, high) = (self.loadLong(left), self.loadLong(left.plus(8)));
            const (otherLow, otherHigh) = (self.loadLong(right), self.loadLong(right.plus(8)));
            const isSame = self.compare(Condition.Equal, 8, high, otherHigh);
            let done: u32 = 0;
            if (isEquality) {
                const isSameLow = self.compare(Condition.Equal, 8, low, otherLow);
                done = self.compute(Do.And, Type.Short, isSame, isSameLow);
                if (operator == Tok.BangEqual) { const one = self.constant(Type.Short, 1); done = self.compute(Do.Xor, Type.Short, done, one); }
            } else {
                const upper = self.compare(conditionOf(operator, shape.isSigned), 8, high, otherHigh);
                const lower = self.compare(conditionOf(operator, false), 8, low, otherLow);
                done = self.put(Value { ...NOTHING, op: Do.Choose, type: Type.Short, a: isSame, b: lower, c: upper });
            }
            self.keep(body, i.dest, done);
            return;
        }
        const (left, right) = (self.scalar(body, i.a), self.scalar(body, i.b));
        const done = shape.form == Form.Float ? self.compareFloats(conditionOf(operator, true), shape.size, left, right)
            : self.compare(conditionOf(operator, shape.isSigned), shape.size, left, right);
        self.keep(body, i.dest, done);
    }

    // Whether two texts are equal, as 0 or 1. Most of them differ in length.
    private function sameText(self: &mut Translator, body: &Body, i: Instruction): u32 {
        const isLeftWritten = body.operand(i.a).kind == OperandKind.Text;
        const (first, second) = isLeftWritten ? (i.b, i.a) : (i.a, i.b);
        const from = self.operandSpot(body, first);
        const (data, length) = (self.loadLong(from), self.loadLong(from.plus(8)));
        const written = body.operand(second);
        const answer = self.room(4, 4);
        if (written.kind == OperandKind.Text) {
            const text = self.compiler.text(written.value as u32).bytes();
            if (text.length <= LONGEST_TEXT) {
                const count = self.long(text.length as u64);
                const isLong = self.compare(Condition.Equal, 8, length, count);
                if (text.length == 0) { return isLong; }
                self.storeAs(answer, isLong, 4);
                const next = self.branch(isLong);
                const difference = self.differenceFrom(data, text);
                const nothing = self.long(0);
                const isSame = self.compare(Condition.Equal, 8, difference, nothing);
                self.storeAs(answer, isSame, 4);
                self.continueAt(next);
                return self.loadAs(answer, Type.Short, 4, false);
            }
        }
        const other = self.operandSpot(body, second);
        const (otherData, otherLength) = (self.loadLong(other), self.loadLong(other.plus(8)));
        const isLong = self.compare(Condition.Equal, 8, length, otherLength);
        self.storeAs(answer, isLong, 4);
        const next = self.branch(isLong);
        const call = self.callHelper(Helper.TextEqual, [data, length, otherData, otherLength]);
        const given = self.shortResult(call);
        const isSame = self.extend(Type.Short, given, 1, false);
        self.storeAs(answer, isSame, 4);
        self.continueAt(next);
        return self.loadAs(answer, Type.Short, 4, false);
    }

    // Zero if some bytes are the same as those of a text in the program.
    private function differenceFrom(self: &mut Translator, data: u32, text: []u8): u32 {
        let (out, at) = (0 as u32, 0 as usize);
        while (at < text.length) {
            const rest = text.length - at;
            // Looking at some bytes twice is faster than another step.
            let size: usize = 1;
            while (size < rest && size < 8) { size *= 2; }
            if (size > text.length) { size /= 2; }
            const start = size > rest ? text.length - size : at;
            const word = self.loadAs(Spot { base: data, offset: start }, Type.Long, size, false);
            let number: u64 = 0;
            for (const n of 0..size) { number = number | text[start + n] as u64 << (n as u64 * 8); }
            const wanted = self.long(number);
            const part = self.compute(Do.Xor, Type.Long, word, wanted);
            out = out == 0 ? part : self.compute(Do.Or, Type.Long, out, part);
            at = start + size;
        }
        return out;
    }

    private function compareFloats(self: &mut Translator, condition: Condition, size: usize, left: u32, right: u32): u32 {
        return self.put(Value { ...NOTHING, op: Do.CompareFloats, type: Type.Short, kind: condition as u8, size: size as u8, a: left, b: right });
    }

    // Numbers with 128 bits

    private function wide(self: &mut Translator, operation: WideOperation, out: Spot, left: Spot, right: Spot, isSigned: bool, isChecked: bool): u32 {
        const number = self.long(operation as u64 | (isSigned ? SIGNED : 0));
        const (first, second, third) = (self.address(out), self.address(left), self.address(right));
        const call = self.callHelper(Helper.Wide, [number, first, second, third]);
        const status = self.shortResult(call);
        if (!isChecked) { return status; }
        if (operation == WideOperation.Divide || operation == WideOperation.Remainder) {
            const two = self.constant(Type.Short, 2);
            self.trapIfCompared(Condition.Equal, 4, status, two, "division by zero");
        }
        const zero = self.constant(Type.Short, 0);
        self.trapIfCompared(Condition.NotEqual, 4, status, zero, "integer overflow");
        return status;
    }

    private function wideBinary(self: &mut Translator, body: &Body, i: Instruction, operator: Tok, shape: Shape): void {
        const left = self.operandSpot(body, i.a);
        const holder = self.room(16, 16);
        if (operator == Tok.LessLess || operator == Tok.GreaterGreater) {
            const isWide = self.shape(body.operand(i.b).type).form == Form.Wide;
            let count: u32 = 0;
            if (isWide) { const place = self.operandSpot(body, i.b); count = self.loadLong(place); } else { count = self.wideInteger(body, i.b); }
            const how = self.long((operator == Tok.LessLess ? 1 as u64 : 0) | (shape.isSigned ? SIGNED : 0));
            const value = self.address(left);
            const call = self.callHelper(Helper.WideShift, [holder.base, value, count, how]);
            const status = self.shortResult(call);
            const zero = self.constant(Type.Short, 0);
            self.trapIfCompared(Condition.NotEqual, 4, status, zero, "shift count out of range");
            self.keepFrom(body, i.dest, holder);
            return;
        }
        const right = self.operandSpot(body, i.b);
        if (operator == Tok.Amp || operator == Tok.Pipe || operator == Tok.Caret) {
            for (const k of 0..2 as usize) {
                const (first, second) = (self.loadLong(left.plus(k * 8)), self.loadLong(right.plus(k * 8)));
                const done = self.compute(integerDo(operationOf(operator, false)), Type.Long, first, second);
                self.storeAs(holder.plus(k * 8), done, 8);
            }
        } else {
            const operation = match (operator) {
                Plus => WideOperation.Add,
                Minus => WideOperation.Subtract,
                Star => WideOperation.Multiply,
                Slash => WideOperation.Divide,
                _ => WideOperation.Remainder,
            };
            self.wide(operation, holder, left, right, shape.isSigned, true);
        }
        self.keepFrom(body, i.dest, holder);
    }

    // Casts

    private function cast(self: &mut Translator, body: &Body, i: Instruction, to: u32): void {
        const types = &self.compiler.types;
        const from = body.operand(i.a).type;
        const (source, result) = (self.shape(from), self.shape(to));
        const isInteger = types.isInteger(to);
        if (isInteger && types.isInteger(from)) { self.castInteger(body, i, source, result); return; }
        if (isInteger && source.form == Form.Float) { self.castFloat(body, i, from, result); return; }
        if (result.form == Form.Float) {
            const kind = self.classOf(to);
            let done: u32 = 0;
            if (source.form == Form.Float) {
                done = self.scalar(body, i.a);
                if (from != to) { done = self.compute(Do.Convert, kind, done, 0); }
            } else if (source.form == Form.Wide) {
                const place = self.operandSpot(body, i.a);
                const (pointer, isSigned) = (self.address(place), self.long(source.isSigned ? 1 : 0));
                const call = self.callHelper(to == F32 ? Helper.WideToFloat : Helper.WideToDouble, [pointer, isSigned]);
                done = self.resultOf(call, FLOATS, kind);
            } else {
                const value = self.scalar(body, i.a);
                done = self.put(Value { ...NOTHING, op: Do.FromInteger, type: kind, size: source.size.max(4) as u8, isSigned: source.isSigned, a: value });
            }
            self.keep(body, i.dest, done);
            return;
        }
        if (types.kind(to) == TypeKind.Function && types.kind(from) == TypeKind.Reference) {
            const pointer = self.scalar(body, i.a);
            self.keepFrom(body, i.dest, Spot { base: pointer, offset: 0 });
            return;
        }
        if (result.form == Form.Empty) { return; }
        if (result.form == Form.Integer && source.form == Form.Integer) {
            const value = self.scalar(body, i.a);
            const done = self.resized(value, source, result);
            self.keep(body, i.dest, done);
            return;
        }
        if (types.kind(from) != types.kind(to) && source.size != result.size || types.kind(to) == TypeKind.Simd) {
            self.refuse("a cast between values in memory");
            return;
        }
        if (i.dest != 0) {
            const spot = self.spot(body, i.dest);
            self.storeOperand(body, i.a, spot);
        }
    }

    // Keep the lower bytes, or add some.
    private function resized(self: &mut Translator, value: u32, source: Shape, result: Shape): u32 {
        if (result.size == 8) { return self.widened(value, source); }
        const low = self.narrowed(value, source);
        return result.size < 4 && (result.size < source.size || result.isSigned != source.isSigned) ? self.reduced(low, result) : low;
    }

    private function castInteger(self: &mut Translator, body: &Body, i: Instruction, source: Shape, result: Shape): void {
        const message = "integer cast out of range";
        if (source.form == Form.Wide) {
            const from = self.operandSpot(body, i.a);
            const (low, high) = (self.loadLong(from), self.loadLong(from.plus(8)));
            const zero = self.long(0);
            if (result.form == Form.Wide) {
                if (source.isSigned != result.isSigned) { self.trapIfCompared(Condition.Less, 8, high, zero, message); }
                self.keepPair(body, i.dest, low, high);
                return;
            }
            const isSigned = source.isSigned && result.isSigned;
            let upper = zero;
            if (isSigned) { const count = self.constant(Type.Short, 63); upper = self.compute(Do.ShiftRight, Type.Long, low, count); }
            self.trapIfCompared(Condition.NotEqual, 8, high, upper, message);
            const word = Shape { ...POINTER, isSigned: isSigned };
            self.narrow(low, word, result);
            const done = self.resized(low, word, result);
            self.keep(body, i.dest, done);
            return;
        }
        const value = self.scalar(body, i.a);
        if (result.form == Form.Wide) {
            const whole = self.widened(value, source);
            const zero = self.long(0);
            if (source.isSigned && !result.isSigned) { self.trapIfCompared(Condition.Less, 8, whole, zero, message); }
            let upper = zero;
            if (source.isSigned) { const count = self.constant(Type.Short, 63); upper = self.compute(Do.ShiftRight, Type.Long, whole, count); }
            self.keepPair(body, i.dest, whole, upper);
            return;
        }
        self.narrow(value, source, result);
        const done = self.resized(value, source, result);
        self.keep(body, i.dest, done);
    }

    // Stop unless an integer of one type also fits another one.
    private function narrow(self: &mut Translator, value: u32, source: Shape, result: Shape): void {
        const fits = source.isSigned == result.isSigned ? result.size >= source.size : !source.isSigned && result.size > source.size;
        if (fits) { return; }
        const message = "integer cast out of range";
        const kind = source.size == 8 ? Type.Long : Type.Short;
        if (source.isSigned && result.isSigned) {
            const same = self.extend(kind, value, result.size, true);
            self.trapIfCompared(Condition.NotEqual, source.size, value, same, message);
        } else if (source.isSigned && result.size >= source.size) {
            const zero = self.constant(kind, 0);
            self.trapIfCompared(Condition.Less, source.size, value, zero, message);
        } else {
            // Negative numbers are large ones without a sign.
            const bits = result.size as u64 * 8 - (result.isSigned ? 1 : 0);
            const limit = self.constant(kind, 1 as u64 << bits);
            self.trapIfCompared(Condition.AboveEqual, source.size, value, limit, message);
        }
    }

    private function castFloat(self: &mut Translator, body: &Body, i: Instruction, from: u32, result: Shape): void {
        const message = "float cast out of range";
        let value = self.scalar(body, i.a);
        if (from == F32) { value = self.compute(Do.Convert, Type.Double, value, 0); }
        if (result.form == Form.Wide) {
            // The runtime replaces the float with the integer.
            const holder = self.room(16, 16);
            self.storeAs(holder, value, 8);
            const isSigned = self.long(result.isSigned ? 1 : 0);
            const call = self.callHelper(Helper.WideFromDouble, [holder.base, isSigned]);
            const given = self.shortResult(call);
            const answer = self.extend(Type.Short, given, 1, false);
            const zero = self.constant(Type.Short, 0);
            self.trapIfCompared(Condition.Equal, 4, answer, zero, message);
            self.keepFrom(body, i.dest, holder);
            return;
        }
        // The bounds are exact powers of two, or the next whole number below.
        const bits = result.size as u32 * 8;
        let power = 1.0;
        for (const _ of 0..(result.isSigned ? bits - 1 : bits)) { power *= 2.0; }
        // Numbers with 64 bits have no float between the lowest one and the next.
        const isInclusive = result.isSigned && bits == 64;
        const lowest = self.floatConstant(result.isSigned ? (isInclusive ? -power : -power - 1.0) : -1.0, Type.Double);
        const isAbove = self.compareFloats(isInclusive ? Condition.GreaterEqual : Condition.Greater, 8, value, lowest);
        const zero = self.constant(Type.Short, 0);
        self.trapIfCompared(Condition.Equal, 4, isAbove, zero, message);
        const highest = self.floatConstant(power, Type.Double);
        const isBelow = self.compareFloats(Condition.Less, 8, value, highest);
        self.trapIfCompared(Condition.Equal, 4, isBelow, zero, message);
        const done = self.put(Value { ...NOTHING, op: Do.ToInteger, type: result.size == 8 ? Type.Long : Type.Short, isSigned: result.isSigned, a: value });
        self.keep(body, i.dest, done);
    }

    // Intrinsics

    private function intrinsic(self: &mut Translator, body: &Body, i: Instruction, type: u32): void {
        const name = self.compiler.text(i.a);
        const inner = body.count(i.c) > 0 ? body.item(i.c, 0) : VOID;
        const shape = self.shape(inner);
        const arg = (n: u32): u32 => body.item(i.b, n);
        match (name) {
            "panic" => {
                const text = self.operandSpot(body, arg(0));
                const (data, length) = (self.loadLong(text), self.loadLong(text.plus(8)));
                const place = self.location();
                self.callHelper(Helper.Panic, [data, length, place]);
                self.stop();
            },
            "forget" | "requireStatic" | "requireApart" => {},
            "sizeOf" | "alignOf" => {
                const value = self.long(name == "sizeOf" ? shape.size as u64 : shape.align as u64);
                self.keep(body, i.dest, value);
            },
            "minValue" | "maxValue" => { self.limit(body, i, inner, shape, name == "maxValue"); },
            "pointerAdd" => {
                const (base, count) = (self.scalar(body, arg(0)), self.wideInteger(body, arg(1)));
                const done = self.scaled(base, count, self.layouts.size(self.compiler.types.argument(type, 0)));
                self.keep(body, i.dest, done);
            },
            "volatileRead" | "volatileWrite" => { self.volatile(body, i, name == "volatileRead", shape); },
            "sliceFrom" | "mutSliceFrom" | "strFrom" => {
                const (pointer, length) = (self.scalar(body, arg(0)), self.wideInteger(body, arg(1)));
                self.keepPair(body, i.dest, pointer, length);
            },
            "bitCast" => {
                if (shape.size != self.layouts.size(type)) { self.refuse("bitCast needs types of one size"); return; }
                const holder = self.room(shape.size, 16);
                self.storeOperand(body, arg(0), holder);
                self.keepFrom(body, i.dest, holder);
            },
            "truncate" => { self.truncate(body, i, type); },
            "wrappingAdd" | "wrappingSub" | "wrappingMul" => {
                if (shape.form == Form.Wide) {
                    const (left, right) = (self.operandSpot(body, arg(0)), self.operandSpot(body, arg(1)));
                    const holder = self.room(16, 16);
                    const operation = match (name) {
                        "wrappingAdd" => WideOperation.WrappingAdd,
                        "wrappingSub" => WideOperation.WrappingSubtract,
                        _ => WideOperation.WrappingMultiply,
                    };
                    self.wide(operation, holder, left, right, false, false);
                    self.keepFrom(body, i.dest, holder);
                    return;
                }
                const (left, right) = (self.scalar(body, arg(0)), self.scalar(body, arg(1)));
                const op = match (name) { "wrappingAdd" => Do.Add, "wrappingSub" => Do.Subtract, _ => Do.Multiply };
                const done = self.compute(op, self.classOf(inner), left, right);
                self.keepReduced(body, i.dest, done, shape);
            },
            "multiplyHigh" => {
                const (left, right) = (self.scalar(body, arg(0)), self.scalar(body, arg(1)));
                const done = self.compute(Do.MultiplyHigh, Type.Long, left, right);
                self.keep(body, i.dest, done);
            },
            "addOverflow" | "subOverflow" | "mulOverflow" => { self.overflow(body, i, name, shape); },
            "countOnes" | "leadingZeros" | "trailingZeros" => { self.count(body, i, name, type, shape); },
            _ if (name.startsWith("atomic")) => { self.atomic(body, i, name, inner, shape); },
            _ if (name.startsWith("simd")) => { self.vector(body, i, name, type); },
            _ => { self.refuse(name); },
        }
    }

    // Nobody may remove or move these.
    private function volatile(self: &mut Translator, body: &Body, i: Instruction, isRead: bool, shape: Shape): void {
        if (shape.form != Form.Integer && shape.form != Form.Float) { self.refuse("a volatile value that is not a number"); return; }
        const pointer = self.scalar(body, body.item(i.b, 0));
        if (isRead) {
            const type = self.classOf(body.item(i.c, 0));
            const value = self.put(Value { ...NOTHING, op: Do.Load, type: type, size: shape.size as u8, isSigned: shape.isSigned, a: pointer, isVolatile: true });
            self.keep(body, i.dest, value);
        } else {
            const value = self.scalar(body, body.item(i.b, 1));
            self.put(Value { ...NOTHING, op: Do.Store, size: shape.size as u8, a: pointer, b: value, isVolatile: true });
        }
    }

    private function limit(self: &mut Translator, body: &Body, i: Instruction, type: u32, shape: Shape, isMaximum: bool): void {
        if (shape.form == Form.Float) {
            // The sign is the highest bit.
            const bits: u64 = type == F32 ? 0x7F7FFFFF : 0x7FEFFFFFFFFFFFFF;
            const sign: u64 = type == F32 ? 0x80000000 : MINIMUM;
            const value = self.put(Value { ...NOTHING, op: Do.Float, type: self.classOf(type), number: isMaximum ? bits : bits | sign });
            self.keep(body, i.dest, value);
            return;
        }
        if (shape.form == Form.Wide) {
            const top: u64 = shape.isSigned ? ALL >> 1 : ALL;
            const (low, high) = (self.long(isMaximum ? ALL : 0), self.long(isMaximum ? top : shape.isSigned ? MINIMUM : 0));
            self.keepPair(body, i.dest, low, high);
            return;
        }
        const top = ALL >> (64 - shape.size as u64 * 8);
        const largest = shape.isSigned ? top >> 1 : top;
        const value = self.constant(self.classOf(type), isMaximum ? largest : shape.isSigned ? ~largest : 0);
        self.keep(body, i.dest, value);
    }

    private function truncate(self: &mut Translator, body: &Body, i: Instruction, type: u32): void {
        const id = body.item(i.b, 0);
        const (source, result) = (self.shape(body.operand(id).type), self.shape(type));
        if (source.form == Form.Wide) {
            const from = self.operandSpot(body, id);
            if (result.form == Form.Wide) { self.keepFrom(body, i.dest, from); return; }
            const low = self.loadLong(from);
            const done = self.resized(low, POINTER, result);
            self.keep(body, i.dest, done);
            return;
        }
        const value = self.scalar(body, id);
        if (result.form == Form.Wide) {
            const whole = self.widened(value, source);
            let upper: u32 = 0;
            if (source.isSigned) {
                const count = self.constant(Type.Short, 63);
                upper = self.compute(Do.ShiftRight, Type.Long, whole, count);
            } else {
                upper = self.long(0);
            }
            self.keepPair(body, i.dest, whole, upper);
            return;
        }
        const done = self.resized(value, source, result);
        self.keep(body, i.dest, done);
    }

    // Store the wrapped result and tell whether it is wrong.
    private function overflow(self: &mut Translator, body: &Body, i: Instruction, name: str, shape: Shape): void {
        const (left, right, out) = (body.item(i.b, 0), body.item(i.b, 1), body.item(i.b, 2));
        if (shape.form == Form.Wide) {
            const (first, second) = (self.operandSpot(body, left), self.operandSpot(body, right));
            const pointer = self.scalar(body, out);
            const operation = match (name) {
                "addOverflow" => WideOperation.Add,
                "subOverflow" => WideOperation.Subtract,
                _ => WideOperation.Multiply,
            };
            const status = self.wide(operation, Spot { base: pointer, offset: 0 }, first, second, shape.isSigned, false);
            self.keep(body, i.dest, status);
            return;
        }
        const op = match (name) { "addOverflow" => Do.Add, "subOverflow" => Do.Subtract, _ => Do.Multiply };
        let (first, second) = (self.scalar(body, left), self.scalar(body, right));
        const pointer = self.scalar(body, out);
        if (shape.size < 8) {
            // The exact result fits into 64 bits.
            first = self.widened(first, shape);
            second = self.widened(second, shape);
            const exact = self.compute(op, Type.Long, first, second);
            const fitting = self.extend(Type.Long, exact, shape.size, shape.isSigned);
            self.storeAs(Spot { base: pointer, offset: 0 }, exact, shape.size);
            const isWrong = self.compare(Condition.NotEqual, 8, exact, fitting);
            self.keep(body, i.dest, isWrong);
            return;
        }
        const value = self.compute(op, Type.Long, first, second);
        let isWrong: u32 = 0;
        if (op == Do.Multiply) {
            const high = self.put(Value { ...NOTHING, op: Do.MultiplyHigh, type: Type.Long, isSigned: shape.isSigned, a: first, b: second });
            let expected: u32 = 0;
            if (shape.isSigned) {
                const count = self.constant(Type.Short, 63);
                expected = self.compute(Do.ShiftRight, Type.Long, value, count);
            } else {
                expected = self.long(0);
            }
            isWrong = self.compare(Condition.NotEqual, 8, high, expected);
        } else if (!shape.isSigned) {
            isWrong = op == Do.Add ? self.compare(Condition.Below, 8, value, first) : self.compare(Condition.Below, 8, first, second);
        } else {
            // Two numbers have a sign that the result does not have.
            const change = self.compute(Do.Xor, Type.Long, first, op == Do.Add ? value : second);
            const other = self.compute(Do.Xor, Type.Long, op == Do.Add ? second : first, value);
            const both = self.compute(Do.And, Type.Long, change, other);
            const zero = self.long(0);
            isWrong = self.compare(Condition.Less, 8, both, zero);
        }
        self.storeAs(Spot { base: pointer, offset: 0 }, value, 8);
        self.keep(body, i.dest, isWrong);
    }

    private function count(self: &mut Translator, body: &Body, i: Instruction, name: str, type: u32, shape: Shape): void {
        const id = body.item(i.b, 0);
        const result = self.shape(type);
        if (shape.form == Form.Wide) {
            const from = self.operandSpot(body, id);
            const (pointer, what) = (self.address(from), self.long(match (name) { "countOnes" => 0, "leadingZeros" => 1, _ => 2 }));
            const call = self.callHelper(Helper.WideCount, [pointer, what]);
            const given = self.shortResult(call);
            const done = self.resized(given, Shape { ...POINTER, size: 4 }, result);
            self.keep(body, i.dest, done);
            return;
        }
        const value = self.scalar(body, id);
        const kind = self.classOf(body.operand(id).type);
        const plain = shape.size < 4 ? self.extend(kind, value, shape.size, false) : value;
        const what = match (name) { "countOnes" => BitCount.Ones, "leadingZeros" => BitCount.Leading, _ => BitCount.Trailing };
        const count = self.put(Value { ...NOTHING, op: Do.CountBits, type: Type.Short, kind: what as u8, size: shape.size as u8, a: plain });
        const done = self.resized(count, Shape { ...POINTER, size: 4 }, result);
        self.keep(body, i.dest, done);
    }

    private function atomic(self: &mut Translator, body: &Body, i: Instruction, name: str, type: u32, shape: Shape): void {
        if (name == "atomicFence") { self.put(Value { ...NOTHING, op: Do.Fence }); return; }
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
        const pointer = self.scalar(body, body.item(i.b, 0));
        const value = operation == Atomic.Load ? 0 as u32 : self.scalar(body, body.item(i.b, 1));
        const other = operation == Atomic.CompareSwap ? self.scalar(body, body.item(i.b, 2)) : 0 as u32;
        const done = self.put(Value {
            ...NOTHING, op: Do.Atomic, type: self.classOf(type), kind: operation as u8, size: shape.size as u8, isSigned: shape.isSigned, a: pointer, b: value, c: other,
        });
        if (operation != Atomic.Store) { self.keep(body, i.dest, done); }
    }

    // Vectors, one lane after another

    // Whether the processor computes all numbers of a vector at once, with
    // `lanes`.
    private function knowsLanes(self: &Translator, work: LaneWork, size: usize): bool {
        return match (work) {
            Multiply => size < 8 && (size > 1 || !self.roles.isX64),
            Equal | Less | LessUnsigned => size < 8 || !self.roles.isX64,
            _ => true,
        };
    }

    private function lanes(self: &mut Translator, work: LaneWork, size: usize, a: u32, b: u32): u32 {
        if (self.roles.isX64 && work == LaneWork.LessUnsigned) {
            // Signed numbers have the same order when their signs change.
            const sign = self.spreadConstant(MINIMUM >> (64 - size as u64 * 8), size);
            const (left, right) = (self.lanes(LaneWork.Xor, size, a, sign), self.lanes(LaneWork.Xor, size, b, sign));
            return self.lanes(LaneWork.Less, size, left, right);
        }
        if (self.roles.isX64 && work == LaneWork.Multiply && size == 4) {
            // One instruction multiplies two of the four numbers.
            const half = self.constant(Type.Short, 32);
            const (high, other) = (self.shiftLanes(a, half, 8, false, false), self.shiftLanes(b, half, 8, false, false));
            const (even, odd) = (self.lanes(LaneWork.MultiplyWide, 8, a, b), self.lanes(LaneWork.MultiplyWide, 8, high, other));
            const mask = self.spreadConstant(0xFFFFFFFF, 8);
            const lower = self.lanes(LaneWork.And, 8, even, mask);
            const upper = self.shiftLanes(odd, half, 8, true, false);
            return self.lanes(LaneWork.Or, 8, lower, upper);
        }
        return self.put(Value { ...NOTHING, op: Do.Lanes, type: Type.Vector, kind: work as u8, size: size as u8, a: a, b: b });
    }

    private function shiftLanes(self: &mut Translator, value: u32, count: u32, size: usize, isLeft: bool, isSigned: bool): u32 {
        return self.put(Value { ...NOTHING, op: Do.ShiftLanes, type: Type.Vector, kind: isLeft ? 0 : 1, size: size as u8, isSigned: isSigned, a: value, b: count });
    }

    private function spread(self: &mut Translator, value: u32, size: usize): u32 {
        return self.put(Value { ...NOTHING, op: Do.Spread, type: Type.Vector, size: size as u8, a: value });
    }

    private function spreadConstant(self: &mut Translator, value: u64, size: usize): u32 {
        const one = self.constant(size == 8 ? Type.Long : Type.Short, value);
        return self.spread(one, size);
    }

    // Write vectors of 16 bytes with one of the intrinsics. Returns false if
    // that needs a loop over the numbers.
    private function wholeVector(self: &mut Translator, name: str, shape: Shape, size: usize, holder: Spot, from: [Spot; 3], distance: u32): bool {
        if (size % 16 != 0) { return false; }
        const isFloat = shape.form == Form.Float;
        const isBelow = name == "simdLess" || name == "simdAtMost";
        const less = isFloat ? (name == "simdLess" ? LaneWork.FloatLess : LaneWork.FloatAtMost) : shape.isSigned ? LaneWork.Less : LaneWork.LessUnsigned;
        const equal = isFloat ? LaneWork.FloatEqual : LaneWork.Equal;
        if (name == "simdEqual" && !self.knowsLanes(equal, isFloat ? 4 : shape.size) || isBelow && !isFloat && !self.knowsLanes(less, shape.size)) { return false; }
        if (name.startsWith("simdShift") && self.roles.isX64 && (shape.size == 1 || shape.size == 8 && shape.isSigned && name == "simdShiftRight")) { return false; }
        for (const at of (0..size).stepBy(16)) {
            const a = self.loadAs(from[0].plus(at), Type.Vector, 16, false);
            let done: u32 = 0;
            match (name) {
                "simdShiftLeft" => { done = self.shiftLanes(a, distance, shape.size, true, false); },
                "simdShiftRight" => { done = self.shiftLanes(a, distance, shape.size, false, shape.isSigned); },
                "simdNot" => {
                    const all = self.spreadConstant(ALL, 8);
                    done = self.lanes(LaneWork.Xor, 8, a, all);
                },
                _ => {
                    const b = self.loadAs(from[1].plus(at), Type.Vector, 16, false);
                    match (name) {
                        "simdEqual" => { done = self.lanes(equal, shape.size, a, b); },
                        "simdLess" => { done = self.lanes(less, shape.size, a, b); },
                        "simdAtMost" if (isFloat) => { done = self.lanes(less, shape.size, a, b); },
                        "simdAtMost" => {
                            const above = self.lanes(less, shape.size, b, a);
                            const all = self.spreadConstant(ALL, 8);
                            done = self.lanes(LaneWork.Xor, 8, above, all);
                        },
                        "simdAnd" => { done = self.lanes(LaneWork.And, 8, a, b); },
                        "simdOr" => { done = self.lanes(LaneWork.Or, 8, a, b); },
                        "simdSelect" => {
                            // Bits of the third one where the mask has none.
                            const other = self.loadAs(from[2].plus(at), Type.Vector, 16, false);
                            const change = self.lanes(LaneWork.Xor, 8, b, other);
                            const kept = self.lanes(LaneWork.And, 8, change, a);
                            done = self.lanes(LaneWork.Xor, 8, kept, other);
                        },
                        _ => { self.refuse(name); return true; },
                    }
                },
            }
            self.storeAs(holder.plus(at), done, 16);
        }
        return true;
    }

    private function vectorNegate(self: &mut Translator, body: &Body, i: Instruction, type: u32): void {
        const lane = self.compiler.types.laneOf(type);
        const (shape, kind) = (self.shape(lane), self.classOf(lane));
        const from = self.operandSpot(body, i.a);
        const holder = self.temporary(type);
        const size = self.layouts.size(type);
        if (size % 16 == 0) {
            const isInverted = i.kind == Tok.Tilde as u32;
            // The sign of a float is its highest bit.
            const pattern = shape.form == Form.Float ? MINIMUM >> (64 - shape.size as u64 * 8) : isInverted ? ALL : 0;
            const other = self.spreadConstant(pattern, shape.size);
            const work = shape.form == Form.Float || isInverted ? LaneWork.Xor : LaneWork.Subtract;
            for (const at of (0..size).stepBy(16)) {
                const value = self.loadAs(from.plus(at), Type.Vector, 16, false);
                const done = self.lanes(work, shape.size, other, value);
                self.storeAs(holder.plus(at), done, 16);
            }
            self.keepFrom(body, i.dest, holder);
            return;
        }
        for (const n of 0..self.compiler.types.get(type).data as usize) {
            const value = self.loadAs(from.plus(n * shape.size), kind, shape.size, false);
            let done: u32 = 0;
            if (shape.form == Form.Float) {
                done = self.compute(Do.FloatNegate, kind, value, 0);
            } else if (i.kind == Tok.Tilde as u32) {
                const all = self.constant(kind, ALL);
                done = self.compute(Do.Xor, kind, value, all);
            } else {
                const zero = self.constant(kind, 0);
                done = self.compute(Do.Subtract, kind, zero, value);
            }
            self.storeAs(holder.plus(n * shape.size), done, shape.size);
        }
        self.keepFrom(body, i.dest, holder);
    }

    private function vectorBinary(self: &mut Translator, body: &Body, i: Instruction, operator: Tok, type: u32): void {
        const lane = self.compiler.types.laneOf(type);
        const (shape, kind) = (self.shape(lane), self.classOf(lane));
        // The simpler translation has the same limits.
        if (shape.form != Form.Float && (operator == Tok.Percent || operator == Tok.Slash)) { self.refuse("a division of vectors"); return; }
        const (left, right) = (self.operandSpot(body, i.a), self.operandSpot(body, i.b));
        const holder = self.temporary(type);
        const isFloat = shape.form == Form.Float;
        const work = match (operator) {
            Plus => Some(isFloat ? LaneWork.FloatAdd : LaneWork.Add), Minus => Some(isFloat ? LaneWork.FloatSubtract : LaneWork.Subtract),
            Star => Some(isFloat ? LaneWork.FloatMultiply : LaneWork.Multiply), Slash => Some(LaneWork.FloatDivide), Amp => Some(LaneWork.And),
            Pipe => Some(LaneWork.Or), Caret => Some(LaneWork.Xor), _ => null,
        };
        const size = self.layouts.size(type);
        if (size % 16 == 0 && work != null && self.knowsLanes(work!, shape.size)) {
            for (const at of (0..size).stepBy(16)) {
                const (first, second) = (self.loadAs(left.plus(at), Type.Vector, 16, false), self.loadAs(right.plus(at), Type.Vector, 16, false));
                const done = self.lanes(work!, shape.size, first, second);
                self.storeAs(holder.plus(at), done, 16);
            }
            self.keepFrom(body, i.dest, holder);
            return;
        }
        for (const n of 0..self.compiler.types.get(type).data as usize) {
            const at = n * shape.size;
            const (first, second) = (self.loadAs(left.plus(at), kind, shape.size, shape.isSigned), self.loadAs(right.plus(at), kind, shape.size, shape.isSigned));
            const op = shape.form == Form.Float ? floatDo(floatOperation(operator)) : integerDo(operationOf(operator, shape.isSigned));
            const done = self.compute(op, kind, first, second);
            self.storeAs(holder.plus(at), done, shape.size);
        }
        self.keepFrom(body, i.dest, holder);
    }

    private function vector(self: &mut Translator, body: &Body, i: Instruction, name: str, type: u32): void {
        const lane = self.compiler.types.laneOf(type);
        const (shape, kind) = (self.shape(lane), self.classOf(lane));
        const count = self.compiler.types.get(type).data as usize;
        const holder = self.temporary(type);
        if (name == "simdSplat") {
            const value = self.scalar(body, body.item(i.b, 0));
            const size = count * shape.size;
            if (size % 16 == 0) {
                const all = self.spread(value, shape.size);
                for (const at of (0..size).stepBy(16)) { self.storeAs(holder.plus(at), all, 16); }
                self.keepFrom(body, i.dest, holder);
                return;
            }
            for (const n of 0..count) { self.storeAs(holder.plus(n * shape.size), value, shape.size); }
            self.keepFrom(body, i.dest, holder);
            return;
        }
        const isShift = name.startsWith("simdShift");
        const total = body.count(i.b);
        const first = self.operandSpot(body, body.item(i.b, 0));
        let distance: u32 = 0;
        if (isShift) {
            const other = self.shape(body.operand(body.item(i.b, 1)).type);
            const given = self.scalar(body, body.item(i.b, 1));
            distance = self.narrowed(given, other);
        }
        const second = total > 1 && !isShift ? self.operandSpot(body, body.item(i.b, 1)) : first;
        const third = total > 2 ? self.operandSpot(body, body.item(i.b, 2)) : first;
        if (self.wholeVector(name, shape, count * shape.size, holder, [first, second, third], distance)) {
            self.keepFrom(body, i.dest, holder);
            return;
        }
        // Masks of floats are bits.
        const bits = shape.size == 8 ? Type.Long : Type.Short;
        const isComparison = name == "simdEqual" || name == "simdLess" || name == "simdAtMost";
        for (const n of 0..count) {
            const at = n * shape.size;
            let done: u32 = 0;
            if (isComparison) {
                const relation = match (name) { "simdEqual" => Tok.EqualEqual, "simdLess" => Tok.Less, _ => Tok.LessEqual };
                const (a, b) = (self.loadAs(first.plus(at), kind, shape.size, shape.isSigned), self.loadAs(second.plus(at), kind, shape.size, shape.isSigned));
                const test = shape.form == Form.Float ? self.compareFloats(conditionOf(relation, true), shape.size, a, b)
                    : self.compare(conditionOf(relation, shape.isSigned), shape.size, a, b);
                const zero = self.constant(bits, 0);
                const wide = bits == Type.Long ? self.extend(Type.Long, test, 4, false) : test;
                done = self.compute(Do.Subtract, bits, zero, wide);
            } else {
                const a = self.loadAs(first.plus(at), bits, shape.size, shape.isSigned);
                const b = total > 1 && !isShift ? self.loadAs(second.plus(at), bits, shape.size, false) : 0 as u32;
                match (name) {
                    "simdAnd" => { done = self.compute(Do.And, bits, a, b); },
                    "simdOr" => { done = self.compute(Do.Or, bits, a, b); },
                    "simdNot" => {
                        const all = self.constant(bits, ALL);
                        done = self.compute(Do.Xor, bits, a, all);
                    },
                    "simdSelect" => {
                        // Bits of the third one where the mask has none.
                        const other = self.loadAs(third.plus(at), bits, shape.size, false);
                        const change = self.compute(Do.Xor, bits, b, other);
                        const kept = self.compute(Do.And, bits, change, a);
                        done = self.compute(Do.Xor, bits, kept, other);
                    },
                    "simdShiftLeft" => { done = self.compute(Do.ShiftLeft, bits, a, distance); },
                    "simdShiftRight" => { done = self.compute(shape.isSigned ? Do.ShiftRight : Do.ShiftRightUnsigned, bits, a, distance); },
                    _ => { self.refuse(name); return; },
                }
            }
            self.storeAs(holder.plus(at), done, shape.size);
        }
        self.keepFrom(body, i.dest, holder);
    }
}

// A part of a value that a call passes in one register.
struct Part {
    location: u32;
    offset: usize;
    size: usize;
    type: Type;
}

function integerDo(operation: Operation): Do {
    return match (operation) {
        Add => Do.Add, Subtract => Do.Subtract, Multiply => Do.Multiply, MultiplyHigh => Do.MultiplyHigh, And => Do.And, Or => Do.Or, Xor => Do.Xor,
        ShiftLeft => Do.ShiftLeft, ShiftRight => Do.ShiftRight, ShiftRightUnsigned => Do.ShiftRightUnsigned,
    };
}

function floatDo(operation: FloatOperation): Do {
    return match (operation) { Add => Do.FloatAdd, Subtract => Do.FloatSubtract, Multiply => Do.FloatMultiply, Divide => Do.FloatDivide };
}
