import { programName } from "./workspace.dm";
import { canonicalPath, createDirectories, createTemporaryDirectory, removeTree, writeText } from "std/fs";
import { Json } from "std/json";
import { Child, Command, environment, Stream } from "std/process";
import { System, system } from "std/os";

const SOURCE = "// Adds numbers.\nfunction add(left: i32, right: i32): i32 { return left + right; }\nstruct Point { x: i32; y: i32; }\nfunction main(): void {\n    const point = Point { x: 1, y: 2 };\n    println(add(point.x, 3));\n    point\n}\n";

struct Client {
    child: Child;
    input: String;
    next: i64;

    function send(self: &mut Client, text: str): void {
        self.child.write(`Content-Length: ${text.length}\r\n\r\n${text}`.bytes()).expect("write");
    }

    function receive(self: &mut Client): Json {
        while (true) {
            const end = self.input.indexOf("\r\n\r\n");
            if (end != null) {
                const size = self.input["Content-Length: ".length..end!].parseU64()! as usize;
                if (self.input.length >= end! + 4 + size) {
                    const text = self.input[end! + 4..end! + 4 + size].toString();
                    self.input = self.input[end! + 4 + size..].toString();
                    return Json.parse(&text).expect("json");
                }
            }
            let bytes = Vector<u8>.new();
            assert(self.child.read(65536, &mut bytes).expect("read") > 0, "the server stopped");
            self.input.push(&String.fromUtf8(&bytes)!);
        }
        return Json.Null;
    }

    function request(self: &mut Client, method: str, params: str): String {
        self.next += 1;
        self.send(`{"jsonrpc":"2.0","id":${self.next},"method":"${method}","params":${params}}`);
        let answer = self.receive();
        while (answer.get("id") == null) { answer = self.receive(); }
        assert(answer.get("id")!.asInt() == self.next, "wrong answer");
        return `${answer.get("result") ?? answer.get("error")!}`;
    }

    function at(self: &mut Client, method: str, line: i32, character: i32): String {
        const place = `{"line":${line},"character":${character}}`;
        return self.request(method, `{"textDocument":{"uri":"file:///tmp/doom-server.dm"},"position":${place}}`);
    }
}

function quoted(text: str): String {
    return `${Json.from(text)}`;
}

function start(folder: str): Client {
    let command = Command.new(canonicalPath(environment("DOOM_TEST_BINARY") ?? programName("build/doom")).expect("build/doom"));
    command.arg("lsp");
    command.stdin(Stream.Pipe);
    command.stdout(Stream.Pipe);
    let client = Client { child: command.spawn().expect("start"), input: String.new(), next: 0 };
    const about = client.request("initialize", `{"rootUri":${folder.isEmpty() ? "null".toString() : quoted(`file://${folder}`)}}`);
    assert(about.contains("hoverProvider"), "initialize");
    return client;
}

test "editor requests" {
    if (system() != System.MacOs && system() != System.Linux) { return; }
    let client = start("");
    const open = `{"uri":"file:///tmp/doom-server.dm","languageId":"doom","version":1,"text":${quoted(SOURCE)}}`;
    client.send(`{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":${open}}}`);
    const shown = client.receive();
    const problems = shown.get("params")!.get("diagnostics")!;
    assert(problems.count() == 1 && problems[0].get("range")!.get("start")!.get("line")!.asInt() == 6, `${shown}`);

    const hover = client.at("textDocument/hover", 5, 13);
    assert(hover.contains("function add(left: i32, right: i32): i32") && hover.contains("Adds numbers."), &hover);
    assert(client.at("textDocument/hover", 5, 24).contains("`i32`"), "type of a field");
    const definition = client.at("textDocument/definition", 5, 13);
    assert(definition.contains("\"start\":{\"line\":1,"), &definition);
    assert(client.at("textDocument/definition", 5, 18).contains("\"line\":4"), "local variable");
    assert(client.at("textDocument/references", 5, 13).contains("\"line\":5"), "references");
    assert(client.at("textDocument/documentSymbol", 0, 0).contains("Point"), "symbols");
    assert(client.at("textDocument/formatting", 0, 0).startsWith("["), "formatting");
    const renamed = (line: i32, character: i32, name: str): String => {
        const place = `"position":{"line":${line},"character":${character}},"newName":"${name}"`;
        return client.request("textDocument/rename", `{"textDocument":{"uri":"file:///tmp/doom-server.dm"},${place}}`);
    };
    const local = renamed(5, 18, "corner");
    assert(local.contains("\"line\":4") && local.contains("\"line\":5") && local.contains("\"line\":6") && !local.contains("\"line\":2"), &local);
    const item = renamed(1, 11, "plus");
    assert(item.contains("\"line\":1") && item.contains("\"line\":5") && item.contains("\"newText\":\"plus\""), &item);
    assert(renamed(4, 20, "Corner").contains("\"line\":2"), "types");
    assert(renamed(5, 18, "add").contains("already used"), "conflicts");
    assert(renamed(5, 18, "let").contains("not a valid name") && renamed(5, 18, "a b").contains("not a valid name"), "names");
    const help = client.at("textDocument/signatureHelp", 5, 25);
    assert(help.contains("\"label\":\"function add(left: i32, right: i32): i32\"") && help.contains("\"activeParameter\":1"), &help);
    assert(client.at("textDocument/signatureHelp", 4, 4) == "null", "outside of calls");
    const changed = `"contentChanges":[{"text":${quoted(&SOURCE.replace("    point\n", "    point.\n"))}}]`;
    client.send(
        `{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///tmp/doom-server.dm"},${changed}}}`,
    );
    client.receive();
    const members = client.at("textDocument/completion", 6, 10);
    assert(members.contains("\"x\"") && members.contains("\"y\"") && !members.contains("println"), &members);
    assert(client.at("textDocument/completion", 5, 7).contains("println"), "names");
    assert(client.request("unknown", "{}").contains("unknown method"), "unknown");
    assert(client.request("shutdown", "null") == "null", "shutdown");
    client.send("{\"jsonrpc\":\"2.0\",\"method\":\"exit\"}");
    assert(client.child.wait().expect("wait") == 0, "exit status");
}

const LIBRARY = "export struct Point { x: i32; label: str; }\nexport enum Shape { Dot(at: Point), Empty }\nexport interface Area { function area(self: &Self): i32; }\nextend Point implements Area { function area(self: &Point): i32 { return self.x; } }\nextend Point { function twice(self: &Point): i32 { return self.x * 2; } }\nexport function origin(): Point { return Point { x: 0, label: \"o\" }; }\nfunction hidden(): void {}\ntest \"hidden\" { hidden(); }\n";
const USER = "import { origin, Point, Shape } from \"./library.dm\";\n// The x of a point.\nfunction main(): void {\n    const { x, label } = origin();\n    const point = Point { x: x, label: label };\n    const shape = Shape.Dot(point);\n    if (shape is Dot(inner)) { println(inner.x + point.twice() + point.area()); }\n    println(origin().x);\n    prinln(1);\n}\n";

const PART = "import { origin } from \"./library.dm\";\nexport function part(): i32 { return origin().half(); }\n";

const SHAPES = "import { Map } from \"std/map\";\nstruct Point { x: i32; y: i32; }\nenum Shape { Dot(at: Point), Empty }\nextend Point {\n    // Twice as far.\n    function twice(self: &Point, by: i32): i32 { return self.x * by; }\n}\nfunction draw(shape: &Shape, big: bool): void { const _ = big; }\n";

// The labels that an editor shows at the `|` in some code, best first, and
// the whole answer.
function offers(client: &mut Client, code: str): (String, String) {
    const text = `${SHAPES}${code}`;
    const at = text.indexOf("|")!;
    const line = text[..at].split("\n").count() - 1;
    const character = at - (text[..at].lastIndexOf("\n")! + 1);
    const uri = "file:///tmp/doom-offers.dm";
    const open = `{"uri":"${uri}","languageId":"doom","version":1,"text":${quoted(text.replace("|", ""))}}`;
    client.send(`{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":${open}}}`);
    const place = `{"line":${line},"character":${character}}`;
    const answer = client.request("textDocument/completion", `{"textDocument":{"uri":"${uri}"},"position":${place}}`);
    const json = Json.parse(&answer).expect("json");
    const list = json.get("items") ?? &json;
    let labels = Vector<(String, String)>.new();
    for (const i of 0..list.count()) {
        const item = &list[i];
        labels.push((`${item.get("sortText") ?? item.get("label")!}`, `${item.get("label")!}`));
    }
    labels.sort();
    return (labels.iterate().map((pair) => pair.1.replace("\"", "")).collect().join(" "), answer);
}

test "editors offer what fits" {
    if (system() != System.MacOs && system() != System.Linux) { return; }
    let client = start("");
    const starts = [
        // Members, also in unfinished code.
        ("function main(): void { const p = Point { x: 1, y: 2 }; p.|; }", "x y twice"),
        ("function main(): void {\n    const p = Point { x: 1, y: 2 };\n    p.tw|\n    println(1);\n}", "x y twice"),
        ("function main(): void { const p = Point { x: 1, y: 2 }; if (p.|\n}", "x y twice"),
        // What is expected comes first.
        ("function main(): void { draw(|); }", "Dot Empty "),
        ("function pick(): Shape {\n    const big = 1;\n    return |\n}", "Dot Empty big "),
        ("function main(): void { const ready = 1 == 1; const other = 2; draw(&Empty, |); }", "ready false other true "),
        // Patterns, and the fields that are missing.
        ("function main(): void {\n    match (Shape.Empty) {\n        |\n    }\n}", "Dot Empty"),
        ("function main(): void {\n    const p = Point {\n        x: 1,\n        |\n    };\n}", "y"),
        ("function main(): void { const { x, | } = Point { x: 1, y: 2 }; }", "y"),
        ("function main(): void { const shape = Shape.|; }", "Dot Empty"),
        ("import { file| } from \"std/path\";", "directory extension fileName "),
        // Places without names.
        ("function main(): void { let na| = 1; }", ""), ("// about p|", ""), ("const TEXT = \"te|\";", ""),
    ];
    for (const (code, expected) of &starts) {
        const (labels, _) = offers(&mut client, *code);
        assert(labels.startsWith(*expected) && (!expected.isEmpty() || labels.isEmpty()), `${*code}\n  gives ${labels}`);
    }
    const (_, members) = offers(&mut client, "function main(): void { const p = Point { x: 1, y: 2 }; p.|; }");
    assert(members.contains("function twice(self: &Point, by: i32): i32") && members.contains("Twice as far."), &members);
    const (_, imports) = offers(&mut client, "function main(): void { const text = readTex|; }");
    assert(imports.contains("import { readText } from \\\"std/fs\\\";"), &imports);
    // A module that is imported already gets another name.
    const (_, more) = offers(&mut client, "function main(): void { const names: SortedM|\n}");
    assert(more.contains("std/sortedmap"), &more);
    const (paths, _) = offers(&mut client, "import { join } from \"std/|\";");
    assert(paths.contains("std/fs") && paths.contains("std/path"), &paths);
}

test "editor requests across files" {
    if (system() != System.MacOs && system() != System.Linux) { return; }
    const folder = canonicalPath(&createTemporaryDirectory("server").expect("directory")).expect("path");
    createDirectories(`${folder}/src`).expect("directory");
    writeText(`${folder}/doom.toml`, "[package]\nname = \"sample\"\nversion = \"0.1.0\"\n").expect("write");
    writeText(`${folder}/src/library.dm`, LIBRARY).expect("write");
    writeText(`${folder}/src/main.dm`, USER).expect("write");
    let client = start(&folder);
    const uri = (name: str): String => `file://${folder}/src/${name}`;
    for (const (name, text) of &[("main.dm", USER), ("library.dm", LIBRARY)]) {
        const document = `{"uri":"${uri(name)}","languageId":"doom","version":1,"text":${quoted(text)}}`;
        client.send(`{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":${document}}}`);
        client.receive();
    }
    const ask = (method: str, name: str, line: i32, character: i32, more: str): String => {
        const place = `"position":{"line":${line},"character":${character}}`;
        return client.request(method, `{"textDocument":{"uri":"${uri(name)}"},${place}${more}}`);
    };
    const count = (text: str, part: str): usize => text.split(part).count() - 1;

    const uses = ask("textDocument/references", "library.dm", 5, 17, "");
    assert(count(&uses, "main.dm") == 3 && count(&uses, "library.dm") == 1, &uses);
    const here = ask("textDocument/documentHighlight", "main.dm", 7, 13, "");
    assert(count(&here, "range") == 3, &here);

    const rename = (name: str, line: i32, character: i32, to: str): String =>
        ask("textDocument/rename", name, line, character, `,"newName":"${to}"`);
    // An exported function in both files, also in the import.
    const origin = rename("main.dm", 7, 13, "start");
    assert(count(&origin, "\"start\"}") == 4 && origin.contains("library.dm"), &origin);
    // A field in literals, patterns, and accesses. The short pattern keeps its variable.
    const field = rename("library.dm", 0, 22, "column");
    assert(count(&field, "newText") == 8 && count(&field, "\"column: x\"") == 1, &field);
    const local = rename("main.dm", 4, 29, "place");
    assert(count(&local, "newText") == 2 && local.contains("\"x: place\""), &local);
    const variant = rename("main.dm", 6, 18, "Single");
    assert(count(&variant, "newText") == 3, &variant);
    const method = rename("main.dm", 6, 58, "double");
    assert(count(&method, "newText") == 2, &method);
    assert(rename("main.dm", 6, 74, "size").contains("an interface has a method"), "methods of interfaces");
    assert(rename("main.dm", 6, 33, "print").contains("belongs to a library"), "libraries");
    assert(rename("main.dm", 7, 13, "main").contains("already used"), "conflicts");
    assert(rename("library.dm", 0, 22, "label").contains("does not work"), "two fields with one name");

    const outline = ask("textDocument/documentSymbol", "library.dm", 0, 0, "");
    assert(outline.contains("\"label\"") && outline.contains("\"Dot\"") && outline.contains("\"twice\""), &outline);

    const whole = "\"range\":{\"start\":{\"line\":0,\"character\":0},\"end\":{\"line\":99,\"character\":0}}";
    const actions = client.request("textDocument/codeAction", `{"textDocument":{"uri":"${uri("main.dm")}"},${whole}}`);
    assert(actions.contains("Change to 'println'") && actions.contains("quickfix"), &actions);
    const hints = client.request("textDocument/inlayHint", `{"textDocument":{"uri":"${uri("main.dm")}"},${whole}}`);
    assert(hints.contains("\": i32\"") && hints.contains("\": str\"") && !hints.contains("\": Point\""), &hints);
    const symbols = client.request("workspace/symbol", "{\"query\":\"twi\"}");
    assert(count(&symbols, "\"twice\"") == 1 && symbols.contains("library.dm"), &symbols);

    // The program makes extensions of other files visible to a part of it.
    writeText(`${folder}/src/extra.dm`, "import { Point } from \"./library.dm\";\nextend Point { function half(self: &Point): i32 { return self.x / 2; } }\n").expect("write");
    writeText(`${folder}/src/part.dm`, PART).expect("write");
    writeText(`${folder}/src/main.dm`, "import * as extra from \"./extra.dm\";\nimport { part } from \"./part.dm\";\nfunction main(): void { println(part()); }\n").expect("write");
    client.send(`{"jsonrpc":"2.0","method":"textDocument/didClose","params":{"textDocument":{"uri":"${uri("main.dm")}"}}}`);
    client.send(`{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"${uri("part.dm")}","text":${quoted(PART)}}}}`);
    let problems = client.receive();
    while (!`${problems}`.contains("part.dm")) { problems = client.receive(); }
    assert(problems.get("params")!.get("diagnostics")!.count() == 0, `${problems}`);

    assert(client.request("shutdown", "null") == "null", "shutdown");
    client.send("{\"jsonrpc\":\"2.0\",\"method\":\"exit\"}");
    assert(client.child.wait().expect("wait") == 0, "exit status");
    removeTree(&folder).expect("clean up");
}
