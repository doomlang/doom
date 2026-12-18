export function doubleToken(first: i32, second: i32): i32 {
    if (second == 61) {
        if (first == 61) { return 128; }
        if (first == 33) { return 129; }
        if (first == 60) { return 130; }
        if (first == 62) { return 131; }
    }
    if (first == 38 && second == 38) { return 132; }
    if (first == 124 && second == 124) { return 133; }
    if ((first == second && (first == 43 || first == 45 || first == 60 || first == 62))
        || (first == 61 && second == 62)) { return 134; }
    return 0;
}

export function isPunctuation(byte: i32): bool {
    return byte == 40 || byte == 41 || byte == 123 || byte == 125
        || byte == 91 || byte == 93 || byte == 58 || byte == 59
        || byte == 44 || byte == 46 || byte == 43 || byte == 45
        || byte == 42 || byte == 47 || byte == 37 || byte == 61
        || byte == 33 || byte == 60 || byte == 62 || byte == 38;
}
