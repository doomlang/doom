// Runs the command line tool in a scratch directory. DOOM_TEST_BINARY names
// the tool, the default is build/doom in the repository.
import { canonicalPath, createDirectories, readText, removeTree, writeText } from "std/fs";
import { Command, environment, id, Stream } from "std/process";
import { directory } from "std/path";
import { System, system } from "std/os";
import { Duration } from "std/time";

export struct Workspace {
    root: String;
    tool: String;

    function new(name: str): Workspace {
        const place = `${environment("TMPDIR") ?? String.from("/tmp")}/doom-tools-${id()}-${name}`;
        createDirectories(&place).expect("workspace");
        // Other programs understand `/tmp` differently on Windows.
        const root = system() == System.Windows ? canonicalPath(&place).expect("workspace") : place;
        const tool = canonicalPath(environment("DOOM_TEST_BINARY") ?? programName("build/doom")).expect("build/doom is missing");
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
        let command = Command.new(program);
        command.variable("DOOM_CACHE", `${self.root}/cache`);
        command.variable("DOOM_REGISTRY", `${self.root}/registry`);
        for (const argument of arguments) { command.arg(*argument); }
        command.workingDirectory(`${self.root}/${place}`);
        command.stderr(Stream.Discard);
        const result = command.output().expect("start");
        return result.status == 0 ? String.fromUtf8(&result.stdout) : null;
    }

    function doom(self: &Workspace, place: str, arguments: []str): String | null {
        return self.run(place, &self.tool, arguments);
    }

    // Run the tool, and show its messages when it fails.
    function build(self: &Workspace, arguments: []str): void {
        let command = Command.new(&self.tool);
        command.variable("DOOM_CACHE", `${self.root}/cache`);
        for (const argument of arguments) { command.arg(*argument); }
        command.workingDirectory(&self.root);
        const result = command.capture([], Duration.fromSeconds(60)).expect("start");
        assert(result.status == 0, String.fromUtf8Lossy(&result.stderr).asStr());
    }

    // The messages of a check that fails.
    function errors(self: &Workspace, name: str): String {
        let command = Command.new(&self.tool);
        command.arg("check");
        command.arg(name);
        command.workingDirectory(&self.root);
        command.stderr(Stream.Pipe);
        let child = command.spawn().expect("start");
        let text = Vector<u8>.new();
        while (child.readError(4096, &mut text).expect("read") > 0) {}
        assert(child.wait().expect("wait") == 1);
        return String.fromUtf8(&text).expect("text");
    }

    function drop(self: &mut Workspace): void {
        const _ = removeTree(&self.root);
    }
}

export function supported(): bool {
    return system() != System.Wasi && system() != System.Other;
}

// The file that `doom build -o NAME` writes.
export function programName(name: str): String {
    return system() == System.Windows ? `${name}.exe` : String.from(name);
}
