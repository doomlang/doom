// Every code block of the documentation is a complete program that builds
// without errors.
import { supported, Workspace } from "./workspace.dm";
import { canonicalPath, readText } from "std/fs";
import { parallelMap } from "std/thread";

struct Block implements Clone {
    name: String;
    text: String;
}

function blocks(file: str): Vector<Block> {
    const text = readText(file).expect(file);
    let out = Vector<Block>.new();
    let current: String | null = null;
    let start = 0;
    let number = 0;
    for (const line of text.lines()) {
        number += 1;
        if (line == "```typescript") {
            current = String.new();
            start = number;
            continue;
        }
        if (line == "```" && current != null) {
            out.push(Block { name: `line${start}.dm`, text: current! });
            current = null;
            continue;
        }
        match (&mut current) {
            Some(code) => {
                code.push(line);
                code.push("\n");
            },
            None => {},
        }
    }
    return out;
}

test "examples in the guide" {
    if (!supported()) { return; }
    const space = Workspace.new("guide");
    const found = blocks("docs/guide.md");
    assert(found.length > 20, "blocks");
    for (const block of &found) { space.write(&block.name, &block.text); }
    const wrong = parallelMap(found.asSlice(), (block) => space.doom(".", ["check", block.name.asStr()]) == null);
    for (const (block, failed) of found.iterate().zip(wrong.iterate())) { assert(!*failed, `docs/guide.md ${block.name}`); }
}

test "the library reference is current" {
    if (!supported()) { return; }
    const space = Workspace.new("reference");
    const root = canonicalPath("std").expect("std");
    assert(space.doom(".", ["doc", &root, "-o", "std.md"]) != null);
    assert(space.read("std.md") == readText("docs/std.md").expect("docs/std.md"), "run `doom doc std -o docs/std.md`");
}
