// Writes graphs as text, for those who work on the optimizer.
import { Do, End, Graph, hasFirst } from "./graph.dm";

const NAMES: []str = [
    "Nothing", "Constant", "Float", "Parameter", "Slot", "Address", "Text", "Written",
    "Load", "Store", "Copy", "Clear", "Add", "Subtract", "Multiply", "MultiplyHigh",
    "And", "Or", "Xor", "ShiftLeft", "ShiftRight", "ShiftRightUnsigned", "Divide", "Remainder",
    "AddChecked", "SubtractChecked", "MultiplyChecked", "Extend", "Narrow", "Compare", "Choose", "Increment", "CountBits", "SwapBytes", "RotateRight", "TakeBits",
    "FloatAdd", "FloatSubtract", "FloatMultiply", "FloatDivide", "FloatNegate", "Root", "Absolute", "Floor",
    "Ceiling", "Truncate", "Round", "CompareFloats", "Convert", "FromInteger", "ToInteger", "FromBits",
    "ToBits", "Lanes", "ShiftLanes", "Spread", "JoinLanes", "TakeLane", "SumLanes", "SumPairs", "AnyLane", "Call", "CallPointer", "Result", "TrapIf", "TrapIndex", "Trap", "Atomic",
    "Fence", "Phi",
];

export function show(graph: &Graph): String {
    let out = String.new();
    for (const n of 0..graph.blocks.length) {
        const block = &graph.blocks[n];
        if (block.end == End.None) { continue; }
        out.push(&`block ${n} from ${block.from.iterate().map((id) => `${*id}`).collect().join(" ")}\n`);
        for (const id of &block.code) { out.push(&`    ${showValue(graph, *id)}\n`); }
        const list = graph.lists[block.list].iterate().map((id) => `${*id}`).collect().join(" ");
        const end = match (block.end) {
            Jump => `    jump ${block.yes}\n`, Branch => `    branch %${block.test} ? ${block.yes} : ${block.no}\n`, Return => `    return ${list}\n`, _ => String.from("    stop\n"),
        };
        out.push(&end);
    }
    return out;
}

export function showValue(graph: &Graph, id: u32): String {
    const value = graph.values[id];
    const type = match (value.type) { None => "", Short => "i32 ", Long => "i64 ", Single => "f32 ", Double => "f64 ", Vector => "v128 " };
    let out = `%${id} = ${type}${NAMES[value.op as usize]}`;
    if (value.kind != 0) { out.push(&`.${value.kind}`); }
    if (value.size != 0) { out.push(&` ${value.isSigned ? "s" : "u"}${value.size * 8}`); }
    if (value.a != 0 || !hasFirst(value.op)) { out.push(&`${hasFirst(value.op) ? " %" : " #"}${value.a}`); }
    if (value.b != 0) { out.push(&` %${value.b}`); }
    if (value.c != 0) { out.push(&` %${value.c}`); }
    if (value.number != 0 || value.op == Do.Constant) { out.push(&` [${value.number as i128}]`); }
    if (value.list != 0) { out.push(&` (${graph.lists[value.list].iterate().map((item) => `${*item}`).collect().join(" ")})`); }
    return out;
}
