// Reference pages in Markdown from exported declarations and the comments
// above them.
import { Ast, EXPORTED, Kind, Node, PRIVATE } from "./ast.dm";
import { parse } from "./parser.dm";
import { Sources } from "./source.dm";
import { Symbols } from "./symbols.dm";

struct Page {
    ast: Ast;
    sources: Sources;
    symbols: Symbols;
    out: String;

    function text(self: &Page, start: u32, end: u32): str {
        const file = &self.sources.files[self.sources.fileOf(start)];
        return file.text[(start - file.base) as usize..((end - file.base) as usize).min(file.text.length)];
    }

    // The comment lines directly above a position.
    function comment(self: &Page, start: u32): String {
        const at = self.sources.locate(start);
        const file = &self.sources.files[at.file];
        let lines = Vector<str>.new();
        let line = at.line as usize - 1;
        while (line > 0) {
            const above = file.text[file.lines[line - 1]..file.lines[line]].trim();
            if (above.startsWith("@")) {
                line -= 1;
                continue;
            }
            if (!above.startsWith("//")) { break; }
            lines.push(above[2..].trim());
            line -= 1;
        }
        lines.reverse();
        return lines.join("\n");
    }

    // The declaration from the start of its line, on one line, without a body.
    function signature(self: &Page, node: Node, body: u32): String {
        const at = self.sources.locate(node.start);
        const file = &self.sources.files[at.file];
        const start = file.base + at.lineStart as u32;
        const end = body == 0 ? node.end : self.ast.get(body).start;
        let words = Vector<str>.new();
        for (const line of self.text(start, end).lines()) {
            const part = line.trim();
            if (!part.isEmpty()) { words.push(part); }
        }
        const joined = words.join(" ").replace("( ", "(").replace(",)", ")").replace(", )", ")");
        const plain = joined.asStr();
        return String.from((plain.stripSuffix("{") ?? plain.stripSuffix(";") ?? plain).trim());
    }

    function methods(self: &mut Page, list: u32, all: bool): void {
        for (const i of 0..self.ast.count(list)) {
            const method = self.ast.get(self.ast.item(list, i));
            const info = self.ast.functionInfo(method);
            if ((info.flags & PRIVATE) != 0 && !all) { continue; }
            const text = self.signature(method, info.body);
            const comment = self.comment(method.start);
            self.out.push(`- \`${text}\`${comment.isEmpty() ? "" : "  \n  "}${comment.replace("\n", "\n  ")}\n`);
        }
        if (self.ast.count(list) > 0) { self.out.push("\n"); }
    }

    function block(self: &mut Page, node: Node, code: str): void {
        self.out.push(`\`\`\`doom\n${code}\n\`\`\`\n\n`);
        const comment = self.comment(node.start);
        if (!comment.isEmpty()) { self.out.push(`${comment}\n\n`); }
    }

    function item(self: &mut Page, id: u32): void {
        const node = self.ast.get(id);
        match (node.kind) {
            Function => {
                const info = self.ast.functionInfo(node);
                if ((info.flags & EXPORTED) != 0) { self.block(node, &self.signature(node, info.body)); }
            },
            Struct | Enum => {
                const info = self.ast.typeInfo(node);
                if ((info.flags & EXPORTED) == 0) { return; }
                self.out.push(`### ${self.symbols.text(node.a)}\n\n`);
                const line = self.sources.locate(node.start);
                const file = &self.sources.files[line.file];
                const rest = &file.text[line.lineStart..];
                let code = String.from(rest[..rest.indexOf("{") ?? rest.length].trim());
                let fields = String.new();
                for (const i of 0..self.ast.count(node.c)) {
                    const field = self.ast.get(self.ast.item(node.c, i));
                    if (field.kind == Kind.Field && (field.c & PRIVATE) != 0) { continue; }
                    const text = self.signature(field, 0);
                    const isWhole = field.kind == Kind.Field;
                    const part = isWhole ? text : self.text(field.start, field.end).toString();
                    fields.push(`    ${part}${isWhole ? ";" : ","}\n`);
                }
                code.push(fields.isEmpty() ? " {}" : ` {\n${fields}}`);
                self.block(node, &code);
                self.methods(info.methods, false);
            },
            Interface => {
                if ((node.d & EXPORTED) == 0) { return; }
                self.out.push(`### ${self.symbols.text(node.a)}\n\n`);
                const comment = self.comment(node.start);
                if (!comment.isEmpty()) { self.out.push(`${comment}\n\n`); }
                self.methods(node.c, false);
            },
            Extend => {
                if (self.ast.count(node.c) == 0) { return; }
                const all = self.text(node.start, node.end);
                self.out.push(`### \`${all[..all.indexOf("{") ?? all.length].trim()}\`\n\n`);
                self.methods(node.c, false);
            },
            Alias | Global => {
                if ((node.d & EXPORTED) == 0) { return; }
                const text = self.signature(node, 0);
                self.block(node, text.length > 200 ? text[..text.indexOf("=") ?? 200].trim() : text.asStr());
            },
            _ => {},
        }
    }
}

// Describe one file, or return null when it has syntax errors.
export function document(name: str, path: str, text: str): String | null {
    let page = Page { ast: Ast.new(), sources: Sources.new(), symbols: Symbols.new(), out: String.new() };
    const file = page.sources.add(String.from(path), String.from(path), String.from(text));
    const items = parse(&mut page.ast, &mut page.sources, &mut page.symbols, file);
    if (page.sources.errors > 0) { return null; }
    for (const item of &items) { page.item(*item); }
    if (page.out.isEmpty()) { return String.new(); }
    // A comment at the top that is followed by a blank line or imports
    // describes the module.
    let intro = String.new();
    for (const line of text.lines()) {
        if (!line.startsWith("//")) { break; }
        intro.push(line[2..].trim());
        intro.push("\n");
    }
    if (!intro.isEmpty()) { intro.push("\n"); }
    return `## ${name}\n\n${intro}${page.out}`;
}
