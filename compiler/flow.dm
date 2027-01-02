// Changes the blocks of a graph: removes what nobody reaches or needs, joins
// blocks that follow each other, and copies short blocks to those before them
// when that decides a branch or shortens a loop.
import { answerBetween, Question } from "./answers.dm";
import { canVanish, conditionFrom, Do, End, Graph, hasFirst, Loops, isFixed, NOTHING, Paths, sizeOfType, Type, Value } from "./graph.dm";
import { entrance } from "./loops.dm";
import { sharedSlots } from "./simplify.dm";
import { replace } from "std/memory";

// Blocks with more instructions are not copied.
const LONGEST_COPY: usize = 12;
const LONGEST_HEADER: usize = 24;

// Remove what has no effect.
export function sweep(graph: &mut Graph): void {
    const isShared = sharedSlots(graph);
    let isLoaded = isShared.clone();
    for (const block of &graph.blocks) {
        for (const id of &block.code) {
            const value = graph.values[*id];
            const from = match (value.op) { Load => value.a, Copy => value.b, _ => 0 };
            if (from != 0 && graph.values[from].op == Do.Slot) { isLoaded[graph.values[from].a] = true; }
        }
    }
    // Nobody reads what these write.
    const isLost = (value: Value): bool => {
        if (value.op != Do.Store && value.op != Do.Copy && value.op != Do.Clear || value.isVolatile) { return false; }
        const base = graph.values[value.a];
        return base.op == Do.Slot && !isLoaded[base.a];
    };
    let isNeeded = Vector.filled(false, graph.values.length);
    let open = Vector<u32>.new();
    for (const block of &graph.blocks) {
        for (const id of &block.code) {
            const value = graph.values[*id];
            if (value.op != Do.Nothing && (!canVanish(value.op) || value.isVolatile) && !isLost(value)) { isNeeded[*id] = true; open.push(*id); }
        }
        if (block.test != 0 && !isNeeded[block.test]) { isNeeded[block.test] = true; open.push(block.test); }
        if (block.list == 0) { continue; }
        const list = &graph.lists[block.list];
        for (let n: usize = 1; n < list.length; n += 2) { if (!isNeeded[list[n]]) { isNeeded[list[n]] = true; open.push(list[n]); } }
    }
    let inputs = Vector<u32>.new();
    while (open.pop() is Some(id)) {
        graph.inputs(id, &mut inputs);
        for (const other of &inputs) {
            if (isNeeded[*other]) { continue; }
            isNeeded[*other] = true;
            open.push(*other);
        }
    }
    for (const block of graph.blocks.iterateMut()) { block.code.retain((id) => isNeeded[*id]); }
}

// Forget that one block leads to another.
export function disconnect(graph: &mut Graph, from: u32, to: u32): void {
    const at = graph.blocks[to].from.iterate().findIndex((id) => *id == from) ?? return;
    graph.blocks[to].from.removeAt(at);
    for (const n of 0..graph.blocks[to].code.length) {
        const value = graph.values[graph.blocks[to].code[n]];
        if (value.op == Do.Phi) { graph.lists[value.list].removeAt(at); }
    }
}

function hasPhi(graph: &Graph, block: u32): bool { return graph.blocks[block].code.iterate().some((id) => graph.values[*id].op == Do.Phi); }

// Whether no program gets to a block, such as the one for a case that a `match`
// over an enum does not have. A failure would say something before it stops.
function isNever(graph: &Graph, block: u32): bool { return graph.blocks[block].end == End.Stop && graph.blocks[block].code.iterate().every((id) => graph.values[*id].op == Do.Phi); }

// Follow decided branches, remove blocks that nobody reaches, and join those
// with one way between them. Returns whether anything changed.
export function clean(graph: &mut Graph): bool {
    let isChanged = false;
    for (const id of 0..graph.blocks.length as u32) {
        // Nothing continues behind a check that always fails.
        for (const n of 0..graph.blocks[id].code.length) {
            const own = graph.blocks[id].code[n];
            const value = graph.values[own];
            const fails = value.op == Do.Trap || value.op == Do.TrapIf && graph.values[value.a].op == Do.Constant && graph.values[value.a].number != 0;
            if (!fails) { continue; }
            if (value.op == Do.Trap && n + 1 == graph.blocks[id].code.length && graph.blocks[id].end == End.Stop) { break; }
            graph.values[own] = Value { ...value, op: Do.Trap, a: 0 };
            graph.blocks[id].code.truncate(n + 1);
            leave(graph, id);
            isChanged = true;
            break;
        }
        const (end, test, yes, no) = (graph.blocks[id].end, graph.blocks[id].test, graph.blocks[id].yes, graph.blocks[id].no);
        if (end != End.Branch) { continue; }
        if (graph.values[test].op == Do.Constant) {
            const isYes = graph.values[test].number != 0;
            disconnect(graph, id, isYes ? no : yes);
            graph.jump(id, isYes ? yes : no);
        } else if (yes != no && (isNever(graph, yes) || isNever(graph, no))) {
            const isYes = isNever(graph, no);
            disconnect(graph, id, isYes ? no : yes);
            graph.jump(id, isYes ? yes : no);
        } else if (yes == no && !hasPhi(graph, yes)) {
            disconnect(graph, id, yes);
            graph.jump(id, yes);
        } else {
            continue;
        }
        graph.blocks[id].test = 0;
        isChanged = true;
    }

    const paths = Paths.new(graph);
    for (const id of 0..graph.blocks.length as u32) {
        if (paths.isReached(id) || graph.blocks[id].end == End.None) { continue; }
        leave(graph, id);
        graph.blocks[id].end = End.None;
        graph.blocks[id].code.clear();
        isChanged = true;
    }
    let map = Vector.filled(0 as u32, graph.values.length);
    for (const place of 0..paths.order.length) {
        const id = paths.order[place];
        if (graph.blocks[id].end == End.None) { continue; }
        // With a single way to a block, there is nothing to choose.
        if (graph.blocks[id].from.length == 1 && hasPhi(graph, id)) {
            for (const own of replace(&mut graph.blocks[id].code, Vector.new()).intoIterator()) {
                const value = graph.values[own];
                if (value.op == Do.Phi) { map[own] = graph.lists[value.list][0]; } else { graph.blocks[id].code.push(own); }
            }
            isChanged = true;
        }
        while (graph.blocks[id].end == End.Jump) {
            const next = graph.blocks[id].yes;
            if (next == 0 || next == id || graph.blocks[next].from.length != 1) { break; }
            for (const own of replace(&mut graph.blocks[next].code, Vector.new()).intoIterator()) {
                const value = graph.values[own];
                if (value.op == Do.Phi) { map[own] = graph.lists[value.list][0]; continue; }
                graph.values[own].block = id;
                graph.blocks[id].code.push(own);
            }
            const (end, test, yes, no, list) = (graph.blocks[next].end, graph.blocks[next].test, graph.blocks[next].yes, graph.blocks[next].no, graph.blocks[next].list);
            const block = &mut graph.blocks[id];
            block.end = end;
            block.test = test;
            block.yes = yes;
            block.no = no;
            block.list = list;
            graph.blocks[next].end = End.None;
            graph.blocks[next].from.clear();
            if (end == End.Jump || end == End.Branch) { redirect(graph, yes, next, id); }
            if (end == End.Branch) { redirect(graph, no, next, id); }
            isChanged = true;
        }
    }
    graph.rename(&map);
    return skipEmpty(graph) || isChanged;
}

// A block ends here and leads nowhere.
function leave(graph: &mut Graph, id: u32): void {
    const (end, yes, no) = (graph.blocks[id].end, graph.blocks[id].yes, graph.blocks[id].no);
    if (end == End.Jump || end == End.Branch) { disconnect(graph, id, yes); }
    if (end == End.Branch) { disconnect(graph, id, no); }
    graph.blocks[id].end = End.Stop;
    graph.blocks[id].test = 0;
    graph.blocks[id].list = 0;
}

// The same way comes from another block now.
function redirect(graph: &mut Graph, block: u32, from: u32, to: u32): void {
    for (const before of graph.blocks[block].from.iterateMut()) { if (*before == from) { *before = to; return; } }
}

// Lead past blocks without code.
function skipEmpty(graph: &mut Graph): bool {
    let isChanged = false;
    for (const id of 1..graph.blocks.length as u32) {
        if (graph.blocks[id].end != End.Jump || !graph.blocks[id].code.isEmpty()) { continue; }
        const next = graph.blocks[id].yes;
        if (next == id) { continue; }
        const isChosen = hasPhi(graph, next);
        const befores = graph.blocks[id].from.clone();
        // A block cannot bring two values at once.
        if (isChosen && befores.iterate().some((before) => graph.blocks[next].from.contains(before) || graph.blocks[*before].yes == graph.blocks[*before].no)) { continue; }
        for (const before of &befores) { copyWay(graph, next, id, *before); }
        for (const before of &befores) {
            const block = &mut graph.blocks[*before];
            if (block.yes == id && (block.end == End.Jump || block.end == End.Branch)) { block.yes = next; }
            if (block.no == id && block.end == End.Branch) { block.no = next; }
        }
        leave(graph, id);
        graph.blocks[id].end = End.None;
        graph.blocks[id].from.clear();
        isChanged = true;
    }
    return isChanged;
}

// Lead past blocks that only choose between values for the next block, which
// chooses again. Then it is clear there where each value comes from.
export function joinChoices(graph: &mut Graph): bool {
    const paths = Paths.new(graph);
    const uses = graph.uses();
    let isChanged = false;
    for (const id of 1..paths.index.length as u32) {
        if (!paths.isReached(id) || graph.blocks[id].end != End.Jump || graph.blocks[id].code.isEmpty()) { continue; }
        const next = graph.blocks[id].yes;
        const (befores, others) = (graph.blocks[id].from.clone(), &graph.blocks[next].from);
        if (next == id || paths.dominates(next, id) || befores.iterate().some((before) => {
            return paths.dominates(id, *before) || others.contains(before) || graph.blocks[*before].end == End.Branch && graph.blocks[*before].yes == graph.blocks[*before].no;
        })) { continue; }
        const at = others.iterate().findIndex((from) => *from == id) ?? continue;
        // Nobody else may need what it chooses.
        const isPassed = graph.blocks[id].code.iterate().every((own) => {
            const count = graph.blocks[next].code.iterate().filter((other) => graph.values[**other].op == Do.Phi && graph.lists[graph.values[**other].list][at] == *own).count();
            return graph.values[*own].op == Do.Phi && count as u32 == uses[*own];
        });
        if (!isPassed) { continue; }
        for (const n of 0..befores.length) {
            const before = befores[n];
            graph.blocks[next].from.push(before);
            for (const k of 0..graph.blocks[next].code.length) {
                const value = graph.values[graph.blocks[next].code[k]];
                if (value.op != Do.Phi) { continue; }
                const given = graph.values[graph.lists[value.list][at]];
                const own = given.op == Do.Phi && given.block == id ? graph.lists[given.list][n] : graph.lists[value.list][at];
                graph.lists[value.list].push(own);
            }
            const block = &mut graph.blocks[before];
            if (block.yes == id) { block.yes = next; }
            if (block.no == id && block.end == End.Branch) { block.no = next; }
        }
        leave(graph, id);
        graph.blocks[id].end = End.None;
        graph.blocks[id].code.clear();
        graph.blocks[id].from.clear();
        isChanged = true;
    }
    return isChanged;
}

// Add a way to a block that brings the same values as another one.
function copyWay(graph: &mut Graph, block: u32, model: u32, from: u32): void {
    const at = graph.blocks[block].from.iterate().findIndex((id) => *id == model) ?? return;
    graph.blocks[block].from.push(from);
    for (const n of 0..graph.blocks[block].code.length) {
        const value = graph.values[graph.blocks[block].code[n]];
        if (value.op != Do.Phi) { continue; }
        const same = graph.lists[value.list][at];
        graph.lists[value.list].push(same);
    }
}

// Forget values, blocks, and variables that nobody uses, and number the others
// again.
export function compact(graph: &mut Graph): void {
    const paths = Paths.new(graph);
    let out = Graph.new();
    let map = Vector.filled(0 as u32, graph.values.length);
    let places = Vector.filled(0 as u32, graph.blocks.length);
    for (const n of 1..paths.order.length) { places[paths.order[n]] = out.addBlock(); }
    for (const block of &paths.order) {
        for (const id of &graph.blocks[*block].code) {
            if (graph.values[*id].op == Do.Nothing) { continue; }
            map[*id] = out.create(Value { ...graph.values[*id], block: places[*block] });
        }
    }
    let slots = Vector.filled(0 as u32, graph.slots.length);
    let isKept = Vector.filled(false, graph.slots.length);
    for (const n of 1..out.values.length) {
        let value = out.values[n];
        if (value.op == Do.Slot) {
            if (!isKept[value.a]) {
                isKept[value.a] = true;
                slots[value.a] = out.addSlot(graph.slots[value.a].size, graph.slots[value.a].align);
                out.slots[slots[value.a]].hasVectors = graph.slots[value.a].hasVectors;
            }
            value.a = slots[value.a];
        } else if (hasFirst(value.op)) {
            value.a = map[value.a];
        }
        value.b = map[value.b];
        value.c = map[value.c];
        value.list = keptList(graph, &mut out, value.list, value.op == Do.Phi, &map);
        out.values[n] = value;
    }
    for (const block of &paths.order) {
        const place = places[*block];
        const list = keptList(&*graph, &mut out, graph.blocks[*block].list, false, &map);
        const source = &graph.blocks[*block];
        const target = &mut out.blocks[place];
        for (const id of &source.code) { if (map[*id] != 0) { target.code.push(map[*id]); } }
        for (const from of &source.from) { target.from.push(places[*from]); }
        target.end = source.end;
        target.test = map[source.test];
        target.yes = source.end == End.Jump || source.end == End.Branch ? places[source.yes] : 0;
        target.no = source.end == End.Branch ? places[source.no] : 0;
        target.list = list;
    }
    out.messages = replace(&mut graph.messages, Vector.new());
    *graph = out;
}

function keptList(graph: &Graph, out: &mut Graph, list: u32, isPhi: bool, map: &Vector<u32>): u32 {
    if (list == 0) { return 0; }
    let own = graph.lists[list].clone();
    for (let n: usize = isPhi ? 0 : 1; n < own.length; n += isPhi ? 1 : 2) { own[n] = map[own[n]]; }
    return out.addList(own);
}

// Move constants to the start of the function, where every block can use them.
export function lift(graph: &mut Graph): void {
    let constants = Vector<u32>.new();
    for (const id of 0..graph.blocks.length as u32) {
        const values = &mut graph.values;
        graph.blocks[id].code.retain((own) => {
            if (!isFixed(values[*own].op)) { return true; }
            values[*own].block = 0;
            constants.push(*own);
            return false;
        });
    }
    constants.append(&graph.blocks[0].code);
    graph.blocks[0].code = constants;
}

// Copies of blocks

// Keep the values of a block in slots, so that several blocks can set them.
// `promote` makes values of them again.
export function demote(graph: &mut Graph, block: u32): void {
    let slots = Map<u32, u32>.new();
    const mine = (graph: &Graph, id: u32): bool => id != 0 && graph.values[id].block == block && graph.values[id].op != Do.Slot && graph.values[id].op != Do.Constant;
    let inputs = Vector<u32>.new();
    for (const other of 0..graph.blocks.length as u32) {
        if (graph.blocks[other].end == End.None) { continue; }
        let code = Vector<u32>.new();
        const old = replace(&mut graph.blocks[other].code, Vector.new());
        for (const id of &old) {
            const value = graph.values[*id];
            if (value.op == Do.Phi) {
                code.push(*id);
                // Values arrive at the end of the block before.
                for (const n of 0..graph.blocks[other].from.length) {
                    const (from, item) = (graph.blocks[other].from[n], graph.lists[value.list][n]);
                    if (from == block || !mine(graph, item)) { continue; }
                    const loaded = reload(graph, &mut slots, item, from);
                    graph.blocks[from].code.push(loaded);
                    graph.lists[value.list][n] = loaded;
                }
                continue;
            }
            if (other != block) {
                graph.inputs(*id, &mut inputs);
                let map = Vector<u32>.new();
                for (const item of &inputs) {
                    if (!mine(graph, *item) || (*item as usize) < map.length && map[*item] != 0) { continue; }
                    const loaded = reload(graph, &mut slots, *item, other);
                    code.push(loaded);
                    map.resize((*item as usize + 1).max(map.length), 0);
                    map[*item] = loaded;
                }
                if (!map.isEmpty()) { graph.renameInputs(*id, &map); }
            }
            code.push(*id);
        }
        // What blocks before this one put there
        const added = replace(&mut graph.blocks[other].code, Vector.new());
        code.append(&added);
        graph.blocks[other].code = code;
        if (other == block) { continue; }
        const (test, list) = (graph.blocks[other].test, graph.blocks[other].list);
        if (mine(graph, test)) {
            const loaded = reload(graph, &mut slots, test, other);
            graph.blocks[other].code.push(loaded);
            graph.blocks[other].test = loaded;
        }
        for (let n: usize = 1; list != 0 && n < graph.lists[list].length; n += 2) {
            const item = graph.lists[list][n];
            if (!mine(graph, item)) { continue; }
            const loaded = reload(graph, &mut slots, item, other);
            graph.blocks[other].code.push(loaded);
            graph.lists[list][n] = loaded;
        }
    }
    if (slots.isEmpty()) { return; }
    let code = Vector<u32>.new();
    const old = replace(&mut graph.blocks[block].code, Vector.new());
    let waiting = Vector<u32>.new();
    for (const n of 0..old.length) {
        const id = old[n];
        code.push(id);
        const address = slots.get(&id);
        if (address != null) {
            const type = graph.values[id].type;
            waiting.push(graph.create(Value { ...NOTHING, op: Do.Store, size: sizeOfType(type), a: *address!, b: id, block: block }));
        }
        // Choices stay at the start.
        if (n + 1 < old.length && graph.values[old[n + 1]].op == Do.Phi) { continue; }
        code.append(&waiting);
        waiting.clear();
    }
    graph.blocks[block].code = code;
}

function reload(graph: &mut Graph, slots: &mut Map<u32, u32>, id: u32, block: u32): u32 {
    const type = graph.values[id].type;
    const known = match (slots.get(&id)) { Some(found) => *found, None => 0 };
    let address = known;
    if (known == 0) {
        const slot = graph.addSlot(sizeOfType(type).max(8) as usize, sizeOfType(type).max(8) as usize);
        address = graph.create(Value { ...NOTHING, op: Do.Slot, type: Type.Long, a: slot });
        graph.blocks[0].code.insert(0, address);
        slots.set(id, address);
    }
    return graph.create(Value { ...NOTHING, op: Do.Load, type: type, size: sizeOfType(type), a: address, block: block });
}

// Give some of the blocks before a block a copy of it. Nobody else may use its
// values, which `demote` takes care of.
function duplicate(graph: &mut Graph, block: u32, befores: &Vector<u32>): void {
    for (const before of befores) {
        const copy = graph.addBlock();
        let map = Map<u32, u32>.new();
        const at = graph.blocks[block].from.iterate().findIndex((id) => *id == *before) ?? continue;
        const code = graph.blocks[block].code.clone();
        for (const id of &code) {
            const value = graph.values[*id];
            if (value.op == Do.Phi) { map.set(*id, graph.lists[value.list][at]); continue; }
            const own = copyValue(graph, *id, copy, &map);
            map.set(*id, own);
            graph.blocks[copy].code.push(own);
        }
        const (end, test, yes, no, list) = (graph.blocks[block].end, graph.blocks[block].test, graph.blocks[block].yes, graph.blocks[block].no, graph.blocks[block].list);
        const ownList = copyList(graph, list, false, &map);
        const target = &mut graph.blocks[copy];
        target.end = end;
        target.test = mapped(&map, test);
        target.yes = yes;
        target.no = no;
        target.list = ownList;
        target.from.push(*before);
        disconnect(graph, *before, block);
        const source = &mut graph.blocks[*before];
        if (source.yes == block) { source.yes = copy; } else { source.no = copy; }
        if (end == End.Jump || end == End.Branch) { enterFrom(graph, yes, block, copy, &map); }
        if (end == End.Branch) { enterFrom(graph, no, block, copy, &map); }
    }
}

export function mapped(map: &Map<u32, u32>, id: u32): u32 { return match (map.get(&id)) { Some(found) => *found, None => id }; }

export function copyValue(graph: &mut Graph, id: u32, block: u32, map: &Map<u32, u32>): u32 {
    const value = graph.values[id];
    const list = copyList(graph, value.list, value.op == Do.Phi, map);
    const isPlain = value.op == Do.Slot || value.op == Do.Text;
    return graph.create(Value {
        ...value, a: isPlain ? value.a : mapped(map, value.a), b: mapped(map, value.b), c: mapped(map, value.c), list: list, block: block,
    });
}

export function copyList(graph: &mut Graph, list: u32, isPhi: bool, map: &Map<u32, u32>): u32 {
    if (list == 0) { return 0; }
    let out = graph.lists[list].clone();
    for (let n: usize = isPhi ? 0 : 1; n < out.length; n += isPhi ? 1 : 2) { out[n] = mapped(map, out[n]); }
    return graph.addList(out);
}

// A copy leads to a block that the original leads to.
export function enterFrom(graph: &mut Graph, block: u32, model: u32, from: u32, map: &Map<u32, u32>): void {
    const at = graph.blocks[block].from.iterate().findIndex((id) => *id == model) ?? return;
    graph.blocks[block].from.push(from);
    for (const n of 0..graph.blocks[block].code.length) {
        const value = graph.values[graph.blocks[block].code[n]];
        if (value.op != Do.Phi) { continue; }
        const same = mapped(map, graph.lists[value.list][at]);
        graph.lists[value.list].push(same);
    }
}

function lengthOf(graph: &Graph, block: u32): usize {
    return graph.blocks[block].code.iterate().filter((id) => {
        const op = graph.values[*id].op;
        return op != Do.Phi && op != Do.Constant && op != Do.Slot;
    }).count();
}

// Whether a branch is decided when it is reached from a certain block.
function isDecided(graph: &Graph, paths: &Paths, block: u32, way: usize, id: u32, depth: u32): bool {
    const value = graph.values[id];
    if (value.op == Do.Constant) { return true; }
    if (value.block != block) { return false; }
    if (value.op == Do.Phi) { return graph.values[graph.lists[value.list][way]].op == Do.Constant; }
    if (depth == 0) { return false; }
    return match (value.op) {
        Compare | And | Or | Xor => {
            isDecided(graph, paths, block, way, value.a, depth - 1) && isDecided(graph, paths, block, way, value.b, depth - 1)
                || value.op == Do.Compare && isAnswered(graph, paths, block, way, value)
        },
        Extend | Narrow => isDecided(graph, paths, block, way, value.a, depth - 1),
        _ => false,
    };
}

// Whether a branch on the way to a block made the same comparison.
function isAnswered(graph: &Graph, paths: &Paths, block: u32, way: usize, test: Value): bool {
    const onWay = (id: u32): u32 => {
        const value = graph.values[id];
        return value.block != block || isFixed(value.op) ? id : value.op == Do.Phi ? graph.lists[value.list][way] : 0;
    };
    const (a, b) = (onWay(test.a), onWay(test.b));
    if (a == 0 || b == 0) { return false; }
    return answerBetween(graph, paths, &Vector.new(), graph.blocks[block].from[way], block, Question { condition: conditionFrom(test.kind), size: test.size, a, b }) != null;
}

// Copy blocks whose branch depends on where they are reached from. Returns
// whether `promote` has to follow.
export function thread(graph: &mut Graph): bool {
    lift(graph);
    const paths = Paths.new(graph);
    let isChanged = false;
    for (const id of 1..paths.index.length as u32) {
        const block = &graph.blocks[id];
        if (!paths.isReached(id) || block.end != End.Branch || block.from.length < 2 || block.yes == id || block.no == id) { continue; }
        if (graph.values[block.test].block != id || lengthOf(&*graph, id) > LONGEST_COPY) { continue; }
        // `rotate` takes care of loops.
        if (block.from.iterate().some((from) => (*from as usize) < paths.index.length && paths.isReached(*from) && paths.dominates(id, *from))) { continue; }
        let befores = Vector<u32>.new();
        for (const n of 0..block.from.length) {
            const from = block.from[n];
            const isTwice = graph.blocks[from].end == End.Branch && graph.blocks[from].yes == graph.blocks[from].no;
            if (!isTwice && isDecided(&*graph, &paths, id, n, block.test, 3)) { befores.push(from); }
        }
        if (befores.isEmpty()) { continue; }
        // The last one keeps the original.
        demote(graph, id);
        duplicate(graph, id, &befores);
        isChanged = true;
    }
    return isChanged;
}

// Test the condition of a loop once before it, and then at its end.
export function rotate(graph: &mut Graph): bool {
    lift(graph);
    const paths = Paths.new(graph);
    const loops = Loops.new(graph, &paths);
    let isChanged = false;
    for (const loop of &loops.list) {
        const id = loop.header;
        const block = &graph.blocks[id];
        if (block.end != End.Branch || lengthOf(&*graph, id) > LONGEST_HEADER) { continue; }
        // Copies of other headers are outside.
        const isInside = (other: u32): bool => (other as usize) < loops.of.length && loops.contains(loops.of[id], other);
        // One way has to leave the loop, or the test is somewhere else.
        if (isInside(block.yes) == isInside(block.no)) { continue; }
        if (loop.blocks.length == 1) { continue; }
        const befores = block.from.iterate().filter((from) => !isInside(**from)).map((from) => *from).collect();
        if (befores.isEmpty() || befores.iterate().some((from) => graph.blocks[*from].end == End.Branch && graph.blocks[*from].yes == graph.blocks[*from].no)) { continue; }
        // One test for all ways into the loop keeps loops inside of each other.
        const before = entrance(graph, id, isInside);
        demote(graph, id);
        duplicate(graph, id, &[before].toVector());
        isChanged = true;
    }
    return isChanged;
}
