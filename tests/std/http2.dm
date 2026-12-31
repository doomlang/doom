import { AsyncListener, run, sleep, spawn, Workers } from "std/async";
import { Client, Headers, Request, Response, serveAsync, ServerOptions } from "std/http";
import { Http2, Http2Event } from "std/http2";
import { IoError, system, System } from "std/os";
import { Duration } from "std/time";

// Move the bytes between both sides, and return what the second one received.
function pass(from: &mut Http2, to: &mut Http2): Vector<Http2Event> {
    from.fill(1000000);
    to.input.append(&from.output);
    from.output.clear();
    let events = Vector<Http2Event>.new();
    while (true) {
        const event = to.next();
        if (event == null) { return events; }
        events.push(event);
    }
}

// Whether a connection ended with this reason.
function endsWith(engine: &Http2, code: u8): bool {
    const bytes = engine.output.asSlice();
    return engine.isOver && bytes.length >= 17 && bytes[bytes.length - 14] == 7 && bytes[bytes.length - 1] == code;
}

function frame(engine: &mut Http2, kind: u8, flags: u8, stream: u8, body: []u8): void {
    engine.input.append([0, (body.length >> 8) as u8, (body.length & 255) as u8, kind, flags, 0, 0, 0, stream]);
    engine.input.append(body);
}

function connected(): (Http2, Http2) {
    let (client, server) = (Http2.client(100000), Http2.server(100000));
    assert(pass(&mut client, &mut server).isEmpty());
    assert(pass(&mut server, &mut client).isEmpty());
    pass(&mut client, &mut server);
    return (client, server);
}

test "messages in both directions" {
    let (client, server) = connected();
    let headers = Headers.new();
    headers.add("Accept", "text/plain");
    headers.add("Connection", "close");
    headers.add("Cookie", "a=1");
    headers.add("Cookie", "b=2");
    // The second round uses what the tables remember.
    for (const round of 0..3) {
        const id = client.request("POST", "https", "example.com", "/x?y=1", &headers, Vector.from("question".bytes()));
        assert(id == (round * 2 + 1) as u32);
        for (const event of pass(&mut client, &mut server).intoIterator()) {
            match (event) {
                Message(stream, headers, body) => {
                    assert(stream == id! && body.asSlice() == "question".bytes());
                    assert(headers.get(":method") == "POST" && headers.get(":path") == "/x?y=1" && headers.get("host") == "example.com");
                    assert(headers.get("accept") == "text/plain" && headers.get("cookie") == "a=1; b=2");
                    assert(headers.get("connection") == null && headers.get(":authority") == null);
                    let answer = Headers.new();
                    answer.add("X-Round", `${round}`);
                    assert(server.respond(stream, 404, &answer, Vector.from("answer".bytes())));
                },
                _ => panic("another event"),
            }
        }
        const events = pass(&mut server, &mut client);
        assert(events.length == 1);
        match (&events[0]) {
            Message(stream, headers, body) => {
                assert(*stream == id! && headers.get(":status") == "404" && body.asSlice() == "answer".bytes());
                assert(headers.get("x-round")! == `${round}`);
            },
            _ => panic("another event"),
        }
        assert(!client.isBusy() && !server.isBusy());
    }
}

test "headers with the code for short texts" {
    let server = Http2.server(1000);
    server.input.append("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".bytes());
    frame(&mut server, 4, 0, 0, []);
    // The first request in RFC 7541, C.4.1.
    frame(&mut server, 1, 5, 1, [0x82, 0x86, 0x84, 0x41, 0x8c, 0xf1, 0xe3, 0xc2, 0xe5, 0xf2, 0x3a, 0x6b, 0xa0, 0xab, 0x90, 0xf4, 0xff]);
    // The second one, C.4.2.
    frame(&mut server, 1, 5, 3, [0x82, 0x86, 0x84, 0xbe, 0x58, 0x86, 0xa8, 0xeb, 0x10, 0x64, 0x9c, 0xbf]);
    for (const expected of ["", "no-cache"]) {
        match (server.next()!) {
            Message(_, headers, _) => {
                assert(headers.get("host") == "www.example.com");
                assert((headers.get("cache-control") ?? "") == *expected);
            },
            _ => panic("another event"),
        }
    }
}

test "bodies wait for room" {
    let (client, server) = (Http2.client(5000000), Http2.server(5000000));
    let body = Vector<u8>.new();
    for (const i of 0..3000000) { body.push((i % 251) as u8); }
    pass(&mut server, &mut client);
    client.request("PUT", "http", "a", "/", &Headers.new(), body.clone());
    client.fill(100000000);
    // More than a stream may send at once is not there yet.
    assert(client.output.length < 1200000);
    let rounds = 0;
    while (true) {
        const events = pass(&mut client, &mut server);
        rounds += 1;
        assert(rounds < 20);
        if (!events.isEmpty()) {
            match (&events[0]) { Message(_, _, received) => assert(*received == body), _ => panic("another event") }
            break;
        }
        pass(&mut server, &mut client);
    }
    assert(rounds > 2);
}

test "bodies that are too large" {
    let (client, server) = connected();
    let body = Vector<u8>.new();
    body.resize(100001, 1);
    client.request("PUT", "http", "a", "/", &Headers.new(), body);
    let count = 0;
    for (const _ of 0..3) {
        for (const event of pass(&mut client, &mut server).intoIterator()) {
            match (event) { TooLarge(stream) => { count += 1; server.respond(stream, 413, &Headers.new(), Vector.new()); }, _ => panic("another event") }
        }
        pass(&mut server, &mut client);
    }
    assert(count == 1 && !server.isOver && !client.isOver);
}

test "rules that connections break" {
    // Wrong first bytes, a frame before the settings, and frames that are too
    // large, unknown to a server, or for streams that do not exist.
    let server = Http2.server(1000);
    server.input.append("GET / HTTP/1.1\r\n\r\n".bytes());
    assert(server.next() == null && endsWith(&server, 1));
    for (const (kind, flags, stream, size, code) of [(6, 0, 0, 7, 6), (5, 4, 1, 4, 1), (0, 0, 1, 4, 1), (9, 4, 1, 1, 1), (8, 0, 0, 4, 1), (3, 0, 5, 4, 1), (1, 5, 2, 1, 1), (4, 0, 0, 5, 6), (4, 1, 0, 6, 6)]) {
        let (_, server) = connected();
        server.output.clear();
        const body: [u8; 8] = [0; 8];
        frame(&mut server, *kind as u8, *flags as u8, *stream as u8, (&body)[..*size as usize]);
        assert(server.next() == null);
        assert(endsWith(&server, *code as u8), `frame ${kind}: ${server.output.asSlice()}`);
    }
    // An index that no table has.
    let (_, server) = connected();
    server.output.clear();
    frame(&mut server, 1, 5, 1, [0xff, 0x40]);
    assert(server.next() == null && endsWith(&server, 9));
    // Many requests that are canceled at once.
    let (client, server) = connected();
    for (const _ of 0..500) {
        if (!client.hasRoom()) { break; }
        const id = client.request("GET", "http", "a", "/", &Headers.new(), Vector.new());
        client.cancel(id!);
        pass(&mut client, &mut server);
        if (server.isOver) { break; }
    }
    assert(endsWith(&server, 11));
}

test "damaged requests only end their stream" {
    for (const headers of [[0x82, 0x86], [0x82, 0x84], [0x82, 0x82], [0x88, 0x84]]) {
        let (_, server) = connected();
        server.output.clear();
        let body = Vector<u8>.new();
        for (const byte of headers) { body.push(*byte as u8); }
        frame(&mut server, 1, 5, 1, &body);
        assert(server.next() == null && !server.isOver);
        assert(server.output[3] == 3 && server.output[server.output.length - 1] == 1);
    }
}

async function answer(request: Request): Response {
    if (request.path() == "/slow") { await sleep(Duration.fromMilliseconds(50)); }
    if (request.path() == "/large") {
        let response = Response.new(200);
        response.body.resize(3000000, 'x');
        return response;
    }
    return Response.text(request.method == "POST" ? 201 : 200, `${request.method} ${request.target} ${request.body.length}`);
}

function limited(): ServerOptions {
    let options = ServerOptions.new();
    options.bodyLimit = 2000000;
    return options;
}

function ask(port: u16): Result<void, IoError> {
    let client = Client.new();
    client.http2WithoutTls = true;
    const url = `http://127.0.0.1:${port}`;
    for (const _ of 0..2) {
        const response = client.get(`${url}/slow?a`)?;
        assert(response.status == 200 && response.asText()! == "GET /slow?a 0");
        assert(response.headers.get("date") != null && response.headers.get(":status") == null);
        assert(client.get(`${url}/large`)?.body.length == 3000000);
        let body = Vector<u8>.new();
        body.resize(1500000, 1);
        const response = client.post(&url, "text/plain", &body)?;
        assert(response.status == 201 && response.asText()! == "POST / 1500000", &response.asText()!);
        const response = client.send(&url, Request.new("HEAD", "/"))?;
        assert(response.body.isEmpty() && response.headers.get("content-length") == "8");
        body.resize(2000001, 1);
        assert(client.post(&url, "text/plain", &body)?.status == 413);
    }
    // The older version works at the same address.
    client = Client.new();
    assert(client.get(&url)?.asText()! == "GET / 0");
    return Ok();
}

async function serveWhile(listener: AsyncListener, port: u16): Result<void, IoError> {
    await spawn(ignore(listener));
    const workers = Workers.start(1)?;
    return await workers.run(move () => ask(port));
}

async function ignore(listener: AsyncListener): void {
    const _ = await serveAsync(listener, limited(), move (request) => answer(request));
}

test "streams that the other side refuses" {
    let (client, _server) = connected();
    for (const _ of 0..4) { assert(client.request("GET", "https", "example.com", "/", &Headers.new(), Vector.new()) != null); }
    // The other side leaves, and the second stream is the last one it looked at.
    frame(&mut client, 7, 0, 0, [0, 0, 0, 3, 0, 0, 0, 0]);
    let refused = Vector<u32>.new();
    while (true) {
        const event = client.next();
        if (event == null) { break; }
        match (event) { Reset(stream, code) if (code == 7) => { refused.push(stream); }, _ => panic("another event") }
    }
    assert(refused.asSlice() == [5, 7] && client.isBusy() && !client.hasRoom());
}

test "requests that are broken on purpose" {
    let (client, server) = connected();
    let count: usize = 0;
    while (!server.isOver && count < 1000) {
        const id = client.request("POST", "https", "example.com", "/", &Headers.new(), Vector.from("x".bytes()))!;
        client.fill(100000);
        // A window that grows by nothing is an error of the stream.
        client.output.append([0, 0, 4, 8, 0, 0, 0, (id >> 8 & 255) as u8, (id & 255) as u8, 0, 0, 0, 0]);
        pass(&mut client, &mut server);
        client.cancel(id);
        client.output.clear();
        count += 1;
    }
    assert(server.isOver && count < 200, `${count}`);
}

test "a client and a server" {
    if (system() == System.Wasi) { return; }
    const listener = AsyncListener.bind("127.0.0.1", 0).expect("a port");
    const port = listener.port().expect("a port");
    run(serveWhile(listener, port)).expect("the client");
}
