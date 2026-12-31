// The files that make up the pages of a program.
import { exists, isDirectory, readBytes } from "std/fs";
import { contentType } from "std/web";

// Where the pages come from. Without one, a program can only show addresses of a
// development server.
export enum Assets {
    // One page for every address.
    Page(html: String),
    // Files by their paths, such as "index.html" and "images/logo.png".
    Files(files: Map<String, Vector<u8>>),
    // Files of a directory, read again for every request, so that a reload shows
    // changes.
    Directory(path: String),

    // The page itself, for programs with a single small one.
    function html(content: str): Assets { return Assets.Page(content.toString()); }

    // Files that are part of the program.
    function files(items: [](str, []u8)): Assets {
        let files = Map<String, Vector<u8>>.new();
        for (const (path, bytes) of items) { files.set(clean(*path), Vector.from(*bytes)); }
        return Assets.Files(files);
    }

    function directory(path: str): Assets { return Assets.Directory(path.toString()); }

    // Status, type, and contents for the path of an address. A path without an
    // ending falls back to index.html, for pages that handle addresses themselves.
    function find(self: &Assets, path: str): Asset {
        const name = clean(path);
        for (const part of name.split("/")) { if (part == ".." || part.contains("\\")) { return missing(path); } }
        const wanted = name.isEmpty() || name.endsWith("/") ? `${name}index.html` : name;
        if (self.read(&wanted) is Some(bytes)) { return Asset { status: 200, contentType: contentType(&wanted).toString(), bytes: bytes }; }
        const last = wanted[(wanted.lastIndexOf("/").map((at) => at + 1) ?? 0)..];
        if (!last.contains(".") && self.read("index.html") is Some(bytes)) {
            return Asset { status: 200, contentType: contentType("index.html").toString(), bytes: bytes };
        }
        return missing(path);
    }

    private function read(self: &Assets, path: str): Vector<u8> | null {
        return match (self) {
            Page(html) => path == "index.html" ? Some(Vector.from(html.bytes())) : null,
            Files(files) => files.get(path).map((bytes) => bytes.clone()),
            Directory(root) => {
                const full = `${root}/${path}`;
                return exists(&full) && !isDirectory(&full) ? readBytes(&full).ok() : null;
            },
        };
    }
}

export struct Asset {
    status: i32;
    contentType: String;
    bytes: Vector<u8>;
}

function clean(path: str): String {
    let rest = path;
    while (rest.stripPrefix("/") is Some(next)) { rest = next; }
    return rest.toString();
}

function missing(path: str): Asset {
    return Asset { status: 404, contentType: "text/plain; charset=utf-8".toString(), bytes: Vector.from(`This program has no file '${path}'.`.bytes()) };
}
