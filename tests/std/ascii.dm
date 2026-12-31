import {
    digitValue, isControl, isDigit, isHexDigit, isLetter, isLetterOrDigit, isLower, isPunctuation, isSpace, isUpper, toLower, toUpper,
} from "std/ascii";

test "sorts every byte into kinds" {
    let counts = [0; 9];
    for (const i of 0..256) {
        const byte = i as u8;
        const kinds = [
            isDigit(byte), isHexDigit(byte), isLower(byte), isUpper(byte), isLetter(byte), isLetterOrDigit(byte), isSpace(byte), isPunctuation(byte),
            isControl(byte),
        ];
        for (const k of 0..9) { if (kinds[k]) { counts[k] += 1; } }
    }
    assert(counts == [10, 22, 26, 26, 52, 62, 6, 32, 33]);
}

test "changes case and reads digits" {
    assert(toLower('A') == 'a' && toLower('z') == 'z' && toLower('@') == '@' && toUpper('q') == 'Q' && toUpper(0xE4) == 0xE4);
    assert(digitValue('7') == Some(7) && digitValue('a') == null && digitValue('b', 16) == Some(11) && digitValue('Z', 36) == Some(35));
    assert(digitValue('g', 16) == null && digitValue('2', 2) == null && digitValue(' ') == null);
}
