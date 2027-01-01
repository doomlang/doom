// Encrypted connections, for clients and servers.
//
// The library of the system encrypts and checks certificates: Secure
// Transport on macOS, Schannel on Windows, and OpenSSL on Linux, which must
// be installed there. Other systems report `Unsupported`.
import { Reader, Writer } from "./io.dm";
import { AsyncStream } from "./async.dm";
import { decode as base64Decode } from "./base64.dm";
import { readText } from "./fs.dm";
import { TcpStream } from "./net.dm";
import { IoError, checkStatus } from "./os.dm";
import { Arc } from "./sync.dm";

extern "C" {
    function doom_rt_tls_server(
        chain: *const u8, chainLength: usize, key: *const u8, keyLength: usize, protocols: *const u8, protocolsLength: usize, out: *mut *mut void,
    ): i64;
    function doom_rt_tls_server_free(server: *mut void): void;
    function doom_rt_tls_start(
        server: *mut void, socket: i64, host: *const u8, length: usize, protocols: *const u8, protocolsLength: usize, wanted: *const u8,
        wantedLength: usize, out: *mut *mut void,
    ): i64;
    function doom_rt_tls_handshake(connection: *mut void): i64;
    function doom_rt_tls_wants_write(connection: *mut void): bool;
    function doom_rt_tls_protocol(connection: *mut void, to: *mut u8): i64;
    function doom_rt_tls_read(connection: *mut void, to: *mut u8, count: usize): i64;
    function doom_rt_tls_write(connection: *mut void, from: *const u8, count: usize): i64;
    function doom_rt_tls_close(connection: *mut void): void;
}

// What a client expects from a server.
export struct TlsOptions implements Clone {
    // Protocols to offer, the best one first, such as "h2" and "http/1.1".
    protocols: Vector<String>;
    // Accept only this certificate, in the form of `certificatesFromPem`,
    // whoever signed it and whatever names it has. This is for servers that
    // signed their own.
    certificate: Vector<u8> | null;

    function new(): TlsOptions {
        return TlsOptions { protocols: Vector.new(), certificate: null };
    }
}

// The certificates in a PEM file, in DER.
export function certificatesFromPem(text: str): Result<Vector<Vector<u8>>, IoError> {
    return pemBlocks(text, (label) => label == "CERTIFICATE");
}

function pemBlocks(text: str, isWanted: (str) => bool): Result<Vector<Vector<u8>>, IoError> {
    let found = Vector<Vector<u8>>.new();
    let rest = text;
    while (true) {
        const start = rest.indexOf("-----BEGIN ");
        if (start == null) { return Ok(found); }
        rest = rest[start + 11..];
        const labelEnd = rest.indexOf("-----").okOr(IoError.InvalidData)?;
        const label = rest[..labelEnd];
        rest = rest[labelEnd + 5..];
        const end = rest.indexOf(`-----END ${label}-----`).okOr(IoError.InvalidData)?;
        if (isWanted(label)) {
            let digits = String.new();
            for (const line of rest[..end].split("\n")) { digits.push(line.trim()); }
            found.push(base64Decode(&digits).okOr(IoError.InvalidData)?);
        }
        rest = rest[end..];
    }
}

// Names in the form that TLS sends.
function encodeProtocols(names: &Vector<String>): Result<Vector<u8>, IoError> {
    let out = Vector<u8>.new();
    for (const name of names) {
        if (name.isEmpty() || name.length > 255) { return Err(IoError.InvalidInput); }
        out.push(name.length as u8);
        out.append(name.bytes());
    }
    return Ok(out);
}

struct ServerState {
    pointer: *mut void;

    function drop(self: &mut ServerState): void {
        unsafe { doom_rt_tls_server_free(self.pointer); }
    }
}

// The library uses locks for what connections share.
unsafe extend ServerState implements ThreadSafe {}

// The certificate and the key of a server.
export struct TlsServer implements Clone {
    private state: Arc<ServerState>;

    // Read a chain of certificates, with that of the server first, and its
    // key without a password, both in PEM. `protocols` are those that the
    // server speaks, the best one first.
    //
    // Windows only reads keys that begin with "BEGIN PRIVATE KEY". On macOS,
    // the library never agrees on a protocol for a server.
    function fromPem(certificates: str, key: str, protocols: []str): Result<TlsServer, IoError> {
        let chain = Vector<u8>.new();
        for (const certificate of &certificatesFromPem(certificates)?) {
            for (const shift of [24, 16, 8, 0]) { chain.push((certificate.length >> *shift & 255) as u8); }
            chain.append(certificate);
        }
        const keys = pemBlocks(key, (label) => label.endsWith("PRIVATE KEY") && !label.startsWith("ENCRYPTED"))?;
        if (keys.isEmpty() || chain.isEmpty()) { return Err(IoError.InvalidData); }
        let names = Vector<String>.new();
        for (const name of protocols) { names.push(String.from(*name)); }
        const names = encodeProtocols(&names)?;
        let pointer = 0 as *mut void;
        checkStatus(unsafe {
            doom_rt_tls_server(
                chain.asSlice().pointer, chain.length, keys[0].asSlice().pointer, keys[0].length, names.asSlice().pointer, names.length, &mut pointer,
            )
        })?;
        return Ok(TlsServer { state: Arc.new(ServerState { pointer: pointer }) });
    }

    // Read the certificates and the key from files.
    function fromFiles(certificates: str, key: str, protocols: []str): Result<TlsServer, IoError> {
        return TlsServer.fromPem(&readText(certificates)?, &readText(key)?, protocols);
    }

    // Use the same certificate in another task or thread.
    function share(self: &TlsServer): TlsServer {
        return TlsServer { state: self.state.share() };
    }

    function clone(self: &TlsServer): TlsServer {
        return self.share();
    }
}

// The state of one connection in the library.
struct Session {
    pointer: *mut void;
    // Connections of a server need its certificate until they end.
    server: TlsServer | null;

    function client(socket: i64, host: str, options: &TlsOptions): Result<Session, IoError> {
        const names = encodeProtocols(&options.protocols)?;
        const wanted: []u8 = match (&options.certificate) { Some(bytes) => bytes.asSlice(), None => [] };
        let pointer = 0 as *mut void;
        checkStatus(unsafe {
            doom_rt_tls_start(
                0 as *mut void, socket, host.pointer, host.length, names.asSlice().pointer, names.length, wanted.pointer, wanted.length, &mut pointer,
            )
        })?;
        return Ok(Session { pointer: pointer, server: null });
    }

    function accept(socket: i64, server: &TlsServer): Result<Session, IoError> {
        const none = "";
        let pointer = 0 as *mut void;
        checkStatus(unsafe {
            doom_rt_tls_start(server.state.get().pointer, socket, none.pointer, 0, none.pointer, 0, none.pointer, 0, &mut pointer)
        })?;
        return Ok(Session { pointer: pointer, server: Some(server.share()) });
    }

    function handshake(self: &mut Session): Result<void, IoError> {
        checkStatus(unsafe { doom_rt_tls_handshake(self.pointer) })?;
        return Ok();
    }

    function wantsWrite(self: &Session): bool {
        return unsafe { doom_rt_tls_wants_write(self.pointer) };
    }

    function protocol(self: &Session): String {
        let bytes: [u8; 255] = [0; 255];
        const length = unsafe { doom_rt_tls_protocol(self.pointer, &mut bytes[0]) } as usize;
        return String.fromUtf8Lossy((&bytes)[..length]);
    }

    function read(self: &mut Session, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
        const count = limit.min(65536);
        const done = checkStatus(unsafe { doom_rt_tls_read(self.pointer, out.spare(count), count) })? as usize;
        unsafe { out.assumeWritten(done); }
        return Ok(done);
    }

    // After `WouldBlock`, the next call must have the same bytes.
    function writeSome(self: &mut Session, bytes: []u8): Result<usize, IoError> {
        return Ok(checkStatus(unsafe { doom_rt_tls_write(self.pointer, bytes.pointer, bytes.length) })? as usize);
    }

    function drop(self: &mut Session): void {
        unsafe { doom_rt_tls_close(self.pointer); }
    }
}

// Sockets that wait only give up when their time runs out.
function waited<T>(result: Result<T, IoError>): Result<T, IoError> {
    return result.mapErr((error) => error == IoError.WouldBlock ? IoError.TimedOut : error);
}

// A connection that closes on destruction.
export struct TlsStream implements Reader, Writer {
    // It says goodbye through the stream, so it is destroyed first.
    private session: Session;
    private stream: TcpStream;

    function connect(host: str, port: u16): Result<TlsStream, IoError> {
        return TlsStream.over(TcpStream.connect(host, port)?, host);
    }

    // Encrypt an open connection. The certificate of the server must belong to
    // `host` and lead to a root that the system trusts, or the result is
    // `Untrusted`. Limits for the time that operations take come from `stream`.
    function over(stream: TcpStream, host: str): Result<TlsStream, IoError> {
        return TlsStream.overWith(stream, host, &TlsOptions.new());
    }

    function overWith(stream: TcpStream, host: str, options: &TlsOptions): Result<TlsStream, IoError> {
        let session = Session.client(stream.handle, host, options)?;
        waited(session.handshake())?;
        return Ok(TlsStream { session: session, stream: stream });
    }

    // The side of the server for a connection that it accepted.
    function accept(stream: TcpStream, server: &TlsServer): Result<TlsStream, IoError> {
        let session = Session.accept(stream.handle, server)?;
        waited(session.handshake())?;
        return Ok(TlsStream { session: session, stream: stream });
    }

    // The protocol that both sides agreed on, or an empty text.
    function protocol(self: &TlsStream): String {
        return self.session.protocol();
    }

    // Append up to `limit` bytes. Zero means that the peer finished sending.
    // A connection that ends without saying so is an error, because somebody
    // else could have cut it.
    function read(self: &mut TlsStream, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
        return waited(self.session.read(limit, out));
    }

    // Write every byte.
    function write(self: &mut TlsStream, bytes: []u8): Result<void, IoError> {
        let rest = bytes;
        while (rest.length > 0) { rest = rest[waited(self.session.writeSome(rest))?..]; }
        return Ok();
    }

    // The connection below, to change how long operations wait.
    function transport(self: &mut TlsStream): &mut TcpStream {
        return &mut self.stream;
    }
}

// A connection whose reads and writes let other tasks run.
export struct AsyncTlsStream {
    private session: Session;
    private stream: AsyncStream;

    // Encrypt an open connection to a server, like `TlsStream.overWith`.
    async function over(stream: AsyncStream, host: String, options: TlsOptions): Result<AsyncTlsStream, IoError> {
        let own = AsyncTlsStream { session: Session.client(stream.handle(), &host, &options)?, stream: stream };
        (await own.handshake())?;
        return Ok(own);
    }

    // The side of the server for a connection that it accepted.
    async function accept(stream: AsyncStream, server: TlsServer): Result<AsyncTlsStream, IoError> {
        let own = AsyncTlsStream { session: Session.accept(stream.handle(), &server)?, stream: stream };
        (await own.handshake())?;
        return Ok(own);
    }

    private async function handshake(self: &mut AsyncTlsStream): Result<void, IoError> {
        while (true) {
            const result = self.session.handshake();
            if (!wouldBlock(&result)) { return result; }
            await self.stream.ready(self.session.wantsWrite());
        }
    }

    // The protocol that both sides agreed on, or an empty text.
    function protocol(self: &AsyncTlsStream): String {
        return self.session.protocol();
    }

    // Append up to `limit` bytes. Zero means that the peer finished sending.
    async function read(self: &mut AsyncTlsStream, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
        while (true) {
            const result = self.session.read(limit, out);
            if (!wouldBlock(&result)) { return result; }
            await self.stream.ready(self.session.wantsWrite());
        }
    }

    // Append what has already arrived, or fail with `WouldBlock`.
    function tryRead(self: &mut AsyncTlsStream, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
        return self.session.read(limit, out);
    }

    // Write what fits, or fail with `WouldBlock`. The next call then has to
    // begin with the same bytes.
    function tryWrite(self: &mut AsyncTlsStream, bytes: []u8): Result<usize, IoError> {
        return self.session.writeSome(bytes);
    }

    // Wait until the attempt that failed with `WouldBlock` can continue.
    function ready(self: &AsyncTlsStream): Future<void> {
        return self.stream.ready(self.session.wantsWrite());
    }

    // Write every byte. A write that was canceled ends the connection.
    async function write(self: &mut AsyncTlsStream, bytes: []u8): Result<void, IoError> {
        let rest = bytes;
        while (rest.length > 0) {
            const result = self.session.writeSome(rest);
            if (wouldBlock(&result)) {
                await self.stream.ready(self.session.wantsWrite());
                continue;
            }
            rest = rest[result?..];
        }
        return Ok();
    }
}

function wouldBlock<T>(result: &Result<T, IoError>): bool {
    return match (result) {
        Err(error) => *error == IoError.WouldBlock,
        Ok(_) => false,
    };
}
