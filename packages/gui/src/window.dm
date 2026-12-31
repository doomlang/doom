// One window of a program.
import { Rc } from "std/box";
import { ToJson, writeJsonText } from "std/json";
import { Menu } from "./menu.dm";
import { State } from "./state.dm";
import {
    c, doom_gui_file_dialog, doom_gui_message, doom_gui_save, Fact, fact, Order, order, setText, take, Text,
} from "./native.dm";

export struct WindowOptions {
    // The name of the program when it is empty.
    title: str = "";
    // The page, such as "/settings.html".
    path: str = "/";
    // The size of the page, without the frame of the window.
    width: i32 = 960;
    height: i32 = 640;
    minWidth: i32 = 0;
    minHeight: i32 = 0;
    isResizable: bool = true;
    // Without a title bar. Give a part of the page the attribute `data-drag`, and
    // it moves the window.
    isFrameless: bool = false;
    isOnTop: bool = false;
    // Show the window later with `show`, for example when the page is ready.
    isHidden: bool = false;
    // Whether the menu of the right mouse button opens the tools for developers.
    hasInspector: bool = false;
    isMaximized: bool = false;
    isFullscreen: bool = false;
    // A name such as "main", under which the window finds its last size and place.
    remember: str = "";
    // The color before the page has painted, such as "#1e1e2e". Without it, dark
    // pages start with a white flash.
    background: str = "";
    // Shows what is behind the window where the page paints nothing.
    isTransparent: bool = false;
    // The blurred background that macOS and Windows 11 have for windows. The page
    // needs a transparent background.
    hasMaterial: bool = false;
    // On macOS, the page reaches below the title bar, whose buttons stay.
    hasOverlayTitle: bool = false;
    // The window stays above this one.
    parent: &Window | null = null;
}

export enum WindowEvent {
    // The page was loaded.
    Loaded,
    // The new size of the page.
    Resized(width: i32, height: i32),
    // The new place of the top left corner.
    Moved(x: i32, y: i32),
    Focused,
    Blurred,
    Closed,
    // Files were dropped onto this point of the page.
    Dropped(paths: Vector<String>, x: i32, y: i32),
    // A page could not be loaded, with the reason.
    Failed(message: String),
}

// A handle of a window. It can be shared, and does nothing after the window was
// closed. Use it on the main thread, and `App.remote` on others.
export struct Window {
    private state: Rc<State>;
    private id: i64;

    function from(state: Rc<State>, id: i64): Window { return Window { state: state, id: id }; }

    function share(self: &Window): Window { return Window { state: self.state.share(), id: self.id }; }

    function isSame(self: &Window, other: &Window): bool { return self.id == other.id; }

    function isOpen(self: &Window): bool { return self.state.get().hasWindow(self.id); }

    function setTitle(self: &Window, title: str): void { setText(self.id, Text.Title, title); }

    // Go to another page of the program, or of the development server.
    function load(self: &Window, path: str): void { setText(self.id, Text.Address, &self.state.get().addressOf(path)); }

    function reload(self: &Window): void { order(self.id, Order.Reload); }

    // Run JavaScript in the page. Prefer `emit`, and never put text from outside
    // into the script.
    function runScript(self: &Window, script: str): void { setText(self.id, Text.Script, script); }

    // Call what the page passed to `doom.on(name, ...)`. Before the page is loaded,
    // events wait for it.
    function emit<T extends ToJson>(self: &Window, name: str, value: &T): void {
        self.state.get().emit(self.id, eventScript(name, value));
    }

    function show(self: &Window): void { order(self.id, Order.Show); }

    function hide(self: &Window): void { order(self.id, Order.Hide); }

    // Bring the window to the front.
    function focus(self: &Window): void { order(self.id, Order.Focus); }

    function minimize(self: &Window): void { order(self.id, Order.Minimize); }

    function maximize(self: &Window): void { order(self.id, Order.Maximize); }

    // Back to the size before `minimize`, `maximize`, or `setFullscreen`.
    function restore(self: &Window): void { order(self.id, Order.Restore); }

    function setFullscreen(self: &Window, isFull: bool): void { order(self.id, Order.Fullscreen, isFull ? 1 : 0); }

    function setSize(self: &Window, width: i32, height: i32): void { order(self.id, Order.Size, width as i64, height as i64); }

    function setMinimumSize(self: &Window, width: i32, height: i32): void { order(self.id, Order.MinSize, width as i64, height as i64); }

    function setMaximumSize(self: &Window, width: i32, height: i32): void { order(self.id, Order.MaxSize, width as i64, height as i64); }

    // The top left corner, counted from that of the screen. Wayland ignores it.
    function setPosition(self: &Window, x: i32, y: i32): void { order(self.id, Order.Position, x as i64, y as i64); }

    function center(self: &Window): void { order(self.id, Order.Center); }

    function setOnTop(self: &Window, isOnTop: bool): void { order(self.id, Order.OnTop, isOnTop ? 1 : 0); }

    // Scale the page, where 100 is its normal size.
    function setZoom(self: &Window, percent: i32): void { order(self.id, Order.Zoom, percent as i64); }

    // Needs `hasInspector`.
    function openInspector(self: &Window): void { order(self.id, Order.Inspector); }

    // Show a menu at the mouse, and run what is chosen.
    function showMenu(self: &Window, menu: Menu): void {
        self.state.get().setMenu(1, Vector.of([menu]));
        order(self.id, Order.Popup);
    }

    // Open the dialog that prints the page.
    function print(self: &Window): void { order(self.id, Order.Print); }

    // Write the page to a PDF file, and run a function when that is done.
    function savePdf(self: &Window, path: str, done: move (Result<void, String>) => void): void { self.save(1, path, done); }

    // Write what the window shows to a PNG file.
    function savePicture(self: &Window, path: str, done: move (Result<void, String>) => void): void { self.save(2, path, done); }

    private function save(self: &Window, kind: i32, path: str, done: move (Result<void, String>) => void): void {
        const number = self.state.get().nextNumber();
        const _ = self.state.get().saved.get().set(number, Rc.new(done));
        unsafe { doom_gui_save(self.id, kind, number, c(path).pointer()); }
    }

    // A color such as "#1e1e2e".
    @caller
    function setBackground(self: &Window, color: str): void {
        const value = color.stripPrefix("#").filter((digits) => digits.length == 6).andThen((digits) => digits.parseInteger<i64>(16));
        order(self.id, Order.Background, value ?? panic(`'${color}' is no color, write it like "#1e1e2e"`));
    }

    // 100 is opaque.
    function setOpacity(self: &Window, percent: i32): void { order(self.id, Order.Opacity, percent as i64); }

    function setResizable(self: &Window, isResizable: bool): void { order(self.id, Order.SetResizable, isResizable ? 1 : 0); }

    // Leave the window out of the task bar and of the list of windows.
    function setSkipsTaskbar(self: &Window, skips: bool): void { order(self.id, Order.SkipTaskbar, skips ? 1 : 0); }

    // Progress on the icon in the dock or task bar, from 0 to 100, or null for none.
    // Not on Linux.
    function setProgress(self: &Window, percent: i32 | null): void {
        order(self.id, Order.Progress, percent.map((percent) => percent.clamp(0, 100) as i64) ?? -1);
    }

    // Make the icon in the dock or task bar move, because something needs the user.
    function requestAttention(self: &Window): void { order(self.id, Order.Attention); }

    // Keep the window out of pictures and videos of the screen. Not on Linux.
    function setProtected(self: &Window, isProtected: bool): void { order(self.id, Order.Protect, isProtected ? 1 : 0); }

    // Let clicks go to what is behind the window.
    function setIgnoresMouse(self: &Window, ignores: bool): void { order(self.id, Order.IgnoreMouse, ignores ? 1 : 0); }

    // Stay above another window.
    function setParent(self: &Window, parent: &Window): void { order(self.id, Order.Parent, parent.id); }

    function goBack(self: &Window): void { order(self.id, Order.Back); }

    function goForward(self: &Window): void { order(self.id, Order.Forward); }

    // The size of the page.
    function size(self: &Window): (i32, i32) { return (self.fact(Fact.Width) as i32, self.fact(Fact.Height) as i32); }

    function isMaximized(self: &Window): bool { return self.fact(Fact.IsMaximized) != 0; }

    function isFullscreen(self: &Window): bool { return self.fact(Fact.IsFullscreen) != 0; }

    function isVisible(self: &Window): bool { return self.fact(Fact.IsVisible) != 0; }

    function isMinimized(self: &Window): bool { return self.fact(Fact.IsMinimized) != 0; }

    // The top left corner. Always 0 on Wayland.
    function position(self: &Window): (i32, i32) { return (self.fact(Fact.X) as i32, self.fact(Fact.Y) as i32); }

    // 2 on a screen where a point of the page has two dots in each direction.
    function scale(self: &Window): f64 { return self.fact(Fact.Scale) as f64 / 100.0; }

    function isFocused(self: &Window): bool { return self.fact(Fact.IsFocused) != 0; }

    private function fact(self: &Window, what: Fact): i64 { return fact(self.id, what); }

    // Close the window without asking `onClose`.
    function close(self: &Window): void { order(self.id, Order.Destroy); }

    // Decide whether the window closes when somebody asks for it, for example to
    // save a file first.
    function onClose(self: &Window, decide: move () => bool): void { self.state.get().setCloser(self.id, decide); }

    function onEvent(self: &Window, listen: move (WindowEvent) => void): void { self.state.get().setListener(self.id, listen); }

    // Dialogs. The program waits for them, and calls from pages wait as well.

    // Choose a file that exists, or null when the dialog was closed. Filters have a
    // name and endings, such as `("Images", "png,jpg")`.
    function chooseFile(self: &Window, title: str = "", filters: [](str, str) = []): String | null {
        return self.fileDialog(1, title, "", filters).intoIterator().next();
    }

    function chooseFiles(self: &Window, title: str = "", filters: [](str, str) = []): Vector<String> {
        return self.fileDialog(2, title, "", filters);
    }

    function chooseDirectory(self: &Window, title: str = ""): String | null {
        return self.fileDialog(3, title, "", []).intoIterator().next();
    }

    // Where to save a file. The dialog asks before a file is replaced.
    function chooseNewFile(self: &Window, name: str = "", title: str = "", filters: [](str, str) = []): String | null {
        return self.fileDialog(4, title, name, filters).intoIterator().next();
    }

    private function fileDialog(self: &Window, kind: i32, title: str, name: str, filters: [](str, str)): Vector<String> {
        const filter = filters.map((entry) => `${entry.0.replace("|", " ")}|${entry.1}`).join("|");
        const found = unsafe { take(doom_gui_file_dialog(self.id, kind, c(title).pointer(), c(name).pointer(), c(&filter).pointer())) };
        return found.map((text) => text.split("\n").map((path) => path.toString()).collect()) ?? Vector.new();
    }

    function showMessage(self: &Window, title: str, text: str): void { const _ = self.message(false, title, text, "OK", ""); }

    function showWarning(self: &Window, title: str, text: str): void { const _ = self.message(true, title, text, "OK", ""); }

    // Whether the first button was chosen.
    function confirm(self: &Window, title: str, text: str, yes: str = "OK", no: str = "Cancel"): bool {
        return self.message(false, title, text, yes, no);
    }

    private function message(self: &Window, isWarning: bool, title: str, text: str, yes: str, no: str): bool {
        return unsafe {
            doom_gui_message(self.id, isWarning ? 1 : 0, c(title).pointer(), c(text).pointer(), c(yes).pointer(), c(no).pointer())
        } == 1;
    }
}

// The script that tells a page about an event.
export function eventScript<T extends ToJson>(name: str, value: &T): String {
    let script = String.from("window.doom && doom.$event(");
    writeJsonText(name, &mut script);
    script.push(`, ${value.toJson()})`);
    return script;
}
