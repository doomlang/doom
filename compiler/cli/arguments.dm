import { argBytes, byteAt, byteLength } from "std/bytes";
import { StdLocation } from "../frontend/modules.dm";

function packed(arg: &ByteBuffer, start: i32, end: i32): i64 {
    let value: i64 = 0;
    let offset = start;
    while (offset < end) {
        const byte = byteAt(arg, offset);
        if (byte > 127) { return -1; }
        value = value * 128 + (byte as i64);
        offset = offset + 1;
    }
    return value;
}

function matches(arg: &ByteBuffer, length: i32, prefix: i64, suffix: i64): bool {
    if (byteLength(arg) != length) { return false; }
    let split = length;
    if (split > 8) { split = 8; }
    return packed(&arg, 0, split) == prefix && packed(&arg, split, length) == suffix;
}

export function named(index: i32, length: i32, prefix: i64, suffix: i64): bool {
    const arg = argBytes(index);
    return matches(&arg, length, prefix, suffix);
}

export struct CompileOptions {
    input: i32;
    output: i32;
    mode: i32;
    stdArgument: i32;
    stdDirectory: bool;
    packagePlan: bool;
}

function invalidCompileOptions(): CompileOptions {
    return CompileOptions { input: -1, output: -1, mode: -1, stdArgument: -1, stdDirectory: false, packagePlan: false };
}

export function compileOptions(count: i32, emitting: bool): CompileOptions {
    let input = -1;
    let output = -1;
    let mode = -1;
    let stdArgument = -1;
    let stdDirectory = false;
    let packagePlan = false;
    let options = true;
    let i = 1;
    while (i < count) {
        const arg = argBytes(i);
        const length = byteLength(arg);
        if (length == 0) { return invalidCompileOptions(); }
        if (options && byteAt(arg, 0) == 45) {
            if (matches(&arg, 2, 5805, 0)) { // --
                options = false;
                i = i + 1;
                continue;
            }
            if (i + 1 == count) { return invalidCompileOptions(); }
            const value = i + 1;
            if (matches(&arg, 14, 25534534535278823, 3482649833710)) { // --package-plan
                if (input >= 0) { return invalidCompileOptions(); }
                input = value;
                packagePlan = true;
            } else if (matches(&arg, 9, 25534642715849321, 114) || matches(&arg, 11, 25534642715848947, 1635561)) {
                if (stdArgument >= 0) { return invalidCompileOptions(); }
                stdArgument = value;
                stdDirectory = length == 9;
            } else if (emitting && (matches(&arg, 2, 5871, 0) || matches(&arg, 8, 25534505579985652, 0))) {
                if (output >= 0) { return invalidCompileOptions(); }
                output = value;
            } else if (emitting && matches(&arg, 6, 1558493951844, 0)) { // --kind
                if (mode >= 0) { return invalidCompileOptions(); }
                const kind = argBytes(value);
                if (matches(&kind, 8, 55705272114213477, 0)) { mode = 0; } // bytecode
                else if (matches(&kind, 7, 478626548774130, 0)) { mode = 1; } // link-ir
                else if (matches(&kind, 8, 55933938895204837, 0)) { mode = 2; } // c-source
                else { return invalidCompileOptions(); }
            } else { return invalidCompileOptions(); }
            i = value + 1;
        } else {
            if (input >= 0) { return invalidCompileOptions(); }
            input = i;
            i = i + 1;
        }
    }
    if (input < 0 || (emitting && output < 0)) { return invalidCompileOptions(); }
    if (!emitting) { mode = 1; }
    else if (mode < 0) { mode = 0; }
    return CompileOptions {
        input: input, output: output, mode: mode,
        stdArgument: stdArgument, stdDirectory: stdDirectory, packagePlan: packagePlan,
    };
}

export function stdOption(next: i32, count: i32): StdLocation {
    if (count == next) { return StdLocation { argument: -1, directory: false }; }
    if (count == next + 2) {
        if (named(next, 9, 25534642715849321, 114)) { // --std-dir
            return StdLocation { argument: next + 1, directory: true };
        }
        if (named(next, 11, 25534642715848947, 1635561)) { // --std-ascii
            return StdLocation { argument: next + 1, directory: false };
        }
    }
    return StdLocation { argument: -2, directory: false };
}

export function helpFlag(index: i32): bool {
    return named(index, 6, 1558487594608, 0) || named(index, 2, 5864, 0); // --help or -h
}
