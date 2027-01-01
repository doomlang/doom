// Evaluating pieces of code, JSON results, fixes, docs, and the MCP server.
import { exists, readText } from "std/fs";
import { Json } from "std/json";
import { Command } from "std/process";
import { Duration } from "std/time";
import { supported, Workspace } from "./workspace.dm";

// What a command prints and its status.
struct Reply { text: String; errors: String; status: i32; }

function ask(space: &Workspace, arguments: []str, input: str): Reply {
    let command = Command.new(&space.tool);
    command.variable("DOOM_CACHE", `${space.root}/cache`);
    for (const argument of arguments) { command.arg(*argument); }
    command.workingDirectory(&space.root);
    const result = command.capture(input.bytes(), Duration.fromSeconds(120)).expect("start");
    return Reply {
        text: String.fromUtf8Lossy(&result.stdout), errors: String.fromUtf8Lossy(&result.stderr), status: result.status ?? -1,
    };
}

function field(value: &Json, name: str): Json {
    return (value.get(name) ?? &Json.Null).clone();
}

test "pieces of code" {
    if (!supported()) { return; }
    const space = Workspace.new("eval");
    assert(ask(&space, ["eval", "1 + 2"], "").text == "3\n");
    assert(ask(&space, ["eval", "let x = 4; x *= 2; println(x);"], "").text == "8\n");
    assert(ask(&space, ["eval", "-"], "twice(3)\nfunction twice(x: i32): i32 { return x * 2; }\n").text == "6\n");
    assert(ask(&space, ["eval", "function main(): void { println(\"whole\"); }"], "").text == "whole\n");
    // Names of the library do not need an import.
    assert(ask(&space, ["eval", "let d = Deque<i32>.new(); d.pushBack(5); d.length"], "").text == "1\n");
    // Values without a text form show their structure.
    assert(ask(&space, ["eval", "struct P { x: i32; }\nP { x: 1 }"], "").text == "P { x: 1 }\n");
    const wrong = ask(&space, ["eval", "const a = 1;\nconst b = a + \"x\";"], "");
    assert(wrong.status == 1 && wrong.errors.startsWith("snippet.dm:2:"), wrong.errors.asStr());
    const failed = ask(&space, ["eval", "const v = [1, 2].toVector();\nlet i: usize = 2;\nv[i]"], "");
    assert(failed.status == 101 && failed.errors.contains("snippet.dm:3"), failed.errors.asStr());
}

test "failures point to the caller" {
    if (!supported()) { return; }
    const space = Workspace.new("caller");
    const own = "function first(items: []i32): i32 {\n    return items.first().map((x) => *x).expect(\"empty\");\n}\nfirst([]);\n";
    const marked = `@caller ${own}`;
    const twice = "import { Mutex } from \"std/sync\";\nconst m = Mutex.new<i32>(1);\nprintln(*m.lock().get() +\n    *m.lock().get());\n";
    // Inside the compiler, and as a program.
    const none: []str = [];
    for (const flags of [none, ["--release"]]) {
        let command = Vector<str>.from(["eval"]);
        command.append(*flags);
        command.push(&own);
        const plain = ask(&space, &command, "");
        assert(plain.status == 101 && plain.errors.contains("panic: empty\n  at snippet.dm:2:12"), &plain.errors);
        command[command.length - 1] = &twice;
        const locked = ask(&space, &command, "");
        assert(locked.errors.contains("already locked the mutex\n  at snippet.dm:4:"), &locked.errors);
        command[command.length - 1] = &marked;
        assert(ask(&space, &command, "").errors.contains("snippet.dm:4:1"));
    }
}

test "results as JSON" {
    if (!supported()) { return; }
    const space = Workspace.new("json");
    const run = Json.parse(&ask(&space, ["eval", "--json", "print(\"a\"); 7"], "").text).expect("JSON");
    assert(field(&run, "ok") == Json.Bool(true) && field(&run, "stdout").asText() == "a7\n");
    const slow = Json.parse(&ask(&space, ["eval", "--json", "--timeout", "1", "while (true) {}"], "").text).expect("JSON");
    assert(field(&slow, "ok") == Json.Bool(false) && field(&slow, "timedOut") == Json.Bool(true));
    const code = "test \"good\" { assert(1 == 1); }\ntest \"bad\" { print(\"seen\"); assert(1 == 2, \"numbers\"); }\ntest \"next\" {}\n";
    const tested = Json.parse(&ask(&space, ["test", "--json", "-"], code).text).expect("JSON");
    assert(field(&tested, "passed") == Json.Int(2) && field(&tested, "failed") == Json.Int(1));
    const bad = &field(&tested, "tests").asArray()[1];
    assert(field(bad, "name").asText() == "bad" && field(bad, "ok") == Json.Bool(false));
    const output = field(bad, "output");
    assert(output.asText()!.startsWith("seen") && output.asText()!.contains("numbers"));
    space.write("a.dm", "function main(): void {\n    const x = 1;\n    x = 2;\n}\n");
    const checked = Json.parse(&ask(&space, ["check", "--json", "a.dm"], "").text).expect("JSON");
    const item = &field(&checked, "diagnostics").asArray()[0];
    assert(field(item, "line") == Json.Int(3) && field(item, "severity").asText() == "error");
}

// A program with mistakes that the compiler can correct.
const HABITS: str = `struct User { name: String; tags: Vector<String>; }
extend User {
    function first(text: str): usize { return text.length; }
    function copy(self: &User): User {
        const { name, tags } = self;
        return User { name, tags };
    }
    function score(self: &User): Result<f64, String> {
        const byte = self.name.bytes().first() ?? Err("empty".toString());
        const isSmall = isAlpha(*byte) && !byte.isSpace() && first(self.name) < 9;
        return Ok(isSmall as f64);
    }
}
function main(): void {
    const user = User { name: "anna".toString(), tags: Vector.new() };
    const other = user.copy();
    println(\`\${other.name} \${other.score().ok() ?? 0.0}\`);
}
`;

// A program in the habits of other languages, which needs nothing but `fix`.
const FOREIGN = `
import { parse, FromJson } from "std/json";
struct Store { path: String, sizes: Vector<u32> }
struct Size implements FromJson { value: u32 }
extend Store {
    function open(path: str): Store { return { path, sizes: [] }; }
    function total(&self): u32 {
        let sum: u32 = 0;
        for (const [i, size] of self.sizes.entries()) { sum += size * (i as u32 + 1); }
        return sum;
    }
}
function largest<T: Ordered + Copy>(items: []T): T { return items.max()!; }
function main(): void {
    let store = Store.open("a");
    store.sizes.push(parse<Size>(\`{"value": 4}\`).expect("size").value);
    store.sizes.push(3);
    let words = [];
    for (const letter of "ab") { words.push(letter as u32); }
    while (const word = words.pop()) { store.sizes.push(word); }
    let text = "";
    text += \`\${store.total()}\`;
    if (1 == store.sizes.get(9) ?? 1) { text.push("!"); }
    println(\`\${text} \${largest(&store.sizes)}\`);
}
`;

test "fixes" {
    if (!supported()) { return; }
    const space = Workspace.new("fix");
    space.write("a.dm", "function main(): void {\n    const items = Deque<i32>.new();\n    items.pushBak(1);\n    println(items.size());\n}\n");
    assert(space.doom(".", ["fix", "a.dm"]) != null);
    const fixed = space.read("a.dm");
    assert(fixed.contains("import { Deque } from \"std/deque\";") && fixed.contains("let items"), fixed.asStr());
    assert(fixed.contains("items.pushBack(1);") && fixed.contains("println(items.length);"), fixed.asStr());
    assert(space.doom(".", ["run", "a.dm"]) == "1\n");
    // The key of an index, and the order of a list.
    space.write("b.dm", "import { Map } from \"std/map\";\nfunction count(all: &mut Map<String, u32>, name: str): void { all[name] = 1; }\nfunction main(): void {\n    let all = Map<String, u32>.new();\n    count(&mut all, \"x\");\n    let sizes: Vector<u32> = Vector.of([1, 2]);\n    sizes.sortBy((a, b) => *b - *a);\n    println(all.length + sizes[0] as usize);\n}\n");
    assert(space.doom(".", ["fix", "b.dm"]) != null);
    assert(space.doom(".", ["run", "b.dm"]) == "3\n", space.read("b.dm").asStr());
    // Copies, also in the short form of a field, and functions of other modules.
    space.write("c.dm", HABITS);
    assert(space.doom(".", ["fix", "c.dm"]) != null);
    assert(space.doom(".", ["run", "c.dm"]) == "anna 1.0\n", space.read("c.dm").asStr());
    space.write("d.dm", FOREIGN);
    for (const _ of 0..4) { assert(space.doom(".", ["fix", "d.dm"]) != null); }
    assert(space.doom(".", ["run", "d.dm"]) == "692! 98\n", space.doom(".", ["run", "d.dm"]) ?? space.read("d.dm"));
}

test "documentation" {
    const space = Workspace.new("docs");
    assert(space.doom(".", ["docs"])!.contains("std/vector"));
    assert(space.doom(".", ["docs", "std/json"])!.contains("Json"));
    assert(space.doom(".", ["docs", "Deque.pushBack"])!.contains("pushBack"));
    assert(space.doom(".", ["docs", "xylophone quaternion"]) == null);
}

test "the skill" {
    if (!supported()) { return; }
    const space = Workspace.new("skill");
    const own = readText("skills/doom/SKILL.md").expect("skill");
    assert(space.doom(".", ["init", "app"]) != null);
    // It belongs to the package, wherever the command runs.
    assert(space.doom("app/src", ["skill"]) != null);
    assert(space.read("app/.claude/skills/doom/SKILL.md") == own && space.read("app/.agents/skills/doom/SKILL.md") == own);
    let command = Command.new(&space.tool);
    command.variable("HOME", `${space.root}/home`);
    command.arg("skill");
    command.arg("--global");
    assert(command.output().expect("start").status == 0);
    assert(space.read("home/.claude/skills/doom/SKILL.md") == own);
}

test "requests of agents" {
    if (!supported()) { return; }
    const space = Workspace.new("mcp");
    const requests = `{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{}}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":2,"method":"tools/list"}
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"doom_run","arguments":{"code":"6 * 7"}}}
{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"doom_check","arguments":{"code":"const x: i32 = \\"a\\";"}}}
{"jsonrpc":"2.0","id":5,"method":"nothing"}
not json
`;
    const lines = ask(&space, ["mcp"], &requests).text.trimEnd().toString();
    let replies = Vector<Json>.new();
    for (const line of lines.lines()) { replies.push(Json.parse(line).expect("JSON")); }
    assert(replies.length == 6);
    assert(field(&field(&field(&replies[0], "result"), "serverInfo"), "name").asText() == "doom");
    assert(field(&field(&replies[1], "result"), "tools").asArray().length == 5);
    assert(lines.contains("42") && lines.contains("expected i32, found str"));
    assert(field(&replies[4], "error") != Json.Null && field(&replies[5], "error") != Json.Null);
}

test "commands around packages" {
    if (!supported()) { return; }
    const space = Workspace.new("commands");
    assert(space.doom(".", ["new", "demo"]) != null);
    assert(space.read("demo/AGENTS.md").contains("doom"));
    assert(space.doom("demo", ["build"]) != null && space.doom("demo", ["test"]) != null);
    assert(exists(`${space.root}/demo/target`));
    assert(space.doom("demo", ["clean"]) != null && !exists(`${space.root}/demo/target`));
    space.write("demo/src/lib.dm", "export function two(): i32 { return 2; }\n");
    space.write("demo/bench/sum.dm", "import { two } from \"pkg/demo\";\nfunction main(): void { println(`measured ${two()}`); }\n");
    assert(space.doom("demo", ["bench"])!.contains("measured 2"));
    assert(space.doom(".", ["completions", "bash"])!.contains("complete"));
    assert(space.doom(".", ["frobnicate"]) == null);
}
