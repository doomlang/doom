// Messages, a client, and a server for HTTP/1.1 and HTTP/2, with encryption
// on the systems that `std/tls` supports.
import { AsyncListener, AsyncStream, run, Signal, sleep, spawn, timeout } from "./async.dm";
import { Cell, Rc } from "./box.dm";
import { gunzip } from "./compress.dm";
import { FutureContext, Waker } from "./core/future.dm";
import { Http2 } from "./http2.dm";
import { FromJson, Json, ToJson } from "./json.dm";
import { TcpStream } from "./net.dm";
import { IoError } from "./os.dm";
import { maxValue } from "./core/intrinsics.dm";
import { findBytes } from "./core/text.dm";
import { drop, replace } from "./memory.dm";
import { interrupted } from "./process.dm";
import { Arc, Mutex } from "./sync.dm";
import { DateTime, Duration, unixNanoseconds } from "./time.dm";
import { AsyncTlsStream, TlsOptions, TlsServer, TlsStream } from "./tls.dm";
import { resolveUri, Uri } from "./uri.dm";

extern "C" {
    function doom_rt_time(monotonic: bool): i64;
}

// Larger heads are rejected.
const HEAD_LIMIT: usize = 65536;
export const BODY_LIMIT: usize = 67108864;

// The code of a stream that the other side did not begin to handle.
const REFUSED_STREAM: u32 = 7;

// Headers for one server, which others do not get after a redirect.
const PRIVATE: [str; 4] = ["Authorization", "Cookie", "Proxy-Authorization", "Host"];

// The next part of a body, or null at its end.
export type BodyPart = Result<Vector<u8> | null, IoError>;

type NextPart = (move () => Future<BodyPart>) & ThreadSafe;

// Copies of a response share it, and the one that is sent takes it.
struct Source implements Clone {
    next: Arc<Mutex<NextPart | null>>;

    function clone(self: &Source): Source {
        return Source { next: self.next.share() };
    }
}

type Takeover = (move once (Upgraded) => Future<void>) & ThreadSafe;

// The same for a function that takes over the connection.
struct Successor implements Clone {
    run: Arc<Mutex<Takeover | null>>;

    function clone(self: &Successor): Successor {
        return Successor { run: self.run.share() };
    }
}

// Where the name and the value of a header are in the text.
struct HeaderPlace {
    name: u32;
    nameEnd: u32;
    value: u32;
    valueEnd: u32;
}

export struct Headers implements Clone {
    // One text with all names and values.
    private text: String;
    private items: Vector<HeaderPlace>;
    // What `Response.stream` sends after the headers. It is here because
    // programs can build a `Response` from its fields.
    private source: Source | null;
    // What `Response.upgrade` runs, for the same reason.
    private successor: Successor | null;

    function new(): Headers {
        return Headers { text: String.new(), items: Vector.new(), source: null, successor: null };
    }

    // The first value of a header. Upper and lower case are the same.
    function get(self: &Headers, name: str): str | null {
        for (const item of &self.items) {
            if (sameName(self.text[item.name as usize..item.nameEnd as usize], name)) { return Some(self.valueOf(item)); }
        }
        return null;
    }

    private function valueOf(self: &Headers, item: &HeaderPlace): str {
        return self.text[item.value as usize..item.valueEnd as usize];
    }

    // Add a header next to those with the same name.
    function add(self: &mut Headers, name: str, value: str): void {
        const start = self.text.length;
        self.text.push(name);
        self.text.push(value);
        const middle = (start + name.length) as u32;
        self.items.push(HeaderPlace { name: start as u32, nameEnd: middle, value: middle, valueEnd: self.text.length as u32 });
    }

    // Replace all headers with a name by one.
    function set(self: &mut Headers, name: str, value: str): void {
        self.remove(name);
        self.add(name, value);
    }

    function remove(self: &mut Headers, name: str): void {
        let at: usize = 0;
        while (at < self.items.length) {
            const item = &self.items[at];
            if (sameName(self.text[item.name as usize..item.nameEnd as usize], name)) { self.items.removeAt(at); } else { at += 1; }
        }
    }

    // Iterate over names and values.
    function iterate(self: &Headers): HeaderIterator {
        return HeaderIterator { headers: self, at: 0 };
    }

    // Whether names and values have no characters that could forge others.
    function isValid(self: &Headers): bool {
        return self.iterate().every((header) => isName(header.0) && isValue(header.1));
    }

    // Append the lines of the headers. Line breaks inside of values could
    // forge other headers, so they are errors.
    private function write(self: &Headers, out: &mut Vector<u8>): Result<void, IoError> {
        for (const (name, value) of self.iterate()) {
            if (!isName(name) || !isValue(value)) { return Err(IoError.InvalidInput); }
            out.append(name.bytes());
            out.append(": ".bytes());
            out.append(value.bytes());
            out.append("\r\n".bytes());
        }
        return Ok();
    }
}

export struct HeaderIterator implements Iterator<(str, str)> {
    private headers: &Headers;
    private at: usize;

    function next(self: &mut HeaderIterator): (str, str) | null {
        if (self.at == self.headers.items.length) { return null; }
        const item = &self.headers.items[self.at];
        self.at += 1;
        return Some((self.headers.text[item.name as usize..item.nameEnd as usize], self.headers.valueOf(item)));
    }
}

function sameName(left: str, right: str): bool {
    return left.length == right.length && left.equalsIgnoreCase(right);
}

function isNameByte(byte: u8): bool {
    return match (byte) {
        'a'..='z' | 'A'..='Z' | '0'..='9' | '-' | '_' | '.' | '!' | '#' | '$' | '%' | '&' | '\'' | '*' | '+' | '^' | '`' | '|' | '~' => true,
        _ => false,
    };
}

function isName(text: str): bool {
    return text.length > 0 && text.bytes().every((byte) => isNameByte(*byte));
}

function isValue(text: str): bool {
    return text.bytes().every((byte) => *byte >= 32 && *byte != 127 || *byte == '\t');
}

export struct Request implements Clone {
    method: String;
    // Path and query, such as "/search?q=doom".
    target: String;
    headers: Headers;
    body: Vector<u8>;

    // Without a target, clients take the path and query of the address that
    // they send it to.
    function new(method: str, target: str = ""): Request {
        return Request { method: String.from(method), target: String.from(target), headers: Headers.new(), body: Vector.new() };
    }

    // A request whose body the client sends part by part, such as a large
    // upload. The function gives one part after the other, and null at the
    // end. Set the header "Content-Length" if you know it, because some
    // servers need it.
    //
    // This always uses HTTP/1.1. The body can be sent only once, so a redirect
    // that needs it again is the result. `fileRequest` in `std/web` sends a file.
    function stream(method: str, target: str, next: (move () => Future<BodyPart>) & ThreadSafe): Request {
        let request = Request.new(method, target);
        request.headers.source = Some(Source { next: Arc.new(Mutex.new(Some(next))) });
        return request;
    }

    // Whether the body comes from `stream`, so that `body` does not have it.
    function isStream(self: &Request): bool {
        return self.headers.source.isSome();
    }

    // The target without its query.
    function path(self: &Request): str {
        return self.target[..self.target.indexOf("?") ?? self.target.length];
    }

    // The decoded value of a parameter in the query.
    function query(self: &Request, name: str): String | null {
        const uri = Uri.parse(&self.target);
        if (uri == null) { return null; }
        for (const (key, value) of uri!.parameters().intoIterator()) { if (key == name) { return value; } }
        return null;
    }

    // Set the body to the JSON of a value.
    function setJson<T extends ToJson>(self: &mut Request, value: &T): void {
        self.headers.set("Content-Type", "application/json");
        self.body = Vector.from(value.toJson().toString().bytes());
    }

    // Read the body as JSON of a type.
    function decode<T extends FromJson>(self: &Request): Result<T, String> {
        return decodeBody(&self.body);
    }

    // The body as text, or null when it is not valid UTF-8.
    function asText(self: &Request): String | null {
        return String.fromUtf8(&self.body);
    }

    function encode(self: &Request): Result<Vector<u8>, IoError> {
        const clean = isName(&self.method) && isTarget(&self.target);
        if (!clean) { return Err(IoError.InvalidInput); }
        let out = Vector<u8>.withCapacity(256 + self.body.length);
        for (const part of [self.method.asStr(), " ", self.target.asStr(), " HTTP/1.1\r\n"]) { out.append(part.bytes()); }
        writeRest(&mut out, &self.headers, &self.body, true)?;
        return Ok(out);
    }
}

export struct Response implements Clone {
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

    // A page. Use `escapeHtml` of `std/web` for text from somewhere else.
    function html(status: u16, content: str): Response {
        let response = Response.text(status, content);
        response.headers.set("Content-Type", "text/html; charset=utf-8");
        return response;
    }

    // A response whose body the server sends part by part, such as a long
    // download or events that happen later. The function gives one part after
    // the other, and null at the end. After an error, the client notices that
    // the rest is missing. Set the header "Content-Length" if you know it.
    function stream(status: u16, next: (move () => Future<BodyPart>) & ThreadSafe): Response {
        let response = Response.new(status);
        response.headers.source = Some(Source { next: Arc.new(Mutex.new(Some(next))) });
        return response;
    }

    // Leave HTTP and give the connection to a function, as WebSockets do. The
    // response has the status 101, and its headers "Upgrade" and "Connection"
    // tell the client what comes next. Servers refuse this for HTTP/2.
    //
    // The function runs in place of the next request, and the connection
    // closes when it ends, unless the function passes it on.
    function upgrade(run: (move once (Upgraded) => Future<void>) & ThreadSafe): Response {
        let response = Response.new(101);
        response.headers.successor = Some(Successor { run: Arc.new(Mutex.new(Some(run))) });
        return response;
    }

    // Whether the body comes from `stream`, so that `body` does not have it.
    function isStream(self: &Response): bool {
        return self.headers.source.isSome();
    }

    // A response with the JSON of a value.
    function json<T extends ToJson>(status: u16, value: &T): Response {
        let response = Response.new(status);
        response.headers.set("Content-Type", "application/json");
        response.body.append(value.toJson().toString().bytes());
        return response;
    }

    // Read the body as JSON of a type.
    function decode<T extends FromJson>(self: &Response): Result<T, String> {
        return decodeBody(&self.body);
    }

    // The body as text, or null when it is not valid UTF-8.
    function asText(self: &Response): String | null {
        return String.fromUtf8(&self.body);
    }

    // The bytes of the response in HTTP/1.1. Fails for those from `stream`.
    function encode(self: &Response): Result<Vector<u8>, IoError> {
        if (self.isStream()) { return Err(IoError.InvalidInput); }
        let out = Vector<u8>.withCapacity(256 + self.body.length);
        self.write(&mut out)?;
        return Ok(out);
    }

    private function write(self: &Response, out: &mut Vector<u8>): Result<void, IoError> {
        const status = self.status;
        out.append("HTTP/1.1 ".bytes());
        for (const digit of [status / 100 % 10, status / 10 % 10, status % 10]) { out.push('0' + *digit as u8); }
        out.push(' ');
        out.append(reason(status).bytes());
        out.append("\r\n".bytes());
        return writeRest(out, &self.headers, &self.body, status >= 200 && status != 204 && status != 304);
    }
}

function decodeBody<T extends FromJson>(body: &Vector<u8>): Result<T, String> {
    const text = String.fromUtf8(body).okOr("the body is not valid text")?;
    return Json.parse(&text)?.decode<T>();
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

function writeRest(out: &mut Vector<u8>, headers: &Headers, body: []u8, hasBody: bool): Result<void, IoError> {
    headers.write(out)?;
    if (hasBody && headers.source.isNone() && headers.get("Content-Length") == null) {
        out.append("Content-Length: ".bytes());
        out.append(`${body.length}`.bytes());
        out.append("\r\n".bytes());
    }
    out.append("\r\n".bytes());
    if (hasBody) { out.append(body); }
    return Ok();
}

struct Message {
    // The first line is at the start of the text of the headers.
    startLength: usize;
    headers: Headers;
    body: Vector<u8>;

    function start(self: &Message): str {
        return self.headers.text[..self.startLength];
    }
}

enum Framing { Length(count: usize), Chunked, UntilClosed }

// Collects received bytes and cuts them into messages.
struct Reader {
    buffer: Vector<u8>;
    // Bytes of the buffer that belong to the finished parts of a message.
    used: usize;
    // Bytes without the end of a head.
    seen: usize;
    message: Message | null;
    framing: Framing;
    limit: usize;
    // Bytes of the body that somebody took out of the message already, and
    // those that are missing from the current chunk.
    passed: usize;
    left: usize;
    // For clients: whether bytes arrived, and whether the connection can be
    // used for another request.
    started: bool;
    reusable: bool;
    // For servers: the client waits for permission to send the body, and the
    // body was too large.
    expects: bool;
    isTooLarge: bool;
    // For clients: a response with the status 101 is the last one.
    awaitsUpgrade: bool;

    function new(limit: usize): Reader {
        return Reader { buffer: Vector.new(), used: 0, seen: 0, message: null, framing: Framing.Chunked, limit: limit, passed: 0, left: 0, started: false, reusable: false,
            expects: false, isTooLarge: false, awaitsUpgrade: false,
        };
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
        // Drop consumed bytes, so long bodies do not stay in memory twice.
        self.buffer.removeRange(0, self.used);
        self.used = 0;
        if (!finished) { return Ok(None); }
        return Ok(self.message.take());
    }

    private function head(self: &mut Reader, isResponse: bool, noBody: bool): Result<bool, IoError> {
        // The end can begin in the last bytes that were seen before.
        const end = find(&self.buffer, "\r\n\r\n".bytes(), self.seen.saturatingSub(3));
        if (end == null) {
            self.seen = self.buffer.length;
            return Ok(false);
        }
        self.seen = 0;
        if (end > HEAD_LIMIT) { return Err(IoError.InvalidData); }
        const text = String.fromUtf8(self.buffer[..end]).okOr(IoError.InvalidData)?;
        const startLength = text.indexOf("\r\n") ?? text.length;
        let items = Vector<HeaderPlace>.withCapacity(16);
        let at = startLength + 2;
        const bytes = text.bytes();
        while (at < end) {
            const name = at;
            while (at < end && isNameByte(bytes[at])) { at += 1; }
            if (at == name || at == end || bytes[at] != ':') { return Err(IoError.InvalidData); }
            const nameEnd = at;
            at += 1;
            while (at < end && (bytes[at] == ' ' || bytes[at] == '\t')) { at += 1; }
            const value = at;
            while (at < end && (bytes[at] >= 32 && bytes[at] != 127 || bytes[at] == '\t')) { at += 1; }
            if (at < end && (bytes[at] != '\r' || bytes[at + 1] != '\n')) { return Err(IoError.InvalidData); }
            let valueEnd = at;
            while (valueEnd > value && (bytes[valueEnd - 1] == ' ' || bytes[valueEnd - 1] == '\t')) { valueEnd -= 1; }
            items.push(HeaderPlace { name: name as u32, nameEnd: nameEnd as u32, value: value as u32, valueEnd: valueEnd as u32 });
            at += 2;
        }
        const headers = Headers { text: text, items: items, source: null, successor: null };
        const status = isResponse ? parseStatus(&headers.text[..startLength]) ?? 0 : 200;
        self.framing = framing(&headers, isResponse, noBody || status < 200 || status == 204 || status == 304)?;
        match (&self.framing) {
            Length(count) => {
                self.isTooLarge = *count > self.limit;
                if (self.isTooLarge) { return Err(IoError.InvalidData); }
            },
            _ => {},
        }
        self.expects = sameName(headers.get("Expect") ?? "", "100-continue");
        self.message = Some(Message { startLength: startLength, headers: headers, body: Vector.new() });
        self.used = end + 4;
        self.passed = 0;
        self.left = 0;
        return Ok(true);
    }

    // Take the part of the body that has arrived.
    private function part(self: &mut Reader): Vector<u8> {
        const bytes = replace(&mut self.message!.body, Vector.new());
        self.passed += bytes.length;
        return bytes;
    }

    // Move received bytes into the body.
    private function take(self: &mut Reader, count: usize): void {
        self.message!.body.append(self.buffer[self.used..self.used + count]);
        self.used += count;
    }

    private function fixed(self: &mut Reader, count: usize): bool {
        const missing = count - self.passed - self.message!.body.length;
        const ready = missing.min(self.buffer.length - self.used);
        self.take(ready);
        return ready == missing;
    }

    // Read complete chunks: a length in hexadecimal digits, a line break, the
    // bytes, and another line break. An empty chunk ends the body.
    private function chunks(self: &mut Reader): Result<bool, IoError> {
        while (true) {
            if (self.left > 0) {
                // The line break counts as a part of the chunk.
                const ready = (self.left - 2).min(self.buffer.length - self.used);
                self.take(ready);
                self.left -= ready;
                // Drop consumed bytes, so long bodies do not stay in memory twice.
                self.buffer.removeRange(0, self.used);
                self.used = 0;
                if (self.left > 2 || self.buffer.length < 2) { return Ok(false); }
                if (self.buffer[..2] != "\r\n".bytes()) { return Err(IoError.InvalidData); }
                self.used = 2;
                self.left = 0;
            }
            const line = find(&self.buffer, "\r\n".bytes(), self.used);
            if (line == null) { return self.buffer.length - self.used > 1024 ? Err(IoError.InvalidData) : Ok(false); }
            const text = String.fromUtf8(self.buffer[self.used..line]) ?? String.new();
            const digits = text[..text.indexOf(";") ?? text.length].trim();
            const size = digits.length > 8 ? null : digits.parseU64Base(16);
            if (size == null) { return Err(IoError.InvalidData); }
            const count = size as usize;
            self.isTooLarge = count > self.limit - self.message!.body.length.min(self.limit);
            if (self.isTooLarge) { return Err(IoError.InvalidData); }
            if (count == 0) { return self.trailer(line); }
            self.used = line + 2;
            self.left = count + 2;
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
    if (start > bytes.length) { return null; }
    const at = start + findBytes(bytes[start..], wanted);
    return at + wanted.length <= bytes.length ? Some(at) : null;
}

// How long the body is. Contradictions are how requests get smuggled past
// proxies, so they are errors.
function framing(headers: &Headers, isResponse: bool, noBody: bool): Result<Framing, IoError> {
    let length: usize | null = null;
    let chunked = false;
    for (const (name, value) of headers.iterate()) {
        if (sameName(name, "Transfer-Encoding")) {
            if (chunked || !sameName(value, "chunked")) { return Err(IoError.InvalidData); }
            chunked = true;
        }
        if (sameName(name, "Content-Length")) {
            const isNumber = value.length > 0 && value.bytes().every((byte) => *byte >= '0' && *byte <= '9');
            const count = isNumber ? value.parseU64() : null;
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
    let parts = message.start().split(" ");
    const (method, target, version) = (parts.next() ?? "", parts.next() ?? "", parts.next() ?? "");
    if (parts.next() != null || !isName(method) || !isTarget(target) || !version.startsWith("HTTP/1.")) { return null; }
    // Two names of a host can lead a proxy and a server to different places.
    if (message.headers.iterate().filter((header) => sameName(header.0, "Host")).count() > 1) { return null; }
    const (method, target) = (String.from(method), String.from(target));
    return Request { method: method, target: target, headers: message.headers, body: message.body };
}

// Whether a target has no characters that could end it early.
function isTarget(text: str): bool {
    return !text.isEmpty() && text.bytes().every((byte) => *byte > 32 && *byte != 127);
}

// Whether one side wants to close the connection. The header is a list.
function closes(headers: &Headers): bool {
    return headers.iterate().some((header) => sameName(header.0, "Connection") && header.1.split(",").some((item) => sameName(item.trim(), "close")));
}

function parseStatus(start: str): u16 | null {
    if (!start.startsWith("HTTP/1.") || start.length < 12) { return null; }
    // The rest of the line can have any characters, so look at bytes.
    let status: u16 = 0;
    for (const digit of start.bytes()[9..12]) {
        if (*digit < '0' || *digit > '9') { return null; }
        status = status * 10 + (*digit - '0') as u16;
    }
    return status < 100 ? null : Some(status);
}

enum Connection {
    Plain(stream: TcpStream),
    Secure(stream: TlsStream),

    function read(self: &mut Connection, out: &mut Vector<u8>): Result<usize, IoError> {
        const count = match (self) { Plain(stream) => stream.read(16384, out), Secure(stream) => stream.read(16384, out) };
        // Systems disagree about the error when time runs out.
        return count.mapErr((error) => error == IoError.WouldBlock ? IoError.TimedOut : error);
    }

    function write(self: &mut Connection, bytes: []u8): Result<void, IoError> {
        const done = match (self) { Plain(stream) => stream.write(bytes), Secure(stream) => stream.write(bytes) };
        return done.mapErr((error) => error == IoError.WouldBlock ? IoError.TimedOut : error);
    }
}

// A connection of a client.
struct Channel {
    connection: Connection;
    // Null for HTTP/1.1.
    engine: Http2 | null;
}

// Sends requests and keeps connections open for the next ones.
export struct Client {
    // How long connecting, and each wait for the server, may take.
    timeout: Duration;
    // How many redirects to follow before their response is the result.
    redirects: u32;
    // Larger bodies are errors.
    bodyLimit: usize;
    // Headers for every request that does not set them.
    headers: Headers;
    // Use HTTP/2 with servers that offer it for encrypted connections.
    // Requests of this client follow each other, so it does not get faster.
    // `AsyncClient` sends several at once.
    http2: bool;
    // Use HTTP/2 for connections without encryption. The server has to know
    // it, because it cannot say so, and requests to others fail.
    http2WithoutTls: bool;
    // The only certificate to accept, instead of those that the system trusts.
    certificate: Vector<u8> | null;
    // Open connections by scheme, host, and port.
    private idle: Map<String, Channel>;

    function new(): Client {
        let headers = Headers.new();
        headers.set("User-Agent", "doom");
        headers.set("Accept", "*/*");
        return Client {
            timeout: Duration.fromSeconds(30), redirects: 10, bodyLimit: BODY_LIMIT, headers: headers, http2: false, http2WithoutTls: false, certificate: null,
            idle: Map.new(),
        };
    }

    function get(self: &mut Client, url: str): Result<Response, IoError> {
        return self.send(url, Request.new("GET", &target(url)));
    }

    function post(self: &mut Client, url: str, contentType: str, body: []u8): Result<Response, IoError> {
        let request = Request.new("POST", &target(url));
        request.headers.set("Content-Type", contentType);
        request.body.append(body);
        return self.send(url, request);
    }

    // Send a value as JSON.
    function postJson<T extends ToJson>(self: &mut Client, url: str, value: &T): Result<Response, IoError> {
        let request = Request.new("POST", &target(url));
        request.setJson(value);
        return self.send(url, request);
    }

    // Send a request and wait for the response. Bodies that the server
    // compressed with gzip are restored.
    function send(self: &mut Client, url: str, request: Request): Result<Response, IoError> {
        let next = request;
        let address = url.toString();
        // Whether a redirect led to another server. It stays true after a way
        // back, because that server chose where to go.
        let hasLeft = false;
        for (const count of 0..self.redirects + 1) {
            const response = self.exchange(&address, &next, hasLeft)?;
            const following = count == self.redirects ? null : redirected(&address, &mut next, &mut hasLeft, &response);
            if (following == null) { return Ok(response); }
            address = following!;
        }
        return Err(IoError.InvalidData);
    }

    // Like `send`, but the body of a successful response goes to a function
    // while it arrives, so it can be larger than the memory and `bodyLimit`.
    // The response has it only if the status is not from 200 to 299:
    //
    //     let file = File.create("data.zip")?;
    //     client.receive(url, Request.new("GET"), (bytes) => file.write(bytes))?;
    //
    // This always uses HTTP/1.1, and asks for bodies without compression.
    function receive(self: &mut Client, url: str, request: Request, take: ([]u8) => Result<void, IoError>): Result<Response, IoError> {
        let next = request;
        if (next.headers.get("Accept-Encoding") == null) { next.headers.set("Accept-Encoding", "identity"); }
        let address = url.toString();
        let hasLeft = false;
        for (const count of 0..self.redirects + 1) {
            const response = self.exchangeParts(&address, &next, hasLeft, take)?;
            const following = count == self.redirects ? null : redirected(&address, &mut next, &mut hasLeft, &response);
            if (following == null) { return Ok(response); }
            address = following!;
        }
        return Err(IoError.InvalidData);
    }

    private function exchangeParts(
        self: &mut Client, url: str, request: &Request, hasLeft: bool, take: ([]u8) => Result<void, IoError>,
    ): Result<Response, IoError> {
        const place = origin(url);
        if (place == null) { return Err(IoError.InvalidInput); }
        const place = place!;
        const (own, _) = completed(&self.headers, url, &place, request, hasLeft);
        const isOld = match (self.idle.get(&place.key)) { Some(channel) => channel.engine.isNone(), None => false };
        const known = isOld && !own.isStream() ? self.idle.remove(&place.key) : null;
        if (known != null) {
            let channel = known!;
            let reader = Reader.new(maxValue<usize>());
            match (self.attemptParts(&mut channel.connection, &mut reader, &own, take)) {
                Ok(response) => { return self.finish(&place, channel, &reader, response, false); },
                // As in `exchange`, the server may have closed it.
                Err(error) => { if (reader.started || error == IoError.TimedOut || !isRepeatable(&own.method)) { return Err(error); } },
            }
        }
        let channel = self.connect(&place, false)?;
        let reader = Reader.new(maxValue<usize>());
        const response = self.attemptParts(&mut channel.connection, &mut reader, &own, take)?;
        if (self.idle.get(&place.key) != null) { return Ok(response); }
        return self.finish(&place, channel, &reader, response, false);
    }

    private function attemptParts(
        self: &Client, connection: &mut Connection, reader: &mut Reader, request: &Request, take: ([]u8) => Result<void, IoError>,
    ): Result<Response, IoError> {
        sendRequest(connection, request, reader)?;
        const isHead = request.method == "HEAD";
        let closed = false;
        while (true) {
            const message = reader.next(true, isHead, closed)?;
            if (message == null) {
                if (reader.message.isSome()) {
                    if (isSuccess(reader.message!.start())) { take(&reader.part())?; }
                    else if (reader.message!.body.length > self.bodyLimit) { return Err(IoError.InvalidData); }
                }
                if (closed) { return Err(IoError.ConnectionReset); }
                closed = connection.read(&mut reader.buffer)? == 0;
                reader.started = reader.started || !closed;
                continue;
            }
            let whole = message!;
            if (isSuccess(whole.start())) { take(&replace(&mut whole.body, Vector.new()))?; }
            else if (whole.body.length > self.bodyLimit) { return Err(IoError.InvalidData); }
            const response = responseOf(whole, closed, reader)?;
            if (response != null) { return Ok(response!); }
        }
    }

    private function exchange(self: &mut Client, url: str, request: &Request, hasLeft: bool): Result<Response, IoError> {
        const place = origin(url);
        if (place == null) { return Err(IoError.InvalidInput); }
        const place = place!;
        const (own, unpacks) = completed(&self.headers, url, &place, request, hasLeft);
        const isHead = own.method == "HEAD";
        // A body that can be sent only once needs a connection that is not old.
        const known = own.isStream() ? null : self.idle.remove(&place.key);
        if (known != null) {
            let connection = known!;
            let reader = Reader.new(self.bodyLimit);
            match (self.attempt(&mut connection, &mut reader, &own, isHead)) {
                Ok(response) => { return self.finish(&place, connection, &reader, response, unpacks); },
                // The server may have closed the connection in the meantime. A
                // request that could change something is not sent twice after
                // an answer began.
                Err(error) => { if (reader.started || error == IoError.TimedOut || !isRepeatable(&own.method)) { return Err(error); } },
            }
        }
        let connection = self.connect(&place, !own.isStream() && (place.isSecure ? self.http2 : self.http2WithoutTls))?;
        let reader = Reader.new(self.bodyLimit);
        const response = self.attempt(&mut connection, &mut reader, &own, isHead)?;
        return self.finish(&place, connection, &reader, response, unpacks);
    }

    private function connect(self: &Client, place: &Origin, http2: bool): Result<Channel, IoError> {
        let stream = TcpStream.connectWithin(&place.host, place.port, self.timeout)?;
        stream.setTimeout(self.timeout)?;
        if (!place.isSecure) {
            return Ok(Channel { connection: Connection.Plain(stream), engine: http2 ? Some(Http2.client(self.bodyLimit)) : null });
        }
        let options = TlsOptions.new();
        options.certificate = self.certificate.clone();
        if (http2) { options.protocols = Vector.from([String.from("h2"), String.from("http/1.1")]); }
        const secure = TlsStream.overWith(stream, &place.host, &options)?;
        const isNew = http2 && secure.protocol() == "h2";
        return Ok(Channel { connection: Connection.Secure(secure), engine: isNew ? Some(Http2.client(self.bodyLimit)) : null });
    }

    private function attempt(self: &Client, channel: &mut Channel, reader: &mut Reader, request: &Request, isHead: bool): Result<Response, IoError> {
        const connection = &mut channel.connection;
        match (&mut channel.engine) {
            Some(engine) => { return multiplex(connection, engine, reader, request); },
            None => {},
        }
        sendRequest(connection, request, reader)?;
        let closed = false;
        while (true) {
            const message = reader.next(true, isHead, closed)?;
            if (message == null) {
                if (closed) { return Err(IoError.ConnectionReset); }
                closed = connection.read(&mut reader.buffer)? == 0;
                reader.started = reader.started || !closed;
                continue;
            }
            const response = responseOf(message!, closed, reader)?;
            if (response != null) { return Ok(response!); }
        }
    }

    private function finish(
        self: &mut Client, place: &Origin, connection: Channel, reader: &Reader, response: Response, unpacks: bool,
    ): Result<Response, IoError> {
        // Bytes after the response would be taken for the next one.
        if (reader.reusable && reader.buffer.isEmpty()) { self.idle.set(place.key.clone(), connection); }
        return unpacks ? unpacked(response, self.bodyLimit) : Ok(response);
    }
}

// Send a request with its body. A server can answer and stop reading before
// the end, and then the response tells why.
function sendRequest(connection: &mut Connection, request: &Request, reader: &mut Reader): Result<void, IoError> {
    let out = request.encode()?;
    const source = &request.headers.source;
    if (source == null) { return connection.write(&out); }
    let body = Outgoing.new(&request.headers)?;
    const next = source!.next.get().with((next) => next.take()) ?? return Err(IoError.InvalidInput);
    while (true) {
        match (connection.write(&out)) {
            Err(error) => {
                if (!isGone(error)) { return Err(error); }
                while (connection.read(&mut reader.buffer) is Ok(count) && count > 0) { reader.started = true; }
                return reader.started ? Ok() : Err(error);
            },
            Ok(_) => {},
        }
        if (body.isDone) { return Ok(); }
        out.clear();
        body.add(run(next())?, &mut out)?;
    }
}

// Errors when the other side closed the connection.
function isGone(error: IoError): bool {
    return error == IoError.ConnectionReset || error == IoError.BrokenPipe;
}

function isSuccess(start: str): bool {
    const status = parseStatus(start) ?? 0;
    return status >= 200 && status < 300;
}

// A request with everything that the caller left out, and whether the body of
// the response needs to be unpacked.
function completed(defaults: &Headers, url: str, place: &Origin, request: &Request, hasLeft: bool): (Request, bool) {
    let own = request.clone();
    if (own.target.isEmpty()) { own.target = target(url); }
    if (request.headers.get("Host") == null) { own.headers.set("Host", &hostHeader(place)); }
    for (const (name, value) of defaults.iterate()) {
        const isPrivate = hasLeft && PRIVATE.iterate().some((other) => sameName(name, *other));
        if (!isPrivate && own.headers.get(name) == null) { own.headers.add(name, value); }
    }
    if (own.isStream() && own.headers.get("Content-Length") == null) { own.headers.set("Transfer-Encoding", "chunked"); }
    const unpacks = own.headers.get("Accept-Encoding") == null;
    if (unpacks) { own.headers.set("Accept-Encoding", "gzip"); }
    return (own, unpacks);
}

// The address to which a response leads, or null if it is the result. The
// request changes to the one that belongs there.
function redirected(address: str, next: &mut Request, hasLeft: &mut bool, response: &Response): String | null {
    const place = response.headers.get("Location");
    const isRedirect = response.status >= 301 && response.status <= 303 || response.status == 307 || response.status == 308;
    if (!isRedirect || place == null) { return null; }
    const following = resolveUri(address, place!);
    // Nobody should be led from an encrypted page to an open one.
    if (following == null || address.startsWith("https:") && !following!.startsWith("https:")) { return null; }
    if (response.status == 303 && next.method != "HEAD" || response.status < 303 && next.method == "POST") {
        next.method = String.from("GET");
        next.body.clear();
        next.headers.source = null;
        for (const name of ["Content-Type", "Content-Length", "Transfer-Encoding"]) { next.headers.remove(*name); }
    }
    // The body is gone.
    if (next.isStream()) { return null; }
    if (origin(address) != origin(&following!)) {
        *hasLeft = true;
        for (const name of PRIVATE) { next.headers.remove(*name); }
    }
    next.target = target(&following!);
    return following;
}

// The response in a message of HTTP/1.1, or null for one that only announces
// the real one.
function responseOf(message: Message, closed: bool, reader: &mut Reader): Result<Response | null, IoError> {
    const status = parseStatus(message.start());
    if (status == null) { return Err(IoError.InvalidData); }
    if (status! < 200 && !(status! == 101 && reader.awaitsUpgrade)) { return Ok(null); }
    reader.reusable = !closed && message.start().startsWith("HTTP/1.1") && !closes(&message.headers);
    return Ok(Some(Response { status: status!, headers: message.headers, body: message.body }));
}

// The response in a message of HTTP/2.
function responseFrom(headers: Headers, body: Vector<u8>): Response {
    let own = headers;
    const status = (own.get(":status") ?? "").parseU64() ?? 0;
    own.remove(":status");
    return Response { status: status as u16, headers: own, body: body };
}

function unpacked(response: Response, limit: usize): Result<Response, IoError> {
    let own = response;
    if (!own.body.isEmpty() && sameName(own.headers.get("Content-Encoding") ?? "", "gzip")) {
        own.body = gunzip(&own.body, limit).mapErr((_) => IoError.InvalidData)?;
        own.headers.remove("Content-Encoding");
        own.headers.remove("Content-Length");
    }
    return Ok(own);
}

// Send one request over HTTP/2, and wait for its response.
function multiplex(connection: &mut Connection, engine: &mut Http2, reader: &mut Reader, request: &Request): Result<Response, IoError> {
    if (!engine.hasRoom()) { return Err(IoError.ConnectionReset); }
    const scheme = match (connection) { Plain(_) => "http", Secure(_) => "https" };
    const host = request.headers.get("Host") ?? "";
    const isClean = isName(&request.method) && isTarget(&request.target);
    const stream = isClean ? engine.request(&request.method, scheme, host, &request.target, &request.headers, request.body.clone()) : null;
    if (stream == null) { return Err(IoError.InvalidInput); }
    while (true) {
        engine.fill(262144);
        if (!engine.output.isEmpty()) {
            connection.write(&engine.output)?;
            engine.output.clear();
            // There may be room for more.
            if (engine.isBusy()) { continue; }
        }
        const event = engine.next();
        if (event == null) {
            // The other side may have made room for the rest of a body.
            engine.fill(262144);
            if (!engine.output.isEmpty()) { continue; }
            if (engine.isOver || connection.read(&mut engine.input)? == 0) { return Err(IoError.ConnectionReset); }
            continue;
        }
        match (event) {
            Message(_, headers, body) => {
                reader.started = true;
                reader.reusable = engine.hasRoom() && !engine.isBusy();
                return Ok(responseFrom(headers, body));
            },
            TooLarge(_) => { return Err(IoError.InvalidData); },
            Reset(_, _) => { return Err(IoError.ConnectionReset); },
        }
    }
    return Err(IoError.ConnectionReset);
}

// Sends requests from async functions, several at the same time:
//
//     const client = AsyncClient.new();
//     const responses = await all(urls.map((url) => client.get(url)));
//
// Connections stay open for the next requests.
export struct AsyncClient {
    // How long connecting, and each wait for the server, may take.
    timeout: Duration;
    // How many redirects to follow before their response is the result.
    redirects: u32;
    // Larger bodies are errors.
    bodyLimit: usize;
    // Headers for every request that does not set them.
    headers: Headers;
    // Use HTTP/2 with servers that offer it for encrypted connections. Then
    // one connection carries all requests to a server.
    http2: bool;
    // Use HTTP/2 for connections without encryption. The server has to know
    // it, because it cannot say so, and requests to others fail.
    http2WithoutTls: bool;
    // How many connections to one server can be open with HTTP/1.1. More
    // requests wait until one is free.
    connections: usize;
    // The only certificate to accept, instead of those that the system trusts.
    certificate: Vector<u8> | null;
    // Servers by scheme, host, and port.
    private hosts: Cell<Map<String, Rc<Host>>>;

    function new(): AsyncClient {
        let headers = Headers.new();
        headers.set("User-Agent", "doom");
        headers.set("Accept", "*/*");
        return AsyncClient {
            timeout: Duration.fromSeconds(30), redirects: 10, bodyLimit: BODY_LIMIT, headers: headers, http2: false, http2WithoutTls: false, connections: 6,
            certificate: null, hosts: Cell.new(Map.new()),
        };
    }

    async function get(self: &AsyncClient, url: str): Result<Response, IoError> {
        return await self.send(url, Request.new("GET", &target(url)));
    }

    async function post(self: &AsyncClient, url: str, contentType: str, body: []u8): Result<Response, IoError> {
        let request = Request.new("POST", &target(url));
        request.headers.set("Content-Type", contentType);
        request.body.append(body);
        return await self.send(url, request);
    }

    // Send a value as JSON.
    async function postJson<T extends ToJson>(self: &AsyncClient, url: str, value: &T): Result<Response, IoError> {
        let request = Request.new("POST", &target(url));
        request.setJson(value);
        return await self.send(url, request);
    }

    // Send a request and wait for the response. Bodies that the server
    // compressed with gzip are restored.
    async function send(self: &AsyncClient, url: str, request: Request): Result<Response, IoError> {
        let next = request;
        let address = url.toString();
        let hasLeft = false;
        for (const count of 0..self.redirects + 1) {
            const response = (await self.exchange(&address, &next, hasLeft))?;
            const following = count == self.redirects ? null : redirected(&address, &mut next, &mut hasLeft, &response);
            if (following == null) { return Ok(response); }
            address = following!;
        }
        return Err(IoError.InvalidData);
    }

    private async function exchange(self: &AsyncClient, url: str, request: &Request, hasLeft: bool): Result<Response, IoError> {
        const place = origin(url);
        if (place == null) { return Err(IoError.InvalidInput); }
        const place = place!;
        const (own, unpacks) = completed(&self.headers, url, &place, request, hasLeft);
        const host = self.hostOf(&place);
        let attempts: u32 = 0;
        while (true) {
            attempts += 1;
            const route = (await self.connect(&host, &place, place.isSecure ? self.http2 : self.http2WithoutTls, own.isStream()))?;
            match (route) {
                Shared(peer) => {
                    match (await throughPeer(peer, &own, place.isSecure)) {
                        Ok(response) => { return unpacks ? unpacked(response, self.bodyLimit) : Ok(response); },
                        Err(miss) => {
                            // A request that the server did not look at can
                            // always be sent again, and others only when
                            // that changes nothing.
                            const again = miss.wasRefused ? attempts < 4 : attempts < 2 && miss.error != IoError.TimedOut && isRepeatable(&own.method);
                            if (!again || miss.error == IoError.InvalidInput || miss.error == IoError.InvalidData) { return Err(miss.error); }
                        },
                    }
                },
                Single(given) => {
                    let lease = given;
                    let reader = Reader.new(self.bodyLimit);
                    const answer = await throughLink(&mut lease.link!, &mut reader, &own, self.timeout);
                    match (answer) {
                        Ok(response) => {
                            // Bytes after the response would be taken for the next one.
                            lease.isReusable = reader.reusable && reader.buffer.isEmpty();
                            return unpacks ? unpacked(response, self.bodyLimit) : Ok(response);
                        },
                        // As in `Client`, the server may have closed it.
                        Err(error) => {
                            if (!lease.wasUsed || reader.started || error == IoError.TimedOut || !isRepeatable(&own.method)) { return Err(error); }
                        },
                    }
                },
            }
        }
    }

    // Send a request, and get the response as soon as its headers are there.
    // `next` of the result gives the body while it arrives, so it can be
    // larger than the memory and `bodyLimit`:
    //
    //     let download = await client.download(url, Request.new("GET"))?;
    //     while (await download.next()? is Some(bytes)) { file.write(&bytes)?; }
    //
    // This always uses HTTP/1.1, and asks for bodies without compression.
    async function download(self: &AsyncClient, url: str, request: Request): Result<Download, IoError> {
        let next = request;
        if (next.headers.get("Accept-Encoding") == null) { next.headers.set("Accept-Encoding", "identity"); }
        let address = url.toString();
        let hasLeft = false;
        for (const count of 0..self.redirects + 1) {
            const download = (await self.begin(&address, &next, hasLeft))?;
            const following = count == self.redirects ? null : redirected(&address, &mut next, &mut hasLeft, &download.response);
            if (following == null) { return Ok(download); }
            address = following!;
        }
        return Err(IoError.InvalidData);
    }

    private async function begin(self: &AsyncClient, url: str, request: &Request, hasLeft: bool): Result<Download, IoError> {
        const place = origin(url).okOr(IoError.InvalidInput)?;
        const (own, _) = completed(&self.headers, url, &place, request, hasLeft);
        const host = self.hostOf(&place);
        while (true) {
            const route = (await self.connect(&host, &place, false, own.isStream()))?;
            let lease = match (route) { Single(lease) => lease, Shared(_) => return Err(IoError.Other) };
            const wasUsed = lease.wasUsed;
            let download = Download {
                response: Response.new(0), lease: Some(lease), reader: Reader.new(maxValue<usize>()), limit: self.timeout, isHead: own.method == "HEAD",
                isClosed: false, rest: null,
            };
            match (await download.start(&own)) {
                Ok(_) => { return Ok(download); },
                // As in `Client`, the server may have closed it.
                Err(error) => {
                    if (!wasUsed || download.reader.started || error == IoError.TimedOut || !isRepeatable(&own.method)) { return Err(error); }
                },
            }
        }
    }

    private function hostOf(self: &AsyncClient, place: &Origin): Rc<Host> {
        return self.hosts.update((hosts) => {
            if (hosts.get(&place.key) == null) { hosts.set(place.key.clone(), Rc.new(Host.new())); }
            return hosts.get(&place.key)!.share();
        });
    }

    // Find a connection for a request, or open one. Bodies in parts need a
    // connection of HTTP/1.1, and those that are sent one that is not old.
    private async function connect(self: &AsyncClient, host: &Rc<Host>, place: &Origin, wantsNew: bool, isStream: bool): Result<Route, IoError> {
        const own = host.get();
        const http2 = wantsNew && !isStream;
        while (true) {
            const peer = !http2 ? null : own.peer.update((known) => match (known) { Some(peer) => peer.get().isOpen() ? Some(peer.share()) : null, None => null });
            if (peer != null) { return Ok(Route.Shared(peer!)); }
            const link = own.idle.update((links) => links.pop());
            if (link != null && isStream) {
                own.open.update((count) => { *count -= 1; });
                continue;
            }
            if (link != null) { return Ok(Route.Single(Lease { host: host.share(), link: link, wasUsed: true, isReusable: false, isFirst: false })); }
            // The first connection shows whether one is enough.
            const isWaiting = http2 && own.isConnecting.get();
            if (!isWaiting && own.open.get() < self.connections.max(1)) { break; }
            await own.freed.wait();
        }
        own.open.update((count) => { *count += 1; });
        if (http2) { own.isConnecting.replace(true); }
        // This counts the connection as closed again when something fails.
        let lease = Lease { host: host.share(), link: null, wasUsed: false, isReusable: false, isFirst: http2 };
        const (link, isNew) = (await self.open(place, http2))?;
        lease.link = Some(link);
        if (!isNew) {
            lease.settle();
            return Ok(Route.Single(lease));
        }
        const peer = Rc.new(Peer.new(self.bodyLimit));
        const driver = Driver { peer: peer.share(), link: lease.link.take()!, out: Vector.new(), sent: 0, limit: self.timeout, deadline: -1, failure: IoError.ConnectionReset };
        own.peer.replace(Some(peer.share()));
        await spawn(driving(driver));
        return Ok(Route.Shared(peer));
    }

    // Connect to a server, and tell whether it wants HTTP/2.
    private async function open(self: &AsyncClient, place: &Origin, http2: bool): Result<(Link, bool), IoError> {
        const stream = (await AsyncStream.connectWithin(&place.host, place.port, self.timeout))?;
        if (!place.isSecure) { return Ok((Link.Plain(stream), http2)); }
        let options = TlsOptions.new();
        options.certificate = self.certificate.clone();
        if (http2) { options.protocols = Vector.from([String.from("h2"), String.from("http/1.1")]); }
        const attempt = await timeout(AsyncTlsStream.over(stream, place.host.clone(), options), self.timeout);
        const secure = (attempt.okOr(IoError.TimedOut)?)?;
        const isNew = http2 && secure.protocol() == "h2";
        return Ok((Link.Secure(secure), isNew));
    }

    // Send a request that asks to leave HTTP, as WebSockets do, over a
    // connection of its own. If the server agrees with the status 101, the
    // connection comes with its response. Does not follow redirects.
    async function upgrade(self: &AsyncClient, url: str, request: Request): Result<(Response, Upgraded | null), IoError> {
        const place = origin(url).okOr(IoError.InvalidInput)?;
        const (own, unpacks) = completed(&self.headers, url, &place, &request, false);
        const (opened, _) = (await self.open(&place, false))?;
        let link = opened;
        let reader = Reader.new(self.bodyLimit);
        reader.awaitsUpgrade = true;
        const response = (await throughLink(&mut link, &mut reader, &own, self.timeout))?;
        if (response.status == 101) { return Ok((response, Some(Upgraded { link: link, received: reader.buffer }))); }
        return Ok((unpacks ? unpacked(response, self.bodyLimit)? : response, null));
    }

    function drop(self: &mut AsyncClient): void {
        self.hosts.update((hosts) => {
            for (const host of hosts.values()) {
                const peer = host.get().peer.replace(null);
                if (peer != null) { peer!.get().abandon(); }
            }
        });
    }
}

// A response whose body arrives part by part. Its end closes the connection if
// something of the body is missing.
export struct Download {
    // The status and the headers. The body is empty.
    readonly response: Response;
    private lease: Lease | null;
    private reader: Reader;
    private limit: Duration;
    private isHead: bool;
    private isClosed: bool;
    // The end of the body, when it arrived together with the headers.
    private rest: Vector<u8> | null;

    // Send the request and wait for the headers.
    private async function start(self: &mut Download, request: &Request): Result<void, IoError> {
        (await sendThrough(&mut self.lease!.link!, &mut self.reader, request, self.limit))?;
        while (true) {
            const message = self.reader.next(true, self.isHead, self.isClosed)?;
            if (message != null) {
                let response = responseOf(message!, self.isClosed, &mut self.reader)? ?? continue;
                self.rest = Some(replace(&mut response.body, Vector.new()));
                self.response = response;
                self.finish();
                return Ok();
            }
            if (&self.reader.message is Some(head)) {
                // More of the body is on the way.
                const status = parseStatus(head.start()).okOr(IoError.InvalidData)?;
                self.response = Response { status: status, headers: head.headers.clone(), body: Vector.new() };
                return Ok();
            }
            (await self.receive())?;
        }
    }

    // The next bytes of the body, or null at its end.
    async function next(self: &mut Download): BodyPart {
        while (self.lease != null) {
            const message = self.reader.next(true, self.isHead, self.isClosed)?;
            if (message != null) {
                const response = responseOf(message!, self.isClosed, &mut self.reader)? ?? return Err(IoError.InvalidData);
                self.rest = Some(response.body);
                self.finish();
                break;
            }
            const part = self.reader.part();
            if (!part.isEmpty()) { return Ok(Some(part)); }
            (await self.receive())?;
        }
        const rest = self.rest.take() ?? return Ok(None);
        return Ok(rest.isEmpty() ? null : Some(rest));
    }

    private async function receive(self: &mut Download): Result<void, IoError> {
        if (self.isClosed) { return Err(IoError.ConnectionReset); }
        const count = await timeout(self.lease!.link!.read(16384, &mut self.reader.buffer), self.limit);
        self.isClosed = (count.okOr(IoError.TimedOut)?)? == 0;
        self.reader.started = self.reader.started || !self.isClosed;
        return Ok();
    }

    // Give the connection back.
    private function finish(self: &mut Download): void {
        // Bytes after the response would be taken for the next one.
        self.lease!.isReusable = self.reader.reusable && self.reader.buffer.isEmpty();
        self.lease = null;
    }
}

// What an async client knows about one server.
struct Host {
    // Connections of HTTP/1.1 that nobody uses, and the number of all.
    idle: Cell<Vector<Link>>;
    open: Cell<usize>;
    // The connection of HTTP/2.
    peer: Cell<Rc<Peer> | null>;
    isConnecting: Cell<bool>;
    // Something above changed.
    freed: Signal;

    function new(): Host {
        return Host { idle: Cell.new(Vector.new()), open: Cell.new(0), peer: Cell.new(null), isConnecting: Cell.new(false), freed: Signal.new() };
    }
}

enum Route { Shared(peer: Rc<Peer>), Single(lease: Lease) }

// The right to use a connection of HTTP/1.1. Its end gives the connection
// back, also when nobody waits for the request any more.
struct Lease {
    host: Rc<Host>;
    link: Link | null;
    wasUsed: bool;
    isReusable: bool;
    // Others wait to hear which version the server speaks.
    isFirst: bool;

    function settle(self: &mut Lease): void {
        if (!self.isFirst) { return; }
        self.isFirst = false;
        self.host.get().isConnecting.replace(false);
        self.host.get().freed.notifyAll();
    }

    function drop(self: &mut Lease): void {
        const host = self.host.get();
        let link = self.link.take();
        if (link != null && self.isReusable) { host.idle.update((links) => links.push(link.take()!)); } else { host.open.update((count) => { *count -= 1; }); }
        self.settle();
        self.host.get().freed.notifyAll();
    }
}

// Send a request with its body, as `sendRequest` does.
async function sendThrough(link: &mut Link, reader: &mut Reader, request: &Request, limit: Duration): Result<void, IoError> {
    let out = request.encode()?;
    const source = &request.headers.source;
    if (source == null) { return await link.write(&out, limit); }
    let body = Outgoing.new(&request.headers)?;
    const next = source!.next.get().with((next) => next.take()) ?? return Err(IoError.InvalidInput);
    while (true) {
        match (await link.write(&out, limit)) {
            Err(error) => {
                if (!isGone(error)) { return Err(error); }
                while (await timeout(link.read(16384, &mut reader.buffer), limit) is Some(Ok(count)) && count > 0) { reader.started = true; }
                return reader.started ? Ok() : Err(error);
            },
            Ok(_) => {},
        }
        if (body.isDone) { return Ok(); }
        out.clear();
        body.add((await next())?, &mut out)?;
    }
}

async function throughLink(link: &mut Link, reader: &mut Reader, request: &Request, limit: Duration): Result<Response, IoError> {
    (await sendThrough(link, reader, request, limit))?;
    const isHead = request.method == "HEAD";
    let closed = false;
    while (true) {
        const message = reader.next(true, isHead, closed)?;
        if (message != null) {
            const response = responseOf(message!, closed, reader)?;
            if (response != null) { return Ok(response!); }
            continue;
        }
        if (closed) { return Err(IoError.ConnectionReset); }
        const count = await timeout(link.read(16384, &mut reader.buffer), limit);
        closed = (count.okOr(IoError.TimedOut)?)? == 0;
        reader.started = reader.started || !closed;
    }
}

// A connection of HTTP/2 that several requests use. A task of its own reads
// and writes, because only one can wait for a socket.
struct Peer {
    engine: Cell<Http2>;
    replies: Cell<Vector<Rc<Reply>>>;
    // The task ended, or nobody will send more requests.
    isOver: Cell<bool>;
    isAbandoned: Cell<bool>;
    // Continues the task.
    waker: Cell<Waker | null>;
    // There may be room for another request.
    room: Signal;

    function new(bodyLimit: usize): Peer {
        return Peer {
            engine: Cell.new(Http2.client(bodyLimit)), replies: Cell.new(Vector.new()), isOver: Cell.new(false),
            isAbandoned: Cell.new(false), waker: Cell.new(null), room: Signal.new(),
        };
    }

    // Whether the connection takes new requests, now or after others.
    function isOpen(self: &Peer): bool {
        return !self.isOver.get() && self.engine.update((engine) => !engine.isOver && !engine.isLeaving);
    }

    function wake(self: &Peer): void {
        self.waker.update((waker) => match (waker) { Some(known) => known.wake(), None => {} });
    }

    function abandon(self: &Peer): void {
        self.isAbandoned.replace(true);
        self.wake();
    }

    // Hand the result of a stream to the request that waits for it.
    function deliver(self: &Peer, stream: u32, result: Result<Response, Miss>): void {
        const reply = self.replies.update((replies) => {
            const at = replies.asSlice().findIndex((item) => item.get().stream == stream);
            return at == null ? null : Some(replies.swapRemove(at!));
        });
        if (reply != null) { reply!.get().settle(result); }
        self.room.notifyAll();
    }
}

// Why a request failed, and whether the server ignored it.
struct Miss implements Copy {
    error: IoError;
    wasRefused: bool;
}

struct Reply {
    stream: u32;
    result: Cell<Result<Response, Miss> | null>;
    arrived: Signal;

    function settle(self: &Reply, result: Result<Response, Miss>): void {
        self.result.replace(Some(result));
        self.arrived.notifyAll();
    }
}

// Tells the server when nobody waits for a response any more.
struct Waiting {
    peer: Rc<Peer>;
    reply: Rc<Reply>;

    function drop(self: &mut Waiting): void {
        const (peer, stream) = (self.peer.get(), self.reply.get().stream);
        const found = peer.replies.update((replies) => {
            const at = replies.asSlice().findIndex((item) => item.get().stream == stream);
            if (at != null) { replies.swapRemove(at!); }
            return at != null;
        });
        if (!found) { return; }
        peer.engine.update((engine) => engine.cancel(stream));
        peer.wake();
        peer.room.notifyAll();
    }
}

async function throughPeer(peer: Rc<Peer>, request: &Request, isSecure: bool): Result<Response, Miss> {
    const own = peer.get();
    if (!isName(&request.method) || !isTarget(&request.target)) { return Err(Miss { error: IoError.InvalidInput, wasRefused: false }); }
    while (true) {
        if (!own.isOpen()) { return Err(Miss { error: IoError.ConnectionReset, wasRefused: true }); }
        if (own.engine.update((engine) => engine.hasRoom())) { break; }
        // A connection can run out of numbers for streams.
        if (own.replies.update((replies) => replies.isEmpty())) {
            own.engine.update((engine) => engine.leave());
            own.wake();
            continue;
        }
        await own.room.wait();
    }
    const host = request.headers.get("Host") ?? "";
    const stream = own.engine.update((engine) => {
        return engine.request(&request.method, isSecure ? "https" : "http", host, &request.target, &request.headers, request.body.clone());
    });
    if (stream == null) { return Err(Miss { error: IoError.InvalidInput, wasRefused: false }); }
    const reply = Rc.new(Reply { stream: stream!, result: Cell.new(null), arrived: Signal.new() });
    own.replies.update((replies) => replies.push(reply.share()));
    own.wake();
    const _waiting = Waiting { peer: peer.share(), reply: reply.share() };
    while (true) {
        const result = reply.get().result.replace(null);
        if (result != null) { return result; }
        await reply.get().arrived.wait();
    }
}

// Reads and writes for all requests of a connection.
struct Driver {
    peer: Rc<Peer>;
    link: Link;
    // What is being sent. The rest stays the same until it is gone, which
    // encrypted connections need.
    out: Vector<u8>;
    sent: usize;
    limit: Duration;
    // When the server must have done something, or -1.
    deadline: i64;
    // What the requests get that have no response at the end.
    failure: IoError;

    // Do what is possible, and return whether the connection is over.
    function step(self: &mut Driver, context: &mut FutureContext): bool {
        self.peer.get().waker.replace(Some(context.waker()));
        while (true) {
            const wrote = self.write(context);
            if (wrote == null) { return true; }
            let progress = wrote!;
            const link = &mut self.link;
            const count = self.peer.get().engine.update((engine) => link.tryRead(65536, &mut engine.input, context));
            if (count != null) {
                match (count) {
                    Ok(size) => { if (size == 0) { return true; } },
                    Err(error) => { self.failure = error; return true; },
                }
                progress = true;
                self.receive();
            }
            if (progress) {
                self.deadline = -1;
                continue;
            }
            const isOver = self.peer.get().engine.update((engine) => engine.isOver);
            const isIdle = self.peer.get().replies.update((replies) => replies.isEmpty());
            if (isOver) { return true; }
            if (isIdle) {
                self.deadline = -1;
                return self.peer.get().isAbandoned.get() || !self.peer.get().isOpen();
            }
            const now = unsafe { doom_rt_time(true) };
            if (self.deadline < 0) { self.deadline = now.saturatingAdd(self.limit.nanoseconds); }
            if (now >= self.deadline) {
                self.failure = IoError.TimedOut;
                return true;
            }
            context.wakeAt(self.deadline);
            return false;
        }
        return true;
    }

    // Returns whether something was sent, and null when the connection broke.
    private function write(self: &mut Driver, context: &mut FutureContext): bool | null {
        let progress = false;
        while (true) {
            if (self.sent == self.out.length) {
                self.sent = 0;
                self.out = self.peer.get().engine.update((engine) => {
                    engine.fill(262144);
                    return replace(&mut engine.output, Vector.new());
                });
                if (self.out.isEmpty()) { return Some(progress); }
            }
            const count = self.link.tryWrite(self.out[self.sent..], context);
            if (count == null) { return Some(progress); }
            match (count) {
                Ok(size) => { self.sent += size; },
                Err(error) => { self.failure = error; return null; },
            }
            progress = true;
        }
        return null;
    }

    private function receive(self: &mut Driver): void {
        const peer = self.peer.get();
        while (true) {
            const event = peer.engine.update((engine) => engine.next());
            if (event == null) { break; }
            match (event!) {
                Message(stream, headers, body) => { peer.deliver(stream, Ok(responseFrom(headers, body))); },
                TooLarge(stream) => { peer.deliver(stream, Err(Miss { error: IoError.InvalidData, wasRefused: false })); },
                Reset(stream, code) => { peer.deliver(stream, Err(Miss { error: IoError.ConnectionReset, wasRefused: code == REFUSED_STREAM })); },
            }
        }
        // New settings can also make room.
        peer.room.notifyAll();
    }

    function drop(self: &mut Driver): void {
        const peer = self.peer.get();
        peer.isOver.replace(true);
        for (const reply of peer.replies.replace(Vector.new()).intoIterator()) {
            reply.get().settle(Err(Miss { error: self.failure, wasRefused: false }));
        }
        peer.room.notifyAll();
    }
}

function driving(driver: Driver): Future<void> {
    let own = driver;
    return unsafe { Future.fromStep(move (context) => own.step(context) ? Some() : null) };
}

function isRepeatable(method: str): bool {
    return method == "GET" || method == "HEAD" || method == "OPTIONS" || method == "PUT" || method == "DELETE";
}

struct Origin implements Equal {
    isSecure: bool;
    host: String;
    port: u16;
    key: String;
}

function origin(url: str): Origin | null {
    const uri = Uri.parse(url);
    if (uri == null || uri.host == null || uri.host!.isEmpty()) { return null; }
    const scheme = (uri.scheme ?? "").toLowerAscii();
    const isSecure = scheme == "https";
    if (!isSecure && scheme != "http") { return null; }
    const port = uri.port ?? (isSecure ? 443 : 80);
    // Brackets surround IPv6 addresses.
    const written = uri.host!;
    const host = written.startsWith("[") && written.endsWith("]") ? written[1..written.length - 1] : written;
    return Origin { isSecure: isSecure, host: host.toLowerAscii(), port: port, key: `${scheme}://${host.toLowerAscii()}:${port}` };
}

function hostHeader(place: &Origin): String {
    const host = place.host.contains(":") ? `[${place.host}]` : place.host.clone();
    return place.port == (place.isSecure ? 443 : 80) ? host : `${host}:${place.port}`;
}

// Send one request to the server of a URL. A `Client` is faster for several.
export function send(url: str, request: Request): Result<Response, IoError> {
    let own = request;
    own.headers.set("Connection", "close");
    let client = Client.new();
    return client.send(url, own);
}

export function get(url: str): Result<Response, IoError> {
    return send(url, Request.new("GET", &target(url)));
}

export function post(url: str, contentType: str, body: []u8): Result<Response, IoError> {
    let request = Request.new("POST", &target(url));
    request.headers.set("Content-Type", contentType);
    request.body.append(body);
    return send(url, request);
}

// The path and query of a URL.
function target(url: str): String {
    const uri = Uri.parse(url);
    if (uri == null) { return String.from("/"); }
    const path = uri.path.isEmpty() ? "/" : uri.path;
    return uri.query == null ? path.toString() : `${path}?${uri.query!}`;
}

export struct ServerOptions implements Clone {
    // Larger bodies are refused.
    bodyLimit: usize;
    // Connections end when nothing arrives for this long, when the headers of
    // a request take longer, or when a client does not take an answer.
    timeout: Duration;
    // Stop when the process is asked to end, after answering the requests
    // that already arrived. Needs a call of `catchInterrupts`.
    stopsOnInterrupt: bool;
    // Encrypt connections with this certificate. Clients can choose HTTP/2
    // when its protocols are "h2" and "http/1.1". Without encryption, the
    // first bytes of a connection decide.
    tls: TlsServer | null;

    function new(): ServerOptions {
        return ServerOptions { bodyLimit: BODY_LIMIT, timeout: Duration.fromSeconds(60), stopsOnInterrupt: false, tls: null };
    }
}

export enum Handler {
    Plain(run: move (Request) => Response),
    Waiting(run: move (Request) => Future<Response>),
}

// What the function of a server can return: a response, or one that comes
// later.
export interface Answer {
    function handler(handle: move (Request) => Self): Handler;
}

extend Response implements Answer {
    function handler(handle: move (Request) => Response): Handler { return Handler.Plain(handle); }
}

extend Future<Response> implements Answer {
    function handler(handle: move (Request) => Future<Response>): Handler { return Handler.Waiting(handle); }
}

// What the connections of a server share.
struct Service {
    handler: Handler;
    options: ServerOptions;
    // Connections that are working on a request.
    busy: Cell<usize>;
    // The current second and its text.
    date: Cell<(i64, String)>;
    // The server ends, so connections only finish what they started.
    isLeaving: Cell<bool>;

    function writeDate(self: &Service, headers: &mut Headers): void {
        const second = unixNanoseconds() / 1000000000;
        self.date.update((known) => {
            if (known.0 != second) { *known = (second, DateTime.fromUnixSeconds(second).toHttp()); }
            headers.add("Date", &known.1);
        });
    }
}

// Answer requests until accepting connections fails. Every connection has its
// own task, and `handle` runs on the thread of the executor.
//
// An async `handle` can wait for something while other requests are answered.
// Several threads can serve one address, each with its own executor and a
// `share` of the listener.
export function serve<R extends Answer>(
    listener: AsyncListener, handle: move (Request) => R, options: ServerOptions = ServerOptions.new(),
): Future<Result<void, IoError>> {
    return accept(listener, options, R.handler(handle));
}

// The same as `serve` with a function that waits, from before `serve` took one.
export function serveAsync(
    listener: AsyncListener, options: ServerOptions, handle: move (Request) => Future<Response>,
): Future<Result<void, IoError>> {
    return accept(listener, options, Handler.Waiting(handle));
}

async function accept(listener: AsyncListener, options: ServerOptions, handler: Handler): Result<void, IoError> {
    const service = Rc.new(Service { handler: handler, options: options, busy: Cell.new(0), date: Cell.new((-1, String.new())), isLeaving: Cell.new(false) });
    let failures: u32 = 0;
    while (true) {
        // Another thread can be faster, so also the attempt itself has a limit.
        const isEndless = !service.get().options.stopsOnInterrupt;
        const attempt = isEndless ? Some(await listener.accept()) : await timeout(listener.accept(), Duration.fromMilliseconds(200));
        if (!isEndless && interrupted()) { break; }
        if (attempt == null) { continue; }
        match (attempt) {
            Ok(stream) => {
                failures = 0;
                await spawn(greet(stream, service.share()));
            },
            // A connection that broke at once, or too many open ones, is no
            // reason to stop.
            Err(error) => {
                failures += 1;
                if (failures > 100) { return Err(error); }
                await sleep(Duration.fromMilliseconds(20));
            },
        }
    }
    drop(listener);
    service.get().isLeaving.replace(true);
    for (const _ of 0..1000) {
        if (service.get().busy.get() == 0) { break; }
        await sleep(Duration.fromMilliseconds(10));
    }
    return Ok();
}

// The two kinds of connections that a server accepts.
enum Link {
    Plain(stream: AsyncStream),
    Secure(stream: AsyncTlsStream),

    async function read(self: &mut Link, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
        return match (self) { Plain(stream) => await stream.read(limit, out), Secure(stream) => await stream.read(limit, out) };
    }

    // Write every byte. The limit is for each part of a long answer.
    async function write(self: &mut Link, bytes: []u8, limit: Duration): Result<void, IoError> {
        for (const part of bytes.chunks(65536)) {
            const done = match (self) {
                Plain(stream) => await timeout(stream.write(part), limit),
                Secure(stream) => await timeout(stream.write(part), limit),
            };
            (done.okOr(IoError.TimedOut)?)?;
        }
        return Ok();
    }

    // These two return null when they have to wait, and then the context
    // knows for what.
    function tryRead(self: &mut Link, limit: usize, out: &mut Vector<u8>, context: &mut FutureContext): Result<usize, IoError> | null {
        const result = match (self) { Plain(stream) => stream.tryRead(limit, out), Secure(stream) => stream.tryRead(limit, out) };
        return self.settle(result, false, context);
    }

    function tryWrite(self: &mut Link, bytes: []u8, context: &mut FutureContext): Result<usize, IoError> | null {
        const result = match (self) { Plain(stream) => stream.tryWrite(bytes), Secure(stream) => stream.tryWrite(bytes) };
        return self.settle(result, true, context);
    }

    private function settle(self: &Link, result: Result<usize, IoError>, write: bool, context: &mut FutureContext): Result<usize, IoError> | null {
        match (&result) {
            Err(error) => { if (*error != IoError.WouldBlock) { return Some(result); } },
            Ok(_) => { return Some(result); },
        }
        match (self) {
            Plain(stream) => { const _ = stream.ready(write).poll(context); },
            Secure(stream) => { const _ = stream.ready().poll(context); },
        }
        return null;
    }
}

// A connection that no longer speaks HTTP, from `Response.upgrade` or
// `AsyncClient.upgrade`.
export struct Upgraded {
    private link: Link;
    // Bytes that arrived together with the headers.
    private received: Vector<u8>;

    // Append up to `limit` bytes. Zero means that the peer finished sending.
    async function read(self: &mut Upgraded, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
        if (!self.received.isEmpty()) { return Ok(self.takeReceived(limit, out)); }
        return await self.link.read(limit, out);
    }

    // Write every byte. The limit is for each part of long data.
    async function write(self: &mut Upgraded, bytes: []u8, limit: Duration): Result<void, IoError> {
        return await self.link.write(bytes, limit);
    }

    // Like `read`, for futures that do several things at once. Null when
    // nothing arrived yet, and then the context knows what to wait for.
    function tryRead(self: &mut Upgraded, limit: usize, out: &mut Vector<u8>, context: &mut FutureContext): Result<usize, IoError> | null {
        if (!self.received.isEmpty()) { return Some(Ok(self.takeReceived(limit, out))); }
        return self.link.tryRead(limit, out, context);
    }

    // Write what fits, or give null and tell the context what to wait for.
    function tryWrite(self: &mut Upgraded, bytes: []u8, context: &mut FutureContext): Result<usize, IoError> | null {
        return self.link.tryWrite(bytes, context);
    }

    private function takeReceived(self: &mut Upgraded, limit: usize, out: &mut Vector<u8>): usize {
        const count = limit.min(self.received.length);
        out.append(self.received[..count]);
        self.received.removeRange(0, count);
        return count;
    }
}

// Encrypt a connection when that is wanted, and find out which version it
// speaks.
async function greet(stream: AsyncStream, service: Rc<Service>): void {
    const options = &service.get().options;
    if (options.tls == null) { return await connection(Link.Plain(stream), service); }
    const attempt = await timeout(AsyncTlsStream.accept(stream, options.tls!.share()), options.timeout);
    if (attempt == null) { return; }
    match (attempt) {
        Ok(secure) => {
            const isNew = secure.protocol() == "h2";
            if (isNew) { await multiplexed(Link.Secure(secure), Vector.new(), service); } else { await connection(Link.Secure(secure), service); }
        },
        Err(_) => {},
    }
}

// A request that a stream of HTTP/2 waits for.
struct Running {
    stream: u32;
    isHead: bool;
    response: Future<Response>;
}

// Serves one connection of HTTP/2. Everything happens in one task: reading,
// the functions that answer, and writing.
struct Multiplexer {
    // The functions can refer to the service, so they are destroyed first.
    running: Vector<Running>;
    sending: Vector<Sending>;
    engine: Http2;
    link: Link;
    service: Rc<Service>;
    // Answers that are not sent yet.
    unsent: usize;
    deadline: i64;

    // Do what is possible, and return whether the connection is over.
    function step(self: &mut Multiplexer, context: &mut FutureContext): bool {
        while (true) {
            const wrote = self.write(context);
            if (wrote == null || self.engine.isOver && self.engine.output.isEmpty()) { return true; }
            let progress = wrote!;
            // Whoever does not take answers gets no new ones.
            if (!self.engine.isOver && self.engine.output.length < 1048576 && self.running.length < 200) {
                const count = self.link.tryRead(65536, &mut self.engine.input, context);
                if (count != null) {
                    if ((count.ok() ?? 0) == 0) { return true; }
                    progress = true;
                    self.receive();
                }
            }
            if (self.poll(context)) { progress = true; }
            if (self.pump(context)) { progress = true; }
            if (progress) {
                self.deadline = -1;
                continue;
            }
            return self.isIdle(context);
        }
        return true;
    }

    // Whether nothing happened for too long.
    private function isIdle(self: &mut Multiplexer, context: &mut FutureContext): bool {
        const now = unsafe { doom_rt_time(true) };
        if (self.deadline < 0) { self.deadline = now + self.service.get().options.timeout.nanoseconds; }
        // Waiting for the next part of a body is fine, but not for a client
        // that takes nothing.
        let works = !self.running.isEmpty();
        for (const item of &self.sending) { if (self.engine.waiting(item.stream) == 0) { works = true; } }
        if (!works && now >= self.deadline) { return true; }
        // The end of the server is no event, so look for it now and then.
        const stops = self.service.get().options.stopsOnInterrupt;
        if (stops && self.service.get().isLeaving.get()) { self.engine.leave(); }
        if (!works) { context.wakeAt(self.deadline); }
        if (stops) { context.wakeAt(now + 200000000); }
        return !self.engine.output.isEmpty() && self.write(context) == null;
    }

    // Returns whether something was sent, and null when the connection broke.
    private function write(self: &mut Multiplexer, context: &mut FutureContext): bool | null {
        let progress = false;
        while (true) {
            self.engine.fill(262144);
            if (self.engine.output.isEmpty()) { break; }
            let done: usize = 0;
            while (done < self.engine.output.length) {
                const count = self.link.tryWrite(self.engine.output[done..], context);
                if (count == null) {
                    self.engine.output.removeRange(0, done);
                    return Some(progress);
                }
                match (count) { Ok(size) => { done += size; }, Err(_) => { return null; } }
                progress = true;
            }
            self.engine.output.clear();
        }
        // Everything is on its way, so a server that ends need not wait.
        if (self.unsent > 0 && !self.engine.isBusy()) { self.settle(self.unsent); }
        return Some(progress);
    }

    private function settle(self: &mut Multiplexer, count: usize): void {
        self.service.get().busy.update((busy) => { *busy -= count; });
        self.unsent -= count;
    }

    private function receive(self: &mut Multiplexer): void {
        while (true) {
            const event = self.engine.next();
            if (event == null) { return; }
            match (event!) {
                Message(stream, headers, body) => { self.start(stream, headers, body); },
                TooLarge(stream) => { const _ = self.engine.respond(stream, 413, &Headers.new(), Vector.from(reason(413).bytes())); },
                // Nobody waits for the answer any more.
                Reset(stream, _) => {
                    for (const i of 0..self.running.length) {
                        if (self.running[i].stream != stream) { continue; }
                        self.running.removeAt(i);
                        self.service.get().busy.update((busy) => { *busy -= 1; });
                        break;
                    }
                },
            }
        }
    }

    private function start(self: &mut Multiplexer, stream: u32, headers: Headers, body: Vector<u8>): void {
        let own = headers;
        const method = String.from(own.get(":method") ?? "");
        const target = String.from(own.get(":path") ?? "");
        for (const name of [":method", ":path", ":scheme"]) { own.remove(*name); }
        const isHead = method == "HEAD";
        const request = Request { method: method, target: target, headers: own, body: body };
        // The futures can refer to the service, which this connection owns
        // until after they are destroyed.
        const shared = unsafe { &*(self.service.get() as *const Service) };
        shared.busy.update((busy) => { *busy += 1; });
        match (&shared.handler) {
            Plain(run) => { self.answer(stream, isHead, run(request)); },
            Waiting(run) => { self.running.push(Running { stream: stream, isHead: isHead, response: run(request) }); },
        }
    }

    // Continue the functions that wait, and send the answers of the others.
    private function poll(self: &mut Multiplexer, context: &mut FutureContext): bool {
        let progress = false;
        let at: usize = 0;
        while (at < self.running.length) {
            const response = self.running[at].response.poll(context);
            if (response == null) {
                at += 1;
                continue;
            }
            const done = self.running.removeAt(at);
            self.answer(done.stream, done.isHead, response!);
            progress = true;
        }
        return progress;
    }

    // Move parts of bodies to the connection.
    private function pump(self: &mut Multiplexer, context: &mut FutureContext): bool {
        let progress = false;
        let at: usize = 0;
        while (at < self.sending.length) {
            const item = &mut self.sending[at];
            const (stream, pipe) = (item.stream, item.pipe.share());
            const waiting = self.engine.waiting(stream);
            // The client does not want the rest.
            if (waiting == null) {
                self.sending.removeAt(at);
                continue;
            }
            at += 1;
            if (waiting! >= 65536) { continue; }
            const own = pipe.get();
            if (!own.isDone.get()) { item.work.poll(context); }
            const bytes = own.bytes.replace(Vector.new());
            if (!bytes.isEmpty()) {
                self.engine.append(stream, &bytes);
                own.taken.notifyAll();
                progress = true;
            }
            if (!own.isDone.get()) { continue; }
            if (own.hasFailed.get()) { self.engine.cancel(stream); } else { self.engine.end(stream); }
            at -= 1;
            self.sending.removeAt(at);
            progress = true;
        }
        return progress;
    }

    private function answer(self: &mut Multiplexer, stream: u32, isHead: bool, response: Response): void {
        let own = response;
        self.unsent += 1;
        if (own.headers.get("Date") == null) { self.service.get().writeDate(&mut own.headers); }
        // One stream cannot take over the whole connection.
        if (own.headers.successor.isSome()) { own = Response.new(501); }
        const hasBody = own.status >= 200 && own.status != 204 && own.status != 304;
        const isStream = own.isStream();
        const next = takeSource(&mut own, isHead);
        if (next != null) {
            if (!self.engine.begin(stream, own.status, &own.headers)) {
                const _ = self.engine.respond(stream, 500, &Headers.new(), Vector.new());
                return;
            }
            const pipe = Rc.new(Pipe { bytes: Cell.new(Vector.new()), isDone: Cell.new(false), hasFailed: Cell.new(false), taken: Signal.new() });
            self.sending.push(Sending { work: fillPipe(next!, pipe.share()), pipe: pipe, stream: stream });
            return;
        }
        if (hasBody && !isStream && own.headers.get("Content-Length") == null) { own.headers.add("Content-Length", `${own.body.length}`); }
        if (isHead || !hasBody) { own.body.clear(); }
        if (!self.engine.respond(stream, own.status, &own.headers, own.body)) {
            const _ = self.engine.respond(stream, 500, &Headers.new(), Vector.new());
        }
    }

    function drop(self: &mut Multiplexer): void {
        const count = self.running.length + self.unsent;
        self.service.get().busy.update((busy) => { *busy -= count; });
    }
}

function multiplexed(link: Link, received: Vector<u8>, service: Rc<Service>): Future<void> {
    let engine = Http2.server(service.get().options.bodyLimit);
    engine.input = received;
    let connection = Multiplexer { running: Vector.new(), sending: Vector.new(), engine: engine, link: link, service: service, unsent: 0, deadline: -1 };
    connection.receive();
    return unsafe { Future.fromStep(move (context) => connection.step(context) ? Some() : null) };
}

async function connection(link: Link, service: Rc<Service>): void {
    let own = link;
    const shared = service.get();
    let reader = Reader.new(shared.options.bodyLimit);
    // Answers to requests that arrived together leave together.
    let out = Vector<u8>.new();
    let closed = false;
    let isFirst = true;
    // When the headers of a request must be complete, or -1 before the first
    // of their bytes. Otherwise a client could send one byte now and then.
    let deadline: i64 = -1;
    while (true) {
        if (isFirst && reader.buffer.asSlice().startsWith("PRI * HTTP/2.0\r\n\r\n".bytes())) {
            return await multiplexed(own, reader.buffer, service);
        }
        const next = reader.next(false, false, closed);
        const failed = next.isErr();
        const message = next.ok() ?? null;
        if (message == null) {
            if (failed) {
                const _ = refuse(&mut out, reader.isTooLarge ? 413 : 400);
            } else if (reader.expects) {
                reader.expects = false;
                out.append("HTTP/1.1 100 Continue\r\n\r\n".bytes());
            }
            if (!out.isEmpty()) {
                const sent = await own.write(&out, shared.options.timeout);
                if (sent.isErr()) { return; }
                out.clear();
            }
            if (failed || closed) { return; }
            let limit = shared.options.timeout;
            if (reader.message.isSome() || reader.buffer.isEmpty()) {
                deadline = -1;
            } else {
                const now = unsafe { doom_rt_time(true) };
                if (deadline < 0) { deadline = now.saturatingAdd(limit.nanoseconds); }
                limit = Duration.fromNanoseconds((deadline - now).max(0));
            }
            const count = await timeout(own.read(16384, &mut reader.buffer), limit);
            // Nobody waits for the answer of an idle connection.
            if (count == null) { return; }
            closed = (count.ok() ?? 0) == 0;
            continue;
        }
        isFirst = false;
        deadline = -1;
        const isOld = message.start().endsWith("HTTP/1.0");
        const request = parseRequest(message!);
        let keep = request != null && !isOld;
        if (request == null) {
            const _ = refuse(&mut out, 400);
        } else {
            const isHead = request.method == "HEAD";
            if (closes(&request.headers)) { keep = false; }
            shared.busy.update((count) => { *count += 1; });
            let response = Response.new(500);
            match (&shared.handler) {
                Plain(run) => { response = run(request!); },
                Waiting(run) => { response = await run(request!); },
            }
            const successor = takeSuccessor(&mut response);
            if (successor != null) {
                if (response.headers.get("Date") == null) { shared.writeDate(&mut response.headers); }
                const isFine = !isOld && response.status == 101 && response.write(&mut out).isOk();
                if (!isFine) { const _ = refuse(&mut out, 500); }
                const sent = await own.write(&out, shared.options.timeout);
                // The server does not wait for these when it ends.
                shared.busy.update((count) => { *count -= 1; });
                if (!isFine || sent.isErr()) { return; }
                return await successor!(Upgraded { link: own, received: reader.buffer });
            }
            if (!keep) { response.headers.set("Connection", "close"); }
            if (response.headers.get("Date") == null) { shared.writeDate(&mut response.headers); }
            if (isHead) {
                if (!response.isStream()) { response.headers.set("Content-Length", `${response.body.length}`); }
                response.body.clear();
            }
            const next = takeSource(&mut response, isHead);
            const isChunked = next != null && !isOld && response.headers.get("Content-Length") == null;
            if (next != null && isOld) { keep = false; }
            if (isChunked) { response.headers.set("Transfer-Encoding", "chunked"); }
            const start = out.length;
            if (response.write(&mut out).isErr()) {
                out.truncate(start);
                const _ = refuse(&mut out, 500);
                keep = false;
            } else if (next != null) {
                const sent = await sendParts(&mut own, &mut out, next!, &response, isChunked, shared.options.timeout);
                if (sent.isErr()) { keep = false; }
                if (sent.isErr() || !keep) {
                    shared.busy.update((count) => { *count -= 1; });
                    return;
                }
            }
            shared.busy.update((count) => { *count -= 1; });
        }
        if (!keep || out.length > 65536) {
            const sent = await own.write(&out, shared.options.timeout);
            if (sent.isErr() || !keep) { return; }
            out.clear();
        }
    }
}

// Take the function that gets the connection after a response, if it has one.
function takeSuccessor(response: &mut Response): Takeover | null {
    const successor = &response.headers.successor;
    return successor == null ? null : successor!.run.get().with((run) => run.take());
}

// Take the function that gives the body of a response, if it has one that the
// client gets.
function takeSource(response: &mut Response, isHead: bool): NextPart | null {
    const source = &response.headers.source;
    if (source == null) { return null; }
    const next = source!.next.get().with((next) => next.take());
    const hasBody = response.status >= 200 && response.status != 204 && response.status != 304;
    return isHead || !hasBody ? null : next;
}

// Send the head in `out` and then the parts of a body. An error means that
// the connection cannot be used any more.
async function sendParts(
    link: &mut Link, out: &mut Vector<u8>, next: NextPart, response: &Response, isChunked: bool, limit: Duration,
): Result<void, IoError> {
    const length = response.headers.get("Content-Length");
    let body = Outgoing { missing: length == null ? null : length!.parseU64(), isChunked: isChunked, isDone: false };
    while (true) {
        // What is there already should not wait for the next part.
        (await link.write(out, limit))?;
        out.clear();
        if (body.isDone) { return Ok(); }
        body.add((await next())?, out)?;
    }
}

// Writes the parts of a body in the form that its headers announce.
struct Outgoing {
    // What the length still demands.
    missing: u64 | null;
    isChunked: bool;
    isDone: bool;

    function new(headers: &Headers): Result<Outgoing, IoError> {
        const length = headers.get("Content-Length");
        const missing = length == null ? null : Some(length!.parseU64().okOr(IoError.InvalidInput)?);
        return Ok(Outgoing { missing: missing, isChunked: length == null, isDone: false });
    }

    function add(self: &mut Outgoing, part: Vector<u8> | null, out: &mut Vector<u8>): Result<void, IoError> {
        if (part == null) {
            if ((self.missing ?? 0) > 0) { return Err(IoError.InvalidData); }
            if (self.isChunked) { out.append("0\r\n\r\n".bytes()); }
            self.isDone = true;
            return Ok();
        }
        if (self.missing != null) {
            if (part.length as u64 > self.missing!) { return Err(IoError.InvalidData); }
            self.missing = self.missing! - part.length as u64;
        }
        // An empty chunk would be the end.
        if (part.isEmpty()) { return Ok(); }
        if (self.isChunked) { out.append(`${part.length.toBase(16)}\r\n`.bytes()); }
        out.append(&part);
        if (self.isChunked) { out.append("\r\n".bytes()); }
        return Ok();
    }
}

// What a stream of HTTP/2 gets from a function that gives its body.
struct Pipe {
    bytes: Cell<Vector<u8>>;
    isDone: Cell<bool>;
    hasFailed: Cell<bool>;
    taken: Signal;
}

async function fillPipe(next: NextPart, pipe: Rc<Pipe>): void {
    const own = pipe.get();
    while (true) {
        match (await next()) {
            Ok(part) => {
                if (part == null) { break; }
                if (part!.isEmpty()) { continue; }
                own.bytes.replace(part!);
            },
            Err(_) => {
                own.hasFailed.replace(true);
                break;
            },
        }
        await own.taken.wait();
    }
    own.isDone.replace(true);
}

// A body of HTTP/2 that is sent part by part.
struct Sending {
    work: Future<void>;
    pipe: Rc<Pipe>;
    stream: u32;
}

function refuse(out: &mut Vector<u8>, status: u16): Result<void, IoError> {
    let response = Response.text(status, reason(status));
    response.headers.set("Connection", "close");
    return response.write(out);
}
