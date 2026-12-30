import { AsyncListener, run } from "std/async";
import { get, post, Request, Response, send, serve } from "std/http";
import { TcpStream } from "std/net";
import { System, system } from "std/os";
import { Thread } from "std/thread";
import { channel } from "std/sync";

function handle(request: Request): Response {
    if (request.target == "/hello?x=1") { return Response.text(200, `${request.method} hello`); }
    if (request.target == "/echo") {
        let response = Response.new(201);
        response.headers.set("X-Type", request.headers.get("content-type") ?? "none");
        response.body = request.body.clone();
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
    assert(head.status == 200 && head.body.isEmpty() && head.headers.get("Content-Length") == "10");
}

test "messages on the wire" {
    if (system() == System.Wasi) { return; }
    const address = start();
    const chunks = "POST /echo HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n4\r\nwiki\r\n5;note=1\r\npedia\r\n0\r\nTrailer: 1\r\n\r\n";
    const first = raw(&address, chunks);
    assert(first.startsWith("HTTP/1.1 201 Created\r\n") && first.endsWith("\r\n\r\nwikipedia"));
    const two = "GET /hello?x=1 HTTP/1.1\r\n\r\nGET /hello?x=1 HTTP/1.1\r\nConnection: close\r\n\r\n";
    assert(raw(&address, two).split("GET hello").count() == 3);
    const invalid = [
        "GET /\r\n\r\n",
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
    assert(send("https://example.com", Request.new("GET", "/")).isErr());
}
