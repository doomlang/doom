// Builds libraries for C programs and calls them from C.
import { readText } from "std/fs";
import { environment } from "std/process";
import { System, system } from "std/os";
import { supported, Workspace } from "./workspace.dm";

const EXPECTED: str = "4 3 4 42 1065353216\n";

test "C programs use static and shared libraries" {
    if (!supported()) { return; }
    const space = Workspace.new("interop");
    for (const name of ["shapes.dm", "use.c"]) {
        space.write(*name, &readText(`tests/tools/interop/${name}`).expect("run the tests from the repository root"));
    }
    assert(space.doom(".", ["build", "shapes.dm", "--emit", "header"]) != null);
    assert(space.read("shapes.h").contains("Point point_add(Point left, const Point *right);"));
    const compiler = environment("DOOM_CC") ?? String.from("cc");

    assert(space.doom(".", ["build", "shapes.dm", "--emit", "lib", "-o", "libshapes.a"]) != null);
    assert(space.run(".", &compiler, ["use.c", "libshapes.a", "-lm", "-lpthread", "-o", "static"]) != null);
    assert(space.run(".", "./static", []) == EXPECTED);

    const shared = system() == System.MacOs ? "libother.dylib" : "libother.so";
    assert(space.doom(".", ["build", "shapes.dm", "--emit", "shared", "--release", "-o", shared]) != null);
    assert(space.run(".", &compiler, ["use.c", shared, "-Wl,-rpath,.", "-o", "dynamic"]) != null);
    assert(space.run(".", "./dynamic", []) == EXPECTED);
}
