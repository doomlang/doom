// Runs the passes of the optimizer over a program.
//
// Every function becomes a graph first. Then each one gets the code of the
// functions that it calls, and becomes simpler until nothing changes. Both
// steps look at one function at a time, so they run on all processor cores.
import { Kind } from "./ast.dm";
import { Compiler, InstanceKind } from "./compiler.dm";
import { clean, compact, joinChoices, rotate, sweep, thread } from "./flow.dm";
import { Do, Graph, Paths } from "./graph.dm";
import { combineBits } from "./bits.dm";
import { collapseLoops } from "./collapse.dm";
import { gatherLoads } from "./gather.dm";
import { addIndices } from "./indices.dm";
import { joinTests } from "./joins.dm";
import { inline, Library } from "./inline.dm";
import { hoist } from "./loops.dm";
import { Machine, Platform, Roles } from "./machine.dm";
import { Layouts, Signature } from "./native.dm";
import { Lent } from "./share.dm";
import { splitRanges } from "./ranges.dm";
import { select } from "./select.dm";
import { replaceDivisions } from "./divide.dm";
import { freeCounters } from "./counters.dm";
import { mergeStores } from "./merge.dm";
import { loopBack } from "./recursion.dm";
import { dropOrderChecks } from "./orders.dm";
import { keepLoads } from "./reload.dm";
import { removeStores } from "./stores.dm";
import { tidy } from "./simplify.dm";
import { joinPairs } from "./pairs.dm";
import { splitPairs } from "./split.dm";
import { specialize } from "./specialize.dm";
import { Translator } from "./translate.dm";
import { Symbol, symbolKey } from "./units.dm";
import { unroll } from "./unroll.dm";
import { vectorize } from "./vectorize.dm";
import { parallelMap } from "std/thread";

// Functions that one task works on.
const TASK: usize = 10;
const ROUNDS: usize = 4;
// How often one decided branch may lead to another.
const THREADS: usize = 4;

// Functions that became graphs, by their symbols.
export struct Optimized {
    graphs: Vector<Graph>;
    places: Map<u64, u32>;
    // Which function each copy is from.
    origins: Vector<u64>;
}

// Every `grow` of std/memory, which is the module that declares the function of
// the runtime for it.
function growingOf(compiler: &Compiler, places: &Map<u64, u32>): Map<u32, bool> {
    let out = Map<u32, bool>.new();
    let module: u32 | null = null;
    for (const instance of &compiler.instances) {
        const node = compiler.ast.get(instance.node);
        if (node.kind == Kind.Function && instance.body == null && compiler.text(node.a) == "doom_rt_reallocate") { module = instance.module; }
    }
    for (const id of 0..compiler.instances.length as u32) {
        const instance = &compiler.instances[id];
        const node = compiler.ast.get(instance.node);
        if (module == instance.module && node.kind == Kind.Function && instance.body != null && compiler.text(node.a) == "grow") {
            if (places.get(&symbolKey(Symbol.Function, id)) is Some(place)) { out.set(*place, true); }
        }
    }
    return out;
}

// Translate a program and make it faster. Functions that are missing in the
// result need the simpler translation.
export function optimize(compiler: &Compiler, layouts: &Layouts, platform: Platform, roles: Roles): Optimized {
    const (lent, lentLayouts) = (Lent.new(compiler), Lent.new(layouts));
    let keys = Vector<u64>.new();
    for (const id of 0..compiler.instances.length as u32) {
        if (compiler.instances[id].body != null && !compiler.isComputed(id)) { keys.push(symbolKey(Symbol.Function, id)); }
    }
    let graphs = Vector<Graph>.new();
    let places = Map<u64, u32>.new();
    let isKnown = Map<u64, bool>.new();
    // Functions ask for others that destroy values, which can ask for more.
    while (!keys.isEmpty()) {
        const found = parallelMap(&tasksOf(keys.length), (task) => {
            let translator = Translator.new(lent.get(), lentLayouts.get(), platform, roles);
            let out = Vector<(u64, Graph)>.new();
            for (const n of task.0..task.1) {
                translateOne(lent.get(), &mut translator, keys[n], &mut out);
            }
            return out;
        });
        keys = Vector.new();
        for (const list of found.intoIterator()) {
            for (const (key, graph) of list.intoIterator()) {
                for (const block of &graph.blocks) {
                    for (const id of &block.code) {
                        const value = graph.values[*id];
                        if (value.op != Do.Call || value.number >> 32 != Symbol.Destructor as u64) { continue; }
                        if (isKnown.set(value.number, true) == null) { keys.push(value.number); }
                    }
                }
                places.set(key, graphs.length as u32);
                graphs.push(graph);
            }
        }
    }

    const origins = specialize(&mut graphs, &mut places, compiler);
    let library = Library.new(graphs, places.clone(), growingOf(compiler, &places));
    for (const table of &compiler.tables) { for (const method of &table.methods) { library.keep(symbolKey(Symbol.Function, *method)); } }
    for (const id of 0..compiler.instances.length as u32) {
        const instance = &compiler.instances[id];
        if (instance.exported || instance.kind == InstanceKind.Test || instance.kind == InstanceKind.Global) { library.keep(symbolKey(Symbol.Function, id)); }
    }
    let owners = Vector.filled(0 as u64, library.graphs.length);
    for (const (key, place) of &library.places) { owners[*place] = *key; }
    // Functions get better before those that call them use their code.
    for (const layer of library.layers().intoIterator()) {
        const shared = Lent.new(&library);
        const done = parallelMap(&tasksOf(layer.length), (task) => {
            let out = Vector<Graph>.new();
            for (const n of task.0..task.1) {
                const place = layer[n];
                let graph = shared.get().graphs[place].clone();
                improve(&mut graph, owners[place], shared.get(), lent.get());
                out.push(graph);
            }
            return out;
        });
        let next: usize = 0;
        for (const list of done.intoIterator()) {
            for (const graph of list.intoIterator()) {
                library.replace(layer[next], graph);
                next += 1;
            }
        }
    }
    return Optimized { graphs: library.graphs, places: places, origins: origins };
}

function tasksOf(count: usize): Vector<(usize, usize)> {
    let out = Vector<(usize, usize)>.new();
    let first: usize = 0;
    while (first < count) {
        out.push((first, (first + TASK).min(count)));
        first += TASK;
    }
    return out;
}

// Translate a function, together with those that destroy its closures.
function translateOne(compiler: &Compiler, translator: &mut Translator, key: u64, out: &mut Vector<(u64, Graph)>): void {
    const id = (key & 0xFFFFFFFF) as u32;
    let graphs = Vector<(u64, Graph)>.new();
    if (key >> 32 == Symbol.Destructor as u64) {
        graphs.push((key, translator.destructor(id) ?? return));
    } else {
        const instance = &compiler.instances[id];
        const body = match (&instance.body) { Some(found) => found, None => { return; } };
        const graph = translator.translate(body, Signature { isClosure: instance.kind == InstanceKind.Closure, isTracked: compiler.isTracked(id) }) ?? return;
        graphs.push((key, graph));
        graphs.append(&translator.destructors(body, id));
    }
    for (const (own, graph) of graphs.intoIterator()) {
        let done = graph;
        clean(&mut done);
        tidy(&mut done, compiler);
        if (loopBack(&mut done, own)) { clean(&mut done); }
        compact(&mut done);
        out.push((own, done));
    }
}

function improve(graph: &mut Graph, own: u64, library: &Library, compiler: &Compiler): void {
    for (const round of 0..ROUNDS) {
        const isLarger = inline(graph, own, library, &Paths.new(graph));
        if (!isLarger && round > 0) { break; }
        clean(graph);
        for (const _ of 0..3) { if (!tidy(graph, compiler)) { break; } }
        for (const _ of 0..THREADS) {
            if (splitPairs(graph)) {
                tidy(graph, compiler);
                clean(graph);
            }
            const isJoined = joinChoices(graph);
            if (!thread(graph) && !isJoined) { break; }
            clean(graph);
            tidy(graph, compiler);
        }
        compact(graph);
    }
    if (collapseLoops(graph)) {
        tidy(graph, compiler);
        clean(graph);
    }
    if (dropOrderChecks(graph)) {
        for (const _ of 0..2) { if (!tidy(graph, compiler)) { break; } }
        clean(graph);
    }
    if (joinTests(graph, false)) {
        clean(graph);
        tidy(graph, compiler);
    }
    if (freeCounters(graph)) { tidy(graph, compiler); }
    if (select(graph)) {
        clean(graph);
        for (const _ of 0..3) { if (!tidy(graph, compiler)) { break; } }
    }
    if (addIndices(graph)) { tidy(graph, compiler); }
    if (rotate(graph)) {
        clean(graph);
        for (const _ of 0..3) { if (!tidy(graph, compiler)) { break; } }
    }
    for (const _ of 0..3) {
        if (!unroll(graph)) { break; }
        clean(graph);
        for (const _ of 0..4) { if (!tidy(graph, compiler)) { break; } }
        compact(graph);
    }
    if (hoist(graph)) {
        tidy(graph, compiler);
        if (hoist(graph)) { tidy(graph, compiler); }
    }
    if (keepLoads(graph)) { tidy(graph, compiler); }
    if (removeStores(graph)) { sweep(graph); }
    clean(graph);
    compact(graph);
}

// What only happens to functions that nobody takes code from any more.
export function complete(graph: &mut Graph, compiler: &Compiler, asm: &dyn Machine): void {
    if (splitRanges(graph, compiler)) {
        clean(graph);
        for (const _ of 0..3) { if (!tidy(graph, compiler)) { break; } }
        if (hoist(graph)) { tidy(graph, compiler); }
        // No branch may depend on a constant when the instructions are chosen.
        clean(graph);
        compact(graph);
    }
    if (vectorize(graph, asm)) {
        sweep(graph);
        compact(graph);
    }
    if (joinPairs(graph)) {
        sweep(graph);
        compact(graph);
    }
    if (joinTests(graph, true)) {
        tidy(graph, compiler);
        clean(graph);
    }
    if (gatherLoads(graph)) { sweep(graph); }
    if (combineBits(graph, asm)) { sweep(graph); }
    replaceDivisions(graph);
    mergeStores(graph);
}
