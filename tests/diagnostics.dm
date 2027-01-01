// Compares reported errors with the `//! text` markers in tests/errors.
// Run from the repository root.
import { Compiler } from "../compiler/compiler.dm";
import * as driver from "../compiler/driver.dm";
import { Entry } from "../compiler/driver.dm";
import { Severity } from "../compiler/source.dm";
import { readDirectory, readText } from "std/fs";
import { environment } from "std/process";

// Report differences for one file and return whether there were none.
function matches(path: str): bool {
    const text = readText(path).expect("cannot read a test file");
    let compiler = Compiler.new(`${environment("DOOM_HOME") ?? String.from(".")}/std`);
    if (compiler.load(path)) { const _ = compiler.translate(Entry.Library, false, false); }
    if (compiler.sources.errors == 0) { compiler.checkGenerics(); }
    let good = true;
    let used = Vector<usize>.new();
    let number: u32 = 0;
    for (const line of text.lines()) {
        number += 1;
        const at = line.indexOf("//! ");
        if (at == null) { continue; }
        const wanted = line[at + 4..];
        let found = false;
        for (const i of 0..compiler.sources.diagnostics.length) {
            const item = &compiler.sources.diagnostics[i];
            if (compiler.sources.locate(item.start).line != number || !item.message.contains(wanted)) { continue; }
            found = true;
            used.push(i);
        }
        if (!found) {
            println(`\n${path}:${number}: missing: ${wanted}`);
            good = false;
        }
    }
    for (const i of 0..compiler.sources.diagnostics.length) {
        if (used.contains(&i) || compiler.sources.diagnostics[i].severity == Severity.Note) { continue; }
        println(`\nunexpected: ${compiler.sources.render(&compiler.sources.diagnostics[i])}`);
        good = false;
    }
    return good;
}

test "errors are reported where they occur" {
    let names = readDirectory("tests/errors").expect("run the tests from the repository root");
    names.sort();
    let good = true;
    for (const name of &names) {
        if (name.endsWith(".dm") && !matches(`tests/errors/${name}`)) { good = false; }
    }
    assert(good, "diagnostics differ");
}
