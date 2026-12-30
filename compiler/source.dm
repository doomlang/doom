// Source text and diagnostics. All files share one position space, so a
// position identifies both a file and an offset.

export struct SourceFile {
    path: String;
    // Path shown at run time, which does not reveal where std is installed.
    label: String;
    text: String;
    // Position of the first byte.
    base: u32;
    // Offset of every line.
    lines: Vector<usize>;
    // Number of lines after which line numbers start over, or zero. The lines
    // of a snippet occur once with declarations and once with statements.
    period: u32;
}

export struct Location {
    file: usize;
    line: u32;
    column: u32;
    // Offsets of the line within the file.
    lineStart: usize;
    lineEnd: usize;
}

export enum Severity { Error, Warning, Note }

// A change of the source text that solves a problem.
export struct Fix {
    start: u32;
    end: u32;
    text: String;
}

export struct Diagnostic {
    severity: Severity;
    start: u32;
    end: u32;
    message: String;
    fix: Fix | null;
}

// Positions at which lines begin.
export function lineStarts(text: str): Vector<usize> {
    let lines = Vector<usize>.new();
    lines.push(0);
    const bytes = text.bytes();
    for (const i of 0..bytes.length) {
        if (bytes[i] == '\n') { lines.push(i + 1); }
    }
    return lines;
}

export struct Sources {
    files: Vector<SourceFile>;
    diagnostics: Vector<Diagnostic>;
    errors: u32;

    function new(): Sources {
        return Sources { files: Vector.new(), diagnostics: Vector.new(), errors: 0 };
    }

    // The text between two positions of one file.
    function textOf(self: &Sources, start: u32, end: u32): str {
        const file = &self.files[self.locate(start).file];
        return file.text[(start - file.base) as usize..(end - file.base) as usize];
    }

    // Register a file and return its index.
    function add(self: &mut Sources, path: String, label: String, text: String): usize {
        const lines = lineStarts(&text);
        return self.addWithLines(path, label, text, lines);
    }

    function addWithLines(self: &mut Sources, path: String, label: String, text: String, lines: Vector<usize>): usize {
        let base: u32 = 1;
        if (self.files.length > 0) {
            const last = &self.files[self.files.length - 1];
            base = last.base + last.text.length as u32 + 1;
        }
        self.files.push(SourceFile { path: path, label: label, text: text, base: base, lines: lines, period: 0 });
        return self.files.length - 1;
    }

    function fileOf(self: &Sources, position: u32): usize {
        let low: usize = 0;
        let high = self.files.length;
        while (high - low > 1) {
            const middle = low + (high - low) / 2;
            if (self.files[middle].base <= position) { low = middle; } else { high = middle; }
        }
        return low;
    }

    // File and line of a position. Searches close to the last answer are fast.
    function lineAt(self: &Sources, position: u32, last: (usize, u32)): (usize, u32) {
        const known = &self.files[last.0];
        const line = last.1 as usize;
        if (line > 0 && position >= known.base && (position - known.base) as usize < known.text.length) {
            const offset = (position - known.base) as usize;
            for (const next of line - 1..(line + 3).min(known.lines.length)) {
                const isBefore = next + 1 == known.lines.length || offset < known.lines[next + 1];
                if (known.lines[next] <= offset && isBefore) { return (last.0, next as u32 + 1); }
            }
        }
        const at = self.locate(position);
        return (at.file, at.line);
    }

    function locate(self: &Sources, position: u32): Location {
        const index = self.fileOf(position);
        const file = &self.files[index];
        const bytes = file.text.bytes();
        // Source that is missing after a syntax error has no position.
        const offset = ((position.max(file.base) - file.base) as usize).min(bytes.length);
        let low: usize = 0;
        let high = file.lines.length;
        while (high - low > 1) {
            const middle = low + (high - low) / 2;
            if (file.lines[middle] <= offset) { low = middle; } else { high = middle; }
        }
        const line = file.period == 0 ? low as u32 + 1 : low as u32 % file.period + 1;
        const start = file.lines[low];
        let end = offset;
        while (end < bytes.length && bytes[end] != '\n') { end += 1; }
        return Location { file: index, line: line, column: (offset - start) as u32 + 1, lineStart: start, lineEnd: end };
    }

    // "file:line:column" for runtime traps.
    function place(self: &Sources, position: u32): String {
        const at = self.locate(position);
        return `${self.files[at.file].label}:${at.line}:${at.column}`;
    }

    function report(self: &mut Sources, severity: Severity, start: u32, end: u32, message: String): void {
        if (severity == Severity.Error) {
            // One mistake often surfaces again at the same place.
            for (const known of &self.diagnostics) {
                if (known.severity == Severity.Error && known.start == start) { return; }
            }
            self.errors += 1;
        }
        self.diagnostics.push(Diagnostic { severity: severity, start: start, end: end, message: message, fix: null });
    }

    function error(self: &mut Sources, start: u32, end: u32, message: String): void {
        self.report(Severity.Error, start, end, message);
    }

    // Attach a fix to an error that was just reported at a position.
    function suggest(self: &mut Sources, error: u32, start: u32, end: u32, text: String): void {
        if (self.diagnostics.isEmpty()) { return; }
        const last = self.diagnostics.length - 1;
        if (self.diagnostics[last].start == error) { self.diagnostics[last].fix = Fix { start: start, end: end, text: text }; }
    }

    // Order the diagnostics after an index by position. Notes stay behind
    // the message that they belong to.
    function sortFrom(self: &mut Sources, first: usize): void {
        let groups = Vector<Vector<Diagnostic>>.new();
        let rest = Vector<Diagnostic>.new();
        while (self.diagnostics.length > first) { rest.push(self.diagnostics.pop()!); }
        rest.reverse();
        for (const item of rest.intoIterator()) {
            if (item.severity != Severity.Note || groups.isEmpty()) { groups.push(Vector.new()); }
            const last = groups.length - 1;
            groups[last].push(item);
        }
        groups.sortBy((a, b) => a[0].start.compare(&b[0].start));
        for (const group of groups.intoIterator()) { for (const item of group.intoIterator()) { self.diagnostics.push(item); } }
    }

    // Render a diagnostic with its source line.
    function render(self: &Sources, item: &Diagnostic): String {
        const at = self.locate(item.start);
        const file = &self.files[at.file];
        const label = match (item.severity) { Error => "error", Warning => "warning", Note => "note" };
        let out = `${file.path}:${at.line}:${at.column}: ${label}: ${item.message}\n`;
        const line = file.text[at.lineStart..at.lineEnd];
        const gutter = `${at.line}`;
        out.push(`  ${gutter} | ${line}\n`);
        out.push(`  ${" ".repeat(gutter.length)} | `);
        const column = (at.column - 1) as usize;
        for (const byte of line.bytes()[0..column]) { out.push(byte == '\t' ? "\t" : " "); }
        const width = ((item.end.max(item.start + 1) - item.start) as usize).min((line.length - column).max(1));
        out.push("^".repeat(width));
        out.push("\n");
        return out;
    }
}
