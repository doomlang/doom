// Finds out what an async function has to keep while it waits.
//
// When it waits, it returns to its caller, and its stack is gone. Only what it
// still needs afterwards has to move to the heap. Everything else can live in
// registers, as in any other function.
import { Body, Instruction, Op, OperandKind, Projection } from "./mir.dm";

// What an async function keeps.
export struct Waiting {
    // Locals with a fixed place on the heap, because they have an address or
    // need to be destroyed.
    isFixed: Vector<bool>;
    // Other locals that are needed after each place where it waits.
    needed: Vector<Vector<u32>>;
}

struct Finder {
    body: &Body;
    isBorrowed: &Vector<bool>;
    // Whether each local could hold something here.
    isSet: Vector<bool>;
    labels: Vector<Vector<bool>>;
    isChanged: bool;
}

// `isLarge` marks locals that are too large to copy them whenever the function
// waits.
export function findWaiting(body: &Body, isBorrowed: &Vector<bool>, isLarge: &Vector<bool>): Waiting {
    const count = body.locals.length;
    let finder = Finder { body: body, isBorrowed: isBorrowed, isSet: Vector.filled(false, count), labels: Vector.new(), isChanged: true };
    let out = Waiting { isFixed: Vector.filled(false, count), needed: Vector.new() };

    // Values that could still be there.
    finder.restart();
    while (finder.isChanged) {
        finder.isChanged = false;
        finder.isSet = Vector.filled(false, count);
        for (const i of &body.code) {
            finder.forward(*i);
            if (i.op != Op.Suspend) { continue; }
            for (const n of 0..count) {
                if (finder.isSet[n] && (isBorrowed[n] || body.locals[n].needsDrop)) { out.isFixed[n] = true; }
            }
        }
    }

    // Values that somebody reads later.
    finder.restart();
    while (finder.isChanged) {
        finder.isChanged = false;
        finder.isSet = Vector.filled(false, count);
        out.needed.clear();
        for (let n = body.code.length; n > 0; n -= 1) {
            finder.backward(body.code[n - 1]);
            if (body.code[n - 1].op != Op.Suspend) { continue; }
            let list = Vector<u32>.new();
            for (const local of 0..count) {
                if (!finder.isSet[local] || isBorrowed[local] || body.locals[local].needsDrop) { continue; }
                if (isLarge[local]) { out.isFixed[local] = true; } else { list.push(local as u32); }
            }
            out.needed.push(list);
        }
    }
    out.needed.asMutSlice().reverse();

    // Every call brings its own parameters.
    for (const n of 1..body.parameters as usize + 1) { out.isFixed[n] = false; }
    for (const list of out.needed.iterateMut()) { list.retain((local) => *local == 0 || *local > body.parameters); }
    return out;
}

extend Finder {
    private function restart(self: &mut Finder): void {
        self.labels.clear();
        for (const _ of 0..self.body.labels.length) { self.labels.push(Vector.filled(false, self.body.locals.length)); }
        self.isChanged = true;
    }

    private function join(self: &mut Finder, label: u32): void {
        for (const n of 0..self.isSet.length) {
            if (!self.isSet[n] || self.labels[label][n]) { continue; }
            self.labels[label][n] = true;
            self.isChanged = true;
        }
    }

    // Locals whose value ends here, then locals that get one.
    private function forward(self: &mut Finder, i: Instruction): void {
        const body = self.body;
        match (i.op) {
            Label => {
                self.join(i.a);
                self.isSet = self.labels[i.a].clone();
                return;
            },
            Jump => { self.join(i.a); self.isSet = Vector.filled(false, self.isSet.length); return; },
            Branch => { self.join(i.b); return; },
            Return | Unreachable => { self.isSet = Vector.filled(false, self.isSet.length); return; },
            End => { self.isSet[i.a] = false; return; },
            Drop => { self.isSet[body.place(i.dest).local] = false; return; },
            _ => {},
        }
        for (const id of operandsOf(body, i).intoIterator()) {
            const operand = body.operand(id);
            if (operand.kind != OperandKind.Move) { continue; }
            const place = body.place(operand.value as u32);
            if (!place.isGlobal && place.count == 0 && body.locals[place.local].needsDrop) { self.isSet[place.local] = false; }
        }
        if (i.op == Op.Borrow) { self.mark(i.a); }
        if (i.dest != 0) { self.mark(i.dest); }
    }

    private function backward(self: &mut Finder, i: Instruction): void {
        const body = self.body;
        match (i.op) {
            Label => { self.join(i.a); return; },
            Jump => { self.isSet = self.labels[i.a].clone(); return; },
            Return => { self.isSet = Vector.filled(false, self.isSet.length); self.isSet[0] = true; return; },
            Unreachable | Trap => { self.isSet = Vector.filled(false, self.isSet.length); return; },
            Branch => { for (const n of 0..self.isSet.length) { if (self.labels[i.b][n]) { self.isSet[n] = true; } } },
            End => { self.isSet[i.a] = false; return; },
            Live | Empty => { return; },
            _ => {},
        }
        if (i.dest != 0) {
            const place = body.place(i.dest);
            if (!place.isGlobal && place.count == 0 && i.op != Op.Drop && i.op != Op.DropValue) { self.isSet[place.local] = false; } else { self.mark(i.dest); }
        }
        if (i.op == Op.Borrow || i.op == Op.Tag) { self.mark(i.a); }
        for (const id of operandsOf(body, i).intoIterator()) {
            const operand = body.operand(id);
            if (operand.kind == OperandKind.Copy || operand.kind == OperandKind.Move) { self.mark(operand.value as u32); }
        }
    }

    // A place and the indexes in it.
    private function mark(self: &mut Finder, id: u32): void {
        const place = self.body.place(id);
        const isCapture = place.count > 0 && self.body.step(place, 0).kind == Projection.Capture;
        if (!place.isGlobal && !isCapture) { self.isSet[place.local] = true; }
        for (const n of 0..place.count) {
            const step = self.body.step(place, n);
            if (step.kind != Projection.Index) { continue; }
            const operand = self.body.operand(step.index);
            if (operand.kind == OperandKind.Copy || operand.kind == OperandKind.Move) { self.mark(operand.value as u32); }
        }
    }
}

// The operands of an instruction, without the indexes in their places.
function operandsOf(body: &Body, i: Instruction): Vector<u32> {
    const (single, list): (Vector<u32>, u32) = match (i.op) {
        Assign | Unary | Cast | MakeDyn | TrapUnless | Branch => (Vector.from([i.a]), 0),
        Binary | CheckIndex => (Vector.from([i.a, i.b]), 0),
        Slice => (Vector.from([i.a, i.b, i.c]), 0),
        Aggregate => (Vector.new(), i.a),
        Call | Intrinsic => (Vector.new(), i.b),
        CallValue | CallMethod => (Vector.from([i.a]), i.b),
        MakeClosure => (Vector.from([i.b]), i.c),
        _ => (Vector.new(), 0),
    };
    let out = single;
    for (const n of 0..body.count(list)) { out.push(body.item(list, n)); }
    return out;
}
