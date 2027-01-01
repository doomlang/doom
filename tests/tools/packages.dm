// Creates, builds, and publishes packages with the command line tool.
import { programName, supported, Workspace } from "./workspace.dm";
import { canonicalPath, exists } from "std/fs";
import { System, system } from "std/os";
import { Command } from "std/process";

test "a new package builds and runs" {
    if (!supported()) { return; }
    const space = Workspace.new("new");
    assert(space.doom(".", ["init", "app"]) == Some(String.from("created package 'app'\n")), "init");
    assert(space.doom("app", ["run"]) == Some(String.from("Hello from DOOM!\n")), "run");
    assert(space.doom("app/src", ["build"]) != null, "build");
    assert(exists(`${space.root}/app/target/debug/${programName("app")}`), "output");
    assert(space.doom(".", ["init", "app"]) == null, "existing packages are kept");
    assert(space.doom(".", ["init", "tool", "--lib"]) != null, "library");
    assert(space.doom("tool", ["test"]) != null, "library tests");
}

test "one file of a package sees the extensions of its program" {
    if (!supported()) { return; }
    const space = Workspace.new("part");
    space.write("doom.toml", "[package]\nname = \"sample\"\n");
    space.write("src/point.dm", "export struct Point { x: i32; }\n");
    space.write("src/half.dm", "import { Point } from \"./point.dm\";\nextend Point { function half(self: &Point): i32 { return self.x / 2; } }\n");
    space.write("src/part.dm", "import { Point } from \"./point.dm\";\nexport function part(): i32 { return Point { x: 4 }.half(); }\n");
    space.write("src/main.dm", "import * as half from \"./half.dm\";\nimport { part } from \"./part.dm\";\nfunction main(): void { println(part()); }\n");
    assert(space.doom(".", ["check", "src/part.dm"]) != null, "from the package");
    assert(space.doom("src", ["check", "part.dm"]) != null, "from inside of it");
    // A test that leaves out a part of the program does not speak for it.
    space.write("src/atest.dm", "import { part } from \"./part.dm\";\nfunction main(): void { const _ = part(); }\n");
    assert(space.doom(".", ["check", "src/part.dm"]) != null, "with a smaller program");
    assert(space.doom(".", ["fix", "src/part.dm"]) == "applied 0 fixes\n", "nothing to fix");
    assert(space.doom(".", ["run"]) == "2\n", "run");
}

test "fixes of a lone file leave others alone" {
    if (!supported()) { return; }
    const space = Workspace.new("lone");
    const wrong = "export function size(): usize { return \"a\".bytes().size(); }\n";
    space.write("one.dm", wrong);
    space.write("two.dm", "import { size } from \"./one.dm\";\nexport function twice(): usize { return size() + \"b\".bytes().size(); }\n");
    assert(space.doom(".", ["fix", "two.dm"]) != null);
    assert(space.read("one.dm") == wrong && space.read("two.dm").contains(".length"));
}

test "path dependencies" {
    if (!supported()) { return; }
    const space = Workspace.new("path");
    assert(space.doom(".", ["init", "app"]) != null && space.doom(".", ["init", "shapes", "--lib"]) != null, "init");
    space.write("shapes/src/circle.dm", "import { scale } from \"pkg/units\";\nexport function circle(): i32 { return scale(2); }\n");
    space.write("units/doom.toml", "[package]\nname = \"units\"\n[build]\nnative = [\"c/half.c\"]\n");
    space.write("units/c/half.c", "int half(int x) { return x / 2; }\n");
    space.write(
        "units/src/lib.dm",
        "extern \"C\" { function half(x: i32): i32; }\nexport function scale(x: i32): i32 { return unsafe { half(x * 20) }; }\n",
    );
    assert(space.doom("shapes", ["add", "units", "--path", "../units"]) != null, "add units");
    assert(space.doom("app", ["add", "shapes", "--path", "../shapes", "--version", "^0.1"]) != null, "add shapes");
    space.write("app/src/main.dm", `import { add } from "pkg/shapes";
import { circle } from "pkg/shapes/circle";
import { args } from "std/process";
function main(): void { println(add(circle(), args().length as i32)); }
`);
    assert(space.doom("app", ["run", "a", "b"]) == Some(String.from("22\n")), "run");
    assert(space.doom("app", ["tree"]) == Some(String.from("app 0.1.0\n  shapes 0.1.0\n    units\n")), "tree");
    assert((space.doom("app", ["docs", "pkg/shapes"]) ?? String.new()).contains("- pkg/shapes/circle\n"), "docs of a package");
    assert((space.doom("app", ["docs", "circle"]) ?? String.new()).contains("From pkg/shapes/circle"), "docs of a function");
    assert(space.doom("app", ["add", "other", "--path", "../units"]) == null, "wrong name");
    assert(space.doom("app", ["add", "shapes", "--path", "../shapes", "--version", "^2"]) == null, "wrong version");
    assert(space.doom("app", ["run"]) == Some(String.from("20\n")), "failed changes are undone");
    // Programs do not reveal where they were built.
    space.write("app/src/main.dm", "import { add } from \"pkg/shapes\";\nfunction main(): void { assert(add(1, 2) == 3); }\n");
    assert(space.doom("app", ["build", "--emit", "c", "-o", "app.c"]) != null, "emit");
    const code = space.read("app/app.c");
    assert(code.contains("\"src/main.dm:") && code.contains("\"../shapes/src/lib.dm:") && !code.contains(&`${space.root}/`), "paths");
    // Packages only see their own dependencies.
    space.write("app/src/main.dm", "import { scale } from \"pkg/units\";\nfunction main(): void { println(scale(1)); }\n");
    assert(space.doom("app", ["check"]) == null, "hidden dependency");
    // Dependencies in a circle are rejected.
    assert(space.doom("units", ["add", "shapes", "--path", "../shapes"]) == null, "circle");
}

test "settings for one system" {
    if (!supported()) { return; }
    const space = Workspace.new("systems");
    const manifest = (extra: str): void => space.write("app/doom.toml", `[package]
name = "app"
[build]
console = false
cflags = ["-DALL=1"]
[build.windows]
cflags = ["-DSYSTEM=3"]
[build.macos]
cflags = ["-DSYSTEM=2"]
[build.linux]
cflags = ["-DSYSTEM=1"]
native = ["c/only.c"]
${extra}`);
    manifest("");
    // Only builds for Linux need this file.
    space.write("app/c/only.c", "int only_linux(void) { return 1; }\n");
    space.write("app/c/values.h", "enum { NUMBER = ALL * 10 + SYSTEM };\n");
    space.write("app/src/main.dm", `import c "../c/values.h";
function main(): void { println(c.NUMBER); }
`);
    const expected = match (system()) { Linux => "11\n", MacOs => "12\n", _ => "13\n" };
    assert(space.doom("app", ["run"]) == Some(expected.toString()), "run");
    assert(space.doom("app", ["build"]) != null, "build");
    manifest("[build.win]\nlink = []\n");
    assert(space.doom("app", ["check"]) == null, "unknown system");
}

test "registry dependencies" {
    if (!supported()) { return; }
    const space = Workspace.new("registry");
    space.write("registry/readme", "");
    for (const version of ["1.0.0", "1.2.0", "2.0.0"]) {
        space.write("tool/doom.toml", `[package]\nname = "tool"\nversion = "${version}"\n`);
        space.write("tool/src/lib.dm", `export const NAME = "${version}";\n`);
        assert(space.doom("tool", ["publish"]) != null, "publish");
    }
    assert(space.doom("tool", ["publish"]) == null, "published versions are final");
    assert(space.doom(".", ["init", "app"]) != null, "init");
    assert(space.doom("app", ["add", "tool", "--version", "~1.0"]) != null, "add");
    space.write("app/src/main.dm", "import { NAME } from \"pkg/tool\";\nfunction main(): void { println(NAME); }\n");
    assert(space.doom("app", ["run"]) == Some(String.from("1.0.0\n")), "first");
    const manifest = space.read("app/doom.toml").replace("~1.0", "^1.0");
    space.write("app/doom.toml", &manifest);
    assert(space.doom("app", ["run", "--locked"]) == Some(String.from("1.0.0\n")), "the lock file decides");
    assert(space.doom("app", ["update"]) != null, "update");
    assert(space.doom("app", ["run"]) == Some(String.from("1.2.0\n")), "newest compatible version");
    space.write("registry/tool/1.2.0/src/lib.dm", "export const NAME = \"changed\";\n");
    assert(space.doom("app", ["run"]) == null, "changed files are detected");
}

test "git dependencies" {
    if (!supported()) { return; }
    const space = Workspace.new("git");
    assert(space.doom(".", ["init", "tool", "--lib"]) != null && space.doom(".", ["init", "app"]) != null, "init");
    const identity = ["-c", "user.name=test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false"];
    let save = Vector<str>.new();
    for (const item of identity) { save.push(*item); }
    for (const item of ["commit", "--quiet", "--message", "save"]) { save.push(*item); }
    if (space.run("tool", "git", ["init", "--quiet"]) == null) { return; }
    assert(space.run("tool", "git", ["add", "."]) != null && space.run("tool", "git", &save) != null, "commit");
    assert(space.run("tool", "git", ["tag", "v1"]) != null, "tag");
    const url = `file://${space.root.startsWith("/") ? "" : "/"}${space.root}/tool`;
    assert(space.doom("app", ["add", "tool", "--git", &url, "--tag", "v1"]) != null, "add");
    space.write("app/src/main.dm", "import { add } from \"pkg/tool\";\nfunction main(): void { println(add(1, 2)); }\n");
    assert(space.doom("app", ["run", "--locked"]) == Some(String.from("3\n")), "run");
    assert(space.read("app/doom.lock").contains("?v1#"), "lock file");
    assert(space.doom("app", ["add", "tool", "--git", &url, "--tag", "v2"]) == null, "missing tag");
}

// Put a copy of the standard library with one more function into the registry.
function publishLibrary(space: &Workspace, version: str, needs: str): void {
    const _ = space.run(".", "rm", ["-rf", "std"]);
    space.write("std/doom.toml", `[package]\nname = "std"\nversion = "${version}"\nlibrary = "std/prelude.dm"\ndoom = "${needs}"\n`);
    for (const name of ["std", "runtime"]) {
        const from = canonicalPath(*name).expect(*name);
        assert(space.run(".", "cp", ["-R", &from, "std/"]) != null, "copy");
    }
    space.write("std/std/edition.dm", `export const EDITION = "${version}";\n`);
    assert(space.doom("std", ["publish"]) != null, "publish");
}

test "the standard library as a package" {
    if (!supported()) { return; }
    const space = Workspace.new("library");
    space.write("registry/readme", "");
    publishLibrary(&space, "0.3.1", "*");
    assert(space.doom(".", ["init", "app"]) != null, "init");
    const main = "import { EDITION } from \"std/edition\";\nfunction main(): void { println(EDITION); }\n";
    space.write("app/src/main.dm", main);
    assert(space.doom("app", ["check"]) == null, "the library of the compiler has no such module");
    assert(space.doom("app", ["add", "std", "--version", "^0.3"]) != null, "add");
    assert(space.doom("app", ["run"]) == Some(String.from("0.3.1\n")), "run");
    assert(space.doom("app", ["test"]) != null, "test");
    // The lock file decides until an update.
    publishLibrary(&space, "0.3.2", "*");
    assert(space.doom("app", ["run", "--locked"]) == Some(String.from("0.3.1\n")), "locked");
    assert(space.doom("app", ["update"]) != null && space.doom("app", ["run"]) == Some(String.from("0.3.2\n")), "update");
    // A dependency can ask for a newer one than the program.
    space.write("tool/doom.toml", "[package]\nname = \"tool\"\nversion = \"1.0.0\"\n[dependencies]\nstd = \"=0.3.2\"\n");
    space.write("tool/src/lib.dm", "export { EDITION } from \"std/edition\";\n");
    assert(space.doom("app", ["add", "std", "--version", "=0.3.1"]) != null, "older");
    assert(space.doom("app", ["run"]) == Some(String.from("0.3.1\n")), "older version");
    assert(space.doom("app", ["add", "tool", "--path", "../tool"]) != null, "add a package");
    assert(space.doom("app", ["run"]) == Some(String.from("0.3.2\n")), "the newest one is used");
    // Versions that do not fit together, or not to the compiler, are errors.
    publishLibrary(&space, "0.4.0", "*");
    space.write("tool/doom.toml", "[package]\nname = \"tool\"\nversion = \"1.0.0\"\n[dependencies]\nstd = \"=0.4.0\"\n");
    assert(space.doom("app", ["run"]) == null, "two libraries");
    assert(space.doom("app", ["remove", "tool"]) != null && space.doom("app", ["remove", "std"]) != null, "remove");
    assert(space.doom("app", ["check"]) == null, "back to the library of the compiler");
    space.write("new/doom.toml", "[package]\nname = \"new\"\ndoom = \">=99\"\n");
    space.write("new/src/main.dm", "function main(): void {}\n");
    assert(space.errors("new/src/main.dm").contains("needs doom >=99, but this is"), "newer compiler");
    // Packages for an older compiler work, unless they exclude newer ones.
    for (const (doom, works) of [("^0.1", true), ("~0.1.2", true), ("0.1", true), (">=0.1 <0.2", false), ("=0.1.0", false)]) {
        space.write("new/doom.toml", &`[package]\nname = "new"\ndoom = "${doom}"\n`);
        assert((space.doom("new", ["check"]) != null) == works, doom);
    }
    space.write("new/doom.toml", "[package]\nname = \"std\"\nversion = \"0.3.0\"\n");
    assert(space.errors("new/src/main.dm").contains("is not the standard library"), "another package");
}

test "installed programs" {
    if (!supported()) { return; }
    const space = Workspace.new("install");
    assert(space.doom(".", ["init", "greet"]) != null, "init");
    let command = Command.new(&space.tool);
    command.arg("install");
    command.workingDirectory(`${space.root}/greet`);
    command.variable("DOOM_BIN", `${space.root}/bin`);
    command.variable("DOOM_CACHE", `${space.root}/cache`);
    assert(command.output().expect("start").status == 0, "install");
    assert(space.run(".", `${space.root}/bin/${programName("greet")}`, []) == Some(String.from("Hello from DOOM!\n")), "run");
}

test "paths as people write them on Windows" {
    if (system() != System.Windows) { return; }
    const space = Workspace.new("backslashes");
    space.write("src/two.dm", "export const TWO: i32 = 2;\n");
    space.write("src/main.dm", "import { TWO } from \"./two.dm\";\nfunction main(): void { println(TWO); }\n");
    assert(space.doom(".", ["run", "src\\main.dm"]) == Some(String.from("2\n")), "relative");
    assert(space.doom(".", ["run", ".\\src\\main.dm"]) == Some(String.from("2\n")), "with a dot");
    assert(space.doom(".", ["build", "src\\main.dm", "-o", "src\\main"]) != null && exists(`${space.root}/src/main.exe`), "output");
}
