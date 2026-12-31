// The menu bar.

// A menu with entries that run a function.
//
//     let file = Menu.new("File");
//     file.item("Open...", "Main+O", move () => open(&window));
//     app.setMenus(Vector.of([file]));
export struct Menu {
    title: String;
    entries: Vector<Entry>;

    function new(title: str): Menu { return Menu { title: title.toString(), entries: Vector.new() }; }

    // An entry with a key such as "Main+Shift+S" or "F5", or "" for none. "Main" is
    // the command key on macOS and the control key elsewhere. A key that is not
    // understood stops the program, because it is a mistake in the source.
    @caller
    function item(self: &mut Menu, title: str, key: str, run: move () => void): void {
        const (code, modifiers) = readKey(key) ?? panic(`'${key}' is no key for a menu, write it like "Main+Shift+S"`);
        self.entries.push(Entry { title: title.toString(), key: code, modifiers: modifiers, run: Some(run) });
    }

    // A line between entries.
    function line(self: &mut Menu): void {
        self.entries.push(Entry { title: String.new(), key: 0, modifiers: 0, run: null });
    }
}

export struct Entry {
    title: String;
    key: i32;
    modifiers: i32;
    run: (move () => void) | null;
}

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
            _ => {
                const number = part.stripPrefix("F").andThen((digits) => digits.parseI32());
                if (number is Some(found) && found >= 1 && found <= 12) {
                    code = 0x100 + found;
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
