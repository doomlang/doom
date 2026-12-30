// Publishes to and downloads from a small registry in this process. It
// behaves like https://github.com/doomlang/registry-server.
import { unpack } from "../../compiler/archive.dm";
import { supported, Workspace } from "./workspace.dm";
import { AsyncListener, run } from "std/async";
import { exists, readBytes, readText, writeText } from "std/fs";
import { Request, Response, serve } from "std/http";
import { Json } from "std/json";
import { Command } from "std/process";
import { channel } from "std/sync";
import { Thread } from "std/thread";
import { Duration } from "std/time";

const TOKEN: str = "doom_right";

// What the registry gives to a build for some minutes.
const SHORT: str = "doom_of_a_build";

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
    // How often a computer asked whether it is allowed.
    questions: usize;

    function find(self: &mut Shelf, version: str): &mut Release | null {
        for (const item of &mut self.releases) { if (item.version == version) { return Some(item); } }
        return null;
    }

    function answer(self: &mut Shelf, request: &Request): Response {
        const secret = request.headers.get("Authorization") ?? "";
        const isAllowed = secret == `Bearer ${TOKEN}`.asStr() || secret == `Bearer ${SHORT}`.asStr();
        const path = request.path().stripPrefix("/api/v1/") ?? "";
        const text = String.fromUtf8(&request.body) ?? String.new();
        // The service that signs what a build is.
        if (path == "identity") {
            assert(request.query("audience") == Some(String.from("our packages")) && request.query("job") == Some(String.from("7")));
            return secret == "Bearer of the job" ? Response.text(200, "{\"value\":\"signed\"}") : refuse(401, "no");
        }
        if (path == "trust") {
            if (request.method == "GET") { return Response.text(200, "{\"audience\":\"our packages\",\"minutes\":15}"); }
            const given = Json.parse(&text).expect("json");
            assert((given.get("package")!).asText() == "tool");
            if ((given.get("token")!).asText() != "signed") { return refuse(403, "the identity of the build was not accepted"); }
            return Response.text(200, `{"token":"${SHORT}"}`);
        }
        if (path == "device") {
            assert(Json.parse(&text).expect("json").get("name") != null);
            self.questions = 0;
            return Response.text(201, "{\"device\":\"d1\",\"code\":\"BCDF-GHJK\",\"url\":\"http://localhost/authorize?code=BCDF-GHJK\",\"interval\":1,\"expires\":60}");
        }
        if (path == "device/token") {
            self.questions += 1;
            if (self.questions == 1) { return Response.text(200, "{\"state\":\"waiting\"}"); }
            // Whoever answers says no the first time, which leaves a mark.
            const mark = `${self.root}/refused`;
            if (!exists(&mark)) {
                writeText(&mark, "").expect("write");
                return Response.text(200, "{\"state\":\"refused\"}");
            }
            return Response.text(200, `{"state":"allowed","token":"${TOKEN}","name":"ada"}`);
        }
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
                if (item.version == "1.0.0") { entry.set("deprecated", Json.from("use 1.2")); }
                list.push(entry);
            }
            let body = Json.parse("{\"name\":\"tool\",\"tags\":{\"old\":\"1.0.0\"},\"advisories\":[{\"title\":\"Reads too much\",\"severity\":\"high\",\"affected\":\"<1.1.0\"}]}").expect("json");
            body.set("versions", list);
            return Response.text(200, `${body}`);
        }
        if (path == "packages/hammer/versions") { return Response.text(200, "{\"name\":\"tool\",\"latest\":\"1.2.0\",\"versions\":[]}"); }
        const rest = path.stripPrefix("packages/tool/");
        if (rest == null) { return refuse(404, "there is no such package"); }
        const (version, action) = rest!.splitOnce("/") ?? (rest!, "");
        if (request.method == "PUT") {
            if (self.find(version) != null) { return refuse(409, "this version is already published"); }
            const checksum = unpack(&request.body, `${self.root}/unpacked-${version}`).expect("archive");
            self.releases.push(Release { version: version.toString(), checksum: checksum, yanked: false, archive: request.body.clone() });
            return Response.text(201, version == "9.0.0" ? "{\"message\":\"somebody has to approve it\"}" : "{}");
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
        return self.askWith(place, arguments, token, input, []);
    }

    function askWith(self: &Site, place: str, arguments: []str, token: str, input: str, variables: [](str, str)): (i32, String) {
        let command = Command.new(&self.space.tool);
        for (const argument of arguments) { command.arg(*argument); }
        command.variable("DOOM_CACHE", `${self.space.root}/cache`);
        command.variable("DOOM_CREDENTIALS", `${self.space.root}/credentials.json`);
        command.variable("DOOM_REGISTRY", &self.url);
        if (!token.isEmpty()) { command.variable("DOOM_TOKEN", token); }
        // These tests can run in a build themselves.
        for (const name of ["ACTIONS_ID_TOKEN_REQUEST_URL", "ACTIONS_ID_TOKEN_REQUEST_TOKEN", "DOOM_ID_TOKEN", "GITHUB_ACTIONS"]) { command.variable(*name, ""); }
        for (const (name, value) of variables) { command.variable(*name, *value); }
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
        let shelf = Shelf { root: root.clone(), releases: Vector.new(), questions: 0 };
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
    // Whoever chooses a version hears what is wrong with it, but only once.
    assert(site.works("app", ["add", "tool@old"]).contains("tool = \"^1.0.0\""));
    const warned = site.works("app", ["add", "tool@~1.0"]);
    assert(warned.contains("'tool' 1.0.0 is deprecated: use 1.2"), &warned);
    assert(warned.contains("'tool' 1.0.0 has a security problem (high): Reads too much"), &warned);
    assert(warned.split("security problem").count() == 2, &warned);
    assert(site.works("app", ["run"]) == "1.0.0\n");
    site.fails("app", ["add", "tool@new"], "", "'tool' has no tag 'new'");
    site.fails("app", ["add", "hammer"], "", "'hammer' is called 'tool' now");

    // Versions that were taken back stay available for lock files only.
    site.works(".", ["yank", "tool@1.2.0"]);
    site.works("app", ["add", "tool@^1"]);
    site.works("app", ["update"]);
    assert(site.works("app", ["run"]) == "1.0.0\n");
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

test "a login in the browser" {
    if (!supported()) { return; }
    const site = start();
    const (refused, reason) = site.ask(".", ["login", &site.url], "", "");
    assert(refused == 1 && reason.contains("BCDF-GHJK") && reason.contains("was not allowed"), &reason);
    const (status, greeting) = site.ask(".", ["login", &site.url], "", "");
    assert(status == 0 && greeting.contains("http://localhost/authorize?code=BCDF-GHJK") && greeting.contains("as ada"), &greeting);
    assert(readText(`${site.space.root}/credentials.json`).expect("credentials").contains(TOKEN));
    // Nobody waits for a browser when a token was promised.
    const (empty, _) = site.ask(".", ["login", &site.url, "--token"], "", "");
    assert(empty == 1);
}

test "builds that prove what they are" {
    if (!supported()) { return; }
    const site = start();
    const url = `${site.url}/api/v1/identity?job=7`;
    const github: [(str, str); 2] = [("ACTIONS_ID_TOKEN_REQUEST_URL", &url), ("ACTIONS_ID_TOKEN_REQUEST_TOKEN", "of the job")];
    site.release("1.0.0");
    assert(site.askWith("tool", ["publish"], "", "", &github).1.contains("published 'tool' 1.0.0"));
    site.release("1.0.1");
    assert(site.askWith("tool", ["publish"], "", "", [("DOOM_ID_TOKEN", "signed")]).0 == 0);
    site.release("9.0.0");
    const (wrong, reason) = site.askWith("tool", ["publish"], "", "", [("DOOM_ID_TOKEN", "made up")]);
    assert(wrong == 1 && reason.contains("was not accepted"), &reason);
    const (missing, hint) = site.askWith("tool", ["publish"], "", "", [("GITHUB_ACTIONS", "true")]);
    assert(missing == 1 && hint.contains("id-token: write"), &hint);
    // Some versions wait for a decision.
    const held = site.works("tool", ["publish"]);
    assert(held.contains("not public yet: somebody has to approve it"), &held);

    assert(site.works("tool", ["pack"]).contains("packed tool-9.0.0.tar.gz"));
    const _ = unpack(&readBytes(`${site.space.root}/tool/tool-9.0.0.tar.gz`).expect("archive"), `${site.space.root}/again`).expect("unpack");
    assert(exists(`${site.space.root}/again/src/lib.dm`));
}
