// Upgrades a made-up installation with `doom upgrade`.
import { supported, Workspace } from "./workspace.dm";
import { AsyncListener, run } from "std/async";
import { gzip } from "std/compress";
import { canonicalPath, copyFile, createDirectories, exists, readBytes, readDirectory, setMode, writeBytes } from "std/fs";
import { Sha256 } from "std/hash";
import { encode } from "std/hex";
import { Request, Response, serve } from "std/http";
import { Processor, processor, System, system } from "std/os";
import { Command } from "std/process";
import { Entry, packTar } from "std/tar";
import { Duration } from "std/time";
import { Thread } from "std/thread";
import { packZip } from "std/zip";

const SUFFIX = system() == System.Windows ? ".exe" : "";

function answer(root: str, request: &Request): Response {
    if (request.target == "/latest") {
        let reply = Response.text(302, "");
        reply.headers.set("Location", "/tag/v99.1.0");
        return reply;
    }
    const file = request.target.stripPrefix("/download/") ?? "";
    let reply = Response.text(404, "nothing here");
    match (readBytes(`${root}/releases/${file}`)) {
        Ok(bytes) => {
            reply = Response.new(200);
            reply.body = bytes;
        },
        Err(_) => {},
    }
    return reply;
}

// Pack a program that only knows its version, with a file of that version.
function release(space: &Workspace, version: str, says: str, isDamaged: bool): void {
    space.write("fake.dm", &`function main(): void { println("doom ${says}"); }\n`);
    const program = `${space.root}/fake${SUFFIX}`;
    space.build(["build", "fake.dm", "-o", &program]);
    const machine = processor() == Processor.Arm64 ? "aarch64" : "x86_64";
    const name = `doom-${version}-${machine}-${match (system()) { Windows => "windows", MacOs => "macos", _ => "linux" }}`;
    let tool = Entry.file(`${name}/bin/doom${SUFFIX}`, &readBytes(&program).expect("program"));
    tool.mode = 0o755;
    const entries = [tool, Entry.file(`${name}/lib/doom/std/prelude.dm`, version.bytes()), Entry.file(`${name}/ONLY-${version}.md`, "text".bytes())];
    const isZip = system() == System.Windows;
    let bytes = isZip ? packZip(&entries)! : gzip(&packTar(&entries)!);
    const sum = encode(&Sha256.digest(&bytes));
    if (isDamaged) { bytes.push(0); }
    const place = `${space.root}/releases/v${version}`;
    const file = `${name}${isZip ? ".zip" : ".tar.gz"}`;
    createDirectories(&place).expect("releases");
    writeBytes(`${place}/${file}`, &bytes).expect("archive");
    writeBytes(`${place}/${file}.sha256`, `${sum}  ${file}\n`.bytes()).expect("checksum");
}

test "upgrade an installation" {
    if (!supported()) { return; }
    const space = Workspace.new("upgrade");
    const root = canonicalPath(&space.root).expect("root");
    release(&space, "99.0.0", "99.0.0", false);
    release(&space, "99.1.0", "99.1.0", false);
    release(&space, "99.2.0", "99.2.0", true);
    release(&space, "99.3.0", "something else", false);
    const listener = AsyncListener.bind("127.0.0.1", 0).expect("listen");
    const downloads = `http://127.0.0.1:${listener.port().expect("port")}`;
    let given = Some((listener, root.clone()));
    const _server = Thread.start(move () => {
        const (listener, place) = given.take()!;
        const _ = run(serve(listener, move (request) => answer(&place, &request)));
    });

    // What the installer leaves, with the program under test and a file of
    // the user.
    const tool = `${root}/home/bin/doom${SUFFIX}`;
    const install = (): void => {
        createDirectories(`${root}/home/bin`).expect("home");
        copyFile(&space.tool, &tool).expect("copy");
        if (system() != System.Windows) { setMode(&tool, 0o755).expect("mode"); }
        space.write("home/lib/doom/std/prelude.dm", "old");
        space.write("home/OLD.md", "old");
        space.write("home/installed", "OLD.md\nbin\nlib\n..\n../releases\n");
    };
    const doom = (arguments: []str): (i32, String) => {
        let command = Command.new(&tool);
        for (const argument of arguments) { command.arg(*argument); }
        command.variable("DOOM_DOWNLOADS", &downloads);
        const result = command.capture([], Duration.fromSeconds(60)).expect("start");
        return (result.status ?? -1, `${String.fromUtf8Lossy(&result.stdout)}${String.fromUtf8Lossy(&result.stderr)}`);
    };
    const expects = (arguments: []str, status: i32, part: str): void => {
        const (actual, text) = doom(arguments);
        assert(actual == status && text.contains(part), &text);
    };
    install();
    space.write("home/mine.txt", "mine");

    // Whatever goes wrong, the installation stays as it was.
    expects(["upgrade", "--check"], 0, "doom 99.1.0 is available");
    expects(["upgrade", "1.x"], 1, "is not a version");
    expects(["upgrade", "98.0.0"], 1, "there is nothing at");
    expects(["upgrade", "99.2.0"], 1, "the download is damaged");
    expects(["upgrade", "99.3.0"], 1, "does not run on this system");
    space.write("home/ONLY-99.0.0.md", "mine");
    expects(["upgrade", "99.0.0"], 1, "does not belong to DOOM");
    assert(space.read("home/ONLY-99.0.0.md") == "mine" && space.read("home/lib/doom/std/prelude.dm") == "old");
    assert(doom(["version"]).1.startsWith("doom ") && !doom(["version"]).1.contains("99"));
    assert(readDirectory(`${root}/home`).expect("home").every((name) => !name.startsWith(".")), "nothing is left behind");

    expects(["upgrade"], 0, "is now 99.1.0");
    assert(doom([]).1 == "doom 99.1.0\n");
    assert(space.read("home/lib/doom/std/prelude.dm") == "99.1.0" && space.read("home/mine.txt") == "mine");
    assert(!exists(`${root}/home/OLD.md`) && exists(`${root}/releases`));
    assert(space.read("home/installed") == "ONLY-99.1.0.md\nbin\nlib\n");

    // The installer is the only one that writes this file.
    space.write("other/x", "");
    copyFile(&space.tool, `${root}/other/doom${SUFFIX}`).expect("copy");
    if (system() != System.Windows) { setMode(`${root}/other/doom`, 0o755).expect("mode"); }
    assert(space.run("other", `${root}/other/doom${SUFFIX}`, ["upgrade"]) == null);
}
