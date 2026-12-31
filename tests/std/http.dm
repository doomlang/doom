import { FromJson, ToJson } from "std/json";
import { all, AsyncListener, AsyncStream, run, sleep, spawn, timeout } from "std/async";
import { Cell, Rc } from "std/box";
import { gzip } from "std/compress";
import { AsyncClient, Client, get, post, Request, Response, send, serve, serveAsync, ServerOptions } from "std/http";
import { TcpListener, TcpStream } from "std/net";
import { IoError, System, system } from "std/os";
import { DateTime, Duration, Instant } from "std/time";
import { resolveUri } from "std/uri";
import { Thread } from "std/thread";
import { channel, Receiver } from "std/sync";

struct Sum implements FromJson, ToJson { total: i32; note: String | null; }

function handle(request: Request): Response {
    if (request.target == "/hello?x=1") { return Response.text(200, `${request.method} hello`); }
    if (request.target == "/echo") {
        let response = Response.new(201);
        response.headers.set("X-Type", request.headers.get("content-type") ?? "none");
        response.body = request.body.clone();
        return response;
    }
    if (request.target == "/zip") {
        let response = Response.new(200);
        const accepts = request.headers.get("Accept-Encoding") == "gzip";
        response.body = accepts ? gzip("squeezed".repeat(50).bytes()) : Vector.new();
        if (accepts) { response.headers.set("Content-Encoding", "gzip"); }
        return response;
    }
    if (request.target.startsWith("/go/")) {
        let response = Response.new(request.target == "/go/keep" ? 307 : 302);
        response.headers.set("Location", request.target == "/go/around" ? "around" : "../echo");
        return response;
    }
    if (request.path() == "/sum") {
        return match (request.decode<Vector<i32>>()) {
            Ok(numbers) => Response.json(200, Sum { total: numbers.sum(), note: request.query("note") }),
            Err(error) => Response.text(400, &error),
        };
    }
    if (request.target == "/secret") { return Response.text(200, request.headers.get("Authorization") ?? request.headers.get("Cookie") ?? "none"); }
    const elsewhere = match (request.target.asStr()) {
        "/away" => Some(("localhost", "secret")),
        "/away/back" => Some(("localhost", "home")),
        "/home" => Some(("127.0.0.1", "secret")),
        _ => null,
    };
    if (elsewhere != null) {
        let response = Response.new(302);
        const port = (request.headers.get("Host") ?? "").splitOnce(":")!.1;
        response.headers.set("Location", `http://${elsewhere.0}:${port}/${elsewhere.1}`);
        return response;
    }
    return Response.text(404, "nothing here");
}

async function server(listener: AsyncListener): void {
    const _ = await serve(listener, move (request) => handle(request));
}

// Start a server on its own thread and return its address.
function start(): String {
    const (sender, ports) = channel<u16>();
    const _thread = Thread.start(move () => {
        const listener = AsyncListener.bind("127.0.0.1", 0)!;
        sender.send(listener.port()!).expect("receiver is open");
        run(server(listener));
    })!;
    return `127.0.0.1:${ports.receive()!}`;
}

// Send raw bytes and return everything the server answers.
function raw(address: str, text: str): String {
    const port = address[10..].parseU64()! as u16;
    let stream = TcpStream.connect("127.0.0.1", port)!;
    stream.writeText(text)!;
    stream.finish()!;
    let out = Vector<u8>.new();
    stream.readToEnd(&mut out)!;
    return String.fromUtf8(&out)!;
}

test "client and server" {
    if (system() == System.Wasi) { return; }
    const address = start();
    const hello = get(`http://${address}/hello?x=1#part`)!;
    assert(hello.status == 200 && hello.asText() == "GET hello");
    assert(hello.headers.get("content-length") == "9");
    assert(get(`http://${address}`)!.status == 404);
    let body = Vector<u8>.new();
    body.resize(300000, 'x');
    const echo = post(`http://${address}/echo`, "text/plain", &body)!;
    assert(echo.status == 201 && echo.body == body && echo.headers.get("X-Type") == "text/plain");
    const head = send(`http://${address}/hello?x=1`, Request.new("HEAD", "/hello?x=1"))!;
    assert(send(`http://${address}/hello?x=1`, Request.new("HEAD"))!.status == head.status, "target of the address");
    assert(head.status == 200 && head.body.isEmpty() && head.headers.get("Content-Length") == "10");
}

test "typed bodies" {
    if (system() == System.Wasi) { return; }
    const url = `http://${start()}/sum?other=1&note=a%20b+c`;
    let request = Request.new("POST", "/sum?other=1&note=a%20b+c");
    request.setJson(Vector.from([1, 2, 3]));
    const answer = send(&url, request)!;
    assert(answer.headers.get("Content-Type") == "application/json");
    const sum = answer.decode<Sum>()!;
    assert(sum.total == 6 && sum.note! == "a b c");
    const wrong = post(&url, "application/json", "[1, true]".bytes())!;
    assert(wrong.status == 400 && wrong.asText()! == "[1]: expected a whole number, found true");
}

test "messages on the wire" {
    if (system() == System.Wasi) { return; }
    const address = start();
    const chunks = "POST /echo HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n4\r\nwiki\r\n5;note=1\r\npedia\r\n0\r\nTrailer: 1\r\n\r\n";
    const first = raw(&address, chunks);
    assert(first.startsWith("HTTP/1.1 201 Created\r\n") && first.endsWith("\r\n\r\nwikipedia"));
    const two = "GET /hello?x=1 HTTP/1.1\r\n\r\nGET /hello?x=1 HTTP/1.1\r\nConnection: close\r\n\r\n";
    assert(raw(&address, two).split("GET hello").count() == 3);
    // The header is a list, and other words can come first.
    const listed = "GET /hello?x=1 HTTP/1.1\r\nConnection: x, Close\r\n\r\nGET /hello?x=1 HTTP/1.1\r\n\r\n";
    assert(raw(&address, listed).split("GET hello").count() == 2);
    const invalid = [
        "GET /\r\n\r\n",
        "GET /a\nb HTTP/1.1\r\n\r\n",
        "GET /a\0 HTTP/1.1\r\n\r\n",
        "GET / HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n",
        "GET / HTTP/1.1\r\nBad Name: 1\r\n\r\n",
        "POST / HTTP/1.1\r\nContent-Length: 1\r\nTransfer-Encoding: chunked\r\n\r\n",
        "POST / HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\n",
        "POST / HTTP/1.1\r\nContent-Length: +1\r\n\r\nx",
        "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n",
    ];
    for (const text of invalid) { assert(raw(&address, *text).startsWith("HTTP/1.1 400 "), *text); }
}

test "unsafe headers are rejected" {
    let request = Request.new("GET", "/");
    request.headers.set("X", "a\r\nInjected: 1");
    assert(request.encode().isErr());
    assert(Request.new("GET", "/a b").encode().isErr());
    assert(send("ftp://example.com", Request.new("GET", "/")).isErr());
}

test "a client follows redirects and unpacks bodies" {
    if (system() == System.Wasi) { return; }
    const address = start();
    let client = Client.new();
    const zipped = client.get(`http://${address}/zip`)!;
    assert(zipped.asText()!.length == 400 && zipped.headers.get("Content-Encoding") == null);
    // A POST becomes a GET, unless the status says otherwise.
    const moved = client.post(`http://${address}/go/1`, "text/plain", "body".bytes())!;
    assert(moved.status == 201 && moved.body.isEmpty() && moved.headers.get("X-Type") == "none");
    const kept = client.post(`http://${address}/go/keep`, "text/plain", "body".bytes())!;
    assert(kept.asText() == "body" && kept.headers.get("X-Type") == "text/plain");
    client.redirects = 3;
    assert(client.get(`http://${address}/go/around`)!.status == 302);
    // Another server must not learn secrets.
    for (const (path, wanted) of [("secret", "key"), ("away", "none")]) {
        let request = Request.new("GET", `/${path}`);
        request.headers.set("Authorization", "key");
        assert(client.send(`http://${address}/${path}`, request)!.asText() == wanted);
    }
}

test "a redirect keeps the headers of a client away from other servers" {
    if (system() == System.Wasi) { return; }
    const address = start();
    for (const http2 of [false, true]) {
        let client = Client.new();
        client.http2WithoutTls = *http2;
        client.headers.set("Authorization", "key");
        client.headers.set("cookie", "id=1");
        client.headers.set("X-Type", "mine");
        assert(client.get(`http://${address}/secret`)!.asText() == "key");
        assert(client.get(`http://${address}/away`)!.asText() == "none");
        // The way back was the choice of the other server.
        assert(client.get(`http://${address}/away/back`)!.asText() == "none");
        // The next request starts at the first server again.
        assert(client.get(`http://${address}/secret`)!.asText() == "key");
    }
}

test "broken answers are errors" {
    if (system() == System.Wasi) { return; }
    const lines = ["HTTP/1.1 20\u{20AC} OK", "HTTP/1.1 2\u{E4}0 OK", "HTTP/1.\u{1F600}\u{1F600}", "HTTP/1.1 +20 OK", "HTTP/1.1 099 No", "HTTP/1.1 20", ""];
    const listener = TcpListener.bind("127.0.0.1", 0)!;
    const port = listener.port()!;
    const _thread = Thread.start(move () => {
        for (const line of lines) {
            let stream = listener.accept()!;
            let request = Vector<u8>.new();
            while (!request.endsWith("\r\n\r\n".bytes())) { if ((stream.read(1000, &mut request).ok() ?? 0) == 0) { break; } }
            stream.writeText(`${*line}\r\nContent-Length: 0\r\n\r\n`)!;
        }
    })!;
    for (const line of lines) { assert(get(`http://127.0.0.1:${port}/`).isErr(), *line); }
}

// Answer a number of requests on every connection, and count connections.
function countConnections(perConnection: usize): (u16, Receiver<usize>) {
    const (sender, counts) = channel<usize>();
    const listener = TcpListener.bind("127.0.0.1", 0)!;
    const port = listener.port()!;
    const _thread = Thread.start(move () => {
        let count: usize = 0;
        while (true) {
            let stream = listener.accept()!;
            count += 1;
            for (const _ of 0..perConnection) {
                let request = Vector<u8>.new();
                while (!request.endsWith("\r\n\r\n".bytes())) { if ((stream.read(1000, &mut request).ok() ?? 0) == 0) { break; } }
                if (request.isEmpty()) { break; }
                stream.writeText("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")!;
                sender.send(count).expect("receiver is open");
            }
        }
    })!;
    return (port, counts);
}

test "a client reuses connections" {
    if (system() == System.Wasi) { return; }
    const (port, counts) = countConnections(2);
    let client = Client.new();
    for (const wanted of [1, 1, 2, 2, 3]) {
        assert(client.get(`http://127.0.0.1:${port}/`)!.asText() == "ok");
        assert(counts.receive() == *wanted as usize);
    }
}

test "a client gives up" {
    if (system() == System.Wasi) { return; }
    // Nobody accepts, so the answer never comes.
    const listener = TcpListener.bind("127.0.0.1", 0)!;
    let client = Client.new();
    client.timeout = Duration.fromMilliseconds(100);
    const start = Instant.now();
    assert(client.get(`http://127.0.0.1:${listener.port()!}/`).err() == IoError.TimedOut);
    assert(start.elapsed() < Duration.fromSeconds(5));
}

test "answers without a body" {
    if (system() == System.Wasi) { return; }
    const listener = TcpListener.bind("127.0.0.1", 0)!;
    const port = listener.port()!;
    const _thread = Thread.start(move () => {
        let stream = listener.accept()!;
        for (const head of ["304 Not Modified\r\nContent-Length: 5", "204 No Content", "200 OK\r\nContent-Length: 2"]) {
            let request = Vector<u8>.new();
            while (!String.fromUtf8Lossy(&request).endsWith("\r\n\r\n")) { stream.read(1024, &mut request)!; }
            stream.writeText(`HTTP/1.1 ${*head}\r\n\r\n`)!;
        }
        stream.writeText("ok")!;
    })!;
    let client = Client.new();
    client.timeout = Duration.fromSeconds(5);
    for (const status of [304, 204, 200]) { assert(client.get(`http://127.0.0.1:${port}/`)!.status == *status as u16); }
}

test "references to other documents" {
    const base = "http://a/b/c/d;p?q";
    const cases = [
        ("g", "http://a/b/c/g"), ("./g", "http://a/b/c/g"), ("g/", "http://a/b/c/g/"), ("/g", "http://a/g"), ("//g", "http://g"),
        ("?y", "http://a/b/c/d;p?y"), ("g?y", "http://a/b/c/g?y"), ("#s", "http://a/b/c/d;p?q#s"), ("g#s", "http://a/b/c/g#s"),
        ("", "http://a/b/c/d;p?q"), (".", "http://a/b/c/"), ("..", "http://a/b/"), ("../g", "http://a/b/g"), ("../..", "http://a/"),
        ("../../g", "http://a/g"), ("../../../g", "http://a/g"), ("/./g", "http://a/g"), ("/../g", "http://a/g"), ("g.", "http://a/b/c/g."),
        ("..g", "http://a/b/c/..g"), ("./../g", "http://a/b/g"), ("g/./h", "http://a/b/c/g/h"), ("g/../h", "http://a/b/c/h"),
        ("https:g", "https:g"), ("g?y/./x", "http://a/b/c/g?y/./x"),
    ];
    for (const (reference, wanted) of cases) { assert(resolveUri(base, *reference) == Some(wanted.toString()), *reference); }
}

async function slowly(request: Request): Response {
    const delay = (request.query("ms") ?? String.new()).parseI64() ?? 0;
    await sleep(Duration.fromMilliseconds(delay));
    return Response.text(200, `${request.path()} ${request.body.length}`);
}

// Send bytes and collect the answer until the server closes the connection.
async function converse(port: u16, bytes: str): String {
    let stream = AsyncStream.connect("127.0.0.1", port).expect("connect");
    const sent = await stream.write(bytes.bytes());
    sent.expect("write");
    let out = Vector<u8>.new();
    while (true) {
        const count = await stream.read(4096, &mut out);
        if ((count.ok() ?? 0) == 0) { break; }
    }
    return String.fromUtf8(&out).expect("text");
}

async function waiting(): void {
    const listener = AsyncListener.bind("127.0.0.1", 0).expect("bind");
    const port = listener.port().expect("port");
    let options = ServerOptions.new();
    options.bodyLimit = 10;
    options.timeout = Duration.fromMilliseconds(60);
    await spawn(ignore(serveAsync(listener, options, (request) => slowly(request))));

    // Slow requests do not keep others waiting.
    const start = Instant.now();
    let answers = Vector<Future<String>>.new();
    for (const _ of 0..20) { answers.push(converse(port, "GET /a?ms=40 HTTP/1.1\r\nConnection: close\r\n\r\n")); }
    for (const answer of await all(answers)) { assert(answer.startsWith("HTTP/1.1 200 OK\r\n") && answer.endsWith("\r\n\r\n/a 0")); }
    assert(start.elapsed().milliseconds() < 600);

    // Requests that arrive together are answered in order.
    const both = await converse(port, "GET /1?ms=5 HTTP/1.1\r\n\r\nPOST /2 HTTP/1.1\r\ncontent-LENGTH: 3\r\nConnection: close\r\n\r\nabc");
    assert(both.indexOf("/1 0")! < both.indexOf("/2 3")! && both.contains(" GMT\r\n"));

    assert((await converse(port, "POST / HTTP/1.1\r\nContent-Length: 11\r\n\r\n")).startsWith("HTTP/1.1 413 Content Too Large"));
    assert((await converse(port, "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\nff\r\n")).startsWith("HTTP/1.1 413"));
    assert((await converse(port, "nonsense\r\n\r\n")).startsWith("HTTP/1.1 400"));
    assert((await converse(port, "GET / HTTP/1.1\r\nbad header: 1\r\n\r\n")).startsWith("HTTP/1.1 400"));
    // The body never arrives, so the server gives up after its permission.
    assert((await converse(port, "POST / HTTP/1.1\r\nExpect: 100-continue\r\nContent-Length: 5\r\n\r\n")) == "HTTP/1.1 100 Continue\r\n\r\n");
    assert((await converse(port, "")) == "");
}

async function ignore(work: Future<Result<void, IoError>>): void { const _ = await work; }

test "a server that waits" {
    if (system() == System.Wasi) { return; }
    run(waiting());
}

async function sized(request: Request): Response {
    let response = Response.new(200);
    response.body.resize(request.target == "/large" ? 20000000 : 2, 'x');
    return response;
}

async function limited(): void {
    const listener = AsyncListener.bind("127.0.0.1", 0)!;
    const port = listener.port()!;
    let options = ServerOptions.new();
    options.timeout = Duration.fromMilliseconds(200);
    await spawn(ignore(serveAsync(listener, options, move (request) => sized(request))));
    // A client that sends one byte after the other is not idle, but slow.
    let slow = AsyncStream.connect("127.0.0.1", port)!;
    let isClosed = false;
    for (const byte of "GET / HTTP/1.1\r\nX: aaaaaaaaaaaaaaaaaaaaaaaaa\r\n\r\n".bytes()) {
        const start = Instant.now();
        await sleep(Duration.fromMilliseconds(20));
        assert(start.elapsed() < Duration.fromSeconds(5));
        if ((await slow.write([*byte])).isErr()) { isClosed = true; break; }
    }
    let out = Vector<u8>.new();
    const count = (await slow.read(1000, &mut out)).ok() ?? 0;
    assert(isClosed || count == 0, "a slow client was served");
    // A client that does not read the answer loses the connection.
    let lazy = AsyncStream.connect("127.0.0.1", port)!;
    (await lazy.write("GET /large HTTP/1.1\r\n\r\n".bytes()))!;
    await sleep(Duration.fromMilliseconds(2000));
    let total: usize = 0;
    while (true) {
        let part = Vector<u8>.new();
        const size = (await lazy.read(65536, &mut part)).ok() ?? 0;
        if (size == 0) { break; }
        total += size;
    }
    assert(total < 20000000, "a client that does not read was served");
}

test "a server gives up on slow clients" {
    if (system() == System.Wasi) { return; }
    run(limited());
}

test "dates in headers" {
    assert(DateTime.fromUnixSeconds(784111777).toHttp() == "Sun, 06 Nov 1994 08:49:37 GMT");
}

// Answers with the number of requests that run at the same time.
async function crowded(request: Request, now: Rc<Cell<i32>>): Response {
    now.get().update((count) => { *count += 1; });
    await sleep(Duration.fromMilliseconds(request.target == "/slow" ? 5000 : 30));
    const most = now.get().get();
    now.get().update((count) => { *count -= 1; });
    return request.target == "/count" ? Response.text(200, `${most}`) : handle(request);
}

async function together(http2: bool): void {
    const listener = AsyncListener.bind("127.0.0.1", 0)!;
    const port = listener.port()!;
    const now = Rc.new(Cell.new(0));
    const given = now.share();
    await spawn(ignore(serveAsync(listener, ServerOptions.new(), move (request) => crowded(request, given.share()))));
    const base = `http://127.0.0.1:${port}`;
    let client = AsyncClient.new();
    client.http2WithoutTls = http2;
    client.connections = 4;
    client.timeout = Duration.fromMilliseconds(1000);
    // More than one connection of HTTP/2 takes at once.
    let urls = Vector<String>.new();
    for (const _ of 0..250) { urls.push(`${base}/count`); }
    let most: i64 = 0;
    for (const response of (await all(urls.map((url) => client.get(url)))).iterate()) {
        assert(response.isOk(), "a response");
        most = most.max(String.fromUtf8(&response!.body)!.parseI64()!);
    }
    assert(http2 ? most > 50 && most <= 100 : most == 4, `${most} at once`);
    // The same rules as for the other client.
    const echo = (await client.post(`${base}/echo`, "text/plain", "x".repeat(300000).bytes()))!;
    assert(echo.status == 201 && echo.body.length == 300000 && echo.headers.get("X-Type") == "text/plain", "a body");
    assert((await client.get(`${base}/zip`))!.asText()! == "squeezed".repeat(50), "gzip");
    assert((await client.get(`${base}/go/x`))!.status == 201, "a redirect");
    client.headers.set("Authorization", "key");
    assert((await client.get(`${base}/secret`))!.asText()! == "key", "a header of the client");
    for (const way of ["away", "away/back"]) {
        assert((await client.get(`${base}/${*way}`))!.asText()! == "none", *way);
    }
    // Nobody waits for the first one any more, and the second gives up.
    assert((await timeout(client.get(`${base}/slow`), Duration.fromMilliseconds(50))).isNone(), "a canceled request");
    assert((await client.get(`${base}/slow`)).err() == IoError.TimedOut, "a slow server");
    assert((await client.get(`${base}/count`))!.status == 200, "after an error");
    assert((await client.get("nonsense")).err() == IoError.InvalidInput, "a broken address");
}

test "an async client sends requests at the same time" {
    if (system() == System.Wasi) { return; }
    run(together(false));
    run(together(true));
}

async function once(client: &AsyncClient, url: String): u16 {
    return (await client.get(&url))!.status;
}

test "an async client can be used by one executor after another" {
    if (system() == System.Wasi) { return; }
    const address = start();
    for (const http2 of [false, true]) {
        let client = AsyncClient.new();
        client.http2WithoutTls = *http2;
        for (const _ of 0..3) { assert(run(once(&client, `http://${address}/hello?x=1`)) == 200); }
    }
}

test "http/2 of encrypted connections does not affect others" {
    if (system() == System.Wasi) { return; }
    // This server ends every connection that does not start with HTTP/1.1.
    const listener = TcpListener.bind("127.0.0.1", 0)!;
    const port = listener.port()!;
    let server = Thread.start(move () => {
        for (const _ of 0..2) {
            let stream = listener.accept()!;
            let head = Vector<u8>.new();
            const _ = stream.read(4096, &mut head);
            if (!head.startsWith("GET / HTTP/1.1".bytes())) { continue; }
            const _ = stream.write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok".bytes());
        }
    })!;
    const place = `http://127.0.0.1:${port}/`;
    let client = Client.new();
    client.http2 = true;
    assert(client.get(&place)!.asText() == "ok");
    let other = AsyncClient.new();
    other.http2 = true;
    assert(run(other.get(&place))!.asText() == "ok");
    server.join();
}
