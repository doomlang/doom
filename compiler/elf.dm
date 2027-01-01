// Writes object files for Linux, and for programs without a system.
import { ObjectFile, Section } from "./assemble.dm";
import { TABLES } from "./dwarf.dm";
import { fillTo, put16, put32, put64 } from "./macho.dm";
import { truncate } from "std/core/intrinsics";
import { Processor } from "std/os";

// Sections in the order of their headers.
const TEXT: u32 = 1;
const DATA: u32 = 2;
const ZEROS: u32 = 3;
const SYMBOLS: u32 = 7;
const NAMES: u32 = 8;
const SECTIONS: usize = 10;
const SECTION_NAMES: [str; 10] = [
    "", ".text", ".data", ".bss", ".rela.text", ".rela.data", ".note.GNU-stack", ".symtab", ".strtab", ".shstrtab",
];

struct Header {
    type: u32;
    flags: u64;
    start: usize;
    size: usize;
    link: u32;
    info: u32;
    align: usize;
    entry: usize;
}

function relocation(out: &mut Vector<u8>, at: u32, symbol: u32, kind: u32, addend: i64): void {
    put64(out, at as u64);
    put64(out, symbol as u64 << 32 | kind as u64);
    put64(out, truncate<u64, i64>(addend));
}

export function writeElf(file: &ObjectFile, processor: Processor): Vector<u8> {
    const isX64 = processor == Processor.X86_64;
    // Local symbols come first, after one that means nothing.
    let order = Vector<u32>.new();
    let locals: u32 = 1;
    // Tables for debuggers follow all other sections.
    const tables = file.debug.isEmpty() ? 0 : TABLES.length;
    const firstTable = locals;
    locals += tables as u32;
    for (const isShared of [false, true] as [bool; 2]) {
        for (const n of 0..file.symbols.length) {
            const symbol = &file.symbols[n];
            if ((symbol.section == Section.Elsewhere || symbol.isExported) != *isShared) { continue; }
            if (!*isShared) { locals += 1; }
            order.push(n as u32);
        }
    }
    let numbers = Vector<u32>.new();
    numbers.resize(file.symbols.length, 0);
    for (const n of 0..order.length) { numbers[order[n]] = (n + 1 + tables) as u32; }

    let text = Vector<u8>.new();
    for (const link of &file.textLinks) {
        const (symbol, addend) = (numbers[link.symbol], link.addend as i64);
        if (isX64) {
            // The distance counts from the end of its four bytes.
            const kind: u32 = match (link.kind) { Call => 4, Address => 2, Loaded => 42 };
            relocation(&mut text, link.at, symbol, kind, addend - 4);
            continue;
        }
        match (link.kind) {
            Call => { relocation(&mut text, link.at, symbol, 283, addend); },
            Address => {
                relocation(&mut text, link.at, symbol, 275, addend);
                relocation(&mut text, link.at + 4, symbol, 277, addend);
            },
            Loaded => {
                relocation(&mut text, link.at, symbol, 311, addend);
                relocation(&mut text, link.at + 4, symbol, 312, addend);
            },
        }
    }
    let data = Vector<u8>.new();
    for (const link of &file.dataLinks) { relocation(&mut data, link.at, numbers[link.symbol], isX64 ? 1 : 257, link.addend as i64); }

    let names = Vector<u8>.from([0]);
    let symbols = Vector<u8>.new();
    symbols.resize(24, 0);
    for (const n of 0..tables) {
        put32(&mut symbols, 0);
        // The symbol of a section
        put16(&mut symbols, 3);
        put16(&mut symbols, (SECTIONS + n) as u32);
        put64(&mut symbols, 0);
        put64(&mut symbols, 0);
    }
    for (const n of &order) {
        const symbol = &file.symbols[*n];
        put32(&mut symbols, names.length as u32);
        names.append(symbol.name.bytes());
        names.push(0);
        const isElsewhere = symbol.section == Section.Elsewhere;
        // Debuggers only name functions that say so.
        const type: u8 = match (symbol.section) { Text => 2, Data | Zero => 1, Elsewhere => 0 };
        symbols.push((isElsewhere || symbol.isExported ? 16 as u8 : 0) | type);
        symbols.push(0);
        put16(&mut symbols, match (symbol.section) { Text => TEXT, Data => DATA, Zero => ZEROS, Elsewhere => 0 });
        put64(&mut symbols, symbol.offset as u64);
        put64(&mut symbols, 0);
    }
    let sectionNames = Vector<u8>.new();
    let nameStarts = Vector<u32>.new();
    for (const name of &SECTION_NAMES) {
        nameStarts.push(sectionNames.length as u32);
        sectionNames.append(name.bytes());
        sectionNames.push(0);
    }
    let debugNames = Vector<u32>.new();
    for (const name of &TABLES) {
        debugNames.push(sectionNames.length as u32 + 5);
        sectionNames.append(`.rela.debug_${*name}\0`.bytes());
    }

    let out = Vector<u8>.new();
    // A file with 64 bits that stores the lowest byte first.
    out.append(&[0x7F as u8, 'E' as u8, 'L' as u8, 'F' as u8, 2, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
    out.resize(64, 0);
    const empty: []u8 = [];
    const contents: [[]u8; 10] = [empty, &file.text, &file.data, empty, &text, &data, empty, &symbols, &names, &sectionNames];
    let headers = Vector<Header>.new();
    for (const n of 0..SECTIONS) {
        const entry: usize = match (n) { 4 | 5 | 7 => 24, _ => 0 };
        // Code of ARM refers to its own pages.
        const align: usize = match (n) { 0 => 0, 1 => isX64 ? 16 : 4096, 2 | 3 => 16, 4 | 5 | 7 => 8, _ => 1 };
        if (align > 1) { fillTo(&mut out, align); }
        headers.push(Header {
            type: match (n) { 0 => 0, 3 => 8, 4 | 5 => 4, 7 => 2, 8 | 9 => 3, _ => 1 }, flags: match (n) { 1 => 6, 2 | 3 => 3, 4 | 5 => 64, _ => 0 },
            start: out.length, size: n == ZEROS as usize ? file.zeroSize : contents[n].length,
            link: match (n) { 4 | 5 => SYMBOLS, 7 => NAMES, _ => 0 }, info: match (n) { 4 => TEXT, 5 => DATA, 7 => locals, _ => 0 },
            align: align, entry: entry,
        });
        out.append(contents[n]);
    }
    for (const n of 0..tables) {
        const table = file.debug.all()[n];
        nameStarts.push(debugNames[n]);
        headers.push(Header { type: 1, flags: 0, start: out.length, size: table.bytes.length, link: 0, info: 0, align: 1, entry: 0 });
        out.append(&table.bytes);
    }
    for (const n of 0..tables) {
        let links = Vector<u8>.new();
        const table = file.debug.all()[n];
        for (const item of &table.mentions) {
            const (symbol, size): (u32, usize) = match (item.origin) {
                Text => (numbers[0], 8), Data => (numbers[1], 8), Zero => (numbers[2], 8), Abbreviations => (firstTable + 1, 4),
                Lines => (firstTable + 2, 4), Ranges => (firstTable + 3, 4), Frames => (firstTable + 4, 4),
            };
            let addend: i64 = 0;
            for (const k of 0..size) { addend |= table.bytes[item.at as usize + k] as i64 << (k * 8) as i64; }
            relocation(&mut links, item.at, symbol, isX64 ? (size == 8 ? 1 : 10) : (size == 8 ? 257 : 258), addend);
        }
        fillTo(&mut out, 8);
        // The name of the section it is about, with a prefix.
        nameStarts.push(debugNames[n] - 5);
        headers.push(Header {
            type: 4, flags: 64, start: out.length, size: links.length, link: SYMBOLS, info: (SECTIONS + n) as u32, align: 8, entry: 24,
        });
        out.append(&links);
    }
    headers[0].start = 0;
    fillTo(&mut out, 8);
    const headersAt = out.length;
    for (const n of 0..headers.length) {
        const header = &headers[n];
        put32(&mut out, nameStarts[n]);
        put32(&mut out, header.type);
        for (const value of [header.flags, 0, header.start as u64, header.size as u64]) { put64(&mut out, *value); }
        put32(&mut out, header.link);
        put32(&mut out, header.info);
        put64(&mut out, header.align as u64);
        put64(&mut out, header.entry as u64);
    }
    let head = Vector<u8>.new();
    put16(&mut head, 1);
    put16(&mut head, isX64 ? 62 : 183);
    put32(&mut head, 1);
    put64(&mut head, 0);
    put64(&mut head, 0);
    put64(&mut head, headersAt as u64);
    put32(&mut head, 0);
    for (const value of [64, 0, 0, 64, headers.length as u32, SECTIONS as u32 - 1] as [u32; 6]) { put16(&mut head, *value); }
    (&mut out)[16..64].copyFrom(&head);
    return out;
}
