// HTTP/1.1 messages, a client, and a server.
//
// The client also speaks HTTPS, see std/tls for the systems that support it.
// The server does not, so put a proxy in front of it.
import { AsyncListener, AsyncStream, sleep, spawn, timeout } from "./async.dm";
import { Cell, Rc } from "./box.dm";
import { gunzip } from "./compress.dm";
import { FromJson, Json, ToJson } from "./json.dm";
import { TcpStream } from "./net.dm";
import { IoError } from "./os.dm";
import { findBytes } from "./core/text.dm";
import { drop } from "./memory.dm";
import { interrupted } from "./process.dm";
import { DateTime, Duration, unixNanoseconds } from "./time.dm";
import { TlsStream } from "./tls.dm";
import { resolveUri, Uri } from "./uri.dm";

// Larger heads are rejected.
const HEAD_LIMIT: usize = 65536;
export const BODY_LIMIT: usize = 67108864;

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

    function new(): Headers {
        return Headers { text: String.new(), items: Vector.new() };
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
    if (hasBody && headers.get("Content-Length") == null) {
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
    // For clients: whether bytes arrived, and whether the connection can be
    // used for another request.
    started: bool;
    reusable: bool;
    // For servers: the client waits for permission to send the body, and the
    // body was too large.
    expects: bool;
    isTooLarge: bool;

    function new(limit: usize): Reader {
        return Reader { buffer: Vector.new(), used: 0, seen: 0, message: null, framing: Framing.Chunked, limit: limit, started: false, reusable: false,
            expects: false, isTooLarge: false,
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
        if (!finished) { return Ok(None); }
        self.buffer.removeRange(0, self.used);
        self.used = 0;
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
        const headers = Headers { text: text, items: items };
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
            self.isTooLarge = count > self.limit - self.message!.body.length.min(self.limit);
            if (self.isTooLarge) { return Err(IoError.InvalidData); }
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
    if (parts.next() != null || !isName(method) || target.isEmpty() || !version.startsWith("HTTP/1.")) { return null; }
    const (method, target) = (String.from(method), String.from(target));
    return Request { method: method, target: target, headers: message.headers, body: message.body };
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
            const status = parseStatus(message!.start());
            if (status == null) { return Err(IoError.InvalidData); }
            // Interim responses come before the real one.
            if (status! < 200) { continue; }
            const whole = message!;
            reader.reusable = !closed && whole.start().startsWith("HTTP/1.1") && !sameName(whole.headers.get("Connection") ?? "", "close");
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

export struct ServerOptions implements Clone {
    // Larger bodies are refused.
    bodyLimit: usize;
    // Connections end when nothing arrives for this long.
    timeout: Duration;
    // Stop when the process is asked to end, after answering the requests
    // that already arrived. Needs a call of `catchInterrupts`.
    stopsOnInterrupt: bool;

    function new(): ServerOptions {
        return ServerOptions { bodyLimit: BODY_LIMIT, timeout: Duration.fromSeconds(60), stopsOnInterrupt: false };
    }
}

enum Handler {
    Plain(run: move (Request) => Response),
    Waiting(run: move (Request) => Future<Response>),
}

// What the connections of a server share.
struct Service {
    handler: Handler;
    options: ServerOptions;
    // Connections that are working on a request.
    busy: Cell<usize>;
    // The current second and its text.
    date: Cell<(i64, String)>;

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
export function serve(listener: AsyncListener, handle: move (Request) => Response): Future<Result<void, IoError>> {
    return accept(listener, ServerOptions.new(), Handler.Plain(handle));
}

// Like `serve`, for functions that wait for something. Other requests are
// answered in the meantime. Several threads can serve one address, each with
// its own executor and a `share` of the listener.
export function serveAsync(
    listener: AsyncListener, options: ServerOptions, handle: move (Request) => Future<Response>,
): Future<Result<void, IoError>> {
    return accept(listener, options, Handler.Waiting(handle));
}

async function accept(listener: AsyncListener, options: ServerOptions, handler: Handler): Result<void, IoError> {
    const service = Rc.new(Service { handler: handler, options: options, busy: Cell.new(0), date: Cell.new((-1, String.new())) });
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
                await spawn(connection(stream, service.share()));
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
    for (const _ of 0..1000) {
        if (service.get().busy.get() == 0) { break; }
        await sleep(Duration.fromMilliseconds(10));
    }
    return Ok();
}

async function connection(stream: AsyncStream, service: Rc<Service>): void {
    let own = stream;
    const shared = service.get();
    let reader = Reader.new(shared.options.bodyLimit);
    // Answers to requests that arrived together leave together.
    let out = Vector<u8>.new();
    let closed = false;
    while (true) {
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
                const sent = await own.write(&out);
                if (sent.isErr()) { return; }
                out.clear();
            }
            if (failed || closed) { return; }
            const count = await timeout(own.read(16384, &mut reader.buffer), shared.options.timeout);
            // Nobody waits for the answer of an idle connection.
            if (count == null) { return; }
            closed = (count.ok() ?? 0) == 0;
            continue;
        }
        const isOld = message.start().endsWith("HTTP/1.0");
        const request = parseRequest(message!);
        let keep = request != null && !isOld;
        if (request == null) {
            const _ = refuse(&mut out, 400);
        } else {
            const isHead = request.method == "HEAD";
            if (sameName(request.headers.get("Connection") ?? "", "close")) { keep = false; }
            shared.busy.update((count) => { *count += 1; });
            let response = Response.new(500);
            match (&shared.handler) {
                Plain(run) => { response = run(request!); },
                Waiting(run) => { response = await run(request!); },
            }
            if (!keep) { response.headers.set("Connection", "close"); }
            if (response.headers.get("Date") == null) { shared.writeDate(&mut response.headers); }
            if (isHead) {
                response.headers.set("Content-Length", `${response.body.length}`);
                response.body.clear();
            }
            const start = out.length;
            if (response.write(&mut out).isErr()) {
                out.truncate(start);
                const _ = refuse(&mut out, 500);
                keep = false;
            }
            shared.busy.update((count) => { *count -= 1; });
        }
        if (!keep || out.length > 65536) {
            const sent = await own.write(&out);
            if (sent.isErr() || !keep) { return; }
            out.clear();
        }
    }
}

function refuse(out: &mut Vector<u8>, status: u16): Result<void, IoError> {
    let response = Response.text(status, reason(status));
    response.headers.set("Connection", "close");
    return response.write(out);
}
