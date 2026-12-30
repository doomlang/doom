import { cBytes, CString, fromC } from "std/c";
import * as fs from "std/fs";
import { Command, Stream, environment, id } from "std/process";
import { IoError, System, system } from "std/os";
import { Interest, TcpListener, TcpStream, poll } from "std/net";
import { Thread } from "std/thread";
import { Duration } from "std/time";
import { BufferedWriter } from "std/io";

function scratch(name: str): String {
    const base = environment("TMPDIR") ?? environment("TEMP") ?? String.from("/tmp");
    const path = `${base}/doom-test-${id()}-${name}`;
    const _ = fs.removeTree(&path);
    fs.createDirectories(&path).expect("create a scratch directory");
    return path;
}

test "files" {
    const root = scratch("files");
    const path = `${root}/a.txt`;
    fs.writeText(&path, "one\ntwo\n").expect("write");
    {
        let file = fs.File.append(&path).expect("open");
        file.writeText("three").expect("append");
    }
    assert(fs.readText(&path).expect("read") == "one\ntwo\nthree", "contents");
    let file = fs.File.open(&path).expect("open");
    assert(file.seek(-5, fs.SeekFrom.End).expect("seek") == 8, "seek");
    let tail = Vector<u8>.new();
    file.readToEnd(&mut tail).expect("read");
    assert(String.fromUtf8(&tail)! == "three", "tail");
    assert(fs.File.createNew(&path).isErr() && fs.metadata(&path).expect("stat").size == 13, "metadata");
    fs.copyFile(&path, &`${root}/b.txt`).expect("copy");
    fs.rename(&`${root}/b.txt`, &`${root}/c.txt`).expect("rename");
    fs.writeAtomic(&`${root}/c.txt`, "new".bytes()).expect("replace");
    let names = fs.readDirectory(&root).expect("list");
    names.sort();
    assert(names.join(",") == "a.txt,c.txt", &names.join(","));
    fs.writeBytes(&path, &[0xFF as u8]).expect("write");
    assert(match (fs.readText(&path)) { Err(error) => error == IoError.InvalidData, Ok(_) => false }, "invalid UTF-8");
    assert(match (fs.readText(&`${root}/none`)) { Err(error) => error == IoError.NotFound, Ok(_) => false }, "missing file");
    fs.removeTree(&root).expect("remove");
    assert(!fs.exists(&root), "removed");
}

test "buffered output" {
    const root = scratch("buffer");
    let file = fs.File.create(&`${root}/x`).expect("create");
    {
        let writer = BufferedWriter.new(file.handle);
        for (const i of 0..20000) { writer.write(&`${i}\n`).expect("write"); }
    }
    file.close().expect("close");
    assert(fs.readText(&`${root}/x`).expect("read").lines().next()! == "0", "first line");
    assert(fs.metadata(&`${root}/x`).expect("stat").size == 108890, "size");
    fs.removeTree(&root).expect("remove");
}

test "processes" {
    if (system() == System.Wasi) { return; }
    let show = Command.new("sh");
    show.arg("-c");
    show.arg("printf %s \"$DOOM_ONE,$DOOM_TWO,${HOME:+home}\"");
    show.variable("DOOM_ONE", "a b");
    show.variable("DOOM_TWO", "old");
    show.variable("DOOM_TWO", "x=y");
    assert(String.fromUtf8(&show.output().expect("sh").stdout) == "a b,x=y,home");
    let echo = Command.new("sh");
    echo.arg("-c");
    echo.arg("read line; echo \"got $line\"; exit 3");
    echo.stdin(Stream.Pipe);
    echo.stdout(Stream.Pipe);
    let child = echo.spawn().expect("start");
    child.write("hello\n".bytes()).expect("write");
    let out = Vector<u8>.new();
    while (child.read(100, &mut out).expect("read") > 0) {}
    assert(child.wait().expect("wait") == 3 && String.fromUtf8(&out)! == "got hello\n", "output and status");
    assert(match (Command.new("doom-no-such-program").run()) { Err(error) => error == IoError.NotFound, Ok(_) => false }, "missing");
}

test "tcp" {
    if (system() == System.Wasi) { return; }
    const listener = TcpListener.bind("127.0.0.1", 0).expect("bind");
    const port = listener.port().expect("port");
    let server = Thread.start(move () => {
        let stream = listener.accept().expect("accept");
        let input = Vector<u8>.new();
        stream.readToEnd(&mut input).expect("read");
        input.asMutSlice().reverse();
        stream.write(&input).expect("write");
    }).expect("start");
    let client = TcpStream.connect("127.0.0.1", port).expect("connect");
    let ready = [Interest { handle: client.handle, read: true, write: true }];
    assert(poll(&mut ready, Duration.fromSeconds(5)).expect("poll") == 1 && ready[0].write && !ready[0].read, "ready to write");
    client.writeText("abc").expect("write");
    client.finish().expect("finish");
    let reply = Vector<u8>.new();
    client.readToEnd(&mut reply).expect("read");
    server.join();
    assert(String.fromUtf8(&reply)! == "cba", "reply");
}

test "connection errors" {
    if (system() == System.Wasi) { return; }
    const free = TcpListener.bind("127.0.0.1", 0).expect("bind").port().expect("port");
    assert(match (TcpStream.connect("127.0.0.1", free)) { Err(error) => error == IoError.ConnectionRefused, Ok(_) => false }, "refused");
}

test "strings for C libraries" {
    const text = CString.from("héllo").expect("text");
    assert(CString.from("a\0b").isNone());
    unsafe {
        assert(cBytes(text.pointer()).length == 6 && text.asStr() == "héllo");
        assert(fromC(text.pointer()) == "héllo");
        assert(fromC(0 as *const u8).isNone() && fromC(&([255, 0] as [u8; 2])[0]).isNone());
    }
}
