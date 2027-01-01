// Writes object files for Windows.
import { ObjectFile, Section } from "./assemble.dm";
import { LinkKind } from "./native.dm";
import { fillTo, put16, put32 } from "./macho.dm";
import { Processor } from "std/os";

// Sizes of the header of a file and of a section.
const HEADER: usize = 20;
const SECTION: usize = 40;
// The instructions of ARM have room for distances of this many bytes. Code
// that needs more refers to another symbol.
const REACH: u64 = 1 << 19;

// Collects the symbols, whose long names are behind them.
struct Table {
    symbols: Vector<u8>;
    names: Vector<u8>;
    count: u32;

    function add(self: &mut Table, name: str, section: Section, offset: usize, isShared: bool): u32 {
        if (name.length <= 8) {
            self.symbols.append(name.bytes());
            for (const _ of name.length..8) { self.symbols.push(0); }
        } else {
            put32(&mut self.symbols, 0);
            put32(&mut self.symbols, self.names.length as u32 + 4);
            self.names.append(name.bytes());
            self.names.push(0);
        }
        put32(&mut self.symbols, offset as u32);
        put16(&mut self.symbols, match (section) { Text => 1, Data => 2, Zero => 3, Elsewhere => 0 });
        // A function, or nothing in particular
        put16(&mut self.symbols, section == Section.Text ? 0x20 : 0);
        self.symbols.push(isShared ? 2 : 3);
        self.symbols.push(0);
        self.count += 1;
        return self.count - 1;
    }
}

function relocation(out: &mut Vector<u8>, at: u32, symbol: u32, kind: u32): void {
    put32(out, at);
    put32(out, symbol);
    put16(out, kind);
}

// Add bits to an instruction.
function patch(bytes: []mut u8, at: usize, bits: u32): void {
    for (const n of 0..4) { bytes[at + n] |= (bits >> (n * 8) as u32 & 255) as u8; }
}

export function writeCoff(file: &ObjectFile, processor: Processor): Vector<u8> {
    const isX64 = processor == Processor.X86_64;
    let table = Table { symbols: Vector.new(), names: Vector.new(), count: 0 };
    for (const symbol of &file.symbols) {
        table.add(&symbol.name, symbol.section, symbol.offset, symbol.isExported || symbol.section == Section.Elsewhere);
    }

    // Distances from a symbol are in the code and data themselves.
    let text = file.text.clone();
    let codeLinks = Vector<u8>.new();
    let anchors = Map<(u32, u64), u32>.new();
    for (const link of &file.textLinks) {
        const at = link.at as usize;
        if (isX64) {
            patch(&mut text, at, (link.addend & 0xFFFFFFFF) as u32);
            relocation(&mut codeLinks, link.at, link.symbol, 4);
            continue;
        }
        if (link.kind == LinkKind.Call) { relocation(&mut codeLinks, link.at, link.symbol, 3); continue; }
        let symbol = link.symbol;
        const addend = (link.addend % REACH) as u32;
        if (link.addend >= REACH) {
            const key = (link.symbol, link.addend / REACH);
            const known = anchors.get(key);
            if (known == null) {
                const target = &file.symbols[link.symbol];
                symbol = table.add(`part_${key.1}`, target.section, target.offset + (key.1 * REACH) as usize, false);
                anchors.set(key, symbol);
            } else {
                symbol = *known!;
            }
        }
        patch(&mut text, at, (addend & 3) << 29 | (addend >> 2) << 5);
        patch(&mut text, at + 4, (addend & 4095) << 10);
        relocation(&mut codeLinks, link.at, symbol, 4);
        relocation(&mut codeLinks, link.at + 4, symbol, 6);
    }
    let dataLinks = Vector<u8>.new();
    for (const link of &file.dataLinks) { relocation(&mut dataLinks, link.at, link.symbol, isX64 ? 1 : 14); }

    let out = Vector<u8>.new();
    put16(&mut out, isX64 ? 0x8664 : 0xAA64);
    put16(&mut out, 3);
    put32(&mut out, 0);
    // The place of the symbols, which is known at the end
    put32(&mut out, 0);
    put32(&mut out, table.count);
    put32(&mut out, 0);

    const empty: []u8 = [];
    let start = HEADER + 3 * SECTION;
    let bodies = Vector<u8>.new();
    for (const (name, bytes, links, flags) of [
        // Code of ARM refers to its own pages.
        (".text", &text, &codeLinks, 0x60000020 | (isX64 ? 0x00500000 as u32 : 0x00D00000)), (".data", &file.data, &dataLinks, 0xC0500040),
        (".bss", empty, empty, 0xC0500080),
    ] as [(str, []u8, []u8, u32); 3]) {
        const isZero = *name == ".bss";
        out.append(name.bytes());
        for (const _ of name.length..8) { out.push(0); }
        put32(&mut out, 0);
        put32(&mut out, 0);
        put32(&mut out, (isZero ? file.zeroSize : bytes.length) as u32);
        fillTo(&mut bodies, 4);
        put32(&mut out, isZero ? 0 : (start + bodies.length) as u32);
        bodies.append(*bytes);
        fillTo(&mut bodies, 4);
        put32(&mut out, links.isEmpty() ? 0 : (start + bodies.length) as u32);
        put32(&mut out, 0);
        // The first entry has the number when it does not fit here.
        const count = links.length / 10;
        const isLong = count >= 0xFFFF;
        put16(&mut out, isLong ? 0xFFFF : count as u32);
        put16(&mut out, 0);
        put32(&mut out, *flags | (isLong ? 0x01000000 as u32 : 0));
        if (isLong) { relocation(&mut bodies, count as u32 + 1, 0, 0); }
        bodies.append(*links);
    }
    fillTo(&mut bodies, 4);
    out.append(&bodies);
    const symbolsAt = out.length as u32;
    patch(&mut out, 8, symbolsAt);
    out.append(&table.symbols);
    put32(&mut out, table.names.length as u32 + 4);
    out.append(&table.names);
    return out;
}
