import { decodeKey, Key, moveTo, Style, textWidth } from "std/terminal";

test "keys" {
    const cases: [](str, Key) = [
        ("a", Key.Letter('a' as u32)), (" ", Key.Letter(' ' as u32)), ("é", Key.Letter(0xE9)), ("😀", Key.Letter(0x1F600)),
        ("\r", Key.Enter), ("\n", Key.Enter), ("\t", Key.Tab), ("\x7f", Key.Backspace), ("\x03", Key.Control('c')), ("\x1a", Key.Control('z')),
        ("\x1b[A", Key.Up), ("\x1bOB", Key.Down), ("\x1b[1;5C", Key.Right), ("\x1b[Z", Key.BackTab), ("\x1b[H", Key.Home), ("\x1b[4~", Key.End),
        ("\x1b[3~", Key.Delete), ("\x1b[3;5~", Key.Delete), ("\x1b[5~", Key.PageUp),
        ("\x1bOP", Key.Function(1)), ("\x1b[15~", Key.Function(5)), ("\x1b[17~", Key.Function(6)), ("\x1b[24~", Key.Function(12)), ("\x1b[[E", Key.Function(5)),
        ("\x1bx", Key.Alternate('x' as u32)), ("\x1bé", Key.Alternate(0xE9)), ("\x1b[99;1u", Key.Other), ("\x1c", Key.Other),
    ];
    for (const (text, key) of cases) {
        // Others can follow at once.
        for (const more of ["", "z", "\x1b[A"]) {
            const all = `${*text}${*more}`;
            const found = decodeKey(all.bytes());
            assert(found != null && found!.0 == *key && found!.1 == text.length, `${text.bytes()[text.length - 1]} ${text.length}`);
        }
        for (const end of 0..text.length) { assert(decodeKey(text.bytes()[..end]) == null || text.startsWith("\x1b\x1b")); }
    }
    assert(decodeKey("\x1b\x1b".bytes())!.0 == Key.Escape);
    // Broken text is an unknown key, and what follows is still read.
    assert(decodeKey([0xC3, 'a'])! == (Key.Other, 1));
}

test "the width of text" {
    for (const (text, width) of [("abc", 3 as usize), ("", 0), ("é", 1), ("e\u{301}", 1), ("漢字", 4), ("한", 2), ("😀!", 3), ("❤", 1), ("\x1b[1;31mred\x1b[0m", 3)]) {
        assert(textWidth(*text) == *width, *text);
    }
}

test "styles" {
    const style = Style { isEnabled: true };
    assert(style.red("a") == "\x1b[31ma\x1b[0m" && style.red("") == "");
    assert(style.color(1, 2, 3, "a") == "\x1b[38;2;1;2;3ma\x1b[0m");
    assert(Style.plain().bold("a") == "a");
    assert(moveTo(2, 0) == "\x1b[2;1H");
}
