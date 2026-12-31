// Servers with several threads that are asked to end.
import { supported, Workspace } from "./workspace.dm";
import { TcpStream } from "std/net";
import { System, system } from "std/os";
import { Command, Stream } from "std/process";
import { Duration } from "std/time";

const SERVER: str = `import { AsyncListener, run } from "std/async";
import { Request, Response, serveAsync, ServerOptions } from "std/http";
import { catchInterrupts } from "std/process";
import { Thread } from "std/thread";

async function answer(request: Request): Response { return Response.text(200, &request.target); }

function work(listener: AsyncListener): void {
    let options = ServerOptions.new();
    options.stopsOnInterrupt = true;
    run(serveAsync(listener, options, (request) => answer(request))).expect("serve");
}

function main(): void {
    catchInterrupts();
    const listener = AsyncListener.bind("127.0.0.1", 0).expect("listen");
    println(listener.port().expect("port"));
    let threads = Vector<Thread<void>>.new();
    for (const _ of 0..4) {
        let given = Some(listener.share());
        threads.push(Thread.start(move () => { work(given.take()!); }).expect("thread"));
    }
    for (const thread of &mut threads) { thread.join(); }
    println("stopped");
}
`;

test "a server with several threads stops" {
    // Windows cannot ask another process to stop.
    if (!supported() || system() == System.Windows) { return; }
    const space = Workspace.new("stop");
    space.write("server.dm", SERVER);
    assert(space.doom(".", ["build", "server.dm", "-o", "server"]) != null, "build");
    let command = Command.new(`${space.root}/server`);
    command.stdout(Stream.Pipe);
    let child = command.spawn().expect("start");
    let line = Vector<u8>.new();
    while (!line.contains(&'\n')) { child.read(64, &mut line).expect("port"); }
    const port = String.fromUtf8(&line).expect("text").trim().parseU64()! as u16;
    // Every connection wakes all threads, but only one of them gets it.
    for (const _ of 0..50) {
        let stream = TcpStream.connect("127.0.0.1", port).expect("connect");
        stream.writeText("GET /x HTTP/1.1\r\nConnection: close\r\n\r\n").expect("write");
        let answer = Vector<u8>.new();
        stream.readToEnd(&mut answer).expect("read");
        assert(String.fromUtf8Lossy(&answer).endsWith("/x"));
    }
    child.stop().expect("stop");
    const status = child.waitFor(Duration.fromSeconds(5)).expect("wait");
    if (status == null) { const _ = child.kill(); }
    assert(status != null, "the server did not stop");
}
