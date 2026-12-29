import { argCount } from "std/bytes";
import { println } from "std/io";
import { StdLocation } from "./frontend/modules.dm";
import { compile } from "./cli/compile.dm";
import { named, compileOptions, helpFlag } from "./cli/arguments.dm";
import { validatePackage, selectVersion, discover, verifyRelease, writePackageMetadata, packageCommand } from "./cli/packages.dm";

function usage(): void {
    println("DOOM self-hosted compiler");
    println("  doomc check (INPUT | --package-plan FILE.dpm) [--std-dir DIR]");
    println("  doomc emit [--kind bytecode|link-ir|c-source] (INPUT | --package-plan FILE.dpm) -o OUTPUT [--std-dir DIR]");
    println("  doomc validate-package MANIFEST LOCKFILE [DEPENDENCY_MANIFEST...]");
    println("  doomc select-version REQUIREMENT CANDIDATE...");
    println("  doomc discover-version REQUIREMENT DIRECTORY");
    println("  doomc verify-registry DIRECTORY SHA256");
    println("  doomc pkg [lock|plan|verify|graph|check|emit]");
    println("  doomc lock-package DIRECTORY OUTPUT [REGISTRY]");
    println("  doomc plan-package DIRECTORY OUTPUT [REGISTRY]");
    println("  doomc --help");
    println("  doomc --version");
}

function badArguments(): i32 {
    println("doomc: invalid arguments");
    usage();
    return 1;
}

function main(): i32 {
    const count = argCount();
    if (count == 0 || (count == 1 && (helpFlag(0) || named(0, 4, 219772528, 0)))) {
        usage();
        return 0;
    }
    const checking = named(0, 5, 26794881515, 0); // check
    const emitting = named(0, 4, 213611764, 0); // emit
    if (count == 2 && (checking || emitting) && helpFlag(1)) {
        usage();
        return 0;
    }
    if (count == 1 && (named(0, 9, 25534741799040239, 110) || named(0, 2, 5846, 0))) {
        println("doomc 0.1.0 (DOOM compiler)");
        return 0;
    }
    if (named(0, 16, 66858444264077925, 25828688808932325)) {
        if (count < 3 || count > 130) { return badArguments(); }
        return validatePackage(count);
    }
    if (named(0, 14, 65187185514321654, 3501178124270)) {
        if (count < 3) { return badArguments(); }
        return selectVersion(count);
    }
    if (named(0, 16, 56760768405549810, 25855218570393582)) {
        if (count != 3) { return badArguments(); }
        return discover();
    }
    if (named(0, 15, 66876242613130994, 447770179484025)) {
        if (count != 3) { return badArguments(); }
        return verifyRelease();
    }
    if (named(0, 12, 61290208565145827, 225997797)) {
        if (count < 3 || count > 4) { return badArguments(); }
        return writePackageMetadata(count, false);
    }
    if (named(0, 12, 63528746325127395, 225997797)) {
        if (count < 3 || count > 4) { return badArguments(); }
        return writePackageMetadata(count, true);
    }
    if (named(0, 3, 1848807, 0)) { return packageCommand(count); }
    if (checking || emitting) {
        const options = compileOptions(count, emitting);
        if (options.input < 0) { return badArguments(); }
        const standard = StdLocation { argument: options.stdArgument, directory: options.stdDirectory };
        return compile(options.input, options.output, standard, options.mode, options.packagePlan);
    }

    // Keep the positional invocation used by earlier bootstrap generations.
    if (count == 2) { return compile(0, 1, StdLocation { argument: -1, directory: false }, 0, false); }
    if (count == 3) { return compile(0, 1, StdLocation { argument: 2, directory: false }, 0, false); }
    return badArguments();
}
