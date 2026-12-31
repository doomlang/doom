// Installs and removes a program for the current user, without the rights of an
// administrator. The command `gui build` fills in settings.json and links the files
// of the program. Without them, this is the program that removes it.
//
//     /S         no windows, and do not start the program
//     /wait=ID   wait for the end of a process, and start the program afterwards
import { CString } from "std/c";
import { embedText } from "std/embed";
import { copyFile, exists, removeFile, removeTree, rename } from "std/fs";
import { FromJson, Json } from "std/json";
import { args, Command, environment, executablePath, exit, id, Stream } from "std/process";
import { printError } from "std/io";
import { sliceFrom } from "std/memory";
import { Duration, Instant, sleep } from "std/time";
import { extractZip } from "std/zip";

extern "C" {
    function setup_payload(length: *mut usize): *const u8;
    function setup_open(title: *const u8, text: *const u8): void;
    function setup_close(): void;
    function setup_message(kind: i32, title: *const u8, text: *const u8): bool;
    function setup_set(key: *const u8, name: *const u8, value: *const u8): bool;
    function setup_set_number(key: *const u8, name: *const u8, value: u32): bool;
    function setup_starts(key: *const u8, name: *const u8, start: *const u8): bool;
    function setup_remove_key(key: *const u8): void;
    function setup_remove_value(key: *const u8, name: *const u8): void;
    function setup_shortcut(file: *const u8, target: *const u8, directory: *const u8, identifier: *const u8): bool;
    function setup_refresh(): void;
    function setup_wait(process: u32, milliseconds: u32): void;
    function setup_needs_web_view(): bool;
    function setup_download(address: *const u8, path: *const u8): bool;
    function setup_delete_later(path: *const u8): void;
}

struct FileKind implements FromJson {
    name: String;
    extensions: Vector<String>;
    type: String;
}

struct Settings implements FromJson {
    name: String;
    package: String;
    identifier: String;
    version: String;
    publisher: String;
    homepage: String;
    schemes: Vector<String>;
    files: Vector<FileKind>;
    // In kilobytes
    size: u32;
}

const WEB_VIEW = "https://go.microsoft.com/fwlink/p/?LinkId=2124703";
const CLASSES = "Software\\Classes";

function c(text: str): CString { return CString.from(text) ?? CString.from("")!; }

struct Setup {
    settings: Settings;
    isSilent: bool;
    // The place of the program.
    root: String;

    function program(self: &Setup): String { return `${self.root}\\${self.settings.package}.exe`; }

    function shortcut(self: &Setup): String {
        let name = self.settings.name.clone();
        for (const sign of ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]) { name = name.replace(*sign, "-"); }
        return `${environment("APPDATA") ?? String.new()}\\Microsoft\\Windows\\Start Menu\\Programs\\${name}.lnk`;
    }

    function uninstallKey(self: &Setup): String {
        return `Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\${self.settings.identifier}`;
    }

    function fail(self: &Setup, problem: str): never {
        printError(&problem);
        unsafe {
            setup_close();
            if (!self.isSilent) { const _ = setup_message(1, c(&self.settings.name).pointer(), c(problem).pointer()); }
        }
        exit(1);
    }

    function set(self: &Setup, key: str, name: str, value: str): void {
        if (!unsafe { setup_set(c(key).pointer(), c(name).pointer(), c(value).pointer()) }) { self.fail("The registry of Windows cannot be changed."); }
    }

    // Remove the directory of the program, which needs its end.
    function clear(self: &Setup): void {
        const start = Instant.now();
        while (exists(&self.root)) {
            // Not a single file goes away while the program runs.
            const program = self.program();
            const isFree = !exists(&program) || rename(&program, &`${program}.old`).isOk() && removeFile(&`${program}.old`).isOk();
            if (isFree && removeTree(&self.root).isOk()) { return; }
            if (!isFree && exists(&`${program}.old`)) { const _ = rename(&`${program}.old`, &program); }
            if (start.elapsed() < Duration.fromSeconds(self.isSilent ? 30 : 3)) {
                sleep(Duration.fromMilliseconds(200));
                continue;
            }
            const text = `Close ${self.settings.name} and try again.`;
            if (self.isSilent) { printError(&text); }
            if (self.isSilent || !unsafe { setup_message(3, c(&self.settings.name).pointer(), c(&text).pointer()) }) { exit(1); }
        }
    }

    function install(self: &Setup, payload: []u8, wantsStart: bool): void {
        const name = &self.settings.name;
        if (!self.isSilent) { unsafe { setup_open(c(name).pointer(), c(&`Installing ${name}...`).pointer()); } }
        self.installWebView();
        const fresh = `${self.root}.new`;
        const _ = removeTree(&fresh);
        if (extractZip(payload, &fresh, 2 << 30) is Err(error)) { self.fail(&`The files cannot be written: ${error}.`); }
        self.clear();
        if (rename(&fresh, &self.root) is Err(error)) { self.fail(&`The files cannot be written: ${error}.`); }
        self.register();
        unsafe {
            setup_refresh();
            setup_close();
        }
        if (!wantsStart) { return; }
        let command = Command.new(&self.program());
        command.workingDirectory(&self.root);
        command.stdin(Stream.Discard);
        if (command.spawn() is Err(error)) { self.fail(&`${name} cannot be started: ${error}.`); }
    }

    // Windows 11 has it, and Windows 10 gets it with updates.
    private function installWebView(self: &Setup): void {
        if (!unsafe { setup_needs_web_view() }) { return; }
        const path = `${environment("TEMP") ?? ".".toString()}\\webview2-${id()}.exe`;
        const problem = "Microsoft Edge WebView2 is missing and cannot be installed. Check your connection to the internet and try again.";
        if (!unsafe { setup_download(c(WEB_VIEW).pointer(), c(&path).pointer()) }) { self.fail(problem); }
        let command = Command.new(&path);
        for (const word of ["/silent", "/install"]) { command.arg(*word); }
        const status = command.run();
        const _ = removeFile(&path);
        if (status != Ok(0)) { self.fail(problem); }
    }

    // Start menu, list of programs, addresses, and files.
    private function register(self: &Setup): void {
        const settings = &self.settings;
        const (program, key) = (self.program(), self.uninstallKey());
        const shortcut = unsafe {
            setup_shortcut(c(&self.shortcut()).pointer(), c(&program).pointer(), c(&self.root).pointer(), c(&settings.identifier).pointer())
        };
        if (!shortcut) { self.fail("The entry of the start menu cannot be written."); }
        for (const (name, value) of [
            ("DisplayName", settings.name.clone()), ("DisplayVersion", settings.version.clone()), ("Publisher", settings.publisher.clone()),
            ("DisplayIcon", program.clone()), ("InstallLocation", self.root.clone()), ("UninstallString", `"${self.root}\\uninstall.exe"`),
            ("QuietUninstallString", `"${self.root}\\uninstall.exe" /S`), ("URLInfoAbout", settings.homepage.clone()),
        ]) { if (!value.isEmpty()) { self.set(&key, *name, value); } }
        for (const (name, value) of [("EstimatedSize", settings.size), ("NoModify", 1), ("NoRepair", 1)]) {
            const _ = unsafe { setup_set_number(c(&key).pointer(), c(*name).pointer(), *value) };
        }
        const command = `"${program}" "%1"`;
        for (const scheme of &settings.schemes) {
            const class = `${CLASSES}\\${scheme}`;
            self.set(&class, "", &`URL:${settings.name}`);
            self.set(&class, "URL Protocol", "");
            self.set(&`${class}\\shell\\open\\command`, "", &command);
        }
        for (const file of &settings.files) {
            for (const extension of &file.extensions) {
                const class = `${settings.identifier}.${extension}`;
                self.set(&`${CLASSES}\\${class}`, "", &file.name);
                self.set(&`${CLASSES}\\${class}\\DefaultIcon`, "", &`${program},0`);
                self.set(&`${CLASSES}\\${class}\\shell\\open\\command`, "", &command);
                // The user chooses between programs that open the same files.
                self.set(&`${CLASSES}\\.${extension}\\OpenWithProgids`, &class, "");
            }
        }
    }

    function remove(self: &Setup): void {
        self.clear();
        const _ = removeFile(&self.shortcut());
        const settings = &self.settings;
        unsafe {
            for (const scheme of &settings.schemes) {
                // Another program can have taken it.
                const command = `${CLASSES}\\${scheme}\\shell\\open\\command`;
                if (setup_starts(c(&command).pointer(), c("").pointer(), c(&`"${self.root}\\`).pointer())) {
                    setup_remove_key(c(&`${CLASSES}\\${scheme}`).pointer());
                }
            }
            for (const file of &settings.files) {
                for (const extension of &file.extensions) {
                    const class = `${settings.identifier}.${extension}`;
                    setup_remove_key(c(&`${CLASSES}\\${class}`).pointer());
                    setup_remove_value(c(&`${CLASSES}\\.${extension}\\OpenWithProgids`).pointer(), c(&class).pointer());
                }
            }
            setup_remove_value(c("Software\\Microsoft\\Windows\\CurrentVersion\\Run").pointer(), c(&settings.identifier).pointer());
            setup_remove_key(c(&self.uninstallKey()).pointer());
            setup_refresh();
        }
    }
}

function main(): void {
    const words = args();
    const settings = Json.parse(embedText("../settings.json")).expect("settings").decode<Settings>().expect("settings");
    const base = environment("LOCALAPPDATA") ?? exit(1);
    const root = `${base}\\Programs\\${settings.package}`;
    const setup = Setup { settings: settings, isSilent: words.some((word) => word.toLowerAscii() == "/s"), root: root };
    const before = words.iterate().find((word) => word.startsWith("/wait=")).andThen((word) => word[6..].parseI32());
    if (before is Some(process)) { unsafe { setup_wait(process as u32, 60000); } }

    let length: usize = 0;
    const bytes = unsafe { setup_payload(&mut length) };
    if (length > 0) {
        setup.install(unsafe { sliceFrom(bytes, length) }, !setup.isSilent || before.isSome());
        return;
    }
    // Windows does not delete a program that runs, so a copy does the work.
    const own = executablePath().expect("the path of this program");
    const title = c(&setup.settings.name);
    if (!words.some((word) => word == "/copy")) {
        const question = `Remove ${setup.settings.name} from this computer?`;
        if (!setup.isSilent && !unsafe { setup_message(2, title.pointer(), c(&question).pointer()) }) { return; }
        const copy = `${environment("TEMP") ?? ".".toString()}\\uninstall-${setup.settings.package}-${id()}.exe`;
        if (copyFile(&own, &copy) is Err(error)) { setup.fail(&`The program cannot be removed: ${error}.`); }
        let command = Command.new(&copy);
        command.arg("/copy");
        command.arg(&`/wait=${id()}`);
        if (setup.isSilent) { command.arg("/S"); }
        command.stdin(Stream.Discard);
        if (command.spawn() is Err(error)) { setup.fail(&`The program cannot be removed: ${error}.`); }
        return;
    }
    setup.remove();
    if (!setup.isSilent) { const _ = unsafe { setup_message(0, title.pointer(), c(&`${setup.settings.name} was removed.`).pointer()) }; }
    unsafe { setup_delete_later(c(&own).pointer()); }
}
