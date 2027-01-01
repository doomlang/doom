// Writes object files for macOS.
import { LinkKind } from "./native.dm";
import { ObjectFile, Section } from "./assemble.dm";
import { Processor } from "std/os";

const HEADER: usize = 32;
// Segment command with three sections, build version, and two symbol tables.
const COMMANDS: usize = 72 + 3 * 80 + 24 + 24 + 80;

// Kinds of relocations for ARM.
export const UNSIGNED: u32 = 0;
export const BRANCH: u32 = 2;
export const PAGE: u32 = 3;
export const PAGE_OFFSET: u32 = 4;
export const LOADED_PAGE: u32 = 5;
export const LOADED_PAGE_OFFSET: u32 = 6;
export const VARIABLE_PAGE: u32 = 8;
export const VARIABLE_PAGE_OFFSET: u32 = 9;
export const ADDEND: u32 = 10;
// The same for x86-64, where addresses take one instruction.
const DISTANCE: u32 = 1;
const LOADED_DISTANCE: u32 = 3;

export function put16(out: &mut Vector<u8>, value: u32): void {
    out.push((value & 255) as u8);
    out.push((value >> 8 & 255) as u8);
}

export function put32(out: &mut Vector<u8>, value: u32): void {
    for (const i of 0..4) { out.push((value >> (i * 8) as u32 & 255) as u8); }
}

export function put64(out: &mut Vector<u8>, value: u64): void {
    put32(out, (value & 0xFFFFFFFF) as u32);
    put32(out, (value >> 32) as u32);
}

export function putName(out: &mut Vector<u8>, name: str): void {
    out.append(name.bytes());
    for (const _ of name.length..16) { out.push(0); }
}

export function fillTo(out: &mut Vector<u8>, align: usize): void {
    while (out.length % align != 0) { out.push(0); }
}

function relocation(out: &mut Vector<u8>, at: u32, number: u32, kind: u32, isRelative: bool, size: u32, isSymbol: bool): void {
    put32(out, at);
    put32(out, number | (isRelative ? 1 << 24 : 0) | size << 25 | (isSymbol ? 1 << 27 : 0) | kind << 28);
}

export function writeMachO(file: &ObjectFile, processor: Processor): Vector<u8> {
    const isX64 = processor == Processor.X86_64;
    // Linkers expect local symbols first, then exported ones, then those of
    // other files. The first two name the data that the code uses.
    let order = Vector<u32>.new();
    let counts: [u32; 3] = [0; 3];
    for (const group of 0..3) {
        for (const n of 0..file.symbols.length) {
            const symbol = &file.symbols[n];
            const own = symbol.section == Section.Elsewhere ? 2 : symbol.isExported ? 1 : 0;
            if (own != group) { continue; }
            counts[group] += 1;
            order.push(n as u32);
        }
    }
    let numbers = Vector<u32>.new();
    numbers.resize(file.symbols.length, 0);
    for (const n of 0..order.length) { numbers[order[n]] = n as u32; }

    let text = file.text.clone();
    let textRelocations = Vector<u8>.new();
    for (const link of &file.textLinks) {
        const number = numbers[link.symbol];
        if (isX64) {
            // The instruction itself has the distance from the symbol.
            for (const n of 0..4) { text[link.at as usize + n] = (link.addend >> (n * 8) as u64 & 255) as u8; }
            const kind = match (link.kind) { Call => BRANCH, Address => DISTANCE, Loaded => LOADED_DISTANCE };
            relocation(&mut textRelocations, link.at, number, kind, true, 2, true);
            continue;
        }
        const addend = link.addend as u32 & 0xFFFFFF;
        if (link.kind == LinkKind.Call) {
            relocation(&mut textRelocations, link.at, number, BRANCH, true, 2, true);
            continue;
        }
        const (page, offset) = link.kind == LinkKind.Loaded ? (LOADED_PAGE, LOADED_PAGE_OFFSET) : (PAGE, PAGE_OFFSET);
        if (addend != 0) { relocation(&mut textRelocations, link.at, addend, ADDEND, false, 2, false); }
        relocation(&mut textRelocations, link.at, number, page, true, 2, true);
        if (addend != 0) { relocation(&mut textRelocations, link.at + 4, addend, ADDEND, false, 2, false); }
        relocation(&mut textRelocations, link.at + 4, number, offset, false, 2, true);
    }
    let dataRelocations = Vector<u8>.new();
    for (const link of &file.dataLinks) { relocation(&mut dataRelocations, link.at, numbers[link.symbol], UNSIGNED, false, 3, true); }

    const textSize = file.text.length;
    const dataStart = (textSize + 15) / 16 * 16;
    const zeroStart = (dataStart + file.data.length + 15) / 16 * 16;
    const textAt = (HEADER + COMMANDS + 15) / 16 * 16;
    const dataAt = textAt + dataStart;
    const textRelocationsAt = (dataAt + file.data.length + 7) / 8 * 8;
    const dataRelocationsAt = textRelocationsAt + textRelocations.length;
    const symbolsAt = dataRelocationsAt + dataRelocations.length;
    const namesAt = symbolsAt + order.length * 16;

    let symbols = Vector<u8>.withCapacity(order.length * 16);
    let names = Vector<u8>.from([0]);
    for (const n of &order) {
        const symbol = &file.symbols[*n];
        put32(&mut symbols, names.length as u32);
        names.append(symbol.name.bytes());
        names.push(0);
        const isElsewhere = symbol.section == Section.Elsewhere;
        symbols.push((isElsewhere ? 0 as u8 : 0x0E) | (isElsewhere || symbol.isExported ? 1 : 0));
        symbols.push(match (symbol.section) { Text => 1, Data => 2, Zero => 3, Elsewhere => 0 });
        symbols.push(0);
        symbols.push(0);
        const base = match (symbol.section) { Data => dataStart, Zero => zeroStart, _ => 0 };
        put64(&mut symbols, (base + symbol.offset) as u64);
    }
    fillTo(&mut names, 8);

    let out = Vector<u8>.withCapacity(namesAt + names.length);
    // A file with four commands. Nothing allows the linker to divide its
    // sections, since functions refer to each other directly.
    for (const value of [0xFEEDFACF, isX64 ? 0x01000007 : 0x0100000C, isX64 ? 3 : 0, 1, 4, COMMANDS as u32, 0, 0] as [u32; 8]) { put32(&mut out, *value); }
    put32(&mut out, 0x19);
    put32(&mut out, 72 + 3 * 80);
    putName(&mut out, "");
    put64(&mut out, 0);
    put64(&mut out, (zeroStart + file.zeroSize) as u64);
    put64(&mut out, textAt as u64);
    put64(&mut out, (dataStart + file.data.length) as u64);
    for (const value of [7, 7, 3, 0] as [u32; 4]) { put32(&mut out, *value); }
    const section = (out: &mut Vector<u8>, name: str, segment: str, start: usize, size: usize, place: usize, align: u32, relocations: (usize, usize), flags: u32): void => {
        putName(out, name);
        putName(out, segment);
        put64(out, start as u64);
        put64(out, size as u64);
        put32(out, place as u32);
        put32(out, align);
        put32(out, relocations.0 as u32);
        put32(out, relocations.1 as u32 / 8);
        put32(out, flags);
        put32(out, 0);
        put64(out, 0);
    };
    // Code refers to its own pages, so it has to start at a page.
    section(&mut out, "__text", "__TEXT", 0, textSize, textAt, 12, (textRelocationsAt, textRelocations.length), 0x80000400);
    section(&mut out, "__data", "__DATA", dataStart, file.data.length, dataAt, 4, (dataRelocationsAt, dataRelocations.length), 0);
    section(&mut out, "__bss", "__DATA", zeroStart, file.zeroSize, 0, 4, (0, 0), 1);
    // macOS 11.0
    for (const value of [0x32, 24, 1, 0x000B0000, 0x000B0000, 0] as [u32; 6]) { put32(&mut out, *value); }
    for (const value of [2, 24, symbolsAt as u32, order.length as u32, namesAt as u32, names.length as u32] as [u32; 6]) { put32(&mut out, *value); }
    for (const value of [0x0B, 80, 0, counts[0], counts[0], counts[1], counts[0] + counts[1], counts[2]] as [u32; 8]) { put32(&mut out, *value); }
    for (const _ of 0..12) { put32(&mut out, 0); }

    fillTo(&mut out, 16);
    out.append(&text);
    fillTo(&mut out, 16);
    out.append(&file.data);
    fillTo(&mut out, 8);
    out.append(&textRelocations);
    out.append(&dataRelocations);
    out.append(&symbols);
    out.append(&names);
    return out;
}
