// One window of a program.
import { Rc } from "std/box";
import { fromC } from "std/c";
import { ToJson, writeJsonText } from "std/json";
import { State } from "./app.dm";
import {
    c, doom_gui_fact, doom_gui_file_dialog, doom_gui_free, doom_gui_message, Fact, Order, order, setText, Text,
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
}

export enum WindowEvent {
    // The page was loaded.
    Loaded,
    // The new size of the page.
    Resized(width: i32, height: i32),
    Focused,
    Blurred,
    Closed,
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

    // The size of the page.
    function size(self: &Window): (i32, i32) { return (self.fact(Fact.Width) as i32, self.fact(Fact.Height) as i32); }

    function isMaximized(self: &Window): bool { return self.fact(Fact.IsMaximized) != 0; }

    function isFullscreen(self: &Window): bool { return self.fact(Fact.IsFullscreen) != 0; }

    function isVisible(self: &Window): bool { return self.fact(Fact.IsVisible) != 0; }

    function isFocused(self: &Window): bool { return self.fact(Fact.IsFocused) != 0; }

    private function fact(self: &Window, what: Fact): i64 { return unsafe { doom_gui_fact(self.id, what as i32) }; }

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
        let paths = Vector<String>.new();
        unsafe {
            const found = doom_gui_file_dialog(self.id, kind, c(title).pointer(), c(name).pointer(), c(&filter).pointer());
            if (found == null) { return paths; }
            if (fromC(found) is Some(text)) { for (const path of text.split("\n")) { paths.push(path.toString()); } }
            doom_gui_free(found);
        }
        return paths;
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
