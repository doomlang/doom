// Counts the words of files, or of the standard input.
//     doom run examples/words.dm README.md
import { readText } from "std/fs";
import { readInput } from "std/io";
import { IoError } from "std/os";
import { args } from "std/process";

function count(text: str, counts: &mut Map<String, i32>): void {
    for (const line of text.lines()) {
        for (const part of line.split(" ")) {
            const word = part.toLowerAscii();
            if (word.length == 0) { continue; }
            const known = counts.getMut(word.asStr());
            if (known != null) { *known += 1; } else { counts.set(word, 1); }
        }
    }
}

function main(): Result<void, IoError> {
    let counts = Map<String, i32>.new();
    const files = args();
    for (const file of &files) { count(&readText(file)?, &mut counts); }
    if (files.isEmpty()) {
        const input = String.fromUtf8(&readInput()?) ?? String.new();
        count(&input, &mut counts);
    }

    let entries = counts.iterate().map((entry) => (*entry.1, entry.0.asStr())).collect();
    // Most frequent first, then in alphabetical order.
    entries.sortBy((a, b) => a.0 != b.0 ? b.0.compare(&a.0) : a.1.compare(&b.1));
    for (const (times, word) of entries.iterate().take(10)) { println(`${times.toString().padStart(6)}  ${word}`); }
    return Ok();
}
