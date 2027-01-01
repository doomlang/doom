import { AsyncListener, run, timeout } from "std/async";
import { AsyncClient, get, serve } from "std/http";
import { TcpListener, TcpStream } from "std/net";
import { IoError, System, system } from "std/os";
import { Arc, Mutex } from "std/sync";
import { Thread } from "std/thread";
import { Duration } from "std/time";
import { AsyncWebSocket, upgradeWebSocket, upgradeWebSocketFromAnywhere, WebSocket, WebSocketMessage, WebSocketSender } from "std/websocket";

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

async function echoAll(given: AsyncWebSocket): void {
    let socket = given;
    while (await socket.receive() is Ok(Some(message))) {
        match (message) {
            Text(text) => { if ((await socket.send(&text)).isErr()) { return; } },
            Binary(bytes) => { if ((await socket.sendBytes(&bytes)).isErr()) { return; } },
        }
    }
}

// Everybody who is in the room, for all connections of the server.
type Room = Arc<Mutex<Vector<WebSocketSender>>>;

async function chat(given: AsyncWebSocket, room: Room): void {
    let socket = given;
    room.get().with((members) => members.push(socket.sender()));
    while (await socket.receive() is Ok(Some(Text(text)))) {
        room.get().with((members) => {
            members.retain((member) => member.isOpen());
            for (const member of members.iterate()) { const _ = member.send(&text); }
        });
    }
}

function startServer(): Result<u16, IoError> {
    const listener = AsyncListener.bind("127.0.0.1", 0)?;
    const port = listener.port()?;
    const _ = Thread.start(move () => {
        const room: Room = Arc.new(Mutex.new(Vector.new()));
        const _ = run(serve(listener.share(), move (request) => {
            if (request.path() == "/chat") {
                const own = room.share();
                return upgradeWebSocket(&request, move (socket) => chat(socket, own.share()));
            }
            if (request.path() == "/open") { return upgradeWebSocketFromAnywhere(&request, echoAll); }
            return upgradeWebSocket(&request, echoAll);
        }));
    })?;
    return Ok(port);
}

async function talk(port: u16): Result<void, IoError> {
    const client = AsyncClient.new();
    let socket = (await AsyncWebSocket.connect(&client, &`ws://127.0.0.1:${port}/echo`))?;
    for (const length of [0 as usize, 5, 125, 126, 65535, 65536, 3000000]) {
        const text = "a".repeat(*length);
        (await socket.send(&text))?;
        assert((await socket.receive())? is Some(Text(answer)) && answer == text);
    }
    (await socket.sendBytes([1, 2, 3]))?;
    assert((await socket.receive())? is Some(Binary(bytes)) && bytes == [1, 2, 3]);
    // Waiting can stop and start again.
    assert((await timeout(socket.receive(), Duration.fromMilliseconds(20))).isNone());
    (await socket.send("later"))?;
    assert((await socket.receive())? is Some(Text(answer)) && answer == "later");
    // A silent connection is asked, and answers.
    // A busy computer needs a moment for that.
    socket.timeout = Duration.fromMilliseconds(300);
    assert((await timeout(socket.receive(), Duration.fromMilliseconds(1000))).isNone());
    await socket.close();
    assert((await socket.send("late")).isErr());
    return Ok();
}

test "async sockets through a server" {
    if (system() == System.Wasi) { return; }
    run(talk(startServer()!)).expect("the socket works");
}

async function meet(port: u16): Result<void, IoError> {
    const client = AsyncClient.new();
    const address = `ws://127.0.0.1:${port}/chat`;
    let (ada, grace) = ((await AsyncWebSocket.connect(&client, &address))?, (await AsyncWebSocket.connect(&client, &address))?);
    // The answer shows that both are in the room.
    (await grace.send("here"))?;
    assert((await grace.receive())? is Some(Text(text)) && text == "here");
    (await ada.send("hello"))?;
    while (true) {
        const message = (await grace.receive())?;
        if (message is Some(Text(text)) && text == "hello") { break; }
    }
    // Another thread can send.
    const sender = ada.sender();
    let thread = Thread.start(move () => sender.send("from a thread").isOk())?;
    assert(thread.join());
    while (true) {
        const message = (await grace.receive())?;
        if (message is Some(Text(text)) && text == "from a thread") { break; }
    }
    return Ok();
}

test "a room with several members" {
    if (system() == System.Wasi) { return; }
    run(meet(startServer()!)).expect("the room works");
}

test "requests from other websites are refused" {
    if (system() == System.Wasi) { return; }
    const port = startServer()!;
    let client = AsyncClient.new();
    client.headers.set("Origin", "https://evil.example");
    assert(run(AsyncWebSocket.connect(&client, &`ws://127.0.0.1:${port}/echo`)).isErr());
    assert(run(AsyncWebSocket.connect(&client, &`ws://127.0.0.1:${port}/open`)).isOk());
    client.headers.set("Origin", &`http://127.0.0.1:${port}`);
    assert(run(AsyncWebSocket.connect(&client, &`ws://127.0.0.1:${port}/echo`)).isOk());
    // Ordinary requests learn what is missing.
    const answer = get(&`http://127.0.0.1:${port}/echo`)!;
    assert(answer.status == 426 && answer.headers.get("Upgrade") == Some("websocket"));
}

test "blocking clients talk to the same server" {
    if (system() == System.Wasi) { return; }
    let socket = WebSocket.connect(&`ws://127.0.0.1:${startServer()!}/echo`)!;
    socket.send("hello")!;
    assert(socket.receive()! is Some(Text(text)) && text == "hello");
}

async function flood(port: u16): bool {
    const client = AsyncClient.new();
    const socket = (await AsyncWebSocket.connect(&client, &`ws://127.0.0.1:${port}/echo`))!;
    const sender = socket.sender();
    const part = "x".repeat(4000000);
    // Without a pause, nothing leaves, so this must fail at some time.
    for (const _ of 0..10) { if (sender.send(&part).isErr()) { return !sender.isOpen(); } }
    return false;
}

test "a queue does not grow forever" {
    if (system() == System.Wasi) { return; }
    assert(run(flood(startServer()!)));
}
