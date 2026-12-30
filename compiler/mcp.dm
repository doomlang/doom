// A server for the Model Context Protocol, which gives AI agents tools to
// check, run, test, and format code and to read the documentation. Messages
// are lines of JSON on standard input and output.
import { format } from "./format.dm";
import { Library } from "./help.dm";
import { Options, VERSION } from "./options.dm";
import { describe } from "./report.dm";
import { evaluate, Task } from "./evaluate.dm";
import { Sources } from "./source.dm";
import { LineReader } from "std/io";
import { Json } from "std/json";
import { Duration } from "std/time";

const INVALID: i64 = -32602;
const UNKNOWN_METHOD: i64 = -32601;
const PARSE_ERROR: i64 = -32700;
const PROTOCOLS = ["2025-06-18", "2025-03-26", "2024-11-05"];

const INSTRUCTIONS = "Tools for the DOOM programming language. Read the page 'agents' with doom_docs before writing DOOM code. Check and run code while writing it: snippets need neither a main function nor imports of the standard library.";

struct Property { name: str; type: str; description: str; }

function tool(name: str, description: str, properties: []Property, required: []str): Json {
    let fields = Json.object();
    for (const property of properties) {
        let field = Json.object();
        field.set("type", Json.from(property.type));
        if (property.type == "array") {
            let items = Json.object();
            items.set("type", Json.from("string"));
            field.set("items", items);
        }
        field.set("description", Json.from(property.description));
        fields.set(property.name, field);
    }
    let schema = Json.object();
    schema.set("type", Json.from("object"));
    schema.set("properties", fields);
    let needed = Json.array();
    for (const item of required) { needed.push(Json.from(*item)); }
    schema.set("required", needed);
    let out = Json.object();
    out.set("name", Json.from(name));
    out.set("description", Json.from(description));
    out.set("inputSchema", schema);
    return out;
}

const CODE = Property { name: "code", type: "string", description: "DOOM source text. Statements outside of functions are allowed." };
const PATH = Property { name: "path", type: "string", description: "A source file to use instead of code." };
const TIMEOUT = Property { name: "timeout", type: "number", description: "Seconds before the program is stopped, 10 by default." };

function tools(): Json {
    let out = Json.array();
    out.push(tool("doom_check", "Find errors and warnings without running anything. Takes a few milliseconds.", [CODE, PATH], []));
    out.push(tool(
        "doom_run",
        "Compile and run code. A final expression without a semicolon is printed. Returns the output, the exit status, and diagnostics with fixes.",
        [
            CODE, PATH, TIMEOUT,
            Property { name: "input", type: "string", description: "Text for standard input." },
            Property { name: "arguments", type: "array", description: "Command-line arguments." },
            Property { name: "release", type: "boolean", description: "Optimize, for measurements." },
        ],
        [],
    ));
    out.push(tool("doom_test", "Run the test blocks in code or in a file and return the result of each one.", [CODE, PATH, TIMEOUT], []));
    out.push(tool("doom_format", "Return code in the standard format.", [CODE], ["code"]));
    out.push(tool(
        "doom_docs",
        "Read the documentation of the installed version. An empty query lists all pages. Others are a page such as 'agents', 'guide', or 'std/json', a declaration such as 'Vector' or 'String.split', or words to search for.",
        [Property { name: "query", type: "string", description: "What to look up." }],
        ["query"],
    ));
    return out;
}

struct Agent {
    options: &Options;
    home: String;
    library: Library;

    function call(self: &Agent, name: str, given: &Json): Result<(String, bool), String> {
        const code = (given.get("code") ?? &Json.Null).asText();
        const path = (given.get("path") ?? &Json.Null).asText();
        if (name == "doom_docs") {
            const found = self.library.find((given.get("query") ?? &Json.Null).asText() ?? "");
            return found.okOr(String.from("nothing in the documentation mentions this")).map((text) => (text, true));
        }
        if (name == "doom_format") {
            if (code == null) { return Err(String.from("'code' is missing")); }
            let sources = Sources.new();
            const text = format(&mut sources, "snippet.dm", code!);
            if (text != null) { return Ok((text!, true)); }
            let problems = Json.array();
            describe(&sources, &mut problems);
            return Ok((`${problems}`, false));
        }
        const task = match (name) {
            "doom_check" => Task.Check,
            "doom_run" => Task.Run,
            "doom_test" => Task.Test,
            _ => { return Err(`there is no tool '${name}'`); },
        };
        if (code == null && path == null) { return Err(String.from("either 'code' or 'path' is needed")); }
        let options = self.options.clone();
        options.input = String.from(code == null ? path! : "snippet.dm");
        options.release = (given.get("release") ?? &Json.Null).asBool() ?? false;
        const seconds = (given.get("timeout") ?? &Json.Null).asNumber();
        if (seconds != null && seconds! > 0.0 && seconds! < 86400.0) { options.limit = Duration.fromMilliseconds((seconds! * 1000.0) as i64); }
        for (const item of (given.get("arguments") ?? &Json.array()).asArray()) { options.rest.push((item.asText() ?? "").toString()); }
        const input = (given.get("input") ?? &Json.Null).asText() ?? "";
        const result = evaluate(options, &self.home, task, code == null ? null : Some(code!.toString()), input.bytes());
        return Ok((result.pretty(1), (result.get("ok") ?? &Json.Null).asBool() ?? false));
    }

    function handle(self: &Agent, method: str, given: &Json): Result<Json, (i64, String)> {
        let out = Json.object();
        match (method) {
            "initialize" => {
                const wanted = (given.get("protocolVersion") ?? &Json.Null).asText() ?? "";
                out.set("protocolVersion", Json.from(PROTOCOLS.contains(&wanted) ? wanted : PROTOCOLS[0]));
                let capabilities = Json.object();
                capabilities.set("tools", Json.object());
                capabilities.set("resources", Json.object());
                out.set("capabilities", capabilities);
                let info = Json.object();
                info.set("name", Json.from("doom"));
                info.set("version", Json.from(VERSION));
                out.set("serverInfo", info);
                out.set("instructions", Json.from(INSTRUCTIONS));
            },
            "ping" => {},
            "tools/list" => { out.set("tools", tools()); },
            "tools/call" => {
                const name = (given.get("name") ?? &Json.Null).asText() ?? "";
                const missing = Json.object();
                const (text, _) = self.call(name, given.get("arguments") ?? &missing).mapErr((message) => (INVALID, message))?;
                let content = Json.object();
                content.set("type", Json.from("text"));
                content.set("text", Json.Text(text));
                let list = Json.array();
                list.push(content);
                out.set("content", list);
                // Errors in the code are results of the tool, not failures.
                out.set("isError", Json.Bool(false));
            },
            "resources/list" => {
                let list = Json.array();
                for (const page of self.library.pages().iterate()) {
                    let item = Json.object();
                    item.set("uri", Json.Text(`doom://docs/${page}`));
                    item.set("name", Json.from(page));
                    item.set("mimeType", Json.from("text/markdown"));
                    list.push(item);
                }
                out.set("resources", list);
            },
            "resources/read" => {
                const uri = (given.get("uri") ?? &Json.Null).asText() ?? "";
                const page = uri.stripPrefix("doom://docs/");
                if (page == null || !self.library.pages().contains(&page!.toString())) { return Err((INVALID, `there is no page '${uri}'`)); }
                let item = Json.object();
                item.set("uri", Json.from(uri));
                item.set("mimeType", Json.from("text/markdown"));
                item.set("text", Json.Text(self.library.find(page!) ?? String.new()));
                let list = Json.array();
                list.push(item);
                out.set("contents", list);
            },
            _ => { return Err((UNKNOWN_METHOD, `unknown method '${method}'`)); },
        }
        return Ok(out);
    }
}

function answer(id: &Json, result: Result<Json, (i64, String)>): void {
    let message = Json.object();
    message.set("jsonrpc", Json.from("2.0"));
    message.set("id", id.clone());
    match (result) {
        Ok(value) => { message.set("result", value); },
        Err(problem) => {
            let error = Json.object();
            error.set("code", Json.Int(problem.0));
            error.set("message", Json.Text(problem.1));
            message.set("error", error);
        },
    }
    print(`${message}\n`);
}

export function serve(options: &Options, home: str, usage: str): i32 {
    const agent = Agent { options: options, home: String.from(home), library: Library.open(home, usage) };
    let input = LineReader.stdin();
    while (true) {
        const line = input.read().ok() ?? null;
        if (line == null) { return 0; }
        if (line!.trim().isEmpty()) { continue; }
        match (Json.parse(&line!)) {
            Ok(message) => {
                const id = message.get("id");
                // Notifications need no answer.
                if (id == null) { continue; }
                const missing = Json.object();
                const method = (message.get("method") ?? &Json.Null).asText() ?? "";
                answer(id!, agent.handle(method, message.get("params") ?? &missing));
            },
            Err(error) => { answer(&Json.Null, Err((PARSE_ERROR, `${error}`))); },
        }
    }
    return 0;
}
