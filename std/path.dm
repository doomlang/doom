// Textual path handling with `/` separators. Windows accepts them too, and
// drive prefixes such as `C:` count as part of the root.

function rootLength(path: str): usize {
    if (path.length >= 2 && path[1] == ':') { return path.length >= 3 && isSeparator(path[2]) ? 3 : 2; }
    return path.length > 0 && isSeparator(path[0]) ? 1 : 0;
}

function isSeparator(byte: u8): bool {
    return byte == '/' || byte == '\\';
}

function lastSeparator(path: str): usize | null {
    let at = path.length;
    while (at > 0) {
        at -= 1;
        if (isSeparator(path[at])) { return at; }
    }
    return null;
}

export function isAbsolute(path: str): bool {
    const root = rootLength(path);
    return root > 0 && isSeparator(path[root - 1]);
}

// Append a relative path. An absolute second path replaces the first.
export function join(base: str, path: str): String {
    if (base.length == 0 || isAbsolute(path)) { return String.from(path); }
    if (path.length == 0) { return String.from(base); }
    return isSeparator(base[base.length - 1]) ? `${base}${path}` : `${base}/${path}`;
}

// The path without its last part: "a/b.txt" to "a", and "a" to "".
export function directory(path: str): str {
    const root = rootLength(path);
    const at = lastSeparator(path);
    if (at == null) { return path[..root]; }
    return path[..at.max(root)];
}

// The last part: "a/b.txt" to "b.txt".
export function fileName(path: str): str {
    const at = lastSeparator(path);
    return path[(at == null ? 0 : at + 1).max(rootLength(path))..];
}

// The extension without its dot: "b.tar.gz" to "gz". Names that start with
// their only dot have none.
export function extension(path: str): str {
    const name = fileName(path);
    const at = name.lastIndexOf(".") ?? 0;
    return at == 0 ? "" : name[at + 1..];
}

// The file name without its extension.
export function stem(path: str): str {
    const name = fileName(path);
    const at = name.lastIndexOf(".") ?? 0;
    return at == 0 ? name : name[..at];
}

// Resolve `.`, `..`, and repeated separators without reading the disk.
export function normalize(path: str): String {
    const root = rootLength(path);
    let parts = Vector<str>.new();
    let start = root;
    for (const at of root..path.length + 1) {
        if (at < path.length && !isSeparator(path[at])) { continue; }
        const part = path[start..at];
        start = at + 1;
        if (part == "" || part == ".") { continue; }
        if (part == "..") {
            const last = parts.last();
            if (last != null && *last != "..") {
                parts.pop();
                continue;
            }
            if (isAbsolute(path)) { continue; }
        }
        parts.push(part);
    }
    const text = `${path[..root].replace("\\", "/")}${parts.join("/")}`;
    return text.length == 0 ? String.from(".") : text;
}

// The path that leads from a directory to a target. Both must be absolute or
// both relative to the same place.
export function relative(from: str, to: str): String {
    const (start, end) = (normalize(from), normalize(to));
    const left = start == "." ? Vector<str>.new() : start.split("/").collect();
    const right = end.split("/").collect();
    let shared: usize = 0;
    while (shared < left.length && shared < right.length && left[shared] == right[shared]) { shared += 1; }
    let parts = Vector<str>.new();
    for (const _ of shared..left.length) { parts.push(".."); }
    for (const i of shared..right.length) { if (right[i] != ".") { parts.push(right[i]); } }
    return parts.length == 0 ? String.from(".") : parts.join("/");
}
