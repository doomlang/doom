// The program behind the windows: handlers, events, and the main loop.
import { Rc } from "std/box";
import { cBytes, fromC } from "std/c";
import { Deque } from "std/deque";
import { encode } from "std/hex";
import { FromJson, Json, ToJson, writeJsonText } from "std/json";
import { replace } from "std/memory";
import { secureBytes } from "std/random";
import { System, system } from "std/os";
import { Arc, Atomic, Mutex } from "std/sync";
import { Thread } from "std/thread";
import { decodeComponent } from "std/uri";
import { Assets } from "./assets.dm";
import { BRIDGE } from "./bridge.dm";
import { Outcome } from "./outcome.dm";
import { Slot } from "./slot.dm";
import { Menu } from "./menu.dm";
import {
    c, doom_gui_allow, doom_gui_clipboard, doom_gui_fact, doom_gui_free, doom_gui_menu, doom_gui_open, doom_gui_open_link, doom_gui_respond, doom_gui_run,
    doom_gui_set_clipboard, doom_gui_start, doom_gui_stop, doom_gui_wake, Event, Fact, Order, order, setText, Text,
} from "./native.dm";
import { eventScript, Window, WindowEvent, WindowOptions } from "./window.dm";

const POLICY = "default-src 'self' 'unsafe-inline' data: blob:";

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

// Answers a call: window, number of the call, and the value.
type Handler = move (&State, i64, i64, &Json) => void;

struct Opened {
    isLoaded: Slot<bool>;
    // Scripts that wait for the page.
    waiting: Slot<Vector<String>>;
    close: Slot<Rc<move () => bool> | null>;
    listen: Slot<Rc<move (WindowEvent) => void> | null>;
}

// Something from the system that a function of the program has to handle.
enum Task { Message(window: i64, text: String), Close(window: i64), Choose(item: i64), Tell(window: i64, event: WindowEvent), Closed(listen: Rc<move (WindowEvent) => void>), Quit }

// What other threads want from the main thread.
enum Post {
    Answer(window: i64, script: String),
    Emit(script: String),
    Run(run: (move () => void) & ThreadSafe),
    Quit,
}

struct Mailbox {
    posts: Mutex<Vector<Post>>;
    isOpen: Mutex<bool>;

    function send(self: &Mailbox, post: Post): void {
        const isOpen = self.isOpen.lock();
        if (!*isOpen.get()) { return; }
        self.posts.lock().getMut().push(post);
        unsafe { doom_gui_wake(); }
    }
}

export struct State {
    private name: String;
    private origin: String;
    private token: String;
    private origins: Slot<Vector<String>>;
    private server: Slot<String | null>;
    private assets: Slot<Rc<Assets>>;
    private policy: Slot<String>;
    private handlers: Slot<Map<String, Rc<Handler>>>;
    private windows: Slot<Map<i64, Rc<Opened>>>;
    private choices: Slot<Vector<Rc<move () => void>>>;
    private lastWindow: Slot<i64>;
    private staysOpen: Slot<bool>;
    // One function of the program runs at a time, also while a dialog is open.
    private tasks: Slot<Deque<Task>>;
    private isBusy: Slot<bool>;
    private isRunning: Slot<bool>;
    private mailbox: Arc<Mailbox>;

    function hasWindow(self: &State, id: i64): bool { return self.windows.get().has(id); }

    private function opened(self: &State, id: i64): Rc<Opened> | null {
        return self.windows.get().get(id).map((window) => window.share());
    }

    function setCloser(self: &State, id: i64, decide: move () => bool): void {
        if (self.opened(id) is Some(window)) { window.get().close.set(Some(Rc.new(decide))); }
    }

    function setListener(self: &State, id: i64, listen: move (WindowEvent) => void): void {
        if (self.opened(id) is Some(window)) { window.get().listen.set(Some(Rc.new(listen))); }
    }

    function setHandler(self: &State, name: str, handler: Handler): void {
        const _ = self.handlers.get().set(name.toString(), Rc.new(handler));
    }

    function addressOf(self: &State, path: str): String {
        if (path.contains("://")) { return path.toString(); }
        const base = self.server.get().clone() ?? self.origin.clone();
        return `${base}${path.startsWith("/") ? "" : "/"}${path}`;
    }

    function emit(self: &State, id: i64, script: String): void {
        const window = self.opened(id) ?? return;
        if (*window.get().isLoaded.get()) { setText(id, Text.Script, &script); } else { window.get().waiting.get().push(script); }
    }

    private function emitAll(self: &State, script: str): void {
        for (const id of self.windows.get().keys().cloned().collect()) { self.emit(id, script.toString()); }
    }

    // Take events of the system. Only what needs no function of the program happens
    // at once.
    private function receive(self: &State, kind: i32, window: i64, a: i64, b: i64, text: *const u8): void {
        const content = (): String => String.fromUtf8Lossy(unsafe { cBytes(text) });
        if (kind == Event.Request as i32) { return self.respond(a, &content()); }
        if (kind == Event.Link as i32) {
            const _ = openLink(&content());
            return;
        }
        if (kind == Event.Closed as i32) { self.forget(window); }
        if (kind == Event.Loaded as i32) { self.flush(window); }
        if (kind == Event.Wake as i32) { self.readMail(); }
        const task = match (kind) {
            1 => Some(Task.Message(window, content())),
            3 => Some(Task.Close(window)),
            5 => Some(Task.Tell(window, WindowEvent.Resized(a as i32, b as i32))),
            6 => Some(Task.Tell(window, a == 1 ? WindowEvent.Focused : WindowEvent.Blurred)),
            7 => Some(Task.Tell(window, WindowEvent.Loaded)),
            9 => Some(Task.Choose(a)),
            11 => Some(Task.Quit),
            12 => Some(Task.Tell(window, WindowEvent.Failed(content()))),
            _ => null,
        };
        if (task is Some(next)) { self.later(next); }
        self.work();
    }

    private function later(self: &State, task: Task): void { self.tasks.get().pushBack(task); }

    // Do what waits, unless a function of the program is still running.
    private function work(self: &State): void {
        if (self.isBusy.swap(true)) { return; }
        while (self.tasks.get().popFront() is Some(task)) {
            match (task) {
                Message(window, text) => self.answer(window, &text),
                Close(window) => self.askToClose(window),
                Choose(item) => {
                    const run = self.choices.get().get(item as usize).map((run) => run.share());
                    if (run is Some(found)) { (found.get())(); }
                },
                Tell(window, event) => {
                    const listen = self.opened(window).andThen((window) => shareOf(&window.get().listen));
                    if (listen is Some(found)) { (found.get())(event); }
                },
                Closed(listen) => (listen.get())(WindowEvent.Closed),
                Quit => self.quit(),
            }
        }
        self.isBusy.set(false);
    }

    private function askToClose(self: &State, id: i64): void {
        const window = self.opened(id) ?? return;
        const decide = shareOf(&window.get().close);
        if (decide is Some(found) && !(found.get())()) { return; }
        order(id, Order.Destroy);
    }

    // Close every window that agrees.
    private function quit(self: &State): void {
        for (const id of self.windows.get().keys().cloned().collect()) { self.askToClose(id); }
        if (self.windows.get().isEmpty()) { self.stop(); }
    }

    function stop(self: &State): void { if (self.isRunning.swap(false)) { unsafe { doom_gui_stop(); } } }

    private function forget(self: &State, id: i64): void {
        const window = self.windows.get().remove(id) ?? return;
        const listen = window.get().listen.swap(null);
        if (listen is Some(found)) { self.later(Task.Closed(found)); }
        if (!*self.staysOpen.get() && self.windows.get().isEmpty()) { self.stop(); }
    }

    private function flush(self: &State, id: i64): void {
        const window = self.opened(id) ?? return;
        window.get().isLoaded.set(true);
        for (const script of window.get().waiting.swap(Vector.new())) { setText(id, Text.Script, &script); }
    }

    private function readMail(self: &State): void {
        const posts = self.mailbox.get().posts.with((posts) => replace(posts, Vector.new()));
        for (const post of posts.intoIterator()) {
            match (post) {
                Answer(window, script) => { if (self.hasWindow(window)) { setText(window, Text.Script, &script); } },
                Emit(script) => self.emitAll(&script),
                Run(run) => run(),
                Quit => self.later(Task.Quit),
            }
        }
    }

    private function respond(self: &State, request: i64, address: str): void {
        const inside = address.stripPrefix(&self.origin) ?? "";
        const path = inside[..inside.indexOf("?") ?? inside.length];
        const plain = decodeComponent(path[..path.indexOf("#") ?? path.length]) ?? String.new();
        const assets = self.assets.get().share();
        const asset = assets.get().find(&plain);
        const policy = asset.contentType.startsWith("text/html") ? self.policy.get().clone() : String.new();
        unsafe {
            doom_gui_respond(
                request, asset.status, c(&asset.contentType).pointer(), c(&policy).pointer(), asset.bytes.asSlice().pointer, asset.bytes.length,
            );
        }
    }

    // Answer a call of a page, which is an array of a number, a name, and a value.
    private function answer(self: &State, window: i64, text: str): void {
        const content = text.stripPrefix(&self.token) ?? return;
        const message = Json.parse(content).ok() ?? return;
        const parts = message.asArray();
        if (parts.length != 3) { return; }
        const id = parts[0].asInt() ?? return;
        const name = parts[1].asText() ?? return;
        if (id == 0) { return self.command(window, name, &parts[2]); }
        const handler = self.handlers.get().get(name).map((handler) => handler.share());
        if (handler is Some(found)) {
            (found.get())(self, window, id, &parts[2]);
        } else {
            setText(window, Text.Script, &answerScript(id, Err(`the program has no handler '${name}'`)));
        }
    }

    // What pages can do with their own window.
    private function command(self: &State, id: i64, name: str, value: &Json): void {
        const isMaximized = unsafe { doom_gui_fact(id, Fact.IsMaximized as i32) } != 0;
        match (name) {
            "window.close" => self.askToClose(id),
            "window.minimize" => order(id, Order.Minimize),
            "window.maximize" => order(id, Order.Maximize),
            "window.restore" => order(id, Order.Restore),
            "window.toggleMaximize" => order(id, isMaximized ? Order.Restore : Order.Maximize),
            "window.fullscreen" => order(id, Order.Fullscreen, value.asBool() == Some(false) ? 0 : 1),
            "window.setTitle" => setText(id, Text.Title, value.asText() ?? ""),
            "window.drag" => order(id, Order.Drag),
            _ => {},
        }
    }
}

function shareOf<T>(slot: &Slot<Rc<T> | null>): Rc<T> | null {
    return match (&*slot.get()) {
        Some(run) => Some(run.share()),
        None => null,
    };
}

// The script that settles the promise of a call.
function answerScript(id: i64, result: Result<Json, String>): String {
    let script = `window.doom && doom.$answer(${id}, ${result.isOk()}, `;
    match (result) {
        Ok(value) => value.format(&mut script),
        Err(message) => writeJsonText(&message, &mut script),
    }
    script.push(")");
    return script;
}

extern "C" function onEvent(context: *mut void, kind: i32, window: i64, a: i64, b: i64, text: *const u8): void {
    unsafe { (&*(context as *const State)).receive(kind, window, a, b, text); }
}

// Open an address in the browser or mail program of the user. Other kinds of
// addresses could start programs, so they are refused.
function openLink(address: str): bool {
    const isFine = ["https://", "http://", "mailto:"].some((start) => address.toLowerAscii().startsWith(*start));
    return isFine && unsafe { doom_gui_open_link(c(address).pointer()) };
}

const IS_STARTED = Atomic.new(false);

// The program. Create it on the main thread, open a window, and call `run`.
export struct App {
    private state: Rc<State>;

    // The name appears in the title of windows and in the menu of macOS.
    function new(name: str): Result<App, GuiError> {
        if (IS_STARTED.swap(true)) { return Err(GuiError.AlreadyStarted); }
        let random = [0 as u8; 32];
        secureBytes(&mut random).expect("random bytes");
        // Windows cannot use its own kind of address for pages.
        const origin = system() == System.Windows ? "https://app.localhost" : "app://localhost";
        const state = Rc.new(State {
            name: name.toString(), origin: origin.toString(), token: encode(&random), origins: Slot.new(Vector.of([origin.toString()])),
            server: Slot.new<String | null>(null), assets: Slot.new(Rc.new(Assets.Files(Map.new()))), policy: Slot.new(POLICY.toString()),
            handlers: Slot.new(Map.new()), windows: Slot.new(Map.new()), choices: Slot.new(Vector.new()), lastWindow: Slot.new(0),
            staysOpen: Slot.new(false), tasks: Slot.new(Deque.new()), isBusy: Slot.new(false), isRunning: Slot.new(false),
            mailbox: Arc.new(Mailbox { posts: Mutex.new(Vector.new()), isOpen: Mutex.new(true) }),
        });
        const status = unsafe { doom_gui_start(c(name).pointer(), c(origin).pointer(), onEvent, state.get() as *const State as *mut void) };
        if (status != 0) {
            IS_STARTED.store(false);
            return Err(status == 1 ? GuiError.NoScreen : GuiError.NoWebView);
        }
        return Ok(App { state: state });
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

    private function setHandler(self: &App, name: str, handler: Handler): void { self.state.get().setHandler(name, handler); }

    function open(self: &App, options: WindowOptions = WindowOptions {}): Result<Window, GuiError> {
        const state = self.state.get();
        const id = *state.lastWindow.get() + 1;
        state.lastWindow.set(id);
        const flags = [options.isResizable, options.isFrameless, options.isHidden, options.hasInspector, options.isOnTop];
        let bits: u32 = 0;
        for (const i of 0..flags.length) { if (flags[i]) { bits |= 1 << i as u32; } }
        let origins = String.new();
        state.origins.get().toJson().format(&mut origins);
        const script = `${BRIDGE}("${state.token}", ${origins});`;
        const title = options.title.isEmpty() ? state.name.asStr() : options.title;
        const _ = state.windows.get().set(id, Rc.new(Opened {
            isLoaded: Slot.new(false), waiting: Slot.new(Vector.new()), close: Slot.new<Rc<move () => bool> | null>(null),
            listen: Slot.new<Rc<move (WindowEvent) => void> | null>(null),
        }));
        if (!unsafe { doom_gui_open(id, c(title).pointer(), options.width, options.height, bits, c(&script).pointer()) }) {
            const _ = state.windows.get().remove(id);
            return Err(GuiError.NoWindow);
        }
        const window = Window.from(self.state.share(), id);
        if (options.minWidth > 0 || options.minHeight > 0) { window.setMinimumSize(options.minWidth, options.minHeight); }
        window.load(options.path);
        return Ok(window);
    }

    // Put menus into the bar at the top of the screen on macOS, and into every
    // window opened later on other systems. macOS adds those for the program,
    // for editing, and for windows.
    function setMenus(self: &App, menus: Vector<Menu>): void {
        let choices = Vector<Rc<move () => void>>.new();
        const add = (kind: i32, title: str, id: i32, key: i32, modifiers: i32): void => {
            unsafe { doom_gui_menu(kind, c(title).pointer(), id, key, modifiers); }
        };
        add(0, "", 0, 0, 0);
        for (const menu of menus.intoIterator()) {
            add(1, &menu.title, 0, 0, 0);
            for (const entry of menu.entries.intoIterator()) {
                match (entry.run) {
                    Some(run) => {
                        add(2, &entry.title, choices.length as i32, entry.key, entry.modifiers);
                        choices.push(Rc.new(run));
                    },
                    None => add(3, "", 0, 0, 0),
                }
            }
        }
        add(4, "", 0, 0, 0);
        self.state.get().choices.set(choices);
    }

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

    // Tell the pages of all windows about an event.
    function emit<T extends ToJson>(self: &App, name: str, value: &T): void { self.state.get().emitAll(&eventScript(name, value)); }

    // A handle for other threads.
    function remote(self: &App): Remote { return Remote { mailbox: self.state.get().mailbox.share() }; }

    // Text in the clipboard, or null when it holds something else.
    function clipboard(self: &App): String | null {
        return unsafe {
            const found = doom_gui_clipboard();
            if (found == null) { return null; }
            const text = fromC(found);
            doom_gui_free(found);
            text
        };
    }

    function setClipboard(self: &App, text: str): void { unsafe { doom_gui_set_clipboard(c(text).pointer()); } }

    // Open a web or mail address in the program that the user has for it. Links in
    // pages that lead out of the program do so on their own.
    function openLink(self: &App, address: str): bool { return openLink(address); }

    function drop(self: &mut App): void {
        const state = self.state.get();
        *state.mailbox.get().isOpen.lock().getMut() = false;
        for (const id of state.windows.get().keys().cloned().collect()) { order(id, Order.Destroy); }
        // Functions of the program can hold windows, which hold this state.
        state.handlers.set(Map.new());
        state.choices.set(Vector.new());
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

    function quit(self: &Remote): void { self.mailbox.get().send(Post.Quit); }
}
