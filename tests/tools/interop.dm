// Builds libraries for C programs and calls them from C.
import { exists, readText } from "std/fs";
import { environment } from "std/process";
import { System, system } from "std/os";
import { supported, Workspace } from "./workspace.dm";

const EXPECTED: str = "4 3 4 42 1065353216\n";

function staticFlags(): []str {
    if (system() == System.Windows) {
        return ["use.c", "libshapes.a", "-lws2_32", "-lbcrypt", "-ladvapi32", "-o", "static.exe"];
    }
    return ["use.c", "libshapes.a", "-lm", "-lpthread", "-o", "static.exe"];
}

// C writes the line endings of the system.
function printed(space: &Workspace, program: str): String {
    return space.run(".", `${space.root}/${program}`, []).expect(program).replace("\r\n", "\n");
}

test "C programs use static and shared libraries" {
    if (!supported()) { return; }
    const space = Workspace.new("interop");
    for (const name of ["shapes.dm", "use.c"]) {
        space.write(*name, &readText(`tests/tools/interop/${name}`).expect("run the tests from the repository root"));
    }
    assert(space.doom(".", ["build", "shapes.dm", "--emit", "header"]) != null);
    assert(space.read("shapes.h").contains("Point point_add(Point left, const Point *right);"));
    const compiler = environment("DOOM_CC") ?? String.from(system() == System.Windows ? "clang" : "cc");

    space.build(["build", "shapes.dm", "--emit", "lib", "-o", "libshapes.a"]);
    assert(space.run(".", &compiler, staticFlags()) != null);
    assert(printed(&space, "static.exe") == EXPECTED);

    const shared = match (system()) { Windows => "other.dll", MacOs => "libother.dylib", _ => "libother.so" };
    space.build(["build", "shapes.dm", "--emit", "shared", "--release", "-o", shared]);
    if (system() == System.Windows) {
        // The linker of Visual Studio wants the library that describes the other one.
        const library = exists(`${space.root}/other.lib`) ? "other.lib" : shared;
        assert(space.run(".", &compiler, ["use.c", library, "-o", "dynamic.exe"]) != null);
    } else {
        assert(space.run(".", &compiler, ["use.c", shared, "-Wl,-rpath,.", "-o", "dynamic.exe"]) != null);
    }
    assert(printed(&space, "dynamic.exe") == EXPECTED);
}
