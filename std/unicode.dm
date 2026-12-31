// Text of all languages: upper and lower case, kinds of characters, what a
// reader sees as one character, and different spellings of the same text.
//
//     println(toUpper("straße"));                          // STRASSE
//     println(`${graphemes("👩‍🚀e\u{301}").count()}`);      // 2
//     assert(compose("e\u{301}") == "é");
//
// Methods such as `toUpperAscii` are faster and enough for keywords and the names
// of headers. A character is a `u32` here, as `text.chars()` gives it. The rules do
// not depend on a language, so that `toUpper("i")` is always "I", also for Turkish.
import {
    BREAKS, COMBINING, IS_LOWER, IS_UPPER, KINDS, LOWER, PAIRS, PARTS, SPECIAL_FOLD, SPECIAL_LOWER, SPECIAL_UPPER, UPPER, WIDTHS,
} from "./core/unicode.dm";

// Upper and lower case

export function toUpper(text: str): String {
    let out = String.withCapacity(text.length);
    for (const char of text.chars()) { pushChanged(&mut out, char, &SPECIAL_UPPER, &UPPER); }
    return out;
}

export function toLower(text: str): String {
    let out = String.withCapacity(text.length);
    let at: usize = 0;
    for (const char of text.chars()) {
        const size = sizeOfChar(char);
        // The Greek letter sigma looks different at the end of a word.
        if (char == 0x3A3 && isFinal(text, at, at + size)) { out.push("ς"); } else { pushChanged(&mut out, char, &SPECIAL_LOWER, &LOWER); }
        at += size;
    }
    return out;
}

// Text in a form that is the same for upper and lower case, to compare it or to
// use it as a key. It is not meant to be shown.
export function foldCase(text: str): String {
    let out = String.withCapacity(text.length);
    for (const char of text.chars()) { pushChanged(&mut out, char, &SPECIAL_FOLD, &LOWER); }
    return out;
}

export function equalsIgnoreCase(left: str, right: str): bool {
    return left == right || foldCase(left) == foldCase(right);
}

function pushChanged(out: &mut String, char: u32, special: [](u32, str), rules: [](u32, u32, u32, i32)): void {
    if (char < 128) {
        const changed = steps(rules, char);
        out.pushAscii((char as i32 + (changed ?? 0)) as u8);
        return;
    }
    if (special.binarySearch((entry) => entry.0.compare(&char)) is Some(at)) {
        out.push(special[at].1);
    } else {
        out.pushChar((char as i32 + (steps(rules, char) ?? 0)) as u32);
    }
}

// Whether a word ends behind the character at a place.
function isFinal(text: str, start: usize, end: usize): bool {
    let isInWord = false;
    for (const char of text[..start].chars()) {
        if (!isIgnored(char)) { isInWord = isUpper(char) || isLower(char); }
    }
    if (!isInWord) { return false; }
    for (const char of text[end..].chars()) {
        if (!isIgnored(char)) { return !isUpper(char) && !isLower(char); }
    }
    return true;
}

// Characters inside of words that have no case.
function isIgnored(char: u32): bool {
    return char == '\'' as u32 || char == '.' as u32 || char == ':' as u32 || char == 0xAD || char == 0xB7 || char == 0x2019 || isMark(char);
}

// Kinds of characters

export function isUpper(char: u32): bool { return steps(&IS_UPPER, char).isSome(); }

export function isLower(char: u32): bool { return steps(&IS_LOWER, char).isSome(); }

// A letter of any alphabet, also of those without upper and lower case.
export function isLetter(char: u32): bool { return find(&KINDS, char) == 1; }

// A digit or another sign for a number, such as "½" and "Ⅳ".
export function isNumber(char: u32): bool { return find(&KINDS, char) == 3; }

export function isLetterOrNumber(char: u32): bool {
    const kind = find(&KINDS, char);
    return kind == 1 || kind == 3;
}

// A sign that belongs to the character before it, such as an accent.
export function isMark(char: u32): bool { return find(&KINDS, char) == 2; }

export function isPunctuation(char: u32): bool { return find(&KINDS, char) == 4; }

// Signs such as "+", "€", and pictures.
export function isSymbol(char: u32): bool { return find(&KINDS, char) == 5; }

export function isSpace(char: u32): bool {
    return char == ' ' as u32 || char >= 9 && char <= 13 || char == 0x85 || char == 0xA0 || char == 0x1680
        || char >= 0x2000 && char <= 0x200A || char == 0x2028 || char == 0x2029 || char == 0x202F || char == 0x205F || char == 0x3000;
}

// What a reader sees

// The parts of a text that a reader sees as one character each. A picture of a
// family is made of several characters, and so can be a letter with an accent.
// Move a cursor, cut, and count by them.
export function graphemes(text: str): Graphemes {
    return Graphemes { text: text };
}

export struct Graphemes implements Iterator<str> {
    private text: str;

    function next(self: &mut Graphemes): str | null {
        if (self.text.isEmpty()) { return null; }
        const end = firstEnd(self.text);
        const found = self.text[..end];
        self.text = self.text[end..];
        return found;
    }
}

const CR: u32 = 1;
const LF: u32 = 2;
const CONTROL: u32 = 3;
const EXTEND: u32 = 4;
const JOINER: u32 = 5;
const FLAG: u32 = 6;
const PREPEND: u32 = 7;
const SPACING: u32 = 8;
const LEADING: u32 = 9;
const VOWEL: u32 = 10;
const TRAILING: u32 = 11;
const SYLLABLE: u32 = 12;
const CLOSED: u32 = 13;

// Where the first grapheme cluster ends, by the rules of Unicode Annex 29.
function firstEnd(text: str): usize {
    let at: usize = 0;
    let before: u32 = 0;
    let flags = 0;
    // A picture, and then perhaps marks and a joiner.
    let isPicture = false;
    // A consonant, and whether something behind it links it to the next one.
    let isConjunct = false;
    let isLinked = false;
    for (const char of text.chars()) {
        const found = breakOf(char);
        const kind = found & 15;
        const part = (found >> 4) & 3;
        const picture = (found & 64) != 0;
        if (at > 0) {
            const joins = before == CR && kind == LF
                || !(before >= CR && before <= CONTROL) && !(kind >= CR && kind <= CONTROL) && (
                    before == LEADING && (kind == LEADING || kind == VOWEL || kind == SYLLABLE || kind == CLOSED)
                    || (before == SYLLABLE || before == VOWEL) && (kind == VOWEL || kind == TRAILING)
                    || (before == CLOSED || before == TRAILING) && kind == TRAILING
                    || kind == EXTEND || kind == JOINER || kind == SPACING || before == PREPEND
                    || isConjunct && isLinked && part == 1
                    || isPicture && before == JOINER && picture
                    || before == FLAG && kind == FLAG && flags % 2 == 1
                );
            if (!joins) { return at; }
        }
        if (kind == FLAG) { flags += 1; }
        if (picture) { isPicture = true; } else if (kind != EXTEND && kind != JOINER) { isPicture = false; }
        if (part == 1) {
            isConjunct = true;
            isLinked = false;
        } else if (part == 2) {
            isLinked = true;
        } else if (part == 0) {
            isConjunct = false;
        }
        before = kind;
        at += sizeOfChar(char);
    }
    return at;
}

function breakOf(char: u32): u32 {
    if (char >= 32 && char < 127) { return 0; }
    if (char >= 0xAC00 && char < 0xD7A4) { return (char - 0xAC00) % 28 == 0 ? SYLLABLE : CLOSED; }
    return find(&BREAKS, char);
}

// The columns that a text takes up in most terminals. Letters of Chinese,
// Japanese, and Korean and most pictures take two, and accents none.
export function displayWidth(text: str): usize {
    let total: usize = 0;
    for (const cluster of graphemes(text)) {
        let width: usize = 0;
        for (const char of cluster.chars()) {
            // Asks for the colored picture instead of a sign.
            width = char == 0xFE0F && width == 1 ? 2 : width.max(widthOf(char));
        }
        total += width;
    }
    return total;
}

function widthOf(char: u32): usize {
    if (char < 127) { return char < 32 ? 0 : 1; }
    if (char < 0xA0) { return 0; }
    const at = search(&WIDTHS, char);
    return at == null ? 1 : WIDTHS[at!].2 as usize;
}

// Spellings of the same text

// Write every letter with an accent as one character where there is one. This is
// the form called NFC, in which most text already is. Bring text from different
// sources into it before you compare it, such as the names of files on macOS.
export function compose(text: str): String {
    if (isAscii(text)) { return text.toString(); }
    const chars = decomposed(text);
    let out = Vector<u32>.new();
    // The last character that others can combine with, and the class before.
    let starter: usize | null = null;
    let last: u32 = 0;
    for (const char of &chars) {
        const class = classOf(*char);
        if (starter != null) {
            const isNext = starter! + 1 == out.length;
            const joined = isNext || last < class && last != 0 ? pairOf(out[starter!], *char) : null;
            if (joined != null) {
                out[starter!] = joined!;
                continue;
            }
        }
        if (class == 0) { starter = out.length; }
        last = class;
        out.push(*char);
    }
    return textOf(&out);
}

// Write accents as characters of their own, the form called NFD.
export function decompose(text: str): String {
    return isAscii(text) ? text.toString() : textOf(&decomposed(text));
}

function isAscii(text: str): bool {
    return text.bytes().every((byte) => *byte < 128);
}

function textOf(chars: []u32): String {
    let out = String.withCapacity(chars.length);
    for (const char of chars) { out.pushChar(*char); }
    return out;
}

function decomposed(text: str): Vector<u32> {
    let out = Vector<u32>.withCapacity(text.length);
    for (const char of text.chars()) { pushParts(&mut out, char); }
    // Marks at different places of a letter stand in one fixed order.
    let start: usize = 0;
    while (start < out.length) {
        if (classOf(out[start]) == 0) {
            start += 1;
            continue;
        }
        let end = start + 1;
        while (end < out.length && classOf(out[end]) != 0) { end += 1; }
        if (end - start > 1) { out.asMutSlice()[start..end].sortBy((left, right) => classOf(*left).compare(&classOf(*right))); }
        start = end;
    }
    return out;
}

function pushParts(out: &mut Vector<u32>, char: u32): void {
    if (char >= 0xAC00 && char < 0xD7A4) {
        // Korean syllables follow a formula.
        const index = char - 0xAC00;
        out.push(0x1100 + index / 588);
        out.push(0x1161 + index % 588 / 28);
        if (index % 28 != 0) { out.push(0x11A7 + index % 28); }
        return;
    }
    const found = char < 0xC0 ? null : PARTS.binarySearch((entry) => entry.0.compare(&char));
    if (found == null) {
        out.push(char);
        return;
    }
    const (_, first, second) = PARTS[found!];
    pushParts(out, first);
    if (second != 0) { pushParts(out, second); }
}

function pairOf(first: u32, second: u32): u32 | null {
    if (first >= 0x1100 && first < 0x1113 && second >= 0x1161 && second < 0x1176) {
        return 0xAC00 + ((first - 0x1100) * 21 + second - 0x1161) * 28;
    }
    if (first >= 0xAC00 && first < 0xD7A4 && (first - 0xAC00) % 28 == 0 && second > 0x11A7 && second < 0x11C3) { return first + second - 0x11A7; }
    const at = PAIRS.binarySearch((entry) => entry.0 == first ? entry.1.compare(&second) : entry.0.compare(&first));
    return at == null ? null : Some(PAIRS[at!].2);
}

function classOf(char: u32): u32 { return char < 0x300 ? 0 : find(&COMBINING, char); }

// Tables

// The value of the range with a character, or zero.
function find(table: [](u32, u32, u32), char: u32): u32 {
    const at = search(table, char);
    return at == null ? 0 : table[at!].2;
}

function search(table: [](u32, u32, u32), char: u32): usize | null {
    return table.binarySearch((entry) => char < entry.0 ? 1 : char > entry.1 ? -1 : 0);
}

// The value of a range that may leave out every second character.
function steps(table: [](u32, u32, u32, i32), char: u32): i32 | null {
    const at = table.binarySearch((entry) => char < entry.0 ? 1 : char > entry.1 ? -1 : 0);
    if (at == null) { return null; }
    const (first, _, step, value) = table[at!];
    return (char - first) % step == 0 ? Some(value) : null;
}

// How many bytes a character takes up in UTF-8.
function sizeOfChar(char: u32): usize {
    return char < 0x80 ? 1 : char < 0x800 ? 2 : char < 0x10000 ? 3 : 4;
}
