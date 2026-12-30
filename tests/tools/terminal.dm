// Help, suggestions, and colors of the command line tool.
import { canonicalPath } from "std/fs";
import { Command, Stream } from "std/process";
import { supported, Workspace } from "./workspace.dm";

// The output and messages of a command, with a variable of the environment.
function talk(space: &Workspace, arguments: []str, variable: str, value: str): (i32, String, String) {
    let command = Command.new(&space.tool);
    for (const argument of arguments) { command.arg(*argument); }
    command.workingDirectory(&space.root);
    if (!variable.isEmpty()) { command.variable(variable, value); }
    command.stdout(Stream.Pipe);
    command.stderr(Stream.Pipe);
    let child = command.spawn().expect("start");
    let output = Vector<u8>.new();
    while (child.read(4096, &mut output).expect("read") > 0) {}
    let errors = Vector<u8>.new();
    while (child.readError(4096, &mut errors).expect("read") > 0) {}
    const status = child.wait().expect("wait");
    return (status, String.fromUtf8(&output).expect("text"), String.fromUtf8(&errors).expect("text"));
}

test "every command has help" {
    if (!supported()) { return; }
    const space = Workspace.new("help");
    const (status, all, _) = talk(&space, ["help"], "", "");
    assert(status == 0 && !all.contains("\x1b"));
    let count = 0;
    for (const line of all.lines()) {
        if (line.contains("options:")) { break; }
        if (!line.startsWith("  ")) { continue; }
        const name = line.trim().split(" ").next()!;
        const (_, text, _) = talk(&space, ["help", name], "", "");
        assert(text.startsWith(&`usage: doom ${name}`));
        count += 1;
    }
    assert(count > 20);
    const (_, first, _) = talk(&space, ["build", "--help"], "", "");
    const (_, second, _) = talk(&space, ["help", "build"], "", "");
    assert(first == second && first.contains("--release"));
}

test "mistakes in commands and options get suggestions" {
    if (!supported()) { return; }
    const space = Workspace.new("mistakes");
    const (status, _, command) = talk(&space, ["biuld"], "", "");
    assert(status == 2 && command == "error: unknown command 'biuld', did you mean 'build'?\n");
    const (_, _, option) = talk(&space, ["build", "--relase"], "", "");
    assert(option == "error: unknown option '--relase', did you mean '--release'?\n");
    const (_, _, file) = talk(&space, ["app.dm"], "", "");
    assert(file.contains("doom run app.dm"));
}

test "colors only appear when they are wanted" {
    if (!supported()) { return; }
    const space = Workspace.new("colors");
    space.write("a.dm", "function main(): void { nope(); }\n");
    const (_, _, plain) = talk(&space, ["check", "a.dm"], "", "");
    assert(plain.startsWith("a.dm:1:25: error: unknown name 'nope'\n") && plain.endsWith("\n1 error\n"));
    assert(!plain.contains("\x1b"));
    const (_, _, colored) = talk(&space, ["check", "a.dm"], "CLICOLOR_FORCE", "1");
    assert(colored.contains("\x1b[1;31merror:\x1b[0m"));
    const (_, result, _) = talk(&space, ["check", "a.dm", "--json"], "CLICOLOR_FORCE", "1");
    assert(!result.contains("\x1b") && !result.contains("rendered"));
}

test "errors mention a library that is newer than the compiler" {
    if (!supported()) { return; }
    const space = Workspace.new("stale");
    const library = canonicalPath("std").expect("std");
    assert(space.run(".", "cp", ["-R", &library, "std"]) != null);
    space.write("a.dm", "function main(): void { nope(); }\n");
    assert(space.run(".", "touch", ["-t", "203501010000", "std/io.dm", "std/string.dm", "std/vector.dm"]) != null);
    const (_, _, messages) = talk(&space, ["check", "a.dm"], "DOOM_HOME", &space.root);
    assert(messages.contains("note: the standard library in") && messages.contains("tools/bootstrap.sh"));
}
