// Connections over TCP and between programs on one computer, and datagrams.
// Names resolve to IPv4 and IPv6 addresses.
import { IoError, checkStatus } from "./os.dm";
import { Duration } from "./time.dm";

extern "C" {
    function doom_rt_socket_open(host: *const u8, length: usize, port: u16, mode: u32, milliseconds: i64): i64;
    function doom_rt_socket_local(path: *const u8, length: usize, listens: bool): i64;
    function doom_rt_socket_accept(socket: i64): i64;
    function doom_rt_socket_port(socket: i64): i64;
    function doom_rt_socket_read(socket: i64, to: *mut u8, count: usize): i64;
    function doom_rt_socket_write(socket: i64, from: *const u8, count: usize): i64;
    function doom_rt_socket_shutdown(socket: i64): i64;
    function doom_rt_socket_timeout(socket: i64, milliseconds: i64): i64;
    function doom_rt_socket_blocking(socket: i64, blocking: bool): i64;
    function doom_rt_socket_send_to(socket: i64, from: *const u8, count: usize, address: *const u8, size: usize): i64;
    function doom_rt_socket_receive_from(socket: i64, to: *mut u8, count: usize, address: *mut u8, size: *mut usize): i64;
    function doom_rt_socket_address(host: *const u8, length: usize, port: u16, socket: i64, address: *mut u8, size: *mut usize): i64;
    function doom_rt_socket_close(socket: i64): i64;
    function doom_rt_poll(items: *mut i64, count: usize, milliseconds: i64): i64;
}

// Rounded up, because zero has another meaning than a very short time.
function wholeMilliseconds(limit: Duration): i64 {
    return limit.milliseconds() + (limit.nanoseconds % 1000000 > 0 ? 1 : 0);
}

// A connection that closes on destruction.
export struct TcpStream {
    readonly handle: i64;

    function connect(host: str, port: u16): Result<TcpStream, IoError> {
        return Ok(TcpStream { handle: checkStatus(unsafe { doom_rt_socket_open(host.pointer, host.length, port, 0, 0) })? });
    }

    // Connect within a time, which does not include looking up the name. If
    // it has several addresses, the first one that answers wins.
    function connectWithin(host: str, port: u16, limit: Duration): Result<TcpStream, IoError> {
        const milliseconds = limit.milliseconds().max(1);
        return Ok(TcpStream { handle: checkStatus(unsafe { doom_rt_socket_open(host.pointer, host.length, port, 0, milliseconds) })? });
    }

    // Connect to a program on the same computer that listens at a path, which
    // Unix calls a domain socket.
    function connectLocal(path: str): Result<TcpStream, IoError> {
        return Ok(TcpStream { handle: checkStatus(unsafe { doom_rt_socket_local(path.pointer, path.length, false) })? });
    }

    // Append up to `limit` bytes. Zero means that the peer finished sending.
    function read(self: &mut TcpStream, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
        const count = limit.min(65536);
        const done = checkStatus(unsafe { doom_rt_socket_read(self.handle, out.spare(count), count) })? as usize;
        unsafe { out.assumeWritten(done); }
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
        checkStatus(unsafe { doom_rt_socket_timeout(self.handle, wholeMilliseconds(limit)) })?;
        return Ok();
    }

    // Without blocking, operations that would wait fail with `WouldBlock`.
    function setBlocking(self: &mut TcpStream, blocking: bool): Result<void, IoError> {
        checkStatus(unsafe { doom_rt_socket_blocking(self.handle, blocking) })?;
        return Ok();
    }

    // Write what fits without waiting, and return the number of bytes.
    function writeSome(self: &mut TcpStream, bytes: []u8): Result<usize, IoError> {
        return Ok(checkStatus(unsafe { doom_rt_socket_write(self.handle, bytes.pointer, bytes.length) })? as usize);
    }

    function drop(self: &mut TcpStream): void {
        unsafe { doom_rt_socket_close(self.handle); }
    }
}

export struct TcpListener {
    readonly handle: i64;

    // Port zero picks a free port.
    function bind(host: str, port: u16): Result<TcpListener, IoError> {
        return Ok(TcpListener { handle: checkStatus(unsafe { doom_rt_socket_open(host.pointer, host.length, port, 1, 0) })? });
    }

    // Listen at a path of the file system, for programs on the same computer.
    // The rights of the directory decide who can connect. Paths can have about
    // 100 bytes. The file stays after the end, and the next listener replaces
    // it, except on Windows, where the program has to remove it.
    function bindLocal(path: str): Result<TcpListener, IoError> {
        return Ok(TcpListener { handle: checkStatus(unsafe { doom_rt_socket_local(path.pointer, path.length, true) })? });
    }

    // Fails with `Unsupported` for a listener at a path.
    function port(self: &TcpListener): Result<u16, IoError> {
        return Ok(checkStatus(unsafe { doom_rt_socket_port(self.handle) })? as u16);
    }

    // Wait for the next connection.
    function accept(self: &TcpListener): Result<TcpStream, IoError> {
        return Ok(TcpStream { handle: checkStatus(unsafe { doom_rt_socket_accept(self.handle) })? });
    }

    // Without blocking, `accept` fails with `WouldBlock` instead of waiting.
    function setBlocking(self: &TcpListener, blocking: bool): Result<void, IoError> {
        checkStatus(unsafe { doom_rt_socket_blocking(self.handle, blocking) })?;
        return Ok();
    }

    function drop(self: &mut TcpListener): void {
        unsafe { doom_rt_socket_close(self.handle); }
    }
}

// The sender or receiver of a datagram.
export struct Address {
    private bytes: [u8; 128];
    private size: usize;

    function equals(self: &Address, other: &Address): bool {
        return self.bytes[..self.size] == other.bytes[..other.size];
    }
}

// A datagram that arrived.
export struct Packet {
    bytes: Vector<u8>;
    from: Address;
}

// Sends and receives datagrams.
export struct UdpSocket {
    readonly handle: i64;

    // Port zero picks a free port.
    function bind(host: str, port: u16): Result<UdpSocket, IoError> {
        return Ok(UdpSocket { handle: checkStatus(unsafe { doom_rt_socket_open(host.pointer, host.length, port, 3, 0) })? });
    }

    function port(self: &UdpSocket): Result<u16, IoError> {
        return Ok(checkStatus(unsafe { doom_rt_socket_port(self.handle) })? as u16);
    }

    // Look up an address that this socket can send to.
    function resolve(self: &UdpSocket, host: str, port: u16): Result<Address, IoError> {
        let address = Address { bytes: [0; 128], size: 0 };
        checkStatus(unsafe {
            doom_rt_socket_address(host.pointer, host.length, port, self.handle, &mut address.bytes[0], &mut address.size)
        })?;
        return Ok(address);
    }

    function send(self: &UdpSocket, bytes: []u8, to: &Address): Result<void, IoError> {
        checkStatus(unsafe { doom_rt_socket_send_to(self.handle, bytes.pointer, bytes.length, &to.bytes[0], to.size) })?;
        return Ok();
    }

    // Wait for the next datagram.
    function receive(self: &UdpSocket): Result<Packet, IoError> {
        let bytes = Vector<u8>.new();
        bytes.resize(65535, 0);
        let from = Address { bytes: [0; 128], size: 0 };
        const pointer = bytes.asMutSlice().pointer;
        const count = checkStatus(unsafe {
            doom_rt_socket_receive_from(self.handle, pointer, 65535, &mut from.bytes[0], &mut from.size)
        })?;
        bytes.truncate(count as usize);
        return Ok(Packet { bytes: bytes, from: from });
    }

    // Limit how long `receive` waits. Zero waits forever.
    function setTimeout(self: &UdpSocket, limit: Duration): Result<void, IoError> {
        checkStatus(unsafe { doom_rt_socket_timeout(self.handle, wholeMilliseconds(limit)) })?;
        return Ok();
    }

    function drop(self: &mut UdpSocket): void {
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
    const count = checkStatus(unsafe { doom_rt_poll(pointer, items.length, wholeMilliseconds(limit)) })?;
    for (const i of 0..items.length) {
        const ready = raw[i * 2 + 1];
        items[i].read = (ready & 1) != 0;
        items[i].write = (ready & 2) != 0;
    }
    return Ok(count as usize);
}
