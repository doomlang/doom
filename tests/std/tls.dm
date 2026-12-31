import { all, AsyncListener, AsyncStream, both, run, spawn, Workers } from "std/async";
import { AsyncClient, Client, Response, serveAsync, ServerOptions } from "std/http";
import { TcpListener, TcpStream } from "std/net";
import { IoError, System, system } from "std/os";
import { environment } from "std/process";
import { Thread } from "std/thread";
import { AsyncTlsStream, certificatesFromPem, TlsOptions, TlsServer, TlsStream } from "std/tls";

// These belong to nobody, and are only good for tests.
const CURVE_CERTIFICATE: str = "-----BEGIN CERTIFICATE-----\nMIIBejCCASCgAwIBAgIUXbqeqbzbBQ/H0hDevBs2Poa1iqkwCgYIKoZIzj0EAwIw\nFDESMBAGA1UEAwwJbG9jYWxob3N0MCAXDTI2MTIzMDE2MTkyNFoYDzIxMjYxMjA2\nMTYxOTI0WjAUMRIwEAYDVQQDDAlsb2NhbGhvc3QwWTATBgcqhkjOPQIBBggqhkjO\nPQMBBwNCAATHMB4fkBDTZgWGa8JCCApDP6i+BPk4L9XHm+lNizQ4ce9QcEzgZBwj\nSiwtyHtWpyBgyA/uaTlKuXiSRnl4wqOOo04wTDAdBgNVHQ4EFgQUpcBGOz5KtT5l\nvN4wR+S35NBCOjwwDwYDVR0TAQH/BAUwAwEB/zAaBgNVHREEEzARgglsb2NhbGhv\nc3SHBH8AAAEwCgYIKoZIzj0EAwIDSAAwRQIgdwOLu1zUrq4yeTRu99l1NvfUcuaJ\nkvLLjRp/ZDl69twCIQDTZX5SnH2ehsJlNz8Y9+2Z8xg0dSFv8mY5b5kIn2HiOQ==\n-----END CERTIFICATE-----";
const CURVE_KEY: str = "-----BEGIN PRIVATE KEY-----\nMIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgNcgnONJzqxOpMXcl\n+KlwSkwPxeFtPAdz8WAByQFAFvmhRANCAATHMB4fkBDTZgWGa8JCCApDP6i+BPk4\nL9XHm+lNizQ4ce9QcEzgZBwjSiwtyHtWpyBgyA/uaTlKuXiSRnl4wqOO\n-----END PRIVATE KEY-----";
const RSA_CERTIFICATE: str = "-----BEGIN CERTIFICATE-----\nMIIDBjCCAe6gAwIBAgIUUjAmDv18BqMuGidcgrwlX2nOYUwwDQYJKoZIhvcNAQEL\nBQAwFDESMBAGA1UEAwwJbG9jYWxob3N0MCAXDTI2MTIzMDE2MTkyNFoYDzIxMjYx\nMjA2MTYxOTI0WjAUMRIwEAYDVQQDDAlsb2NhbGhvc3QwggEiMA0GCSqGSIb3DQEB\nAQUAA4IBDwAwggEKAoIBAQCuGE7r0X7JMnRi60Ba2dzZRcy9vtMwYZQRaQrCJ7wu\nvX5i0c1BF2aGZ6Mm1wxlbPO8Q4Nx33Un9s2a62K8TRiVgRSx5GsdhF8vgc7Z22A+\npAMBSNXhjFoRM+LlD/Fz+56l+7bFhsnSMd2QUgDL+KybSEKQEj6fPl5Y5M609GaY\n1pK7YRrmHNSOyn5AyPre3XPUMeNywzhnzohJB4e716jXGD6Ae7gXNqbnKsT39hpt\nn8o3q9hjey/m8RppjCD1c+PiULncCMtvaVJq5YB6ZSozs7IC0pugiCKgGner4qaC\nmkf7SJwmjZ4WhFc6KJZcaUf0hmRRBpB66PiM2D9nXdSzAgMBAAGjTjBMMB0GA1Ud\nDgQWBBSxRb7bnvpebhoe2fcNqoYFpksaxzAPBgNVHRMBAf8EBTADAQH/MBoGA1Ud\nEQQTMBGCCWxvY2FsaG9zdIcEfwAAATANBgkqhkiG9w0BAQsFAAOCAQEAinT8+G8V\nDGeo+pzSwEmNPPAfT5I93hl0+Lx3P30XCvUn86JyIZ6i57jC+F6X+6IiASVtZd2p\ncomMxI1mk5+kRMkXzjAd/XDaucBm01m3QeBy/nI/VJUAtyd1pRIaAE3/NEo0xY7I\nB+X9Wmxz4dvvQJXzEcUSAt2Tb0IIEcaPPKgipzuy3ZFzAhanlPTS3n3UghfexWtE\npEOFCg+56adgPSelPOgvKoAX1Ap0jXHHmXsrsyaHWp54kPGJjm8ES2i5vdQ3QsKC\niHvFgxaMxfE4jA+LDP3zlzCpySha0Hapu6U3nJgE2woIMVjnuVBdbKi9xSc9pQjn\nUWo6GN+NO0VZtA==\n-----END CERTIFICATE-----";
const RSA_KEY: str = "-----BEGIN PRIVATE KEY-----\nMIIEugIBADANBgkqhkiG9w0BAQEFAASCBKQwggSgAgEAAoIBAQCuGE7r0X7JMnRi\n60Ba2dzZRcy9vtMwYZQRaQrCJ7wuvX5i0c1BF2aGZ6Mm1wxlbPO8Q4Nx33Un9s2a\n62K8TRiVgRSx5GsdhF8vgc7Z22A+pAMBSNXhjFoRM+LlD/Fz+56l+7bFhsnSMd2Q\nUgDL+KybSEKQEj6fPl5Y5M609GaY1pK7YRrmHNSOyn5AyPre3XPUMeNywzhnzohJ\nB4e716jXGD6Ae7gXNqbnKsT39hptn8o3q9hjey/m8RppjCD1c+PiULncCMtvaVJq\n5YB6ZSozs7IC0pugiCKgGner4qaCmkf7SJwmjZ4WhFc6KJZcaUf0hmRRBpB66PiM\n2D9nXdSzAgMBAAECggEAQ1tMTZjEQPuwZAU45O2dsMJ8sH0AIJvgOcw2SWAuQrc2\nCu25SBHRrPaz/Pb+6M76jkBgvtIB9fBbJDEmBkyd0loas6j4eHcajLrgWRGzbwjt\n0LVpatZuknFMu+srNACKJRX6ZPn9Y8G/Q3M2s7QGtB2FA1DLwbjTr/j2sLRObZsT\nmVIOnNoLKlvhovme+WisBMmNzadI/jc3NhsmS1b921pkiXHZLWEWi7WmuO5RdwuI\nTuxzDAuF26uudxCTM/08e5Ht6zNRxxnpg17bHLWkniDW+O7d+7vw70F7iF4R/KWh\nt0RdLsvGjMHgyvuR4NjG5MzKlhBsE6QAxPkj0UaOQQKBgQDe0qjMiWKWK+zIoD5a\nUtGHhl1FIlaergyblmWFoqhK5uX9Ic0UxHCriM1Cj6oYgGZU0pJldKMi8G4NTg89\nZ7qdyTKCxscEtgld8yzFVUDN6B1T3NjDAOKgJSsZdlrAgByz6xduvHAu3PmQvtw4\npNgEXFiM+8P5tznQocbYC8UKuQKBgQDIBEk/jU3PXS5wYOcCFiBNk5mMrIf+wOdO\nfyibai8nJxOvYUh6YX2xk8rjOXCcyf+snd96CSYix2hV0BlRMWY814IxdUefSLQ7\naTg91cct2tu86fIFv2j3SBDmU/cDlZ3cyZQI/ux5b9CqfHc/BTNpf/3evCu/9NTz\nuyb2GBb0ywKBgFDdUrUoBsdJGZ2Vygstky0D7kVwuM7Ni3XLlvxwk3LbaQv8gFjR\nEbKu6w8E5E4QCxMteEOpmKrNZqMdeRpn0qoAonwjd4aWKcAWyGC1F9eiLUKKG4Bp\nidVkp8eN1FGYLNJ+tvpRGMVpHIkTOwizilHK0bgYhn7RqAG3NFqjqtbBAn8ZAHAn\ngYI4aW1knrhBioJ/L/QBoY9eSL6hEUQCKUO7oSbUxVRJ9+W+TLsPrB5neth6u0Ez\n//DEaCiikWCYxZQCBu4/QGmzf2MICh79m7tKABF3i8a08TgtsNRr9hLqX8lbz9ax\nSSxGAbQTm3tMZVoH1ffl35+YXwI/dSVpnZlBAoGABzdtft7bPq3lP/idI6n65Sn4\n+SVBG05+Xnf/upmlGwemPdTqi3uQrlzqekt354dvawEagfvi9zDY+gNC2vdBHX+S\nUqtZlgCtIAm0/9t3CNrDHTdbJ12dD/NBwYgf+yTGJrRZVVK8MODYvUtXlnm5oTQw\nxHWCwL/c8vnjFjehe+Q=\n-----END PRIVATE KEY-----";

// Null on systems without a library.
function identity(certificate: str, key: str, protocols: []str): TlsServer | null {
    return match (TlsServer.fromPem(certificate, key, protocols)) {
        Ok(server) => Some(server),
        Err(error) => { assert(error == IoError.Unsupported, &error.toString()); return null; },
    };
}

// The library of macOS never chooses a protocol for a server.
function canChoose(): bool {
    return system() != System.MacOs || environment("DYLD_LIBRARY_PATH") != null;
}

function trusting(certificate: str, protocols: []str): TlsOptions {
    let options = TlsOptions.new();
    options.certificate = Some(certificatesFromPem(certificate).expect("a certificate").removeAt(0));
    for (const name of protocols) { options.protocols.push(String.from(*name)); }
    return options;
}

function serveOne(listener: &TcpListener, server: &TlsServer): Result<usize, IoError> {
    let stream = TlsStream.accept(listener.accept()?, server)?;
    let bytes = Vector<u8>.new();
    let total: usize = 0;
    while (stream.read(30000, &mut bytes)? > 0) {
        stream.write(&bytes)?;
        total += bytes.length;
        bytes.clear();
    }
    return Ok(total);
}

// A server for one connection that returns what it receives.
function echo(server: TlsServer): (u16, Thread<Result<usize, IoError>>) {
    const listener = TcpListener.bind("127.0.0.1", 0).expect("a port");
    const port = listener.port().expect("a port");
    return (port, Thread.start(move () => serveOne(&listener, &server)).expect("a thread"));
}

test "both kinds of keys" {
    for (const (certificate, key) of [(CURVE_CERTIFICATE, CURVE_KEY), (RSA_CERTIFICATE, RSA_KEY)]) {
        const server = identity(*certificate, *key, []);
        if (server == null) { return; }
        let (port, thread) = echo(server!);
        const stream = TcpStream.connect("127.0.0.1", port).expect("a connection");
        let client = TlsStream.overWith(stream, "localhost", &trusting(*certificate, [])).expect("an encrypted connection");
        assert(client.protocol() == "");
        let bytes = Vector<u8>.new();
        client.write("hello".bytes()).expect("write");
        while (bytes.length < 5) { client.read(100, &mut bytes).expect("read"); }
        assert(bytes.asSlice() == "hello".bytes());
        drop(client);
        assert(thread.join().expect("a clean end") == 5);
    }
}

test "agree on a protocol" {
    for (const (offer, expected) of [("h2", "h2"), ("other", ""), ("http/1.1", "http/1.1")]) {
        const server = identity(CURVE_CERTIFICATE, CURVE_KEY, ["h2", "http/1.1"]);
        if (server == null) { return; }
        let (port, thread) = echo(server!);
        const stream = TcpStream.connect("127.0.0.1", port).expect("a connection");
        let client = TlsStream.overWith(stream, "localhost", &trusting(CURVE_CERTIFICATE, [*offer])).expect("an encrypted connection");
        assert(client.protocol() == (canChoose() ? *expected : ""), &client.protocol());
        // Closing with unread messages of the handshake would reset the connection.
        client.write("x".bytes()).expect("write");
        let bytes = Vector<u8>.new();
        while (bytes.isEmpty()) { client.read(100, &mut bytes).expect("read"); }
        drop(client);
        assert(thread.join().expect("a clean end") == 1);
    }
}

test "reject other certificates" {
    for (const options of &[trusting(RSA_CERTIFICATE, []), TlsOptions.new()]) {
        const server = identity(CURVE_CERTIFICATE, CURVE_KEY, []);
        if (server == null) { return; }
        let (port, thread) = echo(server!);
        const stream = TcpStream.connect("127.0.0.1", port).expect("a connection");
        match (TlsStream.overWith(stream, "localhost", options)) {
            Ok(_) => panic("accepted"),
            Err(error) => assert(error == IoError.Untrusted, &error.toString()),
        }
        const _ = thread.join();
    }
}

test "reject broken keys and certificates" {
    if (identity(CURVE_CERTIFICATE, CURVE_KEY, []) == null) { return; }
    const broken = CURVE_CERTIFICATE.replace("MII", "MIA");
    for (const (certificate, key) of [("", CURVE_KEY), (CURVE_CERTIFICATE, ""), (broken.asStr(), CURVE_KEY), (CURVE_CERTIFICATE, CURVE_CERTIFICATE)]) {
        assert(TlsServer.fromPem(*certificate, *key, []).isErr());
    }
    assert(certificatesFromPem("-----BEGIN CERTIFICATE-----").isErr());
    assert(certificatesFromPem("-----BEGIN CERTIFICATE-----\n?\n-----END CERTIFICATE-----").isErr());
    assert(certificatesFromPem("nothing").expect("no certificates").isEmpty());
}

async function answer(listener: AsyncListener, server: TlsServer): Result<usize, IoError> {
    let stream = (await AsyncTlsStream.accept((await listener.accept())?, server))?;
    let bytes = Vector<u8>.new();
    let total: usize = 0;
    // The other side only reads after it wrote everything, so both fill up.
    while (total < 3000000) {
        const count = (await stream.read(50000, &mut bytes))?;
        if (count == 0) { return Err(IoError.InvalidData); }
        total += count;
    }
    (await stream.write(&bytes))?;
    return Ok(total);
}

async function ask(port: u16): Result<bool, IoError> {
    const stream = AsyncStream.connect("127.0.0.1", port)?;
    let client = (await AsyncTlsStream.over(stream, String.from("localhost"), trusting(CURVE_CERTIFICATE, ["h2"])))?;
    let sent = Vector<u8>.new();
    for (const i of 0..3000000) { sent.push((i * 7 % 251) as u8); }
    (await client.write(&sent))?;
    let received = Vector<u8>.new();
    while ((await client.read(65536, &mut received))? > 0) {}
    assert(received.length == sent.length, `${received.length} bytes`);
    assert(client.protocol() == "h2" || !canChoose(), &client.protocol());
    return Ok(received == sent);
}

test "large transfers without blocking" {
    const server = identity(CURVE_CERTIFICATE, CURVE_KEY, ["h2"]);
    if (server == null) { return; }
    const listener = AsyncListener.bind("127.0.0.1", 0).expect("a port");
    const port = listener.port().expect("a port");
    const (served, asked) = run(both(answer(listener, server!), ask(port)));
    assert(served.expect("the server") == 3000000);
    assert(asked.expect("the client"));
}

async function greeting(name: String): Response {
    return Response.text(200, `hello ${name}`);
}

async function serveSecurely(listener: AsyncListener, server: TlsServer): void {
    let options = ServerOptions.new();
    options.tls = Some(server);
    const _ = await serveAsync(listener, options, move (request) => greeting(request.target));
}

function visit(port: u16): Result<void, IoError> {
    for (const isNew of [false, true]) {
        let client = Client.new();
        client.http2 = *isNew;
        client.certificate = trusting(CURVE_CERTIFICATE, []).certificate;
        for (const _ of 0..3) { assert(client.get(`https://localhost:${port}/ada`)?.asText()! == "hello /ada"); }
    }
    assert(Client.new().get(`https://localhost:${port}/`).err()! == IoError.Untrusted);
    return Ok();
}

async function secured(server: TlsServer): Result<void, IoError> {
    const listener = AsyncListener.bind("localhost", 0)?;
    const port = listener.port()?;
    await spawn(serveSecurely(listener, server));
    for (const isNew of [false, true]) {
        let client = AsyncClient.new();
        client.http2 = *isNew;
        client.certificate = trusting(CURVE_CERTIFICATE, []).certificate;
        const urls = (0..20).map((i) => `https://localhost:${port}/${i}`).collect();
        const responses = await all(urls.map((url) => client.get(url)));
        for (const i of 0..20) { assert(responses[i]!.asText()! == `hello /${i}`, "several requests at once"); }
    }
    const workers = Workers.start(1)?;
    return await workers.run(move () => visit(port));
}

test "a server with encryption" {
    const server = identity(CURVE_CERTIFICATE, CURVE_KEY, ["h2", "http/1.1"]);
    if (server == null) { return; }
    run(secured(server!)).expect("the client");
}
