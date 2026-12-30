// Encrypted connections to servers.
//
// The library of the system encrypts and checks certificates: Secure
// Transport on macOS and OpenSSL on Linux, which must be installed there.
// Other systems report `Unsupported`.
import { TcpStream } from "./net.dm";
import { IoError, checkStatus } from "./os.dm";

extern "C" {
    function doom_rt_tls_open(socket: i64, host: *const u8, length: usize, out: *mut *mut void): i64;
    function doom_rt_tls_read(connection: *mut void, to: *mut u8, count: usize): i64;
    function doom_rt_tls_write(connection: *mut void, from: *const u8, count: usize): i64;
    function doom_rt_tls_close(connection: *mut void): void;
}

// A connection that closes on destruction.
export struct TlsStream {
    private connection: *mut void;
    private stream: TcpStream;

    function connect(host: str, port: u16): Result<TlsStream, IoError> {
        return TlsStream.over(TcpStream.connect(host, port)?, host);
    }

    // Encrypt an open connection. The certificate of the server must belong to
    // `host` and lead to a root that the system trusts, or the result is
    // `Untrusted`. Limits for the time that operations take come from `stream`.
    function over(stream: TcpStream, host: str): Result<TlsStream, IoError> {
        let connection = 0 as *mut void;
        checkStatus(unsafe { doom_rt_tls_open(stream.handle, host.pointer, host.length, &mut connection) })?;
        return Ok(TlsStream { connection: connection, stream: stream });
    }

    // Append up to `limit` bytes. Zero means that the peer finished sending.
    // A connection that ends without saying so is an error, because somebody
    // else could have cut it.
    function read(self: &mut TlsStream, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
        let chunk: [u8; 16384] = [0; 16384];
        const done = checkStatus(unsafe { doom_rt_tls_read(self.connection, &mut chunk[0], limit.min(16384)) })? as usize;
        out.append(chunk[..done]);
        return Ok(done);
    }

    // Write every byte.
    function write(self: &mut TlsStream, bytes: []u8): Result<void, IoError> {
        let rest = bytes;
        while (rest.length > 0) {
            const count = checkStatus(unsafe { doom_rt_tls_write(self.connection, rest.pointer, rest.length) })?;
            rest = rest[count..];
        }
        return Ok();
    }

    // The connection below, to change how long operations wait.
    function transport(self: &mut TlsStream): &mut TcpStream {
        return &mut self.stream;
    }

    function drop(self: &mut TlsStream): void {
        unsafe { doom_rt_tls_close(self.connection); }
    }
}
