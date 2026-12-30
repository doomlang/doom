// HTTP/1.1 messages, a client, and a server. Connections are not encrypted,
// so use a proxy for HTTPS.
import { AsyncListener, AsyncStream, spawn } from "./async.dm";
import { Rc } from "./box.dm";
import { TcpStream } from "./net.dm";
import { IoError } from "./os.dm";
import { SliceIterator } from "./core/iterators.dm";
import { Uri } from "./uri.dm";

// Larger heads are rejected.
const HEAD_LIMIT: usize = 65536;
export const BODY_LIMIT: usize = 67108864;

export struct Headers implements Clone {
    private items: Vector<(String, String)>;

    function new(): Headers {
        return Headers { items: Vector.new() };
    }

    // The first value of a header. Upper and lower case are the same.
    function get(self: &Headers, name: str): str | null {
        for (const item of &self.items) {
            if (sameName(&item.0, name)) { return Some(item.1.asStr()); }
        }
        return null;
    }

    // Add a header next to those with the same name.
    function add(self: &mut Headers, name: str, value: str): void {
        self.items.push((String.from(name), String.from(value)));
    }

    function set(self: &mut Headers, name: str, value: str): void {
        let at: usize = 0;
        while (at < self.items.length) {
            if (sameName(&self.items[at].0, name)) { self.items.removeAt(at); } else { at += 1; }
        }
        self.add(name, value);
    }

    function iterate(self: &Headers): SliceIterator<(String, String)> {
        return self.items.iterate();
    }

    // Append the lines of the headers. Line breaks inside of values could
    // forge other headers, so they are errors.
    private function write(self: &Headers, out: &mut String): Result<void, IoError> {
        for (const item of &self.items) {
            if (!isName(&item.0) || !isValue(&item.1)) { return Err(IoError.InvalidInput); }
            out.push(`${item.0}: ${item.1}\r\n`);
        }
        return Ok();
    }
}

function sameName(left: str, right: str): bool {
    return left.length == right.length && left.toLowerAscii() == right.toLowerAscii();
}

function isName(text: str): bool {
    for (const byte of text.bytes()) {
        const isLetter = *byte >= 'a' && *byte <= 'z' || *byte >= 'A' && *byte <= 'Z' || *byte >= '0' && *byte <= '9';
        if (!isLetter && !"!#$%&'*+-.^_`|~".bytes().contains(byte)) { return false; }
    }
    return text.length > 0;
}

function isValue(text: str): bool {
    return text.bytes().every((byte) => *byte >= 32 && *byte != 127 || *byte == '\t');
}

export struct Request {
    method: String;
    // Path and query, such as "/search?q=doom".
    target: String;
    headers: Headers;
    body: Vector<u8>;

    function new(method: str, target: str): Request {
        return Request { method: String.from(method), target: String.from(target), headers: Headers.new(), body: Vector.new() };
    }

    function encode(self: &Request): Result<Vector<u8>, IoError> {
        const clean = isName(&self.method) && self.target.length > 0 && self.target.bytes().every((byte) => *byte > 32 && *byte != 127);
        if (!clean) { return Err(IoError.InvalidInput); }
        return encode(`${self.method} ${self.target} HTTP/1.1\r\n`, &self.headers, &self.body, true);
    }
}

export struct Response {
    status: u16;
    headers: Headers;
    body: Vector<u8>;

    function new(status: u16): Response {
        return Response { status: status, headers: Headers.new(), body: Vector.new() };
    }

    function text(status: u16, content: str): Response {
        let response = Response.new(status);
        response.headers.set("Content-Type", "text/plain; charset=utf-8");
        response.body.append(content.bytes());
        return response;
    }

    // The body as text, or null when it is not valid UTF-8.
    function asText(self: &Response): String | null {
        return String.fromUtf8(&self.body);
    }

    function encode(self: &Response): Result<Vector<u8>, IoError> {
        const hasBody = self.status >= 200 && self.status != 204 && self.status != 304;
        return encode(`HTTP/1.1 ${self.status} ${reason(self.status)}\r\n`, &self.headers, &self.body, hasBody);
    }
}

// The usual phrase of a status code.
export function reason(status: u16): str {
    return match (status) {
        100 => "Continue",
        101 => "Switching Protocols",
        200 => "OK",
        201 => "Created",
        202 => "Accepted",
        204 => "No Content",
        206 => "Partial Content",
        301 => "Moved Permanently",
        302 => "Found",
        303 => "See Other",
        304 => "Not Modified",
        307 => "Temporary Redirect",
        308 => "Permanent Redirect",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        405 => "Method Not Allowed",
        408 => "Request Timeout",
        409 => "Conflict",
        413 => "Content Too Large",
        429 => "Too Many Requests",
        500 => "Internal Server Error",
        501 => "Not Implemented",
        502 => "Bad Gateway",
        503 => "Service Unavailable",
        504 => "Gateway Timeout",
        _ => "Status",
    };
}

function encode(start: String, headers: &Headers, body: []u8, hasBody: bool): Result<Vector<u8>, IoError> {
    let out = start;
    headers.write(&mut out)?;
    if (hasBody && headers.get("Content-Length") == null) { out.push(`Content-Length: ${body.length}\r\n`); }
    out.push("\r\n");
    let bytes = Vector<u8>.from(out.bytes());
    if (hasBody) { bytes.append(body); }
    return Ok(bytes);
}

struct Message {
    start: String;
    headers: Headers;
    body: Vector<u8>;
}

enum Framing { Length(count: usize), Chunked, UntilClosed }

// Collects received bytes and cuts them into messages.
struct Reader {
    buffer: Vector<u8>;
    // Bytes of the buffer that belong to the finished parts of a message.
    used: usize;
    message: Message | null;
    framing: Framing;
    limit: usize;

    function new(limit: usize): Reader {
        return Reader { buffer: Vector.new(), used: 0, message: null, framing: Framing.Chunked, limit: limit };
    }

    // The next complete message, or null when more bytes are needed. Without
    // a length, the body of a response lasts until the connection closes.
    function next(self: &mut Reader, isResponse: bool, noBody: bool, closed: bool): Result<Message | null, IoError> {
        if (self.message.isNone() && !self.head(isResponse, noBody)?) {
            return self.buffer.length > HEAD_LIMIT ? Err(IoError.InvalidData) : Ok(None);
        }
        const finished = match (&self.framing) {
            Length(count) => self.fixed(*count),
            Chunked => self.chunks()?,
            UntilClosed => {
                const rest = self.buffer.length - self.used;
                self.take(rest);
                closed
            },
        };
        if (self.message!.body.length > self.limit) { return Err(IoError.InvalidData); }
        if (!finished) { return Ok(None); }
        self.buffer.removeRange(0, self.used);
        self.used = 0;
        return Ok(self.message.take());
    }

    private function head(self: &mut Reader, isResponse: bool, noBody: bool): Result<bool, IoError> {
        const end = find(&self.buffer, "\r\n\r\n".bytes(), 0);
        if (end == null) { return Ok(false); }
        if (end > HEAD_LIMIT) { return Err(IoError.InvalidData); }
        const text = String.fromUtf8(self.buffer[..end]);
        if (text == null) { return Err(IoError.InvalidData); }
        let lines = text.split("\r\n");
        const start = String.from(lines.next() ?? "");
        let headers = Headers.new();
        for (const line of &mut lines) {
            const colon = line.indexOf(":");
            if (colon == null || !isName(line[..colon])) { return Err(IoError.InvalidData); }
            const value = line[colon + 1..].trim();
            if (!isValue(value)) { return Err(IoError.InvalidData); }
            headers.add(line[..colon], value);
        }
        self.framing = framing(&headers, isResponse, noBody)?;
        match (&self.framing) {
            Length(count) => { if (*count > self.limit) { return Err(IoError.InvalidData); } },
            _ => {},
        }
        self.message = Some(Message { start: start, headers: headers, body: Vector.new() });
        self.used = end + 4;
        return Ok(true);
    }

    // Move received bytes into the body.
    private function take(self: &mut Reader, count: usize): void {
        self.message!.body.append(self.buffer[self.used..self.used + count]);
        self.used += count;
    }

    private function fixed(self: &mut Reader, count: usize): bool {
        const missing = count - self.message!.body.length;
        const ready = missing.min(self.buffer.length - self.used);
        self.take(ready);
        return ready == missing;
    }

    // Read complete chunks: a length in hexadecimal digits, a line break, the
    // bytes, and another line break. An empty chunk ends the body.
    private function chunks(self: &mut Reader): Result<bool, IoError> {
        while (true) {
            const line = find(&self.buffer, "\r\n".bytes(), self.used);
            if (line == null) { return self.buffer.length - self.used > 1024 ? Err(IoError.InvalidData) : Ok(false); }
            const text = String.fromUtf8(self.buffer[self.used..line]) ?? String.new();
            const digits = text[..text.indexOf(";") ?? text.length].trim();
            const size = digits.length > 8 ? null : digits.parseU64Base(16);
            if (size == null) { return Err(IoError.InvalidData); }
            const count = size as usize;
            if (count > self.limit - self.message!.body.length.min(self.limit)) { return Err(IoError.InvalidData); }
            if (count == 0) { return self.trailer(line); }
            const start = line + 2;
            if (self.buffer.length < start + count + 2) { return Ok(false); }
            if (self.buffer[start + count..start + count + 2] != "\r\n".bytes()) { return Err(IoError.InvalidData); }
            self.used = start;
            self.take(count);
            self.used += 2;
            // Drop consumed chunks, so long bodies do not stay in memory twice.
            self.buffer.removeRange(0, self.used);
            self.used = 0;
        }
    }

    // Skip the headers after the last chunk.
    private function trailer(self: &mut Reader, line: usize): Result<bool, IoError> {
        const end = find(&self.buffer, "\r\n\r\n".bytes(), line);
        if (end == null) { return self.buffer.length - line > HEAD_LIMIT ? Err(IoError.InvalidData) : Ok(false); }
        self.used = end + 4;
        return Ok(true);
    }
}

function find(bytes: []u8, wanted: []u8, start: usize): usize | null {
    if (bytes.length < wanted.length) { return null; }
    for (const i of start..bytes.length - wanted.length + 1) {
        if (bytes[i] == wanted[0] && bytes[i..i + wanted.length] == wanted) { return i; }
    }
    return null;
}

// How long the body is. Contradictions are how requests get smuggled past
// proxies, so they are errors.
function framing(headers: &Headers, isResponse: bool, noBody: bool): Result<Framing, IoError> {
    let length: usize | null = null;
    let chunked = false;
    for (const item of headers.iterate()) {
        if (sameName(&item.0, "Transfer-Encoding")) {
            if (chunked || !sameName(&item.1, "chunked")) { return Err(IoError.InvalidData); }
            chunked = true;
        }
        if (sameName(&item.0, "Content-Length")) {
            const isNumber = item.1.length > 0 && item.1.bytes().every((byte) => *byte >= '0' && *byte <= '9');
            const count = isNumber ? item.1.parseU64() : null;
            if (count == null || length != null && length! as u64 != count) { return Err(IoError.InvalidData); }
            length = count as usize;
        }
    }
    if (chunked && length != null) { return Err(IoError.InvalidData); }
    if (noBody) { return Ok(Framing.Length(0)); }
    if (chunked) { return Ok(Framing.Chunked); }
    if (length != null) { return Ok(Framing.Length(length!)); }
    return Ok(isResponse ? Framing.UntilClosed : Framing.Length(0));
}

function parseRequest(message: Message): Request | null {
    const parts = message.start.split(" ").collect();
    if (parts.length != 3 || !isName(parts[0]) || !parts[2].startsWith("HTTP/1.")) { return null; }
    return Request {
        method: String.from(parts[0]),
        target: String.from(parts[1]),
        headers: message.headers.clone(),
        body: message.body.clone(),
    };
}

function parseStatus(start: str): u16 | null {
    if (!start.startsWith("HTTP/1.") || start.length < 12) { return null; }
    const status = start[9..12].parseU64();
    return status == null ? null : Some(status as u16);
}

// Send a request to the server of a URL and wait for the response.
export function send(url: str, request: Request): Result<Response, IoError> {
    const uri = Uri.parse(url);
    if (uri == null || uri.scheme != "http") { return Err(IoError.InvalidInput); }
    const (host, port) = (uri.host ?? "", uri.port ?? 80);
    if (host.isEmpty()) { return Err(IoError.InvalidInput); }
    let own = request;
    if (own.headers.get("Host") == null) { own.headers.set("Host", port == 80 ? host.toString() : `${host}:${port}`); }
    own.headers.set("Connection", "close");
    let stream = TcpStream.connect(host.stripPrefix("[").map((inner) => inner.trimEnd().stripSuffix("]") ?? inner) ?? host, port)?;
    stream.write(&own.encode()?)?;
    let reader = Reader.new(BODY_LIMIT);
    let closed = false;
    while (true) {
        const isHead = own.method == "HEAD";
        const message = reader.next(true, isHead, closed)?;
        if (message != null) {
            const status = parseStatus(&message.start);
            if (status == null) { return Err(IoError.InvalidData); }
            // Interim responses come before the real one.
            if (status >= 200) { return Ok(Response { status: status, headers: message.headers.clone(), body: message.body.clone() }); }
            continue;
        }
        if (closed) { return Err(IoError.ConnectionReset); }
        closed = stream.read(16384, &mut reader.buffer)? == 0;
    }
}

export function get(url: str): Result<Response, IoError> {
    return send(url, Request.new("GET", target(url)));
}

export function post(url: str, contentType: str, body: []u8): Result<Response, IoError> {
    let request = Request.new("POST", target(url));
    request.headers.set("Content-Type", contentType);
    request.body.append(body);
    return send(url, request);
}

// The path and query of a URL.
function target(url: str): str {
    const rest = url.stripPrefix("http://") ?? url;
    const end = rest.indexOf("#") ?? rest.length;
    const slash = rest[..end].indexOf("/");
    return slash == null ? "/" : rest[slash..end];
}

type Handler = move (Request) => Response;

// Answer requests until accepting connections fails. Every connection has its
// own task, and `handle` runs on the thread of the executor.
export async function serve(listener: AsyncListener, handle: move (Request) => Response): Result<void, IoError> {
    const shared: Rc<Handler> = Rc.new(handle);
    while (true) {
        const accepted = await listener.accept();
        await spawn(connection(accepted?, shared.share()));
    }
}

async function connection(stream: AsyncStream, handle: Rc<Handler>): void {
    let own = stream;
    let reader = Reader.new(BODY_LIMIT);
    let closed = false;
    while (true) {
        const next = reader.next(false, false, closed);
        const message = match (next) {
            Ok(message) => message,
            Err(_) => {
                const _ = await own.write(&Response.text(400, "bad request").encode()!);
                return;
            },
        };
        if (message == null) {
            if (closed) { return; }
            const count = await own.read(16384, &mut reader.buffer);
            closed = (count.ok() ?? 0) == 0;
            continue;
        }
        const isOld = message.start.endsWith("HTTP/1.0");
        const request = parseRequest(message!);
        if (request == null) {
            const _ = await own.write(&Response.text(400, "bad request").encode()!);
            return;
        }
        const isHead = request.method == "HEAD";
        const keep = !isOld && !sameName(request.headers.get("Connection") ?? "", "close");
        let response = (handle.get())(request!);
        if (!keep) { response.headers.set("Connection", "close"); }
        if (isHead) {
            response.headers.set("Content-Length", `${response.body.length}`);
            response.body.clear();
        }
        const bytes = response.encode();
        const sent = await own.write(&(bytes.ok() ?? Response.text(500, "invalid response").encode()!));
        if (sent.isErr() || !keep) { return; }
    }
}
