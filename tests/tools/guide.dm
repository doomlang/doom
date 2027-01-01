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

// Check the blocks of one file.
function examine(file: str, least: usize): void {
    const space = Workspace.new("guide");
    const found = blocks(file);
    assert(found.length >= least, "blocks");
    // Files that some blocks embed.
    space.write("help.txt", "help");
    space.write("templates/page.html", "<p></p>");
    for (const block of &found) { space.write(&block.name, &block.text); }
    const wrong = parallelMap(found.asSlice(), (block) => space.doom(".", ["check", block.name.asStr()]) == null);
    for (const (block, failed) of found.iterate().zip(wrong.iterate())) { assert(!*failed, `${file} ${block.name}`); }
}

test "the library reference is current" {
    if (!supported()) { return; }
    const space = Workspace.new("reference");
    const root = canonicalPath("std").expect("std");
    assert(space.doom(".", ["doc", &root, "-o", "std.md"]) != null);
    assert(space.read("std.md") == readText("docs/std.md").expect("docs/std.md"), "run `doom doc std -o docs/std.md`");
}

test "pages name the version they describe" {
    const source = readText("compiler/options.dm").expect("options");
    const start = source.indexOf("VERSION = \"").expect("version") + 11;
    const version = source[start..start + source[start..].indexOf("\"").expect("end")];
    const minor = &version[..version.lastIndexOf(".").expect("minor")];
    for (const page of ["spec", "status"] as [str; 2]) {
        assert(readText(`docs/${*page}.md`).expect("page").contains(`version ${minor}`), `docs/${*page}.md names another version than ${minor}`);
    }
}

// The skill repeats the page for agents, so that an agent has to read one file.
test "the skill for agents is current" {
    const skill = readText("skills/doom/SKILL.md").expect("skill");
    const page = readText("docs/agents.md").expect("page");
    const part = &page[page.indexOf("\n## Tools\n").expect("tools")..];
    assert(skill.startsWith("---\nname: doom\ndescription: "));
    assert(skill.endsWith(part), "run `sh tools/skill.sh`");
}

test "examples in the documentation" {
    if (!supported()) { return; }
    examine("docs/guide.md", 20);
    examine("README.md", 1);
    examine("docs/agents.md", 1);
    examine("docs/commands.md", 1);
}
