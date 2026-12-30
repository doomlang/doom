// Command-line parsing with generated help.
import { args as processArguments } from "./process.dm";

enum Kind { Flag, Option, Positional, Rest }

struct Entry {
    kind: Kind;
    name: String;
    short: String;
    help: String;
    values: Vector<String>;
}

// Describe the accepted arguments, then call `parse`.
export struct ArgumentParser {
    private program: String;
    private summary: String;
    private entries: Vector<Entry>;

    function new(program: str, summary: str): ArgumentParser {
        return ArgumentParser { program: String.from(program), summary: String.from(summary), entries: Vector.new() };
    }

    private function add(self: &mut ArgumentParser, kind: Kind, name: str, short: str, help: str): void {
        self.entries.push(Entry {
            kind: kind,
            name: String.from(name),
            short: String.from(short),
            help: String.from(help),
            values: Vector.new(),
        });
    }

    // Accept `--name` without a value. The short form can be empty.
    function flag(self: &mut ArgumentParser, name: str, short: str, help: str): void {
        self.add(Kind.Flag, name, short, help);
    }

    // Accept `--name VALUE` and `--name=VALUE`, any number of times.
    function option(self: &mut ArgumentParser, name: str, short: str, help: str): void {
        self.add(Kind.Option, name, short, help);
    }

    // Accept one argument by position.
    function positional(self: &mut ArgumentParser, name: str, help: str): void {
        self.add(Kind.Positional, name, "", help);
    }

    // Collect all remaining positional arguments.
    function rest(self: &mut ArgumentParser, name: str, help: str): void {
        self.add(Kind.Rest, name, "", help);
    }

    // Parse the arguments of this process.
    function parseProcess(self: &mut ArgumentParser): Result<void, String> {
        return self.parse(&processArguments());
    }

    // `--` ends the options.
    function parse(self: &mut ArgumentParser, items: []String): Result<void, String> {
        let open = true;
        let i: usize = 0;
        while (i < items.length) {
            const item = items[i].asStr();
            i += 1;
            if (item == "--" && open) {
                open = false;
                continue;
            }
            if (!open || !item.startsWith("-") || item == "-") {
                self.place(item)?;
                continue;
            }
            const equal = item.startsWith("--") ? item.indexOf("=") : null;
            const name = equal == null ? item : item[..equal!];
            const found = self.find(name);
            if (found == null) { return Err(`unknown option '${name}'`); }
            const entry = &mut self.entries[found!];
            if (entry.kind == Kind.Flag) {
                if (equal != null) { return Err(`option '${name}' takes no value`); }
                entry.values.push(String.from("true"));
            } else if (equal != null) {
                entry.values.push(String.from(item[equal! + 1..]));
            } else {
                if (i == items.length) { return Err(`option '${name}' needs a value`); }
                entry.values.push(items[i].clone());
                i += 1;
            }
        }
        return Ok();
    }

    private function find(self: &ArgumentParser, name: str): usize | null {
        for (const i of 0..self.entries.length) {
            const entry = &self.entries[i];
            if (entry.kind != Kind.Flag && entry.kind != Kind.Option) { continue; }
            const long = name.stripPrefix("--");
            if (long != null && entry.name == long!) { return i; }
            if (long == null && entry.short.length > 0 && entry.short == name[1..]) { return i; }
        }
        return null;
    }

    private function place(self: &mut ArgumentParser, value: str): Result<void, String> {
        for (const entry of &mut self.entries) {
            const open = entry.kind == Kind.Rest || entry.kind == Kind.Positional && entry.values.isEmpty();
            if (open) {
                entry.values.push(String.from(value));
                return Ok();
            }
        }
        return Err(`unexpected argument '${value}'`);
    }

    // Every value given for a name.
    @caller
    function all(self: &ArgumentParser, name: str): []String {
        for (const entry of &self.entries) { if (entry.name == name) { return &entry.values; } }
        return panic(`no argument is named '${name}'`);
    }

    // The last value given for a name.
    function get(self: &ArgumentParser, name: str): str | null {
        const last = self.all(name).last();
        return last == null ? null : Some(last!.asStr());
    }

    function has(self: &ArgumentParser, name: str): bool {
        return !self.all(name).isEmpty();
    }

    function usage(self: &ArgumentParser): String {
        let out = `usage: ${self.program} [options]`;
        let width: usize = 0;
        for (const entry of &self.entries) {
            width = width.max(entry.label().length);
            if (entry.kind == Kind.Positional) { out.push(` ${entry.name}`); }
            if (entry.kind == Kind.Rest) { out.push(` [${entry.name}...]`); }
        }
        out.push(`\n\n${self.summary}\n\n`);
        for (const entry of &self.entries) { out.push(`  ${entry.label().padEnd(width)}  ${entry.help}\n`); }
        return out;
    }
}

extend Entry {
    private function label(self: &Entry): String {
        if (self.kind == Kind.Positional || self.kind == Kind.Rest) { return self.name.clone(); }
        const short = self.short.isEmpty() ? String.new() : `-${self.short}, `;
        return `${short}--${self.name}${self.kind == Kind.Option ? " VALUE" : ""}`;
    }
}
