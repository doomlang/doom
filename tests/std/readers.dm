// Reading lines and exact counts from files, connections, and programs.
import { createTemporaryDirectory, File, removeTree, writeText } from "std/fs";
import { BufferedReader, Reader, Writer } from "std/io";
import { TcpListener, TcpStream } from "std/net";
import { IoError, system, System } from "std/os";
import { Thread } from "std/thread";

// Gives a few bytes at a time, and then an error if it has one.
struct Pieces implements Reader {
    bytes: Vector<u8>;
    size: usize;
    at: usize = 0;
    error: IoError | null = null;

    function read(self: &mut Pieces, limit: usize, out: &mut Vector<u8>): Result<usize, IoError> {
        const end = (self.at + self.size.min(limit)).min(self.bytes.length);
        const count = end - self.at;
        if (count == 0 && self.error != null) { return Err(self.error!); }
        out.append(&self.bytes[self.at..end]);
        self.at = end;
        return Ok(count);
    }
}

function pieces(text: str, size: usize): BufferedReader<Pieces> {
    return BufferedReader.new(Pieces { bytes: Vector.from(text.bytes()), size });
}

test "lines in pieces of all sizes" {
    for (const size of 1 as usize..12) {
        let reader = pieces("one\r\n\ntwo words\nlast", size);
        assert(reader.readLine().ok()! == "one");
        assert(reader.readLine().ok()! == "");
        assert(reader.readLine().ok()! == "two words");
        assert(reader.readLine().ok()! == "last");
        assert(reader.readLine().ok()! == null);
        assert(reader.readLine().ok()! == null);
    }
    assert(pieces("", 4).readLine().ok()! == null);
    const lines = pieces("a\nb\n", 3).map((line) => line.expect("line")).collect();
    assert(lines.length == 2 && lines[1] == "b");
}

test "bytes and lines from one source" {
    let reader = pieces("size 5\nhello\nrest of it", 4);
    assert(reader.readLine().ok()! == "size 5");
    assert(reader.readExactly(5).ok()!! == [104, 101, 108, 108, 111]);
    assert(reader.readLine().ok()! == "");
    let out = Vector<u8>.new();
    reader.readToEnd(&mut out).expect("read");
    assert(String.fromUtf8(&out)! == "rest of it");
    assert(reader.readExactly(1).ok()! == null);
    assert(pieces("abc", 2).readExactly(4).err() == IoError.InvalidData);
}

test "errors end a loop over lines" {
    const source = Pieces { bytes: Vector.from("a\nb".bytes()), size: 9, error: IoError.ConnectionReset };
    let seen = Vector<String>.new();
    for (const line of BufferedReader.new(source)) {
        seen.push(match (line) { Ok(text) => text, Err(error) => `(${error})` });
    }
    assert(seen.join(",") == "a,(connection reset)");
    // Text that is not UTF-8 is an error of its line only.
    const mixed = Pieces { bytes: Vector.of([0xFF, '\n', 'b', '\n']), size: 9 };
    const ok = BufferedReader.new(mixed).map((line) => line.isOk()).collect();
    assert(ok == [false, true]);
    let long = BufferedReader.withLimit(Pieces { bytes: Vector.filled('x' as u8, 1000), size: 10 }, 50);
    assert(long.readLine().err() == IoError.InvalidData);
}

test "lines of a file" {
    const directory = createTemporaryDirectory("doom-readers").expect("directory");
    const path = `${directory}/big.txt`;
    let text = String.new();
    for (const i of 0..20000) { text.push(`line ${i}\n`); }
    writeText(&path, &text).expect("write");
    let count = 0;
    for (const line of BufferedReader.new(File.open(&path).expect("open"))) {
        assert(line.expect("line") == `line ${count}`);
        count += 1;
    }
    assert(count == 20000);
    removeTree(&directory).expect("remove");
}

// Works with every kind of connection.
function greet<S extends Reader & Writer>(stream: S): Result<void, IoError> {
    let reader = BufferedReader.new(stream);
    while (reader.readLine()? is Some(name)) { reader.inner().writeText(`hello ${name}\n`)?; }
}

test "a connection that is asked and answered by lines" {
    if (system() == System.Wasi) { return; }
    const listener = TcpListener.bind("127.0.0.1", 0).expect("bind");
    const port = listener.port().expect("port");
    let server = Thread.start(move () => greet(listener.accept().expect("accept")).expect("greet")).expect("thread");
    let client = BufferedReader.new(TcpStream.connect("127.0.0.1", port).expect("connect"));
    for (const name of ["ada", "bob"]) {
        client.inner().writeText(`${*name}\n`).expect("write");
        assert(client.readLine().ok()!! == `hello ${*name}`);
    }
    client.inner().finish().expect("finish");
    assert(client.readLine().ok()! == null);
    server.join();
}
