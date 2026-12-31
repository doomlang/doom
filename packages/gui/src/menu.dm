// Menus of the bar, of the right mouse button, and of the icon next to the clock.
import { System, system } from "std/os";

// A menu with entries that run a function.
//
//     let file = Menu.new("File");
//     file.item("Open...", "Main+O", move () => open(&window));
//     app.setMenus(Vector.of([file, Menu.edit()]));
export struct Menu {
    title: String;
    entries: Vector<Entry>;

    // The title is empty for menus that open on their own.
    function new(title: str = ""): Menu { return Menu { title: title.toString(), entries: Vector.new() }; }

    // The usual menu for editing. macOS has it in any case.
    function edit(title: str = "Edit"): Menu {
        let menu = Menu.new(title);
        for (const role of [Role.Undo, Role.Redo]) { menu.role(role); }
        menu.line();
        for (const role of [Role.Cut, Role.Copy, Role.Paste, Role.SelectAll]) { menu.role(role); }
        return menu;
    }

    // An entry with a key such as "Main+Shift+S" or "F5", or "" for none. "Main" is
    // the command key on macOS and the control key elsewhere. A key that is not
    // understood stops the program, because it is a mistake in the source.
    @caller
    function item(self: &mut Menu, title: str, key: str, run: move () => void): void { self.add(2, title, key, 0, Some(run)); }

    // An entry with a mark that is on or off. Set the menus again after a change.
    @caller
    function check(self: &mut Menu, title: str, key: str, isChecked: bool, run: move () => void): void {
        self.add(2, title, key, isChecked ? 32 | 64 : 32, Some(run));
    }

    // A gray entry that cannot be chosen.
    function disabled(self: &mut Menu, title: str): void { self.add(2, title, "", 16, null); }

    // What the system does itself, with its usual title and key.
    function role(self: &mut Menu, role: Role, title: str = ""): void {
        const (usual, key) = role.look();
        self.add(6, title.isEmpty() ? usual : title, key, 0, null);
        const last = self.entries.length - 1;
        self.entries[last].id = role as i32;
    }

    // A line between entries.
    function line(self: &mut Menu): void { self.add(3, "", "", 0, null); }

    // A menu inside of this one.
    function submenu(self: &mut Menu, menu: Menu): void {
        self.entries.push(Entry { kind: 1, title: String.new(), id: 0, key: 0, modifiers: 0, run: null, inner: Vector.of([menu]) });
    }

    @caller
    private function add(self: &mut Menu, kind: i32, title: str, key: str, bits: i32, run: (move () => void) | null): void {
        const (code, modifiers) = readKey(key) ?? panic(`'${key}' is no key for a menu, write it like "Main+Shift+S"`);
        self.entries.push(Entry { kind: kind, title: title.toString(), id: 0, key: code, modifiers: modifiers | bits, run: run, inner: Vector.new() });
    }
}

// Entries that work without a function of the program.
export enum Role {
    Undo = 1, Redo = 2, Cut = 3, Copy = 4, Paste = 5, SelectAll = 6,
    Minimize = 7, Maximize = 8, Fullscreen = 9, Close = 10, Quit = 11,

    private function look(self: &Role): (str, str) {
        const isMac = system() == System.MacOs;
        return match (self) {
            Undo => ("Undo", "Main+Z"),
            Redo => ("Redo", isMac ? "Main+Shift+Z" : "Main+Y"),
            Cut => ("Cut", "Main+X"),
            Copy => ("Copy", "Main+C"),
            Paste => ("Paste", "Main+V"),
            SelectAll => ("Select All", "Main+A"),
            Minimize => ("Minimize", isMac ? "Main+M" : ""),
            Maximize => (isMac ? "Zoom" : "Maximize", ""),
            Fullscreen => ("Full Screen", isMac ? "Main+Control+F" : "F11"),
            Close => ("Close", "Main+W"),
            Quit => ("Quit", "Main+Q"),
        };
    }
}

export struct Entry {
    // One of the numbers in enum doom_gui_menu_kind.
    kind: i32;
    title: String;
    id: i32;
    key: i32;
    modifiers: i32;
    run: (move () => void) | null;
    inner: Vector<Menu>;
}

const NAMED = [
    "Up", "Down", "Left", "Right", "Enter", "Escape", "Tab", "Backspace", "Delete", "Home", "End", "PageUp", "PageDown",
];

// The code of a key and the bits of those that are held with it.
export function readKey(text: str): (i32, i32) | null {
    if (text.isEmpty()) { return Some((0, 0)); }
    let modifiers = 0;
    let code = 0;
    for (const part of text.split("+")) {
        if (code != 0) { return null; }
        match (part) {
            "Main" => { modifiers |= 1; },
            "Shift" => { modifiers |= 2; },
            "Alt" => { modifiers |= 4; },
            "Control" => { modifiers |= 8; },
            "Space" => { code = 32; },
            _ => {
                const number = part.stripPrefix("F").andThen((digits) => digits.parseI32());
                if (number is Some(found) && found >= 1 && found <= 20) {
                    code = 0x100 + found;
                } else if (NAMED.indexOf(&part) is Some(at)) {
                    code = 0x201 + at as i32;
                } else if (part.length == 1 && part.bytes()[0] > 32 && part.bytes()[0] < 127) {
                    code = part.toUpperAscii().bytes()[0] as i32;
                } else {
                    return null;
                }
            },
        }
    }
    return code == 0 ? null : Some((code, modifiers));
}

test "keys" {
    assert(readKey("Main+Shift+s") == Some((83, 3)) && readKey("F5") == Some((0x105, 0)) && readKey("Control+Up") == Some((0x201, 8)));
    assert(readKey("Alt+PageDown") == Some((0x20d, 4)) && readKey("Space") == Some((32, 0)) && readKey("") == Some((0, 0)));
    for (const wrong of ["Main", "Main+", "A+B", "F21", "Strg+A", "ä"]) { assert(readKey(wrong) == null, wrong); }
}
