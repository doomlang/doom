// Builds programs in several C files and reuses compiled objects.
import { sizeOf } from "std/core/intrinsics";
import { readDirectory } from "std/fs";
import { System, system } from "std/os";
import { programName, supported, Workspace } from "./workspace.dm";

// Names of the cached objects.
function objects(space: &Workspace): Vector<String> {
    let names = readDirectory(`${space.root}/cache/objects`).expect("cache");
    names.sort();
    return names.intoIterator().filter((name) => name.endsWith(".o")).collect();
}

// A program with enough functions for several units.
function program(changed: str): String {
    let text = String.from("interface Shape { function area(self: &Self): i64; }\n");
    text.push("let total: i64 = 0;\nconst NAMES = [\"a\", \"b\"];\n");
    for (const i of 0..400) {
        text.push(`struct S${i} implements Shape {
            side: i64;
            label: String;
            function area(self: &Self): i64 { return self.side * self.side + ${i}; }
        }
        function use${i}(count: i64): i64 {
            const shape = S${i} { side: count, label: String.from(NAMES[${i % 2}]) };
            const view: &dyn Shape = &shape;
            const add: (i64) => i64 = (x) => x + view.area();
            const text = \`\${shape.label}\${add(1)}\`;
            assert(text.length > 1);
            return add(${i == 7 ? changed : "1"});
        }
        `);
    }
    text.push("function main(): void {\n");
    for (const i of 0..400) { text.push(`unsafe { total += use${i}(${i}); }\n`); }
    text.push("println(unsafe { total });\n}\n");
    return text;
}

test "changes only compile the parts they affect" {
    if (!supported()) { return; }
    const space = Workspace.new("build");
    space.write("main.dm", &program("1"));
    assert(space.doom(".", ["run", "--backend", "c", "main.dm"]) == "21333600\n");
    const first = objects(&space);
    assert(first.length > 3);
    assert(space.doom(".", ["run", "--backend", "c", "--jobs", "1", "main.dm"]) == "21333600\n");
    assert(objects(&space) == first);
    space.write("main.dm", &program("5"));
    assert(space.doom(".", ["run", "--backend", "c", "main.dm"]) == "21333604\n");
    assert(objects(&space).length == first.length + 1);
    assert(space.doom(".", ["build", "main.dm", "--release", "-o", "fast"]) != null);
    assert(space.run(".", `${space.root}/${programName("fast")}`, []) == "21333604\n");
}

test "sizes of pointers on other targets" {
    if (!supported()) { return; }
    const space = Workspace.new("sizes");
    space.write("main.dm", `import { sizeOf } from "std/core/intrinsics";
        const COUNT: usize = comptime { [1 as u8, 2].toVector().length };
        function main(): void { println(comptime sizeOf<String>() + COUNT); }`);
    assert(space.doom(".", ["run", "--backend", "c", "main.dm"]) == Some(`${sizeOf<String>() + 2}\n`));
    assert(space.doom(".", ["check", "main.dm", "--target", "wasm32-wasi"]) == null);
}

const AGAIN: str = `import { args, Command, executablePath, programName } from "std/process";
import { Thread } from "std/thread";
function main(): void {
    const list = args();
    if (list.length == 1) { println("child 1"); return; }
    const own = executablePath()!;
    println(\`\${own == programName()} \${list.length}\`);
    let again = Command.new(&own);
    again.arg("child");
    assert(again.run()! == 0);
    let sum = Thread.start(() => 40 + 2)!;
    println(\`sum \${sum.join()}\`);
}
`;

test "programs do the same with and without a C compiler" {
    if (!supported()) { return; }
    const space = Workspace.new("backends");
    space.write("main.dm", &program("3"));
    space.write("broken.dm", "function main(): void { let sum: u8 = 250; while (true) { sum += 1; } }\n");
    for (const backend of ["native", "c"] as [str; 2]) {
        assert(space.doom(".", ["run", "--backend", *backend, "main.dm"]) == "21333602\n");
        assert(space.doom(".", ["run", "--backend", *backend, "broken.dm"]) == null);
    }
    // This program is loaded by `doom` and still has to know its own file,
    // which also runs without `doom`.
    space.write("again.dm", AGAIN);
    for (const backend of ["native", "c"] as [str; 2]) {
        assert(space.doom(".", ["run", "--backend", *backend, "again.dm", "a", "b"]) == "true 2\nchild 1\nsum 42\n");
    }
    // A flag for the linker needs the one of the system.
    assert(space.doom(".", ["run", "--backend", "native", "--link", "-lm", "main.dm"]) == "21333602\n");
}

test "a build compares contents, not times" {
    if (!supported() || system() == System.Windows) { return; }
    const space = Workspace.new("contents");
    const main = `${space.root}/main.dm`;
    for (const word of ["A1", "B1"] as [str; 2]) {
        space.write("main.dm", `function main(): void { println("${*word}"); }\n`);
        // Both versions have the same size and time, as with `cp -p`.
        assert(space.run(".", "touch", ["-t", "202601010000", &main]) != null);
        assert(space.doom(".", ["build", "main.dm", "-o", "app"]) != null);
        assert(space.run(".", `${space.root}/app`, []) == Some(`${*word}\n`));
    }
}
