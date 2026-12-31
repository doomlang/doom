// The program behind the windows.
import { Rc } from "std/box";
import { encode } from "std/hex";
import { FromJson, Json, ToJson } from "std/json";
import { secureBytes } from "std/random";
import { IoError, System, system } from "std/os";
import { Arc, Atomic } from "std/sync";
import { Thread } from "std/thread";
import { Watcher } from "std/watch";
import { Assets } from "./assets.dm";
import { BRIDGE } from "./bridge.dm";
import { developmentPages, resourceDirectory } from "./development.dm";
import { Directory, directoryOf, safeName, Settings } from "./directory.dm";
import { claim, givenItems, isAtLogin, setAtLogin, startAgain } from "./instance.dm";
import { Manifest } from "./manifest.dm";
import { Menu, readKey } from "./menu.dm";
import {
    c, doom_gui_allow, doom_gui_clipboard, doom_gui_icon, doom_gui_notify, doom_gui_open, doom_gui_path, doom_gui_run, doom_gui_secret,
    doom_gui_set_clipboard, doom_gui_shortcut, doom_gui_start, doom_gui_tray, Fact, fact, Order, order, setText, take, Text,
} from "./native.dm";
import { Outcome } from "./outcome.dm";
import { Screen, screens, storedPlace } from "./place.dm";
import { Slot } from "./slot.dm";
import { Action, answerScript, Handler, Mailbox, onEvent, Opened, openLink, Post, State } from "./state.dm";
import { Updater } from "./update.dm";
import { eventScript, Window, WindowEvent, WindowOptions } from "./window.dm";

export enum GuiError implements Display {
    // There is no screen, or `App.new` was not called on the main thread.
    NoScreen,
    // The system has no web view. On Linux, it comes with the package libwebkit2gtk,
    // and on Windows with the WebView2 Runtime.
    NoWebView,
    // A program has one `App`.
    AlreadyStarted,
    // The system did not create a window.
    NoWindow,

    function format(self: &GuiError, out: &mut String): void {
        out.push(match (self) {
            NoScreen => "there is no screen, or this is not the main thread",
            NoWebView => "the system has no web view, install libwebkit2gtk-4.1 on Linux or the WebView2 Runtime on Windows",
            AlreadyStarted => "the program already has an App",
            NoWindow => "the system did not create a window",
        });
    }
}

// The icon next to the clock, which is in the menu bar on macOS.
export struct Tray {
    // A PNG, with about 32 to 64 dots on each side.
    icon: []u8;
    tooltip: str = "";
    // On macOS, the icon is black and transparent and gets the color of the bar.
    isTemplate: bool = false;
    menu: Menu | null = null;
    // Runs for a click. Without it, a click opens the menu. Most desktops of Linux
    // always open the menu, so put everything there as well.
    onClick: Action | null = null;
}

// What pages may ask the user for.
export enum Permission { Camera = 1, Microphone = 2, Location = 4 }

const IS_STARTED = Atomic.new(false);

// The program. Create it on the main thread, open a window, and call `run`.
export struct App {
    private state: Rc<State>;
    private isOwner: bool;

    // The name appears in the title of windows and in the menu of macOS. The
    // identifier is like "com.example.notes". It never changes, because it names
    // the directories of the program and tells systems which one it is.
    function new(name: str, identifier: str = ""): Result<App, GuiError> {
        if (IS_STARTED.swap(true)) { return Err(GuiError.AlreadyStarted); }
        let random = [0 as u8; 32];
        secureBytes(&mut random).expect("random bytes");
        // Windows cannot use its own kind of address for pages.
        const origin = system() == System.Windows ? "https://app.localhost" : "app://localhost";
        const own = safeName(identifier.isEmpty() ? name : identifier);
        const state = Rc.new(State.new(name, &own, origin, encode(&random)));
        const context = state.get() as *const State as *mut void;
        const status = unsafe { doom_gui_start(c(name).pointer(), c(&own).pointer(), c(origin).pointer(), onEvent, context) };
        if (status != 0) {
            IS_STARTED.store(false);
            return Err(status == 1 ? GuiError.NoScreen : GuiError.NoWebView);
        }
        return Ok(App { state: state, isOwner: true });
    }

    // The program that the table `[gui]` of a doom.toml describes, with its name,
    // its identifier, and its version:
    //
    //     const app = App.fromPackage(embedText("../doom.toml")).expect("start");
    @caller
    function fromPackage(text: str): Result<App, GuiError> {
        const manifest = match (Manifest.parse(text)) { Ok(manifest) => manifest, Err(problem) => panic(problem) };
        const app = App.new(&manifest.gui.name, &manifest.gui.identifier)?;
        app.state.get().manifest.set(Some(manifest));
        return Ok(app);
    }

    // The version from doom.toml, or an empty text without `fromPackage`.
    function version(self: &App): String {
        return match (&*self.state.get().manifest.get()) { Some(manifest) => manifest.version.clone(), None => String.new() };
    }

    // Looks for new versions, with the settings of `[gui.updates]`. Needs
    // `fromPackage`.
    @caller
    function updater(self: &App): Updater {
        const manifest = self.state.get().manifest.get().clone() ?? panic("only programs from 'App.fromPackage' know their version");
        const settings = manifest.gui.updates.clone() ?? panic("doom.toml has no [gui.updates]");
        return Updater.new(&manifest.gui.identifier, &manifest.version, &settings);
    }

    // Where the pages come from.
    function setAssets(self: &App, assets: Assets): void { self.state.get().assets.set(Rc.new(assets)); }

    // Load pages from a server such as `http://localhost:5173`, while you work on
    // them with a tool that reloads them. Leave it out of the finished program.
    function useServer(self: &App, address: str): void {
        const uri = address.splitOnce("://").map((parts) => `${parts.0}://${parts.1[..parts.1.indexOf("/") ?? parts.1.length]}`);
        const origin = uri ?? address.toString();
        unsafe { doom_gui_allow(c(&origin).pointer()); }
        self.state.get().origins.get().push(origin.clone());
        self.state.get().server.set(Some(origin));
    }

    // While `gui dev` runs the program, load the pages from the development server or
    // from their files, which reloads them after a change. False in all other cases,
    // where the program has to use the pages that are part of it.
    //
    //     if (!app.useDevelopment()) { app.setAssets(Assets.files(&embedDirectory("../web"))); }
    function useDevelopment(self: &App): bool {
        const pages = developmentPages() ?? return false;
        if (pages.contains("://")) {
            self.useServer(&pages);
            return true;
        }
        self.setAssets(Assets.directory(&pages));
        const remote = self.remote();
        const _ = Thread.start(move () => {
            let watcher = Watcher.new(&pages);
            const _ = watcher.changes();
            while (true) {
                const _ = watcher.wait(null);
                remote.reload();
            }
        });
        return true;
    }

    // The directory with the resources from doom.toml.
    function resources(self: &App): String { return resourceDirectory(); }

    // What pages may load, as the header Content-Security-Policy. At first, they
    // can only use files of the program. An empty text allows everything.
    function setContentPolicy(self: &App, policy: str): void { self.state.get().policy.set(policy.toString()); }

    // Answer `doom.call(name, value)` of a page. The function gets the value, and
    // its result settles the promise: a value that implements `ToJson`, or a `Result`
    // whose error rejects it. It runs on the main thread, so windows do not
    // react until it returns. Use `handleInBackground` for work that takes longer.
    function handle<A extends FromJson, R extends Outcome>(self: &App, name: str, run: move (A) => R): void {
        self.setHandler(name, move (state, window, id, value) => {
            const result = call<A, R>(value, (input) => run(input));
            setText(window, Text.Script, &answerScript(id, result));
        });
    }

    // Like `handle`, but each call has a thread of its own.
    function handleInBackground<A extends FromJson, R extends Outcome>(
        self: &App, name: str, run: (move (A) => R) & ThreadSafe,
    ): void {
        const shared = Arc.new(run);
        const mailbox = self.state.get().mailbox.share();
        self.setHandler(name, move (state, window, id, value) => {
            const own = shared.share();
            const answers = mailbox.share();
            const text = value.toString();
            const started = Thread.start(move () => {
                const input = Json.parse(&text).expect("a value");
                const result = call<A, R>(&input, (input) => (own.get())(input));
                answers.get().send(Post.Answer(window, answerScript(id, result)));
            });
            if (started is Err(error)) { setText(window, Text.Script, &answerScript(id, Err(`${error}`))); }
        });
    }

    // Handlers that work with the same value, which they get first.
    //
    //     const files = app.with(Rc.new(Files.new()));
    //     files.handle("open", (files, path: String) => files.open(&path));
    //     files.handle("close", (files, _: Json) => files.close());
    function with<T>(self: &App, value: Rc<T>): Handlers<T> { return Handlers { state: self.state.share(), value: value }; }

    // Like `handle`, with the window of the page and the value as it came.
    function handleRaw(self: &App, name: str, run: move (&Window, &Json) => Json): void {
        const state = self.state.share();
        self.setHandler(name, move (_, id, number, value) => {
            const window = Window.from(state.share(), id);
            setText(id, Text.Script, &answerScript(number, Ok(run(&window, value))));
        });
    }

    // Another handle of the program for functions that need it. The program ends
    // with the one that `new` returned.
    function share(self: &App): App { return App { state: self.state.share(), isOwner: false }; }

    private function setHandler(self: &App, name: str, handler: Handler): void { self.state.get().setHandler(name, handler); }

    function open(self: &App, options: WindowOptions = WindowOptions {}): Result<Window, GuiError> {
        const state = self.state.get();
        const id = state.nextNumber();
        const last = options.remember.isEmpty() ? null : storedPlace(&state.identifier, options.remember);
        // A window that moves before it appears does not jump.
        const isMoved = last.isSome() || options.isMaximized || options.isFullscreen;
        const flags = [
            options.isResizable, options.isFrameless, options.isHidden || isMoved, options.hasInspector, options.isOnTop, options.isTransparent,
            options.hasMaterial, options.hasOverlayTitle,
        ];
        let bits: u32 = 0;
        for (const i of 0..flags.length) { if (flags[i]) { bits |= 1 << i as u32; } }
        let origins = String.new();
        state.origins.get().toJson().format(&mut origins);
        const script = `${BRIDGE}("${state.token}", ${origins});`;
        const title = options.title.isEmpty() ? state.name.asStr() : options.title;
        const _ = state.windows.get().set(id, Rc.new(Opened {
            isLoaded: Slot.new(false), waiting: Slot.new(Vector.new()), close: Slot.new<Rc<move () => bool> | null>(null),
            listen: Slot.new<Rc<move (WindowEvent) => void> | null>(null), remember: options.remember.toString(), place: Slot.new(last.clone()),
        }));
        const (width, height) = match (&last) { Some(place) => (place.width, place.height), None => (options.width, options.height) };
        if (!unsafe { doom_gui_open(id, c(title).pointer(), width, height, bits, c(&script).pointer()) }) {
            const _ = state.windows.get().remove(id);
            return Err(GuiError.NoWindow);
        }
        const window = Window.from(self.state.share(), id);
        if (options.minWidth > 0 || options.minHeight > 0) { window.setMinimumSize(options.minWidth, options.minHeight); }
        if (!options.background.isEmpty()) { window.setBackground(options.background); }
        if (options.parent is Some(parent)) { window.setParent(parent); }
        if (last is Some(place)) { window.setPosition(place.x, place.y); }
        if (options.isMaximized || last.map((place) => place.isMaximized) == Some(true)) { window.maximize(); }
        if (isMoved && !options.isHidden) { window.show(); }
        if (options.isFullscreen) { window.setFullscreen(true); }
        window.load(options.path);
        return Ok(window);
    }

    // Put menus into the bar at the top of the screen on macOS, and into every
    // window on other systems. Set them again to change them. macOS adds those for
    // the program, for editing, and for windows.
    function setMenus(self: &App, menus: Vector<Menu>): void { self.state.get().setMenu(0, menus); }

    // Show an icon next to the clock, or change it. False when the system has no
    // place for it, or the picture is no PNG. A program that should go on without
    // windows also needs `setStaysOpen`.
    function setTray(self: &App, tray: Tray): bool {
        const state = self.state.get();
        state.setMenu(2, tray.menu.map((menu) => Vector.of([menu])) ?? Vector.new());
        const hears = tray.onClick.isSome();
        state.trayClick.set(tray.onClick.map((run) => Rc.new(run)));
        return unsafe { doom_gui_tray(tray.icon.pointer, tray.icon.length, c(tray.tooltip).pointer(), tray.isTemplate, hears) };
    }

    function removeTray(self: &App): void {
        const _ = unsafe { doom_gui_tray("".pointer, 0, c("").pointer(), false, false) };
    }

    // Show a message of the system, and run a function when it is clicked. The user
    // decides whether they appear. False when the system has none.
    function notify(self: &App, title: str, text: str, onClick: Action | null = null): bool {
        const number = unsafe { doom_gui_notify(c(title).pointer(), c(text).pointer()) };
        if (number != 0 && onClick is Some(run)) { const _ = self.state.get().notified.get().set(number, Rc.new(run)); }
        return number != 0;
    }

    // Run a function for a key such as "Main+Shift+Space", whichever program has the
    // focus. False when another program has it, and on Wayland.
    @caller
    function addShortcut(self: &App, key: str, run: Action): bool {
        const (code, modifiers) = readKey(key).filter((found) => found.0 != 0) ?? panic(`'${key}' is no key, write it like "Main+Shift+Space"`);
        self.removeShortcut(key);
        const number = self.state.get().nextNumber();
        if (!unsafe { doom_gui_shortcut(number, code, modifiers) }) { return false; }
        const _ = self.state.get().shortcuts.get().set(number, (key.toString(), Rc.new(run)));
        return true;
    }

    function removeShortcut(self: &App, key: str): void {
        const shortcuts = self.state.get().shortcuts.get();
        const number = shortcuts.iterate().find((entry) => entry.1.0 == key).map((entry) => *entry.0) ?? return;
        const _ = shortcuts.remove(&number);
        const _ = unsafe { doom_gui_shortcut(number, 0, 0) };
    }

    // The icon of windows and in the dock while the program runs, as a PNG. The one
    // of the program itself comes with its installer.
    function setIcon(self: &App, png: []u8): void { unsafe { doom_gui_icon(png.pointer, png.length); } }

    // A number on the icon of the program, or 0 for none. Not on Linux.
    function setBadge(self: &App, count: i32): void { order(0, Order.Badge, count as i64); }

    // Whether the program is in the dock of macOS. One that only has an icon in the
    // menu bar is not.
    function setShowsInDock(self: &App, isShown: bool): void { order(0, Order.ShowInDock, isShown ? 1 : 0); }

    // Keep the screen on, for example for a video or a long export.
    function setKeepsAwake(self: &App, isAwake: bool): void { order(0, Order.KeepAwake, isAwake ? 1 : 0); }

    // Let pages use the camera, the microphone, or the location. The system asks the
    // user as well.
    function permit(self: &App, permissions: []Permission): void {
        let bits: i64 = 0;
        for (const permission of permissions) { bits |= *permission as i32 as i64; }
        order(0, Order.Permit, bits);
    }

    // Whether the system prefers dark windows. Pages have the media query
    // `prefers-color-scheme` for that.
    function isDark(self: &App): bool { return fact(0, Fact.IsDark) != 0; }

    function onThemeChange(self: &App, listen: move (bool) => void): void { self.state.get().themer.set(Some(Rc.new(listen))); }

    function screens(self: &App): Vector<Screen> { return screens(); }

    // Hear of files and addresses that somebody opens with the program: those it was
    // started with, and later ones. See `isFirst` for the systems that start the
    // program again for them.
    function onOpen(self: &App, open: move (String) => void): void {
        const state = self.state.get();
        if (system() != System.MacOs) { for (const item of givenItems().intoIterator()) { state.arrived.get().push(item); } }
        state.setOpener(open);
    }

    // For programs that run only once. False when another one with the same
    // identifier is running, which then comes to the front, and hears of the files
    // and addresses in `onOpen`. End the program in this case.
    function isFirst(self: &App): bool {
        const mailbox = self.state.get().mailbox.share();
        return claim(&self.state.get().identifier, move (items) => mailbox.get().send(Post.Arrived(items)));
    }

    // End the program and start it again, for example after an update.
    function restart(self: &App): Result<void, IoError> {
        startAgain(&self.state.get().program)?;
        self.quit();
        return Ok();
    }

    // Start the program when the user logs in.
    function setStartsAtLogin(self: &App, isWanted: bool): Result<void, IoError> {
        return setAtLogin(&self.state.get().identifier, &self.state.get().name, isWanted);
    }

    function startsAtLogin(self: &App): bool { return isAtLogin(&self.state.get().identifier); }

    // A directory for files of this program. It exists afterwards.
    function directory(self: &App, kind: Directory): Result<String, IoError> { return directoryOf(kind, &self.state.get().identifier); }

    // Values that stay, in the file settings.json of the directory `Config`.
    function settings(self: &App): Result<Settings, IoError> {
        return self.directory(Directory.Config).map((path) => Settings.load(&`${path}/settings.json`));
    }

    // Passwords and keys, which the system keeps encrypted: in the keychain of
    // macOS, the credentials of Windows, and the secret service of Linux.
    function secret(self: &App, name: str): String | null { return self.keep(1, name, ""); }

    // False when the system refuses, or has no such place.
    function setSecret(self: &App, name: str, value: str): bool { return self.keep(2, name, value).isSome(); }

    function removeSecret(self: &App, name: str): bool { return self.keep(3, name, "").isSome(); }

    private function keep(self: &App, kind: i32, name: str, value: str): String | null {
        const service = c(&self.state.get().identifier);
        return unsafe { take(doom_gui_secret(kind, service.pointer(), c(name).pointer(), c(value).pointer())) };
    }

    // Open a file or directory with the program that the user has for it. Do not
    // pass on what a page asks for, because this also starts programs.
    function openPath(self: &App, path: str): bool { return unsafe { doom_gui_path(1, c(path).pointer()) }; }

    // Show a file in the file manager.
    function revealPath(self: &App, path: str): bool { return unsafe { doom_gui_path(2, c(path).pointer()) }; }

    // Move a file or directory to the trash.
    function trashPath(self: &App, path: str): bool { return unsafe { doom_gui_path(3, c(path).pointer()) }; }

    // Show the windows and handle their events. Returns when the last one is
    // closed, or after `quit`.
    function run(self: &App): void {
        const state = self.state.get();
        if (state.windows.get().isEmpty() && !*state.staysOpen.get()) { return; }
        state.isRunning.set(true);
        unsafe { doom_gui_run(); }
        state.isRunning.set(false);
    }

    // Keep running without windows, until `quit`.
    function setStaysOpen(self: &App, staysOpen: bool): void { self.state.get().staysOpen.set(staysOpen); }

    // Ask all windows to close, and end `run` if they do.
    function quit(self: &App): void { self.remote().quit(); }

    // End `run` without asking the windows, for programs that stay open without
    // one, or that only hide them.
    function stop(self: &App): void { self.remote().stop(); }

    // Tell the pages of all windows about an event.
    function emit<T extends ToJson>(self: &App, name: str, value: &T): void { self.state.get().emitAll(&eventScript(name, value)); }

    // A handle for other threads.
    function remote(self: &App): Remote { return Remote { mailbox: self.state.get().mailbox.share() }; }

    // Text in the clipboard, or null when it holds something else.
    function clipboard(self: &App): String | null {
        return unsafe { take(doom_gui_clipboard()) };
    }

    function setClipboard(self: &App, text: str): void { unsafe { doom_gui_set_clipboard(c(text).pointer()); } }

    // Open a web or mail address in the program that the user has for it. Links in
    // pages that lead out of the program do so on their own.
    function openLink(self: &App, address: str): bool { return openLink(address); }

    function drop(self: &mut App): void {
        if (!self.isOwner) { return; }
        const state = self.state.get();
        *state.mailbox.get().isOpen.lock().getMut() = false;
        for (const id of state.windows.get().keys().cloned().collect()) { order(id, Order.Destroy); }
        // Functions of the program can hold windows, which hold this state.
        state.clear();
    }
}

// What `App.with` returns.
export struct Handlers<T> {
    private state: Rc<State>;
    private value: Rc<T>;

    function handle<A extends FromJson, R extends Outcome>(self: &Handlers<T>, name: str, run: move (&T, A) => R): void {
        const value = self.value.share();
        self.state.get().setHandler(name, move (state, window, id, input) => {
            const result = call<A, R>(input, (input) => run(value.get(), input));
            setText(window, Text.Script, &answerScript(id, result));
        });
    }
}

// Decode the value of a call and run its handler.
function call<A extends FromJson, R extends Outcome>(value: &Json, run: (A) => R): Result<Json, String> {
    return run(value.decode<A>()?).outcome();
}

// Talks to the program from any thread.
export struct Remote {
    private mailbox: Arc<Mailbox>;

    function share(self: &Remote): Remote { return Remote { mailbox: self.mailbox.share() }; }

    // Tell the pages of all windows about an event, such as the progress of work.
    function emit<T extends ToJson>(self: &Remote, name: str, value: &T): void { self.mailbox.get().send(Post.Emit(eventScript(name, value))); }

    // Run a function on the main thread.
    function run(self: &Remote, work: (move () => void) & ThreadSafe): void { self.mailbox.get().send(Post.Run(work)); }

    // Show a message of the system.
    function notify(self: &Remote, title: str, text: str): void {
        self.mailbox.get().send(Post.Notify(title.toString(), text.toString()));
    }

    // Load the pages of all windows again.
    function reload(self: &Remote): void { self.mailbox.get().send(Post.Reload); }

    // End the program and start it again, for example after an update.
    function restart(self: &Remote): void { self.mailbox.get().send(Post.Restart); }

    function quit(self: &Remote): void { self.mailbox.get().send(Post.Quit); }

    function stop(self: &Remote): void { self.mailbox.get().send(Post.Stop); }
}
