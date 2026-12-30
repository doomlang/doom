// HTTP/1.1 messages, a client, and a server.
//
// The client also speaks HTTPS, see std/tls for the systems that support it.
// The server does not, so put a proxy in front of it.
import { AsyncListener, AsyncStream, spawn } from "./async.dm";
import { Rc } from "./box.dm";
import { gunzip } from "./compress.dm";
import { FromJson, Json, ToJson } from "./json.dm";
import { TcpStream } from "./net.dm";
import { IoError } from "./os.dm";
import { SliceIterator } from "./core/iterators.dm";
import { Duration } from "./time.dm";
import { TlsStream } from "./tls.dm";
import { resolveUri, Uri } from "./uri.dm";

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

    // Replace all headers with a name by one.
    function set(self: &mut Headers, name: str, value: str): void {
        self.remove(name);
        self.add(name, value);
    }

    function remove(self: &mut Headers, name: str): void {
        let at: usize = 0;
        while (at < self.items.length) {
            if (sameName(&self.items[at].0, name)) { self.items.removeAt(at); } else { at += 1; }
        }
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

export struct Request implements Clone {
    method: String;
    // Path and query, such as "/search?q=doom".
    target: String;
    headers: Headers;
    body: Vector<u8>;

    function new(method: str, target: str): Request {
        return Request { method: String.from(method), target: String.from(target), headers: Headers.new(), body: Vector.new() };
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

    function encode(self: &Request): Result<Vector<u8>, IoError> {
        const clean = isName(&self.method) && self.target.length > 0 && self.target.bytes().every((byte) => *byte > 32 && *byte != 127);
        if (!clean) { return Err(IoError.InvalidInput); }
        return encode(`${self.method} ${self.target} HTTP/1.1\r\n`, &self.headers, &self.body, true);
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

    function encode(self: &Response): Result<Vector<u8>, IoError> {
        const hasBody = self.status >= 200 && self.status != 204 && self.status != 304;
        return encode(`HTTP/1.1 ${self.status} ${reason(self.status)}\r\n`, &self.headers, &self.body, hasBody);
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
    // For clients: whether bytes arrived, and whether the connection can be
    // used for another request.
    started: bool;
    reusable: bool;

    function new(limit: usize): Reader {
        return Reader { buffer: Vector.new(), used: 0, message: null, framing: Framing.Chunked, limit: limit, started: false, reusable: false };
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
    // Open connections by scheme, host, and port.
    private idle: Map<String, Connection>;

    function new(): Client {
        let headers = Headers.new();
        headers.set("User-Agent", "doom");
        headers.set("Accept", "*/*");
        return Client {
            timeout: Duration.fromSeconds(30), redirects: 10, bodyLimit: BODY_LIMIT, headers: headers, idle: Map.new(),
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

    // Send a request and wait for the response. Bodies that the server
    // compressed with gzip are restored.
    function send(self: &mut Client, url: str, request: Request): Result<Response, IoError> {
        let next = request;
        let address = url.toString();
        for (const count of 0..self.redirects + 1) {
            const response = self.exchange(&address, &next)?;
            const place = response.headers.get("Location");
            const isRedirect = response.status >= 301 && response.status <= 303 || response.status == 307 || response.status == 308;
            if (!isRedirect || place == null || count == self.redirects) { return Ok(response); }
            const following = resolveUri(&address, place!);
            // Nobody should be led from an encrypted page to an open one.
            if (following == null || address.startsWith("https:") && !following!.startsWith("https:")) { return Ok(response); }
            if (response.status == 303 && next.method != "HEAD" || response.status < 303 && next.method == "POST") {
                next.method = String.from("GET");
                next.body.clear();
                for (const name of ["Content-Type", "Content-Length", "Transfer-Encoding"]) { next.headers.remove(*name); }
            }
            if (origin(&address) != origin(&following!)) {
                // These belong to the first server only.
                for (const name of ["Authorization", "Cookie", "Host"]) { next.headers.remove(*name); }
            }
            next.target = target(&following!);
            address = following!;
        }
        return Err(IoError.InvalidData);
    }

    private function exchange(self: &mut Client, url: str, request: &Request): Result<Response, IoError> {
        const place = origin(url);
        if (place == null) { return Err(IoError.InvalidInput); }
        const place = place!;
        let own = request.clone();
        if (request.headers.get("Host") == null) { own.headers.set("Host", &hostHeader(&place)); }
        for (const (name, value) of self.headers.iterate()) { if (own.headers.get(name) == null) { own.headers.add(name, value); } }
        const unpacks = own.headers.get("Accept-Encoding") == null;
        if (unpacks) { own.headers.set("Accept-Encoding", "gzip"); }
        const bytes = own.encode()?;
        const isHead = own.method == "HEAD";
        const known = self.idle.remove(&place.key);
        if (known != null) {
            let connection = known!;
            let reader = Reader.new(self.bodyLimit);
            match (self.attempt(&mut connection, &mut reader, &bytes, isHead)) {
                Ok(response) => { return self.finish(&place, connection, &reader, response, unpacks); },
                // The server may have closed the connection in the meantime. A
                // request that could change something is not sent twice after
                // an answer began.
                Err(error) => { if (reader.started || error == IoError.TimedOut || !isRepeatable(&own.method)) { return Err(error); } },
            }
        }
        let connection = self.connect(&place)?;
        let reader = Reader.new(self.bodyLimit);
        const response = self.attempt(&mut connection, &mut reader, &bytes, isHead)?;
        return self.finish(&place, connection, &reader, response, unpacks);
    }

    private function connect(self: &Client, place: &Origin): Result<Connection, IoError> {
        let stream = TcpStream.connectWithin(&place.host, place.port, self.timeout)?;
        stream.setTimeout(self.timeout)?;
        return Ok(place.isSecure ? Connection.Secure(TlsStream.over(stream, &place.host)?) : Connection.Plain(stream));
    }

    private function attempt(self: &Client, connection: &mut Connection, reader: &mut Reader, bytes: []u8, isHead: bool): Result<Response, IoError> {
        connection.write(bytes)?;
        let closed = false;
        while (true) {
            const message = reader.next(true, isHead, closed)?;
            if (message == null) {
                if (closed) { return Err(IoError.ConnectionReset); }
                closed = connection.read(&mut reader.buffer)? == 0;
                reader.started = reader.started || !closed;
                continue;
            }
            const status = parseStatus(&message!.start);
            if (status == null) { return Err(IoError.InvalidData); }
            // Interim responses come before the real one.
            if (status! < 200) { continue; }
            const whole = message!;
            reader.reusable = !closed && whole.start.startsWith("HTTP/1.1") && !sameName(whole.headers.get("Connection") ?? "", "close");
            return Ok(Response { status: status!, headers: whole.headers, body: whole.body });
        }
    }

    private function finish(
        self: &mut Client, place: &Origin, connection: Connection, reader: &Reader, response: Response, unpacks: bool,
    ): Result<Response, IoError> {
        // Bytes after the response would be taken for the next one.
        if (reader.reusable && reader.buffer.isEmpty()) { self.idle.set(place.key.clone(), connection); }
        let own = response;
        if (unpacks && !own.body.isEmpty() && sameName(own.headers.get("Content-Encoding") ?? "", "gzip")) {
            own.body = gunzip(&own.body, self.bodyLimit).mapErr((_) => IoError.InvalidData)?;
            own.headers.remove("Content-Encoding");
            own.headers.remove("Content-Length");
        }
        return Ok(own);
    }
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
