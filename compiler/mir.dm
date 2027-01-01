// A function body as a linear list of instructions over typed places.
//
// Operands and places are numbered per body, and 0 means "none". Labels mark
// jump targets. Values are moved or copied explicitly, and `Drop` tests a
// flag that `Live` sets and moves clear.
export enum Op {
    Assign,       // dest = a
    Unary,        // dest = kind a
    Binary,       // dest = a kind b, trapping on overflow
    Cast,         // dest = a as type of dest
    Borrow,       // dest = &place a, mutable when kind is 1
    Aggregate,    // dest = fields from list a, variant kind - 1
    Slice,        // dest = a[b..c]
    Tag,          // dest = discriminant of place a
    Call,         // dest = instance a (list b)
    CallValue,    // dest = operand a (list b), c is 1 if the function ends with the call
    CallMethod,   // dest = slot c of dynamic operand a (list b)
    Intrinsic,    // dest = symbol a (list b), type arguments in list c
                  // With kind 1, the result keeps what the value borrows
    MakeClosure,  // dest = instance a with environment operand b, borrowing the references in
                  // list c, or owning the values in list c when kind is 1
    MakeDyn,      // dest = operand a with method table b
    CheckIndex,   // trap unless a < b
    Trap,         // stop with message symbol a
    TrapUnless,   // stop with message symbol b unless a holds
    Live,         // the local place dest now owns a value
    Empty,        // the local place dest has no value yet
    Drop,         // destroy place dest if it still owns a value
    DropValue,    // destroy the value in place dest
    End,          // local a goes out of scope
    Label,        // a
    Jump,         // label a
    Branch,       // fall through when a holds, otherwise go to label b
    Suspend,      // leave an async function with null and continue here when it is polled again
    Return,
    Unreachable,
}

export struct Instruction {
    op: Op;
    kind: u32;
    dest: u32;
    a: u32;
    b: u32;
    c: u32;
    // Syntax node for diagnostics and trap locations.
    node: u32;
}

export enum OperandKind {
    None,
    Copy,     // place
    Move,     // place
    Integer,  // two's complement bits, also used for booleans
    Float,    // text symbol
    Text,     // text symbol
    CText,    // text symbol
    Zero,     // all-zero value such as null
}

export struct Operand {
    kind: OperandKind;
    type: u32;
    value: u64;
}

export enum Projection {
    Dereference,
    Field,     // index
    Payload,   // index, variant
    Index,     // operand holding the index, already checked
    Capture,   // index of a pointer in a closure environment
}

export struct Step {
    kind: Projection;
    index: u32;
    variant: u32;
    // Type of the place after this step.
    type: u32;
}

export struct Place {
    // Index of a local, or a global when `isGlobal` holds.
    local: u32;
    first: u32;
    count: u32;
    type: u32;
    isGlobal: bool;
}

export struct Local {
    name: u32;
    type: u32;
    node: u32;
    mutable: bool;
    // Holds a value for the rest of one statement.
    temporary: bool;
    needsDrop: bool;
}

export struct Body implements Clone {
    locals: Vector<Local>;
    places: Vector<Place>;
    steps: Vector<Step>;
    operands: Vector<Operand>;
    lists: Vector<u32>;
    code: Vector<Instruction>;
    // Whether each label has a jump to it.
    labels: Vector<bool>;
    parameters: u32;
    result: u32;
    // The body of an async function, whose locals outlive a call.
    resumable: bool;
    // How many captures a closure that runs once moves into its locals.
    taken: u32;
    // Names and types of the captures of a closure, for debuggers.
    captures: Vector<(u32, u32)>;

    function new(result: u32): Body {
        let body = Body {
            locals: Vector.new(),
            places: Vector.new(),
            steps: Vector.new(),
            operands: Vector.new(),
            lists: Vector.new(),
            code: Vector.new(),
            labels: Vector.new(),
            parameters: 0,
            result: result,
            resumable: false,
            taken: 0,
            captures: Vector.new(),
        };
        body.places.push(Place { local: 0, first: 0, count: 0, type: 0, isGlobal: false });
        body.operands.push(Operand { kind: OperandKind.None, type: 0, value: 0 });
        body.lists.push(0);
        return body;
    }

    function operand(self: &Body, id: u32): Operand {
        return self.operands[id as usize];
    }

    function place(self: &Body, id: u32): Place {
        return self.places[id as usize];
    }

    function step(self: &Body, place: Place, index: u32): Step {
        return self.steps[(place.first + index) as usize];
    }

    // Whether two places mean the same variable, and the same part of it.
    function isSamePlace(self: &Body, left: u32, right: u32): bool {
        if (left == right) { return true; }
        const (a, b) = (self.place(left), self.place(right));
        if (a.local != b.local || a.isGlobal != b.isGlobal || a.count != b.count) { return false; }
        return (0..a.count).every((i) => {
            const (first, second) = (self.step(a, i), self.step(b, i));
            return first.kind == second.kind && first.index == second.index && first.variant == second.variant;
        });
    }

    function count(self: &Body, list: u32): u32 {
        return self.lists[list as usize];
    }

    function item(self: &Body, list: u32, index: u32): u32 {
        return self.lists[(list + 1 + index) as usize];
    }

    // Whether the first steps of a place lead to another place.
    function isPrefix(self: &Body, place: Place, count: u32, other: Place): bool {
        if (other.local != place.local || other.isGlobal != place.isGlobal || other.count < count) { return false; }
        for (const i of 0..count) {
            const left = self.step(place, i);
            const right = self.step(other, i);
            if (left.kind != right.kind || left.index != right.index || left.variant != right.variant) { return false; }
        }
        return true;
    }

    // Whether a place lies inside a local without following pointers.
    function isOwned(self: &Body, place: Place): bool {
        if (place.isGlobal) { return false; }
        for (const i of 0..place.count) {
            const kind = self.step(place, i).kind;
            if (kind != Projection.Field && kind != Projection.Payload) { return false; }
        }
        return true;
    }

    function addList(self: &mut Body, items: []u32): u32 {
        if (items.length == 0) { return 0; }
        const id = self.lists.length as u32;
        self.lists.push(items.length as u32);
        self.lists.append(items);
        return id;
    }

    function addOperand(self: &mut Body, kind: OperandKind, type: u32, value: u64): u32 {
        self.operands.push(Operand { kind: kind, type: type, value: value });
        return self.operands.length as u32 - 1;
    }

    // Extend a place by one step.
    function project(self: &mut Body, base: u32, kind: Projection, index: u32, variant: u32, type: u32): u32 {
        const from = self.places[base as usize];
        const first = self.steps.length as u32;
        for (const i of 0..from.count) {
            const step = self.steps[(from.first + i) as usize];
            self.steps.push(step);
        }
        self.steps.push(Step { kind: kind, index: index, variant: variant, type: type });
        self.places.push(Place {
            local: from.local, first: first, count: from.count + 1, type: type, isGlobal: from.isGlobal,
        });
        return self.places.length as u32 - 1;
    }
}
