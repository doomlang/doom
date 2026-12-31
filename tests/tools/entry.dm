// What `main` can return, also when it is async.
import { supported, Workspace } from "./workspace.dm";
import { Command } from "std/process";
import { Duration } from "std/time";

const WAITS = "import { yieldNow } from \"std/async\";\n";

test "async main" {
    if (!supported()) { return; }
    const space = Workspace.new("entry");
    const run = (code: str): (i32, String) => {
        space.write("app.dm", code);
        let command = Command.new(&space.tool);
        command.arg("run");
        command.arg("app.dm");
        command.workingDirectory(&space.root);
        const result = command.capture([], Duration.fromSeconds(60)).expect("start");
        return (result.status ?? -1, `${String.fromUtf8Lossy(&result.stdout)}${String.fromUtf8Lossy(&result.stderr)}`);
    };
    const plain = run(&`${WAITS}async function main(): void { await yieldNow(); println("done"); }\n`);
    assert(plain == (0, "done\n".toString()), &plain.1);
    const status = run("async function main(): i32 { return 3; }\n");
    assert(status == (3, String.new()), &status.1);
    const failed = run(&`${WAITS}async function main(): Result<void, String> { await yieldNow(); return Err("no luck".toString()); }\n`);
    assert(failed == (1, "error: no luck\n".toString()), &failed.1);
    const wrong = run("async function main(): str { return \"text\"; }\n");
    assert(wrong.0 == 1 && wrong.1.contains("'main' takes no parameters and returns i32, a Result, or nothing"), &wrong.1);
    assert(space.doom(".", ["eval", "async function two(): i32 { return 2; } await two() + 1"]) == Some("3\n".toString()));
}
