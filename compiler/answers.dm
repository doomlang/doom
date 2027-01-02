// Finds out what the branches before a place say about a comparison.
//
// The same question often comes back in other words. A search ends because an
// index is not the one for "nothing", and whoever called it asks for that
// again. The index is a choice by then, between one value from each way there.
import { conditionFrom, Do, End, Graph, isFixed, Paths, renamed, Value } from "./graph.dm";
import { Condition, opposite } from "./machine.dm";
import { holds } from "./simplify.dm";

// Blocks to look back at, and choices to look into.
const FARTHEST: u32 = 14;
const DEEPEST: u32 = 2;

export struct Question {
    condition: Condition;
    size: u8;
    a: u32;
    b: u32;
}

// The answer at the start of a block, if it is the same on every way there.
// The map holds values that are about to be replaced.
export function answerAt(graph: &Graph, paths: &Paths, map: &Vector<u32>, block: u32, question: Question): bool | null {
    let walk = Walk { graph: graph, paths: paths, map: map, left: FARTHEST };
    return walk.atStart(block, question, DEEPEST);
}

// The answer on the way from one block to another.
export function answerBetween(graph: &Graph, paths: &Paths, map: &Vector<u32>, from: u32, to: u32, question: Question): bool | null {
    let walk = Walk { graph: graph, paths: paths, map: map, left: FARTHEST };
    return walk.between(from, to, question, DEEPEST);
}

struct Walk {
    graph: &Graph;
    paths: &Paths;
    map: &Vector<u32>;
    left: u32;
}

extend Walk {
    private function atStart(self: &mut Walk, start: u32, question: Question, depth: u32): bool | null {
        const (first, second) = (self.graph.values[question.a], self.graph.values[question.b]);
        if (first.op == Do.Constant && second.op == Do.Constant) { return holds(question.condition, first.number, second.number, question.size as u64); }
        let block = start;
        while (self.left > 0 && block != 0) {
            self.left -= 1;
            const from = &self.graph.blocks[block].from;
            const isChoice = isHere(first, block) && first.op == Do.Phi || isHere(second, block) && second.op == Do.Phi;
            if (isChoice) { return depth == 0 ? null : self.onAllWays(block, question, depth - 1); }
            // Nobody asked about it before it existed.
            if (isHere(first, block) || isHere(second, block)) { return null; }
            if (from.length == 1) { return self.between(from[0], block, question, depth); }
            block = self.paths.dominator[block];
        }
        return null;
    }

    private function onAllWays(self: &mut Walk, block: u32, question: Question, depth: u32): bool | null {
        let out: bool | null = null;
        for (const n of 0..self.graph.blocks[block].from.length) {
            const own = Question { ...question, a: self.onWay(question.a, block, n), b: self.onWay(question.b, block, n) };
            const answer = self.between(self.graph.blocks[block].from[n], block, own, depth) ?? return null;
            if (out != null && out! != answer) { return null; }
            out = Some(answer);
        }
        return out;
    }

    private function onWay(self: &Walk, id: u32, block: u32, way: usize): u32 {
        const value = self.graph.values[id];
        return value.op == Do.Phi && value.block == block ? renamed(self.map, self.graph.lists[value.list][way]) : id;
    }

    private function between(self: &mut Walk, from: u32, to: u32, question: Question, depth: u32): bool | null {
        if (from as usize >= self.paths.index.length || !self.paths.isReached(from)) { return null; }
        const last = &self.graph.blocks[from];
        if (last.end == End.Branch && last.yes != last.no) {
            const test = self.graph.values[renamed(self.map, last.test)];
            if (test.op == Do.Compare && test.size == question.size && renamed(self.map, test.a) == question.a && renamed(self.map, test.b) == question.b) {
                const condition = conditionFrom(test.kind);
                const isYes = last.yes == to;
                if (condition == question.condition) { return isYes; }
                if (condition == opposite(question.condition)) { return !isYes; }
            }
        }
        return self.atStart(from, question, depth);
    }
}

function isHere(value: Value, block: u32): bool { return value.block == block && !isFixed(value.op); }
