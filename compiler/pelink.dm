// Makes programs for Windows without running a linker every time.
//
// Programs need the runtime and the C library, and only the linker of the
// system knows how to start that one. So it links both once, to a program that
// does nothing and lists where its functions are. This file adds the code of
// a DOOM program to a copy of that base.
import { ObjectFile, Section } from "./assemble.dm";
import { get16, get32, get64, pageBits, roundUp, set32, set64 } from "./linker.dm";
import { fillTo, put16, put32, put64 } from "./macho.dm";
import { LinkKind } from "./native.dm";
import { truncate } from "std/core/intrinsics";
import { Processor } from "std/os";

// Marks the list of functions in the base.
const MARK: str = "doom program 01";
const SECTION: usize = 40;
// Sections that get added: code, data, and the places with addresses.
const ADDED: usize = 3;

// Functions of the runtime that an object file defines.
export function runtimeNames(bytes: []u8): Vector<String> {
    let out = Vector<String>.new();
    if (bytes.length < 20) { return out; }
    const (symbols, count) = (get32(bytes, 8) as usize, get32(bytes, 12) as usize);
    const texts = symbols + count * 18;
    let n: usize = 0;
    while (n < count) {
        const at = symbols + n * 18;
        // Each symbol can have some entries that describe it further.
        n += 1 + bytes[at + 17] as usize;
        const isLong = get32(bytes, at) == 0;
        const start = isLong ? texts + get32(bytes, at + 4) as usize : at;
        let end = start;
        while (end < bytes.length && bytes[end] != 0 && (isLong || end < at + 8)) { end += 1; }
        const section = get16(bytes, at + 12);
        if (bytes[at + 16] != 2 || section == 0 || section >= 0xFF00) { continue; }
        const name = String.fromUtf8Lossy(bytes[start..end]);
        if (name.startsWith("doom_")) { out.push(name); }
    }
    return out;
}

// The C file of a base, which lists functions and calls the DOOM program.
export function baseSource(names: &Vector<String>): String {
    let out = String.from("// The start of programs, which lists what they can call.\n");
    for (const n of 0..names.length) { out.push(`extern char s${n}[] __asm__("${names[n]}");\n`); }
    out.push("static int missing(int count, char **words) { return 127; }\n");
    out.push(`struct { char mark[16]; int (*main)(int, char **); char *names[${names.length + 1}]; } doom_base = { "${MARK}", missing, {\n`);
    for (const n of 0..names.length) { out.push(`s${n},\n`); }
    out.push("0 } };\nint main(int count, char **words) { return doom_base.main(count, words); }\n");
    return out;
}

struct Base {
    out: Vector<u8>;
    // Where the parts of the header are.
    header: usize;
    sections: usize;
    count: usize;
    // Programs expect to be at this address, but can be anywhere.
    address: u64;

    private function option(self: &Base, distance: usize): usize { return self.header + 24 + distance; }

    private function sectionWord(self: &Base, section: usize, word: usize): usize {
        return get32(&self.out, self.sections + section * SECTION + word * 4) as usize;
    }

    // Where bytes at a distance from the start of the program are in the file.
    private function inFile(self: &Base, place: usize): usize | null {
        for (const n of 0..self.count) {
            const (start, size) = (self.sectionWord(n, 3), self.sectionWord(n, 4));
            if (place >= start && place < start + size) { return place - start + self.sectionWord(n, 5); }
        }
        return null;
    }
}

function open(bytes: []u8, processor: Processor): Result<Base, String> {
    if (bytes.length < 1024 || get16(bytes, 0) != 0x5A4D) { return Err(String.from("a base of another kind")); }
    const header = get32(bytes, 60) as usize;
    const isRight = get32(bytes, header) == 0x4550 && get16(bytes, header + 24) == 0x20B
        && get16(bytes, header + 4) == (processor == Processor.X86_64 ? 0x8664 : 0xAA64);
    if (!isRight) { return Err(String.from("a base for another processor")); }
    return Ok(Base {
        out: Vector<u8>.from(bytes), header: header, sections: header + 24 + get16(bytes, header + 20) as usize, count: get16(bytes, header + 6) as usize,
        address: get64(bytes, header + 48),
    });
}

// Lists places with addresses, for when the program is somewhere else.
function relocations(places: &Vector<usize>): Vector<u8> {
    let out = Vector<u8>.new();
    let start: usize = 0;
    let n: usize = 0;
    while (n < places.length) {
        const page = places[n] / 4096;
        start = out.length;
        put32(&mut out, (page * 4096) as u32);
        put32(&mut out, 0);
        while (n < places.length && places[n] / 4096 == page) {
            put16(&mut out, 10 << 12 | (places[n] % 4096) as u32);
            n += 1;
        }
        fillTo(&mut out, 4);
        const size = (out.length - start) as u32;
        set32(&mut out, start + 4, size);
    }
    return out;
}

// Add a program to a base. `names` are the functions that the base lists.
export function linkOnBase(bytes: []u8, names: &Vector<String>, program: &ObjectFile, processor: Processor, hasConsole: bool): Result<Vector<u8>, String> {
    let base = open(bytes, processor)?;
    const isX64 = processor == Processor.X86_64;
    const headersEnd = get32(bytes, base.option(60)) as usize;
    if (base.sections + (base.count + ADDED) * SECTION > headersEnd) { return Err(String.from("a header without room")); }

    // The list with the functions
    const mark = MARK.bytes();
    const list = bytes.windows(mark.length).findIndex((part) => part == mark);
    if (list == null) { return Err(String.from("a base without a list")); }
    let known = Map<str, usize>.new();
    for (const n of 0..names.length) { known.set(names[n].asStr(), (get64(bytes, list! + 24 + n * 8) - base.address) as usize); }

    // Code, data with the zeros behind it, and the list of addresses follow
    // the last section.
    const (align, fileAlign) = (get32(bytes, base.option(32)) as usize, get32(bytes, base.option(36)) as usize);
    let end: usize = 0;
    for (const n of 0..base.count) { end = end.max(base.sectionWord(n, 3) + base.sectionWord(n, 2).max(base.sectionWord(n, 4))); }
    const code = roundUp(end, align);
    const data = roundUp(code + program.text.length.max(1), align);
    const zeros = roundUp(data + program.data.length, 16);
    const addresses = roundUp(zeros + program.zeroSize.max(1), align);

    let places = Vector<usize>.new();
    let main: usize | null = null;
    for (const symbol of &program.symbols) {
        const start = match (symbol.section) { Text => code, Data => data, Zero => zeros, Elsewhere => 0 };
        if (symbol.section == Section.Elsewhere) {
            const place = known.get(symbol.name.asStr());
            if (place == null) { return Err(`the missing function '${symbol.name}'`); }
            places.push(*place!);
            continue;
        }
        if (symbol.isExported && symbol.name == "main") { main = start + symbol.offset; }
        places.push(start + symbol.offset);
    }
    if (main == null) { return Err(String.from("a missing main function")); }

    let text = program.text.clone();
    for (const link of &program.textLinks) {
        const at = code + link.at as usize;
        const to = (places[link.symbol] as i64 + link.addend as i64) as usize;
        const distance = to as i64 - at as i64;
        if (isX64) {
            set32(&mut text, link.at as usize, truncate<u32, i64>(distance - 4));
        } else if (link.kind == LinkKind.Call) {
            if (distance >= 134217728 || distance < -134217728) { return Err(String.from("more than 128 megabytes of code")); }
            change(&mut text, link.at as usize, truncate<u32, i64>(distance >> 2) & 0x03FFFFFF);
        } else {
            change(&mut text, link.at as usize, pageBits(at, to));
            change(&mut text, link.at as usize + 4, (to & 4095) as u32 << 10);
        }
    }
    let values = program.data.clone();
    let words = Vector<usize>.new();
    for (const link of &program.dataLinks) {
        set64(&mut values, link.at as usize, base.address + places[link.symbol] as u64 + link.addend);
        words.push(data + link.at as usize);
    }
    words.sort();
    set64(&mut base.out, list! + 16, base.address + main! as u64);

    // Programs that always are at the same address have no such list.
    const (oldAt, oldSize) = (get32(bytes, base.option(152)) as usize, get32(bytes, base.option(156)) as usize);
    let moved = Vector<u8>.new();
    if (oldSize > 0) {
        const start = base.inFile(oldAt) ?? return Err(String.from("a list of addresses in an unknown place"));
        moved.append(bytes[start..start + oldSize]);
        fillTo(&mut moved, 4);
        moved.append(&relocations(&words));
    }

    const total = roundUp(addresses + moved.length.max(1), align);
    for (const (name, contents, place, size, flags) of [
        (".doom", &text, code, text.length.max(1), 0x60000020), (".ddata", &values, data, zeros + program.zeroSize.max(1) - data, 0xC0000040),
        (".dreloc", &moved, addresses, moved.length.max(1), 0x42000040),
    ] as [(str, []u8, usize, usize, u32); 3]) {
        fillTo(&mut base.out, fileAlign);
        let entry = Vector<u8>.from(name.bytes());
        fillTo(&mut entry, 8);
        put32(&mut entry, *size as u32);
        put32(&mut entry, *place as u32);
        put32(&mut entry, roundUp(contents.length, fileAlign) as u32);
        put32(&mut entry, contents.isEmpty() ? 0 : base.out.length as u32);
        put64(&mut entry, 0);
        put32(&mut entry, 0);
        put32(&mut entry, *flags);
        const at = base.sections + base.count * SECTION;
        (&mut base.out)[at..at + SECTION].copyFrom(&entry);
        base.out.append(*contents);
        base.count += 1;
    }
    fillTo(&mut base.out, fileAlign);
    base.out[base.header + 6] = base.count as u8;
    const sizeAt = base.option(56);
    set32(&mut base.out, sizeAt, total as u32);
    // Without a console, a program only has the windows that it opens.
    base.out[base.option(68)] = hasConsole ? 3 : 2;
    // The sum only matters for drivers.
    set32(&mut base.out, sizeAt + 8, 0);
    if (oldSize > 0) {
        const listAt = base.option(152);
        set32(&mut base.out, listAt, addresses as u32);
        set32(&mut base.out, listAt + 4, moved.length as u32);
    }
    return Ok(base.out);
}

// Add bits to an instruction.
function change(out: &mut Vector<u8>, at: usize, bits: u32): void {
    const code = get32(out, at);
    set32(out, at, code | bits);
}
