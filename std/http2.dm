// The frames and headers of HTTP/2, from RFC 9113 and RFC 7541.
//
// This module only turns bytes into messages and messages into bytes. The
// client and the server in `std/http` move the bytes, and speak both versions.
import { Deque } from "./deque.dm";
import { Headers } from "./http.dm";
import { replace } from "./memory.dm";

export const PREFACE = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n";

// Reasons for ending a stream or a connection.
const NO_ERROR: u32 = 0;
const PROTOCOL_ERROR: u32 = 1;
const FLOW_ERROR: u32 = 3;
const STREAM_CLOSED: u32 = 5;
const SIZE_ERROR: u32 = 6;
const REFUSED: u32 = 7;
const CANCEL: u32 = 8;
const COMPRESSION_ERROR: u32 = 9;
const TOO_MUCH: u32 = 11;

const DATA: u8 = 0;
const HEADERS: u8 = 1;
const PRIORITY: u8 = 2;
const RESET: u8 = 3;
const SETTINGS: u8 = 4;
const PUSH: u8 = 5;
const PING: u8 = 6;
const GOAWAY: u8 = 7;
const WINDOW: u8 = 8;
const CONTINUATION: u8 = 9;

const END_STREAM: u8 = 1;
const ACK: u8 = 1;
const END_HEADERS: u8 = 4;
const PADDED: u8 = 8;
const WITH_PRIORITY: u8 = 32;

const FRAME_LIMIT: usize = 16384;
const HEAD_LIMIT: usize = 65536;
const TABLE_LIMIT: usize = 4096;
const WINDOW_LIMIT: i64 = 2147483647;
const DEFAULT_WINDOW: i64 = 65535;
// What the other side may send before it has to wait.
const STREAM_WINDOW: i64 = 1048576;
const CONNECTION_WINDOW: i64 = 8388608;
// Requests at the same time.
const STREAM_LIMIT: usize = 100;
// How many frames without progress are fine.
const PATIENCE: i32 = 1000;

// What a connection received.
export enum Http2Event {
    // A complete request or response. Its first headers begin with a colon,
    // such as ":method" and ":path", or ":status".
    Message(stream: u32, headers: Headers, body: Vector<u8>),
    // A body was larger than the limit, and the rest is ignored.
    TooLarge(stream: u32),
    // The other side does not want to continue a stream.
    Reset(stream: u32, code: u32),
}

struct Stream {
    id: u32;
    headers: Headers | null;
    body: Vector<u8>;
    // The length that the headers promise, or -1.
    expected: i64;
    receiveWindow: i64;
    sendWindow: i64;
    // Whether the other side, and this side, finished sending.
    remoteDone: bool;
    localDone: bool;
    isTooLarge: bool;
    // What waits for the other side to have room.
    pending: Vector<u8>;
    sent: usize;
    // More will follow from `append`.
    isOpen: bool;
}

// One connection. Put received bytes into `input`, call `next` until it
// returns null, and send what `fill` puts into `output`.
export struct Http2 {
    input: Vector<u8>;
    output: Vector<u8>;
    // The other side broke the rules, or left. Send the rest of `output`, and
    // close the connection.
    readonly isOver: bool;
    // No new streams, because the other side is about to leave.
    readonly isLeaving: bool;
    // The other side does not answer later streams.
    private lastAnswered: u32;
    private isClient: bool;
    private used: usize;
    private bodyLimit: usize;
    private started: bool;
    private configured: bool;
    private streams: Vector<Stream>;
    private lastStream: u32;
    private nextStream: u32;
    private turn: usize;
    private received: i64;
    private receiveWindow: i64;
    private sendWindow: i64;
    private patience: i32;
    // The settings of the other side.
    private frameLimit: usize;
    private streamWindow: i64;
    private streamLimit: usize;
    // The parts of headers that arrived, and their stream and flags.
    private block: Vector<u8>;
    private blockStream: u32;
    private blockFlags: u8;
    private decoder: HeaderTable;
    private encoder: HeaderTable;
    // The size of the table changed, so the next headers say so.
    private resized: bool;

    function server(bodyLimit: usize): Http2 {
        return Http2.start(false, bodyLimit);
    }

    function client(bodyLimit: usize): Http2 {
        return Http2.start(true, bodyLimit);
    }

    private function start(isClient: bool, bodyLimit: usize): Http2 {
        let own = Http2 {
            input: Vector.new(), output: Vector.new(), isOver: false, isLeaving: false, lastAnswered: 0xFFFFFFFF, isClient: isClient, used: 0, bodyLimit: bodyLimit,
            started: isClient, configured: false, streams: Vector.new(), lastStream: 0, nextStream: 1, turn: 0, received: 0,
            receiveWindow: CONNECTION_WINDOW, sendWindow: DEFAULT_WINDOW, patience: PATIENCE, frameLimit: FRAME_LIMIT,
            streamWindow: DEFAULT_WINDOW, streamLimit: STREAM_LIMIT, block: Vector.new(), blockStream: 0, blockFlags: 0,
            decoder: HeaderTable.new(), encoder: HeaderTable.new(), resized: false,
        };
        if (isClient) { own.output.append(PREFACE.bytes()); }
        const settings: [(u8, u32); 3] = [(isClient ? 2 : 3, isClient ? 0 : STREAM_LIMIT as u32), (4, STREAM_WINDOW as u32), (6, HEAD_LIMIT as u32)];
        own.frame(settings.length * 6, SETTINGS, 0, 0);
        for (const (name, value) of settings) {
            own.output.push(0);
            own.output.push(*name);
            own.number(*value);
        }
        own.grow(0, CONNECTION_WINDOW - DEFAULT_WINDOW);
        return own;
    }

    private function frame(self: &mut Http2, length: usize, kind: u8, flags: u8, stream: u32): void {
        self.output.append([(length >> 16) as u8, (length >> 8 & 255) as u8, (length & 255) as u8, kind, flags]);
        self.number(stream);
    }

    private function number(self: &mut Http2, value: u32): void {
        self.output.append([(value >> 24) as u8, (value >> 16 & 255) as u8, (value >> 8 & 255) as u8, (value & 255) as u8]);
    }

    // Allow the other side to send more.
    private function grow(self: &mut Http2, stream: u32, count: i64): void {
        self.frame(4, WINDOW, 0, stream);
        self.number(count as u32);
    }

    // End the connection because of an error of the other side.
    private function fail(self: &mut Http2, code: u32): void {
        if (self.isOver) { return; }
        self.isOver = true;
        self.streams.clear();
        self.leaveWith(code);
    }

    private function leaveWith(self: &mut Http2, code: u32): void {
        self.frame(8, GOAWAY, 0, 0);
        self.number(self.lastStream);
        self.number(code);
    }

    // Tell the other side to use another connection for new requests.
    function leave(self: &mut Http2): void {
        if (self.isOver || self.isLeaving) { return; }
        self.isLeaving = true;
        self.leaveWith(NO_ERROR);
    }

    // Whether messages are on their way in either direction.
    function isBusy(self: &Http2): bool {
        return !self.streams.isEmpty();
    }

    // Whether a request can start now.
    function hasRoom(self: &Http2): bool {
        return !self.isOver && !self.isLeaving && self.streams.length < self.streamLimit && self.nextStream < 0x7FFFFFFF;
    }

    private function find(self: &Http2, stream: u32): usize | null {
        for (const i of 0..self.streams.length) { if (self.streams[i].id == stream) { return Some(i); } }
        return null;
    }

    // Give up on a stream.
    function cancel(self: &mut Http2, stream: u32): void {
        self.reset(stream, CANCEL);
    }

    private function reset(self: &mut Http2, stream: u32, code: u32): void {
        if (self.isOver) { return; }
        const at = self.find(stream);
        if (at != null) { self.streams.removeAt(at!); }
        self.frame(4, RESET, 0, stream);
        self.number(code);
        // Requests that are broken on purpose make a server start work that
        // nobody waits for, just like requests that are canceled.
        if (!self.isClient && code != NO_ERROR && code != REFUSED && code != CANCEL) { for (const _ of 0..10) { self.tire(); } }
    }

    // Count something that costs work without leading anywhere.
    private function tire(self: &mut Http2): void {
        self.patience -= 1;
        if (self.patience < 0) { self.fail(TOO_MUCH); }
    }

    // The next complete message, or null when more bytes are needed.
    function next(self: &mut Http2): Http2Event | null {
        while (!self.isOver) {
            if (self.lastAnswered != 0xFFFFFFFF) {
                // These streams can be repeated on another connection.
                const at = self.streams.asSlice().findIndex((item) => item.id > self.lastAnswered);
                if (at != null) { return Some(Http2Event.Reset(self.streams.removeAt(at).id, REFUSED)); }
            }
            const ready = self.input.length - self.used;
            if (!self.started) {
                const count = ready.min(PREFACE.length);
                if (self.input[self.used..self.used + count] != PREFACE.bytes()[..count]) { self.fail(PROTOCOL_ERROR); break; }
                if (ready < PREFACE.length) { return null; }
                self.started = true;
                self.used += PREFACE.length;
                continue;
            }
            if (ready < 9) { break; }
            const length = self.readNumber(self.used, 3) as usize;
            if (length > FRAME_LIMIT) { self.fail(SIZE_ERROR); break; }
            if (ready < 9 + length) { break; }
            const (kind, flags) = (self.input[self.used + 3], self.input[self.used + 4]);
            const stream = self.readNumber(self.used + 5, 4) & 0x7FFFFFFF;
            const start = self.used + 9;
            self.used = start + length;
            const event = self.handle(kind, flags, stream, start, start + length);
            if (event != null) { return event; }
        }
        // Drop what was handled.
        if (self.used > 0) {
            self.input.removeRange(0, self.used);
            self.used = 0;
        }
        return null;
    }

    private function readNumber(self: &Http2, at: usize, size: usize): u32 {
        let value: u32 = 0;
        for (const byte of self.input[at..at + size]) { value = value << 8 | *byte as u32; }
        return value;
    }

    private function handle(self: &mut Http2, kind: u8, flags: u8, stream: u32, start: usize, end: usize): Http2Event | null {
        // Headers come in one piece, and settings come first.
        const isRest = kind == CONTINUATION;
        if ((self.blockStream != 0) != isRest || isRest && stream != self.blockStream || !self.configured && kind != SETTINGS) {
            self.fail(PROTOCOL_ERROR);
            return null;
        }
        const isForAll = kind == SETTINGS || kind == PING || kind == GOAWAY;
        if (kind <= CONTINUATION && kind != WINDOW && isForAll != (stream == 0)) {
            self.fail(PROTOCOL_ERROR);
            return null;
        }
        match (kind) {
            0 => { return self.data(flags, stream, start, end); },
            1 => { return self.head(flags, stream, start, end); },
            2 => {
                if (end - start != 5) { self.reset(stream, SIZE_ERROR); }
                else if ((self.readNumber(start, 4) & 0x7FFFFFFF) == stream) { self.reset(stream, PROTOCOL_ERROR); }
                self.tire();
            },
            3 => { return self.wasReset(stream, start, end); },
            4 => { self.configure(flags, start, end); },
            6 => {
                if (end - start != 8) { self.fail(SIZE_ERROR); return null; }
                if ((flags & ACK) != 0) { return null; }
                self.frame(8, PING, ACK, 0);
                const (first, second) = (self.readNumber(start, 4), self.readNumber(start + 4, 4));
                self.number(first);
                self.number(second);
                self.tire();
            },
            7 => {
                if (end - start < 8) { self.fail(SIZE_ERROR); return null; }
                self.isLeaving = true;
                if (self.isClient) { self.lastAnswered = self.lastAnswered.min(self.readNumber(start, 4) & 0x7FFFFFFF); }
            },
            8 => { self.widen(stream, start, end); },
            9 => { return self.addToHead(flags, start, end); },
            // Pushed responses are switched off.
            5 => { self.fail(PROTOCOL_ERROR); },
            // Unknown kinds are for extensions.
            _ => { self.tire(); },
        }
        return null;
    }

    private function configure(self: &mut Http2, flags: u8, start: usize, end: usize): void {
        if ((flags & ACK) != 0) {
            if (end != start) { self.fail(SIZE_ERROR); }
            return;
        }
        if ((end - start) % 6 != 0) { return self.fail(SIZE_ERROR); }
        let at = start;
        while (at < end) {
            const (name, value) = (self.readNumber(at, 2), self.readNumber(at + 2, 4));
            at += 6;
            match (name) {
                1 => {
                    self.encoder.setLimit((value as usize).min(TABLE_LIMIT));
                    self.resized = true;
                },
                2 => { if (value > 1) { return self.fail(PROTOCOL_ERROR); } },
                3 => { self.streamLimit = value as usize; },
                4 => {
                    if (value as i64 > WINDOW_LIMIT) { return self.fail(FLOW_ERROR); }
                    const change = value as i64 - self.streamWindow;
                    self.streamWindow = value as i64;
                    for (const i of 0..self.streams.length) {
                        self.streams[i].sendWindow += change;
                        if (self.streams[i].sendWindow > WINDOW_LIMIT) { return self.fail(FLOW_ERROR); }
                    }
                },
                5 => {
                    if (value < 16384 || value > 16777215) { return self.fail(PROTOCOL_ERROR); }
                    self.frameLimit = value as usize;
                },
                _ => {},
            }
        }
        if (self.configured) { self.tire(); }
        self.configured = true;
        if (!self.isOver) { self.frame(0, SETTINGS, ACK, 0); }
    }

    private function widen(self: &mut Http2, stream: u32, start: usize, end: usize): void {
        if (end - start != 4) { return self.fail(SIZE_ERROR); }
        const count = (self.readNumber(start, 4) & 0x7FFFFFFF) as i64;
        if (stream == 0) {
            self.sendWindow += count;
            if (count == 0 || self.sendWindow > WINDOW_LIMIT) { self.fail(count == 0 ? PROTOCOL_ERROR : FLOW_ERROR); }
            return;
        }
        const at = self.find(stream);
        if (at == null) {
            if (self.isIdle(stream)) { self.fail(PROTOCOL_ERROR); } else { self.tire(); }
            return;
        }
        const window = self.streams[at!].sendWindow + count;
        self.streams[at!].sendWindow = window;
        if (count == 0 || window > WINDOW_LIMIT) { self.reset(stream, count == 0 ? PROTOCOL_ERROR : FLOW_ERROR); }
    }

    // Whether a stream was never used.
    private function isIdle(self: &Http2, stream: u32): bool {
        return self.isClient ? stream % 2 == 0 || stream >= self.nextStream : stream % 2 == 0 || stream > self.lastStream;
    }

    private function wasReset(self: &mut Http2, stream: u32, start: usize, end: usize): Http2Event | null {
        if (end - start != 4) { self.fail(SIZE_ERROR); return null; }
        if (self.isIdle(stream)) { self.fail(PROTOCOL_ERROR); return null; }
        const at = self.find(stream);
        // Starting requests only to cancel them is an attack.
        for (const _ of 0..10) { self.tire(); }
        if (at == null || self.isOver) { return null; }
        self.streams.removeAt(at!);
        return Http2Event.Reset(stream, self.readNumber(start, 4));
    }

    // Take padding away. Returns null when there is more of it than bytes.
    private function unpad(self: &mut Http2, flags: u8, start: usize, end: usize): (usize, usize) | null {
        if ((flags & PADDED) == 0) { return Some((start, end)); }
        const padding = start < end ? self.input[start] as usize : 0;
        if (start + 1 + padding > end) { self.fail(PROTOCOL_ERROR); return null; }
        return Some((start + 1, end - padding));
    }

    private function data(self: &mut Http2, flags: u8, stream: u32, start: usize, end: usize): Http2Event | null {
        const size = (end - start) as i64;
        self.receiveWindow -= size;
        if (self.receiveWindow < 0) { self.fail(FLOW_ERROR); return null; }
        self.received += size;
        if (self.received >= CONNECTION_WINDOW / 2) {
            self.grow(0, self.received);
            self.receiveWindow += self.received;
            self.received = 0;
        }
        const place = self.unpad(flags, start, end);
        if (place == null) { return null; }
        const (from, to) = place!;
        if (from == to && (flags & END_STREAM) == 0) { self.tire(); }
        const at = self.find(stream);
        if (at == null) {
            // Data can still be on its way after a stream was canceled.
            if (self.isIdle(stream)) { self.fail(PROTOCOL_ERROR); } else { self.reset(stream, STREAM_CLOSED); self.tire(); }
            return null;
        }
        const item = &mut self.streams[at!];
        if (item.remoteDone || item.headers == null && !item.isTooLarge) { self.reset(stream, STREAM_CLOSED); return null; }
        item.receiveWindow -= size;
        if (item.receiveWindow < 0) { self.reset(stream, FLOW_ERROR); return null; }
        const isLast = (flags & END_STREAM) != 0;
        if (!isLast && item.receiveWindow < STREAM_WINDOW / 2) {
            const count = STREAM_WINDOW - item.receiveWindow;
            item.receiveWindow = STREAM_WINDOW;
            self.grow(stream, count);
        }
        const item = &mut self.streams[at!];
        item.remoteDone = isLast;
        if (item.isTooLarge) { return null; }
        if (item.body.length + (to - from) > self.bodyLimit) {
            item.isTooLarge = true;
            item.body = Vector.new();
            return Http2Event.TooLarge(stream);
        }
        item.body.append(self.input[from..to]);
        let total: usize = 0;
        for (const other of &self.streams) { total += other.body.length; }
        // Together, unfinished bodies must not need more than a single one.
        if (total > self.bodyLimit) { self.reset(stream, TOO_MUCH); return null; }
        return isLast ? self.finish(at!) : null;
    }

    private function head(self: &mut Http2, flags: u8, stream: u32, start: usize, end: usize): Http2Event | null {
        const place = self.unpad(flags, start, end);
        if (place == null) { return null; }
        let (from, to) = place!;
        let dependsOnItself = false;
        if ((flags & WITH_PRIORITY) != 0) {
            if (to - from < 5) { self.fail(PROTOCOL_ERROR); return null; }
            dependsOnItself = (self.readNumber(from, 4) & 0x7FFFFFFF) == stream;
            from += 5;
        }
        if (dependsOnItself) { self.fail(PROTOCOL_ERROR); return null; }
        if (self.isClient ? self.isIdle(stream) : stream % 2 == 0) { self.fail(PROTOCOL_ERROR); return null; }
        self.blockStream = stream;
        self.blockFlags = flags;
        return self.addToHead(flags, from, to);
    }

    private function addToHead(self: &mut Http2, flags: u8, start: usize, end: usize): Http2Event | null {
        self.block.append(self.input[start..end]);
        if (self.block.length > HEAD_LIMIT) { self.fail(TOO_MUCH); return null; }
        if ((flags & END_HEADERS) == 0) { self.tire(); return null; }
        const stream = self.blockStream;
        self.blockStream = 0;
        // Both sides must agree on the table, so also headers that nobody
        // needs are decoded.
        let headers = Headers.new();
        const decoded = self.decoder.decode(&self.block, &mut headers);
        self.block.clear();
        if (decoded == null) { self.fail(COMPRESSION_ERROR); return null; }
        const isLast = (self.blockFlags & END_STREAM) != 0;
        const at = self.find(stream);
        if (at != null) {
            const item = &mut self.streams[at!];
            if (item.remoteDone) { self.reset(stream, STREAM_CLOSED); return null; }
            if (item.headers != null || item.isTooLarge) {
                // Headers after the body, which nobody uses.
                if (!isLast || !decoded! || headers.iterate().some((header) => header.0.startsWith(":"))) { self.reset(stream, PROTOCOL_ERROR); return null; }
                item.remoteDone = true;
                return item.isTooLarge ? null : self.finish(at!);
            }
        } else {
            if (self.isClient) { self.tire(); return null; }
            if (stream <= self.lastStream) { self.fail(STREAM_CLOSED); return null; }
            self.lastStream = stream;
            if (self.isLeaving || self.streams.length >= STREAM_LIMIT) { self.reset(stream, REFUSED); self.tire(); return null; }
            self.open(stream);
        }
        const at = self.find(stream)!;
        const expected = decoded! ? checkHead(&mut headers, self.isClient) : null;
        if (expected == null) { self.reset(stream, PROTOCOL_ERROR); self.tire(); return null; }
        // An interim response comes before the real one.
        if (self.isClient && (headers.get(":status") ?? "").startsWith("1")) {
            if (isLast) { self.reset(stream, PROTOCOL_ERROR); }
            self.tire();
            return null;
        }
        const item = &mut self.streams[at];
        item.headers = headers;
        item.expected = expected!;
        item.remoteDone = isLast;
        if (item.expected > self.bodyLimit as i64) {
            item.isTooLarge = true;
            return Http2Event.TooLarge(stream);
        }
        return isLast ? self.finish(at) : null;
    }

    private function open(self: &mut Http2, stream: u32): void {
        self.streams.push(Stream {
            id: stream, headers: null, body: Vector.new(), expected: -1, receiveWindow: STREAM_WINDOW, sendWindow: self.streamWindow,
            remoteDone: false, localDone: false, isTooLarge: false, pending: Vector.new(), sent: 0, isOpen: false,
        });
    }

    // A message is complete.
    private function finish(self: &mut Http2, at: usize): Http2Event | null {
        const item = &mut self.streams[at];
        const id = item.id;
        // Responses to HEAD have a length, but no body.
        const mayLack = self.isClient && item.body.isEmpty();
        if (item.expected >= 0 && item.expected != item.body.length as i64 && !mayLack) { self.reset(id, PROTOCOL_ERROR); return null; }
        const headers = item.headers.take()!;
        const body = replace(&mut item.body, Vector.new());
        if (item.localDone) { self.streams.removeAt(at); }
        return Http2Event.Message(id, headers, body);
    }

    // Send a request and return its stream. Needs `hasRoom`. Returns null for
    // headers that cannot be sent.
    @caller
    function request(self: &mut Http2, method: str, scheme: str, authority: str, target: str, headers: &Headers, body: Vector<u8>): u32 | null {
        assert(self.isClient && self.hasRoom(), "the connection has no room for a request");
        if (!headers.isValid()) { return null; }
        const stream = self.nextStream;
        self.nextStream += 2;
        self.open(stream);
        self.write(stream, [(":method", method), (":scheme", scheme), (":authority", authority), (":path", target)], headers, body, false);
        return Some(stream);
    }

    // Answer a request. Returns false for headers that cannot be sent. The
    // stream may be gone already, which is no error.
    function respond(self: &mut Http2, stream: u32, status: u16, headers: &Headers, body: Vector<u8>): bool {
        if (!headers.isValid()) { return false; }
        if (self.isOver || self.find(stream) == null) { return true; }
        self.write(stream, [(":status", `${status}`.asStr())], headers, body, false);
        return true;
    }

    // Like `respond`, but the body follows in parts from `append`, until `end`.
    function begin(self: &mut Http2, stream: u32, status: u16, headers: &Headers): bool {
        if (!headers.isValid()) { return false; }
        if (self.isOver || self.find(stream) == null) { return true; }
        self.write(stream, [(":status", `${status}`.asStr())], headers, Vector.new(), true);
        return true;
    }

    // How many bytes of a body wait for the other side to have room, or null
    // when the stream is gone.
    function waiting(self: &Http2, stream: u32): usize | null {
        const at = self.find(stream);
        return at == null ? null : Some(self.streams[at!].pending.length - self.streams[at!].sent);
    }

    // Add a part to the body of a stream. Does nothing when it is gone.
    function append(self: &mut Http2, stream: u32, bytes: []u8): void {
        const at = self.find(stream);
        if (at == null) { return; }
        const item = &mut self.streams[at!];
        item.pending.removeRange(0, item.sent);
        item.sent = 0;
        item.pending.append(bytes);
    }

    // The body of a stream is complete.
    function end(self: &mut Http2, stream: u32): void {
        const at = self.find(stream);
        if (at == null) { return; }
        const item = &mut self.streams[at!];
        item.isOpen = false;
        if (item.pending.length > item.sent) { return; }
        self.frame(0, DATA, END_STREAM, stream);
        self.sentAll(at!);
    }

    private function write(
        self: &mut Http2, stream: u32, first: [](str, str), headers: &Headers, body: Vector<u8>, isOpen: bool,
    ): void {
        let block = Vector<u8>.new();
        if (self.resized) {
            self.resized = false;
            writeInteger(self.encoder.limit as u64, 5, 32, &mut block);
        }
        for (const (name, value) of first) { self.encoder.encode(*name, *value, &mut block); }
        for (const (name, value) of headers.iterate()) {
            const name = name.toLowerAscii();
            // These belong to the older version, or have another form here.
            if (isForConnection(&name) || self.isClient && name == "host") { continue; }
            self.encoder.encode(&name, value, &mut block);
        }
        const hasBody = isOpen || !body.isEmpty();
        let (kind, at) = (HEADERS, 0 as usize);
        while (true) {
            const count = (block.length - at).min(self.frameLimit);
            const isLast = at + count == block.length;
            const flags = (isLast ? END_HEADERS : 0) | (kind == HEADERS && !hasBody ? END_STREAM : 0);
            self.frame(count, kind, flags, stream);
            self.output.append(block[at..at + count]);
            at += count;
            kind = CONTINUATION;
            if (isLast) { break; }
        }
        const at = self.find(stream)!;
        self.streams[at].pending = body;
        self.streams[at].isOpen = isOpen;
        if (!hasBody) { self.sentAll(at); }
    }

    // This side finished sending.
    private function sentAll(self: &mut Http2, at: usize): void {
        const item = &mut self.streams[at];
        item.localDone = true;
        item.pending = Vector.new();
        item.sent = 0;
        self.patience = PATIENCE.min(self.patience + 20);
        if (item.remoteDone) { self.streams.removeAt(at); return; }
        // Nobody needs the rest of a request that was answered.
        if (!self.isClient) { self.reset(item.id, NO_ERROR); }
    }

    // Put bodies into `output`, up to about `limit` bytes. The streams take
    // turns, and wait when the other side has no room.
    function fill(self: &mut Http2, limit: usize): void {
        let idle: usize = 0;
        while (idle < self.streams.length && self.output.length < limit && self.sendWindow > 0) {
            if (self.turn >= self.streams.length) { self.turn = 0; }
            const at = self.turn;
            const item = &mut self.streams[at];
            const rest = item.pending.length - item.sent;
            const room = item.sendWindow.min(self.sendWindow).min(self.frameLimit as i64).max(0) as usize;
            const count = rest.min(room);
            if (count == 0) {
                idle += 1;
                self.turn += 1;
                continue;
            }
            idle = 0;
            const (id, start) = (item.id, item.sent);
            item.sent += count;
            item.sendWindow -= count as i64;
            self.sendWindow -= count as i64;
            const isLast = count == rest && !item.isOpen;
            self.frame(count, DATA, isLast ? END_STREAM : 0, id);
            self.output.append(self.streams[at].pending[start..start + count]);
            if (isLast) { self.sentAll(at); } else { self.turn += 1; }
        }
    }
}

function isForConnection(name: str): bool {
    return match (name) {
        "connection" | "keep-alive" | "proxy-connection" | "transfer-encoding" | "upgrade" => true,
        _ => false,
    };
}

function isMethod(text: str): bool {
    return !text.isEmpty() && text.bytes().every((byte) => match (*byte) { 'a'..='z' | 'A'..='Z' | '0'..='9' | '-' | '_' => true, _ => false });
}

// Check the headers of a message and give them the form of the older version.
// Returns the length of the body, -1 when it is not known, and null for
// headers that break the rules.
function checkHead(headers: &mut Headers, isResponse: bool): i64 | null {
    let (method, scheme, path, authority, status, cookies, hosts) = (0, 0, 0, 0, 0, 0, 0);
    let length: i64 = -1;
    let isPlain = false;
    for (const (name, value) of headers.iterate()) {
        if (name.startsWith(":")) {
            if (isPlain) { return null; }
            match (name) {
                ":method" => { method += value == "CONNECT" || !isMethod(value) ? 2 : 1; },
                ":scheme" => { scheme += 1; },
                ":path" => { path += value.isEmpty() || value.contains(" ") ? 2 : 1; },
                ":authority" => { authority += 1; },
                ":status" => {
                    const isNumber = value.length == 3 && value.bytes().every((byte) => *byte >= '0' && *byte <= '9');
                    status += isNumber ? 1 : 2;
                },
                _ => { return null; },
            }
            continue;
        }
        isPlain = true;
        if (isForConnection(name) || name == "te" && value != "trailers") { return null; }
        if (name == "cookie") { cookies += 1; }
        if (name == "host") { hosts += 1; }
        if (name == "content-length") {
            const count = value.length <= 18 && value.bytes().every((byte) => *byte >= '0' && *byte <= '9') ? value.parseI64() : null;
            if (count == null || length >= 0 && length != count!) { return null; }
            length = count!;
        }
    }
    if (isResponse ? status != 1 || method + scheme + path + authority != 0 : status != 0 || method != 1 || scheme != 1 || path != 1 || authority > 1) {
        return null;
    }
    if (hosts > 1) { return null; }
    if (authority == 1) {
        const host = String.from(headers.get(":authority")!);
        headers.set("host", &host);
        headers.remove(":authority");
    }
    if (cookies > 1) {
        let all = String.new();
        for (const (name, value) of headers.iterate()) {
            if (name != "cookie") { continue; }
            if (!all.isEmpty()) { all.push("; "); }
            all.push(value);
        }
        headers.set("cookie", &all);
    }
    return Some(length);
}

// Headers that both sides know from the start.
const KNOWN: [(str, str); 61] = [
    (":authority", ""), (":method", "GET"), (":method", "POST"), (":path", "/"), (":path", "/index.html"), (":scheme", "http"),
    (":scheme", "https"), (":status", "200"), (":status", "204"), (":status", "206"), (":status", "304"), (":status", "400"),
    (":status", "404"), (":status", "500"), ("accept-charset", ""), ("accept-encoding", "gzip, deflate"), ("accept-language", ""),
    ("accept-ranges", ""), ("accept", ""), ("access-control-allow-origin", ""), ("age", ""), ("allow", ""), ("authorization", ""),
    ("cache-control", ""), ("content-disposition", ""), ("content-encoding", ""), ("content-language", ""), ("content-length", ""),
    ("content-location", ""), ("content-range", ""), ("content-type", ""), ("cookie", ""), ("date", ""), ("etag", ""), ("expect", ""),
    ("expires", ""), ("from", ""), ("host", ""), ("if-match", ""), ("if-modified-since", ""), ("if-none-match", ""), ("if-range", ""),
    ("if-unmodified-since", ""), ("last-modified", ""), ("link", ""), ("location", ""), ("max-forwards", ""), ("proxy-authenticate", ""),
    ("proxy-authorization", ""), ("range", ""), ("referer", ""), ("refresh", ""), ("retry-after", ""), ("server", ""), ("set-cookie", ""),
    ("strict-transport-security", ""), ("transfer-encoding", ""), ("user-agent", ""), ("vary", ""), ("via", ""), ("www-authenticate", ""),
];

// The headers that one direction of a connection used before.
struct HeaderTable {
    // The newest one is at the end.
    items: Deque<(String, String)>;
    size: usize;
    limit: usize;

    function new(): HeaderTable {
        return HeaderTable { items: Deque.new(), size: 0, limit: TABLE_LIMIT };
    }

    function setLimit(self: &mut HeaderTable, limit: usize): void {
        self.limit = limit;
        self.shrink();
    }

    private function shrink(self: &mut HeaderTable): void {
        while (self.size > self.limit) {
            const old = self.items.popFront()!;
            self.size -= old.0.length + old.1.length + 32;
        }
    }

    function add(self: &mut HeaderTable, name: str, value: str): void {
        self.size += name.length + value.length + 32;
        self.items.pushBack((String.from(name), String.from(value)));
        self.shrink();
    }

    // The first index after the known headers is the newest one.
    function at(self: &HeaderTable, index: u64): (str, str) | null {
        if (index == 0 || index > (KNOWN.length + self.items.length) as u64) { return null; }
        const index = index as usize;
        if (index <= KNOWN.length) { return Some(KNOWN[index - 1]); }
        const item = &self.items[self.items.length - (index - KNOWN.length)];
        return Some((item.0.asStr(), item.1.asStr()));
    }

    // Append the headers of a block. Returns null when it is damaged, and
    // false when a header must not be there or there are too many.
    function decode(self: &mut HeaderTable, block: []u8, out: &mut Headers): bool | null {
        let reader = BlockReader { bytes: block, at: 0 };
        let (total, isClean, isFirst) = (0 as usize, true, true);
        while (reader.at < block.length) {
            const byte = block[reader.at];
            if (byte >= 128) {
                const index = reader.integer(7)?;
                const (name, value) = self.at(index)?;
                total += name.length + value.length + 32;
                if (total <= HEAD_LIMIT) { out.add(name, value); }
                isFirst = false;
                continue;
            }
            if (byte >= 32 && byte < 64) {
                const limit = reader.integer(5)?;
                if (!isFirst || limit > TABLE_LIMIT as u64) { return null; }
                self.setLimit(limit as usize);
                continue;
            }
            isFirst = false;
            const isKept = byte >= 64;
            const index = reader.integer(isKept ? 6 : 4)?;
            const name = index == 0 ? reader.text()? : String.from(self.at(index)?.0);
            const value = reader.text()?;
            total += name.length + value.length + 32;
            isClean = isClean && isCleanName(&name) && value.bytes().every((byte) => *byte >= 32 && *byte != 127 || *byte == '\t');
            if (total <= HEAD_LIMIT && isClean) { out.add(&name, &value); }
            if (isKept) { self.add(&name, &value); }
        }
        return Some(isClean && total <= HEAD_LIMIT);
    }

    function encode(self: &mut HeaderTable, name: str, value: str, out: &mut Vector<u8>): void {
        let named: usize = 0;
        for (const i of 0..KNOWN.length) {
            if (KNOWN[i].0 != name) { continue; }
            if (KNOWN[i].1 == value) { return writeInteger(i as u64 + 1, 7, 128, out); }
            if (named == 0) { named = i + 1; }
        }
        for (const i of 0..self.items.length) {
            const item = &self.items[self.items.length - 1 - i];
            if (item.0 != name) { continue; }
            if (item.1 == value) { return writeInteger((KNOWN.length + i) as u64 + 1, 7, 128, out); }
            if (named == 0) { named = KNOWN.length + i + 1; }
        }
        // Secrets stay out of tables, so nobody can guess them by size, and
        // values that change every time are not worth a place.
        const isSecret = name == "authorization" || name == "cookie" || name == "set-cookie";
        const changes = match (name) { ":path" | "content-length" | "etag" | "location" | "last-modified" => true, _ => false };
        if (isSecret || changes || name.length + value.length > 1024) {
            writeInteger(named as u64, 4, isSecret ? 16 : 0, out);
        } else {
            writeInteger(named as u64, 6, 64, out);
            self.add(name, value);
        }
        if (named == 0) { writeText(name, out); }
        writeText(value, out);
    }
}

function isCleanName(name: str): bool {
    const own = name.startsWith(":") ? name[1..] : name;
    return !own.isEmpty() && own.bytes().every((byte) => match (*byte) {
        'a'..='z' | '0'..='9' | '-' | '_' | '.' | '!' | '#' | '$' | '%' | '&' | '\'' | '*' | '+' | '^' | '`' | '|' | '~' => true,
        _ => false,
    });
}

// An integer that starts in the low bits of a byte.
function writeInteger(value: u64, bits: u32, mark: u8, out: &mut Vector<u8>): void {
    const most: u64 = (1 << bits) - 1;
    if (value < most) { out.push(mark | value as u8); return; }
    out.push(mark | most as u8);
    let rest = value - most;
    while (rest >= 128) {
        out.push((rest % 128) as u8 | 128);
        rest /= 128;
    }
    out.push(rest as u8);
}

function writeText(text: str, out: &mut Vector<u8>): void {
    writeInteger(text.length as u64, 7, 0, out);
    out.append(text.bytes());
}

struct BlockReader {
    bytes: []u8;
    at: usize;

    function integer(self: &mut BlockReader, bits: u32): u64 | null {
        if (self.at >= self.bytes.length) { return null; }
        const most: u64 = (1 << bits) - 1;
        let value = self.bytes[self.at] as u64 & most;
        self.at += 1;
        if (value < most) { return Some(value); }
        for (const shift of [0, 7, 14, 21]) {
            if (self.at >= self.bytes.length) { return null; }
            const byte = self.bytes[self.at] as u64;
            self.at += 1;
            value += (byte & 127) << *shift;
            if (byte < 128) { return Some(value); }
        }
        return null;
    }

    function text(self: &mut BlockReader): String | null {
        if (self.at >= self.bytes.length) { return null; }
        const isPacked = self.bytes[self.at] >= 128;
        const length = self.integer(7)?;
        if (length > (self.bytes.length - self.at) as u64) { return null; }
        const bytes = self.bytes[self.at..self.at + length as usize];
        self.at += length as usize;
        return isPacked ? String.fromUtf8(&unpack(bytes)?) : String.fromUtf8(bytes);
    }
}

// The code for texts in headers. Shorter codes come first, and among those of
// a length the ones for smaller symbols: how many codes have each length, and
// the symbols in this order.
const LENGTHS: [u16; 31] = [0, 0, 0, 0, 0, 10, 26, 32, 6, 0, 5, 3, 2, 6, 2, 3, 0, 0, 0, 3, 8, 13, 26, 29, 12, 4, 15, 19, 29, 0, 4];
const SYMBOLS: [u16; 257] = [
    48, 49, 50, 97, 99, 101, 105, 111, 115, 116, 32, 37, 45, 46, 47, 51, 52, 53, 54, 55, 56, 57, 61, 65, 95, 98, 100, 102, 103, 104,
    108, 109, 110, 112, 114, 117, 58, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 89,
    106, 107, 113, 118, 119, 120, 121, 122, 38, 42, 44, 59, 88, 90, 33, 34, 40, 41, 63, 39, 43, 124, 35, 62, 0, 36, 64, 91, 93, 126,
    94, 125, 60, 96, 123, 92, 195, 208, 128, 130, 131, 162, 184, 194, 224, 226, 153, 161, 167, 172, 176, 177, 179, 209, 216, 217,
    227, 229, 230, 129, 132, 133, 134, 136, 146, 154, 156, 160, 163, 164, 169, 170, 173, 178, 181, 185, 186, 187, 189, 190, 196,
    198, 228, 232, 233, 1, 135, 137, 138, 139, 140, 141, 143, 147, 149, 150, 151, 152, 155, 157, 158, 165, 166, 168, 174, 175, 180,
    182, 183, 188, 191, 197, 231, 239, 9, 142, 144, 145, 148, 159, 171, 206, 215, 225, 236, 237, 199, 207, 234, 235, 192, 193, 200,
    201, 202, 205, 210, 213, 218, 219, 238, 240, 242, 243, 255, 203, 204, 211, 212, 214, 221, 222, 223, 241, 244, 245, 246, 247,
    248, 250, 251, 252, 253, 254, 2, 3, 4, 5, 6, 7, 8, 11, 12, 14, 15, 16, 17, 18, 19, 20, 21, 23, 24, 25, 26, 27, 28, 29, 30, 31,
    127, 220, 249, 10, 13, 22, 256,
];

// Decode a text whose bytes have between 5 and 30 bits.
function unpack(bytes: []u8): Vector<u8> | null {
    let out = Vector<u8>.withCapacity(bytes.length * 8 / 5);
    let (code, first, index, size) = (0 as u32, 0 as u32, 0 as u32, 0 as usize);
    let isPadding = true;
    for (const byte of bytes) {
        for (const shift of 0..8) {
            const bit = (*byte >> (7 - shift) & 1) as u32;
            isPadding = isPadding && bit == 1;
            code |= bit;
            size += 1;
            const count = LENGTHS[size] as u32;
            if (code - first < count) {
                const symbol = SYMBOLS[(index + code - first) as usize];
                if (symbol == 256) { return null; }
                out.push(symbol as u8);
                (code, first, index, size) = (0, 0, 0, 0);
                isPadding = true;
                continue;
            }
            index += count;
            first = (first + count) << 1;
            code <<= 1;
        }
    }
    // The rest of the last byte has only ones.
    return size > 7 || !isPadding ? null : Some(out);
}
