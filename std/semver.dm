// Semantic versions and requirements, following semver.org 2.0.0.
import { maxValue } from "./core/intrinsics.dm";

export struct Version implements Clone, Display, Equal, Ordered {
    major: u64;
    minor: u64;
    patch: u64;
    // Text after `-` and `+`, or empty.
    prerelease: String;
    build: String;

    function parse(text: str): Version | null {
        let rest = text;
        let build = "";
        const plus = rest.indexOf("+");
        if (plus != null) {
            build = rest[plus + 1..];
            rest = rest[..plus];
            if (!validParts(build, false)) { return null; }
        }
        let prerelease = "";
        const dash = rest.indexOf("-");
        if (dash != null) {
            prerelease = rest[dash + 1..];
            rest = rest[..dash];
            if (!validParts(prerelease, true)) { return null; }
        }
        const parts = rest.split(".").collect();
        if (parts.length != 3) { return null; }
        const major = component(parts[0]);
        const minor = component(parts[1]);
        const patch = component(parts[2]);
        if (major == null || minor == null || patch == null) { return null; }
        return Version { major, minor, patch, prerelease: String.from(prerelease), build: String.from(build) };
    }

    function format(self: &Version, out: &mut String): void {
        out.push(`${self.major}.${self.minor}.${self.patch}`);
        if (!self.prerelease.isEmpty()) { out.push(`-${self.prerelease}`); }
        if (!self.build.isEmpty()) { out.push(`+${self.build}`); }
    }

    function equals(self: &Version, other: &Version): bool {
        return self.compare(other) == 0;
    }

    // Build metadata does not affect precedence.
    function compare(self: &Version, other: &Version): i32 {
        if (self.major != other.major) { return self.major.compare(&other.major); }
        if (self.minor != other.minor) { return self.minor.compare(&other.minor); }
        if (self.patch != other.patch) { return self.patch.compare(&other.patch); }
        if (self.prerelease.isEmpty() || other.prerelease.isEmpty()) {
            return (self.prerelease.isEmpty() ? 1 : 0) - (other.prerelease.isEmpty() ? 1 : 0);
        }
        const left = self.prerelease.split(".").collect();
        const right = other.prerelease.split(".").collect();
        for (const i of 0..left.length.min(right.length)) {
            // Numbers come before texts, and can have any number of digits.
            const (a, b) = (isNumber(left[i]), isNumber(right[i]));
            const isLonger = a && b && left[i].length != right[i].length;
            const order = a != b ? (a ? -1 : 1) : isLonger ? left[i].length.compare(&right[i].length) : left[i].compare(&right[i]);
            if (order != 0) { return order; }
        }
        return left.length.compare(&right.length);
    }
}

function component(text: str): u64 | null {
    if (text.length > 1 && text[0] == '0') { return null; }
    // Requirements need the next number too.
    const value = text.parseU64();
    return value == maxValue<u64>() ? null : value;
}

function isNumber(text: str): bool {
    return text.bytes().every((byte) => *byte >= '0' && *byte <= '9');
}

function validParts(text: str, strict: bool): bool {
    for (const part of text.split(".")) {
        if (part.length == 0) { return false; }
        let numeric = true;
        for (const byte of part.bytes()) {
            const digit = *byte >= '0' && *byte <= '9';
            const letter = *byte >= 'a' && *byte <= 'z' || *byte >= 'A' && *byte <= 'Z' || *byte == '-';
            if (!digit && !letter) { return false; }
            if (!digit) { numeric = false; }
        }
        if (strict && numeric && part.length > 1 && part[0] == '0') { return false; }
    }
    return true;
}

// Versions from `low` up to, but not including, `high`.
struct Bounds {
    low: Version;
    high: Version | null;
}

// Accepted versions such as "^1.2.0", "~1.2", ">=1.0.0 <2.0.0", "1.2.3",
// or "*". A plain version means the same as with `^`.
//
// These are the rules for packages of DOOM. Those of npm differ, and
// `NpmRange` follows them.
export struct Requirement implements Display {
    private text: String;
    private bounds: Vector<Bounds>;

    function parse(text: str): Requirement | null {
        let bounds = Vector<Bounds>.new();
        for (const part of text.split(" ")) {
            if (part.length == 0) { continue; }
            const parsed = parseBounds(part);
            if (parsed == null) { return null; }
            bounds.push(parsed!);
        }
        if (bounds.length == 0) { return null; }
        return Requirement { text: String.from(text.trim()), bounds: bounds };
    }

    // Prereleases only match when a bound names the same release.
    function accepts(self: &Requirement, version: &Version): bool {
        let named = version.prerelease.isEmpty();
        for (const bound of &self.bounds) {
            if (*version < bound.low) { return false; }
            match (&bound.high) {
                Some(high) => { if (!(*version < *high)) { return false; } },
                None => {},
            }
            const low = &bound.low;
            const same = low.major == version.major && low.minor == version.minor && low.patch == version.patch;
            if (same && !low.prerelease.isEmpty()) { named = true; }
        }
        return named;
    }

    function format(self: &Requirement, out: &mut String): void {
        out.push(&self.text);
    }
}

function release(major: u64, minor: u64, patch: u64): Version {
    return Version { major, minor, patch, prerelease: String.new(), build: String.new() };
}

// The first version after every prerelease and build of a version.
function after(version: &Version): Version {
    if (version.prerelease.isEmpty()) {
        let next = release(version.major, version.minor, version.patch + 1);
        next.prerelease.push("0");
        return next;
    }
    let next = version.clone();
    next.prerelease.push(".0");
    return next;
}

function parseBounds(text: str): Bounds | null {
    if (text == "*") { return Bounds { low: release(0, 0, 0), high: null }; }
    let operator = "^";
    let rest = text;
    for (const candidate of [">=", "<=", ">", "<", "=", "^", "~"]) {
        const inner = text.stripPrefix(*candidate);
        if (inner == null) { continue; }
        operator = *candidate;
        rest = inner;
        break;
    }
    // Missing parts count as zero but widen the accepted range.
    const suffix = (rest.indexOf("-") ?? rest.length).min(rest.indexOf("+") ?? rest.length);
    const count = rest[..suffix].split(".").collect().length;
    const parsed = Version.parse(&(count == 1 ? `${rest}.0.0` : count == 2 ? `${rest}.0` : String.from(rest)));
    if (parsed == null) { return null; }
    const low = parsed!;
    const (major, minor, patch) = (low.major, low.minor, low.patch);
    return match (operator) {
        ">=" => Bounds { low: low, high: null },
        ">" => Bounds { low: after(&low), high: null },
        "<" => Bounds { low: release(0, 0, 0), high: low },
        "<=" => Bounds { low: release(0, 0, 0), high: after(&low) },
        "=" => {
            const high = after(&low);
            Bounds { low: low, high: high }
        },
        "~" => Bounds { low: low, high: count == 1 ? release(major + 1, 0, 0) : release(major, minor + 1, 0) },
        _ => {
            const high = major > 0 || count == 1 ? release(major + 1, 0, 0)
                : minor > 0 || count == 2 ? release(0, minor + 1, 0) : release(0, 0, patch + 1);
            Bounds { low: low, high: high }
        },
    };
}

enum Comparison { Equal, Below, NotAbove, Above, NotBelow }

struct Comparator implements Clone {
    comparison: Comparison;
    version: Version;

    function accepts(self: &Comparator, version: &Version): bool {
        const order = version.compare(&self.version);
        return match (self.comparison) {
            Equal => order == 0,
            Below => order < 0,
            NotAbove => order <= 0,
            Above => order > 0,
            NotBelow => order >= 0,
        };
    }
}

// Versions with the rules of npm, such as "^1.2.0 || ^2.0.0", "1.x",
// "1.0 - 2.0", ">= 1.2 < 3", or "". A plain version only accepts itself.
export struct NpmRange implements Display {
    private text: String;
    // Versions must pass every test of one of the lists.
    private choices: Vector<Vector<Comparator>>;

    function parse(text: str): NpmRange | null {
        let choices = Vector<Vector<Comparator>>.new();
        const zero = release(0, 0, 0);
        for (const choice of text.split("||")) {
            let tests = parseChoice(choice.trim())?;
            // For npm this is no test, even though prereleases are below it.
            tests.retain((test) => test.comparison != Comparison.NotBelow || test.version != zero);
            choices.push(tests);
        }
        // Without a test, one choice accepts every release, so the others do
        // not matter. That includes their prereleases.
        if (choices.asSlice().some((choice) => choice.isEmpty())) { choices = Vector.from([Vector.new()]); }
        return NpmRange { text: String.from(text.trim()), choices: choices };
    }

    // Prereleases only match when a test names the same release with one.
    function accepts(self: &NpmRange, version: &Version): bool {
        for (const choice of &self.choices) {
            if (!choice.asSlice().every((test) => test.accepts(version))) { continue; }
            if (version.prerelease.isEmpty()) { return true; }
            const isNamed = choice.asSlice().some((test) => {
                const known = &test.version;
                return !known.prerelease.isEmpty() && known.major == version.major && known.minor == version.minor && known.patch == version.patch;
            });
            if (isNamed) { return true; }
        }
        return false;
    }

    // The highest accepted version of a list.
    function best(self: &NpmRange, versions: []Version): (&Version) | null {
        let found: usize | null = null;
        for (const i of 0..versions.length) {
            if (self.accepts(&versions[i]) && (found == null || versions[found!] < versions[i])) { found = i; }
        }
        return found == null ? null : Some(&versions[found!]);
    }

    function format(self: &NpmRange, out: &mut String): void {
        out.push(&self.text);
    }
}

// Every number that JavaScript can count, so there is always a next one.
const NPM_LIMIT: u64 = 9007199254740991;

// A version whose last parts can be missing, or be "x" or "*".
struct Partial {
    version: Version;
    // How many of the three numbers are there.
    count: usize;

    function parse(text: str): Partial | null {
        let rest = text;
        while (rest.startsWith("v") || rest.startsWith("=")) { rest = rest[1..]; }
        const end = (rest.indexOf("-") ?? rest.length).min(rest.indexOf("+") ?? rest.length);
        let numbers: [u64; 3] = [0; 3];
        let count: usize = 0;
        let isOpen = false;
        let places: usize = 0;
        for (const part of rest[..end].split(".")) {
            if (places == 3) { return null; }
            places += 1;
            if (part == "x" || part == "X" || part == "*") {
                isOpen = true;
                continue;
            }
            // `2.x.0` means `2.x`, as it did in npm until version 7.7 of its `semver`.
            if (isOpen) {
                if (part.isEmpty() || part.length > 1 && part[0] == '0' || !isNumber(part)) { return null; }
                continue;
            }
            const value = component(part)?;
            if (value > NPM_LIMIT) { return null; }
            numbers[count] = value;
            count += 1;
        }
        let version = release(numbers[0], numbers[1], numbers[2]);
        if (end < rest.length) {
            // Only a whole version can have a prerelease.
            if (places != 3 && rest[end] == '-') { return null; }
            const full = Version.parse(&`0.0.0${rest[end..]}`)?;
            if (count == 3) { version.prerelease = full.prerelease; }
        }
        return Partial { version: version, count: count };
    }

    // The first version with the next number at a place from 0 to 2, before
    // all of its prereleases.
    function next(self: &Partial, place: usize): Version {
        const known = &self.version;
        let version = match (place) {
            0 => release(known.major + 1, 0, 0),
            1 => release(known.major, known.minor + 1, 0),
            _ => release(known.major, known.minor, known.patch + 1),
        };
        version.prerelease.push("0");
        return version;
    }
}

function parseChoice(text: str): Vector<Comparator> | null {
    let tests = Vector<Comparator>.new();
    const words = text.words().collect();
    if (words.length == 3 && words[1] == "-") {
        const (low, high) = (Partial.parse(words[0])?, Partial.parse(words[2])?);
        tests.push(Comparator { comparison: Comparison.NotBelow, version: low.version.clone() });
        addTests("<=", &high, &mut tests);
        return tests;
    }
    let operator = "";
    for (const word of &words) {
        let rest = *word;
        for (const known of [">=", "<=", "~>", ">", "<", "=", "^", "~"]) {
            const inner = rest.stripPrefix(*known);
            if (inner == null) { continue; }
            // A space can follow an operator, but no other one.
            if (!operator.isEmpty()) { return null; }
            operator = *known;
            rest = inner!;
            break;
        }
        if (rest.isEmpty()) { continue; }
        addTests(operator, &Partial.parse(rest)?, &mut tests);
        operator = "";
    }
    return operator.isEmpty() ? Some(tests) : null;
}

// Translate an operator with a version into simple tests.
function addTests(operator: str, partial: &Partial, out: &mut Vector<Comparator>): void {
    const count = partial.count;
    const low = &partial.version;
    if (count == 0) {
        // Nothing is above or below every version.
        if (operator == ">" || operator == "<") {
            let none = release(0, 0, 0);
            none.prerelease.push("0");
            out.push(Comparator { comparison: Comparison.Below, version: none });
        }
        return;
    }
    const isWhole = count == 3;
    match (operator) {
        ">=" => { out.push(Comparator { comparison: Comparison.NotBelow, version: low.clone() }); },
        "<" => {
            let high = low.clone();
            if (!isWhole) { high.prerelease.push("0"); }
            out.push(Comparator { comparison: Comparison.Below, version: high });
        },
        ">" => {
            let next = isWhole ? low.clone() : partial.next(count - 1);
            if (!isWhole) { next.prerelease.clear(); }
            out.push(Comparator { comparison: isWhole ? Comparison.Above : Comparison.NotBelow, version: next });
        },
        "<=" => {
            const high = isWhole ? low.clone() : partial.next(count - 1);
            out.push(Comparator { comparison: isWhole ? Comparison.NotAbove : Comparison.Below, version: high });
        },
        "" | "=" if (isWhole) => { out.push(Comparator { comparison: Comparison.Equal, version: low.clone() }); },
        _ => {
            const place: usize = match (operator) {
                "~" | "~>" => count == 1 ? 0 : 1,
                // The first number that is not zero must stay the same.
                "^" => low.major > 0 || count == 1 ? 0 : low.minor > 0 || count == 2 ? 1 : 2,
                _ => count - 1,
            };
            out.push(Comparator { comparison: Comparison.NotBelow, version: low.clone() });
            out.push(Comparator { comparison: Comparison.Below, version: partial.next(place) });
        },
    }
}
