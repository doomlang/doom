// WebSockets, for messages in both directions over one connection, following
// RFC 6455. Compression is not supported.
//
//     let socket = WebSocket.connect("wss://example.com/chat")?;
//     socket.send("hello")?;
//     const answer = socket.receive()?;
//
// A server accepts connections with `std/net`, and gives each one to a thread
// that calls `WebSocket.accept`.
import { encode } from "./base64.dm";
import { sha1 } from "./hash.dm";
import { Headers } from "./http.dm";
import { TcpStream } from "./net.dm";
import { IoError } from "./os.dm";
import { Random, secureBytes } from "./random.dm";
import { TlsStream } from "./tls.dm";
import { Uri } from "./uri.dm";

const HEAD_LIMIT: usize = 16384;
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

struct Frame {
    kind: u8;
    isLast: bool;
    bytes: Vector<u8>;
}

export struct WebSocket {
    // The largest message to accept, 16 MiB unless changed.
    limit: usize;
    // What the client asked for, for servers.
    target: String;
    headers: Headers;
    private transport: Transport;
    private buffer: Vector<u8>;
    private isClient: bool;
    // Clients hide their bytes from proxies with random masks.
    private random: Random;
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
            limit: 16777216, target: String.new(), headers: Headers.new(), transport: transport, buffer: Vector.new(), isClient: isClient,
            random: Random.new(), closed: false,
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
        let kind: u8 = CONTINUATION;
        let message = Vector<u8>.new();
        while (true) {
            if (self.closed) { return Ok(null); }
            const next = self.frame(self.limit - message.length.min(self.limit))?;
            if (next == null) { return Err(IoError.ConnectionReset); }
            const frame = next!;
            match (frame.kind) {
                PING => {
                    self.sendFrame(PONG, &frame.bytes)?;
                    continue;
                },
                PONG => { continue; },
                CLOSE => {
                    // Repeat the reason to agree.
                    if (frame.bytes.length == 1) { return self.refuse(1002); }
                    const code = frame.bytes.asSlice()[..frame.bytes.length.min(2)];
                    const _ = self.sendFrame(CLOSE, code);
                    self.closed = true;
                    return Ok(null);
                },
                _ => {},
            }
            // The first frame has the kind, and the others continue it.
            if ((frame.kind == CONTINUATION) != (kind != CONTINUATION)) { return self.refuse(1002); }
            if (frame.kind != CONTINUATION) { kind = frame.kind; }
            message.append(&frame.bytes);
            if (!frame.isLast) { continue; }
            if (kind == BINARY) { return Ok(Some(WebSocketMessage.Binary(message))); }
            const text = String.fromUtf8(&message);
            return text == null ? self.refuse(1007) : Ok(Some(WebSocketMessage.Text(text!)));
        }
    }

    // Tell the other side that no more messages follow.
    function close(self: &mut WebSocket): Result<void, IoError> {
        if (self.closed) { return Ok(); }
        const done = self.sendFrame(CLOSE, [3, 232]);
        self.closed = true;
        return done;
    }

    // Close because the other side broke the rules.
    private function refuse(self: &mut WebSocket, code: u16): Result<WebSocketMessage | null, IoError> {
        const _ = self.sendFrame(CLOSE, [(code >> 8) as u8, (code & 255) as u8]);
        self.closed = true;
        return Err(IoError.InvalidData);
    }

    private function sendFrame(self: &mut WebSocket, kind: u8, bytes: []u8): Result<void, IoError> {
        if (self.closed) { return Err(IoError.BrokenPipe); }
        let out = Vector<u8>.withCapacity(bytes.length + 14);
        out.push(0x80 | kind);
        const mask: u8 = self.isClient ? 0x80 : 0;
        const length = bytes.length as u64;
        if (length < 126) {
            out.push(mask | length as u8);
        } else {
            const size = length < 65536 ? 2 : 8;
            out.push(mask | (size == 2 ? 126 : 127));
            for (const i of (0..size).reverse()) { out.push((length >> (i * 8) & 255) as u8); }
        }
        if (self.isClient) {
            const key = self.random.next();
            for (const i of 0..4) { out.push((key >> (i * 8) & 255) as u8); }
            for (const i of 0..bytes.length) { out.push(bytes[i] ^ (key >> (i % 4 * 8) & 255) as u8); }
        } else {
            out.append(bytes);
        }
        return self.write(&out);
    }

    // Read one frame. Null when the connection ends before it.
    private function frame(self: &mut WebSocket, limit: usize): Result<Frame | null, IoError> {
        if (!self.fill(2)?) { return Ok(null); }
        const (first, second) = (self.buffer[0], self.buffer[1]);
        const kind = first & 15;
        const isLast = (first & 0x80) != 0;
        const short = (second & 0x7F) as usize;
        const isControl = kind >= CLOSE;
        const isKnown = kind <= BINARY || isControl && kind <= PONG;
        const isMasked = (second & 0x80) != 0;
        if (!isKnown || (first & 0x70) != 0 || isControl && (!isLast || short > 125) || isMasked == self.isClient) {
            self.refuse(1002)?;
        }
        const size: usize = short == 126 ? 2 : short == 127 ? 8 : 0;
        if (!self.fill(2 + size)?) { return Ok(null); }
        let length: u64 = size == 0 ? short as u64 : 0;
        for (const i of 0..size) { length = length << 8 | self.buffer[2 + i] as u64; }
        if (length > limit as u64 && !isControl) { self.refuse(1009)?; }
        const start = 2 + size + (isMasked ? 4 : 0);
        const end = start + length as usize;
        if (!self.fill(end)?) { return Ok(null); }
        let bytes = Vector.from(self.buffer.asSlice()[start..end]);
        if (isMasked) { for (const i of 0..bytes.length) { bytes[i] ^= self.buffer[start - 4 + i % 4]; } }
        self.buffer.removeRange(0, end);
        return Ok(Some(Frame { kind, isLast, bytes }));
    }

    // Read until the buffer has a number of bytes. False at the end.
    private function fill(self: &mut WebSocket, count: usize): Result<bool, IoError> {
        while (self.buffer.length < count) { if (self.read()? == 0) { return Ok(false); } }
        return Ok(true);
    }

    // Read the first line and the headers.
    private function readHead(self: &mut WebSocket): Result<String, IoError> {
        while (true) {
            const text = String.fromUtf8Lossy(&self.buffer);
            const end = text.indexOf("\r\n\r\n");
            if (end != null) {
                // The lengths agree only when no byte had to be replaced.
                if (text.length != self.buffer.length && String.fromUtf8(self.buffer.asSlice()[..end! + 4]) == null) {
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
                self.buffer.removeRange(0, end! + 4);
                return Ok(first);
            }
            if (self.buffer.length > HEAD_LIMIT) { return Err(IoError.InvalidData); }
            if (self.read()? == 0) { return Err(IoError.ConnectionReset); }
        }
    }

    private function read(self: &mut WebSocket): Result<usize, IoError> {
        const count = match (&mut self.transport) {
            Plain(stream) => stream.read(16384, &mut self.buffer),
            Secure(stream) => stream.read(16384, &mut self.buffer),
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
