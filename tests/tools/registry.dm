// Publishes to and downloads from a small registry in this process. It
// behaves like https://github.com/doomlang/registry-server.
import { unpack } from "../../compiler/archive.dm";
import { supported, Workspace } from "./workspace.dm";
import { AsyncListener, run } from "std/async";
import { exists } from "std/fs";
import { Request, Response, serve } from "std/http";
import { Json } from "std/json";
import { Command } from "std/process";
import { channel } from "std/sync";
import { Thread } from "std/thread";
import { Duration } from "std/time";

const TOKEN: str = "doom_right";

struct Release {
    version: String;
    checksum: String;
    yanked: bool;
    archive: Vector<u8>;
}

// What the server knows about the package 'tool'.
struct Shelf {
    root: String;
    releases: Vector<Release>;

    function find(self: &mut Shelf, version: str): &mut Release | null {
        for (const item of &mut self.releases) { if (item.version == version) { return Some(item); } }
        return null;
    }

    function answer(self: &mut Shelf, request: &Request): Response {
        const isAllowed = request.headers.get("Authorization") == `Bearer ${TOKEN}`.asStr();
        const path = request.path().stripPrefix("/api/v1/") ?? "";
        if (request.method != "GET" && !isAllowed) { return refuse(401, "a valid token is needed"); }
        if (path == "user") { return isAllowed ? Response.text(200, "{\"name\":\"ada\"}") : refuse(401, "a valid token is needed"); }
        if (path == "search") {
            assert(request.query("q") == Some(String.from("handy things")));
            return Response.text(200, "{\"packages\":[{\"name\":\"tool\",\"version\":\"1.2.0\",\"description\":\"Handy things\"}]}");
        }
        if (path == "packages/tool/versions" && !self.releases.isEmpty()) {
            let list = Json.array();
            for (const item of &self.releases) {
                let entry = Json.object();
                entry.set("version", Json.from(&item.version));
                entry.set("checksum", Json.from(&item.checksum));
                entry.set("yanked", Json.Bool(item.yanked));
                list.push(entry);
            }
            let body = Json.object();
            body.set("versions", list);
            return Response.text(200, `${body}`);
        }
        const rest = path.stripPrefix("packages/tool/");
        if (rest == null) { return refuse(404, "there is no such package"); }
        const (version, action) = rest!.splitOnce("/") ?? (rest!, "");
        if (request.method == "PUT") {
            if (self.find(version) != null) { return refuse(409, "this version is already published"); }
            const checksum = unpack(&request.body, `${self.root}/unpacked-${version}`).expect("archive");
            self.releases.push(Release { version: version.toString(), checksum: checksum, yanked: false, archive: request.body.clone() });
            return Response.text(201, "{}");
        }
        const found = self.find(version);
        if (found == null) { return refuse(404, "there is no such version"); }
        if (action == "archive") {
            let response = Response.new(200);
            response.body = found!.archive.clone();
            // Somebody changed this one after it was published.
            if (version == "6.6.6") { response.body = self.find("1.0.0")!.archive.clone(); }
            return response;
        }
        found!.yanked = action == "yank";
        return Response.text(200, "{}");
    }
}

function refuse(status: u16, reason: str): Response { return Response.text(status, `{"error":"${reason}"}`); }

struct Site {
    space: Workspace;
    url: String;

    // Run the tool as somebody who uses the registry.
    function ask(self: &Site, place: str, arguments: []str, token: str, input: str): (i32, String) {
        let command = Command.new(&self.space.tool);
        for (const argument of arguments) { command.arg(*argument); }
        command.variable("DOOM_CACHE", `${self.space.root}/cache`);
        command.variable("DOOM_CREDENTIALS", `${self.space.root}/credentials.json`);
        command.variable("DOOM_REGISTRY", &self.url);
        if (!token.isEmpty()) { command.variable("DOOM_TOKEN", token); }
        command.workingDirectory(`${self.space.root}/${place}`);
        const result = command.capture(input.bytes(), Duration.fromSeconds(60)).expect("start");
        return (result.status ?? -1, `${String.fromUtf8Lossy(&result.stdout)}${String.fromUtf8Lossy(&result.stderr)}`);
    }

    function works(self: &Site, place: str, arguments: []str): String {
        const (status, text) = self.ask(place, arguments, TOKEN, "");
        assert(status == 0, &text);
        return text;
    }

    function fails(self: &Site, place: str, arguments: []str, token: str, reason: str): void {
        const (status, text) = self.ask(place, arguments, token, "");
        assert(status == 1 && text.contains(reason), &text);
    }

    function release(self: &Site, version: str): void {
        self.space.write("tool/doom.toml", `[package]\nname = "tool"\nversion = "${version}"\ndescription = "Handy things"\n`);
        self.space.write("tool/src/lib.dm", `export const NAME = "${version}";\n`);
    }
}

function start(): Site {
    const space = Workspace.new("site");
    const (sender, ports) = channel<u16>();
    const root = space.root.clone();
    const _thread = Thread.start(move () => {
        const listener = AsyncListener.bind("127.0.0.1", 0).expect("listen");
        sender.send(listener.port().expect("port")).expect("receiver");
        let shelf = Shelf { root: root.clone(), releases: Vector.new() };
        run(serve(listener, move (request) => shelf.answer(&request))).expect("serve");
    }).expect("thread");
    return Site { space: space, url: `http://127.0.0.1:${ports.receive()!}` };
}

test "a registry server" {
    if (!supported()) { return; }
    const site = start();
    site.release("1.0.0");
    assert(site.works("tool", ["publish", "--check"]).contains("is ready"));
    site.fails("tool", ["publish"], "", "doom login");
    site.fails("tool", ["publish"], "doom_wrong", "a valid token is needed");
    assert(site.works("tool", ["publish"]).contains("published 'tool' 1.0.0"));
    site.fails("tool", ["publish"], TOKEN, "already published");
    site.release("1.2.0");
    site.works("tool", ["publish"]);

    assert(site.works(".", ["search", "handy", "things"]).startsWith("tool 1.2.0"));
    site.space.doom(".", ["new", "app"]);
    assert(site.works("app", ["add", "tool"]).contains("tool = \"^1.2.0\""));
    site.space.write("app/src/main.dm", "import { NAME } from \"pkg/tool\";\nfunction main(): void { println(NAME); }\n");
    assert(site.works("app", ["run"]) == "1.2.0\n");
    site.works("app", ["add", "tool@~1.0"]);
    assert(site.works("app", ["run"]) == "1.0.0\n");

    // Versions that were taken back stay available for lock files only.
    site.works(".", ["yank", "tool@1.2.0"]);
    site.works("app", ["add", "tool@^1"]);
    assert(site.works("app", ["update"]) == "" && site.works("app", ["run"]) == "1.0.0\n");
    site.works(".", ["yank", "tool@1.2.0", "--undo"]);
    assert(site.works("app", ["update"]) == "" && site.works("app", ["run"]) == "1.2.0\n");
    site.fails("app", ["add", "nothing"], "", "no package 'nothing'");

    // An archive that differs from what was published is noticed.
    site.release("6.6.6");
    site.works("tool", ["publish"]);
    site.fails("app", ["add", "tool@6.6.6"], "", "does not have the checksum");

    // A login stores the token for later.
    const (refused, _) = site.ask(".", ["login", &site.url], "", "doom_wrong\n");
    assert(refused == 1 && !exists(`${site.space.root}/credentials.json`));
    const (status, greeting) = site.ask(".", ["login", &site.url], "", `${TOKEN}\n`);
    assert(status == 0 && greeting.contains("as ada"), &greeting);
    assert(site.ask(".", ["yank", "tool@1.0.0"], "", "").0 == 0);
}
