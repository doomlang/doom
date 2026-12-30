// Packages as compressed archives, the form in which registries keep them.
import { checksumOf, packageFiles } from "./package.dm";
import { gunzip, gzip } from "std/compress";
import { createDirectories, readBytes, writeBytes } from "std/fs";
import { directory } from "std/path";
import { Entry, EntryKind, packTar, unpackTar } from "std/tar";

type Step<T> = Result<T, String>;

// Limits for the compressed and the restored size.
export const ARCHIVE_LIMIT: usize = 16777216;
const CONTENT_LIMIT: usize = 134217728;

// Pack the files of a package. The same files give the same bytes.
export function pack(root: str): Step<Vector<u8>> {
    let files = Vector<String>.new();
    packageFiles(root, "", &mut files)?;
    let entries = Vector<Entry>.new();
    for (const name of &files) {
        const bytes = readBytes(`${root}/${name}`).mapErr((error) => `cannot read '${root}/${name}': ${error}`)?;
        entries.push(Entry.file(name, &bytes));
    }
    const packed = packTar(&entries).map((archive) => gzip(&archive)).okOr(String.from("a file is too large for an archive"))?;
    if (packed.length > ARCHIVE_LIMIT) { return Err(`the package has ${packed.length} bytes, at most ${ARCHIVE_LIMIT} are possible`); }
    return Ok(packed);
}

// Check an archive from somebody else and return its files.
function contents(bytes: []u8): Step<Vector<Entry>> {
    const plain = gunzip(bytes, CONTENT_LIMIT).mapErr((error) => `the archive is damaged: ${error}`)?;
    let out = Vector<Entry>.new();
    let seen = Map<String, bool>.new();
    for (const entry of unpackTar(&plain).okOr(String.from("the archive is damaged"))?.intoIterator()) {
        if (entry.kind == EntryKind.Directory) { continue; }
        if (entry.kind != EntryKind.File) { return Err(`'${entry.name}' in the archive is not a file`); }
        if (!entry.isInside()) { return Err(`'${entry.name}' in the archive leaves the package`); }
        // Systems that ignore case would join these files.
        if (seen.set(entry.name.toLowerAscii(), true) != null) { return Err(`'${entry.name}' is in the archive twice`); }
        out.push(entry);
    }
    return Ok(out);
}

// Write the files of an archive below a directory and return their checksum.
export function unpack(bytes: []u8, target: str): Step<String> {
    const files = contents(bytes)?;
    for (const file of &files) {
        const to = `${target}/${file.name}`;
        createDirectories(directory(&to)).mapErr((error) => `cannot create '${to}': ${error}`)?;
        writeBytes(&to, &file.bytes).mapErr((error) => `cannot write '${to}': ${error}`)?;
    }
    return checksumOf(target);
}
