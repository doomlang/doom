// TCP connections. Names resolve to IPv4 and IPv6 addresses.
import { IoError, checkStatus } from "./os.dm";
import { Duration } from "./time.dm";

extern "C" {
    function doom_rt_socket_open(host: *const u8, length: usize, port: u16, mode: u32): i64;
    function doom_rt_socket_accept(socket: i64): i64;
    function doom_rt_socket_port(socket: i64): i64;
    function doom_rt_socket_read(socket: i64, to: *mut u8, count: usize): i64;
    function doom_rt_socket_write(socket: i64, from: *const u8, count: usize): i64;
    function doom_rt_socket_shutdown(socket: i64): i64;
    function doom_rt_socket_timeout(socket: i64, milliseconds: i64): i64;
    function doom_rt_socket_close(socket: i64): i64;
    function doom_rt_poll(items: *mut i64, count: usize, milliseconds: i64): i64;
}

// A connection that closes on destruction.
export struct TcpStream {
    readonly handle: i64;

    function connect(host: str, port: u16): Result<TcpStream, IoError> {
        return Ok(TcpStream { handle: checkStatus(unsafe { doom_rt_socket_open(host.pointer, host.length, port, 0) })? });
    }

    // Append up to `limit` bytes. Zero means that the peer finished sending.
    function read(self: &mut TcpStream, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
        let chunk: [u8; 16384] = [0; 16384];
        const done = checkStatus(unsafe { doom_rt_socket_read(self.handle, &mut chunk[0], limit.min(16384)) })? as usize;
        out.append(chunk[..done]);
        return Ok(done);
    }

    function readToEnd(self: &mut TcpStream, out: &mut Vector<u8>): Result<void, IoError> {
        while (self.read(16384, out)? > 0) {}
        return Ok();
    }

    // Write every byte.
    function write(self: &mut TcpStream, bytes: []u8): Result<void, IoError> {
        let rest = bytes;
        while (rest.length > 0) {
            const count = checkStatus(unsafe { doom_rt_socket_write(self.handle, rest.pointer, rest.length) })?;
            rest = rest[count..];
        }
        return Ok();
    }

    function writeText(self: &mut TcpStream, text: str): Result<void, IoError> {
        return self.write(text.bytes());
    }

    // Tell the peer that no more data follows.
    function finish(self: &mut TcpStream): Result<void, IoError> {
        checkStatus(unsafe { doom_rt_socket_shutdown(self.handle) })?;
        return Ok();
    }

    // Limit how long reads and writes wait. Zero waits forever.
    function setTimeout(self: &mut TcpStream, limit: Duration): Result<void, IoError> {
        checkStatus(unsafe { doom_rt_socket_timeout(self.handle, limit.milliseconds()) })?;
        return Ok();
    }

    function drop(self: &mut TcpStream): void {
        unsafe { doom_rt_socket_close(self.handle); }
    }
}

export struct TcpListener {
    readonly handle: i64;

    // Port zero picks a free port.
    function bind(host: str, port: u16): Result<TcpListener, IoError> {
        return Ok(TcpListener { handle: checkStatus(unsafe { doom_rt_socket_open(host.pointer, host.length, port, 1) })? });
    }

    function port(self: &TcpListener): Result<u16, IoError> {
        return Ok(checkStatus(unsafe { doom_rt_socket_port(self.handle) })? as u16);
    }

    // Wait for the next connection.
    function accept(self: &TcpListener): Result<TcpStream, IoError> {
        return Ok(TcpStream { handle: checkStatus(unsafe { doom_rt_socket_accept(self.handle) })? });
    }

    function drop(self: &mut TcpListener): void {
        unsafe { doom_rt_socket_close(self.handle); }
    }
}

export struct Interest {
    handle: i64;
    read: bool;
    write: bool;
}

// Wait until a socket is ready, and leave the kinds of access that are ready
// in `items`. Returns the number of ready sockets, or zero after the limit.
export function poll(items: []mut Interest, limit: Duration): Result<usize, IoError> {
    let raw = Vector<i64>.withCapacity(items.length * 2);
    for (const item of items) {
        raw.push(item.handle);
        raw.push((item.read ? 1 : 0) + (item.write ? 2 : 0));
    }
    const pointer = raw.asMutSlice().pointer;
    const count = checkStatus(unsafe { doom_rt_poll(pointer, items.length, limit.milliseconds()) })?;
    for (const i of 0..items.length) {
        const ready = raw[i * 2 + 1];
        items[i].read = (ready & 1) != 0;
        items[i].write = (ready & 2) != 0;
    }
    return Ok(count as usize);
}
