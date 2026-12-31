import { CompressError } from "std/compress";
import { createTemporaryDirectory, readText, removeTree } from "std/fs";
import { IoError, System, system } from "std/os";
import { Entry, EntryKind } from "std/tar";
import { assertEqual, assertText } from "std/testing";
import { extractZip, packZip, unpackZip } from "std/zip";

function sample(): Vector<Entry> {
    let entries = Vector<Entry>.new();
    entries.push(Entry { name: String.from("folder"), kind: EntryKind.Directory, mode: 0o755, modified: 0, bytes: Vector.new() });
    let text = Entry.file("folder/ü.txt", "abc ".repeat(1000).bytes());
    text.modified = 1700000000;
    text.mode = 0o600;
    entries.push(text);
    entries.push(Entry.file("small", "x".bytes()));
    entries.push(Entry.file("empty", []));
    return entries;
}

test "archives" {
    const packed = packZip(&sample())!;
    assert(packed.length < 1000);
    const entries = unpackZip(&packed, 5000).expect("archive");
    assertEqual(entries.length, 4);
    assertText(&entries[0].name, "folder/");
    assert(entries[0].kind == EntryKind.Directory);
    assertText(&entries[1].name, "folder/ü.txt");
    assertEqual(entries[1].bytes.length, 4000);
    assertEqual(entries[1].modified, 1700000000);
    assertEqual(entries[1].mode, 0o600);
    assertText(&String.fromUtf8(&entries[2].bytes)!, "x");
    assert(unpackZip(&packed, 4000).err() == CompressError.TooLarge);
    assertEqual(unpackZip(&packZip([])!, 0).expect("empty").length, 0);
}

test "archives with a comment" {
    let packed = packZip(&sample())!;
    packed[packed.length - 2] = 5;
    packed.append("hello".bytes());
    assertEqual(unpackZip(&packed, 5000).expect("archive").length, 4);
}

test "damaged archives" {
    const packed = packZip(&sample())!;
    for (const length of 0..packed.length) { assert(unpackZip(&packed[..length], 5000).isErr()); }
    // Every changed byte gives an error or entries, and nothing else.
    let copy = packed.clone();
    for (const i of 0..packed.length) {
        for (const value of [0, 1, 127, 255] as [u8; 4]) {
            copy[i] = value;
            const _ = unpackZip(&copy, 100000);
        }
        copy[i] = packed[i];
    }
    // The contents are protected by a checksum.
    let changed = packZip([Entry.file("a", "xyz".bytes())])!;
    changed[31] = 'X';
    assert(unpackZip(&changed, 100).err() == CompressError.Corrupt);
}

test "extracting archives" {
    if (system() == System.Wasi) { return; }
    const root = createTemporaryDirectory("doom-zip-").expect("directory");
    const into = `${root}/into`;
    extractZip(&packZip(&sample())!, &into, 5000).expect("extract");
    assertText(&readText(`${into}/small`).expect("small"), "x");
    assertEqual(readText(`${into}/folder/ü.txt`).expect("text").length, 4000);
    for (const name of ["../out", "/out", "a/../../out", "C:/out", "a\\..\\out"]) {
        const bad = packZip([Entry.file(*name, "x".bytes())])!;
        assert(extractZip(&bad, &into, 100).err() == IoError.InvalidData);
    }
    removeTree(&root).expect("cleanup");
}
