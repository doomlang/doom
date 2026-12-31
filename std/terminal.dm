// Programs that people use in a terminal: colors, single keys, passwords, and
// the size of the window.
import { isTerminal, printError, readLine, readSome, writeAll } from "./io.dm";
import { checkStatus, IoError } from "./os.dm";
import { environment } from "./process.dm";
import { Duration } from "./time.dm";
import { utf8Width } from "./core/text.dm";

extern "C" {
    function doom_rt_terminal_size(file: i64, columns: *mut u32, rows: *mut u32): i64;
    function doom_rt_terminal_mode(mode: u32): i64;
    function doom_rt_terminal_wait(milliseconds: i64): i64;
}

// Surrounds text with the codes for colors, or leaves it alone:
//
//     const style = Style.of(1);
//     println(style.red("wrong"));
export struct Style implements Copy {
    isEnabled: bool;

    // The style for a file, which is 1 for the output and 2 for errors. It has
    // colors when that is a terminal. The variables NO_COLOR and
    // CLICOLOR_FORCE decide otherwise.
    function of(file: i64): Style {
        const isForced = (environment("CLICOLOR_FORCE") ?? String.from("0")) != "0";
        const isRefused = !(environment("NO_COLOR") ?? String.new()).isEmpty() || environment("TERM") == "dumb";
        return Style { isEnabled: isForced || !isRefused && isTerminal(file) };
    }

    function plain(): Style { return Style { isEnabled: false }; }

    function bold(self: Style, text: str): String { return self.with("1", text); }
    function dim(self: Style, text: str): String { return self.with("2", text); }
    function italic(self: Style, text: str): String { return self.with("3", text); }
    function underline(self: Style, text: str): String { return self.with("4", text); }
    function inverse(self: Style, text: str): String { return self.with("7", text); }
    function red(self: Style, text: str): String { return self.with("31", text); }
    function green(self: Style, text: str): String { return self.with("32", text); }
    function yellow(self: Style, text: str): String { return self.with("33", text); }
    function blue(self: Style, text: str): String { return self.with("34", text); }
    function magenta(self: Style, text: str): String { return self.with("35", text); }
    function cyan(self: Style, text: str): String { return self.with("36", text); }

    // Any color, which not every terminal can show.
    function color(self: Style, red: u8, green: u8, blue: u8, text: str): String {
        return self.with(`38;2;${red};${green};${blue}`, text);
    }

    // Codes as in "1;31", for everything else.
    function with(self: Style, codes: str, text: str): String {
        return self.isEnabled && !text.isEmpty() ? `\x1b[${codes}m${text}\x1b[0m` : text.toString();
    }
}

export struct WindowSize implements Copy, Equal, Display {
    columns: u32;
    rows: u32;
}

// The size of the window, or null when the output is no terminal.
export function windowSize(): WindowSize | null {
    let size = WindowSize { columns: 0, rows: 0 };
    for (const file of [1 as i64, 2, 0]) {
        const isKnown = unsafe { doom_rt_terminal_size(*file, &mut size.columns, &mut size.rows) } >= 0;
        if (isKnown && size.columns > 0 && size.rows > 0) { return Some(size); }
    }
    return null;
}

// How many columns text needs in a terminal. Most letters of Chinese,
// Japanese, and Korean, and emojis, need two. Codes for colors need none.
export function textWidth(text: str): usize {
    let width: usize = 0;
    let isCode = false;
    let last: u32 = 0;
    for (const letter of text.chars()) {
        if (isCode) {
            // Codes end with a letter.
            isCode = !(letter >= 0x40 && letter <= 0x7E && letter != '[' as u32);
        } else if (letter == '[' as u32 && last == 0x1B) {
            isCode = true;
        } else {
            width += letterWidth(letter);
        }
        last = letter;
    }
    return width;
}

function letterWidth(letter: u32): usize {
    if (letter < 0x300) { return letter < 0x20 || letter >= 0x7F && letter < 0xA0 ? 0 : 1; }
    return match (letter) {
        // Marks that belong to the letter before them.
        0x300..=0x36F | 0x483..=0x489 | 0x591..=0x5BD | 0x610..=0x61A | 0x64B..=0x65F | 0x1AB0..=0x1AFF => 0,
        0x1DC0..=0x1DFF | 0x200B..=0x200F | 0x2028..=0x202E | 0x2060..=0x2064 | 0x20D0..=0x20FF => 0,
        0xFE00..=0xFE0F | 0xFE20..=0xFE2F | 0xFEFF | 0xE0100..=0xE01EF => 0,
        0x1100..=0x115F | 0x231A..=0x231B | 0x2329..=0x232A | 0x23E9..=0x23EC | 0x23F0 | 0x23F3 => 2,
        0x2E80..=0x303E | 0x3041..=0x33FF | 0x3400..=0x4DBF | 0x4E00..=0x9FFF | 0xA000..=0xA4CF => 2,
        0xA960..=0xA97F | 0xAC00..=0xD7A3 | 0xF900..=0xFAFF | 0xFE10..=0xFE19 | 0xFE30..=0xFE6F => 2,
        0xFF00..=0xFF60 | 0xFFE0..=0xFFE6 | 0x1F18E | 0x1F191..=0x1F19A | 0x1F200..=0x1F320 => 2,
        0x1F32D..=0x1F335 | 0x1F337..=0x1F37C | 0x1F37E..=0x1F393 | 0x1F3A0..=0x1F3CA | 0x1F3CF..=0x1F3D3 => 2,
        0x1F3E0..=0x1F3F0 | 0x1F3F4 | 0x1F3F8..=0x1F43E | 0x1F440 | 0x1F442..=0x1F4FC | 0x1F4FF..=0x1F53D => 2,
        0x1F54B..=0x1F54E | 0x1F550..=0x1F567 | 0x1F57A | 0x1F595..=0x1F596 | 0x1F5A4 | 0x1F5FB..=0x1F64F => 2,
        0x1F680..=0x1F6C5 | 0x1F6CC | 0x1F6D0..=0x1F6D2 | 0x1F6D5..=0x1F6DF | 0x1F6EB..=0x1F6EC | 0x1F6F4..=0x1F6FC => 2,
        0x1F7E0..=0x1F7EB | 0x1F90C..=0x1F93A | 0x1F93C..=0x1F945 | 0x1F947..=0x1FAFF | 0x20000..=0x3FFFD => 2,
        _ => 1,
    };
}

// A key that somebody pressed. Terminals do not tell all combinations apart:
// Control and "i" is Tab, for example, and Control and "m" is Enter.
export enum Key implements Copy, Equal {
    // A letter, digit, sign, or space, as in the iterator `chars` of a text.
    Letter(letter: u32),
    // A small letter together with Control or Alt.
    Control(letter: u8),
    Alternate(letter: u32),
    Enter,
    Tab,
    BackTab,
    Backspace,
    Delete,
    Insert,
    Escape,
    Up,
    Down,
    Left,
    Right,
    Home,
    End,
    PageUp,
    PageDown,
    Function(number: u8),
    // Something that this version does not know.
    Other,
}

// Gives a program every key at once, instead of whole lines, and does not show
// what is typed. Keys such as Control and "c" do not end the program any more.
// The terminal goes back to normal when the value is destroyed, at the end of
// the program, and after a panic.
//
//     let keyboard = Keyboard.open()?;
//     let text = String.new();
//     while (true) {
//         match (keyboard.read()?) {
//             Letter(letter) => text.pushChar(letter),
//             Backspace => { text.pop(); },
//             Escape | Control(_) => { break; },
//             _ => {},
//         }
//     }
export struct Keyboard {
    private received: Vector<u8>;
    private used: usize;

    // Fails with `Unsupported` when the input is no terminal.
    function open(): Result<Keyboard, IoError> {
        if (!isTerminal(0)) { return Err(IoError.Unsupported); }
        checkStatus(unsafe { doom_rt_terminal_mode(1) })?;
        return Ok(Keyboard { received: Vector.new(), used: 0 });
    }

    // Wait for the next key. Fails with `BrokenPipe` when the terminal is gone.
    function read(self: &mut Keyboard): Result<Key, IoError> {
        while (true) {
            const key = self.readWithin(Duration.fromSeconds(3600))?;
            if (key != null) { return Ok(key!); }
        }
    }

    // Wait for a key, but at most for a time, for example until a game draws
    // its next picture. Returns null when it is over.
    function readWithin(self: &mut Keyboard, limit: Duration): Result<Key | null, IoError> {
        let wait = limit.milliseconds().max(0);
        while (true) {
            const found = decodeKey(&self.received[self.used..]);
            if (found != null) {
                self.used += found.1;
                return Ok(found.0);
            }
            self.received.removeRange(0, self.used);
            self.used = 0;
            // The key Escape sends the byte with which others begin, so the
            // time decides.
            const isPart = !self.received.isEmpty();
            const isReady = checkStatus(unsafe { doom_rt_terminal_wait(isPart ? 30 : wait) })? > 0;
            if (!isReady) {
                if (!isPart) { return Ok(null); }
                const isEscape = self.received.length == 1 && self.received[0] == 0x1B;
                self.received.clear();
                return Ok(isEscape ? Key.Escape : Key.Other);
            }
            if (readSome(0, 1024, &mut self.received)? == 0) { return Err(IoError.BrokenPipe); }
        }
    }

    function drop(self: &mut Keyboard): void {
        unsafe { doom_rt_terminal_mode(0); }
    }
}

// The first key in what a terminal sent, and its number of bytes. Null means
// that more bytes could follow.
export function decodeKey(bytes: []u8): (Key, usize) | null {
    if (bytes.isEmpty()) { return null; }
    const first = bytes[0];
    if (first == 0x1B) { return decodeEscape(bytes); }
    if (first < 0x20 || first == 0x7F) { return Some((controlKey(first), 1)); }
    const size: usize = first < 0x80 ? 1 : first < 0xE0 ? 2 : first < 0xF0 ? 3 : 4;
    if (bytes.length < size) { return null; }
    // A wrong byte is one unknown key.
    if (utf8Width(bytes, 0) != size) { return Some((Key.Other, 1)); }
    return Some((Key.Letter((String.fromUtf8(bytes[..size]) ?? String.new()).chars().next() ?? 0xFFFD), size));
}

function controlKey(byte: u8): Key {
    return match (byte) {
        8 | 0x7F => Key.Backspace,
        9 => Key.Tab,
        10 | 13 => Key.Enter,
        0 => Key.Control(' '),
        1..=26 => Key.Control(byte - 1 + 'a'),
        _ => Key.Other,
    };
}

function decodeEscape(bytes: []u8): (Key, usize) | null {
    if (bytes.length < 2) { return null; }
    if (bytes[1] == 'O') {
        if (bytes.length < 3) { return null; }
        const key = match (bytes[2]) {
            'P'..='S' => Key.Function(bytes[2] - 'P' + 1),
            _ => named(bytes[2]),
        };
        return Some((key, 3));
    }
    if (bytes[1] != '[') {
        // Alt sends the key after the byte of Escape.
        if (bytes[1] == 0x1B) { return Some((Key.Escape, 1)); }
        const inner = decodeKey(bytes[1..]);
        if (inner == null) { return null; }
        const key = match (inner.0) { Letter(letter) => Key.Alternate(letter), Control(_) => Key.Other, _ => inner.0 };
        return Some((key, inner.1 + 1));
    }
    // Numbers with semicolons, and a letter at the end.
    let at: usize = 2;
    while (at < bytes.length && bytes[at] >= 0x20 && bytes[at] < 0x40) { at += 1; }
    // Linux sends the function keys in a form of its own.
    if (at == 2 && at < bytes.length && bytes[at] == '[') {
        if (bytes.length < 4) { return null; }
        const isKnown = bytes[3] >= 'A' && bytes[3] <= 'E';
        return Some((isKnown ? Key.Function(bytes[3] - 'A' + 1) : Key.Other, 4));
    }
    if (at == bytes.length) { return at > 64 ? Some((Key.Other, at)) : null; }
    if (bytes[at] != '~') {
        const isFunction = bytes[at] >= 'P' && bytes[at] <= 'S';
        return Some((isFunction ? Key.Function(bytes[at] - 'P' + 1) : named(bytes[at]), at + 1));
    }
    let number: u32 = 0;
    for (const digit of bytes[2..at]) {
        if (*digit < '0' || *digit > '9') { break; }
        number = (number * 10 + (*digit - '0') as u32).min(1000);
    }
    const key = match (number) {
        1 | 7 => Key.Home, 2 => Key.Insert, 3 => Key.Delete, 4 | 8 => Key.End, 5 => Key.PageUp, 6 => Key.PageDown,
        11..=15 => Key.Function((number - 10) as u8),
        17..=21 => Key.Function((number - 11) as u8),
        23..=24 => Key.Function((number - 12) as u8),
        _ => Key.Other,
    };
    return Some((key, at + 1));
}

function named(letter: u8): Key {
    return match (letter) {
        'A' => Key.Up, 'B' => Key.Down, 'C' => Key.Right, 'D' => Key.Left, 'H' => Key.Home, 'F' => Key.End, 'Z' => Key.BackTab,
        _ => Key.Other,
    };
}

// Ask for something secret, which the terminal does not show. The question
// goes to the errors, so that it is no part of the output. Returns null at the
// end of the input. Without a terminal, this reads an ordinary line.
export function readPassword(question: str): Result<String | null, IoError> {
    if (!isTerminal(0)) { return readLine(); }
    writeAll(2, question.bytes())?;
    checkStatus(unsafe { doom_rt_terminal_mode(2) })?;
    const line = readLine();
    unsafe { doom_rt_terminal_mode(0); }
    printError("");
    return line;
}

// Codes for programs that use the whole window. Print them, then the text.
// Rows and columns begin at 1.
export const CLEAR_SCREEN = "\x1b[2J\x1b[H";
export const CLEAR_LINE = "\r\x1b[2K";
export const HIDE_CURSOR = "\x1b[?25l";
export const SHOW_CURSOR = "\x1b[?25h";
// A second screen, so that what was there before comes back at the end.
export const ENTER_SCREEN = "\x1b[?1049h";
export const LEAVE_SCREEN = "\x1b[?1049l";

export function moveTo(row: u32, column: u32): String {
    return `\x1b[${row.max(1)};${column.max(1)}H`;
}
