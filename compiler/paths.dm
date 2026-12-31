// Paths and programs that the user or the system names.
//
// The compiler works with `/` in all paths. Windows accepts it too, but people
// and variables there use `\`.
import { exists, isDirectory } from "std/fs";
import { System, system } from "std/os";
import { environment } from "std/process";

export function withSlashes(path: str): String {
    return system() == System.Windows ? path.replace("\\", "/") : String.from(path);
}

// A path from an environment variable. An empty one counts as missing.
export function placeFrom(name: str): String | null {
    const path = environment(name) ?? return null;
    return path.isEmpty() ? null : Some(withSlashes(&path));
}

// The directory of the user.
export function userDirectory(): String | null {
    return placeFrom("HOME") ?? placeFrom("USERPROFILE");
}

// Where a program lies, or null when the search path does not have it.
export function findProgram(name: str): String | null {
    if (name.contains("/") || name.contains("\\")) { return programAt(name); }
    const isWindows = system() == System.Windows;
    for (const directory of (environment("PATH") ?? String.new()).split(isWindows ? ";" : ":")) {
        const found = programAt(`${withSlashes(directory)}/${name}`);
        if (found != null) { return found; }
    }
    return null;
}

function programAt(path: str): String | null {
    if (system() == System.Windows && exists(`${path}.exe`)) { return `${path}.exe`; }
    return exists(path) && !isDirectory(path) ? Some(String.from(path)) : null;
}

// Split a command such as "zig cc" at its spaces. The path of the program can
// have spaces itself, as in "C:/Program Files/LLVM/bin/clang.exe".
export function commandWords(text: str): Vector<String> {
    let start: usize = 0;
    for (let at: usize = 0; at <= text.length; at += 1) {
        if (at < text.length && text.bytes()[at] != ' ') { continue; }
        const program = text[..at];
        if (!program.contains("/") && !program.contains("\\") || programAt(program) == null) { continue; }
        start = at;
        break;
    }
    let words = Vector<String>.new();
    if (start > 0) { words.push(String.from(text[..start])); }
    for (const word of text[start..].split(" ")) { if (!word.isEmpty()) { words.push(word.toString()); } }
    if (words.isEmpty()) { words.push(String.new()); }
    return words;
}

test "the path of a program can have spaces" {
    const words = commandWords("zig cc  -O1");
    assert(words.length == 3 && words[0] == "zig" && words[2] == "-O1");
    assert(commandWords("").length == 1);
    // This directory exists on every system that runs the tests, a program in
    // it does not.
    const missing = commandWords("/no such/clang -x");
    assert(missing.length == 3 && missing[0] == "/no");
}
