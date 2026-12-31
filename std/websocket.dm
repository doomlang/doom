// WebSockets, for messages in both directions over one connection, following
// RFC 6455. Compression is not supported.
//
//     let socket = WebSocket.connect("wss://example.com/chat")?;
//     socket.send("hello")?;
//     const answer = socket.receive()?;
//
// A server of `std/http` answers a request with `upgradeWebSocket`, and any
// number of connections share a thread. Without `std/http`, accept connections
// with `std/net` and give each one to a thread that calls `WebSocket.accept`.
import { spawn, timeout } from "./async.dm";
import { encode } from "./base64.dm";
import { Cell, Rc } from "./box.dm";
import { FutureContext, Waker } from "./core/future.dm";
import { sha1 } from "./hash.dm";
import { AsyncClient, Headers, Request, Response, Upgraded } from "./http.dm";
import { replace, swap } from "./memory.dm";
import { TcpStream } from "./net.dm";
import { IoError } from "./os.dm";
import { secureBytes } from "./random.dm";
import { Arc, Mutex } from "./sync.dm";
import { Duration } from "./time.dm";
import { TlsStream } from "./tls.dm";
import { Uri } from "./uri.dm";

const HEAD_LIMIT: usize = 16384;
extern "C" {
    function doom_rt_time(monotonic: bool): i64;
}

const GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";

const CONTINUATION: u8 = 0;
const TEXT: u8 = 1;
const BINARY: u8 = 2;
const CLOSE: u8 = 8;
const PING: u8 = 9;
const PONG: u8 = 10;

export enum WebSocketMessage implements Clone {
    Text(text: String),
    Binary(bytes: Vector<u8>),
}

enum Transport {
    Plain(stream: TcpStream),
    Secure(stream: TlsStream),
}

// What received bytes mean for the connection.
enum Event {
    // More bytes are needed.
    Waiting,
    Message(message: WebSocketMessage),
    Ping(bytes: Vector<u8>),
    // The other side closes the connection, with the code to repeat.
    Closed(code: Vector<u8>),
    // The other side broke the rules, with the code that tells it so.
    Broken(code: u16),
}

struct Frame {
    kind: u8;
    isLast: bool;
    bytes: Vector<u8>;
}

// Finds messages in received bytes.
struct Decoder {
    buffer: Vector<u8>;
    isClient: bool;
    // The parts of a message so far, and its kind.
    message: Vector<u8>;
    kind: u8;

    function new(isClient: bool): Decoder {
        return Decoder { buffer: Vector.new(), isClient: isClient, message: Vector.new(), kind: CONTINUATION };
    }

    function next(self: &mut Decoder, limit: usize): Event {
        while (true) {
            const found = match (self.frame(limit)) { Ok(frame) => frame, Err(code) => return Event.Broken(code) };
            if (found == null) { return Event.Waiting; }
            const frame = found!;
            match (frame.kind) {
                PING => return Event.Ping(frame.bytes),
                PONG => { continue; },
                CLOSE => {
                    if (frame.bytes.length == 1) { return Event.Broken(1002); }
                    return Event.Closed(Vector.from(frame.bytes[..frame.bytes.length.min(2)]));
                },
                _ => {},
            }
            // The first frame has the kind, and the others continue it.
            if ((frame.kind == CONTINUATION) != (self.kind != CONTINUATION)) { return Event.Broken(1002); }
            if (frame.kind != CONTINUATION) { self.kind = frame.kind; }
            self.message.append(&frame.bytes);
            if (!frame.isLast) { continue; }
            const kind = replace(&mut self.kind, CONTINUATION);
            const message = replace(&mut self.message, Vector.new());
            if (kind == BINARY) { return Event.Message(WebSocketMessage.Binary(message)); }
            const text = String.fromUtf8(&message);
            return text == null ? Event.Broken(1007) : Event.Message(WebSocketMessage.Text(text!));
        }
    }

    // Take one frame from the buffer. Null when more bytes are needed, and an
    // error is a code for the other side.
    private function frame(self: &mut Decoder, limit: usize): Result<Frame | null, u16> {
        if (self.buffer.length < 2) { return Ok(null); }
        const (first, second) = (self.buffer[0], self.buffer[1]);
        const kind = first & 15;
        const isLast = (first & 0x80) != 0;
        const short = (second & 0x7F) as usize;
        const isControl = kind >= CLOSE;
        const isKnown = kind <= BINARY || isControl && kind <= PONG;
        const isMasked = (second & 0x80) != 0;
        if (!isKnown || (first & 0x70) != 0 || isControl && (!isLast || short > 125) || isMasked == self.isClient) { return Err(1002); }
        const size: usize = short == 126 ? 2 : short == 127 ? 8 : 0;
        if (self.buffer.length < 2 + size) { return Ok(null); }
        let length: u64 = size == 0 ? short as u64 : 0;
        for (const i of 0..size) { length = length << 8 | self.buffer[2 + i] as u64; }
        if (length > limit.saturatingSub(self.message.length) as u64 && !isControl) { return Err(1009); }
        const start = 2 + size + (isMasked ? 4 : 0);
        const end = start + length as usize;
        if (self.buffer.length < end) { return Ok(null); }
        let bytes = Vector.from(self.buffer[start..end]);
        if (isMasked) { for (const i of 0..bytes.length) { bytes[i] ^= self.buffer[start - 4 + i % 4]; } }
        self.buffer.removeRange(0, end);
        return Ok(Some(Frame { kind, isLast, bytes }));
    }
}

// Append the bytes of a frame.
function encodeFrame(out: &mut Vector<u8>, kind: u8, bytes: []u8, isClient: bool): Result<void, IoError> {
    // Nobody may guess the masks, because they keep the bytes of a message
    // from looking like something else to a proxy.
    let key: [u8; 4] = [0; 4];
    if (isClient) { secureBytes(&mut key)?; }
    out.reserve(bytes.length + 14);
    out.push(0x80 | kind);
    const mask: u8 = isClient ? 0x80 : 0;
    const length = bytes.length as u64;
    if (length < 126) {
        out.push(mask | length as u8);
    } else {
        const size = length < 65536 ? 2 : 8;
        out.push(mask | (size == 2 ? 126 : 127));
        for (const i of (0..size).reverse()) { out.push((length >> (i * 8) & 255) as u8); }
    }
    if (!isClient) {
        out.append(bytes);
        return Ok();
    }
    out.append(&key);
    for (const i of 0..bytes.length) { out.push(bytes[i] ^ key[i % 4]); }
    return Ok();
}

export struct WebSocket {
    // The largest message to accept, 16 MiB unless changed.
    limit: usize;
    // What the client asked for, for servers.
    target: String;
    headers: Headers;
    private transport: Transport;
    private decoder: Decoder;
    private closed: bool;

    // Connect to a `ws` or `wss` address.
    function connect(url: str): Result<WebSocket, IoError> {
        const uri = Uri.parse(url).okOr(IoError.InvalidInput)?;
        const isSecure = uri.scheme == "wss";
        if (!isSecure && uri.scheme != "ws") { return Err(IoError.InvalidInput); }
        const name = uri.host.okOr(IoError.InvalidInput)?;
        const port = uri.port ?? (isSecure ? 443 : 80);
        const stream = TcpStream.connect(name, port)?;
        const transport = isSecure ? Transport.Secure(TlsStream.over(stream, name)?) : Transport.Plain(stream);
        let socket = WebSocket.over(transport, true);
        let nonce: [u8; 16] = [0; 16];
        secureBytes(&mut nonce)?;
        const key = encode(&nonce);
        const path = uri.path.isEmpty() ? "/" : uri.path;
        const query = uri.query == null ? String.new() : `?${uri.query!}`;
        const host = uri.port == null ? name.toString() : `${name}:${port}`;
        // Line breaks would add headers of their own.
        const isPlain = [path, &query, &host].iterate().every((part) => part.bytes().every((byte) => *byte > 32 && *byte != 127));
        if (!isPlain) { return Err(IoError.InvalidInput); }
        const upgrade = "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13";
        socket.write(`GET ${path}${query} HTTP/1.1\r\nHost: ${host}\r\n${upgrade}\r\nSec-WebSocket-Key: ${key}\r\n\r\n`.bytes())?;
        const status = socket.readHead()?;
        const agrees = status.startsWith("HTTP/1.1 101") && socket.headers.get("Sec-WebSocket-Accept") == Some(acceptance(&key).asStr());
        return agrees ? Ok(socket) : Err(IoError.InvalidData);
    }

    // Answer the request of a client on a connection that was just accepted.
    function accept(stream: TcpStream): Result<WebSocket, IoError> {
        let socket = WebSocket.over(Transport.Plain(stream), false);
        const parts = socket.readHead()?.split(" ").map((part) => part.toString()).collect();
        const key = (socket.headers.get("Sec-WebSocket-Key") ?? "").toString();
        const wants = (socket.headers.get("Upgrade") ?? "").equalsIgnoreCase("websocket") && socket.headers.get("Sec-WebSocket-Version") == Some("13");
        if (parts.length != 3 || parts[0] != "GET" || key.isEmpty() || !wants) {
            socket.write("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".bytes())?;
            return Err(IoError.InvalidData);
        }
        socket.target = parts[1].clone();
        const upgrade = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade";
        socket.write(`${upgrade}\r\nSec-WebSocket-Accept: ${acceptance(&key)}\r\n\r\n`.bytes())?;
        return Ok(socket);
    }

    private function over(transport: Transport, isClient: bool): WebSocket {
        return WebSocket {
            limit: 16777216, target: String.new(), headers: Headers.new(), transport: transport,
            decoder: Decoder.new(isClient), closed: false,
        };
    }

    // The TCP connection, for timeouts.
    function stream(self: &mut WebSocket): &mut TcpStream {
        return match (&mut self.transport) { Plain(stream) => stream, Secure(stream) => stream.transport() };
    }

    function send(self: &mut WebSocket, text: str): Result<void, IoError> {
        return self.sendFrame(TEXT, text.bytes());
    }

    function sendBytes(self: &mut WebSocket, bytes: []u8): Result<void, IoError> {
        return self.sendFrame(BINARY, bytes);
    }

    // Wait for the next message. Null when the other side closed the
    // connection. Answers questions whether this side is still there.
    function receive(self: &mut WebSocket): Result<WebSocketMessage | null, IoError> {
        while (true) {
            if (self.closed) { return Ok(null); }
            match (self.decoder.next(self.limit)) {
                Waiting => { if (self.read()? == 0) { return Err(IoError.ConnectionReset); } },
                Message(message) => return Ok(Some(message)),
                Ping(bytes) => self.sendFrame(PONG, &bytes)?,
                Closed(code) => {
                    // Repeat the reason to agree.
                    const _ = self.sendFrame(CLOSE, &code);
                    self.closed = true;
                },
                Broken(code) => {
                    const _ = self.sendFrame(CLOSE, [(code >> 8) as u8, (code & 255) as u8]);
                    self.closed = true;
                    return Err(IoError.InvalidData);
                },
            }
        }
    }

    // Tell the other side that no more messages follow.
    function close(self: &mut WebSocket): Result<void, IoError> {
        if (self.closed) { return Ok(); }
        const done = self.sendFrame(CLOSE, [3, 232]);
        self.closed = true;
        return done;
    }

    private function sendFrame(self: &mut WebSocket, kind: u8, bytes: []u8): Result<void, IoError> {
        if (self.closed) { return Err(IoError.BrokenPipe); }
        let out = Vector<u8>.new();
        encodeFrame(&mut out, kind, bytes, self.decoder.isClient)?;
        return self.write(&out);
    }

    // Read the first line and the headers.
    private function readHead(self: &mut WebSocket): Result<String, IoError> {
        while (true) {
            const text = String.fromUtf8Lossy(&self.decoder.buffer);
            const end = text.indexOf("\r\n\r\n");
            if (end != null) {
                // The lengths agree only when no byte had to be replaced.
                if (text.length != self.decoder.buffer.length && String.fromUtf8(self.decoder.buffer.asSlice()[..end! + 4]) == null) {
                    return Err(IoError.InvalidData);
                }
                let first = String.new();
                for (const (i, line) of text.asStr()[..end!].split("\r\n").enumerate()) {
                    if (i == 0) {
                        first = line.toString();
                        continue;
                    }
                    const (name, value) = line.splitOnce(":").okOr(IoError.InvalidData)?;
                    self.headers.add(name, value.trim());
                }
                self.decoder.buffer.removeRange(0, end! + 4);
                return Ok(first);
            }
            if (self.decoder.buffer.length > HEAD_LIMIT) { return Err(IoError.InvalidData); }
            if (self.read()? == 0) { return Err(IoError.ConnectionReset); }
        }
    }

    private function read(self: &mut WebSocket): Result<usize, IoError> {
        const count = match (&mut self.transport) {
            Plain(stream) => stream.read(16384, &mut self.decoder.buffer),
            Secure(stream) => stream.read(16384, &mut self.decoder.buffer),
        };
        return count.mapErr((error) => error == IoError.WouldBlock ? IoError.TimedOut : error);
    }

    private function write(self: &mut WebSocket, bytes: []u8): Result<void, IoError> {
        return match (&mut self.transport) { Plain(stream) => stream.write(bytes), Secure(stream) => stream.write(bytes) };
    }
}

function acceptance(key: str): String {
    return encode(&sha1(`${key}${GUID}`.bytes()));
}

// Whether a request comes from a page of this server, or from a program that
// is not a browser. Browsers let every website connect to any server with the
// cookies of the user, but they tell from where in the header "Origin".
export function isSameOrigin(headers: &Headers): bool {
    const origin = headers.get("Origin");
    if (origin == null) { return true; }
    const (_, place) = origin!.splitOnce("://") ?? return false;
    return place.equalsIgnoreCase(headers.get("Host") ?? "");
}

// Answer a request with a WebSocket, and run a function with it.
//
//     router.get("/echo", (request) => upgradeWebSocket(&request, echo));
//
//     async function echo(given: AsyncWebSocket): void {
//         let socket = given;
//         while ((await socket.receive()) is Ok(Some(message))) {
//             if (message is Text(text)) { const _ = await socket.send(&text); }
//         }
//     }
//
// Refuses pages of other websites. If those may connect, check the header
// "Origin" yourself and call `upgradeWebSocketFromAnywhere`.
export function upgradeWebSocket(request: &Request, handle: (move (AsyncWebSocket) => Future<void>) & ThreadSafe): Response {
    if (!isSameOrigin(&request.headers)) { return Response.text(403, "this website cannot connect from another one\n"); }
    return upgradeWebSocketFromAnywhere(request, handle);
}

// The same without a look at the website that wants to connect.
export function upgradeWebSocketFromAnywhere(request: &Request, handle: (move (AsyncWebSocket) => Future<void>) & ThreadSafe): Response {
    const headers = &request.headers;
    const key = headers.get("Sec-WebSocket-Key") ?? "";
    const isAsked = (headers.get("Upgrade") ?? "").equalsIgnoreCase("websocket");
    if (request.method != "GET" || !isAsked || key.isEmpty() || headers.get("Sec-WebSocket-Version") != Some("13")) {
        let refused = Response.text(426, "this address needs a WebSocket\n");
        refused.headers.set("Upgrade", "websocket");
        refused.headers.set("Sec-WebSocket-Version", "13");
        return refused;
    }
    let own = Some(handle);
    let response = Response.upgrade(move (connection) => serveSocket(connection, own.take()!));
    response.headers.set("Upgrade", "websocket");
    response.headers.set("Connection", "Upgrade");
    response.headers.set("Sec-WebSocket-Accept", &acceptance(key));
    return response;
}

async function serveSocket(connection: Upgraded, handle: (move (AsyncWebSocket) => Future<void>) & ThreadSafe): void {
    await handle(await AsyncWebSocket.over(connection, false));
}

// What waits to be sent. The writer of a connection takes it, and any thread
// can add to it.
struct Outbox {
    bytes: Vector<u8>;
    // Bytes that were added and written since the start.
    added: u64;
    written: u64;
    // No more messages follow.
    isClosed: bool;
    // The connection cannot be used any more.
    error: IoError | null;
    // More than this may not wait.
    limit: usize;
    writer: Waker | null;
    waiting: Vector<Waker>;

    // Returns the position after the frame.
    function add(self: &mut Outbox, kind: u8, bytes: []u8, isClient: bool): Result<u64, IoError> {
        if (self.error != null) { return Err(self.error!); }
        if (self.isClosed) { return Err(IoError.BrokenPipe); }
        const before = self.bytes.length;
        // One message is always possible, also a large one.
        if (kind < CLOSE && before > 0 && before + bytes.length > self.limit) {
            self.fail(IoError.TimedOut);
            return Err(IoError.TimedOut);
        }
        encodeFrame(&mut self.bytes, kind, bytes, isClient)?;
        self.added += (self.bytes.length - before) as u64;
        if (kind == CLOSE) { self.isClosed = true; }
        self.wakeWriter();
        return Ok(self.added);
    }

    function fail(self: &mut Outbox, error: IoError): void {
        if (self.error == null) { self.error = error; }
        self.bytes = Vector.new();
        self.wakeWriter();
        self.wakeOthers();
    }

    private function wakeWriter(self: &mut Outbox): void {
        const waker = self.writer.take();
        if (waker != null) { waker!.wake(); }
    }

    function wakeOthers(self: &mut Outbox): void {
        for (const waker of &self.waiting) { waker.wake(); }
        self.waiting.clear();
    }
}

// Sends messages to one side of a connection. Every thread can have one, so
// a server can send news to all clients:
//
//     for (const member of &members) { const _ = member.send("hello"); }
export struct WebSocketSender {
    private outbox: Arc<Mutex<Outbox>>;
    private isClient: bool;

    function share(self: &WebSocketSender): WebSocketSender {
        return WebSocketSender { outbox: self.outbox.share(), isClient: self.isClient };
    }

    // Send a text without waiting. Fails when the connection ended. If the
    // other side is so slow that more than 16 MiB wait for it, this ends the
    // connection.
    function send(self: &WebSocketSender, text: str): Result<void, IoError> {
        return self.add(TEXT, text.bytes()).map((_) => {});
    }

    function sendBytes(self: &WebSocketSender, bytes: []u8): Result<void, IoError> {
        return self.add(BINARY, bytes).map((_) => {});
    }

    // Tell the other side that no more messages follow.
    function close(self: &WebSocketSender): void {
        const _ = self.add(CLOSE, [3, 232]);
    }

    function isOpen(self: &WebSocketSender): bool {
        return self.outbox.get().with((outbox) => !outbox.isClosed && outbox.error == null);
    }

    private function add(self: &WebSocketSender, kind: u8, bytes: []u8): Result<u64, IoError> {
        return self.outbox.get().with((outbox) => outbox.add(kind, bytes, self.isClient));
    }

    // Wait until everything up to a position is with the system.
    private function flushed(self: &WebSocketSender, position: u64): Future<Result<void, IoError>> {
        return unsafe {
            Future.fromStep(move (context) => {
                return self.outbox.get().with((outbox): Result<void, IoError> | null => {
                    if (outbox.written >= position) { return Some(Ok()); }
                    if (outbox.error != null) { return Some(Err(outbox.error!)); }
                    outbox.waiting.push(context.waker());
                    return null;
                });
            })
        };
    }
}

// The task that writes to a connection.
struct Writer {
    connection: Rc<Cell<Upgraded>>;
    outbox: Arc<Mutex<Outbox>>;
    // Bytes on their way, and how many of them are written.
    bytes: Vector<u8>;
    sent: usize;
    limit: Duration;
    // When the other side must have taken something.
    deadline: i64;

    // Returns whether the work is done.
    function step(self: &mut Writer, context: &mut FutureContext): bool {
        while (true) {
            if (self.sent == self.bytes.length) {
                self.bytes.clear();
                self.sent = 0;
                self.deadline = -1;
                const bytes = &mut self.bytes;
                const isDone = self.outbox.get().with((outbox) => {
                    if (outbox.error != null) { return true; }
                    if (!outbox.bytes.isEmpty()) {
                        swap(bytes, &mut outbox.bytes);
                        return false;
                    }
                    if (!outbox.isClosed) { outbox.writer = Some(context.waker()); }
                    return outbox.isClosed;
                });
                if (isDone) { return true; }
                if (self.bytes.isEmpty()) { return false; }
            }
            const rest = self.bytes[self.sent..];
            const result = self.connection.get().update((connection) => connection.tryWrite(rest, context));
            const now = unsafe { doom_rt_time(true) };
            if (result == null) {
                if (self.deadline < 0) { self.deadline = now.saturatingAdd(self.limit.nanoseconds); }
                if (now >= self.deadline) {
                    self.outbox.get().with((outbox) => outbox.fail(IoError.TimedOut));
                    return true;
                }
                context.wakeAt(self.deadline);
                return false;
            }
            self.deadline = -1;
            match (result) {
                Ok(count) => {
                    self.sent += count;
                    self.outbox.get().with((outbox) => {
                        outbox.written += count as u64;
                        outbox.wakeOthers();
                    });
                },
                Err(error) => {
                    self.outbox.get().with((outbox) => outbox.fail(error));
                    return true;
                },
            }
        }
    }
}

function writing(given: Writer): Future<void> {
    let writer = given;
    return unsafe { Future.fromStep(move (context) => writer.step(context) ? Some() : null) };
}

// A WebSocket for async functions. It closes when the value goes away.
export struct AsyncWebSocket {
    // The largest message to accept, 16 MiB unless changed.
    limit: usize;
    // Ask the other side for a sign of life when it was silent for this long,
    // and give up when it stays silent as long again.
    timeout: Duration;
    private connection: Rc<Cell<Upgraded>>;
    private decoder: Decoder;
    private output: WebSocketSender;

    // Connect to a `ws` or `wss` address. The client decides about headers,
    // certificates, and how long this may take.
    //
    //     let socket = (await AsyncWebSocket.connect(&AsyncClient.new(), "wss://example.com/chat"))?;
    async function connect(client: &AsyncClient, url: str): Result<AsyncWebSocket, IoError> {
        const (scheme, rest) = url.splitOnce("://").okOr(IoError.InvalidInput)?;
        const isSecure = scheme.equalsIgnoreCase("wss");
        if (!isSecure && !scheme.equalsIgnoreCase("ws")) { return Err(IoError.InvalidInput); }
        const address = `${isSecure ? "https" : "http"}://${rest}`;
        const uri = Uri.parse(&address).okOr(IoError.InvalidInput)?;
        const path = uri.path.isEmpty() ? "/" : uri.path;
        let request = Request.new("GET", &(uri.query == null ? path.toString() : `${path}?${uri.query!}`));
        let nonce: [u8; 16] = [0; 16];
        secureBytes(&mut nonce)?;
        const key = encode(&nonce);
        for (const (name, value) of [("Upgrade", "websocket"), ("Connection", "Upgrade"), ("Sec-WebSocket-Version", "13"), ("Sec-WebSocket-Key", key.asStr())]) {
            request.headers.set(*name, *value);
        }
        const (response, connection) = (await client.upgrade(&address, request))?;
        const agrees = response.headers.get("Sec-WebSocket-Accept") == Some(acceptance(&key).asStr());
        if (connection == null || !agrees) { return Err(IoError.InvalidData); }
        return Ok(await AsyncWebSocket.over(connection!, true));
    }

    private async function over(connection: Upgraded, isClient: bool): AsyncWebSocket {
        const limit: usize = 16777216;
        const time = Duration.fromSeconds(60);
        const shared = Rc.new(Cell.new(connection));
        const outbox = Arc.new(Mutex.new(Outbox {
            bytes: Vector.new(), added: 0, written: 0, isClosed: false, error: null, limit: limit, writer: null, waiting: Vector.new(),
        }));
        await spawn(writing(Writer { connection: shared.share(), outbox: outbox.share(), bytes: Vector.new(), sent: 0, limit: time, deadline: -1 }));
        return AsyncWebSocket {
            limit: limit, timeout: time, connection: shared, decoder: Decoder.new(isClient),
            output: WebSocketSender { outbox: outbox, isClient: isClient },
        };
    }

    // Send from other tasks and threads while this one receives.
    function sender(self: &AsyncWebSocket): WebSocketSender {
        return self.output.share();
    }

    // Send a text and wait until the system has taken it.
    async function send(self: &AsyncWebSocket, text: str): Result<void, IoError> {
        return await self.output.flushed(self.output.add(TEXT, text.bytes())?);
    }

    async function sendBytes(self: &AsyncWebSocket, bytes: []u8): Result<void, IoError> {
        return await self.output.flushed(self.output.add(BINARY, bytes)?);
    }

    // Wait for the next message. Null when one of the sides closed the
    // connection. Nothing is lost if you stop waiting, for example with
    // `timeout`, and call this again.
    async function receive(self: &mut AsyncWebSocket): Result<WebSocketMessage | null, IoError> {
        let isAsked = false;
        while (true) {
            match (self.decoder.next(self.limit)) {
                Waiting => {
                    const count = await timeout(self.fill(), self.timeout);
                    if (count == null) {
                        if (isAsked) { return Err(self.fail(IoError.TimedOut)); }
                        isAsked = true;
                        self.output.add(PING, [])?;
                        continue;
                    }
                    isAsked = false;
                    match (count) {
                        Ok(count) => {
                            if (count > 0) { continue; }
                            const wasOpen = self.output.isOpen();
                            const error = self.fail(IoError.ConnectionReset);
                            return wasOpen ? Err(error) : Ok(null);
                        },
                        Err(error) => return Err(self.fail(error)),
                    }
                },
                Message(message) => return Ok(Some(message)),
                Ping(bytes) => {
                    // Wait, so nobody can fill the memory with questions.
                    if (self.output.isOpen()) { (await self.output.flushed(self.output.add(PONG, &bytes)?))?; }
                },
                Closed(code) => {
                    const _ = self.output.add(CLOSE, &code);
                    return Ok(null);
                },
                Broken(code) => {
                    const _ = self.output.add(CLOSE, [(code >> 8) as u8, (code & 255) as u8]);
                    return Err(IoError.InvalidData);
                },
            }
        }
    }

    // Tell the other side that no more messages follow, and wait for its
    // answer, but not longer than for a sign of life.
    async function close(self: &mut AsyncWebSocket): void {
        self.output.close();
        while (true) {
            match (await self.receive()) {
                Ok(message) => { if (message == null) { return; } },
                Err(_) => { return; },
            }
        }
    }

    private function fail(self: &AsyncWebSocket, error: IoError): IoError {
        self.output.outbox.get().with((outbox) => outbox.fail(error));
        return error;
    }

    // Wait for more bytes.
    private function fill(self: &mut AsyncWebSocket): Future<Result<usize, IoError>> {
        return unsafe {
            Future.fromStep(move (context) => {
                const buffer = &mut self.decoder.buffer;
                const result = self.connection.get().update((connection) => connection.tryRead(16384, buffer, context));
                if (result == null) {
                    // A connection that broke while writing does not come back.
                    const error = self.output.outbox.get().with((outbox) => {
                        if (outbox.error == null) { outbox.waiting.push(context.waker()); }
                        return outbox.error;
                    });
                    return error == null ? null : Some(Err(error!));
                }
                return result;
            })
        };
    }

    function drop(self: &mut AsyncWebSocket): void {
        // The writer sends this and then ends.
        self.output.close();
    }
}
