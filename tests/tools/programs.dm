// Installs a program that is a package of the registry.
import { programName, supported, Workspace } from "./workspace.dm";
import { createDirectories, exists, removeTree } from "std/fs";
import { Command, Stream } from "std/process";

test "programs of the registry" {
    if (!supported()) { return; }
    const space = Workspace.new("programs");
    const root = &space.root;
    createDirectories(`${root}/registry`).expect("registry");
    const about = "description = \"A test\"\nlicense = \"MIT\"\n";
    space.write("words/doom.toml", `[package]\nname = "words"\nversion = "1.0.0"\n${about}`);
    space.write("words/src/lib.dm", "export function word(): str { return \"hello\"; }\n");
    assert(space.doom("words", ["publish"]) != null);
    for (const version of ["1.0.0", "1.1.0"]) {
        space.write("greeter/doom.toml", `[package]\nname = "greeter"\nversion = "${version}"\n${about}\n[dependencies]\nwords = "^1.0.0"\n`);
        space.write("greeter/src/main.dm", `import { word } from "pkg/words";\nfunction main(): void { println(\`\${word()} ${version}\`); }\n`);
        assert(space.doom("greeter", ["publish"]) != null);
    }

    const install = (name: str): bool => {
        let command = Command.new(&space.tool);
        for (const (key, value) of [("DOOM_CACHE", "cache"), ("DOOM_REGISTRY", "registry"), ("DOOM_BIN", "bin")]) {
            command.variable(key, `${root}/${value}`);
        }
        command.arg("install");
        command.arg(name);
        command.workingDirectory(root);
        command.stderr(Stream.Discard);
        return command.output().expect("start").status == 0;
    };
    const said = (): String | null => space.run(".", programName(`${root}/bin/greeter`), []);
    assert(install("greeter"));
    assert(said() == Some("hello 1.1.0\n".toString()));
    assert(install("greeter@1.0.0"));
    assert(said() == Some("hello 1.0.0\n".toString()));
    // Libraries and unknown names give an error, and leave nothing behind.
    assert(!install("words") && !install("nothing") && !install("no/such/file.dm"));
    assert(!exists(programName(`${root}/bin/words`)));
    removeTree(root).expect("clean up");
}
