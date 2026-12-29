import { writeC11 } from "../backend/c11/emit.dm";
import { argBytes, newBuffer } from "std/bytes";
import { printBytes, println } from "std/io";
import { tryReadFile, tryWriteFile } from "std/fs";
import { StdLocation, loadProject, moduleCount, printModuleLocation } from "../frontend/modules.dm";
import { validPackagePlan, appendPackageEntry } from "../frontend/package_plan.dm";
import { analyzeConstant } from "../semantic/constant.dm";
import { encodeLocals } from "../backend/locals.dm";
import { encodeConstant } from "../backend/constant_bytecode.dm";

export function compileSource(input: &ByteBuffer, plan: &ByteBuffer, outputIndex: i32,
                       standardLibrary: StdLocation, mode: i32): i32 {
    const source = newBuffer();
    const arena = newBuffer();
    const modules = newBuffer();
    const edges = newBuffer();
    const paths = newBuffer();
    const loaded = loadProject(&input, &mut source, &mut arena, &mut modules, &mut edges, &mut paths, standardLibrary, &plan);
    if (loaded == -4) {
        println("doomc: project source exceeds the 1 MiB bootstrap buffer");
        return 3;
    }
    if (loaded == -2) { return 2; }
    if (loaded < 0) { return 3; }
    const artifact = newBuffer();
    let constant = false;
    if (mode == 0 && moduleCount(&modules) == 1) {
        const program = analyzeConstant(&source, &arena);
        if (program.valid) {
            encodeConstant(program, &mut artifact);
            constant = true;
        }
    }
    if (!constant) {
        const encoding = encodeLocals(&source, &arena, &modules, &edges, &mut artifact, mode != 0);
        if (!encoding.valid) {
            if (encoding.module >= 0) {
                printModuleLocation(&paths, &modules, &source, encoding.module, encoding.offset);
                if (encoding.exceedsArtifact) { println(": error: program artifact exceeds the 1 MiB bootstrap buffer"); }
                else if (encoding.requiresNative) { println(": error: C import requires emit --kind link-ir"); }
                else { println(": error: type checking or bytecode lowering failed in this function"); }
            } else {
                println("doomc: type checking or bytecode lowering failed during declaration or import resolution");
            }
            return 3;
        }
    }
    if (outputIndex < 0) { return 0; }
    const output = argBytes(outputIndex);
    let written = 0;
    if (mode == 2) {
        written = writeC11(&artifact, &output);
        if (written == -2) { return 3; }
        if (written == -1) {
            println("doomc: C11 emitter requires supported signatures, symbols, and operations within its section limit");
            return 3;
        }
    } else {
        written = tryWriteFile(output, artifact);
    }
    if (written != 0) {
        printBytes(output);
        if (written == 2) { println(": error: output file already exists"); }
        else { println(": error: could not write compiler output"); }
        return 3;
    }
    return 0;
}

export function compile(inputIndex: i32, outputIndex: i32, standardLibrary: StdLocation, mode: i32, packagePlan: bool): i32 {
    const path = argBytes(inputIndex);
    const plan = newBuffer();
    if (!packagePlan) { return compileSource(&path, &plan, outputIndex, standardLibrary, mode); }
    if (tryReadFile(path, 1048576, plan) != 0 || !validPackagePlan(&plan)) {
        printBytes(path);
        println(": error: invalid or unreadable package plan");
        return 3;
    }
    const entry = newBuffer();
    if (!appendPackageEntry(&plan, 0, &mut entry)) { return 3; }
    return compileSource(&entry, &plan, outputIndex, standardLibrary, mode);
}
