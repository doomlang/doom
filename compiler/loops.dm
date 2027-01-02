// Moves work out of loops.
import { Do, End, Graph, isPure, Loops, Paths, Type, Value } from "./graph.dm";
import { sharedSlots } from "./simplify.dm";

// What a loop can write to.
struct Written {
    isAnything: bool;
    slots: Vector<bool>;
}

// Compute what is the same in every round once, before the loop. Returns
// whether anything moved. The graph can have more blocks afterwards.
export function hoist(graph: &mut Graph): bool {
    const paths = Paths.new(graph);
    let loops = Loops.new(graph, &paths);
    if (loops.list.isEmpty()) { return false; }
    const isShared = sharedSlots(graph);
    let isChanged = false;
    // Inner loops first, so that values can leave several of them.
    for (let n = loops.list.length; n > 0; n -= 1) { if (hoistFrom(graph, &paths, &mut loops, n as u32 - 1, &isShared)) { isChanged = true; } }
    return isChanged;
}

function hoistFrom(graph: &mut Graph, paths: &Paths, loops: &mut Loops, own: u32, isShared: &Vector<bool>): bool {
    const header = loops.list[own].header;
    const isInside = (block: u32): bool => (block as usize) < loops.of.length && loops.contains(own, block);
    let blocks = Vector<u32>.new();
    for (const block of &paths.order) { if (isInside(*block)) { blocks.push(*block); } }
    const written = writesOf(graph, &blocks, isShared);
    const ends = graph.blocks[header].from.iterate().filter((block) => isInside(**block)).map((block) => *block).collect();

    let isMoved = Vector.filled(false, graph.values.length);
    let moved = Vector<u32>.new();
    let inputs = Vector<u32>.new();
    // Whether the loop gets to this place in its first round, whatever
    // happens, and nobody noticed anything until then.
    let isCertain = true;
    for (const block of &blocks) {
        if (isCertain && !ends.iterate().every((end) => paths.dominates(*block, *end))) { isCertain = false; }
        for (const id of &graph.blocks[*block].code) {
            const value = graph.values[*id];
            if (value.op == Do.Phi || value.op == Do.Nothing) { continue; }
            graph.inputs(*id, &mut inputs);
            const isSame = inputs.iterate().every((input) => isMoved[*input] || !isInside(graph.values[*input].block));
            const canMove = isSame && (isPure(value.op) && canRunAnywhere(&*graph, value) || value.op == Do.Load && (isCertain || isInSlot(&*graph, value)) && !isWritten(&*graph, value, &written, isShared)
                || isCheck(value.op) && isCertain);
            if (canMove) {
                isMoved[*id] = true;
                moved.push(*id);
            } else if (!isPure(value.op) && value.op != Do.Load) {
                isCertain = false;
            }
        }
        // After a branch, the loop may be over.
        const last = &graph.blocks[*block];
        if (last.end == End.Branch && (!isInside(last.yes) || !isInside(last.no))) { isCertain = false; }
    }
    if (moved.isEmpty()) { return false; }
    const before = entrance(graph, header, isInside);
    // A new block is inside of the loops around this one, which come next.
    while (loops.of.length <= before as usize) { loops.of.push(loops.list[own].parent); }
    for (const id of &moved) {
        graph.values[*id].block = before;
        // This was only true inside of the loop.
        if (graph.values[*id].op == Do.Add || graph.values[*id].op == Do.Subtract || graph.values[*id].op == Do.Multiply) { graph.values[*id].kind = 0; }
    }
    for (const block of &blocks) { graph.blocks[*block].code.retain((id) => !isMoved[*id]); }
    graph.blocks[before].code.append(&moved);
    return true;
}

// Reading a variable of this function is always possible.
function isInSlot(graph: &Graph, load: Value): bool {
    const base = graph.values[load.a];
    if (base.op != Do.Slot || load.b != 0) { return false; }
    const (size, first) = (graph.slots[base.a].size as u64, base.number.wrappingAdd(load.number));
    return first < size && load.size as u64 <= size - first;
}

function isCheck(op: Do): bool {
    return op == Do.TrapIf || op == Do.TrapIndex || op == Do.AddChecked || op == Do.SubtractChecked || op == Do.MultiplyChecked;
}

// Some processors stop the program when they divide by zero.
function canRunAnywhere(graph: &Graph, value: Value): bool {
    if (value.op != Do.Divide && value.op != Do.Remainder) { return true; }
    const divisor = graph.values[value.b];
    const all: u64 = divisor.type == Type.Short ? 0xFFFFFFFF : 0xFFFFFFFFFFFFFFFF;
    return divisor.op == Do.Constant && divisor.number != 0 && divisor.number != all;
}

function writesOf(graph: &Graph, blocks: &Vector<u32>, isShared: &Vector<bool>): Written {
    let out = Written { isAnything: false, slots: Vector.filled(false, graph.slots.length) };
    for (const block of blocks) {
        for (const id of &graph.blocks[*block].code) {
            const value = graph.values[*id];
            match (value.op) {
                Call | CallPointer | Atomic | Fence => { out.isAnything = true; },
                Store | Copy | Clear => {
                    const base = graph.values[value.a];
                    if (base.op == Do.Slot) { out.slots[base.a] = true; }
                    if (base.op != Do.Slot || isShared[base.a]) { out.isAnything = true; }
                },
                _ => {},
            }
            if (value.isVolatile) { out.isAnything = true; }
        }
    }
    return out;
}

function isWritten(graph: &Graph, load: Value, written: &Written, isShared: &Vector<bool>): bool {
    if (load.isVolatile) { return true; }
    const base = graph.values[load.a];
    if (base.op == Do.Slot) { return written.slots[base.a] || isShared[base.a] && written.isAnything; }
    return written.isAnything;
}

// The block that leads to a loop, and nowhere else.
export function entrance(graph: &mut Graph, header: u32, isInside: (u32) => bool): u32 {
    let outside = Vector<usize>.new();
    for (const n of 0..graph.blocks[header].from.length) { if (!isInside(graph.blocks[header].from[n])) { outside.push(n); } }
    if (outside.length == 1) {
        const before = graph.blocks[header].from[outside[0]];
        if (graph.blocks[before].end == End.Jump) { return before; }
    }
    const before = graph.addBlock();
    graph.jump(before, header);
    const from = graph.blocks[header].from.clone();
    for (const n of &outside) {
        const other = from[*n];
        graph.blocks[before].from.push(other);
        const block = &mut graph.blocks[other];
        if (block.yes == header) { block.yes = before; }
        if (block.end == End.Branch && block.no == header) { block.no = before; }
    }
    // Choices between ways from outside happen in the new block now.
    let code = Vector<u32>.new();
    for (const id of graph.blocks[header].code.clone().intoIterator()) {
        const value = graph.values[id];
        if (value.op != Do.Phi) { continue; }
        const list = graph.lists[value.list].clone();
        let (given, kept) = (Vector<u32>.new(), Vector<u32>.new());
        for (const n of 0..list.length) { if (outside.contains(&n)) { given.push(list[n]); } else { kept.push(list[n]); } }
        let choice = given[0];
        if (given.length > 1) {
            const own = graph.addList(given);
            choice = graph.create(Value { ...value, list: own, block: before });
            code.push(choice);
        }
        kept.push(choice);
        graph.lists[value.list] = kept;
    }
    graph.blocks[before].code = code;
    let kept = Vector<u32>.new();
    for (const n of 0..from.length) { if (!outside.contains(&n)) { kept.push(from[n]); } }
    kept.push(before);
    graph.blocks[header].from = kept;
    return before;
}
