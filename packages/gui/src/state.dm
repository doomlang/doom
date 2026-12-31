// The program behind the windows: handlers, events, and the main loop.
import { Rc } from "std/box";
import { cBytes } from "std/c";
import { Deque } from "std/deque";
import { Json, writeJsonText } from "std/json";
import { replace } from "std/memory";
import { Arc, Mutex } from "std/sync";
import { decodeComponent } from "std/uri";
import { answerTo, Assets } from "./assets.dm";
import { Menu } from "./menu.dm";
import {
    c, doom_gui_menu, doom_gui_notify, doom_gui_open_link, doom_gui_respond, doom_gui_stop, doom_gui_wake, Event, Fact, fact, Order, order, setText, Text,
} from "./native.dm";
import { Place, storePlace } from "./place.dm";
import { Slot } from "./slot.dm";
import { WindowEvent } from "./window.dm";

export const POLICY = "default-src 'self' 'unsafe-inline' data: blob:";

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
export type Handler = move (&State, i64, i64, &Json) => void;

export struct Opened {
    isLoaded: Slot<bool>;
    // Scripts that wait for the page.
    waiting: Slot<Vector<String>>;
    close: Slot<Rc<move () => bool> | null>;
    listen: Slot<Rc<move (WindowEvent) => void> | null>;
    // Under this name, the program finds the place of the window again.
    remember: String;
    place: Slot<Place | null>;
}

// A function of the program without a value.
export type Action = move () => void;

// Something from the system that a function of the program has to handle.
enum Task {
    Message(window: i64, text: String), Close(window: i64), Run(run: Rc<Action>), Tell(window: i64, event: WindowEvent),
    Closed(listen: Rc<move (WindowEvent) => void>), Saved(done: Rc<move (Result<void, String>) => void>, result: Result<void, String>),
    Opened(item: String), Theme(isDark: bool), Quit,
}

// What other threads want from the main thread.
export enum Post {
    Answer(window: i64, script: String),
    Emit(script: String),
    // What a second start of the program was asked to open.
    Arrived(items: Vector<String>),
    Run(run: (move () => void) & ThreadSafe),
    Notify(title: String, text: String),
    Quit,
    Stop,
}

export struct Mailbox {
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
    name: String;
    identifier: String;
    origin: String;
    token: String;
    origins: Slot<Vector<String>>;
    server: Slot<String | null>;
    assets: Slot<Rc<Assets>>;
    policy: Slot<String>;
    handlers: Slot<Map<String, Rc<Handler>>>;
    windows: Slot<Map<i64, Rc<Opened>>>;
    // The entries of the bar, of the menu that is open, and of the icon.
    choices: Vector<Slot<Vector<Rc<Action>>>>;
    notified: Slot<Map<i64, Rc<Action>>>;
    // With the keys that the program wrote.
    shortcuts: Slot<Map<i64, (String, Rc<Action>)>>;
    saved: Slot<Map<i64, Rc<move (Result<void, String>) => void>>>;
    trayClick: Slot<Rc<Action> | null>;
    opener: Slot<Rc<move (String) => void> | null>;
    // What was opened before the program listened.
    arrived: Slot<Vector<String>>;
    themer: Slot<Rc<move (bool) => void> | null>;
    lastNumber: Slot<i64>;
    staysOpen: Slot<bool>;
    // One function of the program runs at a time, also while a dialog is open.
    private tasks: Slot<Deque<Task>>;
    private isBusy: Slot<bool>;
    isRunning: Slot<bool>;
    mailbox: Arc<Mailbox>;

    function new(name: str, identifier: str, origin: str, token: String): State {
        return State {
            name: name.toString(), identifier: identifier.toString(), origin: origin.toString(), token: token,
            origins: Slot.new(Vector.of([origin.toString()])), server: Slot.new<String | null>(null),
            assets: Slot.new(Rc.new(Assets.Files(Map.new()))), policy: Slot.new(POLICY.toString()), handlers: Slot.new(Map.new()),
            windows: Slot.new(Map.new()), choices: Vector.of([Slot.new(Vector.new()), Slot.new(Vector.new()), Slot.new(Vector.new())]),
            notified: Slot.new(Map.new()), shortcuts: Slot.new(Map.new()), saved: Slot.new(Map.new()),
            trayClick: Slot.new<Rc<Action> | null>(null), opener: Slot.new<Rc<move (String) => void> | null>(null),
            arrived: Slot.new(Vector.new()), themer: Slot.new<Rc<move (bool) => void> | null>(null), lastNumber: Slot.new(0),
            staysOpen: Slot.new(false), tasks: Slot.new(Deque.new()), isBusy: Slot.new(false), isRunning: Slot.new(false),
            mailbox: Arc.new(Mailbox { posts: Mutex.new(Vector.new()), isOpen: Mutex.new(true) }),
        };
    }

    // A number for a window or for something that the system answers later.
    function nextNumber(self: &State): i64 {
        const next = *self.lastNumber.get() + 1;
        self.lastNumber.set(next);
        return next;
    }

    // Give a menu to the system. Its entries get numbers, by which the system
    // names them when somebody chooses one.
    function setMenu(self: &State, name: i32, entries: Vector<Menu>): void {
        let choices = Vector<Rc<Action>>.new();
        addEntry(0, "", name, 0, 0);
        if (name == 0) { addMenus(entries, &mut choices); } else { for (const menu of entries.intoIterator()) { addEntries(menu, &mut choices); } }
        // Later, the number of a chosen entry has to find its function.
        self.choices[name as usize].set(choices);
        addEntry(4, "", 0, 0, 0);
    }

    // Forget every function of the program, which can hold windows, and with them
    // this state.
    function clear(self: &State): void {
        self.handlers.set(Map.new());
        for (const choices of &self.choices) { choices.set(Vector.new()); }
        self.notified.set(Map.new());
        self.shortcuts.set(Map.new());
        self.saved.set(Map.new());
        self.trayClick.set(null);
        self.opener.set(null);
        self.themer.set(null);
        while (self.tasks.get().popFront() is Some(_)) {}
    }

    function setOpener(self: &State, open: move (String) => void): void {
        self.opener.set(Some(Rc.new(open)));
        const waiting = self.arrived.swap(Vector.new());
        if (!waiting.isEmpty()) { self.mailbox.get().send(Post.Arrived(waiting)); }
    }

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
        if (kind == Event.Request as i32) { return self.respond(window, a, &textOf(text)); }
        if (kind == Event.Link as i32) {
            const _ = openLink(&textOf(text));
            return;
        }
        if (kind == Event.Resized as i32 || kind == Event.Moved as i32) { self.note(window); }
        if (kind == Event.Closed as i32) { self.forget(window); }
        if (kind == Event.Loaded as i32) { self.flush(window); }
        if (kind == Event.Wake as i32) { self.readMail(); }
        const task = match (kind) {
            1 => Some(Task.Message(window, textOf(text))),
            3 => Some(Task.Close(window)),
            5 => Some(Task.Tell(window, WindowEvent.Resized(a as i32, b as i32))),
            6 => Some(Task.Tell(window, a == 1 ? WindowEvent.Focused : WindowEvent.Blurred)),
            7 => Some(Task.Tell(window, WindowEvent.Loaded)),
            9 => self.chosen(a as usize, b as usize).map((run) => Task.Run(run)),
            11 => Some(Task.Quit),
            12 => Some(Task.Tell(window, WindowEvent.Failed(textOf(text)))),
            13 => shareOf(&self.trayClick).map((run) => Task.Run(run)),
            14 => self.notified.get().remove(a).map((run) => Task.Run(run)),
            15 => self.finished(a, textOf(text)),
            16 => self.shortcuts.get().get(a).map((entry) => Task.Run(entry.1.share())),
            17 => Some(Task.Tell(window, WindowEvent.Dropped(textOf(text).split("\n").map((path) => path.toString()).collect(), a as i32, b as i32))),
            18 => Some(Task.Opened(textOf(text))),
            19 => Some(Task.Theme(a == 1)),
            20 => Some(Task.Tell(window, WindowEvent.Moved(a as i32, b as i32))),
            _ => null,
        };
        if (task is Some(next)) { self.later(next); }
        self.work();
    }

    private function chosen(self: &State, item: usize, menu: usize): Rc<Action> | null {
        const items = self.choices.get(menu)?;
        return items.get().get(item).map((run) => run.share());
    }

    private function finished(self: &State, number: i64, problem: String): Task | null {
        const done = self.saved.get().remove(number)?;
        return Some(Task.Saved(done, problem.isEmpty() ? Ok() : Err(problem)));
    }

    private function later(self: &State, task: Task): void { self.tasks.get().pushBack(task); }

    // Do what waits, unless a function of the program is still running.
    private function work(self: &State): void {
        if (self.isBusy.swap(true)) { return; }
        while (self.tasks.get().popFront() is Some(task)) {
            match (task) {
                Message(window, text) => self.answer(window, &text),
                Close(window) => self.askToClose(window),
                Run(run) => (run.get())(),
                Saved(done, result) => (done.get())(result),
                Opened(item) => match (shareOf(&self.opener)) {
                    Some(open) => (open.get())(item),
                    None => self.arrived.get().push(item),
                },
                Theme(isDark) => { if (shareOf(&self.themer) is Some(listen)) { (listen.get())(isDark); } },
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

    // Where a window is, if the program wants to know that the next time.
    private function note(self: &State, id: i64): void {
        const window = self.opened(id) ?? return;
        if (window.get().remember.isEmpty() || fact(id, Fact.IsVisible) == 0 || fact(id, Fact.IsMinimized) + fact(id, Fact.IsFullscreen) != 0) { return; }
        const isMaximized = fact(id, Fact.IsMaximized) != 0;
        const last = window.get().place.get().clone();
        window.get().place.set(Some(match (last) {
            // It goes back to the size from before.
            Some(place) if (isMaximized) => Place { x: place.x, y: place.y, width: place.width, height: place.height, isMaximized: true },
            _ => Place {
                x: fact(id, Fact.X) as i32, y: fact(id, Fact.Y) as i32, width: fact(id, Fact.Width) as i32, height: fact(id, Fact.Height) as i32,
                isMaximized: isMaximized,
            },
        }));
    }

    private function forget(self: &State, id: i64): void {
        const window = self.windows.get().remove(id) ?? return;
        if (&*window.get().place.get() is Some(place)) { storePlace(&self.identifier, &window.get().remember, place); }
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
                Arrived(items) => {
                    // Without anything to open, the program comes to the front.
                    if (items.isEmpty() && self.windows.get().keys().next() is Some(id)) { order(*id, Order.Focus); }
                    for (const item of items.intoIterator()) { self.later(Task.Opened(item)); }
                },
                Notify(title, text) => { const _ = unsafe { doom_gui_notify(c(&title).pointer(), c(&text).pointer()) }; },
                Quit => self.later(Task.Quit),
                Stop => self.stop(),
            }
        }
    }

    private function respond(self: &State, window: i64, request: i64, text: str): void {
        const (address, range) = text.splitOnce("\n") ?? (text, "");
        const inside = address.stripPrefix(&self.origin) ?? "";
        const path = inside[..inside.indexOf("?") ?? inside.length];
        const plain = decodeComponent(path[..path.indexOf("#") ?? path.length]) ?? String.new();
        const assets = self.assets.get().share();
        const asset = assets.get().find(&plain);
        const answer = answerTo(&asset, range, &*self.policy.get());
        const bytes = asset.bytes[answer.from..answer.to];
        unsafe { doom_gui_respond(request, answer.status, c(&answer.headers).pointer(), bytes.pointer, bytes.length); }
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
        const isMaximized = fact(id, Fact.IsMaximized) != 0;
        match (name) {
            "window.close" => self.askToClose(id),
            "window.minimize" => order(id, Order.Minimize),
            "window.maximize" => order(id, Order.Maximize),
            "window.restore" => order(id, Order.Restore),
            "window.toggleMaximize" => order(id, isMaximized ? Order.Restore : Order.Maximize),
            "window.fullscreen" => order(id, Order.Fullscreen, value.asBool() == Some(false) ? 0 : 1),
            "window.setTitle" => setText(id, Text.Title, value.asText() ?? ""),
            "window.print" => order(id, Order.Print),
            "window.show" => order(id, Order.Focus),
            "window.hide" => order(id, Order.Hide),
            "window.setSize" => {
                const numbers = value.asArray();
                if (numbers.length == 2 && numbers[0].asInt() is Some(width) && numbers[1].asInt() is Some(height)) { order(id, Order.Size, width, height); }
            },
            "window.drag" => order(id, Order.Drag),
            _ => {},
        }
    }
}

function addEntry(kind: i32, title: str, id: i32, key: i32, modifiers: i32): void {
    unsafe { doom_gui_menu(kind, c(title).pointer(), id, key, modifiers); }
}

function addMenus(menus: Vector<Menu>, choices: &mut Vector<Rc<Action>>): void {
    for (const menu of menus.intoIterator()) {
        addEntry(1, &menu.title, 0, 0, 0);
        addEntries(menu, choices);
        addEntry(5, "", 0, 0, 0);
    }
}

function addEntries(menu: Menu, choices: &mut Vector<Rc<Action>>): void {
    for (const entry of menu.entries.intoIterator()) {
        if (entry.kind == 1) {
            addMenus(entry.inner, choices);
            continue;
        }
        const id = entry.kind == 6 ? entry.id : choices.length as i32;
        addEntry(entry.kind, &entry.title, id, entry.key, entry.modifiers);
        if (entry.run is Some(run)) { choices.push(Rc.new(run)); }
    }
}

export function shareOf<T>(slot: &Slot<Rc<T> | null>): Rc<T> | null {
    return match (&*slot.get()) {
        Some(run) => Some(run.share()),
        None => null,
    };
}

// The script that settles the promise of a call.
export function answerScript(id: i64, result: Result<Json, String>): String {
    let script = `window.doom && doom.$answer(${id}, ${result.isOk()}, `;
    match (result) {
        Ok(value) => value.format(&mut script),
        Err(message) => writeJsonText(&message, &mut script),
    }
    script.push(")");
    return script;
}

function textOf(text: *const u8): String { return String.fromUtf8Lossy(unsafe { cBytes(text) }); }

export extern "C" function onEvent(context: *mut void, kind: i32, window: i64, a: i64, b: i64, text: *const u8): void {
    unsafe { (&*(context as *const State)).receive(kind, window, a, b, text); }
}

// Open an address in the browser or mail program of the user. Other kinds of
// addresses could start programs, so they are refused.
export function openLink(address: str): bool {
    const isFine = ["https://", "http://", "mailto:"].some((start) => address.toLowerAscii().startsWith(*start));
    return isFine && unsafe { doom_gui_open_link(c(address).pointer()) };
}
