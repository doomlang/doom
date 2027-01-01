// Runs a program in gdb or lldb, whichever is there, and reads what it shows.
import { canonicalPath } from "std/fs";
import { Command } from "std/process";
import { Duration } from "std/time";
import { Processor, processor, System, system } from "std/os";
import { programName, supported, Workspace } from "./workspace.dm";

const PROGRAM: str = `
enum Shape { Dot, Circle(radius: f64), Named(name: String, size: u8) }

struct Info { tags: Vector<String>; level: u8; }

function look(infos: &Vector<Info>, names: []str): usize {
    const factor = 3 as usize;
    const scaled = (value: usize): usize => value * factor;
    return scaled(infos.length) + names.length;
}

export function main(): void {
    const infos = Vector.of([Info { tags: Vector.from(["a".toString(), "b".toString()]), level: 7 }]);
    const ages = Map.from([("ann", 31), ("bob", 44)]);
    const shapes = [Shape.Dot, Shape.Circle(1.5), Shape.Named("box".toString(), 200)];
    const some: i32 | null = Some(5);
    const none: String | null = null;
    const count: i64 = -12;
    for (const count of 0..2) {
        if (count == 1) { println(look(&infos, ["x", "yy"])); }
    }
    println(ages.length + shapes.length + (some ?? 0) as usize + (none == null ? 1 : 0) + count.abs() as usize);
}
`;

function isInstalled(name: str): bool {
    let command = Command.new(name);
    command.arg("--version");
    return match (command.output()) { Ok(result) => result.status == 0, Err(_) => false };
}

// Everything that the debugger prints.
function session(space: &Workspace, commands: []str): String {
    space.build(["build", "main.dm", "--backend", "native", "-o", programName("app")]);
    const script = canonicalPath("tools/debugger.py").expect("run the tests from the repository root");
    const isMac = system() == System.MacOs;
    const load = isMac ? `command script import ${script}` : `source ${script}`;
    let command = Command.new(isMac ? "lldb" : "gdb");
    for (const argument of isMac ? ["--batch", "--no-lldbinit"] : ["-batch", "-nx"]) { command.arg(*argument); }
    command.arg(isMac ? "-o" : "-ex");
    command.arg(&load);
    for (const text of commands) {
        command.arg(isMac ? "-o" : "-ex");
        command.arg(text);
    }
    command.arg(programName("app"));
    command.workingDirectory(&space.root);
    const result = command.capture([], Duration.fromSeconds(100)).expect("start");
    return String.fromUtf8Lossy(&result.stdout);
}

function hasDebugger(): bool {
    // Programs for Macs with an Intel processor are described through C.
    if (system() == System.MacOs && processor() != Processor.Arm64) { return false; }
    return supported() && system() != System.Windows && isInstalled(system() == System.MacOs ? "lldb" : "gdb");
}

function expect(text: str, parts: []str): void {
    for (const part of parts) { assert(text.contains(*part), `'${*part}' is missing in\n${text}`); }
}

test "debuggers show lines and values" {
    if (!hasDebugger()) { return; }
    const isMac = system() == System.MacOs;
    const space = Workspace.new("debugger");
    space.write("main.dm", PROGRAM);
    const commands: []str = isMac ? ["b closure", "run", "v value factor", "up", "v", "bt", "up", "v", "kill"]
        : ["b closure", "run", "info args", "p factor", "up", "info args", "bt", "up", "info locals", "kill"];
    const text = session(&space, commands);
    expect(&text, [
        "main.dm:8", "main.dm:9", "main.dm:20", "Vector of 1", "slice of 2", "Map of 2", "tags = Vector of 2", "level = 7", "\"ann\"", "44", "Circle",
        "1.5", "name = \"box\"", "size = 200", "some = 5", "none = null",
    ]);
    // The inner name hides the outer one, and the closure knows its capture.
    expect(&text, isMac ? ["(usize) value = 1", "(usize) factor = 3", "(i32) count = 1", "(i64) count = -12"]
        : ["value = 1", "$1 = 3", "count = 1", "count = -12"]);
}

test "debuggers show who called a function that panics" {
    if (!hasDebugger()) { return; }
    const space = Workspace.new("debugger-panic");
    space.write("main.dm", `
function pick(list: []i32, at: usize): i32 {
    return list[at];
}

export function main(): void { println(pick(&[1, 2], "ab".length + 1)); }
`);
    expect(&session(&space, ["b doom_rt_panic", "run", "bt", "kill"]), ["at=3) at main.dm:3", "main.dm:6"]);
}
