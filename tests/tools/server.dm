import { programName } from "./workspace.dm";
import { canonicalPath } from "std/fs";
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
        const answer = self.receive();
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

test "editor requests" {
    if (system() != System.MacOs && system() != System.Linux) { return; }
    let command = Command.new(canonicalPath(environment("DOOM_TEST_BINARY") ?? programName("build/doom")).expect("build/doom"));
    command.arg("lsp");
    command.stdin(Stream.Pipe);
    command.stdout(Stream.Pipe);
    let client = Client { child: command.spawn().expect("start"), input: String.new(), next: 0 };
    assert(client.request("initialize", "{}").contains("hoverProvider"), "initialize");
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
