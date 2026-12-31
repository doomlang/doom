import { cBytes, CString, fromC } from "std/c";
import * as fs from "std/fs";
import { Library } from "std/library";
import { catchInterrupts, Command, Stream, environment, id, interrupted } from "std/process";
import { IoError, System, system } from "std/os";
import { Interest, TcpListener, TcpStream, poll } from "std/net";
import { Atomic } from "std/sync";
import { parallelFor, Thread, yieldNow } from "std/thread";
import { Duration, Instant, sleep } from "std/time";
import { measure } from "std/bench";
import { BufferedWriter } from "std/io";
import { Entry, EntryKind, extractTar, packTar } from "std/tar";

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

test "directories with the separators of Windows" {
    const root = scratch("separators");
    const name = system() == System.Windows ? `${root.replace("/", "\\")}\\a\\b` : `${root}/a/b`;
    fs.createDirectories(&name).expect("create");
    assert(fs.isDirectory(&`${root}/a/b`) && fs.createDirectories(&name).isOk());
    fs.writeText(&`${root}/file`, "").expect("write");
    assert(fs.createDirectories(&`${root}/file/a`).isErr() && fs.createDirectories(&`${root}/file`).isErr());
    fs.removeTree(&root).expect("remove");
}

test "names in every script" {
    const root = scratch("größe-日本");
    const path = `${root}/naïve 🎉.txt`;
    fs.writeText(&path, "x").expect("write");
    assert(fs.readDirectory(&root).expect("list") == [String.from("naïve 🎉.txt")] && fs.readText(&path).expect("read") == "x");
    fs.rename(&path, &`${root}/Ω`).expect("rename");
    assert(fs.exists(&`${root}/Ω`) && fs.canonicalPath(&`${root}/Ω`).expect("path").endsWith("größe-日本/Ω"));
    let long = root.clone();
    for (const _ of 0..6) { long.push(&`/${"d".repeat(60)}`); }
    fs.createDirectories(&long).expect("long path");
    fs.writeText(&`${long}/x`, "deep").expect("write");
    assert(fs.readText(&`${long}/x`).expect("read") == "deep");
    fs.removeTree(&root).expect("remove");
    assert(!fs.exists(&root), "removed");
}

test "errors of files" {
    const root = scratch("errors");
    const path = `${root}/file`;
    fs.writeText(&path, "x").expect("write");
    fs.createDirectories(&`${root}/full/inner`).expect("create");
    const failsWith = (result: Result<void, IoError>, expected: IoError): bool => match (result) {
        Err(error) => error == expected,
        Ok(_) => false,
    };
    assert(failsWith(fs.removeDirectory(&`${root}/full`), IoError.DirectoryNotEmpty), "full directory");
    assert(failsWith(fs.removeFile(&`${root}/none`), IoError.NotFound), "missing file");
    assert(fs.removeFile(&`${root}/full`).isErr() && fs.exists(&`${root}/full/inner`), "directory");
    assert(fs.readDirectory(&path).isErr() && fs.readDirectory(&`${root}/none`).isErr(), "list");
    fs.removeTree(&root).expect("remove");
}

test "replacing a file from many threads" {
    const root = scratch("atomic");
    const path = `${root}/file`;
    const failed = Atomic.new<usize>(0);
    parallelFor(500, (_) => {
        if (fs.writeAtomic(&path, "hello".bytes()).isErr()) { failed.add(1); }
    });
    assert(failed.load() == 0, `${failed.load()} failed`);
    assert(fs.readText(&path)! == "hello" && fs.readDirectory(&root)!.length == 1, "leftovers");
    // Nothing stays behind when the file cannot be replaced.
    fs.createDirectories(&`${root}/full/inner`).expect("create");
    assert(fs.writeAtomic(&`${root}/full`, "x".bytes()).isErr() && fs.readDirectory(&root)!.length == 2, "a directory");
    if (system() != System.Windows && system() != System.Wasi) {
        fs.setMode(&path, 0o640).expect("mode");
        fs.writeAtomic(&path, "new".bytes()).expect("write");
        assert(fs.metadata(&path)!.mode == 0o640, "permissions");
        fs.File.createPrivate(&`${root}/key`).expect("create").writeText("x").expect("write");
        assert(fs.metadata(&`${root}/key`)!.mode == 0o600 && fs.File.createPrivate(&`${root}/key`).isErr(), "a private file");
    }
    assert(fs.copyFile(&path, &`${root}/./file`).err() == IoError.InvalidInput && fs.metadata(&path)!.size > 0, "a copy of itself");
    fs.hardLink(&path, &`${root}/name`).expect("link");
    assert(fs.isSameFile(&path, &`${root}/name`)! && !fs.isSameFile(&path, &root)!, "another name");
    assert(fs.copyFile(&path, &`${root}/name`).err() == IoError.InvalidInput, "a copy to another name");
    fs.removeTree(&root).expect("remove");
}

test "links" {
    const root = scratch("names");
    fs.createDirectories(&`${root}/inner`).expect("create");
    fs.writeText(&`${root}/inner/a`, "one").expect("write");
    fs.hardLink(&`${root}/inner/a`, &`${root}/b`).expect("hard link");
    fs.writeText(&`${root}/b`, "two").expect("write");
    assert(fs.readText(&`${root}/inner/a`)! == "two", "the same file");
    assert(fs.hardLink(&`${root}/none`, &`${root}/c`).isErr() && fs.hardLink(&`${root}/b`, &`${root}/inner/a`).isErr(), "errors");
    const made = fs.symbolicLink("inner/a", &`${root}/link`);
    // Windows wants a privilege for this.
    if (system() == System.Windows && made.err() == IoError.PermissionDenied) { return; }
    made.expect("symbolic link");
    fs.symbolicLink("inner", &`${root}/folder`).expect("symbolic link");
    fs.symbolicLink("none", &`${root}/broken`).expect("symbolic link");
    assert(fs.readText(&`${root}/link`)! == "two" && fs.readText(&`${root}/folder/a`)! == "two", "through links");
    assert(fs.linkMetadata(&`${root}/link`)!.kind == fs.FileKind.SymbolicLink && !fs.exists(&`${root}/broken`), "kinds");
    assert(fs.readLink(&`${root}/link`)! == "inner/a" && fs.readLink(&`${root}/b`).isErr(), "targets");
    fs.removeTree(&root).expect("remove");
}

test "short paths in long directories" {
    const root = scratch("long");
    const before = fs.currentDirectory().expect("directory");
    const base = `${root}/${"a".repeat(60)}/${"b".repeat(60)}`;
    const inner = `${"c".repeat(60)}/${"d".repeat(60)}`;
    fs.createDirectories(&`${base}/${inner}`).expect("create");
    fs.writeText(&`${base}/${inner}/file.txt`, "hi").expect("write");
    fs.changeDirectory(&base).expect("change");
    const text = fs.readText(&`${inner}/file.txt`);
    const names = fs.readDirectory(&inner);
    fs.changeDirectory(&before).expect("change");
    assert(text.ok() == Some("hi".toString()) && names.map((list) => list.length).ok() == Some(1), "a relative path");
    fs.removeTree(&root).expect("remove");
}

test "Windows processes" {
    if (system() != System.Windows) { return; }
    let show = Command.new("cmd");
    for (const argument of ["/d", "/c", "echo %DOOM_ONE%-%doom_two%"]) { show.arg(*argument); }
    show.variable("DOOM_ONE", "a");
    show.variable("DOOM_TWO", "old");
    show.variable("doom_two", "b");
    assert(String.fromUtf8(&show.output().expect("cmd").stdout)!.trim() == "a-b", "variables");
    let sort = Command.new("cmd");
    for (const argument of ["/d", "/c", "exit 3"]) { sort.arg(*argument); }
    assert(sort.run().expect("cmd") == 3, "status");
    let script = Command.new("cmd");
    for (const argument of ["/d", "/s", "/c"]) { script.arg(*argument); }
    script.rawArg("\"echo \"a b\"\"");
    assert(String.fromUtf8(&script.output().expect("cmd").stdout)!.trim() == "\"a b\"", "a raw argument");
    assert(match (Command.new("doom-no-such-program").run()) { Err(error) => error == IoError.NotFound, Ok(_) => false }, "missing");
    // A program in the current directory is only started by its path.
    const planted = `doom-planted-${id()}.exe`;
    fs.copyFile(`${environment("SystemRoot")!}\\System32\\cmd.exe`, &planted).expect("copy");
    defer { const _ = fs.removeFile(&planted); }
    const status = (program: str) => {
        let command = Command.new(program);
        for (const argument of ["/d", "/c", "exit 4"]) { command.arg(*argument); }
        return command.run();
    };
    assert(status(&planted).err() == IoError.NotFound, "the current directory");
    assert(status(`.\\${planted}`).ok() == 4, "a path");
    assert(status("CMD.EXE").ok() == 4, "a name with its ending");
}

test "arguments of batch files are not commands" {
    if (system() != System.Windows) { return; }
    const file = `${scratch("batch")}/doom show.cmd`;
    fs.writeText(&file, "@echo %*\r\n").expect("write");
    defer { const _ = fs.removeFile(&file); }
    for (const (argument, shown) of [
        ("plain", "plain"), ("a b", "\"a b\""), ("", "\"\""), ("a&echo b", "\"a&echo b\""), ("%PATH%", "\"%PATH%\""),
        ("a\"&echo b&\"", "\"a\"\"&echo b&\"\"\""), ("a^|b\\", "\"a^|b\\\\\""),
    ]) {
        let show = Command.new(&file);
        show.arg(*argument);
        const found = String.fromUtf8(&show.output().expect("cmd").stdout)!;
        assert(found.trim() == *shown, `${argument} became ${found}`);
    }
    let broken = Command.new(&file);
    broken.arg("a\r\necho b");
    assert(broken.run().err() == IoError.InvalidInput, "a line break");
}

test "processes" {
    if (system() == System.Wasi || system() == System.Windows) { return; }
    let show = Command.new("sh");
    show.arg("-c");
    show.arg("printf %s \"$DOOM_ONE,$DOOM_TWO,${HOME:+home}\"");
    show.variable("DOOM_ONE", "a b");
    show.variable("DOOM_TWO", "old");
    show.variable("DOOM_TWO", "x=y");
    assert(String.fromUtf8(&show.output().expect("sh").stdout) == "a b,x=y,home");
    let raw = Command.new("sh");
    raw.rawArg("-c true");
    assert(raw.run().err() == IoError.Unsupported, "a raw argument");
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

test "processes that ended" {
    if (system() == System.Wasi) { return; }
    let zero = Command.new("sh");
    for (const argument of ["-c", "exit 0\0; exit 1"]) { zero.arg(*argument); }
    assert(zero.run().err() == IoError.InvalidInput, "a zero in an argument");
    if (system() == System.Windows) { return; }
    let quick = Command.new("sh");
    for (const argument of ["-c", "exit 4"]) { quick.arg(*argument); }
    let child = quick.spawn().expect("start");
    // The number of the process can belong to another one afterwards.
    assert(child.waitFor(Duration.fromNanoseconds(9223372036854775807)).expect("wait") == 4 && child.wait().expect("again") == 4);
    assert(child.kill().err() == IoError.InvalidInput && child.stop().err() == IoError.InvalidInput);
    assert(child.waitFor(Duration.fromSeconds(1)).expect("again") == 4);
}

test "trees with links" {
    if (system() == System.Wasi || system() == System.Windows) { return; }
    const root = scratch("links");
    fs.createDirectories(&`${root}/tree/a/b`).expect("create");
    fs.createDirectories(&`${root}/kept`).expect("create");
    fs.writeText(&`${root}/kept/file`, "x").expect("write");
    for (const i of 0..300) { fs.writeText(&`${root}/tree/a/${i}`, "x").expect("write"); }
    let link = Command.new("ln");
    for (const argument of ["-s".toString(), `${root}/kept`, `${root}/tree/a/link`]) { link.arg(&argument); }
    assert(link.run().expect("ln") == 0);
    let outer = Command.new("ln");
    for (const argument of ["-s".toString(), `${root}/kept`, `${root}/outer`]) { outer.arg(&argument); }
    assert(outer.run().expect("ln") == 0);
    fs.removeTree(&`${root}/tree`).expect("remove");
    fs.removeTree(&`${root}/outer/`).expect("remove a link");
    assert(!fs.exists(&`${root}/tree`) && !fs.exists(&`${root}/outer`) && fs.exists(&`${root}/kept/file`), "links are not followed");
    assert(fs.removeTree(&`${root}/tree`).err() == IoError.NotFound, "missing");
    fs.removeTree(&root).expect("remove");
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

test "output with a time limit" {
    if (system() == System.Wasi || system() == System.Windows) { return; }
    let echo = Command.new("cat");
    const large = "0123456789abcdef".repeat(20000);
    const result = echo.capture(large.bytes(), Duration.fromSeconds(20)).expect("start");
    assert(result.status == 0 && String.fromUtf8(&result.stdout)! == large && result.stderr.isEmpty());
    let slow = Command.new("sh");
    slow.arg("-c");
    slow.arg("echo early; echo wrong >&2; exec sleep 30");
    const start = Instant.now();
    const stopped = slow.capture([], Duration.fromMilliseconds(300)).expect("start");
    assert(stopped.status == null && String.fromUtf8(&stopped.stdout)! == "early\n");
    assert(String.fromUtf8(&stopped.stderr)! == "wrong\n" && start.elapsed().milliseconds() < 10000);
}

test "requests to stop" {
    if (system() == System.Windows || system() == System.Wasi) { return; }
    let sleeper = Command.new("sleep");
    sleeper.arg("30");
    let child = sleeper.spawn()!;
    child.stop()!;
    assert(child.wait()! == 128 + 15);
    catchInterrupts();
    assert(!interrupted());
    let sender = Command.new("sh");
    sender.arg("-c");
    sender.arg(&`kill -INT ${id()}`);
    assert(sender.run()! == 0);
    while (!interrupted()) { yieldNow(); }
}

test "measurements" {
    const result = measure(() => {
        sleep(Duration.fromMilliseconds(2));
        return 1;
    });
    // Some systems wake up a little early.
    assert(result.fastest >= Duration.fromMilliseconds(1) && result.median >= result.fastest && result.calls >= 5);
    assert(result.toString().contains("median"));
}

test "a program that leaves others behind" {
    if (system() == System.Wasi || system() == System.Windows) { return; }
    // The program that stays keeps the pipe open.
    let shell = Command.new("sh");
    shell.arg("-c");
    shell.arg("echo started; sleep 20 & exit 3");
    const start = Instant.now();
    const result = shell.capture([], Duration.fromMilliseconds(400)).expect("start");
    assert(start.elapsed() < Duration.fromSeconds(10), "the time limit");
    assert(result.status == 3 && String.fromUtf8(&result.stdout)! == "started\n", "the result");
}

test "unpacking archives from anybody" {
    if (system() == System.Wasi) { return; }
    const root = scratch("tar");
    const target = `${root}/out`;
    const link = (name: str, to: str) => Entry { name: String.from(name), kind: EntryKind.Link(String.from(to)), mode: 0o777, modified: 0, bytes: Vector.new() };
    const folder = (name: str) => Entry { name: String.from(name), kind: EntryKind.Directory, mode: 0o755, modified: 0, bytes: Vector.new() };
    let program = Entry.file("a/run", "x".bytes());
    program.mode = 0o4755;
    const good = packTar([folder("./"), folder("empty/"), program, Entry.file("./a/b/c.txt", "text".bytes())])!;
    // The second time replaces the files.
    for (const _ of 0..2) { extractTar(&good, &target).expect("extract"); }
    assert(fs.readText(&`${target}/a/b/c.txt`)! == "text" && fs.isDirectory(&`${target}/empty`), "files");
    if (system() == System.Windows) {
        for (const name of ["aux", "a/NUL.txt", "com1", "x.", "x ", "a?"]) {
            assert(extractTar(&packTar([Entry.file(*name, "x".bytes())])!, &target).err() == IoError.InvalidData, *name);
        }
        fs.removeTree(&root).expect("clean up");
        return;
    }
    assert((fs.metadata(&`${target}/a/run`)!.mode & 0o7777) == 0o755, "permissions");
    const linked = packTar([link("a/up", "../a/b/c.txt"), link("self", ".")])!;
    for (const _ of 0..2) { extractTar(&linked, &target).expect("links"); }
    assert(fs.readText(&`${target}/a/up`)! == "text", "a link inside");
    const outside = `${root}/outside`;
    fs.writeText(&outside, "safe").expect("write");
    for (const bad of [
        packTar([Entry.file("../outside", "x".bytes())])!, packTar([Entry.file("/tmp/x", "x".bytes())])!,
        packTar([link("a/x", "../../outside")])!, packTar([link("x", "/etc/passwd")])!, packTar([link("x", "self/../outside")])!,
        packTar([Entry.file("self/x", "x".bytes())])!, packTar([folder("self/")])!,
    ]) { assert(extractTar(&bad, &target).err() == IoError.InvalidData, "an entry that leaves the directory"); }
    // A file in the place of a link replaces the link and not its target.
    const _ = fs.removeFile(&`${target}/trap`);
    fs.symbolicLink("../outside", &`${target}/trap`).expect("link");
    extractTar(&packTar([Entry.file("trap", "new".bytes())])!, &target).expect("replace a link");
    assert(fs.readText(&outside)! == "safe" && fs.readText(&`${target}/trap`)! == "new", "a link that was there");
    // Inside of one archive, links come after files.
    extractTar(&packTar([link("late", "."), Entry.file("late", "x".bytes())])!, &target).expect("both");
    assert(extractTar("nonsense".bytes(), &target).err() == IoError.InvalidData, "damaged");
    fs.removeTree(&root).expect("clean up");
}

test "walking through directories" {
    const root = scratch("walk");
    fs.createDirectories(&`${root}/b/c`).expect("directories");
    for (const name of ["a.txt", "b/z", "b/c/x", "d"]) { fs.writeText(&`${root}/${name}`, "x").expect("file"); }
    let found = Vector<String>.new();
    for (const entry of fs.walkDirectory(&root)) {
        const own = entry.expect("entry");
        found.push(`${own.path[root.length + 1..]}:${own.depth}`);
    }
    assert(found.join(" ") == "a.txt:1 b:1 b/c:2 b/c/x:3 b/z:2 d:1");
    let walk = fs.walkDirectory(&root);
    let count = 0;
    while (true) {
        const entry = walk.next();
        if (entry.isNone()) { break; }
        count += 1;
        if (entry!.ok()!.path.endsWith("b")) { walk.skipContents(); }
    }
    assert(count == 3);
    let missing = fs.walkDirectory(&`${root}/missing`);
    assert(missing.next()!.err() == IoError.NotFound && missing.next().isNone());
    fs.removeTree(&root).expect("cleanup");
}

test "temporary directories" {
    if (system() == System.Wasi) { return; }
    const (one, two) = (fs.createTemporaryDirectory("doom-").expect("one"), fs.createTemporaryDirectory("doom-").expect("two"));
    assert(one != two && fs.isDirectory(&one));
    if (system() != System.Windows) { assert((fs.metadata(&one).expect("metadata").mode & 511) == 448); }
    for (const path of [&one, &two]) { fs.removeTree(*path).expect("cleanup"); }
}

test "locks of files" {
    if (system() == System.Wasi) { return; }
    const root = scratch("locks");
    const path = `${root}/lock`;
    let one = fs.File.openReadWrite(&path).expect("one");
    let two = fs.File.openReadWrite(&path).expect("two");
    one.lock().expect("lock");
    assert(!two.tryLock().expect("try") && !two.tryLockShared().expect("try shared"));
    one.lockShared().expect("share");
    assert(two.tryLockShared().expect("shared twice") && !two.tryLock().expect("still shared"));
    one.unlock().expect("unlock");
    assert(two.tryLock().expect("free"));
    drop(two);
    assert(one.tryLock().expect("closed"));
    drop(one);
    fs.removeTree(&root).expect("cleanup");
}

test "libraries of the system" {
    const name = match (system()) { Windows => "ucrtbase.dll", MacOs => "/usr/lib/libSystem.B.dylib", _ => "libc.so.6" };
    const opened = Library.open(name);
    if (system() == System.Wasi) {
        assert(opened.err() == IoError.Unsupported);
        return;
    }
    assert(Library.open("no-such-library.so").err() == IoError.NotFound);
    // Alpine has another C library.
    if (opened is Ok(library)) {
        const absolute = unsafe { library.symbol<extern "C" (i32) => i32>("abs") };
        assert(unsafe { absolute!(-5) } == 5);
        assert(unsafe { library.symbol<extern "C" () => i32>("no_such_function") }.isNone());
    }
}
