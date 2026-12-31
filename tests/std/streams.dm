// Bodies that are sent and received part by part.
import { AsyncListener, both, run, sleep } from "std/async";
import { File, removeFile } from "std/fs";
import { AsyncClient, BodyPart, Client, Request, Response, serveAsync, ServerOptions } from "std/http";
import { TcpListener, TcpStream } from "std/net";
import { IoError, System, system } from "std/os";
import { Thread } from "std/thread";
import { sha1 } from "std/hash";
import { encode } from "std/hex";
import { Duration, unixNanoseconds } from "std/time";
import { fileRequest, fileResponse, serverEvent } from "std/web";

// Parts of 65536 equal bytes, each one other than the last.
async function part(index: u32, count: u32, pause: i64, breaks: bool): BodyPart {
    if (pause > 0) { await sleep(Duration.fromMilliseconds(pause)); }
    if (index == count) { return breaks ? Err(IoError.InvalidData) : Ok(None); }
    let bytes = Vector<u8>.new();
    // An empty part is not the end.
    if (index != 1) { bytes.resize(65536, (index % 256) as u8); }
    return Ok(Some(bytes));
}

function parts(count: u32, pause: i64, breaks: bool): Response {
    let index: u32 = 0;
    return Response.stream(200, move () => {
        index += 1;
        return part(index - 1, count, pause, breaks);
    });
}

async function answer(request: Request): Response {
    return match (request.path()) {
        "/few" => parts(4, 20, false),
        "/many" => parts(400, 0, false),
        "/broken" => parts(3, 0, true),
        "/sized" => sized("196608"),
        "/short" => sized("300000"),
        "/long" => sized("5"),
        "/file" => fileResponse(&request, ".", request.query("name") ?? String.new()),
        "/hash" => Response.text(200, `${request.body.length} ${encode(&sha1(&request.body))} ${request.headers.get("Transfer-Encoding") ?? "sized"}`),
        "/moved" | "/kept" => {
            let response = Response.new(request.path() == "/moved" ? 303 : 307);
            response.headers.set("Location", "/few");
            response
        },
        _ => Response.text(404, "nothing here"),
    };
}

function sized(length: str): Response {
    let response = parts(4, 0, false);
    response.headers.set("Content-Length", length);
    return response;
}

function start(): u16 {
    const listener = AsyncListener.bind("127.0.0.1", 0).expect("bind");
    const port = listener.port().expect("port");
    let own = Some(listener);
    Thread.start(move () => { const _ = run(serveAsync(own.take()!, ServerOptions.new(), (request) => answer(request))); }).expect("thread");
    return port;
}

function receive(client: &mut Client, url: str): Result<(Response, usize, usize), IoError> {
    let (total, calls) = (0 as usize, 0 as usize);
    let response = client.receive(url, Request.new("GET", &url[url.lastIndexOf("/")!..]), (bytes) => {
        total += bytes.length;
        calls += 1;
        return Ok();
    })?;
    return Ok((response, total, calls));
}

test "bodies in parts" {
    if (system() == System.Wasi) { return; }
    const place = `http://127.0.0.1:${start()}`;
    let client = Client.new();
    // Twice, because the connection stays usable.
    for (const _ of 0..2) {
        const (response, total, calls) = receive(&mut client, `${place}/few`)!;
        assert(response.status == 200 && response.body.isEmpty() && total == 196608 && calls >= 3);
        assert(response.headers.get("Transfer-Encoding") == "chunked");
    }
    // More than the limit for bodies in the memory.
    client.bodyLimit = 1000000;
    assert(receive(&mut client, `${place}/many`)!.1 == 399 * 65536);
    assert(client.get(`${place}/many`).isErr());
    assert(client.get(`${place}/few`)!.body.length == 196608);
    const (sizedResponse, total, _) = receive(&mut client, `${place}/sized`)!;
    assert(total == 196608 && sizedResponse.headers.get("Content-Length") == "196608");
    for (const path of ["/broken", "/short", "/long"]) { assert(receive(&mut client, `${place}${*path}`).isErr(), *path); }
    // The body of an error is in the response.
    const (missing, nothing, _) = receive(&mut client, `${place}/other`)!;
    assert(missing.status == 404 && missing.asText() == "nothing here" && nothing == 0);
    const head = client.send(`${place}/few`, Request.new("HEAD", "/few"))!;
    assert(head.status == 200 && head.body.isEmpty());
    // An error of the function ends the transfer.
    const failed = client.receive(`${place}/few`, Request.new("GET", "/few"), (_) => Err(IoError.InvalidInput));
    assert(failed.isErr());
}

test "bodies in parts for old clients" {
    if (system() == System.Wasi) { return; }
    let stream = TcpStream.connect("127.0.0.1", start())!;
    stream.writeText("GET /few HTTP/1.0\r\n\r\n")!;
    let all = Vector<u8>.new();
    stream.readToEnd(&mut all)!;
    const text = String.fromUtf8Lossy(&all);
    assert(!text.contains("chunked") && all.length - text.indexOf("\r\n\r\n")! - 4 == 196608);
}

async function overOneConnection(place: String): void {
    let client = AsyncClient.new();
    client.http2WithoutTls = true;
    // Several at once, and one that takes its time.
    const few = client.get(`${place}/few`);
    assert((await client.get(`${place}/many`))!.body.length == 399 * 65536);
    assert((await few)!.body.length == 196608);
    assert((await client.get(`${place}/sized`))!.body.length == 196608);
    assert((await client.get(`${place}/broken`)).isErr());
    assert((await client.get(`${place}/other`))!.status == 404);
}

test "bodies in parts over HTTP/2" {
    if (system() == System.Wasi) { return; }
    run(overOneConnection(`http://127.0.0.1:${start()}`));
}

test "large files are sent in parts" {
    if (system() == System.Wasi) { return; }
    const name = `streams-${unixNanoseconds()}.bin`;
    let content = Vector<u8>.new();
    for (const i of 0..3000000) { content.push((i % 251) as u8); }
    File.create(&name)!.write(&content)!;
    const place = `http://127.0.0.1:${start()}/file?name=${name}`;
    let client = Client.new();
    let copy = Vector<u8>.new();
    const whole = client.receive(&place, Request.new("GET", `/file?name=${name}`), (bytes) => {
        copy.append(bytes);
        return Ok();
    });
    let request = Request.new("GET", `/file?name=${name}`);
    request.headers.set("Range", "bytes=1000-2000999");
    const range = client.send(&place, request);
    removeFile(&name)!;
    assert(whole!.headers.get("Content-Length") == "3000000" && copy == content);
    const range = range!;
    assert(range.status == 206 && range.body.asSlice() == content[1000..2001000]);
}

// Send bytes one after the other, so that every border is seen.
function trickle(listener: TcpListener, bytes: String): void {
    let stream = listener.accept().expect("accept");
    let request = Vector<u8>.new();
    const _ = stream.read(4096, &mut request);
    for (const byte of bytes.bytes()) {
        if (stream.write([*byte]).isErr()) { return; }
    }
}

test "chunks that arrive in pieces" {
    if (system() == System.Wasi) { return; }
    for (const (body, isRight) of [("3\r\nabc\r\n2;x=y\r\nde\r\n0\r\n\r\n", true), ("3\r\nabcd\r\n0\r\n\r\n", false), ("3\r\nabc\r\n", false)]) {
        const listener = TcpListener.bind("127.0.0.1", 0)!;
        const port = listener.port()!;
        let given = Some(listener);
        const text = `HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n${*body}`;
        let thread = Thread.start(move () => trickle(given.take()!, text.clone()))!;
        let found = Vector<u8>.new();
        let client = Client.new();
        const response = client.receive(`http://127.0.0.1:${port}/`, Request.new("GET", "/"), (bytes) => {
            found.append(bytes);
            return Ok();
        });
        assert(response.isOk() == *isRight, *body);
        assert(!*isRight || found.asSlice() == "abcde".bytes());
        thread.join();
    }
}

test "events for browsers" {
    assert(serverEvent("", "a") == "data: a\n\n");
    assert(serverEvent("news", "a\r\nb\rc") == "event: news\ndata: a\ndata: b\ndata: c\n\n");
    assert(serverEvent("x\ndata: y", "a") == "data: a\n\n");
}

function upload(target: str, count: u32, breaks: bool): Request {
    let index: u32 = 0;
    return Request.stream("POST", target, move () => {
        index += 1;
        return part(index - 1, count, 0, breaks);
    });
}

async function downloads(place: String): Result<void, IoError> {
    let client = AsyncClient.new();
    client.timeout = Duration.fromSeconds(10);
    // More than the client would keep in the memory, and twice over one connection.
    client.bodyLimit = 1000000;
    for (const (path, wanted) of [("/many", 399 * 65536 as usize), ("/few", 196608), ("/sized", 196608), ("/moved", 196608)]) {
        let download = (await client.download(`${place}${*path}`, Request.new("GET", *path)))?;
        assert(download.response.status == 200 && download.response.body.isEmpty());
        let total: usize = 0;
        while ((await download.next())? is Some(bytes)) { total += bytes.length; }
        assert(total == *wanted, `${path} ${total}`);
        assert((await download.next())? == null);
    }
    for (const path of ["/broken", "/short", "/long"]) {
        let download = (await client.download(`${place}${*path}`, Request.new("GET", *path)))?;
        let failed = false;
        while (!failed) {
            match (await download.next()) { Ok(bytes) => assert(bytes != null, *path), Err(_) => { failed = true; } }
        }
    }
    let missing = (await client.download(`${place}/other`, Request.new("GET", "/other")))?;
    assert(missing.response.status == 404 && (await missing.next())? == "nothing here".bytes().toVector());
    let head = (await client.download(`${place}/few`, Request.new("HEAD", "/few")))?;
    assert(head.response.status == 200 && (await head.next())? == null);
    // Two at once, and one that nobody reads to the end.
    const (one, two) = await both(client.download(`${place}/many`, Request.new("GET", "/many")), client.get(`${place}/few`));
    assert(one?.response.status == 200 && two?.body.length == 196608);
    // Uploads, also after a connection was used.
    for (const _ of 0..2) {
        const answer = (await client.send(`${place}/hash`, upload("/hash", 3, false)))?;
        assert(answer.asText()!.startsWith("131072 ") && answer.asText()!.endsWith(" chunked"));
    }
    assert((await client.send(`${place}/hash`, upload("/hash", 3, true))) is Err(InvalidData));
    assert((await client.send(`${place}/moved`, upload("/moved", 3, false)))?.body.length == 196608);
    assert((await client.send(`${place}/kept`, upload("/kept", 3, false)))?.status == 307);
    let short = upload("/hash", 3, false);
    short.headers.set("Content-Length", "5");
    assert((await client.send(`${place}/hash`, short)) is Err(InvalidData));
    let wrong = upload("/hash", 3, false);
    wrong.headers.set("Content-Length", "many");
    assert((await client.send(`${place}/hash`, wrong)) is Err(InvalidInput));
    return Ok();
}

test "async clients receive and send in parts" {
    if (system() == System.Wasi) { return; }
    run(downloads(`http://127.0.0.1:${start()}`))!;
}

test "uploads" {
    if (system() == System.Wasi) { return; }
    const place = `http://127.0.0.1:${start()}`;
    let client = Client.new();
    for (const _ of 0..2) { assert(client.send(`${place}/hash`, upload("/hash", 3, false))!.asText()!.startsWith("131072 ")); }
    assert(client.send(`${place}/hash`, upload("/hash", 3, true)).isErr());
    assert(client.send(`${place}/kept`, upload("/kept", 3, false))!.status == 307);
    const name = `upload-${unixNanoseconds()}.txt`;
    let content = Vector<u8>.new();
    for (const i of 0..3000000) { content.push((i % 251) as u8); }
    File.create(&name)!.write(&content)!;
    const request = fileRequest("PUT", "/hash", &name)!;
    assert(request.isStream() && request.headers.get("Content-Type") == "text/plain; charset=utf-8");
    const answer = client.send(`${place}/hash`, request);
    removeFile(&name)!;
    assert(answer!.asText()! == `3000000 ${encode(&sha1(&content))} sized`);
    assert(fileRequest("PUT", "/", ".") is Err(InvalidInput));
}

test "a server that does not want the body" {
    if (system() == System.Wasi) { return; }
    const listener = TcpListener.bind("127.0.0.1", 0)!;
    const port = listener.port()!;
    let thread = Thread.start(move () => {
        for (const _ of 0..2) {
            let stream = listener.accept()!;
            const _ = stream.read(100, &mut Vector.new());
            const _ = stream.writeText("HTTP/1.1 413 Too Large\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        }
    })!;
    // The system can throw the answer away when the connection breaks, but the
    // client must not hang.
    const place = `http://127.0.0.1:${port}/`;
    match (Client.new().send(&place, upload("/", 400, false))) { Ok(response) => assert(response.status == 413), Err(error) => assert(error != IoError.TimedOut) }
    match (run(AsyncClient.new().send(&place, upload("/", 400, false)))) { Ok(response) => assert(response.status == 413), Err(error) => assert(error != IoError.TimedOut) }
    thread.join();
}
