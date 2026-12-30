// Drives the installed command line tool. DOOM_TEST_BINARY names it, the
// default is build/doom in the repository.
import { createDirectories, exists, readText, removeTree, writeText } from "std/fs";
import { canonicalPath } from "std/fs";
import { Command, environment, id, Stream } from "std/process";
import { directory } from "std/path";
import { System, system } from "std/os";

struct Workspace {
    root: String;
    tool: String;

    function new(name: str): Workspace {
        const root = `${environment("TMPDIR") ?? String.from("/tmp")}/doom-packages-${id()}-${name}`;
        createDirectories(&root).expect("workspace");
        const tool = canonicalPath(environment("DOOM_TEST_BINARY") ?? String.from("build/doom")).expect("build/doom is missing");
        return Workspace { root: root, tool: tool };
    }

    function write(self: &Workspace, name: str, text: str): void {
        const path = `${self.root}/${name}`;
        createDirectories(directory(&path)).expect("directory");
        writeText(&path, text).expect("write");
    }

    function read(self: &Workspace, name: str): String {
        return readText(`${self.root}/${name}`).expect("read");
    }

    // Run a program in a directory and return its output, or null when it fails.
    function run(self: &Workspace, place: str, program: str, arguments: []str): String | null {
        let command = Command.new("env");
        command.arg(`DOOM_CACHE=${self.root}/cache`);
        command.arg(`DOOM_REGISTRY=${self.root}/registry`);
        command.arg(program);
        for (const argument of arguments) { command.arg(*argument); }
        command.workingDirectory(`${self.root}/${place}`);
        command.stderr(Stream.Discard);
        const result = command.output().expect("start");
        return result.status == 0 ? String.fromUtf8(&result.stdout) : null;
    }

    function doom(self: &Workspace, place: str, arguments: []str): String | null {
        return self.run(place, &self.tool, arguments);
    }

    function drop(self: &mut Workspace): void {
        const _ = removeTree(&self.root);
    }
}

function supported(): bool {
    return system() == System.MacOs || system() == System.Linux;
}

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
    space.write("app/src/main.dm", "import { add } from \"pkg/tool\";\nfunction main(): void { println(add(1, 2)); }\n");
    assert(space.doom("app", ["run", "--locked"]) == Some(String.from("3\n")), "run");
    assert(space.read("app/doom.lock").contains("?v1#"), "lock file");
    assert(space.doom("app", ["add", "tool", "--git", &url, "--tag", "v2"]) == null, "missing tag");
}
