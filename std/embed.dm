// Files that become part of the program while it is compiled, such as pages,
// templates, and icons. The program needs none of them when it runs.
//
//     import { embedDirectory, embedText } from "std/embed";
//
//     const LICENSE = embedText("../LICENSE");
//
// Paths are literals, and start at the directory of the source file that has
// the call.
import { bitCast } from "./core/intrinsics.dm";

export extern "intrinsic" {
    // The contents of a file with text.
    function embedText(path: str): str;
    // The contents of any file.
    function embedBytes(path: str): []u8;
    // All files below a directory with their paths, such as "images/logo.png", in
    // the order of these paths. Files and directories whose names start with a dot
    // are left out.
    function embedDirectory(path: str): Vector<(str, []u8)>;
}

// The compiler turns files into text, which these functions take apart. A
// directory has the lengths of path and contents before every file.
function embeddedBytes(packed: str): []u8 { return packed.bytes(); }

function embeddedFiles(packed: str): Vector<(str, []u8)> {
    let files = Vector<(str, []u8)>.new();
    let rest = packed.bytes();
    while (!rest.isEmpty()) {
        const name = takeNumber(&mut rest);
        const content = takeNumber(&mut rest);
        // The compiler only takes paths that are valid text.
        files.push((unsafe { bitCast<[]u8, str>(rest[..name]) }, rest[name..name + content]));
        rest = rest[name + content..];
    }
    return files;
}

// A number and the space behind it.
function takeNumber(rest: &mut []u8): usize {
    let result: usize = 0;
    let at: usize = 0;
    while (rest[at] != ' ') {
        result = result * 10 + (rest[at] - '0') as usize;
        at += 1;
    }
    * rest = rest[at + 1..];
    return result;
}
