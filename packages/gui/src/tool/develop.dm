// The command `gui dev`: run the program and start it again after each change.
import { createDirectories, exists, currentDirectory, removeFile, writeText } from "std/fs";
import { System, system } from "std/os";
import { catchInterrupts, Child, Command, id, interrupted, Stream } from "std/process";
import { TcpStream } from "std/net";
import { extension } from "std/path";
import { Style } from "std/terminal";
import { Duration, Instant } from "std/time";
import { Uri } from "std/uri";
import { Watcher } from "std/watch";
import { PAGES, RESOURCES } from "../development.dm";
import { doom, Project, quietly, say, shell, Step } from "./project.dm";

const PAUSE = Duration.fromMilliseconds(200);

export function develop(project: &Project, arguments: []String): Step<void> {
    catchInterrupts();
    project.prepare()?;
    const web = &project.manifest.gui.web;
    // `embedDirectory` needs the directory, even if nobody has built the pages yet.
    if (!exists(&web.output)) {
        createDirectories(&web.output).mapErr((error) => `cannot create '${web.output}': ${error}`)?;
        const _ = writeText(&`${web.output}/index.html`, "Run gui build to make the pages.\n");
    }
    const result = attempt(project, arguments);
    stopChildren();
    return result;
}

function attempt(project: &Project, arguments: []String): Step<void> {
    const web = &project.manifest.gui.web;
    const here = currentDirectory().mapErr((error) => `${error}`)?;
    let pages = `${here}/${web.output}`;
    if (project.hasTool()) {
        startServer(&web.develop, &web.directory, &web.server)?;
        pages = web.server.clone();
    }
    createDirectories("target/dev").mapErr((error) => `cannot create 'target/dev': ${error}`)?;
    const program = `target/dev/${project.manifest.package}${system() == System.Windows ? ".exe" : ""}`;
    let watcher = Watcher.new(".");
    for (const name of ["target", "node_modules", ".git", fileOf(&web.directory), fileOf(&web.output)]) { watcher.ignored.push(name.toString()); }
    const _ = watcher.changes();
    let isFresh = true;
    while (true) {
        let child: Child | null = null;
        if (build(&program)) {
            let command = Command.new(&program);
            command.variable(PAGES, &pages);
            command.variable(RESOURCES, &here);
            for (const word of arguments) { command.arg(word); }
            child = Some(command.spawn().mapErr((error) => `cannot start '${program}': ${error}`)?);
            say(isFresh ? "running, changes start it again" : "started again");
            isFresh = false;
        } else {
            println(Style.of(1).dim("waiting for a change"));
        }
        // Until something changes, or the user closes the program.
        while (!watcher.wait(Some(PAUSE)).asSlice().some((change) => matters(&change.path))) {
            if (interrupted()) {
                if (child is Some(running)) { end(running); }
                return Ok();
            }
            if (&mut child is Some(running) && running.waitFor(Duration.fromMilliseconds(1)) is Ok(Some(status))) {
                return status == 0 ? Ok() : Err(`the program ended with status ${status}`);
            }
        }
        // Editors write several files one after the other.
        while (watcher.wait(Some(PAUSE)).asSlice().some((change) => matters(&change.path)) && !interrupted()) {}
        if (child is Some(running)) { end(running); }
        if (interrupted()) { return Ok(); }
    }
}

// Programs also write files of their own.
function matters(path: str): bool { return ["dm", "toml", "c", "h", "m", "cpp"].contains(&extension(path)); }

function fileOf(path: str): str { return path[(path.lastIndexOf("/").map((at) => at + 1) ?? 0)..]; }

function build(program: str): bool {
    // Windows does not write over a program that has just ended.
    if (system() == System.Windows && exists(program)) { const _ = removeFile(program); }
    let command = doom();
    for (const word of ["build", "-o", program]) { command.arg(*word); }
    return match (command.run()) {
        Ok(status) => status == 0,
        Err(error) => {
            println(`cannot start the compiler 'doom': ${error}`);
            false
        },
    };
}

function end(child: Child): void {
    let child = child;
    if (child.stop().isErr()) { const _ = child.kill(); }
    if (child.waitFor(Duration.fromSeconds(3)) is Ok(Some(_))) { return; }
    const _ = child.kill();
    const _ = child.wait();
}

function startServer(text: str, folder: str, address: str): Step<void> {
    const uri = Uri.parse(address) ?? return Err(`'server' in [gui.web] is not an address: '${address}'`);
    const port = uri.port ?? return Err(`'server' in [gui.web] needs a port, such as http://localhost:5173`);
    if (answers(port)) { return Err(`another program already uses port ${port}, end it first`); }
    println(Style.of(1).dim(`> ${text}`));
    let command = shell(text, folder);
    command.stdin(Stream.Discard);
    let child = command.spawn().mapErr((error) => `cannot start '${text}': ${error}`)?;
    const start = Instant.now();
    while (!answers(port)) {
        if (interrupted()) { return Err("stopped".toString()); }
        if (child.waitFor(PAUSE) is Ok(Some(status))) { return Err(`'${text}' ended with status ${status}`); }
        if (start.elapsed() > Duration.fromSeconds(60)) { return Err(`'${text}' does not answer at ${address}`); }
    }
    return Ok();
}

function answers(port: u16): bool {
    return ["127.0.0.1", "::1"].some((host) => TcpStream.connect(*host, port).isOk());
}

// End everything that this command has started, which includes what a shell or npm
// have started themselves.
function stopChildren(): void {
    if (system() == System.Windows) {
        let command = Command.new("powershell");
        const script = `Get-CimInstance Win32_Process -Filter 'ParentProcessId=${id()}' | Where-Object { $_.Name -ne 'powershell.exe' } | ForEach-Object { taskkill /T /F /PID $_.ProcessId }`;
        for (const word of ["-NoProfile", "-Command", script.asStr()]) { command.arg(*word); }
        const _ = quietly(&mut command, "powershell", Duration.fromSeconds(20));
        return;
    }
    let command = Command.new("ps");
    for (const word of ["-A", "-o", "pid=,ppid="]) { command.arg(*word); }
    const text = quietly(&mut command, "ps").ok() ?? return;
    const pairs = text.split("\n").map((line) => line.split(" ").filter((word) => !word.isEmpty()).collect()).filter((words) => words.length == 2).collect();
    let found = Vector.of([`${id()}`]);
    let i: usize = 0;
    while (i < found.length) {
        for (const pair of &pairs) { if (pair[1] == found[i].asStr()) { found.push(pair[0].toString()); } }
        i += 1;
    }
    if (found.length == 1) { return; }
    let stop = Command.new("kill");
    for (const number of found[1..]) { stop.arg(number); }
    stop.stderr(Stream.Discard);
    const _ = stop.run();
}
