// The form of a function that the optimizer works with.
//
// A function is a graph of blocks. Every value is computed in one place and
// never changes, and a `Phi` at the start of a block chooses between values
// of the blocks before it. Variables that need an address live in slots on
// the stack, and everything else lives in values.
//
// Integers of up to four bytes are in the lower half of a register, extended
// to four bytes by their sign. Nobody knows what is in the upper half.
import { Condition } from "./machine.dm";

export enum Do implements Equal {
    Nothing,
    // Values without operands
    Constant,      // number
    Float,         // the bits in number
    Parameter,     // what the caller left at location number
    Slot,          // address of slot a, and number bytes behind it
    Address,       // address of the symbol with key number, another library has it when kind is 1
    Text,          // address of the characters of symbol a
    Written,       // address of the text with the position of syntax node number
    // Memory. Addresses are a + number, and a + (b << kind) + number for loads
    Load,          // size bytes at a
    Store,         // size bytes of b to a. With an index c: a + (c << kind) + number
    Copy,          // number bytes from b to a
    Clear,         // number bytes at a become zero
    // Integers
    Add, Subtract, Multiply, MultiplyHigh, And, Or, Xor, ShiftLeft, ShiftRight, ShiftRightUnsigned,
    Divide, Remainder,
    // These stop the program if the result does not fit size bytes.
    AddChecked, SubtractChecked, MultiplyChecked,
    Extend,        // the lower size bytes of a
    Narrow,        // the lower half of a
    Compare,       // whether condition kind holds between size bytes of a and b
    Choose,        // a is not zero ? b : c
    Increment,     // b, and one more if a is not zero
    CountBits,     // kind is a BitCount
    SwapBytes,     // the lower size bytes of a in the other order
    RotateRight,   // a by number bits
    TakeBits,      // number bits of a, which has size bytes, from bit kind on
    // Floats
    FloatAdd, FloatSubtract, FloatMultiply, FloatDivide, FloatNegate,
    Root, Absolute, Floor, Ceiling, Truncate, Round,
    CompareFloats, // floats of size bytes
    Convert,       // between the sizes of floats
    FromInteger,   // size bytes of a
    ToInteger,     // from a float with 64 bits
    FromBits, ToBits,
    // Vectors of 16 bytes with numbers of size bytes
    Lanes,         // a and b, kind is a LaneWork
    ShiftLanes,    // every number of a by b, to the left if kind is 0
    Spread,        // a in every place
    JoinLanes,     // a in the first place, and b in the second
    TakeLane,      // the number of a in place kind
    SumLanes,      // all numbers of a, or the smallest or largest of them, kind is a LaneWork
    SumPairs,      // numbers that are next to each other, until they have kind bytes
    AnyLane,       // whether any bit of a is set, for numbers with all bits or none
    // Calls. Lists alternate between locations and values
    Call,          // the symbol with key number
    CallPointer,   // the function at address a
    Result,        // what call a left at location number
    // Failures. The place is c if a caller gave it, and the syntax node otherwise
    TrapIf,        // message number if a is not zero
    TrapIndex,     // unless a < b
    Trap,          // message number, always
    // Threads
    Atomic,        // kind is an Atomic, on size bytes at a with b and c
    Fence,
    Phi,           // one value of the list for each block before this one
}

export enum Type implements Equal { None, Short, Long, Single, Double, Vector }

export struct Value implements Equal {
    op: Do;
    type: Type;
    kind: u8;
    size: u8;
    isSigned: bool;
    // Nobody may remove or move this access to memory.
    isVolatile: bool;
    a: u32;
    b: u32;
    c: u32;
    list: u32;
    number: u64;
    node: u32;
    block: u32;
}

// How a block ends.
export enum End {
    None,
    Jump,    // to yes
    Branch,  // to yes if test is not zero, and to no otherwise
    Return,  // with the locations and values of a list
    Stop,    // never
}

export struct Block implements Clone {
    code: Vector<u32>;
    from: Vector<u32>;
    end: End;
    test: u32;
    yes: u32;
    no: u32;
    list: u32;
}

export struct Room {
    size: usize;
    align: usize;
    // It consists of vectors with 16 bytes.
    hasVectors: bool;
}

// Where calls pass values. General registers have their numbers, and vector
// registers follow. Places on the stack have a size and a distance.
export const FLOATS: u32 = 32;
export const ON_STACK: u32 = 1 << 30;

export function onStack(offset: usize, size: usize): u32 { return ON_STACK | size as u32 << 24 | offset as u32; }

export function stackOffset(location: u32): usize { return (location & 0xFFFFFF) as usize; }

export function stackSize(location: u32): usize { return (location >> 24 & 31) as usize; }

export const NOTHING: Value = Value {
    op: Do.Nothing, type: Type.None, kind: 0, size: 0, isSigned: false, isVolatile: false, a: 0, b: 0, c: 0, list: 0, number: 0, node: 0, block: 0,
};

export struct Graph implements Clone {
    values: Vector<Value>;
    // The first list is empty.
    lists: Vector<Vector<u32>>;
    // The first block starts the function and comes after no other.
    blocks: Vector<Block>;
    slots: Vector<Room>;
    messages: Vector<str>;

    function new(): Graph {
        let graph = Graph { values: Vector.new(), lists: Vector.new(), blocks: Vector.new(), slots: Vector.new(), messages: Vector.new() };
        graph.values.push(NOTHING);
        graph.lists.push(Vector.new());
        graph.addBlock();
        return graph;
    }

    function addBlock(self: &mut Graph): u32 {
        self.blocks.push(Block { code: Vector.new(), from: Vector.new(), end: End.None, test: 0, yes: 0, no: 0, list: 0 });
        return self.blocks.length as u32 - 1;
    }

    function addSlot(self: &mut Graph, size: usize, align: usize): u32 {
        self.slots.push(Room { size: size, align: align, hasVectors: false });
        return self.slots.length as u32 - 1;
    }

    function addList(self: &mut Graph, items: Vector<u32>): u32 {
        if (items.isEmpty()) { return 0; }
        self.lists.push(items);
        return self.lists.length as u32 - 1;
    }

    // The number of a message.
    function message(self: &mut Graph, text: str): u64 {
        const known = self.messages.iterate().findIndex((item) => *item == text);
        if (known != null) { return known! as u64; }
        self.messages.push(text);
        return self.messages.length as u64 - 1;
    }

    // Create a value without a place in the code.
    function create(self: &mut Graph, value: Value): u32 {
        self.values.push(value);
        return self.values.length as u32 - 1;
    }

    function append(self: &mut Graph, block: u32, value: Value): u32 {
        const id = self.create(value);
        self.values[id].block = block;
        self.blocks[block].code.push(id);
        return id;
    }

    function jump(self: &mut Graph, from: u32, to: u32): void {
        const block = &mut self.blocks[from];
        block.end = End.Jump;
        block.yes = to;
    }

    function branch(self: &mut Graph, from: u32, test: u32, yes: u32, no: u32): void {
        const block = &mut self.blocks[from];
        block.end = End.Branch;
        block.test = test;
        block.yes = yes;
        block.no = no;
    }

    // Find the blocks before each block. Nothing may have a `Phi` yet.
    function connect(self: &mut Graph): void {
        for (const block of self.blocks.iterateMut()) { block.from.clear(); }
        for (const id of 0..self.blocks.length as u32) {
            const (end, yes, no) = (self.blocks[id].end, self.blocks[id].yes, self.blocks[id].no);
            if (end == End.Jump || end == End.Branch) { self.blocks[yes].from.push(id); }
            if (end == End.Branch) { self.blocks[no].from.push(id); }
        }
    }

    // Values that another one uses, in any order.
    function inputs(self: &Graph, id: u32, out: &mut Vector<u32>): void {
        out.clear();
        const value = self.values[id];
        if (hasFirst(value.op) && value.a != 0) { out.push(value.a); }
        if (value.b != 0) { out.push(value.b); }
        if (value.c != 0) { out.push(value.c); }
        if (value.list == 0) { return; }
        const list = &self.lists[value.list];
        if (value.op == Do.Phi) { out.append(list); return; }
        for (let n: usize = 1; n < list.length; n += 2) { out.push(list[n]); }
    }

    // Replace values by others wherever they are used. Zero in the map means
    // that a value stays.
    function rename(self: &mut Graph, map: &Vector<u32>): void {
        for (const n of 0..self.blocks.length) {
            for (const k of 0..self.blocks[n].code.length) {
                const id = self.blocks[n].code[k];
                self.renameInputs(id, map);
            }
            const (test, list) = (self.blocks[n].test, self.blocks[n].list);
            self.blocks[n].test = renamed(map, test);
            if (list != 0) { for (let k: usize = 1; k < self.lists[list].length; k += 2) { self.lists[list][k] = renamed(map, self.lists[list][k]); } }
        }
    }

    function renameInputs(self: &mut Graph, id: u32, map: &Vector<u32>): void {
        const value = self.values[id];
        if (hasFirst(value.op)) { self.values[id].a = renamed(map, value.a); }
        self.values[id].b = renamed(map, value.b);
        self.values[id].c = renamed(map, value.c);
        if (value.list == 0) { return; }
        const isPhi = value.op == Do.Phi;
        const list = &mut self.lists[value.list];
        for (let n: usize = isPhi ? 0 : 1; n < list.length; n += isPhi ? 1 : 2) { list[n] = renamed(map, list[n]); }
    }

    // How often every value is used.
    function uses(self: &Graph): Vector<u32> {
        let out = Vector.filled(0 as u32, self.values.length);
        let inputs = Vector<u32>.new();
        for (const block of &self.blocks) {
            for (const id of &block.code) {
                self.inputs(*id, &mut inputs);
                for (const other of &inputs) { out[*other] += 1; }
            }
            out[block.test] += 1;
            if (block.list != 0) {
                const list = &self.lists[block.list];
                for (let n: usize = 1; n < list.length; n += 2) { out[list[n]] += 1; }
            }
        }
        return out;
    }

    // How many instructions the function has, more or less. What happens before
    // the program stops counts less.
    function weight(self: &Graph): usize {
        let out: usize = 0;
        for (const block of 0..self.blocks.length as u32) { out += self.weightOf(block); }
        return out;
    }

    function weightOf(self: &Graph, id: u32): usize {
        const block = &self.blocks[id];
        let out: usize = block.end == End.Branch ? 1 : 0;
        for (const id of &block.code) {
            const value = self.values[*id];
            out += match (value.op) {
                Constant | Float | Parameter | Slot | Result | Narrow | Phi | Nothing | Text | Written | Address => 0,
                Call | CallPointer => 2 + self.lists[value.list].length / 2,
                TrapIndex | TrapIf | AddChecked | SubtractChecked | MultiplyChecked => 2,
                _ => 1,
            };
        }
        return block.end == End.Stop ? out / 4 : out;
    }
}

export function renamed(map: &Vector<u32>, id: u32): u32 {
    let at = id;
    while ((at as usize) < map.length && map[at] != 0) { at = map[at]; }
    return at;
}

// Whether `a` is a value, and not the number of something else.
export function hasFirst(op: Do): bool { return op != Do.Slot && op != Do.Text; }

// Whether a value is the same everywhere.
export function isFixed(op: Do): bool {
    return op == Do.Constant || op == Do.Float || op == Do.Slot || op == Do.Address || op == Do.Text || op == Do.Written;
}

// Whether a value only depends on its operands, and nobody notices if it is
// computed elsewhere, or not at all.
export function isPure(op: Do): bool {
    return match (op) {
        Constant | Float | Slot | Address | Text | Written => true,
        Add | Subtract | Multiply | MultiplyHigh | And | Or | Xor | ShiftLeft | ShiftRight | ShiftRightUnsigned | Divide | Remainder => true,
        Extend | Narrow | Compare | Choose | Increment | CountBits | SwapBytes | RotateRight | TakeBits => true,
        FloatAdd | FloatSubtract | FloatMultiply | FloatDivide | FloatNegate | Root | Absolute | Floor | Ceiling | Truncate | Round => true,
        CompareFloats | Convert | FromInteger | ToInteger | FromBits | ToBits | Lanes | ShiftLanes | Spread | JoinLanes | TakeLane | SumLanes | SumPairs | AnyLane => true,
        _ => false,
    };
}

// Whether a value can go away when nobody uses it.
export function canVanish(op: Do): bool { return isPure(op) || op == Do.Load || op == Do.Phi || op == Do.Parameter || op == Do.Result; }

export function isCall(op: Do): bool { return op == Do.Call || op == Do.CallPointer; }

export function conditionFrom(kind: u8): Condition { return CONDITIONS[kind]; }

const CONDITIONS: [Condition; 14] = [
    Condition.Equal, Condition.NotEqual, Condition.AboveEqual, Condition.Below, Condition.Negative, Condition.Positive, Condition.Overflow,
    Condition.NoOverflow, Condition.Above, Condition.BelowEqual, Condition.GreaterEqual, Condition.Less, Condition.Greater, Condition.LessEqual,
];

// How the blocks of a function relate to each other.
export struct Paths {
    // Blocks that the function can reach, each one before those it leads to,
    // except for loops.
    order: Vector<u32>;
    // Where each block is in this order. Others have the number NOWHERE.
    index: Vector<u32>;
    // The last block that every way to a block goes through.
    dominator: Vector<u32>;
    // Blocks that a block dominates have numbers within its range.
    private first: Vector<u32>;
    private last: Vector<u32>;

    function new(graph: &Graph): Paths {
        const count = graph.blocks.length;
        let out = Paths {
            order: Vector.new(), index: Vector.filled(NOWHERE, count), dominator: Vector.filled(NOWHERE, count), first: Vector.filled(0 as u32, count),
            last: Vector.filled(0 as u32, count),
        };
        // Walk down and note every block after everything it leads to.
        let stack = Vector<(u32, u32)>.from([(0, 0)]);
        let isSeen = Vector.filled(false, count);
        isSeen[0] = true;
        while (stack.pop() is Some((id, step))) {
            const block = &graph.blocks[id];
            const ways: u32 = match (block.end) { Jump => 1, Branch => 2, _ => 0 };
            if (step == ways) { out.order.push(id); continue; }
            stack.push((id, step + 1));
            // The second way first puts the first one right behind the block.
            const next = ways == 2 && step == 0 ? block.no : block.yes;
            if (isSeen[next]) { continue; }
            isSeen[next] = true;
            stack.push((next, 0));
        }
        out.order.asMutSlice().reverse();
        for (const n of 0..out.order.length) { out.index[out.order[n]] = n as u32; }

        out.dominator[0] = 0;
        let isChanged = true;
        while (isChanged) {
            isChanged = false;
            for (const n of 1..out.order.length) {
                const id = out.order[n];
                let best = NOWHERE;
                for (const before of &graph.blocks[id].from) {
                    if (out.index[*before] == NOWHERE || out.dominator[*before] == NOWHERE) { continue; }
                    best = best == NOWHERE ? *before : out.common(best, *before);
                }
                if (best != out.dominator[id]) { out.dominator[id] = best; isChanged = true; }
            }
        }
        out.number();
        return out;
    }

    private function common(self: &Paths, left: u32, right: u32): u32 {
        let (a, b) = (left, right);
        while (a != b) {
            while (self.index[a] > self.index[b]) { a = self.dominator[a]; }
            while (self.index[b] > self.index[a]) { b = self.dominator[b]; }
        }
        return a;
    }

    private function number(self: &mut Paths): void {
        // Children come after their dominator in the order, so sizes add up
        // from the end.
        let sizes = Vector.filled(1 as u32, self.index.length);
        for (let n = self.order.length - 1; n > 0; n -= 1) { sizes[self.dominator[self.order[n]]] += sizes[self.order[n]]; }
        let next = Vector.filled(0 as u32, self.index.length);
        self.first[0] = 0;
        self.last[0] = sizes[0] - 1;
        next[0] = 1;
        for (const n of 1..self.order.length) {
            const id = self.order[n];
            const parent = self.dominator[id];
            self.first[id] = next[parent];
            self.last[id] = next[parent] + sizes[id] - 1;
            next[parent] += sizes[id];
            next[id] = self.first[id] + 1;
        }
    }

    function isReached(self: &Paths, block: u32): bool { return self.index[block] != NOWHERE; }

    // Whether every way to the second block goes through the first one.
    function dominates(self: &Paths, block: u32, other: u32): bool {
        return self.first[block] <= self.first[other] && self.last[other] <= self.last[block];
    }
}

export const NOWHERE: u32 = 0xFFFFFFFF;

// A loop: blocks that lead back to the first of them, its header.
export struct Loop {
    header: u32;
    blocks: Vector<u32>;
    // The loop around this one.
    parent: u32;
    depth: u32;
}

export struct Loops {
    // Outer loops come before those inside of them.
    list: Vector<Loop>;
    // The innermost loop of each block.
    of: Vector<u32>;

    function new(graph: &Graph, paths: &Paths): Loops {
        let out = Loops { list: Vector.new(), of: Vector.filled(NOWHERE, graph.blocks.length) };
        for (const header of &paths.order) {
            let stack = Vector<u32>.new();
            for (const before of &graph.blocks[*header].from) { if (paths.isReached(*before) && paths.dominates(*header, *before)) { stack.push(*before); } }
            if (stack.isEmpty()) { continue; }
            const id = out.list.length as u32;
            const parent = out.of[*header];
            let blocks = Vector<u32>.from([*header]);
            out.of[*header] = id;
            while (stack.pop() is Some(block)) {
                if (out.of[block] == id) { continue; }
                out.of[block] = id;
                blocks.push(block);
                for (const before of &graph.blocks[block].from) { if (paths.isReached(*before)) { stack.push(*before); } }
            }
            const depth = parent == NOWHERE ? 1 as u32 : out.list[parent].depth + 1;
            out.list.push(Loop { header: *header, blocks: blocks, parent: parent, depth: depth });
        }
        return out;
    }

    function depth(self: &Loops, block: u32): u32 { return self.of[block] == NOWHERE ? 0 : self.list[self.of[block]].depth; }

    // Whether a block is in a loop, or in one inside of it.
    function contains(self: &Loops, loop: u32, block: u32): bool {
        let at = self.of[block];
        while (at != NOWHERE) {
            if (at == loop) { return true; }
            at = self.list[at].parent;
        }
        return false;
    }
}

// How many bytes a register of a type holds.
export function sizeOfType(type: Type): u8 { return match (type) { Vector => 16, Long | Double => 8, _ => 4 }; }
