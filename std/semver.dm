import { byteAt, byteLength } from "std/bytes";
import { isDigit } from "std/ascii";

function identifierByte(byte: i32): bool {
    return isDigit(byte) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || byte == 45;
}

function numberEnd(bytes: &ByteBuffer, start: i32, end: i32): i32 {
    let pos = start;
    while (pos < end && isDigit(byteAt(bytes, pos))) {
        pos = pos + 1;
    }
    const length = pos - start;
    if (length == 0 || (length > 1 && byteAt(bytes, start) == 48) || length > 20) { return -1; }
    if (length == 20) {
        const digits = [49, 56, 52, 52, 54, 55, 52, 52, 48, 55, 51, 55, 48, 57, 53, 53, 49, 54, 49, 53];
        let i = 0;
        while (i < 20) {
            const byte = byteAt(bytes, start + i);
            if (byte > digits[i]) { return -1; }
            if (byte < digits[i]) { return pos; }
            i = i + 1;
        }
    }
    return pos;
}

function suffixEnd(bytes: &ByteBuffer, start: i32, end: i32, prerelease: bool): i32 {
    let pos = start;
    while (true) {
        const begin = pos;
        let numeric = true;
        while (pos < end && identifierByte(byteAt(bytes, pos))) {
            if (!isDigit(byteAt(bytes, pos))) { numeric = false; }
            pos = pos + 1;
        }
        if (pos == begin || (prerelease && numeric && pos - begin > 1 && byteAt(bytes, begin) == 48)) { return -1; }
        if (pos == end || byteAt(bytes, pos) != 46) { return pos; }
        pos = pos + 1;
    }
    return -1;
}

// Validate an exact SemVer version in a half-open byte range.
export function validVersion(bytes: &ByteBuffer, begin: i32, end: i32): bool {
    if (begin < 0 || end <= begin || end > byteLength(bytes)) { return false; }
    let pos = numberEnd(&bytes, begin, end);
    let part = 0;
    while (part < 2) {
        if (pos < 0 || pos == end || byteAt(bytes, pos) != 46) { return false; }
        pos = numberEnd(&bytes, pos + 1, end);
        part = part + 1;
    }
    if (pos >= 0 && pos < end && byteAt(bytes, pos) == 45) {
        pos = suffixEnd(&bytes, pos + 1, end, true);
    }
    if (pos >= 0 && pos < end && byteAt(bytes, pos) == 43) {
        pos = suffixEnd(&bytes, pos + 1, end, false);
    }
    return pos == end;
}

function spaces(bytes: &ByteBuffer, start: i32, end: i32): i32 {
    let pos = start;
    while (pos < end && byteAt(bytes, pos) == 32) { pos = pos + 1; }
    return pos;
}

function wildcard(byte: i32): bool { return byte == 42 || byte == 88 || byte == 120; }

function comparatorEnd(bytes: &ByteBuffer, start: i32, end: i32): i32 {
    let pos = start;
    if (pos == end) { return -1; }
    const first = byteAt(bytes, pos);
    if ((first >= 60 && first <= 62) || first == 94 || first == 126) {
        pos = pos + 1;
        if ((first == 60 || first == 62) && pos < end && byteAt(bytes, pos) == 61) { pos = pos + 1; }
        pos = spaces(&bytes, pos, end);
    }
    pos = numberEnd(&bytes, pos, end);
    let components = 1;
    let hasWildcard = false;
    while (components < 3 && pos >= 0 && pos + 1 < end && byteAt(bytes, pos) == 46) {
        if (wildcard(byteAt(bytes, pos + 1))) {
            hasWildcard = true;
            pos = pos + 2;
        } else {
            if (hasWildcard) { return -1; }
            pos = numberEnd(&bytes, pos + 1, end);
        }
        components = components + 1;
    }
    if (!hasWildcard && components == 3 && pos >= 0 && pos < end && byteAt(bytes, pos) == 45) {
        pos = suffixEnd(&bytes, pos + 1, end, true);
    }
    if (!hasWildcard && components == 3 && pos >= 0 && pos < end && byteAt(bytes, pos) == 43) {
        pos = suffixEnd(&bytes, pos + 1, end, false);
    }
    return pos;
}

// Validate comma-separated SemVer comparators without matching a version.
export function validRequirement(bytes: &ByteBuffer, begin: i32, end: i32): bool {
    if (begin < 0 || end <= begin || end > byteLength(bytes)) { return false; }
    let pos = spaces(&bytes, begin, end);
    if (pos < end && wildcard(byteAt(bytes, pos))) { return spaces(&bytes, pos + 1, end) == end; }
    let count = 0;
    while (count < 32) {
        pos = comparatorEnd(&bytes, pos, end);
        if (pos < 0) { return false; }
        pos = spaces(&bytes, pos, end);
        if (pos == end) { return true; }
        if (byteAt(bytes, pos) != 44) { return false; }
        pos = spaces(&bytes, pos + 1, end);
        count = count + 1;
    }
    return false;
}

function sign(a: i32, b: i32): i32 {
    if (a < b) { return -1; }
    if (a > b) { return 1; }
    return 0;
}

function lexical(a: &ByteBuffer, start: i32, end: i32, b: &ByteBuffer, first: i32, last: i32): i32 {
    let i = start;
    let j = first;
    while (i < end && j < last) {
        const order = sign(byteAt(a, i), byteAt(b, j));
        if (order != 0) { return order; }
        i = i + 1;
        j = j + 1;
    }
    return sign(end - start, last - first);
}

function decimal(a: &ByteBuffer, start: i32, end: i32, b: &ByteBuffer, first: i32, last: i32): i32 {
    const order = sign(end - start, last - first);
    if (order != 0) { return order; }
    return lexical(&a, start, end, &b, first, last);
}

function idEnd(bytes: &ByteBuffer, start: i32, end: i32): i32 {
    let pos = start;
    while (pos < end && byteAt(bytes, pos) != 46) { pos = pos + 1; }
    return pos;
}

function numeric(bytes: &ByteBuffer, start: i32, end: i32): bool {
    let pos = start;
    while (pos < end && isDigit(byteAt(bytes, pos))) { pos = pos + 1; }
    return pos == end;
}

function zeroEnd(bytes: &ByteBuffer, start: i32, end: i32): i32 {
    let pos = start;
    while (pos < end && byteAt(bytes, pos) == 48) { pos = pos + 1; }
    return pos;
}

function identifiers(a: &ByteBuffer, start: i32, end: i32, b: &ByteBuffer,
                     first: i32, last: i32, build: bool): i32 {
    let i = start;
    let j = first;
    while (i < end && j < last) {
        const ai = idEnd(&a, i, end);
        const bi = idEnd(&b, j, last);
        const an = numeric(&a, i, ai);
        const bn = numeric(&b, j, bi);
        if (an != bn) {
            if (an) { return -1; }
            return 1;
        }
        let order = 0;
        if (an && build) {
            order = decimal(&a, zeroEnd(&a, i, ai), ai, &b, zeroEnd(&b, j, bi), bi);
            if (order == 0) { order = sign(ai - i, bi - j); }
        } else if (an) { order = decimal(&a, i, ai, &b, j, bi); }
        else { order = lexical(&a, i, ai, &b, j, bi); }
        if (order != 0) { return order; }
        i = ai + 1;
        j = bi + 1;
    }
    if (i < end) { return 1; }
    if (j < last) { return -1; }
    return 0;
}

struct Suffix {
    pre: i32;
    preEnd: i32;
    build: i32;
}

function suffix(bytes: &ByteBuffer, pos: i32, end: i32): Suffix {
    if (pos < end && byteAt(bytes, pos) == 45) {
        const stop = suffixEnd(&bytes, pos + 1, end, true);
        let build = end;
        if (stop < end) { build = stop + 1; }
        return Suffix { pre: pos + 1, preEnd: stop, build: build };
    }
    let build = end;
    if (pos < end && byteAt(bytes, pos) == 43) { build = pos + 1; }
    return Suffix { pre: end, preEnd: end, build: build };
}

function prerelease(a: &ByteBuffer, left: Suffix, b: &ByteBuffer, right: Suffix): i32 {
    if (left.pre == left.preEnd && right.pre < right.preEnd) { return 1; }
    if (right.pre == right.preEnd && left.pre < left.preEnd) { return -1; }
    return identifiers(&a, left.pre, left.preEnd, &b, right.pre, right.preEnd, false);
}

// Return -1, 0, or 1 for valid versions, or 2 for invalid input.
// Build metadata breaks precedence ties in the same order as package resolution.
export function compareVersions(a: &ByteBuffer, b: &ByteBuffer): i32 {
    const end = byteLength(a);
    const last = byteLength(b);
    if (!validVersion(&a, 0, end) || !validVersion(&b, 0, last)) { return 2; }
    let i = 0;
    let j = 0;
    let part = 0;
    while (part < 3) {
        const ai = numberEnd(&a, i, end);
        const bi = numberEnd(&b, j, last);
        const order = decimal(&a, i, ai, &b, j, bi);
        if (order != 0) { return order; }
        i = ai;
        j = bi;
        part = part + 1;
        if (part < 3) { i = i + 1; j = j + 1; }
    }
    const left = suffix(&a, i, end);
    const right = suffix(&b, j, last);
    const order = prerelease(&a, left, &b, right);
    if (order != 0) { return order; }
    return identifiers(&a, left.build, end, &b, right.build, last, true);
}

struct Match {
    accepted: bool;
    allowsPre: bool;
}

function matchesComparator(req: &ByteBuffer, start: i32, end: i32, ver: &ByteBuffer,
                           begin: i32, last: i32, versionSuffix: Suffix): Match {
    let pos = start;
    let op = byteAt(req, pos);
    if ((op >= 60 && op <= 62) || op == 94 || op == 126) {
        pos = pos + 1;
        if ((op == 60 || op == 62) && pos < end && byteAt(req, pos) == 61) {
            op = op + 100;
            pos = pos + 1;
        }
        pos = spaces(&req, pos, end);
    } else { op = 94; }
    const majorZero = byteAt(req, pos) == 48;
    let minorZero = false;
    let i = begin;
    let parts = 0;
    let major = 0;
    let minor = 0;
    let patch = 0;
    while (parts < 3 && pos < end && !wildcard(byteAt(req, pos))) {
        if (parts == 1) { minorZero = byteAt(req, pos) == 48; }
        const re = numberEnd(&req, pos, end);
        const ve = numberEnd(&ver, i, last);
        const order = decimal(&ver, i, ve, &req, pos, re);
        if (parts == 0) { major = order; }
        else if (parts == 1) { minor = order; }
        else { patch = order; }
        parts = parts + 1;
        pos = re;
        i = ve;
        if (pos == end || byteAt(req, pos) != 46 || parts == 3) { break; }
        pos = pos + 1;
        i = i + 1;
    }
    if (pos < end && wildcard(byteAt(req, pos)) && start < end && isDigit(byteAt(req, start))) { op = 61; }
    const expected = suffix(&req, pos, end);
    const pre = prerelease(&ver, versionSuffix, &req, expected);
    let core = major;
    if (core == 0) { core = minor; }
    if (core == 0) { core = patch; }
    let order = core;
    if (order == 0 && parts == 3) { order = pre; }
    const exact = core == 0 && pre == 0;
    let ok = false;
    if (op == 61) { ok = exact; }
    else if (op == 62) { ok = order > 0; }
    else if (op == 60) { ok = order < 0; }
    else if (op == 162) { ok = exact || order > 0; }
    else if (op == 160) { ok = exact || order < 0; }
    else if (op == 126) { ok = major == 0 && minor == 0 && (patch > 0 || (patch == 0 && pre >= 0)); }
    else if (parts == 1) { ok = major == 0; }
    else if (parts == 2) { ok = major == 0 && (minor == 0 || (!majorZero && minor > 0)); }
    else if (!majorZero) { ok = major == 0 && (minor > 0 || (minor == 0 && (patch > 0 || (patch == 0 && pre >= 0)))); }
    else { ok = major == 0 && minor == 0 && ((!minorZero && patch > 0) || (patch == 0 && pre >= 0)); }
    return Match { accepted: ok, allowsPre: parts == 3 && core == 0 && expected.pre < expected.preEnd };
}

export function matchesRequirement(req: &ByteBuffer, start: i32, end: i32,
                                   ver: &ByteBuffer, begin: i32, last: i32): bool {
    if (!validRequirement(&req, start, end) || !validVersion(&ver, begin, last)) { return false; }
    let i = begin;
    let part = 0;
    while (part < 3) {
        i = numberEnd(&ver, i, last);
        part = part + 1;
        if (part < 3) { i = i + 1; }
    }
    const tag = suffix(&ver, i, last);
    let allowed = tag.pre == tag.preEnd;
    let pos = spaces(&req, start, end);
    if (wildcard(byteAt(req, pos))) { return allowed; }
    while (pos < end) {
        const stop = comparatorEnd(&req, pos, end);
        const matched = matchesComparator(&req, pos, stop, &ver, begin, last, tag);
        if (!matched.accepted) { return false; }
        allowed = allowed || matched.allowsPre;
        pos = spaces(&req, stop, end);
        if (pos < end) { pos = spaces(&req, pos + 1, end); }
    }
    return allowed;
}
