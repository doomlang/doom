// Shows the results of tests to a person at a terminal.
import { Style } from "./terminal.dm";
import { Json } from "std/json";

function textOf(item: &Json, name: str): str {
    return (item.get(name) ?? &Json.Null).asText() ?? "";
}

function isGood(item: &Json): bool {
    return (item.get("ok") ?? &Json.Null).asBool() == true;
}

// Describe the tests of a file. Files that worked take one line unless all
// tests are wanted.
export function describeFile(file: str, tests: []Json, diagnostics: []Json, style: Style, all: bool): String {
    let out = String.new();
    const failed = tests.iterate().filter((item) => !isGood(item)).count();
    const hasErrors = diagnostics.iterate().some((item) => textOf(item, "severity") == "error");
    const works = failed == 0 && !hasErrors;
    const about = `${tests.length} ${tests.length == 1 ? "test" : "tests"}`;
    const note = failed > 0 ? style.red(`${failed} of ${about} failed`) : hasErrors ? style.red("not tested") : style.dim(&about);
    out.push(`${works ? style.good() : style.bad()} ${style.bold(file)}  ${note}\n`);
    for (const item of diagnostics) {
        const rendered = textOf(item, "rendered");
        const message = `${style.red("error:")} ${textOf(item, "message")}\n`;
        out.push(`\n${rendered.isEmpty() ? message.asStr() : rendered}`);
    }
    if (!diagnostics.isEmpty() && !tests.isEmpty()) { out.push("\n"); }
    for (const item of tests) {
        const good = isGood(item);
        if (good && !all) { continue; }
        out.push(`  ${good ? style.good() : style.bad()} ${textOf(item, "name")}`);
        if ((item.get("timedOut") ?? &Json.Null).asBool() == true) { out.push(style.red(" (took too long)")); }
        out.push("\n");
        for (const line of textOf(item, "output").trimEnd().lines()) {
            if (!line.isEmpty()) { out.push(`      ${style.dim(line)}\n`); }
        }
    }
    return out;
}

test "tests are shown by file" {
    const tests = Json.parse("[{\"name\":\"a\",\"ok\":true},{\"name\":\"b\",\"ok\":false,\"output\":\"no\\n\"}]").ok()!;
    const shown = describeFile("x.dm", tests.asArray(), [], Style.plain(), false);
    assert(shown == "✗ x.dm  1 of 2 tests failed\n  ✗ b\n      no\n");
    const good = describeFile("x.dm", tests.asArray()[..1], [], Style.plain(), false);
    assert(good == "✓ x.dm  1 test\n");
}
