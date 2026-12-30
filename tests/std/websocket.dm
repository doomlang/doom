import { TcpListener, TcpStream } from "std/net";
import { IoError, System, system } from "std/os";
import { Thread } from "std/thread";
import { WebSocket, WebSocketMessage } from "std/websocket";

// Answer every message of one client, then close.
function echo(): (u16, Thread<bool>) {
    const listener = TcpListener.bind("127.0.0.1", 0)!;
    const port = listener.port()!;
    const thread = Thread.start(move () => {
        let socket = WebSocket.accept(listener.accept()!)!;
        while (true) {
            match (socket.receive()) {
                Ok(message) => {
                    match (message) {
                        Some(WebSocketMessage.Text(text)) => { socket.send(&`${socket.target}: ${text}`)!; },
                        Some(WebSocketMessage.Binary(bytes)) => { socket.sendBytes(&bytes)!; },
                        None => { return true; },
                    }
                },
                Err(_) => { return false; },
            }
        }
    })!;
    return (port, thread);
}

test "messages in both directions" {
    if (system() == System.Wasi) { return; }
    const (port, started) = echo();
    let server = started;
    let socket = WebSocket.connect(&`ws://127.0.0.1:${port}/chat?room=1`)!;
    for (const length of [0 as usize, 5, 125, 126, 65535, 65536, 200000]) {
        const text = "ü".repeat(*length / 2);
        socket.send(&text)!;
        match (socket.receive()!) { Some(WebSocketMessage.Text(answer)) => assert(answer == `/chat?room=1: ${text}`), _ => assert(false) }
        const bytes = Vector.from(text.bytes());
        socket.sendBytes(&bytes)!;
        match (socket.receive()!) { Some(WebSocketMessage.Binary(answer)) => assert(answer == bytes), _ => assert(false) }
    }
    socket.close()!;
    assert(server.join() && socket.send("late").isErr() && socket.receive()!.isNone());
}

// Send bytes after the handshake, and return the answer and whether the
// server saw a proper end.
function raw(frames: []u8): (Vector<u8>, bool) {
    const (port, started) = echo();
    let server = started;
    let stream = TcpStream.connect("127.0.0.1", port)!;
    const headers = "Upgrade: WebSocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==";
    stream.writeText(&`GET / HTTP/1.1\r\nHost: a\r\n${headers}\r\n\r\n`)!;
    stream.write(frames)!;
    stream.finish()!;
    let out = Vector<u8>.new();
    const _ = stream.readToEnd(&mut out);
    const text = String.fromUtf8Lossy(&out);
    // The example of the RFC.
    assert(text.contains("Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n"));
    return (Vector.from(out.asSlice()[text.indexOf("\r\n\r\n")! + 4..]), server.join());
}

test "frames on the wire" {
    if (system() == System.Wasi) { return; }
    // "Hel" and "lo" in two frames with a ping between them, then the end.
    const (answer, isClean) = raw([
        0x01, 0x83, 0, 0, 0, 0, 'H', 'e', 'l', 0x89, 0x81, 1, 0, 0, 0, 'q', 0x80, 0x82, 0, 0, 0, 0, 'l', 'o', 0x88, 0x82, 0, 0, 0, 0, 3, 232,
    ]);
    assert(answer == [0x8A, 1, 'p', 0x81, 8, '/', ':', ' ', 'H', 'e', 'l', 'l', 'o', 0x88, 2, 3, 232] && isClean);
}

test "broken frames end the connection" {
    if (system() == System.Wasi) { return; }
    const cases: []([]u8, u8) = [
        // Without a mask, an unknown kind, a reserved bit, a long ping, a
        // continuation of nothing, and text that is not UTF-8.
        ([0x81, 1, 'a'], 234), ([0x83, 0x80, 0, 0, 0, 0], 234), ([0xC1, 0x80, 0, 0, 0, 0], 234), ([0x89, 0xFE, 0, 200, 0, 0, 0, 0], 234),
        ([0x80, 0x80, 0, 0, 0, 0], 234), ([0x81, 0x81, 0, 0, 0, 0, 255], 239), ([0x82, 0xFF, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0], 241),
    ];
    for (const (frames, code) of cases) {
        const (answer, isClean) = raw(*frames);
        assert(answer == [0x88, 2, 3, *code] && !isClean, `${frames}: ${answer}`);
    }
}

test "ordinary servers are refused" {
    assert(WebSocket.connect("http://127.0.0.1/").err()! == IoError.InvalidInput);
    assert(WebSocket.connect("ws://127.0.0.1/a b").isErr());
}
