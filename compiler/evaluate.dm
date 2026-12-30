// Checks, runs, and tests pieces of code for `doom eval` and for agents.
import { Options } from "./options.dm";
import { Session } from "./session.dm";
import { assemble, Final } from "./snippet.dm";
import { Json } from "std/json";

export enum Task { Check, Run, Test }

// A session whose input is a piece of code. Names of the standard library are
// imported as long as that solves problems.
export function open(options: Options, home: str, text: str, last: Final): Session {
    let session = Session.new(options, home);
    session.quiet = true;
    let imports = Vector<String>.new();
    while (true) {
        const snippet = assemble(text, &imports, last);
        session.text = Some(snippet.text);
        session.period = snippet.period;
        session.diagnostics = Json.array();
        const _ = session.check();
        let isNew = false;
        for (const item of session.diagnostics.asArray()) {
            const fix = item.get("fix");
            if (fix == null) { continue; }
            const change = (fix!.get("text") ?? &Json.Null).asText() ?? "";
            if (!change.startsWith("import ")) { continue; }
            const line = change.trim().toString();
            if (imports.contains(&line)) { continue; }
            imports.push(line);
            isNew = true;
        }
        if (!isNew) { return session; }
    }
    return session;
}

function hasErrors(session: &Session): bool {
    return session.diagnostics.asArray().iterate().some((item) => (item.get("severity") ?? &Json.Null).asText() == "error");
}

// Prepare code for running, and print the value of its last expression when
// it has one.
export function openToRun(options: Options, home: str, text: str): Session {
    if (assemble(text, [], Final.Print).hasValue) {
        for (const last of [Final.Print, Final.Inspect]) {
            const session = open(options.clone(), home, text, *last);
            if (!hasErrors(&session)) { return session; }
        }
    }
    return open(options, home, text, Final.Discard);
}

// Work on a text or on the input file, and describe the outcome.
export function evaluate(options: Options, home: str, task: Task, text: String | null, input: []u8 | null): Json {
    let session = match (text) {
        Some(text) => task == Task.Run ? openToRun(options, home, &text) : open(options, home, &text, Final.Discard),
        None => Session.new(options, home),
    };
    session.quiet = true;
    if (session.text != null && hasErrors(&session)) { return failure(&session); }
    session.diagnostics = Json.array();
    return match (task) {
        Check => {
            const ok = session.check();
            let out = Json.object();
            out.set("ok", Json.Bool(ok));
            out.set("diagnostics", session.diagnostics.clone());
            out
        },
        Run => session.runQuietly(input, session.options.limit),
        Test => session.testFile(session.options.limit).describe(&session.diagnostics),
    };
}

function failure(session: &Session): Json {
    let out = Json.object();
    out.set("ok", Json.Bool(false));
    out.set("diagnostics", session.diagnostics.clone());
    return out;
}
