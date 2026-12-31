import {
    compose, decompose, displayWidth, equalsIgnoreCase, foldCase, graphemes, isLetter, isLower, isMark, isNumber, isPunctuation, isSpace, isSymbol,
    isUpper, toLower, toUpper,
} from "std/unicode";

function charOf(text: str): u32 { return text.chars().next()!; }

test "upper and lower case of all alphabets" {
    assert(toUpper("Straße, ñandú, привет, ŉ") == "STRASSE, ÑANDÚ, ПРИВЕТ, ʼN");
    assert(toLower("ÀÉÎ ПРИВЕТ İ ABC") == "àéî привет i\u{307} abc");
    assert(toLower("ΟΔΥΣΣΕΥΣ ΣΑΣ, Σ Σ.") == "οδυσσευς σας, σ σ.");
    assert(toUpper("日本 123") == "日本 123" && toUpper("") == "");
    assert(equalsIgnoreCase("STRASSE", "straße") && equalsIgnoreCase("ΣΑΣ", "σας") && !equalsIgnoreCase("a", "á"));
    assert(foldCase("Ünï İ") == "ünï i\u{307}");
}

test "kinds of characters" {
    assert(isLetter(charOf("é")) && isLetter(charOf("日")) && isLetter(charOf("я")) && !isLetter(charOf("1")));
    assert(isUpper(charOf("É")) && !isUpper(charOf("é")) && isLower(charOf("я")) && !isLower(charOf("日")));
    assert(isNumber(charOf("7")) && isNumber(charOf("٣")) && isNumber(charOf("½")));
    assert(isMark(0x301) && isPunctuation(charOf("«")) && isSymbol(charOf("€")) && isSpace(0x3000) && !isSpace(charOf("a")));
}

test "graphemes are what a reader sees" {
    const parts = (text: str): String => graphemes(text).collect().join("|");
    assert(parts("ae\u{301}b") == "a|e\u{301}|b");
    assert(parts("👩‍👩‍👧🇩🇪🇫🇷👍🏽") == "👩‍👩‍👧|🇩🇪|🇫🇷|👍🏽");
    assert(parts("\r\n\n") == "\r\n|\n" && parts("각\u{1100}\u{1161}\u{11A8}") == "각|\u{1100}\u{1161}\u{11A8}");
    assert(parts("क्षि") == "क्षि" && graphemes("").next().isNone());
}

test "columns in a terminal" {
    assert(displayWidth("abc") == 3 && displayWidth("日本") == 4 && displayWidth("e\u{301}") == 1);
    assert(displayWidth("👩‍👩‍👧") == 2 && displayWidth("❤️") == 2 && displayWidth("\u{200B}") == 0);
}

test "spellings of the same text" {
    assert(compose("e\u{301}") == "é" && decompose("é") == "e\u{301}");
    assert(compose("\u{1100}\u{1161}\u{11A8}") == "각" && decompose("각") == "\u{1100}\u{1161}\u{11A8}");
    // Marks in another order, and a character that is only allowed in parts.
    assert(compose("a\u{323}\u{302}") == compose("a\u{302}\u{323}") && compose("\u{958}") == "\u{915}\u{93C}");
    assert(compose("plain") == "plain" && decompose("ǖ") == "u\u{308}\u{304}" && compose("u\u{308}\u{304}") == "ǖ");
}
