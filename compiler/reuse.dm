// Finds out whether a program is up to date, so that building it again takes
// no work.
//
// The cache has a list of files for every program and set of options, with a
// hash of each file. The program is up to date while they all match. Times are
// not enough, because copies and backups can bring an old one back.
import { Entry } from "./driver.dm";
import { Options } from "./options.dm";
import { cacheDirectory } from "./package.dm";
import { commandWords } from "./paths.dm";
import { describeFile, prune } from "./toolchain.dm";
import { createDirectories, currentDirectory, exists, metadata, readBytes, readText, writeAtomic } from "std/fs";
import { Fingerprint } from "std/hash";
import { environment, executablePath } from "std/process";
import { unixNanoseconds } from "std/time";

export struct Reuse {
    // Path in the cache without an extension, or empty when nothing can be
    // reused.
    base: String;
    private started: i64;
    // Files that the program depends on.
    private files: Vector<String>;

    function new(options: &Options, home: str, entry: Entry, output: str, text: str): Reuse {
        let reuse = Reuse { base: String.new(), started: unixNanoseconds(), files: Vector.new() };
        // C files can include others that nobody tells about.
        if (!options.native.isEmpty() || options.emit == "c") { return reuse; }
        const cache = cacheDirectory().ok();
        const directory = currentDirectory().ok();
        const program = executablePath().ok();
        if (cache == null || directory == null || program == null) { return reuse; }
        const programs = `${cache!}/programs`;
        if (createDirectories(&programs).isErr()) { return reuse; }
        let key = Fingerprint.new();
        for (const text of [
            directory!.asStr(), home, output, text, options.input.asStr(), options.emit.asStr(), options.target.asStr(), options.cc.asStr(), options.backend.asStr(),
        ]) { key.update(text.bytes()); }
        key.update(&[entry as u8, options.release as u8, options.freestanding as u8, options.console as u8]);
        for (const list of [&options.flags, &options.links]) {
            for (const text of *list) { key.update(text.bytes()); }
            key.update(&[]);
        }
        for (const package of &options.graph.packages) { key.update(package.root.bytes()); }
        for (const name of ["SDKROOT", "MACOSX_DEPLOYMENT_TARGET", "CPATH", "C_INCLUDE_PATH", "LIBRARY_PATH", "DOOM_AR"]) {
            key.update((environment(*name) ?? String.new()).bytes());
        }
        key.update(describeFile(&program!).bytes());
        key.update(describeFile(&commandWords(&options.cc)[0]).bytes());
        const digest = key.finish();
        reuse.base = `${programs}/${digest[0].toBase(16)}-${digest[1].toBase(16)}`;
        for (const name of ["doom_rt.c", "doom_rt_bare.c", "doom_rt_native.c", "doom_rt.h"]) { reuse.files.push(`${home}/runtime/${*name}`); }
        for (const item of &options.links) { if (exists(item)) { reuse.files.push(item.clone()); } }
        return reuse;
    }

    // Whether the finished program at `output` can be used as it is.
    function isCurrent(self: &Reuse, output: str): bool {
        if (self.base.isEmpty()) { return false; }
        const list = readText(`${self.base}.txt`).ok();
        if (list == null) { return false; }
        for (const line of list!.lines()) {
            const separator = line.indexOf("\t");
            if (separator == null || line[..separator!] != stamp(line[separator! + 1..], output)) { return false; }
        }
        return exists(output);
    }

    function add(self: &mut Reuse, path: str): void {
        self.files.push(String.from(path));
    }

    // Remember a finished program.
    function store(self: &Reuse, output: str): void {
        if (self.base.isEmpty()) { return; }
        let text = String.new();
        for (const path of &self.files) {
            const info = metadata(path);
            // A file that changed during the build may have been read before.
            if (info.isErr() || info!.modified >= self.started || path.contains("\n")) { return; }
            text.push(`${stamp(path, output)}\t${path}\n`);
        }
        text.push(`${stamp(output, output)}\t${output}\n`);
        const _ = writeAtomic(`${self.base}.txt`, text.bytes());
        prune(self.base[..self.base.lastIndexOf("/") ?? 0]);
    }
}

// What changes when a file does. Programs are large and come from here, so
// their size and time have to do.
function stamp(path: str, output: str): String {
    if (path == output) {
        return match (metadata(path)) {
            Ok(info) => `${info.size} ${info.modified}`,
            Err(_) => String.new(),
        };
    }
    const contents = readBytes(path).ok();
    if (contents == null) { return String.new(); }
    let state = Fingerprint.new();
    state.update(&contents!);
    const digest = state.finish();
    return `${digest[0].toBase(16)}-${digest[1].toBase(16)}`;
}
