// Parts of web applications: routes, forms, cookies, and files for browsers.
import { canonicalPath, File, FileKind, metadata, Metadata, SeekFrom } from "./fs.dm";
import { BodyPart, Request, Response } from "./http.dm";
import { IoError } from "./os.dm";
import * as paths from "./path.dm";
import { DateTime, Duration } from "./time.dm";
import { decodeComponent, Uri } from "./uri.dm";
import { maxValue } from "./core/intrinsics.dm";
import { findBytes } from "./core/text.dm";

struct Step {
    literals: Map<String, usize>;
    // Steps for ":name" and "*name", or 0.
    parameter: usize;
    rest: usize;
    // Methods and positions in `entries`.
    routes: Vector<(String, usize)>;

    function new(): Step {
        return Step { literals: Map.new(), parameter: 0, rest: 0, routes: Vector.new() };
    }
}

struct Entry<T> {
    names: Vector<String>;
    value: T;
}

// Finds what belongs to the method and the path of a request, often a
// function. In a pattern, ":name" stands for one part of the path and "*name"
// at the end for all the rest: "/users/:id/posts" or "/files/*path". Fixed
// parts win over names, no matter which route was added first.
export struct Router<T> {
    private steps: Vector<Step>;
    private entries: Vector<Entry<T>>;

    function new(): Router<T> {
        let steps = Vector<Step>.new();
        steps.push(Step.new());
        return Router { steps: steps, entries: Vector.new() };
    }

    @caller
    function get(self: &mut Router<T>, pattern: str, value: T): void { self.add("GET", pattern, value); }

    @caller
    function post(self: &mut Router<T>, pattern: str, value: T): void { self.add("POST", pattern, value); }

    @caller
    function put(self: &mut Router<T>, pattern: str, value: T): void { self.add("PUT", pattern, value); }

    @caller
    function patch(self: &mut Router<T>, pattern: str, value: T): void { self.add("PATCH", pattern, value); }

    @caller
    function delete(self: &mut Router<T>, pattern: str, value: T): void { self.add("DELETE", pattern, value); }

    // Add a route. Panics when the pattern is wrong or already taken.
    @caller
    function add(self: &mut Router<T>, method: str, pattern: str, value: T): void {
        if (!pattern.startsWith("/")) { panic(`the route '${pattern}' must start with '/'`); }
        let names = Vector<String>.new();
        let at: usize = 0;
        for (const part of pattern[1..].split("/")) {
            if (at != 0 && self.isRest(at)) { panic(`'*' must be the last part of the route '${pattern}'`); }
            const isNamed = part.startsWith(":") || part.startsWith("*");
            if (isNamed) {
                const name = String.from(part[1..]);
                if (name.length == 0 || names.contains(&name)) { panic(`the route '${pattern}' needs a different name for each part`); }
                names.push(name);
            }
            at = self.stepTo(at, part);
        }
        for (const (known, _) of &self.steps[at].routes) {
            if (known == method) { panic(`the route '${method} ${pattern}' exists already`); }
        }
        self.steps[at].routes.push((String.from(method), self.entries.length));
        self.entries.push(Entry { names: names, value: value });
    }

    private function isRest(self: &Router<T>, at: usize): bool {
        return self.steps.asSlice().some((step) => step.rest == at);
    }

    // The step after a part of a pattern, which is created when it is new.
    private function stepTo(self: &mut Router<T>, at: usize, part: str): usize {
        const next = self.steps.length;
        const step = &mut self.steps[at];
        if (part.startsWith(":")) {
            if (step.parameter != 0) { return step.parameter; }
            step.parameter = next;
        } else if (part.startsWith("*")) {
            if (step.rest != 0) { return step.rest; }
            step.rest = next;
        } else {
            const known = step.literals.get(part);
            if (known != null) { return *known!; }
            step.literals.set(String.from(part), next);
        }
        self.steps.push(Step.new());
        return next;
    }

    // The route of a request, or the response for requests without one: 404,
    // 405 when the path only has other methods, or the methods for OPTIONS.
    // HEAD finds the routes of GET.
    function find(self: &Router<T>, request: &Request): Result<Route<T>, Response> {
        let parts = Vector<String>.new();
        for (const part of request.path().stripPrefix("/").okOr(missing())?.split("/")) {
            parts.push(decodeComponent(part).okOr(Response.text(400, "the path is malformed\n"))?);
        }
        let search = Search { method: request.method.asStr(), parts: parts.asSlice(), values: Vector.new(), allowed: Vector.new() };
        const found = self.walk(0, 0, &mut search);
        if (found != null) {
            const entry = &self.entries[found!];
            return Ok(Route { value: &entry.value, parameters: Parameters { names: entry.names.clone(), values: search.values } });
        }
        if (search.allowed.isEmpty()) { return Err(missing()); }
        if (search.allowed.asSlice().some((method) => method == "GET")) { search.allowed.push(String.from("HEAD")); }
        search.allowed.push(String.from("OPTIONS"));
        let response = request.method == "OPTIONS" ? Response.new(204) : Response.text(405, "this address does not support the method\n");
        response.headers.set("Allow", &search.allowed.join(", "));
        return Err(response);
    }

    private function walk(self: &Router<T>, at: usize, depth: usize, search: &mut Search): usize | null {
        const step = &self.steps[at];
        if (depth == search.parts.length) { return choose(step, search); }
        const part = search.parts[depth].asStr();
        const literal = step.literals.get(part);
        if (literal != null) {
            const found = self.walk(*literal!, depth + 1, search);
            if (found != null) { return found; }
        }
        const count = search.values.length;
        if (step.parameter != 0 && part.length > 0) {
            search.values.push(String.from(part));
            const found = self.walk(step.parameter, depth + 1, search);
            if (found != null) { return found; }
            search.values.truncate(count);
        }
        if (step.rest != 0) {
            search.values.push(search.parts[depth..].join("/"));
            const found = choose(&self.steps[step.rest], search);
            if (found != null) { return found; }
            search.values.truncate(count);
        }
        return null;
    }
}

struct Search {
    method: str;
    parts: []String;
    values: Vector<String>;
    // Methods of routes that only differ in the method.
    allowed: Vector<String>;
}

function missing(): Response { return Response.text(404, "there is nothing at this address\n"); }

function choose(step: &Step, search: &mut Search): usize | null {
    for (const wanted of [search.method, search.method == "HEAD" ? "GET" : ""]) {
        for (const (method, entry) of &step.routes) { if (method == *wanted) { return *entry; } }
    }
    for (const (method, _) of &step.routes) {
        if (!search.allowed.contains(method)) { search.allowed.push(method.clone()); }
    }
    return null;
}

export struct Route<T> {
    value: &T;
    parameters: Parameters;
}

// The parts of a path that the names of a pattern stand for.
export struct Parameters {
    private names: Vector<String>;
    private values: Vector<String>;

    // The decoded part for a name. It can contain any character, also a
    // slash, so check it before it becomes a file name.
    @caller
    function get(self: &Parameters, name: str): str {
        for (const i of 0..self.names.length) { if (self.names[i] == name) { return self.values[i].asStr(); } }
        panic(`the route has no part named '${name}'`);
    }
}

// A response that sends the browser to another address. The status is 303,
// so the browser continues with GET.
export function redirect(target: str): Response {
    let response = Response.new(303);
    response.headers.set("Location", target);
    return response;
}

export function html(status: u16, content: str): Response {
    let response = Response.text(status, content);
    response.headers.set("Content-Type", "text/html; charset=utf-8");
    return response;
}

// Text that shows as it is in HTML, also inside of quoted attributes.
export function escapeHtml(text: str): String {
    let out = String.withCapacity(text.length + text.length / 8);
    let start: usize = 0;
    for (const i of 0..text.length) {
        const replacement = match (text[i]) {
            '&' => "&amp;",
            '<' => "&lt;",
            '>' => "&gt;",
            '"' => "&quot;",
            '\'' => "&#39;",
            _ => "",
        };
        if (replacement.length == 0) { continue; }
        out.push(text[start..i]);
        out.push(replacement);
        start = i + 1;
    }
    out.push(text[start..]);
    return out;
}

// Forms

function mediaType(header: str): str {
    return header[..header.indexOf(";") ?? header.length].trim();
}

// The fields of a form that a browser sent without files.
export function readForm(request: &Request): Vector<(String, String)> | null {
    if (!mediaType(request.headers.get("Content-Type") ?? "").equalsIgnoreCase("application/x-www-form-urlencoded")) { return null; }
    const text = String.fromUtf8(&request.body)?;
    const uri = Uri { scheme: null, user: null, host: null, port: null, path: "", query: text.asStr(), fragment: null };
    return uri.parameters();
}

// One field of a form with files.
export struct FormPart implements Clone {
    name: String;
    // The name that the browser gave for a file. Never use it as a path.
    fileName: String | null;
    contentType: String | null;
    bytes: Vector<u8>;
}

// A parameter such as `boundary=x` or `name="a b"` of a header.
function parameter(header: str, name: str): String | null {
    let rest = header[(header.indexOf(";")?)..];
    while (true) {
        rest = rest.trimStart();
        if (!rest.startsWith(";")) { return null; }
        rest = rest[1..].trimStart();
        const equals = rest.indexOf("=")?;
        const key = rest[..equals].trim();
        rest = rest[equals + 1..];
        let value = String.new();
        if (rest.startsWith("\"")) {
            let end: usize = 1;
            while (end < rest.length && rest[end] != '"') { end += rest[end] == '\\' && end + 1 < rest.length && rest[end + 1] == '"' ? 2 : 1; }
            if (end >= rest.length) { return null; }
            // Browsers write a quote as %22, others with a backslash.
            value = rest[1..end].replace("\\\"", "\"").replace("%22", "\"");
            rest = rest[end + 1..];
        } else {
            const end = rest.indexOf(";") ?? rest.length;
            value = String.from(rest[..end].trim());
            rest = rest[end..];
        }
        if (key.equalsIgnoreCase(name)) { return value; }
    }
}

// The fields and files of a form with `enctype="multipart/form-data"`, or
// null when the body is something else or damaged.
export function readMultipart(request: &Request): Vector<FormPart> | null {
    const type = request.headers.get("Content-Type")?;
    if (!mediaType(type).equalsIgnoreCase("multipart/form-data")) { return null; }
    const boundary = parameter(type, "boundary")?;
    if (boundary.length == 0 || boundary.length > 70) { return null; }
    const (first, border) = (`--${boundary}`, `\r\n--${boundary}`);
    let rest = request.body.asSlice();
    if (!rest.startsWith(first.bytes())) {
        const at = findBytes(rest, border.bytes());
        if (at == rest.length) { return null; }
        rest = rest[at + 2..];
    }
    rest = rest[first.length..];
    let parts = Vector<FormPart>.new();
    while (!rest.startsWith("--".bytes())) {
        if (!rest.startsWith("\r\n".bytes())) { return null; }
        rest = rest[2..];
        const headEnd = findBytes(rest, "\r\n\r\n".bytes());
        if (headEnd == rest.length || headEnd > 16384) { return null; }
        const head = String.fromUtf8(rest[..headEnd])?;
        rest = rest[headEnd + 4..];
        const end = findBytes(rest, border.bytes());
        if (end == rest.length) { return null; }
        let part = FormPart { name: String.new(), fileName: null, contentType: null, bytes: Vector.from(rest[..end]) };
        rest = rest[end + border.length..];
        let isNamed = false;
        for (const line of head.split("\r\n")) {
            const (name, value) = line.splitOnce(":")?;
            if (name.equalsIgnoreCase("Content-Type")) { part.contentType = Some(value.trim().toString()); }
            if (!name.equalsIgnoreCase("Content-Disposition") || !mediaType(value).equalsIgnoreCase("form-data")) { continue; }
            part.name = parameter(value, "name")?;
            part.fileName = parameter(value, "filename");
            isNamed = true;
        }
        if (!isNamed) { return null; }
        parts.push(part);
    }
    return parts;
}

// Cookies

// The value of a cookie that the browser sent.
export function readCookie(request: &Request, name: str): str | null {
    for (const pair of (request.headers.get("Cookie") ?? "").split(";")) {
        const (key, value) = pair.splitOnce("=") ?? ("", "");
        if (key.trim() == name) { return value.trim(); }
    }
    return null;
}

export enum SameSite { Strict, Lax, None }

// A cookie for the browser. A new one is safe for a session: scripts cannot
// read it, and it only travels over encrypted connections, or to localhost.
export struct Cookie implements Clone {
    name: String;
    value: String;
    path: String;
    // Without a limit, the cookie ends with the browser.
    maxAge: Duration | null;
    secure: bool;
    httpOnly: bool;
    sameSite: SameSite;

    function new(name: str, value: str): Cookie {
        return Cookie {
            name: String.from(name), value: String.from(value), path: String.from("/"), maxAge: null, secure: true, httpOnly: true, sameSite: SameSite.Lax,
        };
    }

    // Add the cookie to a response. Panics when a part has characters that
    // cookies cannot have. Encode free text, for example with `std/uri`.
    @caller
    function set(self: &Cookie, response: &mut Response): void {
        const isClean = self.name.length > 0 && !self.name.contains("=") && isPlain(&self.name) && isPlain(&self.value) && isPlain(&self.path);
        if (!isClean) { panic(`the cookie '${self.name}' has characters that are not allowed`); }
        let text = `${self.name}=${self.value}; Path=${self.path}`;
        if (self.maxAge != null) { text.push(`; Max-Age=${self.maxAge!.milliseconds() / 1000}`); }
        if (self.secure) { text.push("; Secure"); }
        if (self.httpOnly) { text.push("; HttpOnly"); }
        text.push(match (self.sameSite) { Strict => "; SameSite=Strict", Lax => "; SameSite=Lax", None => "; SameSite=None" });
        response.headers.add("Set-Cookie", &text);
    }

    // Tell the browser to forget the cookie.
    @caller
    function remove(self: &Cookie, response: &mut Response): void {
        let gone = self.clone();
        gone.value.clear();
        gone.maxAge = Duration.fromSeconds(0);
        gone.set(response);
    }
}

function isPlain(text: str): bool {
    return text.bytes().every((byte) => *byte > 32 && *byte < 127 && *byte != ';' && *byte != ',' && *byte != '"' && *byte != '\\');
}

// Files

// The type of a file by the end of its name.
export function contentType(path: str): str {
    return match (paths.extension(path).toLowerAscii().asStr()) {
        "html" | "htm" => "text/html; charset=utf-8",
        "css" => "text/css; charset=utf-8",
        "js" | "mjs" => "text/javascript; charset=utf-8",
        "json" | "map" => "application/json",
        "txt" | "md" => "text/plain; charset=utf-8",
        "csv" => "text/csv; charset=utf-8",
        "xml" => "application/xml",
        "svg" => "image/svg+xml",
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "avif" => "image/avif",
        "ico" => "image/x-icon",
        "woff2" => "font/woff2",
        "woff" => "font/woff",
        "ttf" => "font/ttf",
        "mp3" => "audio/mpeg",
        "wav" => "audio/wav",
        "mp4" => "video/mp4",
        "webm" => "video/webm",
        "pdf" => "application/pdf",
        "wasm" => "application/wasm",
        "zip" => "application/zip",
        "gz" => "application/gzip",
        _ => "application/octet-stream",
    };
}

// Whether a path from outside names a file below a directory on all systems.
// Hidden files stay hidden.
function isInside(path: str): bool {
    if (path.length > 2048) { return false; }
    for (const part of path.split("/")) {
        const isOdd = part.length == 0 || part.startsWith(".") || part.endsWith(".") || part.endsWith(" ");
        if (isOdd || part.bytes().some((byte) => *byte < 32 || *byte == '\\' || *byte == ':')) { return false; }
        // Devices on Windows, with every ending.
        const stem = part[..part.indexOf(".") ?? part.length].trimEnd().toLowerAscii();
        const isPort = stem.length == 4 && (stem.startsWith("com") || stem.startsWith("lpt"));
        if (isPort || ["con", "prn", "aux", "nul", "conin$", "conout$"].contains(&stem.asStr())) { return false; }
    }
    return true;
}

// Answer with a file below `root`. The path is relative and decoded, such as
// the rest of a route. Directories answer with their "index.html". Everything
// that is missing, hidden, or outside of `root` gets a 404. Browsers can ask
// for a part of the file and whether it changed.
export function fileResponse(request: &Request, root: str, path: str): Response {
    if (request.method != "GET" && request.method != "HEAD") {
        let response = Response.text(405, "this address does not support the method\n");
        response.headers.set("Allow", "GET, HEAD");
        return response;
    }
    return match (sendFile(request, root, path)) {
        Ok(response) => response,
        Err(error) => match (error) {
            NotFound | InvalidInput | InvalidData => missing(),
            PermissionDenied | NotDirectory | IsDirectory => missing(),
            _ => Response.text(500, "the file could not be read\n"),
        },
    };
}

function sendFile(request: &Request, root: str, path: str): Result<Response, IoError> {
    const name = path.endsWith("/") ? path[..path.length - 1] : path;
    if (name.length > 0 && !isInside(name)) { return Ok(missing()); }
    const base = canonicalPath(root)?;
    let full = canonicalPath(&paths.join(&base, name.length == 0 ? "." : name))?;
    let info = metadata(&full)?;
    if (info.kind == FileKind.Directory) {
        full = canonicalPath(&paths.join(&full, "index.html"))?;
        info = metadata(&full)?;
    }
    // Links can lead out of the directory.
    const inner = full.stripPrefix(&base);
    const isBelow = inner != null && (base.endsWith("/") || base.endsWith("\\") || inner!.startsWith("/") || inner!.startsWith("\\"));
    if (!isBelow || info.kind != FileKind.File) { return Ok(missing()); }

    const tag = `"${info.modified}-${info.size}"`;
    let response = Response.new(200);
    response.headers.set("ETag", &tag);
    response.headers.set("Last-Modified", &DateTime.fromUnix(info.modified).toHttp());
    response.headers.set("Accept-Ranges", "bytes");
    const known = request.headers.get("If-None-Match");
    if (known != null && known!.split(",").some((item) => item.trim() == "*" || (item.trim().stripPrefix("W/") ?? item.trim()) == tag)) {
        response.status = 304;
        return Ok(response);
    }
    response.headers.set("Content-Type", contentType(&full));
    response.headers.set("X-Content-Type-Options", "nosniff");
    let (start, end) = (0 as u64, info.size);
    const wanted = request.headers.get("Range");
    // A part only makes sense when the browser has the same version.
    const isCurrent = (request.headers.get("If-Range") ?? tag.asStr()) == tag;
    if (wanted != null && isCurrent) {
        match (parseRange(wanted!, info.size)) {
            All => {},
            Part(from, to) => {
                (start, end) = (from, to);
                response.status = 206;
                response.headers.set("Content-Range", `bytes ${from}-${to - 1}/${info.size}`);
            },
            Nothing => {
                response.status = 416;
                response.headers.set("Content-Range", `bytes */${info.size}`);
                return Ok(response);
            },
        }
    }
    let file = File.open(&full)?;
    if (start > 0) { const _ = file.seek(start as i64, SeekFrom.Start)?; }
    const count = (end - start) as usize;
    if (count > 1048576) {
        // Large files stay out of the memory.
        const headers = response.headers;
        response = Response.stream(response.status, sendRest(file, count));
        for (const (name, value) of headers.iterate()) { response.headers.add(name, value); }
        response.headers.set("Content-Length", `${count}`);
        return Ok(response);
    }
    response.body.reserve(count);
    while (response.body.length < count) {
        if (file.read(count - response.body.length, &mut response.body)? == 0) { return Err(IoError.InvalidData); }
    }
    return Ok(response);
}

// A request that uploads a file, for `Client` and `AsyncClient` in `std/http`.
// The file stays out of the memory:
//
//     client.send(url, fileRequest("PUT", "/backup.zip", "backup.zip")?)?;
export function fileRequest(method: str, target: str, path: str): Result<Request, IoError> {
    const info = metadata(path)?;
    if (info.kind != FileKind.File) { return Err(IoError.InvalidInput); }
    let request = Request.stream(method, target, sendRest(File.open(path)?, info.size as usize));
    request.headers.set("Content-Type", contentType(path));
    request.headers.set("Content-Length", `${info.size}`);
    return Ok(request);
}

// Reads the next bytes of a file, part by part.
function sendRest(file: File, count: usize): (move () => Future<BodyPart>) & ThreadSafe {
    let (file, rest) = (file, count);
    return move () => {
        const part = readPart(&mut file, rest);
        rest -= match (&part) { Ok(bytes) => match (bytes) { Some(bytes) => bytes.length, None => 0 }, Err(_) => 0 };
        return finished(part);
    };
}

function readPart(file: &mut File, rest: usize): BodyPart {
    if (rest == 0) { return Ok(None); }
    let bytes = Vector<u8>.new();
    // The file got shorter in the meantime.
    if (file.read(rest.min(65536), &mut bytes)? == 0) { return Err(IoError.InvalidData); }
    return Ok(Some(bytes));
}

async function finished(part: BodyPart): BodyPart {
    return part;
}

// The text of an event for a page that listens with `EventSource`. Send a
// response with the content type "text/event-stream" from `Response.stream`,
// and one such text as each part. Without a name, the page gets a "message".
export function serverEvent(name: str, data: str): String {
    let out = String.new();
    // Line breaks in a name could forge other events.
    const isClean = !name.contains("\n") && !name.contains("\r");
    if (!name.isEmpty() && isClean) { out.push(`event: ${name}\n`); }
    for (const line of data.replace("\r\n", "\n").replace("\r", "\n").split("\n")) { out.push(`data: ${line}\n`); }
    out.push("\n");
    return out;
}

enum Extent { All, Part(from: u64, to: u64), Nothing }

// Several parts at once are allowed to get the whole file as an answer.
function parseRange(header: str, size: u64): Extent {
    const range = header.stripPrefix("bytes=");
    if (range == null || range!.contains(",")) { return Extent.All; }
    const (from, to) = range!.trim().splitOnce("-") ?? ("", "");
    if (from.length == 0) {
        const count = to.parseU64();
        if (count == null) { return Extent.All; }
        return count! == 0 || size == 0 ? Extent.Nothing : Extent.Part(size - count!.min(size), size);
    }
    const start = from.parseU64();
    const last = to.length == 0 ? Some(maxValue<u64>()) : to.parseU64();
    if (start == null || last == null || last! < start!) { return Extent.All; }
    if (start! >= size) { return Extent.Nothing; }
    return Extent.Part(start!, last!.min(size - 1) + 1);
}
