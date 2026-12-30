// Publishes to and downloads from a registry server.
import { supported, Workspace } from "./workspace.dm";
import { get } from "std/http";
import { exists } from "std/fs";
import { Json } from "std/json";
import { Command, Child, Stream } from "std/process";
import { Duration } from "std/time";

struct Site {
    space: Workspace;
    server: Child;
    url: String;
    token: String;

    // Run the tool as somebody who uses the registry.
    function doom(self: &Site, place: str, arguments: []str, token: str): (i32, String) {
        return self.ask(place, arguments, token, "");
    }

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
        const (status, text) = self.doom(place, arguments, &self.token);
        assert(status == 0, &text);
        return text;
    }

    function fails(self: &Site, place: str, arguments: []str, token: str, reason: str): void {
        const (status, text) = self.doom(place, arguments, token);
        assert(status == 1 && text.contains(reason), &text);
    }

    function drop(self: &mut Site): void { const _ = self.server.kill(); }
}

function start(): Site {
    const space = Workspace.new("site");
    assert(space.doom(".", ["build", `${canonicalPath(".").expect("root")}/registry/src/main.dm`, "-o", "server"]) != null, "server");
    const token = space.run(".", "./server", ["add-user", "ada"])!.trim().toString();
    let command = Command.new(`${space.root}/server`);
    for (const argument of ["serve", "--port", "0"]) { command.arg(*argument); }
    command.workingDirectory(&space.root);
    command.stdout(Stream.Pipe);
    let server = command.spawn().expect("start");
    let line = Vector<u8>.new();
    while (!line.contains(&'\n')) { assert(server.read(256, &mut line).expect("read") > 0); }
    const text = String.fromUtf8(&line)!;
    const url = text.lines().next()!.stripPrefix("listening on ")!.toString();
    return Site { space: space, server: server, url: url, token: token };
}

function release(site: &Site, version: str, more: str): void {
    site.space.write("tool/doom.toml", `[package]\nname = "tool"\nversion = "${version}"\ndescription = "Handy <things>"\n${more}`);
    site.space.write("tool/src/lib.dm", `export const NAME = "${version}";\n`);
    site.space.write("tool/README.md", "# Tool\n<script>alert(1)</script>\n");
}

test "a registry server" {
    if (!supported()) { return; }
    const site = start();
    release(&site, "1.0.0", "");
    assert(site.works("tool", ["publish", "--check"]).contains("is ready"));
    site.fails("tool", ["publish"], "", "doom login");
    site.fails("tool", ["publish"], "doom_wrong", "a valid token is needed");
    assert(site.works("tool", ["publish"]).contains("published 'tool' 1.0.0"));
    site.fails("tool", ["publish"], &site.token, "already published");
    release(&site, "1.2.0", "");
    site.works("tool", ["publish"]);
    release(&site, "2.0.0", "[dependencies]\nother = \"^1\"\n");

    // Others cannot take the name or a similar one.
    const other = site.space.run(".", "./server", ["add-user", "eve"])!.trim().toString();
    release(&site, "3.0.0", "");
    site.fails("tool", ["publish"], &other, "belongs to somebody else");

    assert(site.works(".", ["search", "handy"]).startsWith("tool 1.2.0"));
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

    // A login stores the token for later.
    const (refused, _) = site.ask(".", ["login", &site.url], "", "doom_wrong\n");
    assert(refused == 1 && !exists(`${site.space.root}/credentials.json`));
    const (status, greeting) = site.ask(".", ["login", &site.url], "", `${site.token}\n`);
    assert(status == 0 && greeting.contains("as ada"), &greeting);
    assert(site.doom(".", ["yank", "tool@1.0.0"], "").0 == 0);

    // Pages and answers for programs.
    const page = get(`${site.url}/packages/tool`).expect("page");
    assert(page.status == 200 && page.asText()!.contains("Handy &lt;things&gt;") && !page.asText()!.contains("<script>"));
    assert(get(`${site.url}/?q=handy`).expect("page").asText()!.contains("/packages/tool"));
    assert(get(`${site.url}/packages/..%2f..%2fusers.json`).expect("page").status == 404);
    assert(get(`${site.url}/api/v1/packages/tool/1.0.0/archive`).expect("archive").headers.get("Content-Type") == "application/gzip");
    const index = Json.parse(&get(`${site.url}/api/v1/packages/tool`).expect("index").asText()!).expect("JSON");
    assert(index.get("versions")!.asArray().length == 2);
    assert(!exists(`${site.space.root}/data/incoming/x`) && !site.space.read("data/users.json").contains(&site.token));
}

import { canonicalPath } from "std/fs";
