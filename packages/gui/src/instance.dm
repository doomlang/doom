// A program that runs only once: a second start passes on what it was asked to
// open, and ends.
import { createDirectories, exists, readText, removeFile, writeAtomic } from "std/fs";
import { Json } from "std/json";
import { TcpListener, TcpStream } from "std/net";
import { IoError, System, system } from "std/os";
import { args, Command, environment, executablePath, Stream } from "std/process";
import { directory, isAbsolute, join } from "std/path";
import { currentDirectory } from "std/fs";
import { Atomic } from "std/sync";
import { Thread } from "std/thread";
import { Duration, sleep } from "std/time";
import { Directory, directoryOf } from "./directory.dm";
import { c, doom_gui_at_login } from "./native.dm";

const RESTARTED = "DOOM_GUI_RESTARTED";

// What the program was started with: addresses, and files that exist.
export function givenItems(): Vector<String> {
    let items = Vector<String>.new();
    for (const text of args().intoIterator()) {
        if (text.contains("://")) {
            items.push(text);
        } else if (!text.startsWith("-") && exists(&text)) {
            items.push(isAbsolute(&text) ? text : join(&(currentDirectory().ok() ?? String.new()), &text));
        }
    }
    return items;
}

// The path of a socket has little room.
function socketPath(identifier: str): String | null {
    const own = environment(system() == System.MacOs ? "TMPDIR" : "XDG_RUNTIME_DIR").filter((path) => !path.isEmpty() && isAbsolute(path));
    const root = own ?? directoryOf(Directory.Cache, identifier).ok()?;
    return Some(join(&root, &`${identifier}.socket`));
}

// Whether this is the only one. `arrive` gets what later starts were asked for, on
// another thread.
export function claim(identifier: str, arrive: (move (Vector<String>) => void) & ThreadSafe): bool {
    const path = socketPath(identifier) ?? return true;
    // The program that started this one is about to end.
    let tries = environment(RESTARTED) == null ? 1 : 50;
    while (tries > 0) {
        tries -= 1;
        let other = TcpStream.connectLocal(&path).ok() ?? break;
        if (tries > 0) {
            sleep(Duration.fromMilliseconds(100));
            continue;
        }
        let text = String.new();
        givenItems().toJson().format(&mut text);
        const isTold = other.writeText(&text).isOk() && other.finish().isOk();
        let answer = Vector<u8>.new();
        return !(isTold && other.readToEnd(&mut answer).isOk());
    }
    if (system() == System.Windows) { const _ = removeFile(&path); }
    const listener = TcpListener.bindLocal(&path).ok() ?? return true;
    const started = Thread.start(move () => {
        while (listener.accept() is Ok(stream)) {
            let stream = stream;
            const _ = stream.setTimeout(Duration.fromSeconds(5));
            let bytes = Vector<u8>.new();
            if (stream.readToEnd(&mut bytes) is Err(_)) { continue; }
            const items = Json.parse(&String.fromUtf8Lossy(&bytes)).ok().andThen((json) => json.decode<Vector<String>>().ok());
            if (items is Some(found)) { arrive(found); }
        }
    });
    return started.isOk();
}

// Whether something else starts the program again, such as the setup on Windows.
export const IS_LEAVING = Atomic.new(false);

// Start the program again. The caller has to end this one.
export function startAgain(): Result<void, IoError> {
    if (IS_LEAVING.load()) { return Ok(); }
    const path = executablePath()?;
    // Linux says this about a file that an update replaced.
    let command = Command.new(path.stripSuffix(" (deleted)") ?? path.asStr());
    command.variable(RESTARTED, "1");
    command.stdin(Stream.Discard);
    const _ = command.spawn()?;
    return Ok();
}

// Programs that start when the user logs in

export function setAtLogin(identifier: str, name: str, isWanted: bool): Result<void, IoError> {
    const program = executablePath()?;
    if (system() == System.Windows) {
        const command = `"${program.replace("/", "\\")}"`;
        const isDone = unsafe { doom_gui_at_login(isWanted ? 1 : 2, c(identifier).pointer(), c(&command).pointer()) };
        return isDone ? Ok() : Err(IoError.PermissionDenied);
    }
    const file = loginFile(identifier) ?? return Err(IoError.NotFound);
    if (!isWanted) { return exists(&file) ? removeFile(&file) : Ok(); }
    createDirectories(directory(&file))?;
    const text = system() == System.MacOs ? agent(identifier, &program) : desktopEntry(name, &program);
    return writeAtomic(&file, text.bytes());
}

export function isAtLogin(identifier: str): bool {
    if (system() == System.Windows) { return unsafe { doom_gui_at_login(0, c(identifier).pointer(), c("").pointer()) }; }
    return loginFile(identifier).map((file) => readText(&file).isOk()) ?? false;
}

function loginFile(identifier: str): String | null {
    const home = environment("HOME")?;
    if (system() == System.MacOs) { return Some(`${home}/Library/LaunchAgents/${identifier}.plist`); }
    return Some(`${environment("XDG_CONFIG_HOME") ?? `${home}/.config`}/autostart/${identifier}.desktop`);
}

function agent(identifier: str, program: str): String {
    const plain = (text: str): String => text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;");
    return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>Label</key><string>${plain(identifier)}</string>
    <key>ProgramArguments</key><array><string>${plain(program)}</string></array>
    <key>RunAtLoad</key><true/>
    <key>ProcessType</key><string>Interactive</string>
</dict></plist>
`;
}

// Quoted as the desktop entry specification wants it, twice because the value is
// text itself.
export function desktopEntry(name: str, program: str): String {
    let quoted = String.new();
    for (const char of program.chars()) {
        if (char == '"' || char == '`' || char == '$' || char == '\\') { quoted.push("\\\\"); }
        if (char == '%' || char == '\\') { quoted.pushChar(char); }
        quoted.pushChar(char);
    }
    return `[Desktop Entry]\nType=Application\nName=${name.replace("\n", " ")}\nExec="${quoted}"\nTerminal=false\n`;
}

test "desktop entries" {
    assert(desktopEntry("A", "/opt/a b/$x%").contains("Exec=\"/opt/a b/\\\\$x%%\"\n"));
}
