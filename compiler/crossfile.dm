// Finds out how the C compiler can optimize a program across its files.
//
// Release builds are split like debug builds, so that C compilers run at the
// same time. Clang's ThinLTO then optimizes calls between the files. When the
// compiler or its linker cannot do that, a release build is one large file.
import { Options } from "./options.dm";
import { cacheDirectory } from "./package.dm";
import { commandWords } from "./paths.dm";
import { compilerCommand, describeFile, isMicrosoft, safeFlags, safeLinkFlag, targetSystem, temporaryDirectory } from "./toolchain.dm";
import { createDirectories, readText, removeTree, writeText } from "std/fs";
import { Fingerprint } from "std/hash";
import { System } from "std/os";
import { Command, Stream } from "std/process";

// Flags for compiling and linking, or nothing.
export function crossFileFlags(options: &Options): Vector<String> {
    const isProgram = options.emit == "exe" || options.emit == "shared";
    // Emulators and other systems have their own linkers.
    if (!options.release || !isProgram || options.freestanding || !options.target.isEmpty()) { return Vector.new(); }
    // Flags that ask for it themselves, or that need the plain objects.
    if (options.flags.iterate().some((flag) => flag.startsWith("-flto") || flag.startsWith("-fsanitize"))) { return Vector.new(); }
    const cache = cacheDirectory().ok();
    if (cache == null || createDirectories(&cache!).isErr()) { return Vector.new(); }
    let key = Fingerprint.new();
    key.update(`${options.cc}\0${describeFile(&commandWords(&options.cc)[0])}`.bytes());
    const digest = key.finish();
    const marker = `${cache!}/thin-${digest[0].toBase(16)}`;
    let known = readText(&marker).ok();
    if (known == null) {
        known = probe(options);
        const _ = writeText(&marker, &known!);
    }
    return known!.split(" ").filter((flag) => !flag.isEmpty()).map((flag) => flag.toString()).collect();
}

// Where the linker keeps files that it optimized.
export function linkCacheFlag(options: &Options): String | null {
    const cache = cacheDirectory().ok();
    if (cache == null) { return null; }
    // Linkers do not notice flags like those of `safeLinkFlag`, so they need
    // another directory when one changes.
    const directory = `${cache!}/linked`;
    if (targetSystem(options) == System.MacOs) { return `-Wl,-cache_path_lto,${directory}`; }
    return isMicrosoft(options) ? `-Wl,/lldltocache:${directory}` : `-Wl,--thinlto-cache-dir=${directory}`;
}

// The first flags with which a program of two files can be built and run.
function probe(options: &Options): String {
    const directory = `${temporaryDirectory()}-lto`;
    if (createDirectories(&directory).isErr()) { return String.new(); }
    const (first, second, program) = (`${directory}/a.c`, `${directory}/b.c`, `${directory}/a.out`);
    let found = String.new();
    if (writeText(&first, "int other(int);\nint main(void) { return other(41) - 42; }\n").isOk()
        && writeText(&second, "int other(int x) { return x + 1; }\n").isOk()) {
        for (const flags of ["-flto=thin", "-flto=thin -fuse-ld=lld"]) {
            let command = compilerCommand(options);
            for (const word of flags.split(" ")) { command.arg(word); }
            for (const flag of &safeFlags(options)) { command.arg(flag); }
            command.arg(safeLinkFlag(options));
            for (const word of ["-O2", "-o", &program, &first, &second]) { command.arg(*word); }
            const cache = linkCacheFlag(options);
            if (cache != null) { command.arg(&cache!); }
            command.stderr(Stream.Discard);
            const built = command.output();
            if (built.isOk() && built!.status == 0 && (Command.new(&program).run().ok() ?? 1) == 0) {
                found = flags.toString();
                break;
            }
        }
    }
    const _ = removeTree(&directory);
    return found;
}
