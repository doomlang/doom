import { Compiler } from "../../compiler/compiler.dm";
import * as driver from "../../compiler/driver.dm";
import * as lint from "../../compiler/lint.dm";
import { Entry } from "../../compiler/driver.dm";
import { createDirectories, removeTree, writeText } from "std/fs";
import { environment, id } from "std/process";

// The messages for a program, one per line.
function warnings(text: str): String {
    const directory = `${environment("TMPDIR") ?? String.from("/tmp")}/doom-lint-${id()}`;
    createDirectories(&directory).expect("directory");
    const path = `${directory}/main.dm`;
    writeText(&path, text).expect("write");
    let compiler = Compiler.new(`${environment("DOOM_HOME") ?? String.from(".")}/std`);
    assert(compiler.load(&path) && compiler.translate(Entry.Library, false, false) != null, "the program is invalid");
    compiler.lint();
    removeTree(&directory).expect("remove");
    let out = String.new();
    for (const item of &compiler.sources.diagnostics) { out.push(`${item.message}\n`); }
    return out;
}

test "unused names" {
    const found = warnings(`import { gcd, lcm } from "std/math";
import * as fs from "std/fs";
const used = 1;
const unused = 2;
function helper(): i32 { return used; }
export function shared(): void {}
function main(): void {
    const a = helper();
    const b = 1;
    const (c, _) = (b, 2);
    const _d = 3;
    println(lcm(4, 6));
}
`);
    assert(found == `unused import 'gcd'
unused import 'fs'
unused constant 'unused'
unused variable 'a', write '_' to ignore the value
unused variable 'c', write '_' to ignore the value
`, &found);
}

test "unwrapping after a null check" {
    const found = warnings(`function read(value: Result<i32, String> | null, other: i32 | null): i32 {
    const x = value;
    if (x == null || other == null) { return 0; }
    const y: i32 = x!;
    return y + other!;
}
function both<T>(value: T | null | null): void {
    if (value != null) { const _ = value!; }
}
function plain(value: Result<i32, String> | null): i32 {
    return match (value) { Some(x) => x!, None => 0 };
}
function main(): void {
    println(read(null, null) + plain(null));
    both<i32>(null);
    both<bool>(null);
}
`);
    assert(found == `'x' is not null here, so '!' unwraps the Result inside and can panic
'value' is not null here, so '!' unwraps the optional value inside and can panic
`, &found);
}

test "files of the standard library" {
    // Imports reach the same file by another path.
    const standard = `${environment("DOOM_HOME") ?? String.from(".")}/std`;
    for (const name of ["args.dm", "prelude.dm", "core/text.dm"]) {
        let compiler = Compiler.new(standard.clone());
        assert(compiler.load(&`${standard}/../std/${name}`) && compiler.translate(Entry.Library, false, false) != null, *name);
    }
}
