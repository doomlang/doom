// Programs that run inside the compiler behave like compiled ones.
import * as interpreter from "../../compiler/comptime.dm";
import { Compiler } from "../../compiler/compiler.dm";
import * as driver from "../../compiler/driver.dm";
import { Entry } from "../../compiler/driver.dm";
import { readDirectory } from "std/fs";
import { environment } from "std/process";
import { parallelMap } from "std/thread";

// Run every test of a file that needs nothing outside, and return their
// number. All of them pass when they are compiled.
function agree(path: str): (usize, usize) {
    let compiler = Compiler.new(`${environment("DOOM_HOME") ?? String.from(".")}/std`);
    assert(compiler.load(path), path);
    const _ = compiler.analyze(Entry.Tests);
    assert(compiler.sources.errors == 0, path);
    let (done, all) = (0 as usize, 0 as usize);
    for (const id of compiler.tests().intoIterator()) {
        const name = compiler.text(compiler.ast.get(compiler.instances[id].node).a).toString();
        const finished = compiler.simulateTest(id);
        all += 1;
        if (finished == null) {
            if (environment("DOOM_VERBOSE") != null) { println(`\n${path}: ${name}: ${compiler.problem()}`); }
            continue;
        }
        assert(finished!.status == 0, `${path}: ${name}: ${String.fromUtf8Lossy(&finished!.errors)}`);
        done += 1;
    }
    return (done, all);
}

function agreeAll(directory: str, least: usize): void {
    let (done, all) = (0 as usize, 0 as usize);
    const names = readDirectory(directory).expect("tests");
    for (const (some, whole) of parallelMap(&names, (name) => agree(`${directory}/${name}`)).intoIterator()) {
        done += some;
        all += whole;
    }
    if (environment("DOOM_VERBOSE") != null) { println(`${done} of ${all}`); }
    assert(done >= least, `only ${done} of ${all} tests ran`);
}

test "language" { agreeAll("tests/language", 50); }

test "standard library" { agreeAll("tests/std", 40); }
