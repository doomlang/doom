// Installs, updates, and removes a made-up release with the installers.
import { supported, Workspace } from "./workspace.dm";
import { AsyncListener, run } from "std/async";
import { canonicalPath, exists, readBytes } from "std/fs";
import { Request, Response, serve } from "std/http";
import { Command } from "std/process";
import { Duration } from "std/time";
import { Thread } from "std/thread";

// The addresses of GitHub that the installer uses.
function answer(root: str, request: &Request): Response {
    if (request.target == "/latest") {
        let reply = Response.text(302, "");
        reply.headers.set("Location", "/tag/v2.0.0");
        return reply;
    }
    if (request.target == "/tag/v2.0.0") { return Response.text(200, "release"); }
    const file = request.target.stripPrefix("/download/") ?? "";
    match (readBytes(`${root}/releases/${file}`)) {
        Ok(bytes) => {
            let reply = Response.new(200);
            reply.body = bytes;
            return reply;
        }
        Err(_) => { return Response.text(404, "nothing here"); }
    }
}

function release(space: &Workspace, version: str, extra: str): void {
    const script = `
set -e
machine=$(uname -m); [ "$machine" = arm64 ] && machine=aarch64
system=linux; [ "$(uname -s)" = Darwin ] && system=macos
[ "$system" = macos ] && [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ] && machine=aarch64
name=doom-${version}-$machine-$system
mkdir -p "work/$name/bin" "work/$name/lib/doom" "releases/v${version}"
printf '#!/bin/sh\\necho doom ${version}\\n' > "work/$name/bin/doom"
chmod +x "work/$name/bin/doom"
echo ${version} > "work/$name/${extra}"
tar -czf "releases/v${version}/$name.tar.gz" -C work "$name"
cd "releases/v${version}"
if command -v sha256sum >/dev/null; then sha256sum "$name.tar.gz"; else shasum -a 256 "$name.tar.gz"; fi > "$name.tar.gz.sha256"
`;
    space.write("release.sh", &script);
    assert(space.run(".", "/bin/sh", ["release.sh"]) != null);
}

test "installers" {
    if (!supported() || !exists("/bin/sh")) { return; }
    const space = Workspace.new("installers");
    if (space.run(".", "/bin/sh", ["-c", "command -v curl || command -v wget"]) == null) { return; }
    const root = canonicalPath(&space.root).expect("root");
    release(&space, "1.0.0", "OLD.md");
    release(&space, "2.0.0", "NEW.md");
    const listener = AsyncListener.bind("127.0.0.1", 0).expect("listen");
    const downloads = `http://127.0.0.1:${listener.port().expect("port")}`;
    let given = Some((listener, root.clone()));
    const _server = Thread.start(move () => {
        const (listener, place) = given.take()!;
        const _ = run(serve(listener, move (request) => answer(&place, &request)));
    });
    const scripts = `${canonicalPath(".").expect("directory")}/installers`;
    const shell = (script: str, arguments: []str): (i32, String) => {
        let command = Command.new("/bin/sh");
        command.arg(`${scripts}/${script}`);
        for (const argument of arguments) { command.arg(*argument); }
        command.variable("HOME", `${root}/home`);
        command.variable("SHELL", "/bin/zsh");
        command.variable("ZDOTDIR", "");
        command.variable("DOOM_CACHE", `${root}/home/cache`);
        command.variable("DOOM_INSTALL", "");
        command.variable("DOOM_DOWNLOADS", &downloads);
        const result = command.capture([], Duration.fromSeconds(60)).expect("start");
        return (result.status ?? -1, `${String.fromUtf8Lossy(&result.stdout)}${String.fromUtf8Lossy(&result.stderr)}`);
    };
    const passes = (script: str, arguments: []str, part: str): void => {
        const (status, text) = shell(script, arguments);
        assert(status == 0 && text.contains(part), &text);
    };
    const refuses = (script: str, arguments: []str, part: str): void => {
        const (status, text) = shell(script, arguments);
        assert(status == 1 && text.contains(part), &text);
    };
    const profile = "alias a=b\nlast line without a break";
    space.write("home/.zshrc", profile);

    refuses("install.sh", ["--version", "9.9.9"], "there is no DOOM 9.9.9");
    refuses("install.sh", ["--version", "../x"], "is not a version");
    refuses("install.sh", ["--dir", `${root}/home`], "has other files in it");
    refuses("uninstall.sh", [], "there is no installation");
    passes("install.sh", ["--version", "v1.0.0"], "Installed DOOM 1.0.0");
    assert(space.run(".", "home/.doom/bin/doom", [])! == "doom 1.0.0\n" && exists(`${root}/home/.doom/OLD.md`));
    space.write("home/.doom/mine.txt", "mine");

    // An update takes the newest version, removes files that only the old one
    // had, and changes the search path only once.
    passes("install.sh", [], "Installed DOOM 2.0.0");
    assert(space.run(".", "home/.doom/bin/doom", [])! == "doom 2.0.0\n");
    assert(!exists(`${root}/home/.doom/OLD.md`) && exists(`${root}/home/.doom/NEW.md`));
    assert(space.read("home/.zshrc") == `${profile}\nexport PATH="${root}/home/.doom/bin:$PATH" # added by DOOM\n`);

    // A download that does not fit its checksum changes nothing.
    space.write("damage.sh", "for file in releases/v1.0.0/*.gz; do echo more >> \"$file\"; done");
    assert(space.run(".", "/bin/sh", ["damage.sh"]) != null);
    refuses("install.sh", ["--version", "1.0.0"], "the download is damaged");
    assert(space.run(".", "home/.doom/bin/doom", [])! == "doom 2.0.0\n");

    space.write("home/.doom/.replaced-7/doom", "left by an upgrade");
    passes("uninstall.sh", [], "Kept");
    assert(!exists(`${root}/home/.doom/.replaced-7`));
    assert(!exists(`${root}/home/.doom/bin`) && space.read("home/.doom/mine.txt") == "mine");
    assert(space.read("home/.zshrc") == `${profile}\n`);

    space.write("home/cache/x", "x");
    passes("install.sh", ["--dir", `${root}/other place`, "--no-path"], "Installed DOOM 2.0.0");
    passes("uninstall.sh", ["--dir", `${root}/other place`, "--all"], "Removed downloads");
    assert(!exists(`${root}/other place`) && !exists(`${root}/home/cache`));
}
