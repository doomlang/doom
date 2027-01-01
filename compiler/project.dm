// The files of a project and how they import each other.
import { isWord } from "./names.dm";
import * as packages from "./package.dm";
import { canonicalPath, FileKind, readText, walkDirectory } from "std/fs";
import { directory, fileName, normalize } from "std/path";

// More files than a person writes.
const MOST_FILES: usize = 5000;
// A folder with more entries, such as the home directory, is no project.
const MOST_ENTRIES: usize = 100000;

export struct ProjectFile {
    path: String;
    text: String;
    // Files that it imports by a relative path.
    imports: Vector<String>;
}

export struct Project {
    root: String;
    files: Vector<ProjectFile>;

    // Read the package that contains a file, or else a folder that does.
    // Texts in `open` replace what is on the disk.
    function around(path: str, folders: []String, open: &Map<String, String>): Project | null {
        const root = rootOf(path, folders)?;
        return Some(Project.read(root, open));
    }

    function read(root: String, open: &Map<String, String>): Project {
        let files = Vector<ProjectFile>.new();
        let walk = walkDirectory(&root);
        let count: usize = 0;
        while (walk.next() is Some(entry)) {
            count += 1;
            if (count > MOST_ENTRIES) { break; }
            const found = entry.ok() ?? continue;
            const name = fileName(&found.path);
            if (found.kind == FileKind.Directory) {
                if (name.startsWith(".") || name == "target" || name == "build" || name == "node_modules") { walk.skipContents(); }
            } else if (name.endsWith(".dm") && files.length < MOST_FILES) {
                const path = found.path.replace("\\", "/");
                const text = open.get(&path).map((text) => text.clone()) ?? readText(&path).ok() ?? continue;
                const imports = importsOf(&path, &text);
                files.push(ProjectFile { path: path, text: text, imports: imports });
            }
        }
        return Project { root: root, files: files };
    }

    // The program or library that a file is a part of. Of the files with a `main`
    // that import it, this is the one that imports the most, since a test of a few
    // files does not know what the others add. Without one, it is the last file that
    // nothing imports. It is null for a file that nothing imports, and for a program.
    function programOf(self: &Project, path: str): String | null {
        let reached = Vector<usize>.new();
        reached.push(self.indexOf(path)?);
        if (startsProgram(&self.files[reached[0]].text)) { return null; }
        let programs = Vector<usize>.new();
        let last: usize | null = null;
        let at: usize = 0;
        while (at < reached.length) {
            const current = self.files[reached[at]].path.asStr();
            let isImported = false;
            for (const (index, file) of self.files.iterate().enumerate()) {
                if (!file.imports.iterate().some((import_) => import_ == current)) { continue; }
                isImported = true;
                if (reached.contains(&index)) { continue; }
                if (startsProgram(&file.text)) { programs.push(index); }
                reached.push(index);
            }
            if (!isImported && at > 0) { last = reached[at]; }
            at += 1;
        }
        let most: usize = 0;
        for (const program of &programs) {
            const size = programs.length == 1 ? 1 : self.sizeOf(*program);
            if (size > most) {
                most = size;
                last = *program;
            }
        }
        return last.map((index) => self.files[index].path.clone());
    }

    // How many files a file imports, also through others.
    private function sizeOf(self: &Project, start: usize): usize {
        let places = Map<str, usize>.new();
        for (const (index, file) of self.files.iterate().enumerate()) { places.set(&file.path, index); }
        let reached = Vector.of([start]);
        let seen = Vector.filled(false, self.files.length);
        seen[start] = true;
        while (reached.pop() is Some(index)) {
            for (const path of &self.files[index].imports) {
                const next = *(places.get(path.asStr()) ?? continue);
                if (seen[next]) { continue; }
                seen[next] = true;
                reached.push(next);
            }
        }
        return seen.iterate().filter((known) => **known).count();
    }

    // Files that contain a word.
    function filesWith(self: &Project, word: str): Vector<String> {
        let found = Vector<String>.new();
        for (const file of &self.files) { if (containsWord(&file.text, word)) { found.push(file.path.clone()); } }
        return found;
    }

    private function indexOf(self: &Project, path: str): usize | null {
        return self.files.iterate().findIndex((file) => file.path == path);
    }
}

// The directory of the package or of the open folder that contains a file, in
// the form of its path.
function rootOf(path: str, folders: []String): String | null {
    const package = packages.findRoot(path);
    if (package != null) {
        // Editors can open a file through a symbolic link.
        const full = canonicalPath(path).ok()?;
        const below = full.stripPrefix(package!.asStr())?.replace("\\", "/");
        return path.endsWith(&below) ? Some(String.from(path[..path.length - below.length])) : null;
    }
    for (const folder of folders) { if (path.startsWith(&`${folder}/`)) { return folder.clone(); } }
    return null;
}

function importsOf(path: str, text: str): Vector<String> {
    let imports = Vector<String>.new();
    for (const line of text.lines()) {
        const isImport = line.startsWith("import ") || line.startsWith("export ") || line.startsWith("}");
        if (!isImport) { continue; }
        const start = line.indexOf("from \".") ?? continue;
        const name = line[start + 6..];
        const end = name.indexOf("\"") ?? continue;
        const suffix = name[..end].endsWith(".dm") ? "" : ".dm";
        imports.push(normalize(`${directory(path)}/${name[..end]}${suffix}`));
    }
    return imports;
}

export function startsProgram(text: str): bool {
    return text.startsWith("function main(") || text.contains("\nfunction main(") || text.contains("\nexport function main(")
        || text.contains("\nasync function main(");
}

export function containsWord(text: str, word: str): bool {
    let rest = text;
    while (true) {
        const at = rest.indexOf(word) ?? return false;
        const end = at + word.length;
        if ((at == 0 || !isWord(rest[at - 1])) && (end == rest.length || !isWord(rest[end]))) { return true; }
        rest = rest[end..];
    }
    return false;
}
