// The files that make up the pages of a program.
import { exists, isDirectory, readBytes } from "std/fs";
import { contentType } from "std/web";

// Makes the file for a path, or null when there is none.
export type FindAsset = move (str) => Asset | null;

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
    // Files that the program makes when a page asks for them.
    Made(find: FindAsset),
    // The first ones that have a file.
    Several(all: Vector<Assets>),

    // The page itself, for programs with a single small one.
    function html(content: str): Assets { return Assets.Page(content.toString()); }

    // Files that are part of the program.
    function files(items: [](str, []u8)): Assets {
        let files = Map<String, Vector<u8>>.new();
        for (const (path, bytes) of items) { files.set(clean(*path), Vector.from(*bytes)); }
        return Assets.Files(files);
    }

    function directory(path: str): Assets { return Assets.Directory(path.toString()); }

    // Ask a function for each file, with a path such as "covers/12.png". It runs on
    // the main thread.
    function made(find: FindAsset): Assets { return Assets.Made(find); }

    // Look for each file in these, one after the other.
    function several(all: Vector<Assets>): Assets { return Assets.Several(all); }

    // Status, type, and contents for the path of an address. A path without an
    // ending falls back to index.html, for pages that handle addresses themselves.
    function find(self: &Assets, path: str): Asset {
        const name = clean(path);
        for (const part of name.split("/")) { if (part == ".." || part.contains("\\")) { return missing(path); } }
        const wanted = name.isEmpty() || name.endsWith("/") ? `${name}index.html` : name;
        if (self.read(&wanted) is Some(asset)) { return asset; }
        const last = wanted[(wanted.lastIndexOf("/").map((at) => at + 1) ?? 0)..];
        if (!last.contains(".") && self.read("index.html") is Some(asset)) { return asset; }
        return missing(path);
    }

    private function read(self: &Assets, path: str): Asset | null {
        return match (self) {
            Page(html) => path == "index.html" ? Some(Asset.new(contentType(path), Vector.from(html.bytes()))) : null,
            Files(files) => files.get(path).map((bytes) => Asset.new(contentType(path), bytes.clone())),
            Directory(root) => {
                const full = `${root}/${path}`;
                if (!exists(&full) || isDirectory(&full)) { return null; }
                return Some(Asset.new(contentType(path), readBytes(&full).ok()?));
            },
            Made(find) => find(path),
            Several(all) => {
                for (const some of all) { if (some.read(path) is Some(asset)) { return asset; } }
                return null;
            },
        };
    }
}

export struct Asset {
    status: i32;
    contentType: String;
    bytes: Vector<u8>;

    function new(contentType: str, bytes: Vector<u8>): Asset {
        return Asset { status: 200, contentType: contentType.toString(), bytes: bytes };
    }
}

// The part of a file that a page wants, and how to describe it.
export struct Answer {
    status: i32;
    headers: String;
    from: usize;
    to: usize;
}

export function answerTo(asset: &Asset, range: str, policy: str): Answer {
    const size = asset.bytes.length;
    let headers = `Content-Type: ${asset.contentType}\nCache-Control: no-cache\nX-Content-Type-Options: nosniff\nAccept-Ranges: bytes\n`;
    if (!policy.isEmpty() && asset.contentType.startsWith("text/html")) { headers.push(`Content-Security-Policy: ${policy.replace("\n", " ")}\n`); }
    const part = asset.status == 200 && !range.isEmpty() ? readRange(range, size) : null;
    // Pages with sound and videos only ask for the part that they play.
    if (part is Some((from, to))) {
        if (from >= to) {
            headers.push(`Content-Range: bytes */${size}\n`);
            return Answer { status: 416, headers: headers, from: 0, to: 0 };
        }
        headers.push(`Content-Range: bytes ${from}-${to - 1}/${size}\n`);
        return Answer { status: 206, headers: headers, from: from, to: to };
    }
    return Answer { status: asset.status, headers: headers, from: 0, to: size };
}

// "bytes=0-99", "bytes=100-", or "bytes=-100". Null for anything else, which gets
// the whole file, and an empty range for one behind the end.
function readRange(text: str, size: usize): (usize, usize) | null {
    const (first, last) = text.stripPrefix("bytes=")?.splitOnce("-")?;
    if (first.isEmpty()) {
        const count = (last.parseInteger<usize>()?).min(size);
        return Some((size - count, size));
    }
    const from = first.parseInteger<usize>()?;
    const to = last.isEmpty() ? size : (last.parseInteger<usize>()?).min(size.max(1) - 1) + 1;
    return Some(from >= size ? (0, 0) : (from, to));
}

test "parts of files" {
    const asset = Asset.new("video/mp4", Vector.from("0123456789".bytes()));
    const part = (range: str): (i32, usize, usize) => {
        const answer = answerTo(&asset, range, "");
        return (answer.status, answer.from, answer.to);
    };
    assert(part("") == (200, 0, 10) && part("bytes=0-1") == (206, 0, 2) && part("bytes=4-") == (206, 4, 10) && part("bytes=-3") == (206, 7, 10));
    assert(part("bytes=2-99") == (206, 2, 10) && part("bytes=10-") == (416, 0, 0) && part("bytes=1-2,4-5") == (200, 0, 10) && part("lines=1") == (200, 0, 10));
    assert(answerTo(&asset, "bytes=0-1", "").headers.contains("Content-Range: bytes 0-1/10\n"));
}

function clean(path: str): String {
    let rest = path;
    while (rest.stripPrefix("/") is Some(next)) { rest = next; }
    return rest.toString();
}

function missing(path: str): Asset {
    return Asset { status: 404, contentType: "text/plain; charset=utf-8".toString(), bytes: Vector.from(`This program has no file '${path}'.`.bytes()) };
}
