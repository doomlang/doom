// Creates, builds, and publishes packages with the command line tool.
import { supported, Workspace } from "./workspace.dm";
import { exists } from "std/fs";

test "a new package builds and runs" {
    if (!supported()) { return; }
    const space = Workspace.new("new");
    assert(space.doom(".", ["init", "app"]) == Some(String.from("created package 'app'\n")), "init");
    assert(space.doom("app", ["run"]) == Some(String.from("Hello from DOOM!\n")), "run");
    assert(space.doom("app/src", ["build"]) != null, "build");
    assert(exists(`${space.root}/app/target/debug/app`), "output");
    assert(space.doom(".", ["init", "app"]) == null, "existing packages are kept");
    assert(space.doom(".", ["init", "tool", "--lib"]) != null, "library");
    assert(space.doom("tool", ["test"]) != null, "library tests");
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
    const url = `file://${space.root}/tool`;
    assert(space.doom("app", ["add", "tool", "--git", &url, "--tag", "v1"]) != null, "add");
    space.write("app/src/main.dm", "import { add } from \"pkg/tool\";\nfunction main(): void { assert(add(1, 2) == 3); }\n");
    assert(space.doom("app", ["run", "--locked"]) == Some(String.from("3\n")), "run");
    assert(space.read("app/doom.lock").contains("?v1#"), "lock file");
    assert(space.doom("app", ["add", "tool", "--git", &url, "--tag", "v2"]) == null, "missing tag");
}
