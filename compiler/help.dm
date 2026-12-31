// Finds documentation that is installed with the compiler. The reference of
// the standard library comes from its source files, so it always describes the
// installed version.
import { document } from "./document.dm";
import * as packages from "./package.dm";
import { readDirectory, readText } from "std/fs";
import { directory } from "std/path";

struct Section {
    // Name of the page, such as "guide" or "std/vector".
    page: String;
    title: String;
    text: String;
}

export struct Library {
    private sections: Vector<Section>;

    function open(home: str, usage: str): Library {
        let library = Library { sections: Vector.new() };
        library.add("cli", `# The doom command\n\n${usage}`);
        for (const root of [`${home}/docs`, `${home}/../../docs`]) {
            let names = readDirectory(root).ok() ?? Vector<String>.new();
            names.sort();
            for (const name of &names) {
                const page = name.stripSuffix(".md");
                // The reference is made from the source files below.
                if (page == null || page! == "std") { continue; }
                const text = readText(`${root}/${name}`).ok();
                if (text != null) { library.add(page!, &text!); }
            }
            if (names.length > 0) { break; }
        }
        for (const below of ["", "/core"]) {
            let names = readDirectory(`${home}/std${*below}`).ok() ?? Vector<String>.new();
            names.sort();
            for (const name of &names) {
                const module = name.stripSuffix(".dm");
                if (module == null || module! == "prelude") { continue; }
                const path = `${home}/std${*below}/${name}`;
                const text = readText(&path).ok() ?? String.new();
                const page = `std${*below}/${module!}`;
                const described = document(&page, &path, &text);
                if (described != null && !described!.isEmpty()) { library.add(&page, &described!); }
            }
        }
        library.addPackages();
        return library;
    }

    // What the package around the current directory depends on: the text about
    // each package, and the declarations of its files.
    private function addPackages(self: &mut Library): void {
        const root = packages.findRoot(".") ?? return;
        const graph = packages.resolve(&root, false, true).ok() ?? return;
        for (const package of graph.packages.iterate().skip(1)) {
            const own = `pkg/${package.name}`;
            const sources = directory(`${package.root}/${package.library}`).toString();
            let names = readDirectory(&sources).ok() ?? Vector<String>.new();
            names.sort();
            let about = readText(`${package.root}/README.md`).ok() ?? `# ${own}\n`;
            let files = Vector<(String, String)>.new();
            for (const name of &names) {
                const module = name.stripSuffix(".dm") ?? continue;
                const path = `${sources}/${name}`;
                const page = package.library.endsWith(`/${name}`) ? own.clone() : `${own}/${module}`;
                const described = document(&page, &path, &(readText(&path).ok() ?? String.new())) ?? continue;
                if (page == own) { about.push(`\n${described}`); } else if (!described.isEmpty()) { files.push((page, described)); }
            }
            if (!files.isEmpty()) {
                about.push(`\n## Files of ${own}\n\nRead one with \`doom docs\`:\n`);
                for (const (page, _) of &files) { about.push(`- ${page}\n`); }
            }
            self.add(&own, &about);
            for (const (page, described) of &files) { self.add(page, described); }
        }
    }

    // Divide a page at its headings.
    private function add(self: &mut Library, page: str, text: str): void {
        let section = Section { page: String.from(page), title: String.from(page), text: String.new() };
        let isCode = false;
        for (const line of text.lines()) {
            if (line.startsWith("```")) { isCode = !isCode; }
            if (!isCode && line.startsWith("#") && line.trimStart().contains("# ")) {
                if (!section.text.trim().isEmpty()) { self.sections.push(section); }
                const title = line[(line.indexOf(" ") ?? 0) + 1..].trim();
                section = Section { page: String.from(page), title: String.from(title), text: String.new() };
            }
            section.text.push(line);
            section.text.push("\n");
        }
        if (!section.text.trim().isEmpty()) { self.sections.push(section); }
    }

    // The names of all pages with their first sentence.
    function topics(self: &Library): String {
        let out = String.from("Read a page with `doom docs PAGE`, a part of it with `doom docs PAGE TITLE`,\na declaration with `doom docs Vector` or `doom docs Vector.push`, and search with\nany other words.\n\n");
        let last = "";
        for (const section of &self.sections) {
            if (section.page == last || section.page.startsWith("std/core/")) { continue; }
            last = &section.page;
            out.push(`${section.page.padEnd(16)} ${summary(&section.text)}\n`);
        }
        return out;
    }

    // Everything about a page, a declaration, or some words.
    function find(self: &Library, query: str): String | null {
        const text = query.trim();
        if (text.isEmpty()) { return self.topics(); }
        const page = self.page(text);
        if (!page.isEmpty()) { return page; }
        const space = text.indexOf(" ");
        if (space != null) {
            const part = self.part(text[..space!], text[space! + 1..].trim());
            if (!part.isEmpty()) { return part; }
        }
        const named = self.declaration(text);
        return named.isEmpty() ? self.search(text) : Some(named);
    }

    private function page(self: &Library, name: str): String {
        let out = String.new();
        const module = `std/${name}`;
        for (const section of &self.sections) { if (section.page == name) { out.push(&section.text); } }
        if (!out.isEmpty()) { return out; }
        // "json" names a module unless something else has that name.
        if (name.toLowerAscii() != name) { return out; }
        for (const section of &self.sections) { if (section.page == module) { out.push(&section.text); } }
        return out;
    }

    private function part(self: &Library, page: str, title: str): String {
        let out = String.new();
        const wanted = title.toLowerAscii();
        for (const section of &self.sections) {
            if (section.page == page && section.title.toLowerAscii() == wanted) { out.push(&section.text); }
        }
        return out;
    }

    // A type or function of the standard library or a package, or one of its methods.
    private function declaration(self: &Library, name: str): String {
        let out = String.new();
        const dot = name.lastIndexOf(".");
        const owner = dot == null ? "" : name[..dot!];
        const last = dot == null ? name : name[dot! + 1..];
        const start = `function ${last}`;
        for (const section of &self.sections) {
            if (!section.page.startsWith("std/") && !section.page.startsWith("pkg/")) { continue; }
            const title = section.title.asStr();
            const isType = title == name || title.startsWith("`extend") && mentions(title, name);
            if (isType) {
                out.push(`From ${section.page}:\n\n${section.text}\n`);
                continue;
            }
            if (!owner.isEmpty() && title != owner && !(title.startsWith("`extend") && mentions(title, owner))) { continue; }
            let isInside = false;
            let found = String.new();
            for (const line of section.text.lines()) {
                if (isInside && line.startsWith("  ")) {
                    found.push(`${line}\n`);
                    continue;
                }
                const at = line.indexOf(&start);
                const after = at == null || at! + start.length >= line.length ? ' ' : line[at! + start.length];
                isInside = at != null && (line.startsWith("- `") || line.startsWith("export ")) && (after == '(' || after == '<');
                if (isInside) { found.push(`${line}\n`); }
            }
            if (!found.isEmpty()) { out.push(`From ${section.page}${title == section.page ? "" : `, ${title}`}:\n\n${found}\n`); }
        }
        return out;
    }

    // The sections that fit some words best.
    private function search(self: &Library, query: str): String | null {
        const words = query.toLowerAscii().split(" ").filter((word) => !word.isEmpty()).map((word) => word.toString()).collect();
        let ranked = Vector<(usize, usize)>.new();
        for (const at of 0..self.sections.length) {
            const section = &self.sections[at];
            const title = section.title.toLowerAscii();
            const text = section.text.toLowerAscii();
            let score: usize = 0;
            let found: usize = 0;
            for (const word of &words) {
                const count = text.split(word.asStr()).count() - 1;
                if (count > 0) { found += 1; }
                score += count.min(5) + (title.contains(word) ? 20 : 0);
            }
            score += found * found * 10;
            if (found == words.length || found * 3 > words.length * 2) { ranked.push((score, at)); }
        }
        if (ranked.isEmpty()) { return null; }
        ranked.sortBy((a, b) => a.0 == b.0 ? a.1.compare(&b.1) : b.0.compare(&a.0));
        let out = String.new();
        for (const i of 0..ranked.length.min(4)) {
            const section = &self.sections[ranked[i].1];
            out.push(`From ${section.page}:\n\n`);
            const lines = section.text.trimEnd().lines().collect();
            for (const line of lines[..lines.length.min(40)]) { out.push(`${line}\n`); }
            if (lines.length > 40) { out.push(`...\n`); }
            out.push("\n");
        }
        if (ranked.length > 4) {
            out.push("See also:\n");
            for (const i of 4..ranked.length.min(12)) {
                const section = &self.sections[ranked[i].1];
                out.push(`- ${section.page}: ${section.title}\n`);
            }
        }
        return out;
    }

    function pages(self: &Library): Vector<String> {
        let out = Vector<String>.new();
        for (const section of &self.sections) {
            if (out.isEmpty() || out[out.length - 1] != section.page) { out.push(section.page.clone()); }
        }
        return out;
    }
}

// Whether a name occurs as a whole word.
function mentions(text: str, name: str): bool {
    const at = text.lastIndexOf(name);
    if (at == null) { return false; }
    const end = at! + name.length;
    return !isPart(at! == 0 ? ' ' : text[at! - 1]) && !isPart(end == text.length ? ' ' : text[end]);
}

function isPart(byte: u8): bool {
    return byte >= 'a' && byte <= 'z' || byte >= 'A' && byte <= 'Z' || byte >= '0' && byte <= '9' || byte == '_';
}

// The first sentence below a heading.
function summary(text: str): String {
    let out = String.new();
    for (const line of text.lines()) {
        const part = line.trim();
        if (part.startsWith("#") || part.isEmpty() && out.isEmpty()) { continue; }
        if (part.isEmpty() || part.startsWith("```")) { break; }
        if (!out.isEmpty()) { out.push(" "); }
        out.push(part);
        const end = out.indexOf(". ");
        if (end != null) { return String.from(out[..end! + 1]); }
        if (out.endsWith(".")) { break; }
    }
    return out;
}
